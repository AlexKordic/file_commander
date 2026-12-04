#ifndef FC_EDITOR_MANAGER_HPP_
#define FC_EDITOR_MANAGER_HPP_

#include "bfs.hpp"

#include <cstdio>
#include <functional>
#include <utility>
#include <string>
#include <vector>

struct EditorSessionInfo {
  std::string id;
  std::string display_name;
  Filepath    cwd;
  double      last_used_ts = 0;
  bool        alive        = false;
};

class EditorManager {
 public:
  using RunForeground = std::function<int(const std::function<int()>&)>;
  using StatusSink    = std::function<void(const std::string&)>;
  // An attach the host runs itself: a command for a terminal view of a GUI, or,
  // when scene_socket is set, the Unix socket a native editor window connects to
  // (argv is then empty).
  struct AttachRequest {
    Filepath                 cwd;
    std::vector<std::string> argv, environment;
    std::string              scene_socket;
  };
  using AttachHandler = std::function<bool(const AttachRequest&, std::string& error)>;

  EditorManager() = default;
  EditorManager(RunForeground run_foreground, StatusSink status_sink);

  void set_run_foreground(RunForeground run_foreground);
  void set_status_sink(StatusSink status_sink);
  void set_switch_key(std::string key) { _switch_key = std::move(key); }
  // With a handler, attaching hands the command to it instead of this process's terminal.
  void set_attach_handler(AttachHandler handler) { _attach_handler = std::move(handler); }
  // The handler can show Fresh's scene natively: attaching asks the session for
  // its scene socket first, and falls back to the terminal command without one.
  void set_scene_attach(bool on) { _scene_attach = on; }
  // NAME=value entries added to every Fresh command's environment, replacing inherited ones.
  void set_extra_environment(std::vector<std::string> environment) { _extra_environment = std::move(environment); }

  void               set_binary_override(std::string path);
  const std::string& binary_override() const;
  std::string        resolved_binary() const;

  void               set_session_store(Filepath path);
  void               set_last_session_id(std::string id);
  const std::string& last_session_id() const;
  std::vector<EditorSessionInfo> sessions() const;

  bool open_directory(const Filepath& directory, std::string& error);
  // Compatibility with the former multi-session API: this now reuses one session.
  bool open_directory_new_session(const Filepath& directory, std::string& error) { return open_directory(directory, error); }
  bool switch_to_editor(const Filepath& initial_directory, std::string& error);
  bool open_files_in_last_session(const std::vector<Filepath>& files, std::string& error);
  // The files File Commander handed to the editor, the most recent last (for Git's commands from the Editor).
  const std::vector<Filepath>& opened_files() const { return _opened; }
  bool switch_next(std::string& error);
  bool switch_prev(std::string& error);
  enum class RestartResult { Ready, NeedsLegacyConfirmation, Failed };
  // How a forced restart kept unsaved text: "confirmed" (the backend acknowledged a
  // restart checkpoint), "signal" (it saved one when told to stop), "recovery" (it
  // was killed; its last periodic recovery save restores) or "none" (it wasn't running).
  struct RestartReport { bool forced = false; std::string checkpoint; };
  // Restart Editor Backend always forces: a backend that won't checkpoint is stopped anyway.
  RestartResult prepare_restart(const Filepath& initial_directory, bool allow_legacy_checkpoint, std::string& error,
                                RestartReport* report = nullptr);
  // The same in two halves, so a caller can run the command off its main thread:
  // restart_command() resolves the session and builds the command line (fast, touches
  // state); run_restart_command() runs it (slow, touches none); finish_restart() reads
  // the result back into the session state.
  struct RestartCommand { Filepath cwd; std::vector<std::string> args; std::vector<std::string> environment; };
  bool          restart_command(const Filepath& initial_directory, bool allow_legacy_checkpoint, RestartCommand& command, std::string& error);
  static int    run_restart_command(const RestartCommand& command, std::string& output);
  RestartResult finish_restart(int exit_code, const std::string& output, bool allow_legacy_checkpoint, std::string& error,
                               RestartReport* report = nullptr);
  // Whether the last editor operation failed because the backend runs but won't
  // talk (Fresh exits 22): FC then offers Restart Editor Backend.
  bool last_error_unresponsive() const { return _last_unresponsive; }
  // The same, cleared by reading it, so FC offers the restart once per failure.
  bool take_last_error_unresponsive() { return std::exchange(_last_unresponsive, false); }
  // App quit: ask the backend to checkpoint and stop unless another client uses it.
  // Runs detached, so quitting never waits for it.
  void stop_for_quit() const;
  // A forced restart can take tens of seconds; every other command keeps 25.
  static constexpr int kRestartTimeoutSeconds = 45;

 private:
  RunForeground _run_foreground;
  StatusSink    _status_sink;
  AttachHandler _attach_handler;
  bool          _scene_attach = false;
  std::string   scene_socket(const EditorSessionInfo& session, int* exit_code = nullptr, std::string* output = nullptr);
  bool          _last_unresponsive = false;
  std::vector<std::string> _extra_environment;
  std::vector<std::string> environment() const;

  std::string _switch_key = "f10";
  std::string _binary_override;
  std::string _last_session_id;
  Filepath _session_store;
  std::vector<Filepath> _opened;
  std::string _session_store_error;
  bool persist_session(std::string& error) const;

  std::vector<EditorSessionInfo> _sessions;
  bool ensure_session(const Filepath& initial_directory, std::string& error);
  bool route_location(const Filepath &directory, const std::vector<Filepath> &files, std::string &error);

  void report_status(const std::string& text) const;

  EditorSessionInfo*       find_session(const std::string& id);
  const EditorSessionInfo* find_session(const std::string& id) const;

  std::string create_session_id(const Filepath& directory);
  std::string pretty_name_for_dir(const Filepath& directory) const;

  int run_command(const Filepath& cwd, const std::vector<std::string>& args, bool interactive, std::string* diagnostic = nullptr,
                  int timeout_seconds = 25) const;
  static int spawn_and_wait(const Filepath& cwd, const std::vector<std::string>& args, const std::vector<std::string>& environment,
                            bool interactive, std::FILE* capture, int timeout_seconds);

  bool attach_session(const std::string& id, std::string& error);

  void                     touch_session(const std::string& id, bool alive);
};

#endif  // FC_EDITOR_MANAGER_HPP_
