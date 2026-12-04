#include "editor_manager.hpp"
#include "remote_fs.hpp"
#include "runtime_paths.hpp"
#include "settings.hpp"
#include "shutdown_signal.hpp"
#include <boost/json.hpp>
#include <fstream>
#include <map>

#include <boost/filesystem.hpp>

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <cstdio>
#include <memory>
#include <sstream>
#include <string>
#include <vector>

#if defined(__unix__) || defined(__APPLE__)
#include <sys/wait.h>
#include <sys/file.h>
#include <fcntl.h>
#include <spawn.h>
#include <signal.h>
#include <unistd.h>
#include <thread>
extern char** environ;
#endif

#ifndef FC_FRESH_DEFAULT_BIN
#define FC_FRESH_DEFAULT_BIN "fresh"
#endif

namespace {

double now_seconds() {
  using clock = std::chrono::steady_clock;
  static const auto t0 = clock::now();
  const auto        dt = clock::now() - t0;
  return std::chrono::duration<double>(dt).count();
}

std::string shell_escape(const std::string& input) {
  std::string out;
  out.reserve(input.size() + 8);
  out.push_back('\'');
  for (char c : input) {
    if (c == '\'') out += "'\\''";
    else out.push_back(c);
  }
  out.push_back('\'');
  return out;
}

int decode_exit_code(int system_result) {
  if (system_result == -1) return -1;
#if defined(__unix__) || defined(__APPLE__)
  if (WIFEXITED(system_result)) return WEXITSTATUS(system_result);
  if (WIFSIGNALED(system_result)) return 128 + WTERMSIG(system_result);
#endif
  return system_result;
}

}  // namespace

EditorManager::EditorManager(RunForeground run_foreground, StatusSink status_sink)
    : _run_foreground(std::move(run_foreground)), _status_sink(std::move(status_sink)) {}

void EditorManager::set_run_foreground(RunForeground run_foreground) {
  _run_foreground = std::move(run_foreground);
}

void EditorManager::set_status_sink(StatusSink status_sink) {
  _status_sink = std::move(status_sink);
}

void EditorManager::set_binary_override(std::string path) {
  _binary_override = std::move(path);
}

const std::string& EditorManager::binary_override() const {
  return _binary_override;
}

std::string EditorManager::resolved_binary() const {
  if (!_binary_override.empty()) return normalize_tool_reference(_binary_override);

  if (const char* env_bin = std::getenv("FC_FRESH_BIN")) {
    if (*env_bin) return normalize_tool_reference(env_bin);
  }

  return bundled_tool_reference(FC_FRESH_DEFAULT_BIN);
}

void EditorManager::set_last_session_id(std::string id) {
  if (_last_session_id != id) _sessions.clear();
  _last_session_id = std::move(id);
  if (!_last_session_id.empty() && !find_session(_last_session_id)) {
    _sessions.push_back({_last_session_id, "Editor", boost::filesystem::current_path(), now_seconds(), true});
  }
}

void EditorManager::set_session_store(Filepath path) {
  _session_store = std::move(path);
  _session_store_error.clear();
  try {
    if (!boost::filesystem::exists(_session_store)) return;
    std::ifstream in(_session_store.string());
    if (!in || boost::filesystem::file_size(_session_store) > 65536) throw std::runtime_error("Cannot read editor session record");
    auto record = boost::json::parse(std::string(std::istreambuf_iterator<char>(in), {})).as_object();
    if (record.at("version").as_int64() != 1) throw std::runtime_error("Unsupported editor session record");
    auto id = std::string(record.at("id").as_string());
    if (id.empty() || id.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_") != std::string::npos)
      throw std::runtime_error("Invalid editor session identity");
    set_last_session_id(id);
    auto cwd = Filepath(std::string(record.at("cwd").as_string()));
    if (!cwd.is_absolute()) throw std::runtime_error("Invalid editor working directory");
    find_session(id)->cwd = cwd;
  } catch (const std::exception& e) {
    _session_store_error = e.what();
    report_status(_session_store_error + "; editor session record retained");
  }
}

bool EditorManager::persist_session(std::string& error) const {
  if (!_session_store_error.empty()) { error = _session_store_error; return false; }
  if (_session_store.empty()) return true;
  const auto* session = find_session(_last_session_id);
  if (!session) { error = "No editor session to checkpoint"; return false; }
  try {
    SettingsStore::atomic_write(_session_store, boost::json::serialize(boost::json::object{
      {"version",1}, {"id",session->id}, {"cwd",boost::filesystem::absolute(session->cwd).native()}}) + "\n");
    return true;
  } catch (const std::exception& e) { error = "Editor checkpoint failed: " + std::string(e.what()); return false; }
}

const std::string& EditorManager::last_session_id() const {
  return _last_session_id;
}

std::vector<EditorSessionInfo> EditorManager::sessions() const {
  return _sessions;
}

void EditorManager::report_status(const std::string& text) const {
  if (_status_sink) _status_sink(text);
}

EditorSessionInfo* EditorManager::find_session(const std::string& id) {
  auto it = std::find_if(_sessions.begin(), _sessions.end(), [&id](const EditorSessionInfo& s) { return s.id == id; });
  return it == _sessions.end() ? nullptr : &(*it);
}

const EditorSessionInfo* EditorManager::find_session(const std::string& id) const {
  auto it = std::find_if(_sessions.begin(), _sessions.end(), [&id](const EditorSessionInfo& s) { return s.id == id; });
  return it == _sessions.end() ? nullptr : &(*it);
}

std::string EditorManager::pretty_name_for_dir(const Filepath& directory) const {
  std::string name = directory.filename().native();
  if (name.empty()) name = directory.native();
  if (name.empty()) name = "session";
  return name;
}

std::string EditorManager::create_session_id(const Filepath& directory) {
  std::ostringstream ss;
  ss << "fc-" << boost::filesystem::unique_path("%%%%%%%%-%%%%%%%%-%%%%%%%%").native();
  std::string out = ss.str();
  for (char& c : out) {
    const bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_';
    if (!ok) c = '-';
  }
  return out;
}

namespace {
std::string shell_command(const Filepath& cwd, const std::vector<std::string>& args) {
  std::ostringstream cmd;
  boost::system::error_code ec;
  const auto working = boost::filesystem::is_directory(cwd, ec) && !ec ? cwd : boost::filesystem::current_path();
  cmd << "cd " << shell_escape(working.native()) << " && ";
  cmd << "exec ";
  for (size_t i = 0; i < args.size(); ++i) {
    if (i > 0) cmd << " ";
    cmd << shell_escape(args[i]);
  }
  return cmd.str();
}
}  // namespace

// Runs one Fresh command through /bin/sh and waits for it. Touches no member
// state, so a caller may run it on any thread.
int EditorManager::spawn_and_wait(const Filepath& cwd, const std::vector<std::string>& args, const std::vector<std::string>& environment,
                                  bool interactive, std::FILE* capture, int timeout_seconds) {
  if (args.empty()) return -1;
#if defined(__unix__) || defined(__APPLE__)
  auto command = shell_command(cwd, args);
  char* argv[] = {const_cast<char*>("/bin/sh"), const_cast<char*>("-c"), command.data(), nullptr};
  posix_spawnattr_t attrs;
  if (posix_spawnattr_init(&attrs)) return -1;
  posix_spawn_file_actions_t actions;
  if (posix_spawn_file_actions_init(&actions)) {
    posix_spawnattr_destroy(&attrs);
    return -1;
  }
  int setup_error = 0;
  if (!interactive) {
    // Fresh may attach automatically after starting a daemon when stdin is
    // a terminal. Only the explicit foreground attachment may own FC's tty.
    setup_error = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    if (!setup_error) setup_error = posix_spawnattr_setpgroup(&attrs, 0);
    if (!setup_error) setup_error = posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETPGROUP);
  }
  if (capture && !setup_error) {
    fcntl(fileno(capture), F_SETFD, FD_CLOEXEC);
    setup_error = posix_spawn_file_actions_adddup2(&actions, fileno(capture), STDOUT_FILENO);
    if (!setup_error) setup_error = posix_spawn_file_actions_adddup2(&actions, fileno(capture), STDERR_FILENO);
  }
  pid_t child;
  auto copy = environment;
  std::vector<char*> envp;
  for (auto& e : copy) envp.push_back(e.data());
  envp.push_back(nullptr);
  int rc = setup_error ? setup_error : posix_spawn(&child, "/bin/sh", &actions, &attrs, argv, envp.data());
  posix_spawn_file_actions_destroy(&actions);
  posix_spawnattr_destroy(&attrs);
  if (rc) return rc;
  auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(timeout_seconds);
  int status = 0;
  for (;;) {
    auto done = waitpid(child, &status, WNOHANG);
    if (done == child) return decode_exit_code(status);
    if (done < 0 && errno != EINTR) return -1;
    if (shutdown_requested()) {
      // The backend is in its own session. Stop only this owned attachment.
      kill(child, SIGTERM);
      auto stop = std::chrono::steady_clock::now() + std::chrono::seconds(1);
      while (waitpid(child, &status, WNOHANG) == 0 && std::chrono::steady_clock::now() < stop)
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
      if (waitpid(child, &status, WNOHANG) == 0) { kill(child, SIGKILL); while (waitpid(child, &status, 0) < 0 && errno == EINTR) {} }
      return 0;
    }
    if (!interactive && std::chrono::steady_clock::now() >= deadline) {
      kill(-child, SIGKILL);
      while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
      return 124;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
  }
#else
  (void)environment; (void)interactive; (void)capture; (void)timeout_seconds;
  return decode_exit_code(std::system(shell_command(cwd, args).c_str()));
#endif
}

namespace {
// Up to 8 KiB of what a command printed, without trailing newlines.
std::string read_capture(std::FILE* capture) {
  std::rewind(capture);
  char buffer[8192];
  const auto size = std::fread(buffer, 1, sizeof(buffer), capture);
  std::string out(buffer, size);
  while (!out.empty() && (out.back() == '\n' || out.back() == '\r')) out.pop_back();
  return out;
}
}  // namespace

int EditorManager::run_command(const Filepath& cwd, const std::vector<std::string>& args, bool interactive, std::string* diagnostic,
                               int timeout_seconds) const {
  if (args.empty()) return -1;
  std::unique_ptr<FILE, decltype(&std::fclose)> capture(diagnostic ? std::tmpfile() : nullptr, &std::fclose);
  if (diagnostic) {
    diagnostic->clear();
    if (!capture) { *diagnostic = "Cannot capture the editor restart result"; return -1; }
  }
  const auto environment = this->environment();
  const auto runner = [&]() -> int { return spawn_and_wait(cwd, args, environment, interactive, capture.get(), timeout_seconds); };
  if (interactive && _run_foreground) {
    return _run_foreground(runner);
  }
  const int rc = runner();
  if (capture) *diagnostic = read_capture(capture.get());
  return rc;
}

void EditorManager::touch_session(const std::string& id, bool alive) {
  if (auto* session = find_session(id)) {
    session->last_used_ts = now_seconds();
    session->alive        = alive;
    _last_session_id      = id;
  }
}

std::vector<std::string> EditorManager::environment() const {
  auto replaced = [this](std::string_view entry) {
    if (entry.find("FC_EDITOR_SWITCH_KEY=") == 0) return true;
    for (const auto& extra : _extra_environment) {
      auto name = std::string_view(extra).substr(0, extra.find('=') + 1);
      if (!name.empty() && entry.find(name) == 0) return true;
    }
    return false;
  };
  std::vector<std::string> out;
  for (char** e = environ; *e; ++e)
    if (!replaced(*e)) out.emplace_back(*e);
  out.push_back("FC_EDITOR_SWITCH_KEY=" + _switch_key);
  out.insert(out.end(), _extra_environment.begin(), _extra_environment.end());
  return out;
}

// Starts the session if needed and returns where it serves its scene, or "" when
// it serves none (an older Fresh, or a build without the scene channel).
std::string EditorManager::scene_socket(const EditorSessionInfo& session, int* exit_code, std::string* diagnostic) {
  std::string output;
  const int rc = run_command(session.cwd, {resolved_binary(), "--cmd", "session", "ensure", session.id}, false, &output);
  if (exit_code) *exit_code = rc;
  if (diagnostic) *diagnostic = output;
  if (rc != 0) return {};
  // Fresh prints one JSON line; anything before it is log output.
  auto start = output.rfind("\n{");
  try {
    auto record = boost::json::parse(start == std::string::npos ? output : output.substr(start + 1)).as_object();
    if (auto* scene = record.if_contains("scene"); scene && scene->is_string()) return std::string(scene->as_string());
  } catch (const std::exception&) {
  }
  return {};
}

bool EditorManager::attach_session(const std::string& id, std::string& error) {
  EditorSessionInfo* session = find_session(id);
  if (!session) {
    error = "Unknown editor session: " + id;
    return false;
  }

  _last_session_id = id;
  if (!persist_session(error)) return false;
  if (_attach_handler) {
    boost::system::error_code ec;
    auto cwd = boost::filesystem::is_directory(session->cwd, ec) && !ec ? session->cwd : boost::filesystem::current_path();
    if (_scene_attach) {
      int rc = 0;
      std::string output;
      auto socket = scene_socket(*session, &rc, &output);
      // 22: the backend runs but won't complete a handshake. A terminal attach
      // would fail the same way, so say so and let FC offer a restart.
      _last_unresponsive = rc == 22;
      if (_last_unresponsive) {
        error = output.empty() ? "The editor is not responding; restart the editor backend" : output;
        report_status(error);
        return false;
      }
      if (!socket.empty()) {
        if (!_attach_handler({cwd, {}, environment(), socket}, error)) return false;
        touch_session(session->id, true);
        return true;
      }
    }
    if (!_attach_handler({cwd, {resolved_binary(), "-a", session->id}, environment(), {}}, error)) return false;
    touch_session(session->id, true);
    return true;
  }
  const int rc = run_command(session->cwd, {resolved_binary(), "-a", session->id}, true);
  if (rc != 0) {
    session->alive = false;
    error          = "Failed to attach session '" + session->id + "' (exit " + std::to_string(rc) + ")";
    report_status(error);
    return false;
  }

  touch_session(session->id, true);
  return true;
}

bool EditorManager::ensure_session(const Filepath& initial_directory, std::string& error) {
  struct Lock { int fd = -1; ~Lock() { if (fd >= 0) ::close(fd); } } lock;
  try {
    if (!_session_store_error.empty()) { error = _session_store_error; return false; }
    if (!_session_store.empty()) {
      boost::filesystem::create_directories(_session_store.parent_path());
      auto path = _session_store.native() + ".lock";
      lock.fd = ::open(path.c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
      if (lock.fd < 0) throw std::runtime_error("Cannot lock editor identity");
      auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(2);
      while (::flock(lock.fd, LOCK_EX | LOCK_NB) != 0) {
        if ((errno != EWOULDBLOCK && errno != EINTR) || std::chrono::steady_clock::now() >= deadline)
          throw std::runtime_error("Editor identity is busy; try again");
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
      }
      // Another FC launch may have established the shared identity since startup.
      set_session_store(_session_store);
      if (!_session_store_error.empty()) { error = _session_store_error; return false; }
    }
    if (_last_session_id.empty()) {
      boost::system::error_code ec;
      auto cwd = boost::filesystem::is_directory(initial_directory, ec) && !ec
        ? boost::filesystem::absolute(initial_directory) : boost::filesystem::current_path();
      auto id = create_session_id(cwd);
      _sessions.clear();
      _sessions.push_back({id, pretty_name_for_dir(cwd), cwd, now_seconds(), true});
      _last_session_id = id;
    }
    return persist_session(error);
  } catch (const std::exception& e) { error = e.what(); return false; }
}

bool EditorManager::open_directory(const Filepath& directory, std::string& error) {
  _last_unresponsive = false;
  boost::system::error_code ec;
  if (!is_remote(directory) && (!boost::filesystem::is_directory(directory, ec) || ec)) {
    error = "Not a directory: " + directory.native();
    return false;
  }
  return route_location(directory, {}, error) && attach_session(_last_session_id, error);
}

bool EditorManager::route_location(const Filepath &directory, const std::vector<Filepath> &files,
                                   std::string &error) {
  if (!ensure_session(directory, error))
    return false;
  auto *session = find_session(_last_session_id);
  auto location = Location::decode(directory.native());
  std::vector<std::string> args{resolved_binary(),
                                "--cmd",
                                "session",
                                "open-location",
                                session->id,
                                location.remote() ? location.ssh : "-",
                                location.remote() ? location.local.native()
                                                  : boost::filesystem::absolute(directory).native(),
                                location.remote() ? RemoteFS::control_path(location.ssh) : "-"};
  for (auto &file : files)
    args.push_back(Location::decode(file.native()).local.native());
  int rc = run_command(session->cwd, args, false, &error);
  _last_unresponsive = rc == 22;
  if (rc) {
    if (error.empty())
      error = "Editor location open failed (exit " + std::to_string(rc) + ")";
    return false;
  }
  return true;
}

bool EditorManager::switch_to_editor(const Filepath& initial_directory, std::string& error) {
  _last_unresponsive = false;
  if (!ensure_session(initial_directory, error)) return false;
  return attach_session(_last_session_id, error);
}

bool EditorManager::restart_command(const Filepath& initial_directory, bool allow_legacy_checkpoint, RestartCommand& command, std::string& error) {
  error.clear();
  if (!ensure_session(initial_directory, error)) return false;
  auto* session = find_session(_last_session_id);
  if (!session) { error = "No editor session to restart"; return false; }
  // Restart Editor Backend is an explicit request: a backend that is frozen,
  // out of descriptors or shared is stopped anyway (Fresh signals only a
  // process it has verified is this session's backend).
  command.cwd  = session->cwd;
  command.args = {resolved_binary(), "--cmd", "session", "prepare-restart", session->id, "--force"};
  if (allow_legacy_checkpoint) command.args.push_back("--allow-legacy-checkpoint");
  command.environment = environment();
  return true;
}

int EditorManager::run_restart_command(const RestartCommand& command, std::string& output) {
  std::unique_ptr<FILE, decltype(&std::fclose)> capture(std::tmpfile(), &std::fclose);
  if (!capture) { output = "Cannot capture the editor restart result"; return -1; }
  const int rc = spawn_and_wait(command.cwd, command.args, command.environment, false, capture.get(), kRestartTimeoutSeconds);
  output = read_capture(capture.get());
  return rc;
}

EditorManager::RestartResult EditorManager::finish_restart(int rc, const std::string& output, bool allow_legacy_checkpoint, std::string& error,
                                                           RestartReport* report) {
  error.clear();
  if (rc == 20 && !allow_legacy_checkpoint) return RestartResult::NeedsLegacyConfirmation;
  if (rc != 0) {
    error = output.empty() ? "Editor restart failed (exit " + std::to_string(rc) + ")" : output;
    return RestartResult::Failed;
  }
  // `--force` prints one JSON line: {"forced":bool,"checkpoint":"…"}.
  if (report) {
    auto start = output.rfind('{');
    try {
      auto record = boost::json::parse(start == std::string::npos ? output : output.substr(start)).as_object();
      report->forced = record.at("forced").as_bool();
      report->checkpoint = std::string(record.at("checkpoint").as_string());
    } catch (const std::exception&) {
      *report = RestartReport{};
    }
  }
  if (auto* session = find_session(_last_session_id)) session->alive = false;
  _last_unresponsive = false;
  return RestartResult::Ready;
}

EditorManager::RestartResult EditorManager::prepare_restart(const Filepath& initial_directory, bool allow_legacy_checkpoint, std::string& error,
                                                            RestartReport* report) {
  RestartCommand command;
  if (!restart_command(initial_directory, allow_legacy_checkpoint, command, error)) return RestartResult::Failed;
  std::string output;
  const int rc = run_restart_command(command, output);
  return finish_restart(rc, output, allow_legacy_checkpoint, error, report);
}

void EditorManager::stop_for_quit() const {
#if defined(__unix__) || defined(__APPLE__)
  const auto* session = find_session(_last_session_id);
  if (!session) return;
  // Detached in its own session with no output: it outlives FC, and FC's exit
  // never waits for it. Another attached client (a terminal FC, `fresh -a`)
  // keeps the backend running (--unless-shared).
  auto command = shell_command(session->cwd, {resolved_binary(), "--cmd", "session", "prepare-restart", session->id, "--force", "--unless-shared"});
  char* argv[] = {const_cast<char*>("/bin/sh"), const_cast<char*>("-c"), command.data(), nullptr};
  posix_spawnattr_t attrs;
  if (posix_spawnattr_init(&attrs)) return;
  posix_spawn_file_actions_t actions;
  if (posix_spawn_file_actions_init(&actions)) { posix_spawnattr_destroy(&attrs); return; }
  int setup_error = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
  if (!setup_error) setup_error = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
  if (!setup_error) setup_error = posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
#if defined(POSIX_SPAWN_SETSID)
  if (!setup_error) setup_error = posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETSID);
#else
  if (!setup_error) setup_error = posix_spawnattr_setpgroup(&attrs, 0);
  if (!setup_error) setup_error = posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETPGROUP);
#endif
  auto environment = this->environment();
  std::vector<char*> envp;
  for (auto& e : environment) envp.push_back(e.data());
  envp.push_back(nullptr);
  pid_t child;
  if (!setup_error) posix_spawn(&child, "/bin/sh", &actions, &attrs, argv, envp.data());
  posix_spawn_file_actions_destroy(&actions);
  posix_spawnattr_destroy(&attrs);
#endif
}

bool EditorManager::open_files_in_last_session(const std::vector<Filepath>& files, std::string& error) {
  _last_unresponsive = false;
  std::vector<Filepath> normalized;
  normalized.reserve(files.size());

  for (const auto& f : files) {
    if (f.empty()) continue;
    if (is_remote(f)) {
      normalized.push_back(normalize_location(f));
      continue;
    }
    Filepath p = f;
    if (p.is_relative()) {
      boost::system::error_code cwd_ec;
      const auto cwd = boost::filesystem::current_path(cwd_ec);
      if (!cwd_ec.failed()) p = cwd / p;
    }
    boost::system::error_code can_ec;
    const Filepath canonical = boost::filesystem::canonical(p, can_ec);
    normalized.push_back(can_ec.failed() ? p : canonical);
  }

  if (normalized.empty()) {
    error = "No file selected for editor open";
    return false;
  }

  if (!ensure_session(normalized.front().parent_path(), error)) return false;
  const auto session_id = _last_session_id;

  EditorSessionInfo* session = find_session(session_id);
  if (!session) {
    error = "Failed to resolve editor session";
    return false;
  }

  for (const auto &file : normalized) {
    _opened.erase(std::remove(_opened.begin(), _opened.end(), file), _opened.end());
    _opened.push_back(file);
  }
  if (_opened.size() > 200)
    _opened.erase(_opened.begin(), _opened.begin() + long(_opened.size() - 200));
  std::map<std::string, std::vector<Filepath>> groups;
  for (auto &file : normalized)
    groups[Location::decode(file.native()).ssh].push_back(file);
  for (auto &[host, paths] : groups) {
    auto root = host.empty() ? session->cwd : Location::decode("ssh://" + host + "/").resource();
    if (!route_location(root, paths, error))
      return false;
  }

  return attach_session(session->id, error);
}

bool EditorManager::switch_next(std::string& error) {
  if (_last_session_id.empty()) { error = "No editor session available"; return false; }
  return switch_to_editor({}, error);
}

bool EditorManager::switch_prev(std::string& error) { return switch_next(error); }
