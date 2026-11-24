#pragma once

// Running a program with an argument list, never through a shell: the Git
// view's only way to start `git` (spec 20.1). The child gets its own process
// group, so cancelling reaches the processes it starts (hooks, ssh); both
// output streams are captured as bytes.

#include <atomic>
#include <chrono>
#include <functional>
#include <mutex>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace fcgit {

struct ProcessSpec {
  std::vector<std::string>                         argv;  // argv[0] is the program: a path, or a name looked up on PATH.
  std::string                                      cwd;   // Empty: the caller's.
  std::vector<std::pair<std::string, std::string>> set;   // Environment variables to set.
  std::vector<std::string>                         unset; // Environment variables to remove.
  std::string                                      input; // Written to standard input, which is then closed.
  bool                                             feed_input = false;  // Otherwise standard input is /dev/null.
  std::chrono::milliseconds                        timeout{0};          // 0: none.
};

struct ProcessResult {
  int         exit_code = -1;  // Exit status, or -1 when killed by a signal or never started.
  int         signal = 0;      // The signal that ended it.
  bool        started = false, cancelled = false, timed_out = false;
  std::string out, err;
  std::string spawn_error;     // Why it could not start.
  double      ms = 0;
  bool        ok() const { return started && exit_code == 0 && !cancelled && !timed_out; }
};

// Cancels a running process (and its process group). Thread-safe; one token per run.
class CancelToken {
 public:
  void cancel();
  bool cancelled() const { return _cancelled.load(); }
  // Used by run_process.
  void attach(int pgid);
  void detach();

 private:
  std::mutex        _mutex;
  int               _pgid = 0;
  std::atomic<bool> _cancelled{false};
};

// Output as it arrives: `error` tells which stream. The text is also in the result.
using OutputSink = std::function<void(std::string_view chunk, bool error)>;

// Blocks until the process ends; call it on a worker thread.
ProcessResult run_process(const ProcessSpec& spec, CancelToken* cancel = nullptr, const OutputSink& sink = {});

// The program's full path for a name, searched in `path_value` (a PATH string); empty when not found.
std::string find_on_path(const std::string& name, const std::string& path_value);

}  // namespace fcgit
