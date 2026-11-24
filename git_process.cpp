#include "git_process.hpp"

#include <cerrno>
#include <csignal>
#include <cstring>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <map>

extern char** environ;

namespace fcgit {
namespace {

using Clock = std::chrono::steady_clock;

struct Fd {
  int fd = -1;
  Fd() = default;
  explicit Fd(int f) : fd(f) {}
  Fd(const Fd&) = delete;
  Fd& operator=(const Fd&) = delete;
  ~Fd() { reset(); }
  void reset() {
    if (fd >= 0) ::close(fd);
    fd = -1;
  }
};

bool make_pipe(int fds[2]) {
  if (::pipe(fds) != 0) return false;
  for (int i = 0; i < 2; ++i) ::fcntl(fds[i], F_SETFD, FD_CLOEXEC);
  return true;
}

void set_nonblocking(int fd) { ::fcntl(fd, F_SETFL, ::fcntl(fd, F_GETFL) | O_NONBLOCK); }

std::vector<std::string> child_environment(const ProcessSpec& spec) {
  std::map<std::string, std::string> env;
  for (char** e = environ; e && *e; ++e) {
    std::string entry(*e);
    auto        eq = entry.find('=');
    if (eq == std::string::npos) continue;
    env[entry.substr(0, eq)] = entry.substr(eq + 1);
  }
  for (const auto& name : spec.unset) env.erase(name);
  for (const auto& [name, value] : spec.set) env[name] = value;
  std::vector<std::string> out;
  out.reserve(env.size());
  for (auto& [name, value] : env) out.push_back(name + "=" + value);
  return out;
}

std::string lookup(const std::vector<std::string>& env, const std::string& name) {
  const std::string prefix = name + "=";
  for (const auto& entry : env)
    if (entry.compare(0, prefix.size(), prefix) == 0) return entry.substr(prefix.size());
  return {};
}

}  // namespace

void CancelToken::cancel() {
  int pgid = 0;
  {
    std::lock_guard lock(_mutex);
    _cancelled = true;
    pgid       = _pgid;
  }
  if (pgid > 0) ::kill(-pgid, SIGTERM);
}

void CancelToken::attach(int pgid) {
  bool already = false;
  {
    std::lock_guard lock(_mutex);
    _pgid   = pgid;
    already = _cancelled.load();
  }
  if (already && pgid > 0) ::kill(-pgid, SIGTERM);
}

void CancelToken::detach() {
  std::lock_guard lock(_mutex);
  _pgid = 0;
}

std::string find_on_path(const std::string& name, const std::string& path_value) {
  if (name.empty()) return {};
  if (name.find('/') != std::string::npos) return ::access(name.c_str(), X_OK) == 0 ? name : std::string();
  size_t start = 0;
  while (start <= path_value.size()) {
    auto        end = path_value.find(':', start);
    std::string dir = path_value.substr(start, end == std::string::npos ? std::string::npos : end - start);
    if (!dir.empty()) {
      std::string candidate = dir + "/" + name;
      struct stat st {};
      if (::stat(candidate.c_str(), &st) == 0 && S_ISREG(st.st_mode) && ::access(candidate.c_str(), X_OK) == 0) return candidate;
    }
    if (end == std::string::npos) break;
    start = end + 1;
  }
  return {};
}

ProcessResult run_process(const ProcessSpec& spec, CancelToken* cancel, const OutputSink& sink) {
  ProcessResult result;
  const auto    begin = Clock::now();
  auto          finish = [&] {
    result.ms = std::chrono::duration<double, std::milli>(Clock::now() - begin).count();
    return result;
  };
  if (spec.argv.empty()) {
    result.spawn_error = "no program given";
    return finish();
  }
  auto env     = child_environment(spec);
  auto program = find_on_path(spec.argv[0], lookup(env, "PATH"));
  if (program.empty()) {
    result.spawn_error = spec.argv[0] + ": not found";
    return finish();
  }

  int out_pipe[2], err_pipe[2], in_pipe[2] = {-1, -1};
  if (!make_pipe(out_pipe)) {
    result.spawn_error = std::string("pipe: ") + std::strerror(errno);
    return finish();
  }
  Fd out_read(out_pipe[0]), out_write(out_pipe[1]);
  if (!make_pipe(err_pipe)) {
    result.spawn_error = std::string("pipe: ") + std::strerror(errno);
    return finish();
  }
  Fd err_read(err_pipe[0]), err_write(err_pipe[1]);
  Fd in_read, in_write;
  if (spec.feed_input) {
    if (!make_pipe(in_pipe)) {
      result.spawn_error = std::string("pipe: ") + std::strerror(errno);
      return finish();
    }
    in_read.fd  = in_pipe[0];
    in_write.fd = in_pipe[1];
  }

  posix_spawn_file_actions_t actions;
  posix_spawn_file_actions_init(&actions);
  if (spec.feed_input) posix_spawn_file_actions_adddup2(&actions, in_read.fd, STDIN_FILENO);
  else posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
  posix_spawn_file_actions_adddup2(&actions, out_write.fd, STDOUT_FILENO);
  posix_spawn_file_actions_adddup2(&actions, err_write.fd, STDERR_FILENO);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  // The replacement without _np needs macOS 26; the app supports macOS 14.
  if (!spec.cwd.empty()) posix_spawn_file_actions_addchdir_np(&actions, spec.cwd.c_str());
#pragma clang diagnostic pop

  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  short flags = POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF;
#ifdef POSIX_SPAWN_SETSID
  // A session of its own: no controlling terminal, so ssh and git can't prompt on the
  // terminal the app was started from, and the child's group is ours to signal.
  flags |= POSIX_SPAWN_SETSID;
#else
  flags |= POSIX_SPAWN_SETPGROUP;
  posix_spawnattr_setpgroup(&attr, 0);
#endif
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
  flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#endif
  posix_spawnattr_setflags(&attr, flags);
  sigset_t none, defaults;
  sigemptyset(&none);
  posix_spawnattr_setsigmask(&attr, &none);
  sigemptyset(&defaults);
  for (int sig : {SIGPIPE, SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGCHLD}) sigaddset(&defaults, sig);
  posix_spawnattr_setsigdefault(&attr, &defaults);

  std::vector<char*> argv;
  argv.reserve(spec.argv.size() + 1);
  for (const auto& a : spec.argv) argv.push_back(const_cast<char*>(a.c_str()));
  argv.push_back(nullptr);
  std::vector<char*> envp;
  envp.reserve(env.size() + 1);
  for (auto& e : env) envp.push_back(e.data());
  envp.push_back(nullptr);

  pid_t pid    = 0;
  int   status = ::posix_spawn(&pid, program.c_str(), &actions, &attr, argv.data(), envp.data());
  posix_spawn_file_actions_destroy(&actions);
  posix_spawnattr_destroy(&attr);
  if (status != 0) {
    result.spawn_error = program + ": " + std::strerror(status);
    return finish();
  }
  result.started = true;
  if (cancel) cancel->attach(pid);
  out_write.reset();
  err_write.reset();
  in_read.reset();
  set_nonblocking(out_read.fd);
  set_nonblocking(err_read.fd);
  size_t written = 0;
  if (in_write.fd >= 0) {
#ifdef F_SETNOSIGPIPE
    ::fcntl(in_write.fd, F_SETNOSIGPIPE, 1);
#endif
    set_nonblocking(in_write.fd);
    if (spec.input.empty()) in_write.reset();
  }

  bool                    reaped = false, stopping = false;
  int                     wait_status = 0;
  Clock::time_point       stop_sent{}, reaped_at{};
  char                    buffer[65536];
  while (true) {
    if (!reaped) {
      pid_t done = ::waitpid(pid, &wait_status, WNOHANG);
      if (done == pid) {
        reaped    = true;
        reaped_at = Clock::now();
        in_write.reset();
      }
    }
    if (out_read.fd < 0 && err_read.fd < 0 && reaped) break;
    // A grandchild that keeps a pipe open must not hold the result forever.
    if (reaped && Clock::now() - reaped_at > std::chrono::milliseconds(500)) break;

    const bool cancelled = cancel && cancel->cancelled();
    const bool expired   = spec.timeout.count() > 0 && Clock::now() - begin > spec.timeout;
    if (!reaped && (cancelled || expired)) {
      if (!stopping) {
        stopping          = true;
        stop_sent         = Clock::now();
        result.cancelled  = cancelled;
        result.timed_out  = expired && !cancelled;
        ::kill(-pid, SIGTERM);
      } else if (Clock::now() - stop_sent > std::chrono::seconds(2)) {
        ::kill(-pid, SIGKILL);
      }
    }

    pollfd fds[3];
    int    count = 0;
    int    out_index = -1, err_index = -1, in_index = -1;
    if (out_read.fd >= 0) { out_index = count; fds[count++] = {out_read.fd, POLLIN, 0}; }
    if (err_read.fd >= 0) { err_index = count; fds[count++] = {err_read.fd, POLLIN, 0}; }
    if (in_write.fd >= 0) { in_index = count; fds[count++] = {in_write.fd, POLLOUT, 0}; }
    int ready = count ? ::poll(fds, count, 50) : (::usleep(20000), 0);
    if (ready < 0 && errno != EINTR) break;
    auto drain = [&](int index, Fd& fd, std::string& into, bool error) {
      if (index < 0 || !(fds[index].revents & (POLLIN | POLLHUP | POLLERR))) return;
      while (true) {
        auto n = ::read(fd.fd, buffer, sizeof buffer);
        if (n > 0) {
          into.append(buffer, size_t(n));
          if (sink) sink(std::string_view(buffer, size_t(n)), error);
          continue;
        }
        if (n == 0 || (errno != EAGAIN && errno != EINTR)) fd.reset();
        break;
      }
    };
    if (ready > 0) {
      drain(out_index, out_read, result.out, false);
      drain(err_index, err_read, result.err, true);
      if (in_index >= 0 && in_write.fd >= 0 && (fds[in_index].revents & (POLLOUT | POLLERR | POLLHUP))) {
        if (fds[in_index].revents & (POLLERR | POLLHUP)) {
          in_write.reset();
        } else {
#ifndef F_SETNOSIGPIPE
          // Without a per-descriptor switch, a child that closed its input must not kill us with SIGPIPE.
          sigset_t pipe_set, previous;
          sigemptyset(&pipe_set);
          sigaddset(&pipe_set, SIGPIPE);
          pthread_sigmask(SIG_BLOCK, &pipe_set, &previous);
#endif
          auto n = ::write(in_write.fd, spec.input.data() + written, spec.input.size() - written);
#ifndef F_SETNOSIGPIPE
          if (n < 0 && errno == EPIPE) {
            timespec zero{0, 0};
            sigtimedwait(&pipe_set, nullptr, &zero);
          }
          pthread_sigmask(SIG_SETMASK, &previous, nullptr);
#endif
          if (n > 0) written += size_t(n);
          else if (n < 0 && errno != EAGAIN && errno != EINTR) in_write.reset();
          if (written >= spec.input.size()) in_write.reset();
        }
      }
    }
  }
  if (!reaped) {
    // Pipes closed but the process lingers: wait for it (it was told to stop when cancelled).
    while (::waitpid(pid, &wait_status, 0) < 0 && errno == EINTR) {
    }
  }
  if (cancel) cancel->detach();
  if (WIFEXITED(wait_status)) result.exit_code = WEXITSTATUS(wait_status);
  else if (WIFSIGNALED(wait_status)) result.signal = WTERMSIG(wait_status);
  return finish();
}

}  // namespace fcgit
