#include "fc_git_cli.hpp"

#include <boost/filesystem.hpp>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char** environ;

namespace fc_git_cli {
namespace {
namespace fs = boost::filesystem;

std::string encode(const std::string& text) {
  static const char* hex = "0123456789ABCDEF";
  std::string        out;
  for (unsigned char c : text) {
    if (std::isalnum(c) || c == '-' || c == '_' || c == '.' || c == '~' || c == '/') {
      out += char(c);
    } else {
      out += '%';
      out += hex[c >> 4];
      out += hex[c & 15];
    }
  }
  return out;
}

std::string absolute(const std::string& path) {
  boost::system::error_code ec;
  auto full = fs::absolute(path).lexically_normal();
  auto real = fs::weakly_canonical(full, ec);
  return (ec ? full : real).native();
}

// The app bundle this fc lives in (File Commander.app/Contents/MacOS/fc), if it does.
std::string bundle(const char* argv0) {
  boost::system::error_code ec;
  auto self = fs::canonical(fs::path(argv0).is_absolute() ? fs::path(argv0) : fs::absolute(argv0), ec);
  if (ec) return "";
  auto macos = self.parent_path();
  if (macos.filename() != "MacOS" || macos.parent_path().filename() != "Contents") return "";
  return macos.parent_path().parent_path().native();
}

int open_url(const std::string& app, const std::string& url) {
#ifdef __APPLE__
  std::vector<std::string> args = {"/usr/bin/open"};
  // FC_APP_ARGS: a new instance with these arguments (such as --profile DIR), for trying fc git without the running app.
  const char* extra = std::getenv("FC_APP_ARGS");
  if (extra && *extra) args.push_back("-n");
  if (!app.empty()) args.insert(args.end(), {"-a", app});
  else args.insert(args.end(), {"-b", "me.h264.filecommander"});
  args.push_back(url);
  if (extra && *extra) {
    args.push_back("--args");
    std::istringstream words(extra);
    for (std::string word; words >> word;) args.push_back(word);
  }
  std::vector<char*> argv;
  for (auto& a : args) argv.push_back(a.data());
  argv.push_back(nullptr);
  pid_t pid = 0;
  if (posix_spawn(&pid, argv[0], nullptr, nullptr, argv.data(), environ) != 0) return 1;
  int status = 0;
  waitpid(pid, &status, 0);
  return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
#else
  (void)app;
  (void)url;
  std::cerr << "fc git needs File Commander for macOS\n";
  return 1;
#endif
}

void usage() {
  std::cerr << "usage: fc git [path]\n"
               "       fc git log <file>[:<from>-<to>]\n"
               "       fc git blame <file>[:<line>]\n"
               "       fc git search <query>\n"
               "       fc git mergetool <base> <ours> <theirs> -o <merged>\n";
}

// "file:12-30" or "file:40": the path and the numbers after the last colon, when they are numbers.
std::pair<std::string, std::string> split_lines(const std::string& spec) {
  auto colon = spec.rfind(':');
  if (colon == std::string::npos || colon + 1 >= spec.size()) return {spec, ""};
  auto tail = spec.substr(colon + 1);
  if (tail.find_first_not_of("0123456789-") != std::string::npos) return {spec, ""};
  return {spec.substr(0, colon), tail};
}

}  // namespace

int run(int argc, char** argv) {
  const auto app = bundle(argv[0]);
  const auto cwd = fs::current_path().native();
  std::vector<std::string> args(argv + 2, argv + argc);
  std::string              url = "filecommander://git?cwd=" + encode(cwd);
  if (args.empty() || (args[0] != "log" && args[0] != "blame" && args[0] != "search" && args[0] != "mergetool")) {
    if (args.size() > 1 || (!args.empty() && (args[0] == "-h" || args[0] == "--help"))) {
      usage();
      return args.size() > 1 ? 2 : 0;
    }
    url += "&action=show&path=" + encode(absolute(args.empty() ? cwd : args[0]));
    return open_url(app, url);
  }
  const auto& action = args[0];
  if (action == "log" || action == "blame") {
    if (args.size() != 2) return usage(), 2;
    auto [path, lines] = split_lines(args[1]);
    url += "&action=" + action + "&path=" + encode(absolute(path));
    if (!lines.empty()) {
      auto dash = lines.find('-');
      url += "&from=" + lines.substr(0, dash);
      if (dash != std::string::npos) url += "&to=" + lines.substr(dash + 1);
    }
    return open_url(app, url);
  }
  if (action == "search") {
    if (args.size() < 2) return usage(), 2;
    std::string query;
    for (size_t i = 1; i < args.size(); ++i) query += (i > 1 ? " " : "") + args[i];
    return open_url(app, url + "&action=search&query=" + encode(query));
  }
  // mergetool <base> <ours> <theirs> -o <merged>: waits until the merge is saved or cancelled.
  std::vector<std::string> files;
  std::string              merged;
  for (size_t i = 1; i < args.size(); ++i) {
    if (args[i] == "-o" && i + 1 < args.size()) merged = args[++i];
    else files.push_back(args[i]);
  }
  if (files.size() != 3 || merged.empty()) return usage(), 2;
  const char* tmp    = std::getenv("TMPDIR");
  auto        result = (fs::path(tmp ? tmp : "/tmp") / fs::unique_path("fc-mergetool-%%%%-%%%%")).native();
  url += "&action=mergetool&base=" + encode(absolute(files[0])) + "&ours=" + encode(absolute(files[1])) + "&theirs=" + encode(absolute(files[2])) +
         "&merged=" + encode(absolute(merged)) + "&result=" + encode(result);
  if (int status = open_url(app, url); status != 0) return status;
  std::cerr << "Waiting for the merge of " << merged << " in File Commander…\n";
  while (true) {
    std::this_thread::sleep_for(std::chrono::milliseconds(200));
    std::ifstream in(result);
    if (!in) continue;
    std::string word;
    in >> word;
    if (word.empty()) continue;
    boost::system::error_code ec;
    fs::remove(result, ec);
    // 0 only when saved with no conflict left.
    if (word == "saved") return 0;
    std::cerr << (word == "unresolved" ? "Saved with conflicts left\n" : "The merge was cancelled\n");
    return 1;
  }
}

}  // namespace fc_git_cli
