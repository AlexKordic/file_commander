#include "git_repo.hpp"

#include "remote_fs.hpp"

#include "commander.hpp"
#include "file_io_jobs.hpp"

#include <boost/filesystem.hpp>

#include <algorithm>
#include <cctype>
#include <fstream>
#include <sstream>

namespace fcgit {

double now_seconds() {
  return std::chrono::duration<double>(std::chrono::system_clock::now().time_since_epoch()).count();
}

// --- CommandLog

namespace {
constexpr size_t kChangingKept = 1000, kReadsKept = 500, kOutputKept = 64 * 1024;

void append_capped(std::string& into, std::string_view chunk) {
  if (into.size() >= kOutputKept) return;
  into.append(chunk.substr(0, kOutputKept - into.size()));
}
}  // namespace

uint64_t CommandLog::begin(LogEntry entry) {
  uint64_t id;
  {
    std::lock_guard lock(_mutex);
    id        = _next++;
    entry.id  = id;
    auto& list = entry.changing ? _changing : _reads;
    list.push_front(std::move(entry));
    while (list.size() > (&list == &_changing ? kChangingKept : kReadsKept)) list.pop_back();
  }
  ++_revision;
  if (on_change) on_change();
  return id;
}

LogEntry* CommandLog::find(uint64_t id) {
  for (auto* list : {&_changing, &_reads})
    for (auto& entry : *list)
      if (entry.id == id) return &entry;
  return nullptr;
}

void CommandLog::output(uint64_t id, std::string_view chunk, bool error) {
  {
    std::lock_guard lock(_mutex);
    auto*           entry = find(id);
    if (!entry) return;
    append_capped(error ? entry->err : entry->out, chunk);
  }
  ++_revision;
}

void CommandLog::end(uint64_t id, const ProcessResult& result, ErrorKind kind) {
  bool notify = false;
  {
    std::lock_guard lock(_mutex);
    auto*           entry = find(id);
    if (!entry) return;
    entry->running    = false;
    entry->ms         = result.ms;
    entry->exit_code  = result.exit_code;
    entry->cancelled  = result.cancelled;
    entry->error_kind = error_kind_name(kind);
    if (!result.spawn_error.empty()) append_capped(entry->err, result.spawn_error);
    entry->out = redact(entry->out);
    entry->err = redact(entry->err);
    notify     = entry->changing || !result.ok();
  }
  ++_revision;
  if (notify && on_change) on_change();
}

std::vector<LogEntry> CommandLog::entries(uint64_t repo, bool reads) const {
  std::lock_guard       lock(_mutex);
  std::vector<LogEntry> out;
  for (const auto& entry : _changing)
    if (!repo || entry.repo == repo) out.push_back(entry);
  if (reads)
    for (const auto& entry : _reads)
      if (!repo || entry.repo == repo) out.push_back(entry);
  std::sort(out.begin(), out.end(), [](const LogEntry& a, const LogEntry& b) { return a.id > b.id; });
  return out;
}

std::optional<LogEntry> CommandLog::entry(uint64_t id) const {
  std::lock_guard lock(_mutex);
  for (auto* list : {&_changing, &_reads})
    for (const auto& entry : *list)
      if (entry.id == id) return entry;
  return std::nullopt;
}

ProcessResult run_git(GitContext& context, const GitCommand& command, uint64_t repo, const std::string& purpose, bool changing,
                      CancelToken* cancel, const OutputSink& sink) {
  auto     spec = make_spec(context.program, context.environment, command);
  LogEntry entry;
  entry.repo     = repo;
  entry.display  = display_command(spec.argv);
  entry.cwd      = command.cwd;
  entry.purpose  = purpose;
  entry.changing = changing;
  entry.started  = now_seconds();
  auto id        = context.log.begin(std::move(entry));
  auto result    = run_process(spec, cancel, [&](std::string_view chunk, bool error) {
    if (changing) context.log.output(id, chunk, error);
    if (sink) sink(chunk, error);
  });
  if (!changing) {
    // Reads keep their output only when they fail; the rest would crowd the log.
    if (!result.ok()) {
      context.log.output(id, result.out.substr(0, 4096), false);
      context.log.output(id, result.err, true);
    }
  }
  auto kind = result.cancelled ? ErrorKind::Cancelled : classify_error(result.exit_code, result.err, result.out);
  if (!result.started) kind = ErrorKind::Unknown;
  context.log.end(id, result, kind);
  return result;
}

// --- WorkQueue

WorkQueue::WorkQueue(std::string name, int threads) {
  for (int i = 0; i < threads; ++i) {
    _threads.emplace_back([this] {
      while (true) {
        std::function<void()> task;
        {
          std::unique_lock lock(_mutex);
          _wake.wait(lock, [this] { return _stopped || !_tasks.empty(); });
          if (_stopped) return;
          task = std::move(_tasks.front());
          _tasks.pop_front();
        }
        try {
          task();
        } catch (const std::exception& e) {
          Perun::file_operations().report_error(std::string("[Git] ") + e.what());
        }
      }
    });
  }
}

WorkQueue::~WorkQueue() { stop(); }

void WorkQueue::submit(std::function<void()> task) {
  {
    std::lock_guard lock(_mutex);
    if (_stopped) return;
    _tasks.push_back(std::move(task));
  }
  _wake.notify_one();
}

void WorkQueue::stop() {
  {
    std::lock_guard lock(_mutex);
    if (_stopped && _threads.empty()) return;
    _stopped = true;
    _tasks.clear();
  }
  _wake.notify_all();
  for (auto& thread : _threads)
    if (thread.joinable()) thread.join();
  _threads.clear();
}

// --- Discovery

namespace {

std::string trim(std::string text) {
  while (!text.empty() && (text.back() == '\n' || text.back() == '\r' || text.back() == ' ')) text.pop_back();
  return text;
}

std::string first_error_line(const std::string& err) {
  for (const auto& line : split_lines(err)) {
    auto text = line;
    if (text.rfind("fatal: ", 0) == 0) text = text.substr(7);
    if (text.rfind("error: ", 0) == 0) text = text.substr(7);
    if (!text.empty()) return text;
  }
  return trim(err);
}

bool exists(const std::string& path) {
  boost::system::error_code ec;
  return boost::filesystem::exists(path, ec);
}

std::string read_text(const std::string& path) {
  std::ifstream in(path, std::ios::binary);
  if (!in) return {};
  std::ostringstream text;
  text << in.rdbuf();
  return trim(text.str());
}

}  // namespace

DiscoverResult discover_repository(GitContext& context, const std::string& folder) {
  DiscoverResult out;
  GitCommand     command;
  command.cwd  = folder;
  command.args = {"rev-parse", "--path-format=absolute", "--absolute-git-dir", "--git-common-dir", "--is-bare-repository",
                  "--is-shallow-repository", "--show-object-format"};
  auto result = run_git(context, command, 0, "open", false);
  if (auto host = split_host(folder).host; !host.empty() && !result.ok()) {
    // What the host lacks is said in words (spec 20.6).
    if (result.exit_code == 127 || result.err.find("git: command not found") != std::string::npos || result.err.find("git: not found") != std::string::npos) {
      out.kind  = ErrorKind::NotFound;
      out.error = "git isn't installed on " + host;
      return out;
    }
    if (result.exit_code == 255) {
      out.kind  = ErrorKind::AuthenticationFailed;
      out.error = "Can't reach " + host + " over SSH: " + first_error_line(result.err);
      return out;
    }
  }
  if (!result.ok()) {
    out.kind  = result.started ? classify_error(result.exit_code, result.err, result.out) : ErrorKind::Unknown;
    out.error = result.started ? first_error_line(result.err) : result.spawn_error;
    if (out.kind == ErrorKind::Untrusted) {
      auto lines = split_lines(result.err);
      for (const auto& line : lines) {
        auto at = line.find("repository at '");
        if (at != std::string::npos && line.back() == '\'') out.untrusted_path = line.substr(at + 15, line.size() - at - 16);
      }
      for (size_t i = 0; i + 1 < lines.size(); ++i)
        if (lines[i].find("is owned by:") != std::string::npos) {
          out.owner = lines[i + 1];
          while (!out.owner.empty() && (out.owner.front() == '\t' || out.owner.front() == ' ')) out.owner.erase(0, 1);
        }
      out.error = "Git does not trust this repository because it belongs to another user" + (out.owner.empty() ? "" : " (" + out.owner + ")");
    }
    return out;
  }
  auto lines = split_lines(result.out);
  if (lines.size() < 5) {
    out.kind  = ErrorKind::Unknown;
    out.error = "git rev-parse gave an unexpected answer";
    return out;
  }
  RepoPaths paths;
  paths.git_dir       = lines[0];
  paths.common_dir    = lines[1];
  paths.bare          = lines[2] == "true";
  paths.shallow       = lines[3] == "true";
  paths.object_format = lines[4];
  if (!paths.bare) {
    GitCommand top;
    top.cwd  = folder;
    top.args = {"rev-parse", "--show-toplevel", "--show-superproject-working-tree"};
    auto r   = run_git(context, top, 0, "open", false);
    if (!r.ok()) {
      // Inside the Git directory itself: there is a repository but no working tree here.
      out.kind  = classify_error(r.exit_code, r.err, r.out);
      out.error = first_error_line(r.err);
      return out;
    }
    auto top_lines = split_lines(r.out);
    if (!top_lines.empty()) paths.work = top_lines[0];
    if (top_lines.size() > 1) paths.superproject = top_lines[1];
  }
  // On an SSH host the paths git reports are the host's: they keep the host (spec 20.6).
  if (auto host = split_host(folder).host; !host.empty()) {
    for (auto* p : {&paths.git_dir, &paths.common_dir, &paths.work, &paths.superproject})
      if (!p->empty()) *p = on_host(host, *p);
  }
  out.paths = std::move(paths);
  return out;
}

// --- Operation

const char* operation_name(Operation::Kind kind) {
  switch (kind) {
  case Operation::Kind::None: return "";
  case Operation::Kind::Merge: return "merge";
  case Operation::Kind::Rebase: return "rebase";
  case Operation::Kind::CherryPick: return "cherry-pick";
  case Operation::Kind::Revert: return "revert";
  case Operation::Kind::ApplyMailbox: return "am";
  case Operation::Kind::Bisect: return "bisect";
  }
  return "";
}

namespace {
// The marker files of an operation, through `has` and `text` (relative to the Git directory).
Operation read_operation_with(const std::function<bool(const std::string&)>& has, const std::function<std::string(const std::string&)>& text) {
  Operation   op;
  auto        number = [](const std::string& text) {
    try {
      return text.empty() ? 0 : std::stoi(text);
    } catch (...) { return 0; }
  };
  if (has("rebase-merge")) {
    op.kind      = Operation::Kind::Rebase;
    op.step      = number(text("rebase-merge/msgnum"));
    op.total     = number(text("rebase-merge/end"));
    op.head_name = text("rebase-merge/head-name");
    op.onto      = text("rebase-merge/onto");
  } else if (has("rebase-apply")) {
    op.kind  = has("rebase-apply/applying") ? Operation::Kind::ApplyMailbox : Operation::Kind::Rebase;
    op.step  = number(text("rebase-apply/next"));
    op.total = number(text("rebase-apply/last"));
    op.head_name = text("rebase-apply/head-name");
    op.onto      = text("rebase-apply/onto");
  } else if (has("MERGE_HEAD")) {
    op.kind = Operation::Kind::Merge;
  } else if (has("CHERRY_PICK_HEAD")) {
    op.kind = Operation::Kind::CherryPick;
  } else if (has("REVERT_HEAD")) {
    op.kind = Operation::Kind::Revert;
  } else if (has("BISECT_LOG")) {
    op.kind = Operation::Kind::Bisect;
  }
  if (op.kind == Operation::Kind::Merge || op.kind == Operation::Kind::CherryPick || op.kind == Operation::Kind::Revert)
    op.message = text("MERGE_MSG");
  auto first_word = [](const std::string& text) {
    auto end = text.find_first_of(" \t\n");
    return text.substr(0, end);
  };
  if (op.kind == Operation::Kind::Merge) op.incoming = first_word(text("MERGE_HEAD"));
  if (op.kind == Operation::Kind::CherryPick) op.incoming = first_word(text("CHERRY_PICK_HEAD"));
  if (op.kind == Operation::Kind::Revert) op.incoming = first_word(text("REVERT_HEAD"));
  if (op.kind == Operation::Kind::Rebase && has("rebase-merge")) {
    auto lines = [](const std::string& text) {
      std::vector<std::string> out;
      for (const auto& line : split_lines(text)) {
        auto start = line.find_first_not_of(" \t");
        if (start == std::string::npos || line[start] == '#') continue;
        out.push_back(line.substr(start));
      }
      return out;
    };
    op.done = lines(text("rebase-merge/done"));
    op.todo = lines(text("rebase-merge/git-rebase-todo"));
    if (!op.done.empty()) {
      const auto& last = op.done.back();
      op.stop          = first_word(last);
      // The first hash-like word after the command ("fixup -C 1a2b3c4 subject").
      size_t at = op.stop.size();
      while (at < last.size()) {
        auto start = last.find_first_not_of(' ', at);
        if (start == std::string::npos) break;
        auto end  = last.find(' ', start);
        auto word = last.substr(start, end == std::string::npos ? std::string::npos : end - start);
        if (word.size() >= 7 && word.find_first_not_of("0123456789abcdef") == std::string::npos) {
          op.incoming = word;
          break;
        }
        if (end == std::string::npos) break;
        at = end;
      }
    }
    auto stopped = first_word(text("rebase-merge/stopped-sha"));
    if (!stopped.empty()) op.incoming = stopped;
  }
  return op;
}
}  // namespace

Operation read_operation(const RepoPaths& paths) {
  const auto& g = paths.git_dir;
  return read_operation_with([&](const std::string& rel) { return exists(g + "/" + rel); }, [&](const std::string& rel) { return read_text(g + "/" + rel); });
}

Operation read_operation(GitContext& context, const RepoPaths& paths, uint64_t repo) {
  auto where = split_host(paths.git_dir);
  if (where.host.empty()) return read_operation(paths);
  // On a host: one call lists the markers that exist and prints the files among them.
  static const char* const names[] = {"rebase-merge", "rebase-apply", "rebase-apply/applying", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD",
                                      "BISECT_LOG", "MERGE_MSG", "rebase-merge/msgnum", "rebase-merge/end", "rebase-merge/head-name",
                                      "rebase-merge/onto", "rebase-merge/done", "rebase-merge/git-rebase-todo", "rebase-merge/stopped-sha",
                                      "rebase-apply/next", "rebase-apply/last", "rebase-apply/head-name", "rebase-apply/onto"};
  std::string script = "cd " + sh_quote(where.path) + " || exit 0; for f in";
  for (const char* n : names) script += std::string(" ") + n;
  script += "; do if [ -f \"$f\" ]; then printf '\\036F %s\\n' \"$f\"; cat \"$f\"; elif [ -e \"$f\" ]; then printf '\\036D %s\\n' \"$f\"; fi; done";
  ProcessSpec spec;
  spec.argv = ssh_prefix(where.host);
  spec.argv.push_back(script);
  spec.timeout = std::chrono::seconds(20);
  auto r       = run_process(spec);
  (void)context;
  (void)repo;
  std::map<std::string, std::string> files;
  std::set<std::string>              present;
  size_t                             at = 0;
  while ((at = r.out.find('\036', at)) != std::string::npos) {
    auto eol  = r.out.find('\n', at);
    if (eol == std::string::npos) break;
    auto head = r.out.substr(at + 1, eol - at - 1);
    auto next = r.out.find('\036', eol);
    auto body = r.out.substr(eol + 1, next == std::string::npos ? std::string::npos : next - eol - 1);
    if (head.size() > 2) {
      auto name = head.substr(2);
      present.insert(name);
      if (head[0] == 'F') files[name] = body;
    }
    at = next == std::string::npos ? r.out.size() : next;
  }
  return read_operation_with([&](const std::string& rel) { return present.count(rel) > 0; },
                             [&](const std::string& rel) { return files.count(rel) ? trim(files[rel]) : std::string(); });
}

// --- Repository

const ConfigEntry* ConfigTable::find(const std::string& key) const {
  auto lower = [](std::string s) {
    for (auto& c : s) c = char(std::tolower((unsigned char)c));
    return s;
  };
  // Section and variable names are case-insensitive; the subsection in the middle is not.
  auto normal = [&](const std::string& k) {
    auto first = k.find('.'), last = k.rfind('.');
    if (first == std::string::npos) return lower(k);
    if (first == last) return lower(k);
    return lower(k.substr(0, first)) + k.substr(first, last - first) + lower(k.substr(last));
  };
  auto wanted = normal(key);
  for (auto it = entries.rbegin(); it != entries.rend(); ++it)
    if (normal(it->key) == wanted) return &*it;
  return nullptr;
}

struct Repository::Snapshot {
  std::optional<ConfigTable> config;
  std::optional<StatusTable> status;
  std::optional<RefsTable>   refs;
  std::optional<StashTable>  stashes;
  std::optional<Operation>   operation;
  double                     status_ms = 0;
};

Repository::Repository(uint64_t id, RepoPaths paths, std::shared_ptr<GitContext> context)
    : _id(id), _paths(std::move(paths)), _context(std::move(context)) {}

Repository::~Repository() { stop(); }

std::string Repository::name() const {
  auto path = _paths.work.empty() ? _paths.git_dir : _paths.work;
  auto name = boost::filesystem::path(path).filename().native();
  if (_paths.work.empty() && (name == ".git")) name = boost::filesystem::path(path).parent_path().filename().native();
  return name.empty() ? path : name;
}

void Repository::start() {
  // The watchers are destroyed before anything else of this object (stop() drains their callbacks), so the
  // callback may use `this`; taking a strong reference here could end the repository on the watcher's own queue.
  auto on_change = [this](UpdatedFiles changes) {
    if (!changes || !_alive->load()) return;
    for (const auto& change : *changes) file_changed(change.path.native());
  };
  auto watch = [&](const std::string& root) -> std::unique_ptr<FileChangeFunnel> {
    try {
      return FileChangeFunnel::create_recursive(root, on_change);
    } catch (const std::exception& e) {
      Perun::file_operations().report_error("[Git] can't watch " + root + ": " + e.what());
      return nullptr;
    }
  };
  if (is_on_host(_paths.git_dir)) {
    // No watching on a host: its state is read again every few seconds (spec 20.6).
    poll();
    refresh(RefreshAll);
    return;
  }
  if (!_paths.work.empty()) _watch_tree = watch(_paths.work);
  const bool git_inside = !_paths.work.empty() && _paths.git_dir.rfind(_paths.work + "/", 0) == 0;
  if (!git_inside) _watch_git = watch(_paths.common_dir.empty() ? _paths.git_dir : _paths.common_dir);
  refresh(RefreshAll);
}

void Repository::stop() {
  _alive->store(false);
  if (_history_cancel) _history_cancel->cancel();
  _watch_tree.reset();
  _watch_git.reset();
  _reads.stop();
  _writes.stop();
  _history_work.stop();
}

void Repository::bump() {
  ++_revision;
  if (_context->changed) _context->changed();
}

void Repository::refresh(unsigned flags) {
  _pending |= flags;
  if (!_refreshing) start_refresh();
}

namespace {

unsigned flags_for_path(const RepoPaths& paths, const std::string& path) {
  auto inside = [&](const std::string& dir) { return !dir.empty() && (path == dir || path.rfind(dir + "/", 0) == 0); };
  auto in_git = [&](std::string& rel) {
    for (const auto* dir : {&paths.git_dir, &paths.common_dir})
      if (inside(*dir)) {
        rel = path.size() > dir->size() ? path.substr(dir->size() + 1) : std::string();
        return true;
      }
    return false;
  };
  std::string rel;
  if (in_git(rel)) {
    if (rel.empty()) return RefreshAll;
    if (rel.rfind("objects/", 0) == 0 || rel == "objects") return 0;
    if (rel.size() > 5 && rel.compare(rel.size() - 5, 5, ".lock") == 0) return 0;
    if (rel == "index") return RefreshStatus;
    if (rel == "HEAD" || rel == "ORIG_HEAD" || rel == "packed-refs" || rel == "FETCH_HEAD" || rel.rfind("logs/HEAD", 0) == 0)
      return RefreshRefs | RefreshStatus | RefreshHistory;
    if (rel == "refs/stash" || rel.rfind("logs/refs/stash", 0) == 0) return RefreshStashes | RefreshHistory;
    if (rel.rfind("refs/", 0) == 0) return RefreshRefs | RefreshStatus | RefreshHistory;
    if (rel == "config") return RefreshConfig | RefreshRefs | RefreshStatus;
    if (rel == "MERGE_HEAD" || rel == "CHERRY_PICK_HEAD" || rel == "REVERT_HEAD" || rel == "MERGE_MSG" || rel == "BISECT_LOG" ||
        rel.rfind("rebase-merge", 0) == 0 || rel.rfind("rebase-apply", 0) == 0 || rel.rfind("sequencer", 0) == 0)
      return RefreshOperation | RefreshStatus;
    if (rel.rfind("worktrees/", 0) == 0) return RefreshRefs;
    if (rel.rfind("modules/", 0) == 0) return RefreshStatus;
    return 0;
  }
  return RefreshStatus;
}

}  // namespace

void Repository::file_changed(const std::string& path) {
  auto flags = flags_for_path(_paths, path);
  if (!flags) return;
  auto now = std::chrono::steady_clock::now();
  {
    std::lock_guard lock(_due_mutex);
    if (!_due_flags) _first_change = now;
    _due_flags |= flags;
    _due = std::min(now + std::chrono::milliseconds(150), _first_change + std::chrono::seconds(1));
  }
  if (schedule) schedule(due_at());
}

bool Repository::refresh_due(std::chrono::steady_clock::time_point now) const {
  auto& self = const_cast<Repository&>(*this);
  std::lock_guard lock(self._due_mutex);
  return _due_flags && now >= _due;
}

std::chrono::steady_clock::time_point Repository::due_at() const {
  auto&           self = const_cast<Repository&>(*this);
  std::lock_guard lock(self._due_mutex);
  return _due;
}

void Repository::poll() {
  {
    std::lock_guard lock(_due_mutex);
    // History reloads only when the references moved (see the end of a refresh).
    _due_flags |= RefreshStatus | RefreshRefs | RefreshStashes | RefreshOperation | RefreshHistory;
    _due = std::chrono::steady_clock::now() + std::chrono::seconds(4);
  }
  if (schedule) schedule(due_at());
}

void Repository::run_due_refresh() {
  unsigned                              flags = 0;
  std::chrono::steady_clock::time_point later{};
  {
    std::lock_guard lock(_due_mutex);
    if (!_due_flags) return;
    if (std::chrono::steady_clock::now() < _due) {
      later = _due;  // More changes moved it; try again then.
    } else {
      flags      = _due_flags;
      _due_flags = 0;
    }
  }
  if (flags) refresh(flags);
  else if (schedule) schedule(later);
  // A repository on a host is polled again after each refresh.
  if (flags && is_on_host(_paths.git_dir) && _alive->load()) poll();
}

void Repository::start_refresh() {
  auto flags = std::exchange(_pending, 0u);
  if (!flags) return;
  _refreshing  = true;
  auto context = _context;
  auto paths   = _paths;
  auto id      = _id;
  auto alive   = _alive;
  auto weak    = std::weak_ptr<Repository>(shared_from_this());
  _reads.submit([context, paths, id, alive, weak, flags] {
    if (!alive->load()) return;
    auto snapshot = std::make_unique<Snapshot>();
    auto cmd = [&](std::vector<std::string> args) {
      GitCommand c;
      c.cwd  = paths.work.empty() ? paths.git_dir : paths.work;
      c.args = std::move(args);
      return c;
    };
    if (flags & (RefreshOperation | RefreshStatus)) snapshot->operation = read_operation(*context, paths, id);
    if ((flags & RefreshStatus) && !paths.bare) {
      StatusTable table;
      auto        begin  = std::chrono::steady_clock::now();
      auto        result = run_git(*context, cmd({"status", "--porcelain=v2", "--branch", "--show-stash", "-z", "--untracked-files=normal",
                                                  "--ignore-submodules=none"}),
                                   id, "refresh", false);
      snapshot->status_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - begin).count();
      if (result.ok()) {
        auto status   = parse_status(result.out);
        table.branch  = std::move(status.branch);
        table.entries = std::move(status.entries);
        table.loaded  = true;
        auto counts   = [&](std::vector<std::string> args, std::map<std::string, NumstatEntry>& into) {
          auto r = run_git(*context, cmd(std::move(args)), id, "refresh", false);
          if (!r.ok()) return;
          for (auto& entry : parse_numstat(r.out)) into[entry.path] = std::move(entry);
        };
        if (alive->load()) counts({"diff", "--numstat", "-z", "--no-ext-diff", "--no-renames"}, table.unstaged_counts);
        if (alive->load()) counts({"diff", "--cached", "--numstat", "-z", "--no-ext-diff", "-M"}, table.staged_counts);
      } else {
        table.error = result.started ? result.err : result.spawn_error;
      }
      snapshot->status = std::move(table);
    }
    if ((flags & RefreshRefs) && alive->load()) {
      RefsTable table;
      auto      result = run_git(*context, cmd({"for-each-ref", std::string("--format=") + kRefFormat, "refs/heads", "refs/remotes", "refs/tags"}),
                                 id, "refresh", false);
      if (result.ok()) table.refs = parse_refs(result.out);
      auto head = run_git(*context, cmd({"symbolic-ref", "-q", "HEAD"}), id, "refresh", false);
      if (head.ok()) table.head_ref = trim(head.out);
      auto oid = run_git(*context, cmd({"rev-parse", "--verify", "-q", "HEAD"}), id, "refresh", false);
      if (oid.ok()) table.head_oid = trim(oid.out);
      table.loaded   = result.ok();
      snapshot->refs = std::move(table);
    }
    if ((flags & RefreshConfig) && alive->load()) {
      ConfigTable table;
      auto        result = run_git(*context, cmd({"config", "--list", "-z", "--show-origin", "--show-scope"}), id, "refresh", false);
      if (result.ok()) table.entries = parse_config(result.out);
      table.loaded     = result.ok();
      snapshot->config = std::move(table);
    }
    if ((flags & RefreshStashes) && alive->load()) {
      StashTable table;
      auto       result = run_git(*context, cmd({"stash", "list", std::string("--format=") + kStashFormat}), id, "refresh", false);
      if (result.ok()) table.stashes = parse_stashes(result.out);
      snapshot->stashes = std::move(table);
    }
    auto post = context->post;
    post([weak, alive, flags, snapshot = std::shared_ptr<Snapshot>(std::move(snapshot))]() mutable {
      if (!alive->load()) return;
      if (auto self = weak.lock()) self->apply(std::make_unique<Snapshot>(std::move(*snapshot)), flags);
    });
  });
}

void Repository::apply(std::unique_ptr<Snapshot> snapshot, unsigned flags) {
  bool changed = false;
  if (snapshot->operation) {
    auto& op = *snapshot->operation;
    if (op.kind != _operation.kind || op.step != _operation.step || op.total != _operation.total || op.message != _operation.message) {
      _operation = std::move(op);
      changed    = true;
    }
  }
  if (snapshot->status) {
    auto& s = *snapshot->status;
    s.revision = _status.revision + 1;
    _status    = std::move(s);
    _last_status_ms = snapshot->status_ms;
    changed    = true;
  }
  if (snapshot->refs) {
    auto& r = *snapshot->refs;
    r.revision = _refs.revision + 1;
    _refs      = std::move(r);
    changed    = true;
  }
  if (snapshot->config) {
    auto& c = *snapshot->config;
    c.revision = _config.revision + 1;
    _config    = std::move(c);
    changed    = true;
  }
  if (snapshot->stashes) {
    auto& s = *snapshot->stashes;
    s.revision = _stashes.revision + 1;
    _stashes   = std::move(s);
    changed    = true;
  }
  _refreshing = false;
  if (snapshot->status) refresh_working_diffs();
  // The history follows the references: read again when they moved (or on the first load).
  if (_refs.loaded && ((flags & RefreshHistory) || _history.generation == 0) && refs_signature() != _history_signature) reload_history();
  if (changed) bump();
  if (_pending) start_refresh();
}

std::string Repository::refs_signature() const {
  std::string signature = _refs.head_ref + "\n" + _refs.head_oid + "\n";
  for (const auto& ref : _refs.refs) signature += ref.full + " " + ref.oid + "\n";
  return signature;
}

void Repository::set_history_options(HistoryOptions options) {
  if (options == _history_options) return;
  _history_options = std::move(options);
  reload_history();
}

void Repository::reload_history() {
  if (_history_cancel) _history_cancel->cancel();
  auto cancel        = std::make_shared<CancelToken>();
  _history_cancel    = cancel;
  auto generation    = ++_history_generation;
  _history_signature = refs_signature();
  auto revision      = _history.revision + 1;
  _history           = HistoryTable{};
  _history.loading    = true;
  _history.generation = generation;
  _history.revision   = revision;
  bump();
  const bool has_head = !_refs.head_oid.empty();
  bool       has_refs = has_head;
  for (const auto& ref : _refs.refs)
    if (ref.full.rfind("refs/heads/", 0) == 0 || ref.full.rfind("refs/remotes/", 0) == 0 || ref.full.rfind("refs/tags/", 0) == 0) has_refs = true;
  if (!has_refs) {
    _history.loading  = false;
    _history.complete = true;
    return;
  }
  GitCommand command;
  command.cwd  = _paths.work.empty() ? _paths.git_dir : _paths.work;
  command.args = {"log", std::string("--format=tformat:") + kLogFormat};
  switch (_history_options.order) {
  case HistoryOptions::Order::CommitDate: command.args.push_back("--date-order"); break;
  case HistoryOptions::Order::AuthorDate: command.args.push_back("--author-date-order"); break;
  case HistoryOptions::Order::Topological: command.args.push_back("--topo-order"); break;
  }
  if (_history_options.first_parent) command.args.push_back("--first-parent");
  command.args.push_back("--max-count=" + std::to_string(_history_options.limit));
  if (_history_options.current_only) {
    if (has_head) command.args.push_back("HEAD");
  } else {
    // --exclude applies to the next --branches, --remotes or --tags, with names relative to that namespace.
    for (auto [prefix, option] : {std::pair<const char*, const char*>{"refs/heads/", "--branches"}, {"refs/remotes/", "--remotes"}, {"refs/tags/", "--tags"}}) {
      const std::string p(prefix);
      for (const auto& hidden : _history_options.hidden)
        if (hidden.rfind(p, 0) == 0) command.args.push_back("--exclude=" + hidden.substr(p.size()));
      command.args.push_back(option);
    }
    if (has_head) command.args.push_back("HEAD");
  }
  command.args.push_back("--");
  auto context = _context;
  auto alive   = _alive;
  auto id      = _id;
  auto weak    = std::weak_ptr<Repository>(shared_from_this());
  auto limit   = _history_options.limit;
  // Folded merges: what references point at shows, and what a shown commit names as its first parent (any parent, for an
  // unfolded merge). Children come before parents in every order git gives, so this is known as the commits stream in.
  const bool            fold     = _history_options.fold_merges && !_history_options.first_parent;
  const auto            unfolded = _history_options.unfolded;
  std::set<std::string> tips;
  if (fold) {
    if (has_head) tips.insert(_refs.head_oid);
    for (const auto& ref : _refs.refs) tips.insert(ref.target());
  }
  _history_work.submit([context, alive, id, weak, command, cancel, generation, limit, fold, unfolded, tips] {
    if (!alive->load() || cancel->cancelled()) return;
    std::set<std::string>      wanted;
    GraphLayout                layout;
    std::string                pending;
    std::vector<HistoryCommit> batch;
    auto                       last_flush = std::chrono::steady_clock::now();
    int64_t                    total = 0;
    bool                       first = true;
    auto flush = [&](bool final, std::string error, bool truncated) {
      auto rows = std::make_shared<std::vector<HistoryCommit>>(std::move(batch));
      batch.clear();
      last_flush = std::chrono::steady_clock::now();
      context->post([alive, weak, rows, generation, final, error, truncated] {
        if (!alive->load()) return;
        auto self = weak.lock();
        if (!self || self->_history.generation != generation) return;
        auto& h = self->_history;
        h.commits.reserve(h.commits.size() + rows->size());
        for (auto& row : *rows) {
          h.index.emplace(row.record.oid, int64_t(h.commits.size()));
          h.commits.push_back(std::move(row));
        }
        if (final) {
          h.loading   = false;
          h.complete  = error.empty();
          h.error     = error;
          h.truncated = truncated;
        }
        ++h.revision;
        self->bump();
      });
    };
    auto result = run_git(*context, command, id, "history", false, cancel.get(), [&](std::string_view chunk, bool error) {
      if (error) return;
      pending.append(chunk);
      std::string rest;
      auto        records = parse_log(pending, &rest);
      pending.swap(rest);
      for (auto& record : records) {
        ++total;
        HistoryCommit commit;
        if (fold) {
          if (!tips.count(record.oid) && !wanted.count(record.oid)) continue;
          wanted.erase(record.oid);
          auto parents = record.parents;
          if (parents.size() > 1 && !unfolded.count(record.oid)) {
            commit.folded = true;
            parents.resize(1);
          }
          wanted.insert(parents.begin(), parents.end());
          commit.graph = layout.add(record.oid, parents);
        } else {
          commit.graph = layout.add(record.oid, record.parents);
        }
        commit.record = std::move(record);
        batch.push_back(std::move(commit));
      }
      // The first screen comes quickly; then batches every 200 ms.
      auto now = std::chrono::steady_clock::now();
      if ((first && batch.size() >= 300) || now - last_flush > std::chrono::milliseconds(200)) {
        first = false;
        flush(false, "", false);
      }
    });
    if (cancel->cancelled()) return;
    std::string error;
    if (!result.ok() && !result.cancelled) error = result.started ? result.err : result.spawn_error;
    flush(true, error, total >= limit);
  });
}

const CommitDetail* Repository::commit(const std::string& oid, int against_parent) const {
  auto at = _commits.find(oid + ":" + std::to_string(against_parent));
  return at == _commits.end() ? nullptr : &at->second;
}

void Repository::request_commit(const std::string& oid, int against_parent) {
  auto key = oid + ":" + std::to_string(against_parent);
  if (_commits.count(key) || _commits_pending.count(key) || oid.empty()) return;
  _commits_pending.insert(key);
  auto context = _context;
  auto id      = _id;
  auto cwd     = _paths.work.empty() ? _paths.git_dir : _paths.work;
  auto format  = _paths.object_format;
  background<CommitDetail>(
    [context, id, cwd, oid, against_parent, format] {
      CommitDetail detail;
      GitCommand   show;
      show.cwd    = cwd;
      show.args   = {"show", "-s", std::string("--format=") + kCommitFormat, oid, "--"};
      auto result = run_git(*context, show, id, "commit", false);
      auto parsed = result.ok() ? parse_commit(result.out) : std::nullopt;
      if (!parsed) {
        detail.error = result.started ? (result.err.empty() ? "The commit can't be read" : result.err) : result.spawn_error;
        detail.oid   = oid;
        return detail;
      }
      detail                = std::move(*parsed);
      detail.against_parent = against_parent;
      std::string base;
      if (detail.parents.empty()) base = empty_tree(format);
      else base = detail.parents[size_t(std::clamp(against_parent, 0, int(detail.parents.size()) - 1))];
      GitCommand raw;
      raw.cwd  = cwd;
      raw.args = {"diff-tree", "-r", "-z", "--raw", "-M", "--no-commit-id", base, oid, "--"};
      auto r   = run_git(*context, raw, id, "commit", false);
      if (r.ok()) detail.files = parse_raw(r.out);
      GitCommand numstat = raw;
      numstat.args       = {"diff-tree", "-r", "-z", "--numstat", "-M", "--no-commit-id", base, oid, "--"};
      auto n             = run_git(*context, numstat, id, "commit", false);
      if (n.ok())
        for (auto& entry : parse_numstat(n.out)) detail.counts[entry.path] = std::move(entry);
      detail.loaded = true;
      return detail;
    },
    [this, key](CommitDetail detail) {
      _commits_pending.erase(key);
      _commits[key] = std::move(detail);
      _commit_order.push_back(key);
      while (_commit_order.size() > 300) {
        _commits.erase(_commit_order.front());
        _commit_order.pop_front();
      }
      bump();
    });
}

const DiffDocument* Repository::diff(const std::string& key) const {
  auto at = _diffs.find(key);
  return at == _diffs.end() ? nullptr : &at->second;
}

std::string Repository::request_diff(const DiffRequest& request) {
  auto key = request.key();
  _diff_requests[key] = request;
  if (_diffs_pending.count(key)) return key;
  if (auto at = _diffs.find(key); at != _diffs.end()) {
    // Made with older detail settings (Settings › Git): made again, the old one shown meanwhile.
    if (at->second.detail.generation != detail_generation()) remake_diff(key, request);
    return key;
  }
  _diffs_pending.insert(key);
  auto context = _context;
  auto id      = _id;
  auto work    = _paths.work.empty() ? _paths.git_dir : _paths.work;
  auto format  = _paths.object_format;
  auto limits  = _limits;
  background<DiffDocument>([context, id, work, format, request, limits] { return make_document(*context, id, work, format, request, limits); },
                           [this, key](DiffDocument doc) {
                             _diffs_pending.erase(key);
                             if (!_diff_requests.count(key)) return;
                             _diffs[key]         = std::move(doc);
                             _diff_versions[key] = _next_diff_version++;
                             _diff_order.erase(std::remove(_diff_order.begin(), _diff_order.end(), key), _diff_order.end());
                             _diff_order.push_back(key);
                             while (_diff_order.size() > 400) {
                               _diffs.erase(_diff_order.front());
                               _diff_requests.erase(_diff_order.front());
                               _diff_versions.erase(_diff_order.front());
                               _diff_order.pop_front();
                             }
                             bump();
                           });
  return key;
}

void Repository::refresh_working_diffs() {
  // Working-tree diffs are read again after each status refresh; the old document stays until the new one arrives.
  int count = 0;
  for (auto it = _diff_order.rbegin(); it != _diff_order.rend() && count < 60; ++it) {
    auto request = _diff_requests.find(*it);
    if (request == _diff_requests.end() || !request->second.working_tree() || _diffs_pending.count(*it)) continue;
    ++count;
    remake_diff(*it, request->second);
  }
}

void Repository::remake_diff(const std::string& key, const DiffRequest& request) {
  auto context = _context;
  auto id      = _id;
  auto work    = _paths.work.empty() ? _paths.git_dir : _paths.work;
  auto format  = _paths.object_format;
  auto limits  = _limits;
  _diffs_pending.insert(key);
  background<DiffDocument>([context, id, work, format, request, limits] { return make_document(*context, id, work, format, request, limits); },
                           [this, key](DiffDocument doc) {
                             _diffs_pending.erase(key);
                             if (!_diff_requests.count(key)) return;
                             auto& old = _diffs[key];
                             // The same text can come with other colors (a comment opened above the hunks), or with newer settings.
                             if (old.text == doc.text && old.loaded == doc.loaded && old.too_large == doc.too_large && old.detail.lines == doc.detail.lines &&
                                 old.detail.runs == doc.detail.runs && old.detail.language == doc.detail.language) {
                               old.detail.generation = doc.detail.generation;
                               return;
                             }
                             old                 = std::move(doc);
                             _diff_versions[key] = _next_diff_version++;
                             bump();
                           });
}

void Repository::read(const GitCommand& command, const std::string& purpose, std::function<void(ProcessResult)> done) {
  auto context = _context;
  auto alive   = _alive;
  auto id      = _id;
  _reads.submit([context, alive, id, command, purpose, done = std::move(done)]() mutable {
    if (!alive->load()) return;
    auto result = std::make_shared<ProcessResult>(run_git(*context, command, id, purpose, false));
    context->post([alive, done = std::move(done), result] {
      if (alive->load() && done) done(std::move(*result));
    });
  });
}

void Repository::action(const std::string& name, ActionSteps steps, std::function<void(ActionResult)> done, unsigned refresh_after) {
  ++_changes_running;
  bump();
  auto context = _context;
  auto alive   = _alive;
  auto id      = _id;
  auto paths   = _paths;
  auto weak    = std::weak_ptr<Repository>(shared_from_this());
  _writes.submit([context, alive, id, paths, weak, name, steps = std::move(steps), done = std::move(done), refresh_after]() mutable {
    if (!alive->load()) return;
    ActionResult result;
    try {
      result = steps(*context, paths, id);
    } catch (const std::exception& e) {
      result.ok      = false;
      result.kind    = ErrorKind::Unknown;
      result.message = name + ": " + e.what();
    }
    auto shared = std::make_shared<ActionResult>(std::move(result));
    context->post([alive, weak, done = std::move(done), shared, refresh_after] {
      if (!alive->load()) return;
      auto self = weak.lock();
      if (!self) return;
      --self->_changes_running;
      self->refresh(refresh_after);
      self->bump();
      if (done) done(std::move(*shared));
    });
  });
}

void Repository::change(GitCommand command, const std::string& purpose, std::function<void(ProcessResult)> done, unsigned refresh_after) {
  ++_changes_running;
  bump();
  auto context = _context;
  auto alive   = _alive;
  auto id      = _id;
  auto weak    = std::weak_ptr<Repository>(shared_from_this());
  command.read = false;
  _writes.submit([context, alive, id, weak, command = std::move(command), purpose, done = std::move(done), refresh_after]() mutable {
    if (!alive->load()) return;
    auto result = std::make_shared<ProcessResult>(run_git(*context, command, id, purpose, true));
    context->post([alive, weak, done = std::move(done), result, refresh_after] {
      if (!alive->load()) return;
      auto self = weak.lock();
      if (!self) return;
      --self->_changes_running;
      self->refresh(refresh_after);
      self->bump();
      if (done) done(std::move(*result));
    });
  });
}

}  // namespace fcgit
