#include "git_core.hpp"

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

ProcessSpec make_spec(const GitProgram& program, const GitEnvironment& environment, const GitCommand& command) {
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
