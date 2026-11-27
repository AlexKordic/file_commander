#include "git_service.hpp"

#include "file_io_jobs.hpp"
#include "settings.hpp"

#include <boost/filesystem.hpp>
#include <boost/json.hpp>

#include <algorithm>
#include <fstream>
#include <sstream>

namespace fcgit {
namespace fs   = boost::filesystem;
namespace json = boost::json;

namespace {
constexpr size_t kRecentKept = 30, kClosedKept = 20;

std::string normal(const std::string& folder) {
  if (is_on_host(folder)) {
    // ssh://host/path: the host's path is normalized there, by git.
    auto text = folder;
    while (text.size() > 1 && text.back() == '/' && text.find('/', 6) != text.size() - 1) text.pop_back();
    return text;
  }
  boost::system::error_code ec;
  auto                      path = fs::weakly_canonical(fs::path(folder), ec);
  auto                      text = (ec ? fs::path(folder) : path).lexically_normal().native();
  while (text.size() > 1 && text.back() == '/') text.pop_back();
  return text;
}

bool inside(const std::string& path, const std::string& dir) {
  return !dir.empty() && (path == dir || (path.size() > dir.size() && path.compare(0, dir.size(), dir) == 0 && path[dir.size()] == '/'));
}
}  // namespace

std::string GitTab::path() const {
  if (repo) return repo->paths().work.empty() ? repo->paths().git_dir : repo->paths().work;
  return requested;
}

GitService::GitService(Post post, std::function<void()> signal, fs::path profile_dir) : _signal(std::move(signal)), _profile(std::move(profile_dir)) {
  _context->post        = std::move(post);
  _context->changed     = _signal;
  _context->log.on_change = _signal;
  _timer = std::thread([this] {
    std::unique_lock lock(_timer_mutex);
    while (!_timer_stop) {
      if (_timers.empty()) {
        _timer_wake.wait(lock);
        continue;
      }
      auto first = _timers.begin()->first;
      if (_timer_wake.wait_until(lock, first) == std::cv_status::no_timeout && !_timer_stop) continue;
      auto                  now = std::chrono::steady_clock::now();
      std::vector<uint64_t> due;
      while (!_timers.empty() && _timers.begin()->first <= now) {
        due.push_back(_timers.begin()->second);
        _timers.erase(_timers.begin());
      }
      if (due.empty()) continue;
      auto alive = _alive;
      _context->post([this, alive, due] {
        if (!alive->load()) return;
        for (auto id : due)
          if (auto* repo = repository(id)) repo->run_due_refresh();
      });
    }
  });
  load();
}

GitService::~GitService() { stop(); }

void GitService::stop() {
  if (!_alive->exchange(false)) return;
  {
    std::lock_guard lock(_timer_mutex);
    _timer_stop = true;
  }
  _timer_wake.notify_all();
  if (_timer.joinable()) _timer.join();
  save();
  for (auto& tab : _tabs)
    if (tab.repo) tab.repo->stop();
  _work.stop();
  _tabs.clear();
}

void GitService::schedule(uint64_t repo, std::chrono::steady_clock::time_point when) {
  {
    std::lock_guard lock(_timer_mutex);
    _timers.emplace(when, repo);
  }
  _timer_wake.notify_all();
}

void GitService::bump() {
  ++_revision;
  if (_signal) _signal();
}

void GitService::configure(const std::string& binary, std::vector<std::pair<std::string, std::string>> env, const std::string& askpass,
                           const std::string& editor) {
  _context->environment.extra   = std::move(env);
  _context->environment.askpass = askpass;
  _context->environment.helper  = editor;
  const auto generation         = ++_program_generation;
  auto       alive              = _alive;
  auto       context            = _context;
  auto       login              = _login_path;
  _work.submit([this, alive, context, generation, binary, login]() mutable {
    if (login.empty()) login = login_shell_path();
    auto program = discover_program(binary, login);
    context->post([this, alive, generation, program = std::move(program), login] {
      if (!alive->load() || generation != _program_generation) return;
      _login_path        = login;
      _context->program  = program;
      _program_ready     = true;
      bump();
      if (!program.usable()) {
        for (auto& tab : _tabs)
          if (tab.state == GitTab::State::Opening) {
            tab.state = GitTab::State::Failed;
            tab.error = program.error;
            tab.kind  = ErrorKind::NotFound;
          }
        return;
      }
      for (auto& tab : _tabs)
        if (tab.state == GitTab::State::Opening || (tab.state == GitTab::State::Failed && tab.kind == ErrorKind::NotFound)) {
          tab.state = GitTab::State::Opening;
          discover(tab.id);
        }
    });
  });
}

GitTab* GitService::find(uint64_t id) {
  for (auto& tab : _tabs)
    if (tab.id == id) return &tab;
  return nullptr;
}

const GitTab* GitService::tab(uint64_t id) const { return const_cast<GitService*>(this)->find(id); }

Repository* GitService::repository(uint64_t id) const {
  auto* t = tab(id);
  return t && t->repo ? t->repo.get() : nullptr;
}

uint64_t GitService::tab_for(const std::string& folder) const {
  const auto path = normal(folder);
  const GitTab* best = nullptr;
  for (const auto& tab : _tabs) {
    if (!tab.repo) {
      if (tab.requested == path) return tab.id;
      continue;
    }
    const auto& work = tab.repo->paths().work;
    if (inside(path, work) && (!best || best->repo->paths().work.size() < work.size())) best = &tab;
  }
  if (!best) return 0;
  // A nested repository (a submodule, an inner repository) between the folder and the tab's top is another repository.
  const auto& top = best->repo->paths().work;
  if (is_on_host(path)) return best->id;  // Nested repositories on a host are told apart when opened.
  fs::path    at(path);
  while (at.native().size() > top.size()) {
    boost::system::error_code ec;
    if (fs::exists(at / ".git", ec)) return 0;
    at = at.parent_path();
  }
  return best->id;
}

uint64_t GitService::open(const std::string& folder, bool activate) {
  if (folder.empty()) return 0;
  if (auto existing = tab_for(folder)) {
    if (activate && _active != existing) {
      _active = existing;
      bump();
      save();
    }
    return existing;
  }
  GitTab tab;
  tab.id        = _next_tab++;
  tab.requested = normal(folder);
  tab.state     = GitTab::State::Opening;
  _tabs.push_back(std::move(tab));
  auto id = _tabs.back().id;
  if (activate) _active = id;
  bump();
  if (_program_ready) discover(id);
  return id;
}

void GitService::discover(uint64_t id) {
  auto* tab = find(id);
  if (!tab) return;
  if (!_context->program.usable()) {
    tab->state = GitTab::State::Failed;
    tab->kind  = ErrorKind::NotFound;
    tab->error = _context->program.error;
    bump();
    return;
  }
  auto alive   = _alive;
  auto context = _context;
  auto folder  = tab->requested;
  _work.submit([this, alive, context, folder, id] {
    boost::system::error_code ec;
    DiscoverResult            result;
    if (!is_on_host(folder) && !fs::is_directory(folder, ec)) {
      result.kind  = ErrorKind::NotFound;
      result.error = "The folder " + folder + " does not exist";
    } else {
      result = discover_repository(*context, folder);
    }
    context->post([this, alive, id, result = std::move(result)]() mutable {
      if (alive->load()) finish_open(id, std::move(result));
    });
  });
}

void GitService::finish_open(uint64_t id, DiscoverResult result) {
  auto* tab = find(id);
  if (!tab) return;
  if (!result.paths) {
    tab->state = GitTab::State::Failed;
    tab->kind  = result.kind;
    tab->error = result.error;
    tab->owner = result.owner;
    if (!result.untrusted_path.empty()) tab->requested = result.untrusted_path;
    bump();
    return;
  }
  // The same repository is already open in another tab: use that one.
  for (auto& other : _tabs) {
    if (other.id == id || !other.repo) continue;
    if (other.repo->paths().git_dir == result.paths->git_dir) {
      const bool was_active = _active == id;
      _tabs.erase(std::remove_if(_tabs.begin(), _tabs.end(), [id](const GitTab& t) { return t.id == id; }), _tabs.end());
      if (was_active) _active = other.id;
      bump();
      save();
      return;
    }
  }
  auto repo      = std::make_shared<Repository>(id, *result.paths, _context);
  auto alive     = _alive;
  repo->schedule = [this, alive, id](std::chrono::steady_clock::time_point when) {
    if (alive->load()) schedule(id, when);
  };
  tab->repo  = repo;
  tab->state = GitTab::State::Ready;
  tab->kind  = ErrorKind::None;
  tab->error.clear();
  repo->start();
  remember(tab->path());
  bump();
  save();
}

void GitService::close(uint64_t id) {
  auto at = std::find_if(_tabs.begin(), _tabs.end(), [id](const GitTab& t) { return t.id == id; });
  if (at == _tabs.end()) return;
  auto index = at - _tabs.begin();
  _closed.push_back(at->path());
  if (_closed.size() > kClosedKept) _closed.erase(_closed.begin());
  if (auto repo = at->repo) {
    // Stopping waits for a running command to end; never on the main thread.
    _work.submit([repo]() mutable {
      repo->stop();
      repo.reset();
    });
  }
  _tabs.erase(at);
  if (_active == id) _active = _tabs.empty() ? 0 : _tabs[std::min<size_t>(index, _tabs.size() - 1)].id;
  bump();
  save();
}

void GitService::activate(uint64_t id) {
  if (!find(id) || _active == id) return;
  _active = id;
  bump();
  save();
}

void GitService::move(uint64_t id, int to) {
  auto at = std::find_if(_tabs.begin(), _tabs.end(), [id](const GitTab& t) { return t.id == id; });
  if (at == _tabs.end()) return;
  auto tab = std::move(*at);
  _tabs.erase(at);
  to = std::clamp(to, 0, int(_tabs.size()));
  _tabs.insert(_tabs.begin() + to, std::move(tab));
  bump();
  save();
}

void GitService::rename(uint64_t id, const std::string& alias) {
  if (auto* tab = find(id)) {
    tab->alias = alias;
    bump();
    save();
  }
}

uint64_t GitService::reopen_closed() {
  while (!_closed.empty()) {
    auto path = _closed.back();
    _closed.pop_back();
    boost::system::error_code ec;
    if (fs::is_directory(path, ec)) return open(path);
  }
  return 0;
}

void GitService::trust(uint64_t id) {
  auto* tab = find(id);
  if (!tab || tab->kind != ErrorKind::Untrusted) return;
  auto path    = tab->requested;
  auto alive   = _alive;
  auto context = _context;
  _work.submit([this, alive, context, path, id] {
    GitCommand command;
    command.read = false;
    command.args = {"config", "--global", "--add", "safe.directory", path};
    auto result  = run_git(*context, command, id, "Trust This Repository", true);
    context->post([this, alive, id, ok = result.ok(), error = result.err] {
      if (!alive->load()) return;
      auto* tab = find(id);
      if (!tab) return;
      if (!ok) {
        tab->error = "Could not trust the repository: " + error;
        bump();
        return;
      }
      tab->state = GitTab::State::Opening;
      tab->kind  = ErrorKind::None;
      tab->error.clear();
      bump();
      discover(id);
    });
  });
}

void GitService::remember(const std::string& path) {
  _recent.erase(std::remove_if(_recent.begin(), _recent.end(), [&](const RecentRepo& r) { return r.path == path; }), _recent.end());
  _recent.insert(_recent.begin(), RecentRepo{path, now_seconds()});
  if (_recent.size() > kRecentKept) _recent.resize(kRecentKept);
}

void GitService::forget(const std::string& path) {
  _recent.erase(std::remove_if(_recent.begin(), _recent.end(), [&](const RecentRepo& r) { return r.path == path; }), _recent.end());
  bump();
  save();
}

void GitService::load() {
  try {
    auto file = _profile / "git" / "tabs.json";
    boost::system::error_code ec;
    if (!fs::exists(file, ec)) return;
    std::ifstream in(file.native(), std::ios::binary);
    std::stringstream text;
    text << in.rdbuf();
    auto value = json::parse(text.str());
    auto& root = value.as_object();
    int   active_index = root.contains("active") ? int(root.at("active").to_number<int64_t>()) : 0;
    if (auto* tabs = root.if_contains("tabs")) {
      for (const auto& entry : tabs->as_array()) {
        const auto& o = entry.as_object();
        GitTab tab;
        tab.id        = _next_tab++;
        tab.requested = std::string(o.at("path").as_string());
        if (auto* alias = o.if_contains("alias")) tab.alias = std::string(alias->as_string());
        tab.state = GitTab::State::Opening;
        _tabs.push_back(std::move(tab));
      }
    }
    if (active_index >= 0 && active_index < int(_tabs.size())) _active = _tabs[size_t(active_index)].id;
    if (auto* recent = root.if_contains("recent")) {
      for (const auto& entry : recent->as_array()) {
        const auto& o = entry.as_object();
        _recent.push_back({std::string(o.at("path").as_string()), o.contains("opened") ? o.at("opened").to_number<double>() : 0});
      }
    }
    if (auto* closed = root.if_contains("closed"))
      for (const auto& entry : closed->as_array()) _closed.emplace_back(entry.as_string());
  } catch (const std::exception& e) {
    Perun::file_operations().report_error(std::string("[Git] tabs.json: ") + e.what());
  }
}

void GitService::save() {
  try {
    json::object root;
    json::array  tabs;
    int          active_index = -1, index = 0;
    for (const auto& tab : _tabs) {
      json::object o;
      o["path"] = tab.path();
      if (!tab.alias.empty()) o["alias"] = tab.alias;
      tabs.push_back(std::move(o));
      if (tab.id == _active) active_index = index;
      ++index;
    }
    root["tabs"]   = std::move(tabs);
    root["active"] = active_index;
    json::array recent;
    for (const auto& r : _recent) recent.push_back(json::object{{"path", r.path}, {"opened", r.opened}});
    root["recent"] = std::move(recent);
    json::array closed;
    for (const auto& c : _closed) closed.push_back(json::value(c));
    root["closed"] = std::move(closed);
    auto dir = _profile / "git";
    fs::create_directories(dir);
    SettingsStore::atomic_write(dir / "tabs.json", json::serialize(root));
  } catch (const std::exception& e) {
    Perun::file_operations().report_error(std::string("[Git] tabs.json: ") + e.what());
  }
}

}  // namespace fcgit
