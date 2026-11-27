#include "git_core.hpp"

#include "remote_fs.hpp"
#include <boost/filesystem.hpp>
#include <sstream>
#include <fstream>

#include <cstdlib>
#include <regex>
#include <unistd.h>

namespace fcgit {
namespace {

const char* env_or(const char* name, const char* fallback) {
  const char* value = std::getenv(name);
  return value && *value ? value : fallback;
}

bool developer_tools_installed() {
#ifdef __APPLE__
  // /usr/bin/git is a stub that offers to install the Command Line Tools when they are missing; asking it anything shows a dialog.
  ProcessSpec spec;
  spec.argv    = {"/usr/bin/xcode-select", "-p"};
  spec.timeout = std::chrono::seconds(5);
  auto result  = run_process(spec);
  return result.ok();
#else
  return true;
#endif
}

bool needs_quoting(const std::string& arg) {
  if (arg.empty()) return true;
  for (unsigned char c : arg) {
    if (std::isalnum(c)) continue;
    if (c == '-' || c == '_' || c == '.' || c == '/' || c == ':' || c == '=' || c == '@' || c == '%' || c == '+' || c == ',' || c == '^' ||
        c == '~')
      continue;
    return true;
  }
  return false;
}

}  // namespace

std::string login_shell_path() {
  ProcessSpec spec;
  spec.argv    = {env_or("SHELL", "/bin/zsh"), "-l", "-c", "printf '\\n__FC_PATH__%s' \"$PATH\""};
  spec.timeout = std::chrono::seconds(5);
  auto result  = run_process(spec);
  auto at      = result.out.rfind("__FC_PATH__");
  if (!result.ok() || at == std::string::npos) return env_or("PATH", "/usr/bin:/bin:/usr/sbin:/sbin");
  auto path = result.out.substr(at + 11);
  while (!path.empty() && (path.back() == '\n' || path.back() == '\r')) path.pop_back();
  return path.empty() ? env_or("PATH", "/usr/bin:/bin") : path;
}

GitProgram discover_program(const std::string& override_path, const std::string& path_value) {
  GitProgram               program;
  std::vector<std::string> candidates;
  if (!override_path.empty()) {
    candidates.push_back(override_path);
  } else {
    auto on_path = find_on_path("git", path_value);
    if (!on_path.empty()) candidates.push_back(on_path);
    for (const char* known : {"/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"}) candidates.push_back(known);
  }
  std::string last_error;
  for (const auto& candidate : candidates) {
    if (!program.searched.empty()) program.searched += ", ";
    program.searched += candidate;
    if (::access(candidate.c_str(), X_OK) != 0) {
      last_error = candidate + " can't be run";
      continue;
    }
    if (candidate == "/usr/bin/git" && !developer_tools_installed()) {
      last_error = "/usr/bin/git needs the Command Line Tools, which are not installed";
      continue;
    }
    ProcessSpec spec;
    spec.argv    = {candidate, "--version"};
    spec.timeout = std::chrono::seconds(10);
    spec.set     = {{"LC_ALL", "C"}};
    auto result  = run_process(spec);
    auto version = result.ok() ? parse_version(result.out) : std::nullopt;
    if (!version) {
      last_error = candidate + " did not report a version" + (result.err.empty() ? "" : ": " + result.err);
      continue;
    }
    program.path    = candidate;
    program.version = *version;
    if (!version->at_least(kMinMajor, kMinMinor)) {
      program.error = "Git " + version->text + " at " + candidate + " is older than " + std::to_string(kMinMajor) + "." +
                      std::to_string(kMinMinor) + ", the oldest File Commander supports";
    }
    return program;
  }
  program.error = last_error.empty() ? "No git program was found" : last_error;
  return program;
}

HostPath split_host(const std::string& path) {
  HostPath out;
  if (!is_on_host(path)) {
    out.path = path;
    return out;
  }
  auto slash = path.find('/', 6);
  out.host   = path.substr(6, slash == std::string::npos ? std::string::npos : slash - 6);
  out.path   = slash == std::string::npos ? "/" : path.substr(slash);
  return out;
}

std::string on_host(const std::string& host, const std::string& path) { return host.empty() ? path : "ssh://" + host + path; }

std::string sh_quote(const std::string& text) {
  std::string out = "'";
  for (char c : text) {
    if (c == '\'') out += "'\\''";
    else out += c;
  }
  return out + "'";
}

std::vector<std::string> ssh_prefix(const std::string& host) {
  std::vector<std::string> argv = {RemoteFS::ssh_command(host), "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ControlMaster=auto",
                                   "-o", "ControlPersist=600"};
  try {
    argv.push_back("-o");
    argv.push_back("ControlPath=" + RemoteFS::control_path(host));
  } catch (const std::exception&) {
    argv.pop_back();  // Without a private control directory: a connection of its own.
  }
  argv.push_back(host);
  argv.push_back("--");
  return argv;
}

namespace {
ProcessResult on_host_run(const std::string& host, const std::string& script, const std::string& input = "", bool feed = false) {
  ProcessSpec spec;
  spec.argv = ssh_prefix(host);
  spec.argv.push_back(script);
  spec.input      = input;
  spec.feed_input = feed;
  spec.timeout    = std::chrono::seconds(60);
  return run_process(spec);
}
}  // namespace

std::optional<std::string> read_file(const std::string& path) {
  auto where = split_host(path);
  if (!where.host.empty()) {
    auto r = on_host_run(where.host, "cat -- " + sh_quote(where.path));
    if (!r.ok()) return std::nullopt;
    return std::move(r.out);
  }
  std::ifstream in(path, std::ios::binary);
  if (!in) return std::nullopt;
  std::ostringstream text;
  text << in.rdbuf();
  return text.str();
}

bool write_file(const std::string& path, const std::string& data) {
  auto where = split_host(path);
  if (!where.host.empty()) {
    auto slash = where.path.rfind('/');
    auto dir   = slash == std::string::npos || slash == 0 ? std::string("/") : where.path.substr(0, slash);
    return on_host_run(where.host, "mkdir -p " + sh_quote(dir) + " && cat > " + sh_quote(where.path), data, true).ok();
  }
  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  out << data;
  return bool(out);
}

bool path_exists(const std::string& path) {
  auto where = split_host(path);
  if (!where.host.empty()) return on_host_run(where.host, "test -e " + sh_quote(where.path)).ok();
  boost::system::error_code ec;
  return boost::filesystem::exists(path, ec);
}

int remove_below(const std::string& work, const std::vector<std::string>& relative, std::string& error) {
  auto where = split_host(work);
  auto root  = boost::filesystem::path(where.path).lexically_normal();
  std::vector<std::string> targets;
  for (const auto& rel : relative) {
    auto full   = (root / rel).lexically_normal();
    auto inside = full.lexically_relative(root);
    if (inside.empty() || inside.native() == "." || inside.native().rfind("..", 0) == 0 || inside.native() == ".git" ||
        inside.native().rfind(".git/", 0) == 0)
      continue;
    targets.push_back(full.native());
  }
  if (targets.empty()) return 0;
  if (!where.host.empty()) {
    std::string script = "rm -rf --";
    for (const auto& t : targets) script += " " + sh_quote(t);
    auto r = on_host_run(where.host, script);
    if (!r.ok()) {
      error = "Couldn't remove them on " + where.host + ": " + r.err;
      return -1;
    }
    return int(targets.size());
  }
  int removed = 0;
  for (const auto& t : targets) {
    boost::system::error_code ec;
    removed += boost::filesystem::remove_all(t, ec) > 0;
    if (ec && error.empty()) error = "Couldn't remove " + t + ": " + ec.message();
  }
  return removed;
}

namespace {
// git on the host: ssh through the panes' control connection, the command quoted for the host's shell.
ProcessSpec remote_spec(const HostPath& where, const GitEnvironment& environment, const GitCommand& command) {
  std::vector<std::pair<std::string, std::string>> env = {{"LC_MESSAGES", "C"},          {"GIT_TERMINAL_PROMPT", "0"}, {"GIT_MERGE_AUTOEDIT", "no"},
                                                          {"GIT_EDITOR", ":"},           {"GIT_SEQUENCE_EDITOR", ":"}, {"GIT_PAGER", "cat"},
                                                          {"SSH_ASKPASS_REQUIRE", "never"}};
  if (command.read) env.push_back({"GIT_OPTIONAL_LOCKS", "0"});
  for (const auto& e : environment.extra) env.push_back(e);
  // A command's own variables are meant for where it runs (history edits pass paths on the host).
  for (const auto& e : command.env) env.push_back(e);
  std::string line = "exec env";
  for (const auto& [k, v] : env) line += " " + sh_quote(k + "=" + v);
  line += " git -C " + sh_quote(where.path) + " --no-pager -c core.quotePath=false -c color.ui=false -c log.showSignature=false";
  if (command.read) line += " --no-optional-locks";
  for (const auto& a : command.args) line += " " + sh_quote(a);
  ProcessSpec spec;
  spec.argv = ssh_prefix(where.host);
  spec.argv.push_back(line);
  spec.input      = command.input;
  spec.feed_input = command.feed_input;
  spec.timeout    = command.timeout;
  return spec;
}
}  // namespace

ProcessSpec make_spec(const GitProgram& program, const GitEnvironment& environment, const GitCommand& command) {
  if (auto where = split_host(command.cwd); !where.host.empty()) return remote_spec(where, environment, command);
  ProcessSpec spec;
  spec.argv = {program.path.empty() ? "git" : program.path};
  if (!command.cwd.empty()) {
    spec.argv.push_back("-C");
    spec.argv.push_back(command.cwd);
  }
  spec.argv.insert(spec.argv.end(), {"--no-pager", "-c", "core.quotePath=false", "-c", "color.ui=false", "-c", "log.showSignature=false"});
  if (command.read) spec.argv.push_back("--no-optional-locks");
  spec.argv.insert(spec.argv.end(), command.args.begin(), command.args.end());
  spec.cwd = command.cwd;
  // Git's messages in English, so the few we must recognize are stable; text keeps the user's character set.
  if (const char* all = std::getenv("LC_ALL"); all && *all) {
    spec.unset.push_back("LC_ALL");
    spec.set.push_back({"LANG", all});
  }
  spec.unset.push_back("LANGUAGE");
  spec.set.push_back({"LC_MESSAGES", "C"});
  spec.set.push_back({"GIT_TERMINAL_PROMPT", "0"});
  spec.set.push_back({"GIT_MERGE_AUTOEDIT", "no"});
  const std::string editor = environment.editor.empty() ? ":" : environment.editor;
  spec.set.push_back({"GIT_EDITOR", editor});
  spec.set.push_back({"GIT_SEQUENCE_EDITOR", editor});
  spec.unset.push_back("GIT_PAGER");
  spec.set.push_back({"GIT_PAGER", "cat"});
  if (command.read) spec.set.push_back({"GIT_OPTIONAL_LOCKS", "0"});
  if (command.prompt && !environment.askpass.empty()) {
    spec.set.push_back({"GIT_ASKPASS", environment.askpass});
    spec.set.push_back({"SSH_ASKPASS", environment.askpass});
    spec.set.push_back({"SSH_ASKPASS_REQUIRE", "force"});
  } else {
    // Background commands never ask (spec 19.2): ssh fails instead of prompting.
    spec.unset.push_back("GIT_ASKPASS");
    spec.unset.push_back("SSH_ASKPASS");
    spec.set.push_back({"SSH_ASKPASS_REQUIRE", "never"});
    spec.set.push_back({"GCM_INTERACTIVE", "never"});
  }
  for (const auto& entry : environment.extra) spec.set.push_back(entry);
  for (const auto& entry : command.env) spec.set.push_back(entry);
  spec.input      = command.input;
  spec.feed_input = command.feed_input;
  spec.timeout    = command.timeout;
  return spec;
}

std::string display_command(const std::vector<std::string>& argv) {
  std::string out;
  for (size_t i = 0; i < argv.size(); ++i) {
    if (i) out += ' ';
    const auto& arg = argv[i];
    if (!needs_quoting(arg)) {
      out += arg;
      continue;
    }
    out += '\'';
    for (char c : arg) {
      if (c == '\'') out += "'\\''";
      else out += c;
    }
    out += '\'';
  }
  return redact(out);
}

std::string redact(std::string text) {
  static const std::regex credentials(R"(([a-zA-Z][a-zA-Z0-9+.-]*://[^/\s:@]+):[^/\s@]+@)");
  return std::regex_replace(text, credentials, "$1@");
}

}  // namespace fcgit
