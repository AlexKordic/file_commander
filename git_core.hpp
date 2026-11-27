#pragma once

// The git program and how File Commander starts it (spec 20.1): which git,
// its version, the environment and the fixed options every command gets.

#include "git_parse.hpp"
#include "git_process.hpp"

#include <chrono>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace fcgit {

constexpr int kMinMajor = 2, kMinMinor = 39;

struct GitProgram {
  std::string path;     // Empty when no usable git was found.
  GitVersion  version;
  std::string error;    // Why there is no usable git, in words.
  std::string searched; // Where we looked, for the start page.
  bool        usable() const { return !path.empty() && error.empty(); }
  // Features newer than the minimum (spec 20.1).
  bool has_ahead_behind() const { return version.at_least(2, 41); }
  bool has_empty_drop() const { return version.at_least(2, 45); }
};

// The PATH a login shell sets up (an app started from the Finder has a bare one). Blocking; cached by the caller.
std::string login_shell_path();
// Finds git: `override_path` when set, then `path_value`, then the usual places. Blocking.
GitProgram discover_program(const std::string& override_path, const std::string& path_value);

// One git invocation.
struct GitCommand {
  std::vector<std::string>                         args;    // After "git" and the fixed options.
  std::string                                      cwd;     // Where it runs (git also gets -C with it).
  bool                                             read = true;     // Takes no optional locks.
  bool                                             prompt = false;  // May ask for credentials through askpass.
  std::string                                      input;
  bool                                             feed_input = false;
  std::vector<std::pair<std::string, std::string>> env;
  std::chrono::milliseconds                        timeout{0};
};

// Settings that shape every git process.
struct GitEnvironment {
  std::vector<std::pair<std::string, std::string>> extra;     // git.env
  std::string                                      askpass;   // The askpass helper, for commands that may prompt.
  std::string                                      editor;    // GIT_EDITOR and GIT_SEQUENCE_EDITOR; ":" (keep git's text) when empty.
  std::string                                      helper;    // fc-git-editor, for history edits (spec 12.3).
};

// Repositories on SSH hosts (spec 20.6) keep their paths as ssh://host/path; git runs there through the control
// connection the file panes use, so no new login happens.
struct HostPath {
  std::string host, path;  // host is empty for a local path.
};
HostPath    split_host(const std::string& path);
std::string on_host(const std::string& host, const std::string& path);
inline bool is_on_host(const std::string& path) { return path.rfind("ssh://", 0) == 0; }
// A word for a POSIX shell: in single quotes, with single quotes escaped.
std::string sh_quote(const std::string& text);
// ssh to the host through the panes' control connection, ready for the remote command.
std::vector<std::string> ssh_prefix(const std::string& host);

// Files of the working tree, here or on a host. read_file is empty without a value when the file can't be read.
std::optional<std::string> read_file(const std::string& path);
bool                       write_file(const std::string& path, const std::string& data);
bool                       path_exists(const std::string& path);
// Removes files and folders below `work` (never `work` itself or .git); the count removed, or -1 when it failed.
int                        remove_below(const std::string& work, const std::vector<std::string>& relative, std::string& error);

ProcessSpec make_spec(const GitProgram& program, const GitEnvironment& environment, const GitCommand& command);
// The full argument list as the log shows it, quoted for pasting into a shell.
std::string display_command(const std::vector<std::string>& argv);
// Removes a password from URLs in text that goes to the log ("https://user:secret@host" becomes "https://user@host").
std::string redact(std::string text);

}  // namespace fcgit
