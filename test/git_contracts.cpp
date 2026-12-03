// Contracts of the Git view's engine (fc_git) against the real git program.
// Every case builds its repositories in a temporary folder with a private
// HOME and git configuration, so the user's settings, keys and helpers never
// take part. Each case runs alone: git_contracts <case>.
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <optional>
#include <sstream>
#include <iostream>
#include <random>
#include "git_actions.hpp"
#include "git_core.hpp"
#include "git_diff_detail.hpp"
#include "git_diff_rules.hpp"
#include "syntax.hpp"
#include "git_documents.hpp"
#include "git_history.hpp"
#include "git_parse.hpp"
#include "git_process.hpp"
#include "git_repo.hpp"
#include "git_search.hpp"
#include "git_service.hpp"
#include "fc_engine.hpp"
using fce::GitBlameRun;
#include "support/contracts.hpp"
#include "ui_dispatcher.hpp"

using namespace test;
using namespace fcgit;
using namespace std::string_literals;

namespace {

// A private world for git: HOME, global configuration, fixed identity and dates.
struct GitWorld {
  Fixture     f;
  std::string git;
  explicit GitWorld() {
    fs::create_directories(f / "home");
    write(f / "home" / "gitconfig",
          "[user]\n\tname = Ana Test\n\temail = ana@example.org\n[init]\n\tdefaultBranch = main\n[core]\n\tautocrlf = false\n"
          "[commit]\n\tgpgSign = false\n[advice]\n\tdetachedHead = false\n"
          // Detached background maintenance (repacking, pack-refs) races the next command of a fixture.
          "[maintenance]\n\tauto = false\n[gc]\n\tauto = 0\n");
    setenv("HOME", (f / "home").c_str(), 1);
    setenv("GIT_CONFIG_GLOBAL", (f / "home" / "gitconfig").c_str(), 1);
    setenv("GIT_CONFIG_NOSYSTEM", "1", 1);
    setenv("GIT_AUTHOR_DATE", "2026-11-01T12:00:00Z", 1);
    setenv("GIT_COMMITTER_DATE", "2026-11-01T12:00:00Z", 1);
    unsetenv("GIT_DIR");
    unsetenv("GIT_WORK_TREE");
    auto program = discover_program("", std::getenv("PATH") ? std::getenv("PATH") : "/usr/bin:/bin");
    require(program.usable(), "git is needed for these tests: " + program.error);
    git = program.path;
  }
  Filepath operator/(const std::string& name) const { return f / name; }
  // Runs git in `dir`; fails the test when git fails.
  std::string run(const Filepath& dir, std::vector<std::string> args, const std::string& input = "") {
    ProcessSpec spec;
    spec.argv = {git, "-C", dir.native()};
    spec.argv.insert(spec.argv.end(), args.begin(), args.end());
    if (!input.empty()) {
      spec.input      = input;
      spec.feed_input = true;
    }
    auto result = run_process(spec);
    std::string shown;
    for (const auto& a : args) shown += " " + a;
    require(result.ok(), "git" + shown + " failed (exit " + std::to_string(result.exit_code) + ", signal " + std::to_string(result.signal) +
                           "): " + result.err + result.spawn_error);
    return result.out;
  }
  // A repository with one commit and a second branch.
  Filepath repo(const std::string& name = "project") {
    auto dir = f / name;
    fs::create_directories(dir);
    run(dir, {"init", "-q"});
    write(dir / "README.md", "# Project\n\nFirst line.\n");
    write(dir / "app.cpp", "int main() {\n  return 0;\n}\n");
    run(dir, {"add", "."});
    run(dir, {"commit", "-q", "-m", "Initial commit"});
    run(dir, {"branch", "feature"});
    return dir;
  }
  std::shared_ptr<GitContext> context(UiDispatcher& dispatcher) {
    auto c             = std::make_shared<GitContext>();
    c->program.path    = git;
    c->program.version = *parse_version("git version 2.54.0");
    c->post            = dispatcher.poster();
    return c;
  }
};

template <class F> void pump(UiDispatcher& dispatcher, F predicate, const std::string& message, int seconds = 10) {
  auto end = std::chrono::steady_clock::now() + std::chrono::seconds(seconds);
  while (!predicate() && std::chrono::steady_clock::now() < end) {
    dispatcher.drain();
    dispatcher.wait(std::chrono::milliseconds(5));
  }
  dispatcher.drain();
  require(predicate(), message);
}

const StatusEntry* entry(const StatusTable& table, const std::string& path) {
  for (const auto& e : table.entries)
    if (e.path == path) return &e;
  return nullptr;
}

std::string lower_ascii(std::string s) {
  for (auto& c : s) c = char(std::tolower((unsigned char)c));
  return s;
}

}  // namespace

void process() {
  Fixture f;
  ProcessSpec echo;
  echo.argv = {"/bin/echo", "hello"};
  auto r    = run_process(echo);
  require(r.ok() && r.out == "hello\n", "echo output: " + r.out);

  ProcessSpec cat;
  cat.argv       = {"cat"};
  cat.input      = std::string(300000, 'x') + "end";
  cat.feed_input = true;
  r              = run_process(cat);
  require(r.ok() && r.out.size() == 300003 && r.out.substr(r.out.size() - 3) == "end", "stdin must reach the child whole");

  ProcessSpec fail;
  fail.argv = {"/bin/sh", "-c", "echo out; echo err >&2; exit 3"};
  r         = run_process(fail);
  require(r.started && r.exit_code == 3 && r.out == "out\n" && r.err == "err\n" && !r.ok(), "exit status and both streams");

  ProcessSpec missing;
  missing.argv = {"fc-no-such-program-xyz"};
  r            = run_process(missing);
  require(!r.started && !r.spawn_error.empty(), "a missing program is reported, not run");

  ProcessSpec env;
  env.argv  = {"/bin/sh", "-c", "printf '%s|%s' \"$FC_SET\" \"${HOME-unset}\""};
  env.set   = {{"FC_SET", "yes"}};
  env.unset = {"HOME"};
  r         = run_process(env);
  require(r.out == "yes|unset", "environment set and unset: " + r.out);

  ProcessSpec cwd;
  cwd.argv = {"/bin/pwd"};
  cwd.cwd  = f.root.native();
  r        = run_process(cwd);
  require(r.out.find(f.root.filename().native()) != std::string::npos, "runs in the given folder: " + r.out);

  // Cancel reaches the whole process group, including a grandchild.
  CancelToken token;
  ProcessSpec slow;
  slow.argv  = {"/bin/sh", "-c", "sleep 30 & sleep 30; wait"};
  auto start = std::chrono::steady_clock::now();
  std::thread canceller([&] {
    std::this_thread::sleep_for(std::chrono::milliseconds(200));
    token.cancel();
  });
  r = run_process(slow, &token);
  canceller.join();
  require(r.cancelled && !r.ok(), "cancel must stop the process");
  require(std::chrono::steady_clock::now() - start < std::chrono::seconds(5), "cancel must not wait for the children");

  ProcessSpec timeout;
  timeout.argv    = {"/bin/sleep", "30"};
  timeout.timeout = std::chrono::milliseconds(200);
  r               = run_process(timeout);
  require(r.timed_out && !r.ok(), "a timeout stops the process");

  // The child has no controlling terminal and its own session.
  ProcessSpec tty;
  tty.argv = {"/bin/sh", "-c", "exec 3</dev/tty && echo has-tty || echo no-tty"};
  r        = run_process(tty);
  require(r.out.find("no-tty") != std::string::npos, "children must not reach a terminal: " + r.out);

  require(find_on_path("sh", "/nonexistent:/bin") == "/bin/sh", "PATH lookup");
  require(display_command({"git", "commit", "-m", "it's done"}) == "git commit -m 'it'\\''s done'", "quoting for the log");
  require(redact("fetch https://ana:s3cret@example.org/repo.git") == "fetch https://ana@example.org/repo.git", "passwords are removed");
}

void program() {
  GitWorld world;
  auto     found = discover_program("", std::getenv("PATH") ? std::getenv("PATH") : "");
  require(found.usable() && found.version.at_least(2, 39), "git on PATH must be found: " + found.error);
  auto missing = discover_program("/nonexistent/git", "");
  require(!missing.usable() && !missing.error.empty(), "an override that doesn't exist is reported");
  GitProgram old;
  old.path    = found.path;
  old.version = *parse_version("git version 2.30.1");
  require(!old.has_ahead_behind(), "feature table");
  require(parse_version("git version 2.54.0 (Apple Git-157)")->text == "2.54.0 (Apple Git-157)", "version text");
  require(parse_version("git version 2.39.5.windows.1")->minor == 39, "version numbers");
  require(!parse_version("nonsense"), "no version in nonsense");
  GitEnvironment environment;
  GitCommand     command;
  command.cwd  = "/tmp";
  command.args = {"status"};
  auto spec    = make_spec(found, environment, command);
  require(spec.argv[1] == "-C" && spec.argv[2] == "/tmp", "-C first");
  auto has_arg = [&](const std::string& a) { return std::find(spec.argv.begin(), spec.argv.end(), a) != spec.argv.end(); };
  require(has_arg("--no-optional-locks") && has_arg("core.quotePath=false"), "reads take no optional locks and paths are raw");
  auto has_env = [&](const std::string& name, const std::string& value) {
    for (const auto& [n, v] : spec.set)
      if (n == name && v == value) return true;
    return false;
  };
  require(has_env("GIT_TERMINAL_PROMPT", "0") && has_env("GIT_EDITOR", ":") && has_env("SSH_ASKPASS_REQUIRE", "never"),
          "background commands never prompt or open an editor");
}

void parse() {
  // status
  std::string status = "# branch.oid 1234abcd\0# branch.head main\0# branch.upstream origin/main\0# branch.ab +2 -1\0# stash 3\0"s;
  status += "1 .M N... 100644 100644 100644 aaa bbb src/app.cpp\0"s;
  status += "2 R. N... 100644 100644 100644 aaa bbb R100 new name.txt\0old name.txt\0"s;
  status += "u UU N... 100644 100644 100644 100644 a1 a2 a3 conflict.c\0"s;
  status += "? untracked dir/\0"s;
  status += "1 A. S..U 000000 160000 160000 000 ccc lib/sub\0"s;
  auto s = parse_status(status);
  require(s.unreadable == 0, "every status record must be read");
  require(s.branch.head == "main" && s.branch.upstream == "origin/main" && s.branch.ahead == 2 && s.branch.behind == 1 && s.branch.stashes == 3,
          "branch headers");
  require(s.entries.size() == 5, "five entries, got " + std::to_string(s.entries.size()));
  require(s.entries[0].worktree == 'M' && s.entries[0].path == "src/app.cpp", "changed entry");
  require(s.entries[1].kind == StatusEntry::Kind::Renamed && s.entries[1].path == "new name.txt" && s.entries[1].orig_path == "old name.txt" &&
            s.entries[1].score == 100,
          "renamed entry with spaces");
  require(s.entries[2].kind == StatusEntry::Kind::Unmerged && s.entries[2].index == 'U', "unmerged entry");
  require(s.entries[3].kind == StatusEntry::Kind::Untracked && s.entries[3].path == "untracked dir/", "untracked folder");
  require(s.entries[4].is_submodule() && s.entries[4].mode_index == 0160000, "submodule entry");
  auto detached = parse_status("# branch.oid (initial)\0# branch.head (detached)\0"s);
  require(detached.branch.initial() && detached.branch.detached(), "initial and detached");

  // refs
  std::string refs = "refs/heads/main\0aaa\0commit\0\0refs/remotes/origin/main\0ahead 2, behind 1\0refs/remotes/origin/main\0*\0/w\0001700000000\0Fix it\n"s;
  refs += "refs/tags/v1\0ttt\0tag\0ccc\0\0\0\0 \0\0001700000001\0Release one\n"s;
  refs += "refs/heads/old\0ddd\0commit\0\0refs/remotes/origin/old\0gone\0\0 \0\0001700000002\0\n"s;
  auto r = parse_refs(refs);
  require(r.size() == 3, "three refs, got " + std::to_string(r.size()));
  require(r[0].head && r[0].ahead == 2 && r[0].behind == 1 && r[0].worktree == "/w" && r[0].subject == "Fix it", "branch fields");
  require(r[1].target() == "ccc" && r[1].type == "tag", "annotated tag peels");
  require(r[2].gone && r[2].subject.empty(), "gone upstream and an empty subject");

  // log
  std::string log = "c2\0p1 p2\0Ana\0ana@x\0001700000000\0Bo\0bo@x\0001700000005\0Merge it\nc1\0\0Ana\0ana@x\0001\0Ana\0ana@x\0002\0Root\nc0\0"s;
  std::string rest;
  auto        l = parse_log(log, &rest);
  require(l.size() == 2 && l[0].parents.size() == 2 && l[1].parents.empty() && l[0].commit_time == 1700000005, "log records");
  require(rest == "c0\0"s, "an incomplete record is kept for the next chunk");

  // numstat
  auto n = parse_numstat("3\t1\tsrc/a.c\0-\t-\timage.png\0" "2\t0\t\0old.txt\0new.txt\0"s);
  require(n.size() == 3 && n[0].added == 3 && n[1].binary && n[2].orig_path == "old.txt" && n[2].path == "new.txt", "numstat");

  // raw
  auto raw = parse_raw(":100644 100644 aaa bbb M\0src/a.c\0:000000 100644 000 ccc A\0new.c\0:100644 100644 ddd eee R087\0old.c\0moved.c\0"s);
  require(raw.size() == 3 && raw[2].status == 'R' && raw[2].score == 87 && raw[2].orig_path == "old.c" && raw[2].path == "moved.c", "raw");

  // diff
  std::string diff =
    "diff --git a/src/a.c b/src/a.c\nindex 111..222 100644\n--- a/src/a.c\n+++ b/src/a.c\n@@ -1,3 +1,4 @@ int main()\n line one\n-line two\n+line 2\n+line 2b\n line three\n"
    "@@ -10 +11 @@\n-old\n\\ No newline at end of file\n+new\n"
    "diff --git a/b.bin b/b.bin\nnew file mode 100644\nindex 000..333\nBinary files /dev/null and b/b.bin differ\n"
    "diff --git a/x y.txt b/z.txt\nsimilarity index 90%\nrename from x y.txt\nrename to z.txt\n";
  auto d = parse_diff(diff);
  require(d.size() == 3, "three files in the diff");
  require(d[0].hunks.size() == 2 && d[0].hunks[0].section == "int main()" && d[0].added() == 3 && d[0].removed() == 2, "hunks and counts");
  const auto& h = d[0].hunks[0];
  require(h.lines[1].kind == DiffLine::Kind::Removed && h.lines[1].old_line == 2 && h.lines[2].new_line == 2 && h.lines[4].old_line == 3 &&
            h.lines[4].new_line == 4,
          "line numbers");
  require(d[0].hunks[1].lines[1].kind == DiffLine::Kind::NoNewline && d[0].hunks[1].old_start == 10 && d[0].hunks[1].old_count == 1, "no newline marker");
  require(d[1].binary && d[1].new_file && d[1].new_mode == "100644", "binary new file");
  require(d[2].renamed && d[2].old_path == "x y.txt" && d[2].new_path == "z.txt" && d[2].similarity == 90, "rename");

  // worktrees, stashes, config
  auto w = parse_worktrees("worktree /a\0HEAD aaa\0branch refs/heads/main\0\0worktree /b\0HEAD bbb\0detached\0locked moving\0\0"s);
  require(w.size() == 2 && w[0].branch == "refs/heads/main" && w[1].detached && w[1].locked && w[1].lock_reason == "moving", "worktrees");
  auto st = parse_stashes("stash@{0}\0aaa\0001700000000\0On main: tidy\nstash@{1}\0bbb\0001700000001\0WIP on main: abc x\n"s);
  require(st.size() == 2 && st[0].name == "stash@{0}" && st[1].subject == "WIP on main: abc x", "stashes");
  auto c = parse_config("global\0file:/h/.gitconfig\0user.name\nAna\0local\0file:.git/config\0core.bare\nfalse\0local\0file:.git/config\0x.flag\0"s);
  require(c.size() == 3 && c[0].key == "user.name" && c[0].value == "Ana" && c[2].key == "x.flag" && c[2].value.empty(), "config");

  // errors
  require(classify_error(128, "fatal: detected dubious ownership in repository at '/x'", "") == ErrorKind::Untrusted, "untrusted");
  require(classify_error(128, "fatal: not a git repository (or any of the parent directories): .git", "") == ErrorKind::NotRepository, "not a repo");
  require(classify_error(1, " ! [rejected]        main -> main (fetch first)", "") == ErrorKind::PushRejected, "rejected push");
  require(classify_error(0, "anything", "") == ErrorKind::None, "success");
}

void discover() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         context = world.context(dispatcher);
  auto         dir     = world.repo();
  fs::create_directories(dir / "src" / "deep");
  auto found = discover_repository(*context, (dir / "src" / "deep").native());
  require(found.paths.has_value(), "a folder inside a repository finds it: " + found.error);
  require(fs::equivalent(found.paths->work, dir) && fs::equivalent(found.paths->git_dir, dir / ".git") && !found.paths->bare &&
            found.paths->object_format == "sha1",
          "repository paths");
  fs::create_directories(world / "plain");
  auto none = discover_repository(*context, (world / "plain").native());
  require(!none.paths && none.kind == ErrorKind::NotRepository, "a plain folder is not a repository: " + none.error);
  world.run(world.f.root, {"init", "-q", "--bare", "bare.git"});
  auto bare = discover_repository(*context, (world / "bare.git").native());
  require(bare.paths && bare.paths->bare && bare.paths->work.empty(), "a bare repository has no working tree");
  // A linked worktree has its own git dir and shares the common one.
  world.run(dir, {"worktree", "add", "-q", (world / "linked").native(), "feature"});
  auto linked = discover_repository(*context, (world / "linked").native());
  require(linked.paths && fs::equivalent(linked.paths->work, world / "linked") && !fs::equivalent(linked.paths->git_dir, linked.paths->common_dir),
          "a linked worktree");
  auto op = read_operation(*found.paths);
  require(op.kind == Operation::Kind::None, "no operation in progress");
}

void status() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         dir = world.repo();
  write(dir / "README.md", "# Project\n\nFirst line.\nSecond line.\n");
  write(dir / "notes.txt", "new\n");
  write(dir / "app.cpp", "int main() {\n  return 1;\n}\n");
  world.run(dir, {"add", "app.cpp"});
  fs::create_directories(dir / "build" / "out");
  write(dir / "build" / "out" / "a.o", "x");
  write(dir / "build" / "b.o", "x");
  auto context = world.context(dispatcher);
  auto paths   = *discover_repository(*context, dir.native()).paths;
  auto repo    = std::make_shared<Repository>(1, paths, context);
  repo->start();
  pump(dispatcher, [&] { return repo->status().loaded && repo->refs().loaded; }, "status never loaded: " + repo->status().error);
  const auto& table = repo->status();
  require(table.branch.head == "main" && !table.branch.detached(), "on main");
  auto* readme = entry(table, "README.md");
  require(readme && readme->index == '.' && readme->worktree == 'M', "README changed, unstaged");
  auto* app = entry(table, "app.cpp");
  require(app && app->index == 'M' && app->worktree == '.', "app.cpp staged");
  auto* notes = entry(table, "notes.txt");
  require(notes && notes->kind == StatusEntry::Kind::Untracked, "notes untracked");
  require(entry(table, "build/") && !entry(table, "build/b.o"), "an untracked folder is one entry");
  require(table.unstaged_counts.count("README.md") && table.unstaged_counts.at("README.md").added == 1, "unstaged line counts");
  require(table.staged_counts.count("app.cpp") && table.staged_counts.at("app.cpp").added == 1 && table.staged_counts.at("app.cpp").removed == 1,
          "staged line counts");
  repo->stop();
}

void refs() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         dir = world.repo();
  world.run(dir, {"tag", "-a", "v1.0", "-m", "Release one"});
  world.run(world.f.root, {"clone", "-q", "--bare", dir.native(), "remote.git"});
  world.run(dir, {"remote", "add", "origin", (world / "remote.git").native()});
  world.run(dir, {"fetch", "-q", "origin"});
  world.run(dir, {"branch", "--set-upstream-to=origin/main", "main"});
  write(dir / "more.txt", "more\n");
  world.run(dir, {"add", "more.txt"});
  world.run(dir, {"commit", "-q", "-m", "More"});
  auto context = world.context(dispatcher);
  auto repo    = std::make_shared<Repository>(1, *discover_repository(*context, dir.native()).paths, context);
  repo->start();
  pump(dispatcher, [&] { return repo->refs().loaded && repo->status().loaded; }, "refs never loaded");
  const RefRecord* main_branch = nullptr;
  const RefRecord* tag         = nullptr;
  const RefRecord* remote      = nullptr;
  for (const auto& ref : repo->refs().refs) {
    if (ref.full == "refs/heads/main") main_branch = &ref;
    if (ref.full == "refs/tags/v1.0") tag = &ref;
    if (ref.full == "refs/remotes/origin/main") remote = &ref;
  }
  require(main_branch && main_branch->head && main_branch->upstream == "refs/remotes/origin/main" && main_branch->ahead == 1, "main tracks origin, one ahead");
  require(tag && tag->type == "tag" && !tag->peeled.empty() && tag->subject == "Release one", "annotated tag");
  require(remote && !remote->head, "remote branch");
  require(repo->refs().head_ref == "refs/heads/main" && repo->refs().head_oid == main_branch->oid, "HEAD");
  require(repo->status().branch.ahead == 1 && repo->status().branch.upstream == "origin/main", "status agrees");
  repo->stop();
}

void log() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         dir     = world.repo();
  auto         context = world.context(dispatcher);
  int          notified = 0;
  context->log.on_change = [&] { ++notified; };
  auto repo = std::make_shared<Repository>(7, *discover_repository(*context, dir.native()).paths, context);
  repo->start();
  pump(dispatcher, [&] { return repo->status().loaded; }, "status never loaded");
  bool       done = false;
  GitCommand add;
  add.cwd  = dir.native();
  add.args = {"tag", "light"};
  repo->change(add, "New Tag", [&](ProcessResult r) { done = r.ok(); });
  pump(dispatcher, [&] { return done; }, "the change never finished");
  auto changing = context->log.entries(7, false);
  require(!changing.empty() && changing[0].purpose == "New Tag" && changing[0].display.find(" tag light") != std::string::npos &&
            changing[0].changing && !changing[0].running && changing[0].exit_code == 0,
          "a changing command is logged with its purpose");
  auto all = context->log.entries(7, true);
  require(all.size() > changing.size(), "reads are logged too, apart");
  bool failed = false;
  GitCommand bad;
  bad.cwd  = dir.native();
  bad.args = {"checkout", "no-such-branch"};
  repo->change(bad, "Check Out", [&](ProcessResult r) { failed = !r.ok(); });
  pump(dispatcher, [&] { return failed; }, "a failing change still finishes");
  auto last = context->log.entries(7, false).front();
  require(last.exit_code != 0 && !last.err.empty() && last.error_kind == "not_found", "a failure keeps git's message and its kind: " + last.error_kind);
  require(notified > 0, "the log tells the app it changed");
  repo->stop();
}

void watch() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         dir     = world.repo();
  auto         context = world.context(dispatcher);
  auto         repo    = std::make_shared<Repository>(1, *discover_repository(*context, dir.native()).paths, context);
  std::mutex   mutex;
  std::vector<std::chrono::steady_clock::time_point> asked;
  repo->schedule = [&](std::chrono::steady_clock::time_point when) {
    std::lock_guard lock(mutex);
    asked.push_back(when);
  };
  repo->start();
  pump(dispatcher, [&] { return repo->status().loaded; }, "status never loaded");
  fs::create_directories(dir / "src" / "deep");
  write(dir / "src" / "deep" / "new.txt", "hello\n");
  // The service's scheduler would call run_due_refresh when asked; do it here.
  pump(dispatcher, [&] {
    std::lock_guard lock(mutex);
    if (!asked.empty() && std::chrono::steady_clock::now() >= asked.back()) repo->run_due_refresh();
    return entry(repo->status(), "src/") != nullptr;
  }, "a new file deep in the tree must show up through the watcher");
  // Changes inside .git/objects are not changes.
  auto before = repo->status().revision;
  {
    std::lock_guard lock(mutex);
    asked.clear();
  }
  write(dir / ".git" / "objects" / "fc-test-noise", "x");
  std::this_thread::sleep_for(std::chrono::milliseconds(600));
  dispatcher.drain();
  {
    std::lock_guard lock(mutex);
    require(asked.empty() && repo->status().revision == before, "objects/ must not trigger a refresh");
  }
  repo->stop();
}

void service() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         dir = world.repo();
  fs::create_directories(dir / "docs");
  fs::create_directories(world / "plain");
  fs::create_directories(world / "profile");
  {
    GitService git(dispatcher.poster(), [] {}, world / "profile");
    git.configure("", {}, "", "");
    pump(dispatcher, [&] { return git.program_ready(); }, "the program is never found");
    require(git.program().usable(), "git found: " + git.program().error);
    auto tab = git.open((dir / "docs").native());
    pump(dispatcher, [&] { return git.tab(tab)->state != GitTab::State::Opening; }, "open never finished");
    require(git.tab(tab)->state == GitTab::State::Ready && fs::equivalent(git.tab(tab)->path(), dir), "a subfolder opens its repository");
    require(git.open(dir.native()) == tab && git.tabs().size() == 1, "the same repository reuses its tab");
    auto plain = git.open((world / "plain").native());
    pump(dispatcher, [&] { return git.tab(plain)->state != GitTab::State::Opening; }, "plain never finished");
    require(git.tab(plain)->state == GitTab::State::Failed && git.tab(plain)->kind == ErrorKind::NotRepository, "a plain folder fails in its tab");
    // A tab dragged onto another takes that one's place: before it from the right, after it from the left.
    git.move(plain, 0);
    require(git.tabs().size() == 2 && git.tabs()[0].id == plain && git.tabs()[1].id == tab, "a tab moves before the one it is dropped on");
    git.move(plain, 1);
    require(git.tabs()[0].id == tab && git.tabs()[1].id == plain, "and after it when it comes from the left");
    git.close(plain);
    require(git.tabs().size() == 1 && git.active() == tab, "closing activates a neighbour");
    pump(dispatcher, [&] { return git.repository(tab)->status().loaded; }, "status of the open tab");
    git.stop();
  }
  // Tabs come back in the next session.
  GitService again(dispatcher.poster(), [] {}, world / "profile");
  require(again.tabs().size() == 1 && fs::equivalent(again.tabs()[0].requested, dir), "tabs are restored");
  require(!again.recent().empty() && fs::equivalent(again.recent()[0].path, dir), "the repository is remembered as recent");
  again.configure("", {}, "", "");
  pump(dispatcher, [&] { return again.tabs()[0].state == GitTab::State::Ready; }, "restored tab opens");
  auto reopened = again.reopen_closed();
  pump(dispatcher, [&] { return !reopened || again.tab(reopened)->state != GitTab::State::Opening; }, "reopen finished");
  again.stop();
}

void graph() {
  // c4 merges c3 (main) and b1 (side branch from c2); c1 is the root.
  GraphLayout layout;
  auto r4 = layout.add("c4", {"c3", "b1"});
  require(r4.lane == 0 && r4.segments.size() == 2, "a merge leaves its lane twice");
  require(r4.segments[1].kind == GraphSegment::OutOfNode && r4.segments[1].to == 1, "the second parent gets the next lane");
  auto r3 = layout.add("c3", {"c2"});
  require(r3.lane == 0, "the first parent continues straight down");
  bool through = false;
  for (const auto& s : r3.segments) through |= s.kind == GraphSegment::Through && s.from == 1;
  require(through, "the side lane passes by c3");
  auto b1 = layout.add("b1", {"c2"});
  require(b1.lane == 1, "the side branch stays in its lane");
  auto r2 = layout.add("c2", {"c1"});
  require(r2.lane == 0, "c2 is in the main lane");
  bool converges = false;
  for (const auto& s : r2.segments) converges |= s.kind == GraphSegment::IntoNode && s.from == 1 && s.to == 0;
  require(converges, "the side lane ends in c2");
  auto r1 = layout.add("c1", {});
  require(r1.lane == 0 && r1.width == 1, "the root ends the lane");
  auto lone = layout.add("x", {"y"});
  require(lone.lane == 0, "a new tip takes a free lane");
}

void history() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         dir = world.repo();
  world.run(dir, {"switch", "-q", "feature"});
  write(dir / "feature.txt", "feature\n");
  world.run(dir, {"add", "."});
  world.run(dir, {"commit", "-q", "-m", "Feature work"});
  world.run(dir, {"switch", "-q", "main"});
  write(dir / "main.txt", "main\n");
  world.run(dir, {"add", "."});
  world.run(dir, {"commit", "-q", "-m", "Main work"});
  world.run(dir, {"merge", "-q", "--no-ff", "-m", "Merge feature", "feature"});
  for (int i = 0; i < 700; ++i) world.run(dir, {"commit", "-q", "--allow-empty", "-m", "Step " + std::to_string(i)});
  auto context = world.context(dispatcher);
  auto repo    = std::make_shared<Repository>(1, *discover_repository(*context, dir.native()).paths, context);
  repo->start();
  pump(dispatcher, [&] { return repo->history().complete; }, "history never completed: " + repo->history().error, 30);
  const auto& h = repo->history();
  require(h.commits.size() == 704, "all commits loaded, got " + std::to_string(h.commits.size()));
  require(h.commits.front().record.subject == "Step 699" && h.commits.back().record.parents.empty(), "newest first, root last");
  auto merge = h.index.find(h.commits[700].record.oid);
  require(merge != h.index.end() && h.commits[700].record.subject == "Merge feature" && h.commits[700].record.parents.size() == 2, "the merge");
  // Options: first parent only drops the side branch.
  HistoryOptions options;
  options.first_parent = true;
  options.current_only = true;  // The feature branch's own tip would bring its commit back.
  repo->set_history_options(options);
  pump(dispatcher, [&] { return repo->history().complete; }, "first-parent history");
  require(repo->history().commits.size() == 703, "first parents only, got " + std::to_string(repo->history().commits.size()));
  // Hiding feature in an unmerged state: create a new branch with its own commit and hide it.
  world.run(dir, {"branch", "hidden-work", "HEAD~3"});
  world.run(dir, {"switch", "-q", "hidden-work"});
  world.run(dir, {"commit", "-q", "--allow-empty", "-m", "Secret"});
  world.run(dir, {"switch", "-q", "main"});
  HistoryOptions hide;
  hide.hidden = {"refs/heads/hidden-work"};
  repo->set_history_options(hide);
  pump(dispatcher, [&] { return repo->history().complete && repo->refs().loaded; }, "hidden history");
  for (const auto& c : repo->history().commits) require(c.record.subject != "Secret", "a hidden branch stays out of the graph");
  // Folded merges (spec 5.3): the merge hides its side branch unless a reference points there or it is unfolded.
  world.run(dir, {"branch", "-D", "feature"});
  world.run(dir, {"branch", "-D", "hidden-work"});
  repo->refresh(RefreshAll);  // No service here to turn the watcher's events into refreshes.
  pump(dispatcher, [&] {
    for (const auto& r : repo->refs().refs)
      if (r.full == "refs/heads/feature") return false;
    return true;
  }, "the deleted branch leaves the references");
  HistoryOptions folded;
  folded.fold_merges = true;
  repo->set_history_options(folded);
  auto subjects = [&] {
    std::set<std::string> out;
    for (const auto& c : repo->history().commits) out.insert(c.record.subject);
    return out;
  };
  pump(dispatcher, [&] { return repo->history().complete && !subjects().count("Feature work") && subjects().count("Merge feature"); },
       "the side branch is folded away");
  for (const auto& c : repo->history().commits)
    if (c.record.subject == "Merge feature") require(c.folded, "the merge says it is folded");
  require(subjects().count("Main work") && subjects().count("Initial commit"), "the mainline stays");
  for (const auto& c : repo->history().commits)
    if (c.record.subject == "Merge feature") folded.unfolded = {c.record.oid};
  require(!folded.unfolded.empty(), "the merge is in the folded history");
  repo->set_history_options(folded);
  pump(dispatcher, [&] { return repo->history().complete && subjects().count("Feature work"); }, "unfolded, the side branch is back");
  repo->stop();
}

void commit() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         dir = world.repo();
  write(dir / "app.cpp", "int main() {\n  return 2;\n}\n");
  world.run(dir, {"mv", "README.md", "READ ME.md"});
  world.run(dir, {"commit", "-qam", "Second\n\nWith a body line."});
  auto context = world.context(dispatcher);
  auto repo    = std::make_shared<Repository>(1, *discover_repository(*context, dir.native()).paths, context);
  repo->start();
  pump(dispatcher, [&] { return repo->history().complete && repo->history().commits.size() == 2; }, "history");
  auto oid = repo->history().commits[0].record.oid;
  repo->request_commit(oid);
  pump(dispatcher, [&] { return repo->commit(oid) != nullptr; }, "commit never loaded");
  const auto* c = repo->commit(oid);
  require(c->loaded && c->message == "Second\n\nWith a body line." && c->parents.size() == 1 && c->author == "Ana Test", "header and message");
  require(c->files.size() == 2, "two files, got " + std::to_string(c->files.size()));
  const RawEntry* moved = nullptr;
  for (const auto& f : c->files)
    if (f.status == 'R') moved = &f;
  require(moved && moved->orig_path == "README.md" && moved->path == "READ ME.md", "the rename with a space");
  require(c->counts.count("app.cpp") && c->counts.at("app.cpp").added == 1, "counts");
  auto root = repo->history().commits[1].record.oid;
  repo->request_commit(root);
  pump(dispatcher, [&] { return repo->commit(root) != nullptr; }, "root commit");
  require(repo->commit(root)->files.size() == 2, "a root commit's files are all added");
  // Its diff.
  DiffRequest request;
  request.kind   = DiffRequest::Kind::Commit;
  request.commit = oid;
  request.base   = c->parents[0];
  request.path   = "app.cpp";
  auto key       = repo->request_diff(request);
  pump(dispatcher, [&] { return repo->diff(key) != nullptr; }, "diff never loaded");
  const auto* d = repo->diff(key);
  require(d->loaded && d->added == 1 && d->removed == 1 && d->file.hunks.size() == 1 && !d->text.empty(), "commit diff");
  DiffRequest rootdiff;
  rootdiff.kind   = DiffRequest::Kind::Commit;
  rootdiff.commit = root;
  rootdiff.base   = "-";
  rootdiff.path   = "app.cpp";
  auto rootkey    = repo->request_diff(rootdiff);
  pump(dispatcher, [&] { return repo->diff(rootkey) != nullptr; }, "root diff");
  require(repo->diff(rootkey)->added == 3 && repo->diff(rootkey)->file.new_file, "a root commit's file is all new");
  repo->stop();
}

void diff() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         dir = world.repo();
  write(dir / "app.cpp", "int main() {\n  return 1;\n}\n// end\n");
  world.run(dir, {"add", "app.cpp"});
  write(dir / "app.cpp", "int main() {\n  return 1;\n}\n// the end\n");
  write(dir / "new.txt", "one\ntwo");
  std::string blob(100, 'x');
  blob[10] = '\0';
  write(dir / "data.bin", blob);
  auto context = world.context(dispatcher);
  auto repo    = std::make_shared<Repository>(1, *discover_repository(*context, dir.native()).paths, context);
  repo->start();
  pump(dispatcher, [&] { return repo->status().loaded; }, "status");
  auto request = [&](DiffRequest::Kind kind, const std::string& path) {
    DiffRequest r;
    r.kind = kind;
    r.path = path;
    auto key = repo->request_diff(r);
    pump(dispatcher, [&] { return repo->diff(key) != nullptr; }, "diff of " + path);
    return *repo->diff(key);
  };
  auto staged = request(DiffRequest::Kind::Staged, "app.cpp");
  require(staged.added == 2 && staged.removed == 1, "staged: return 1 and the comment");
  auto unstaged = request(DiffRequest::Kind::Unstaged, "app.cpp");
  require(unstaged.added == 1 && unstaged.removed == 1, "unstaged: the comment changed again");
  // Syntax colors come with the document: the staged text from the index, the unstaged one from the working tree.
  auto kinds_of = [](const DiffDocument& doc, std::string_view text) {
    size_t index = 0;
    for (const auto& hunk : doc.file.hunks)
      for (const auto& line : hunk.lines) {
        const auto& d = doc.detail.lines.at(index++);
        if (line.text != text) continue;
        std::string kinds;
        for (uint32_t k = 0; k < d.syntax; ++k) kinds += "-csnktfCpv"[doc.detail.runs[d.run_start + d.marks + k].kind];
        return kinds;
      }
    return std::string("?");
  };
  require(staged.detail.language == "C++" && kinds_of(staged, "  return 1;") == "kn", "staged: colored from the index");
  require(unstaged.detail.language == "C++" && kinds_of(unstaged, "// the end") == "c", "unstaged: colored from the working tree");
  // Other settings make the document again; the old one stays meanwhile.
  {
    DiffRequest r;
    r.kind = DiffRequest::Kind::Unstaged;
    r.path = "app.cpp";
    const auto key = repo->request_diff(r);
    DetailSettings plain;
    plain.marks  = false;
    plain.syntax = false;
    set_detail_settings(plain);
    repo->request_diff(r);
    require(repo->diff(key) != nullptr, "the old document stays while the new one is made");
    pump(dispatcher, [&] { return repo->diff(key)->detail.generation == detail_generation(); }, "made again with the new settings");
    require(repo->diff(key)->detail.runs.empty() && repo->diff(key)->detail.language.empty(), "without marks and colors");
    set_detail_settings({});
    repo->request_diff(r);
    pump(dispatcher, [&] { return repo->diff(key)->detail.generation == detail_generation(); }, "and back");
    require(kinds_of(*repo->diff(key), "// the end") == "c", "colored again");
    // The diff rules reach the document: under the comments rule for *.cpp, a comment's change doesn't matter.
    DiffRuleSet comments;
    comments.masks    = {"*.cpp"};
    comments.comments = true;
    DetailSettings with_rules;
    with_rules.rules = compile_rules({comments});
    set_detail_settings(with_rules);
    repo->request_diff(r);
    pump(dispatcher, [&] { return repo->diff(key)->detail.generation == detail_generation(); }, "made again under the rules");
    require(repo->diff(key)->detail.unimportant_only, "only a comment changed");
    set_detail_settings({});
    repo->request_diff(r);
    pump(dispatcher, [&] { return repo->diff(key)->detail.generation == detail_generation(); }, "and without them");
    require(!repo->diff(key)->detail.unimportant_only, "the change matters again");
  }
  auto untracked = request(DiffRequest::Kind::Untracked, "new.txt");
  require(untracked.added == 2 && untracked.file.hunks.size() == 1 && untracked.file.hunks[0].lines.back().kind == DiffLine::Kind::NoNewline,
          "untracked: every line added, no final newline");
  auto binary = request(DiffRequest::Kind::Untracked, "data.bin");
  require(binary.binary, "an untracked binary file");
  // Limits: a big change is not computed until forced.
  std::string big;
  for (int i = 0; i < 3000; ++i) big += "line " + std::to_string(i) + "\n";
  write(dir / "README.md", big);
  repo->set_diff_limits({1000, 5 * 1024 * 1024});
  auto large = request(DiffRequest::Kind::Unstaged, "README.md");
  require(large.too_large && large.file.hunks.empty() && large.added == 3000, "over the limit: counted, not kept");
  DiffRequest forced;
  forced.kind  = DiffRequest::Kind::Unstaged;
  forced.path  = "README.md";
  forced.force = true;
  auto key     = repo->request_diff(forced);
  pump(dispatcher, [&] { return repo->diff(key) != nullptr; }, "forced diff");
  require(!repo->diff(key)->too_large && repo->diff(key)->file.hunks.size() == 1, "forced: computed");
  // A working-tree diff follows the file.
  DiffRequest live;
  live.kind = DiffRequest::Kind::Unstaged;
  live.path = "app.cpp";
  auto live_key = repo->request_diff(live);
  write(dir / "app.cpp", "int main() {\n  return 1;\n}\n// the very end\n");
  repo->refresh(RefreshStatus);
  pump(dispatcher, [&] {
    auto* d = repo->diff(live_key);
    return d && d->text.find("very end") != std::string::npos;
  }, "a working-tree diff is read again after the status changes");
  // A renamed file: its removed lines are colored in the old path's language, its added lines in the new one's.
  {
    write(dir / "tool.py", "# counts\nvalue = 1\n");
    world.run(dir, {"add", "tool.py"});
    world.run(dir, {"commit", "-q", "-m", "tool"});
    world.run(dir, {"mv", "tool.py", "tool.lua"});
    write(dir / "tool.lua", "-- counts\nvalue = 1\n");
    world.run(dir, {"add", "tool.lua"});
    repo->refresh(RefreshStatus);
    DiffRequest r;
    r.kind     = DiffRequest::Kind::Staged;
    r.path     = "tool.lua";
    r.old_path = "tool.py";
    auto key   = repo->request_diff(r);
    pump(dispatcher, [&] { return repo->diff(key) != nullptr; }, "the renamed file's diff");
    const auto& doc = *repo->diff(key);
    require(doc.detail.language == "Lua" && kinds_of(doc, "# counts") == "c" && kinds_of(doc, "-- counts") == "c",
            "the old side as Python, the new as Lua: " + kinds_of(doc, "# counts") + " " + kinds_of(doc, "-- counts"));
    world.run(dir, {"commit", "-q", "-m", "renamed"});
  }
  // A text over the size limit: the document has its marks, but no colors.
  {
    std::string big;
    for (int i = 0; i < 2000; ++i) big += "value_" + std::to_string(i) + " = " + std::to_string(i) + "  # a number\n";
    write(dir / "big.py", big);
    world.run(dir, {"add", "big.py"});
    world.run(dir, {"commit", "-q", "-m", "big"});
    write(dir / "big.py", big.replace(big.find("value_7 = 7"), 11, "value_7 = 70"));
    repo->set_diff_limits({100000, 16 * 1024});
    repo->refresh(RefreshStatus);
    auto doc = request(DiffRequest::Kind::Unstaged, "big.py");
    require(!doc.too_large && doc.detail.language.empty() && !doc.detail.runs.empty(), "marks without colors past the size limit");
    repo->set_diff_limits({1000000, 5 * 1024 * 1024});
  }
  repo->stop();
}

// The text a file has after applying only the chosen changes of a diff, the way each mode means it.
std::string expected_after(const DiffFile& file, const std::set<int>& chosen, PatchMode mode, bool final_newline_old, bool final_newline_new) {
  std::vector<std::string> out;
  int index = 0;
  // The lines outside hunks are the same on both sides; this test always diffs with full context.
  for (const auto& hunk : file.hunks)
    for (const auto& line : hunk.lines) {
      const bool picked = chosen.count(index++) > 0;
      switch (line.kind) {
      case DiffLine::Kind::Context: out.push_back(line.text); break;
      case DiffLine::Kind::Added:
        if (mode == PatchMode::Stage ? picked : !picked) out.push_back(line.text);
        break;
      case DiffLine::Kind::Removed:
        if (mode == PatchMode::Stage ? !picked : picked) out.push_back(line.text);
        break;
      case DiffLine::Kind::NoNewline: break;
      }
    }
  std::string text;
  for (size_t i = 0; i < out.size(); ++i) text += out[i] + "\n";
  (void)final_newline_old;
  (void)final_newline_new;
  return text;
}

// Syntax colors (spec 8.1): the tokenizer over each language's hard cases. A line marked * starts inside a string or comment.
std::string marked(const fcsyntax::Language& lang, std::string_view text) {
  auto        t = fcsyntax::tokenize(lang, text);
  std::string out;
  size_t      begin = 0;
  for (size_t line = 0; line < t.lines(); ++line) {
    const auto nl      = text.find('\n', begin);
    const auto content = text.substr(begin, (nl == std::string_view::npos ? text.size() : nl) - begin);
    size_t     at      = 0;
    if (line) out += "\n";
    out += t.line_state[line] ? "*" : " ";
    for (auto r = t.line_first[line]; r < t.line_first[line + 1]; ++r) {
      const auto& run = t.runs[r];
      out += content.substr(at, run.start - at);
      out += "{";
      out += "-csnktfCpv"[int(run.category)];
      out += ":";
      out += content.substr(run.start, run.length);
      out += "}";
      at = run.start + run.length;
    }
    out += content.substr(at);
    begin = nl == std::string_view::npos ? text.size() : nl + 1;
  }
  out += t.line_state.back() ? "\n[ends inside]" : "";
  return out;
}

void syntax() {
  using namespace fcsyntax;
  // Every definition in syntax/ parses, and each is built in.
  size_t files = 0;
  for (const auto& entry : std::filesystem::directory_iterator(std::filesystem::path(FC_TEST_SOURCE_DIR) / "syntax")) {
    if (entry.path().extension() != ".json") continue;
    ++files;
    std::ifstream     in(entry.path());
    std::stringstream text;
    text << in.rdbuf();
    try {
      auto language = parse_language(text.str());
      require(language_named(language.name) != nullptr, language.name + " is built in");
    } catch (const std::exception& e) {
      require(false, entry.path().filename().string() + " doesn't parse: " + e.what());
    }
  }
  require(files >= 25 && languages().size() == files, "every definition is built in");
  struct Case { const char* lang; const char* text; } cases[] = {
    {"Swift", "/* a /* b */ c */ let x = 1\nlet s = \"\\(d[\"k\"]) done\"\nlet r = #\"say \"hi\"\"#\nlet m = \"\"\"\n  two \\(x)\n  \"\"\"\n@MainActor func f() {}\n#if DEBUG\nvar n = 0x200B...0x200F"},
    {"Python", "def f(x):\n    '''doc\n    more'''\n    s = f\"{x}\" + r'\\d' + b\"x\"\n    return None  # done\n@dataclass\nclass A: pass\nMAX = 1_000"},
    {"C++", "#include <vector>\n#include \"a.h\"\nauto s = R\"x(a \"quoted\" )\" b)x\";\nint n = 1'000; char c = 'c';\nstd::string_view v = u8\"x\"; // end\n/* open\nclose */ size_t k = sizeof(int);"},
    {"Rust", "#[doc = \"first\nsecond\"]\n#[derive(Debug, Clone)]\nfn f<'a>(x: &'a str) -> char { 'a' }\nlet s = r#\"raw \"q\" \"#;\nprintln!(\"{}\", MAX_SIZE);\n/* outer /* inner */ still */ let b = b'x';"},
    {"Lua", "local s = [==[ a ]] b ]==]\n--[[ block\ncomment ]] print(\"x\")\n-- line"},
    {"JavaScript", "const t = `a ${f(`b ${c}`)} d`;\nconst r = /ab+c/gi; const d = a / b / c;\nlet x = 0x1F; // end"},
    {"TypeScript", "interface A { readonly b: string }\nconst s = `x${y}\nz`;"},
    {"Shell", "#!/bin/bash\necho \"$(ls\n  -l)\" ${x[@]+\"${x[@]}\"} $HOME # note\ncat <<EOF\ntext $x\nEOF\necho a#b"},
    {"Markdown", "# Title\nText with `code` and ``` inside.\nTwo ``a ` b`` and `open\n```swift\nlet a = 1\n```\n#tag"},
    {"JSON", "{\"key\": \"value\", \"n\": 12.5e-3, \"t\": true, \"z\": null}"},
    {"YAML", "key: value # c\nlist:\n  - \"str\"\n  - it's fine\nflag: true"},
    {"TOML", "[section]\nname = \"x\" # c\nmulti = '''\nraw\n'''"},
    {"CMake", "# comment\nset(VAR \"v ${X}\")\nIF(WIN32)\n#[[ block\n]] message(STATUS [=[raw]=])"},
    {"Objective-C", "#import <Foundation/Foundation.h>\n@interface Panel : NSObject\n@property (nonatomic) NSString *title;\n@end\nNSLog(@\"%@ \\\"x\\\"\", YES ? self.title : nil);"},
    {"Go", "package main\nimport \"fmt\"\nfunc main() {\n\ts := `raw\nline`\n\tr := 'x'\n\tfmt.Println(len(s), r, nil, 1_000) // done\n}"},
    {"Java", "@Override\npublic String name(final List<String> items) {\n  var text = \"\"\"\n    block\n    \"\"\";\n  return items.isEmpty() ? null : MAX_VALUE + 'c';\n}"},
    {"Kotlin", "/* a /* b */ c */\nval s = \"hi ${user.name} \\\" there\"\nfun f(x: Int): String = \"\"\"\n  ${x}\n\"\"\"\n@JvmStatic data class A(val b: Long)"},
    {"C#", "#region Setup\nvar s = $\"{name} is {age:D2}\";\nvar p = @\"C:\\dir\";\nstring v = \"x\" + 'c'; // note\npublic async Task<int> Run() => await Get();"},
    {"SQL", "SELECT name, COUNT(*) AS n -- people\nFROM \"users\" u\nWHERE u.age > 18 AND u.city = 'Paris'\n/* end */ ORDER BY n DESC;"},
    {"CSS", "@media (max-width: 600px) {\n  .box:hover { color: #fff; margin: 10px auto; }\n}\na:hover { padding: 0 }\n/* note */\n$width: calc(100% - 2rem);\nfont-family: \"Helvetica\";"},
    {"Makefile", "CC := clang\n# build all\nall: $(OBJS) main.o\n\t$(CC) -o $@ $^ \"flags\"\nifeq ($(OS),Darwin)\nendif"},
    {"Dockerfile", "# syntax\nFROM alpine:3.20 AS base\nRUN apk add curl && echo \"$HOME\" # not a comment\nENV PATH=/usr/bin:${PATH}\ncopy . /app"},
    {"INI", "; comment\n[core]\n\teditor = vim\n# another\nbare = true\npath=\"C:\\\\x\""},
    {"Protobuf", "syntax = \"proto3\";\n// A person.\nmessage Person {\n  string name = 1;\n  repeated Phone phones = 4;\n}"},
    {"C", "#define MAX 10\nint main(void) { return NULL; } /* c */"},
  };
  std::string got;
  for (const auto& c : cases) {
    const auto* lang = language_named(c.lang);
    require(lang != nullptr, std::string("a language named ") + c.lang);
    got += std::string("== ") + c.lang + "\n" + marked(*lang, c.text) + "\n";
  }
  const std::string_view expected = R"EXPECT(== Swift
 {c:/* a /* b */ c */} {k:let} x = {n:1}
 {k:let} s = {s:"\(}d[{s:"k"}]{s:) done"}
 {k:let} r = {s:#"say "hi""#}
 {k:let} m = {s:"""}
*{s:  two \(}x{s:)}
*{s:  """}
 {p:@MainActor} {k:func} {f:f}() {}
 {p:#if} DEBUG
 {k:var} n = {n:0x200B}...{n:0x200F}
== Python
 {k:def} {f:f}(x):
     {s:'''doc}
*{s:    more'''}
     s = {s:f"{x}"} + {s:r'\d'} + {s:b"x"}
     {k:return} {C:None}  {c:# done}
 {p:@dataclass}
 {k:class} A: {k:pass}
 {C:MAX} = {n:1_000}
== C++
 {p:#include} {s:<vector>}
 {p:#include} {s:"a.h"}
 {k:auto} s = {s:R"x(a "quoted" )" b)x"};
 {t:int} n = {n:1'000}; {t:char} c = {s:'c'};
 std::{t:string_view} v = {s:u8"x"}; {c:// end}
 {c:/* open}
*{c:close */} {t:size_t} k = {k:sizeof}({t:int});
== Rust
 {p:#[doc} = {s:"first}
*{s:second"}]
 {p:#[derive}({t:Debug}, {t:Clone})]
 {k:fn} f<'a>(x: &'a {t:str}) -> {t:char} { {s:'a'} }
 {k:let} s = {s:r#"raw "q" "#};
 {f:println}!({s:"{}"}, {C:MAX_SIZE});
 {c:/* outer /* inner */ still */} {k:let} b = {s:b'x'};
== Lua
 {k:local} s = {s:[==[ a ]] b ]==]}
 {c:--[[ block}
*{c:comment ]]} {f:print}({s:"x"})
 {c:-- line}
== JavaScript
 {k:const} t = {s:`a ${}{f:f}({s:`b ${}c{s:}`}){s:} d`};
 {k:const} r = {s:/ab+c/gi}; {k:const} d = a / b / c;
 {k:let} x = {n:0x1F}; {c:// end}
== TypeScript
 {k:interface} A { {k:readonly} b: {t:string} }
 {k:const} s = {s:`x${}y{s:}}
*{s:z`};
== Shell
 {c:#!/bin/bash}
 echo {s:"$(}ls
*  -l{s:)"} {v:${x[@]+"${x[@]}"}} {v:$HOME} {c:# note}
 cat {s:<<EOF}
*{s:text $x}
*{s:EOF}
 echo a#b
== Markdown
 {k:# Title}
 Text with {s:`code`} and ``` inside.
 Two {s:``a ` b``} and `open
 {s:```swift}
*{s:let a = 1}
*{s:```}
 #tag
== JSON
 {{v:"key"}: {s:"value"}, {v:"n"}: {n:12.5e-3}, {v:"t"}: {C:true}, {v:"z"}: {C:null}}
== YAML
 {v:key}: value {c:# c}
 {v:list}:
   - {s:"str"}
   - it's fine
 {v:flag}: {C:true}
== TOML
 {t:[section]}
 {v:name} = {s:"x"} {c:# c}
 {v:multi} = {s:'''}
*{s:raw}
*{s:'''}
== CMake
 {c:# comment}
 {f:set}({C:VAR} {s:"v ${X}"})
 {k:IF}({C:WIN32})
 {c:#[[ block}
*{c:]]} {f:message}({C:STATUS} {s:[=[raw]=]})
== Objective-C
 {p:#import} {s:<Foundation/Foundation.h>}
 {p:@interface} {t:Panel} : {t:NSObject}
 {p:@property} ({k:nonatomic}) {t:NSString} *title;
 {p:@end}
 {f:NSLog}({s:@"%@ \"x\""}, {C:YES} ? {k:self}.title : {C:nil});
== Go
 {k:package} main
 {k:import} {s:"fmt"}
 {k:func} {f:main}() {
 	s := {s:`raw}
*{s:line`}
 	r := {s:'x'}
 	fmt.{f:Println}({f:len}(s), r, {C:nil}, {n:1_000}) {c:// done}
 }
== Java
 {p:@Override}
 {k:public} {t:String} {f:name}({k:final} {t:List}<{t:String}> items) {
   {k:var} text = {s:"""}
*{s:    block}
*{s:    """};
   {k:return} items.{f:isEmpty}() ? {C:null} : {C:MAX_VALUE} + {s:'c'};
 }
== Kotlin
 {c:/* a /* b */ c */}
 {k:val} s = {s:"hi ${}user.name{s:} \" there"}
 {k:fun} {f:f}(x: {t:Int}): {t:String} = {s:"""}
*{s:  ${}x{s:}}
*{s:"""}
 {p:@JvmStatic} {k:data} {k:class} {f:A}({k:val} b: {t:Long})
== C#
 {p:#region} {t:Setup}
 {k:var} s = {s:$"{}name{s:} is {}age:D2{s:}"};
 {k:var} p = {s:@"C:\dir"};
 {t:string} v = {s:"x"} + {s:'c'}; {c:// note}
 {k:public} {k:async} {t:Task}<{t:int}> {f:Run}() => {k:await} {f:Get}();
== SQL
 {k:SELECT} name, {f:COUNT}(*) {k:AS} n {c:-- people}
 {k:FROM} {v:"users"} u
 {k:WHERE} u.age > {n:18} {k:AND} u.city = {s:'Paris'}
 {c:/* end */} {k:ORDER} {k:BY} n {k:DESC};
== CSS
 {p:@media} (max-width: {n:600px}) {
   .box:hover { {v:color}: #fff; {v:margin}: {n:10px} {C:auto}; }
 }
 a:hover { {v:padding}: {n:0} }
 {c:/* note */}
 {v:$width}: {f:calc}({n:100}% - {n:2rem});
 {v:font-family}: {s:"Helvetica"};
== Makefile
 {v:CC} := clang
 {c:# build all}
 {v:all}: {v:$(OBJS)} main.o
 	{v:$(CC)} -o {v:$@} $^ {s:"flags"}
 {k:ifeq} ({v:$(OS)},Darwin)
 {k:endif}
== Dockerfile
 {c:# syntax}
 {k:FROM} alpine:{n:3.20} {k:AS} base
 {k:RUN} apk add curl && echo {s:"$HOME"} # not a comment
 {k:ENV} PATH=/usr/bin:{v:${PATH}}
 {k:copy} . /app
== INI
 {c:; comment}
 {t:[core]}
 	{v:editor} = vim
 {c:# another}
 {v:bare} = {C:true}
 {v:path}={s:"C:\\x"}
== Protobuf
 {k:syntax} = {s:"proto3"};
 {c:// A person.}
 {k:message} {t:Person} {
   {t:string} name = {n:1};
   {k:repeated} {t:Phone} phones = {n:4};
 }
== C
 {p:#define} {C:MAX} {n:10}
 {t:int} {f:main}({t:void}) { {k:return} {C:NULL}; } {c:/* c */}
)EXPECT";
  if (got != expected) std::cout << got;
  require(got == expected, "each language's hard cases are colored as expected (the output above)");
  // A file's language: its name, its extension in any case, then its first line.
  auto named = [](std::string_view path, std::string_view first = {}) {
    const auto* lang = language_for(path, first);
    return lang ? lang->name : std::string("-");
  };
  require(named("src/main.rs") == "Rust" && named("CMakeLists.txt") == "CMake" && named("home/.zshrc") == "Shell", "by name and extension");
  require(named("include/x.H") == "C++" && named("a.h") == "C++" && named("notes.txt") == "-", "extensions in any case; .h is C++");
  require(named("tool", "#!/usr/bin/env -S python3.12 -u") == "Python" && named("run", "#!/bin/bash") == "Shell" && named("x", "#!/bin/nothing") == "-",
          "by the first line");
  // A line over 10 000 bytes has no runs, but its state goes on.
  {
    const auto* python = language_named("Python");
    const auto  text   = "x = \"" + std::string(20000, 'a') + "\" + '''\nstill a string\n'''\ny = 1\n";
    auto        t      = tokenize(*python, text);
    require(t.lines() == 4 && t.line_first[1] == t.line_first[0], "a long line has no runs");
    require(t.line_state[1] != 0 && t.line_state[3] == 0 && t.runs[t.line_first[1]].category == Category::String, "its state goes on");
  }
}

// The tokenizer's speed over this repository's sources; fails under 100 MB/s.
void syntax_speed() {
  std::string text;
  for (const auto& entry : std::filesystem::directory_iterator(std::filesystem::path(FC_TEST_SOURCE_DIR)))
    if (entry.path().extension() == ".cpp") {
      std::ifstream     in(entry.path());
      std::stringstream ss;
      ss << in.rdbuf();
      text += ss.str();
    }
  const auto* cpp = fcsyntax::language_named("C++");
  require(cpp && text.size() > 1000000, "a few megabytes of C++");
  double best = 1e9;
  for (int i = 0; i < 3; ++i) {
    const auto start = std::chrono::steady_clock::now();
    auto       t     = fcsyntax::tokenize(*cpp, text);
    best             = std::min(best, std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count());
    require(t.line_state.back() == 0, "the sources end in plain code");
  }
  const double speed = double(text.size()) / best / 1e6;
  std::cout << "tokenizer: " << int(speed) << " MB/s over " << text.size() / 1000 << " KB\n";
  require(speed >= 100, "the tokenizer runs at 100 MB/s or more");
}

// Unimportant differences (spec 8.3): rule sets, the normal form of a line, blocks, pairs and marks.
void rules() {
  GitWorld world;
  auto     dir = world.repo();
  // One letter per changed line, in order: u unimportant, i important; then, with `marks`, each mark's text and whether it is quiet.
  struct Result {
    std::string lines, marks;
    bool        only = false;
    std::string note;
  };
  auto classify_diff = [&](const std::string& old_text, const std::string& new_text, DiffRuleSet set, const char* name) {
    write(dir / (std::string("old.") + name), old_text);
    write(dir / (std::string("new.") + name), new_text);
    ProcessSpec spec;
    spec.argv  = {world.git, "diff", "--no-index", "--no-color", "-U3", (dir / (std::string("old.") + name)).native(), (dir / (std::string("new.") + name)).native()};
    auto files = parse_diff(run_process(spec).out);
    require(!files.empty(), "a diff to classify");
    const auto& file     = files.front();
    const auto* language = fcsyntax::language_for(std::string("x.") + name);
    auto        sides    = tokenize_sides(file, new_text, language, language);
    auto        compiled = compile_rules({set});
    std::string note;
    auto        views = rule_views(*compiled, 0, file, sides ? &sides->old_tokens : nullptr, sides ? &sides->new_tokens : nullptr, note);
    RuleLines   rules{&views, rule_set_for(*compiled, std::string("x.") + name)};
    require(rules.set != nullptr, "the set applies");
    auto        detail = line_changes(file, {}, &rules);
    Result      out;
    out.only = detail.unimportant_only;
    out.note = note;
    size_t index = 0;
    for (const auto& hunk : file.hunks)
      for (const auto& line : hunk.lines) {
        const auto& d = detail.lines[index++];
        if (line.kind != DiffLine::Kind::Added && line.kind != DiffLine::Kind::Removed) continue;
        out.lines += d.flags & kLineUnimportant ? 'u' : 'i';
        for (uint32_t k = 0; k < d.marks; ++k) {
          const auto& m = detail.runs[d.run_start + k];
          out.marks += (line.kind == DiffLine::Kind::Added ? "+" : "-") + line.text.substr(m.start, m.length) + (m.flags & kMarkUnimportant ? "~ " : "! ");
        }
      }
    return out;
  };
  // Whitespace, each kind alone.
  {
    DiffRuleSet leading, trailing, amount, all;
    leading.leading   = true;
    trailing.trailing = true;
    amount.amount     = true;
    all.all_space     = true;
    const std::string indent_a = "a\n  call(x);\nb\n", indent_b = "a\n      call(x);\nb\n";
    require(classify_diff(indent_a, indent_b, leading, "txt").lines == "uu" && classify_diff(indent_a, indent_b, trailing, "txt").lines == "ii", "a reindent: leading");
    const std::string trail_a = "a\ncall(x);\nb\n", trail_b = "a\ncall(x);   \nb\n";
    require(classify_diff(trail_a, trail_b, trailing, "txt").lines == "uu" && classify_diff(trail_a, trail_b, leading, "txt").lines == "ii", "trailing spaces: trailing");
    const std::string cols_a = "a\nint  x = 1;\nb\n", cols_b = "a\nint x    = 1;\nb\n";
    require(classify_diff(cols_a, cols_b, amount, "txt").lines == "uu" && classify_diff(cols_a, cols_b, leading, "txt").lines == "ii", "realigned columns: amount");
    const std::string comma_a = "a\nf(a,b)\nb\n", comma_b = "a\nf(a, b)\nb\n";
    require(classify_diff(comma_a, comma_b, amount, "txt").lines == "ii" && classify_diff(comma_a, comma_b, all, "txt").lines == "uu", "a,b → a, b only with all");
    DiffRuleSet ends;
    ends.line_ends = true;
    require(classify_diff("a\nline\nb\n", "a\nline\r\nb\n", ends, "txt").lines == "uu", "CRLF: line ends");
    DiffRuleSet blank;
    blank.blank_lines = true;
    auto blanks = classify_diff("one\ntwo\nthree\nfour\n", "one\n\ntwo\nthree\n\nfour\n", blank, "txt");
    require(blanks.lines == "uu" && blanks.only, "blank lines added");
    auto gone = classify_diff("one\n\ntwo\nthree\n\nfour\n", "one\ntwo\nthree\nfour\n", blank, "txt");
    require(gone.lines == "uu" && gone.only, "blank lines removed");
    require(classify_diff("one\ntwo\n", "one\n\ntwo\n", amount, "txt").lines == "i", "a blank line matters without the rule");
    DiffRuleSet letters;
    letters.letter_case = true;
    auto cased = classify_diff("a\nSELECT name FROM t;\nb\n", "a\nselect name from t;\nb\n", letters, "txt");
    require(cased.lines == "uu" && cased.marks.find("-SELECT~") != std::string::npos, "letter case, with quiet marks: " + cased.marks);
  }
  // Comments.
  {
    DiffRuleSet comments;
    comments.comments = true;
    auto edited = classify_diff("int a;\nfoo();  // call foo\nint b;\n", "int a;\nfoo();    // calls foo once\nint b;\n", comments, "cpp");
    require(edited.lines == "uu", "a comment edited at a line's end, the space before it too: " + edited.lines);
    auto added = classify_diff("int a;\nint b;\n", "int a;\n// a note\nint b;\n", comments, "cpp");
    require(added.lines == "u" && added.only, "a comment line added");
    auto reflowed = classify_diff("int a;\n/* one two\n   three four */\nint b;\n", "int a;\n/* one\n   two three\n   four */\nint b;\n", comments, "cpp");
    require(reflowed.lines == "uuuuu", "a block comment reflowed: " + reflowed.lines);
    auto mixed = classify_diff("int a;\nx = 1; // one\nint b;\n", "int a;\nx = 2; // two\nint b;\n", comments, "cpp");
    require(mixed.lines == "ii" && mixed.marks.find("-1!") != std::string::npos && mixed.marks.find("-one~") != std::string::npos,
            "the number matters, the comment's words don't: " + mixed.marks);
    auto commented_out = classify_diff("int a;\ncall();\nint b;\n", "int a;\n/*\ncall();\n*/\nint b;\n", comments, "cpp");
    require(commented_out.lines.find('i') != std::string::npos, "code commented out with /* and */ lines matters: " + commented_out.lines);
    auto python = classify_diff("a = 1\nb = 2\nc = 3\n", "a = 1\n# b = 2\nc = 3\n", comments, "py");
    require(python.lines == "iu", "the removed code matters, the new comment line doesn't: " + python.lines);
    auto in_string = classify_diff("int a;\ns = \"// old\";\nint b;\n", "int a;\ns = \"// new\";\nint b;\n", comments, "cpp");
    require(in_string.lines == "ii", "a // inside a string is not a comment");
    auto no_language = classify_diff("a\nx // one\nb\n", "a\nx // two\nb\n", comments, "txt");
    require(no_language.lines == "ii", "without a language there are no comments to take out");
  }
  // Patterns.
  {
    DiffRuleSet stamps;
    stamps.text_patterns = {"\\b[0-9a-f]{7,40}\\b"};
    auto stamp = classify_diff("name\nREV=0123abc\nend\n", "name\nREV=9f8e7d6c5b\nend\n", stamps, "txt");
    require(stamp.lines == "uu" && stamp.only, "a version stamp as text matching");
    DiffRuleSet includes;
    includes.line_patterns = {"^\\s*#include\\b"};
    auto inc = classify_diff("#include <a>\nint x;\n", "#include <b>\n#include <c>\nint x;\n", includes, "cpp");
    require(inc.lines == "uuu", "include lines as lines matching");
    auto half = check_pattern("\\xA9", "caf\xc3\xa9!");
    require(half.ok && half.ranges.size() == 1 && half.ranges[0].first == 3 && half.ranges[0].second == 5, "a match inside a character is widened to it");
    auto bad = check_pattern("(unclosed", "x");
    require(!bad.ok && !bad.message.empty() && bad.position >= 0, "an invalid pattern says why and where: " + bad.message);
    auto states = pattern_states(*compile_rules({DiffRuleSet{"x", {}, false, false, false, false, false, false, false, false, {"[z-a]"}, {}}}));
    require(states.size() == 1 && !states[0].ok, "a pattern that doesn't compile is reported");
    // A pattern that makes matching give up is switched off, and the document still arrives.
    DiffRuleSet hostile;
    hostile.text_patterns = {"(a+)+$"};
    const std::string line_a = std::string(9000, 'a') + "b";
    auto              compiled = compile_rules({hostile});
    write(dir / "old.txt", "x\n" + line_a + "1\ny\n");
    write(dir / "new.txt", "x\n" + line_a + "2\ny\n");
    ProcessSpec spec;
    spec.argv = {world.git, "diff", "--no-index", "--no-color", (dir / "old.txt").native(), (dir / "new.txt").native()};
    auto        file = parse_diff(run_process(spec).out).at(0);
    std::string note;
    auto        views = rule_views(*compiled, 0, file, nullptr, nullptr, note);
    require(views.size() == file.hunks[0].lines.size() && pattern_states(*compiled)[0].off && !note.empty(), "a hostile pattern is switched off: " + note);
    // The budget: patterns stop after 100 ms in one document.
    DiffRuleSet slow;
    slow.text_patterns = {"x*x*y"};
    std::string many_a, many_b;
    for (int i = 0; i < 1500; ++i) {
      many_a += std::string(1000, 'x') + "1\n";
      many_b += std::string(1000, 'x') + "2\n";
    }
    write(dir / "old.txt", many_a);
    write(dir / "new.txt", many_b);
    auto       big     = parse_diff(run_process(spec).out).at(0);
    auto       started = std::chrono::steady_clock::now();
    std::string slow_note;
    rule_views(*compile_rules({slow}), 0, big, nullptr, nullptr, slow_note);
    const auto took = std::chrono::steady_clock::now() - started;
    require(!slow_note.empty() && took < std::chrono::seconds(2), "the patterns stop after their budget: " + slow_note);
  }
  // Masks: the first set that matches applies; one without masks matches everything.
  {
    require(mask_matches("*.swift", "Sources/App/View.SWIFT") && mask_matches("*.c; *.h", "a/b.h") && !mask_matches("*.c;*.h", "a/b.hpp"), "masks by name");
    require(mask_matches("src/*.cpp", "src/a/b.cpp") && !mask_matches("src/*.cpp", "test/b.cpp"), "a mask with a / matches the path");
    DiffRuleSet swift, others;
    swift.masks    = {"*.swift"};
    swift.comments = true;
    others.amount  = true;
    auto   compiled = compile_rules({swift, others});
    size_t index    = 9;
    require(rule_set_for(*compiled, "a/b.swift", &index) && index == 0, "the first matching set");
    require(rule_set_for(*compiled, "a/b.py", &index) && index == 1, "all other files");
    DiffRuleSet nothing;
    require(rule_set_for(*compile_rules({nothing}), "a.txt") == nullptr, "a set with no rule on does nothing");
  }
}

// Changes inside a line (spec 8.1): pairs by similarity, and what changed inside each pair. No Git needed.
void detail() {
  auto one = [](std::string_view a, std::string_view b) { return diff_pair(a, b); };
  auto text = [](std::string_view line, uint32_t start, uint32_t length) { return std::string(line.substr(start, length)); };
  // A reindented line: only its leading space changed.
  {
    auto d = one("  foo(bar);", "    foo(bar);");
    require(!d.too_changed && d.changes.size() == 1 && d.changes[0].whitespace, "a reindent is one whitespace change");
    require(d.changes[0].a_length == 0 && d.changes[0].b_length == 2, "only the part of the space that differs");
  }
  // One identifier renamed.
  {
    std::string_view a = "return window.frame;", b = "return terminal.frame;";
    auto             d = one(a, b);
    require(d.changes.size() == 1 && !d.changes[0].whitespace, "one rename is one change");
    require(text(a, d.changes[0].a_start, d.changes[0].a_length) == "window" && text(b, d.changes[0].b_start, d.changes[0].b_length) == "terminal",
            "the renamed word is the change");
  }
  // Two changes join over a short gap without a word, and not over a word.
  {
    std::string_view a = "f(a.b)", b = "f(c.d)";
    auto             d = one(a, b);
    require(d.changes.size() == 1 && text(a, d.changes[0].a_start, d.changes[0].a_length) == "a.b" && text(b, d.changes[0].b_start, d.changes[0].b_length) == "c.d",
            "joined over one character");
    auto apart = one("f(a, x, b)", "f(c, x, d)");
    size_t tokens = 0;
    for (const auto& c : apart.changes) tokens += !c.whitespace;
    require(tokens == 2, "not joined over a word");
  }
  // Too much changed: the pair keeps no marks.
  {
    auto d = one("a b c d", "d c b a");
    require(d.too_changed && d.changes.empty(), "the 70 % cutoff");
  }
  // Space where one side has none, and trailing space.
  {
    std::string_view a = "f(a,b)  ", b = "f(a, b)";
    auto             d = one(a, b);
    require(d.changes.size() == 2 && d.changes[0].whitespace && d.changes[1].whitespace, "two space changes");
    require(d.changes[0].a_length == 0 && text(b, d.changes[0].b_start, d.changes[0].b_length) == " ", "a space put in");
    require(text(a, d.changes[1].a_start, d.changes[1].a_length) == "  " && d.changes[1].b_length == 0, "trailing space taken out");
  }
  // Characters of more than one byte: a mark never starts or ends inside one.
  {
    std::string_view a = "x = \"a\xe2\x86\x92" "b\"", b = "x = \"a\xe2\x87\x92" "b\"";
    auto             d = one(a, b);
    require(d.changes.size() == 1 && d.changes[0].a_start == 6 && d.changes[0].a_length == 3 && d.changes[0].b_length == 3, "an arrow is one token");
    auto w = one("na\xc3\xafve caf\xc3\xa9", "na\xc3\xafve cafe");
    require(w.changes.size() == 1 && w.changes[0].a_start == 7 && w.changes[0].a_length == 5, "a word with accents stays whole");
  }
  // A line over 10 000 bytes: marks from its common start and end, moved to whole characters.
  {
    std::string a = std::string(10000, 'x') + "caf\xc3\xa9" + std::string(10000, 'y');
    std::string b = std::string(10000, 'x') + "caf\xc3\xa8" + std::string(10000, 'y');
    auto        d = one(a, b);
    require(d.changes.size() == 1 && d.changes[0].a_start == 10003 && d.changes[0].a_length == 2 && d.changes[0].b_length == 2, "a long line's middle");
  }
  // Pairing a block, through a parsed diff with two hunks.
  {
    const std::string diff =
        "diff --git a/f.txt b/f.txt\n--- a/f.txt\n+++ b/f.txt\n"
        "@@ -1,4 +1,5 @@\n"
        " context\n"
        "-let width = frame.width\n"
        "-let height = frame.height\n"
        "-return width * height\n"
        "+let width = bounds.width\n"
        "+print(\"something else entirely\")\n"
        "+let height = bounds.height\n"
        "+return width * height * scale\n"
        "@@ -20,3 +21,3 @@\n"
        "-REV=0123456789abcdef0123\n"
        "+REV=fedcba98765432100123\n"
        " end\n"
        "-unrelated words here\n"
        "+completely different text\n";
    auto files = parse_diff(diff);
    require(files.size() == 1 && files[0].hunks.size() == 2, "the fixture parses");
    auto d = line_changes(files[0]);
    require(d.lines.size() == 13, "one detail per hunk line");
    // Hunk 1: 0 context, 1–3 removed, 4–7 added. Hunk 2: 8 removed, 9 added, 10 context, 11 removed, 12 added.
    require(d.lines[1].pair == 4 && d.lines[4].pair == 1, "width pairs with width");
    require(d.lines[2].pair == 6 && d.lines[6].pair == 2, "height pairs with height past the inserted line");
    require(d.lines[3].pair == 7 && d.lines[5].pair == -1, "the inserted line stays alone");
    require(d.lines[8].pair == 9, "REV=<hash> pairs: a word weighs the same however long");
    require(d.lines[11].pair == -1 && d.lines[12].pair == -1, "unrelated lines don't pair");
    require(d.lines[0].marks == 0 && d.lines[5].marks == 0, "context and lone lines have no marks");
    // Marks lie in order, each line's together.
    uint32_t next = 0;
    for (const auto& l : d.lines) {
      if (!l.marks) continue;
      require(l.run_start == next, "runs follow one another");
      for (uint32_t k = 1; k < l.marks; ++k) require(d.runs[l.run_start + k - 1].start < d.runs[l.run_start + k].start, "marks sorted by start");
      next = l.run_start + l.marks;
    }
    require(next == d.runs.size(), "every run belongs to a line");
    const auto& m = d.runs[d.lines[4].run_start];
    require(d.lines[4].marks == 1 && m.start == 12 && m.length == 6, "bounds is the mark of the added width line");
  }
  // A "no newline" marker inside a block doesn't split it.
  {
    auto files = parse_diff("diff --git a/g b/g\n--- a/g\n+++ b/g\n@@ -1 +1 @@\n-last line\n\\ No newline at end of file\n+last line!\n");
    auto d     = line_changes(files.at(0));
    require(d.lines.size() == 3 && d.lines[0].pair == 2, "paired across the marker");
  }
  // A block too large for the full pairing is paired the cheap way and still pairs similar lines.
  {
    std::string diff = "diff --git a/h b/h\n--- a/h\n+++ b/h\n@@ -1,3 +1,3 @@\n";
    for (int i = 0; i < 3; ++i) diff += "-value_" + std::to_string(i) + " = compute(" + std::to_string(i) + ")\n";
    for (int i = 0; i < 3; ++i) diff += "+value_" + std::to_string(i) + " = compute(" + std::to_string(i) + ", fast)\n";
    LineChangeOptions small;
    small.block_cells = 4;
    auto d            = line_changes(parse_diff(diff).at(0), small);
    require(d.cheap && d.lines[0].pair == 3 && d.lines[1].pair == 4 && d.lines[2].pair == 5, "the cheap way pairs in order");
  }
  // The old text rebuilt from the new one and the hunks equals the real old text, for several hunks, the edges, -w, a new
  // and a deleted file; and syntax runs land on their lines.
  {
    GitWorld world;
    auto     dir = world.repo();
    auto     run_diff = [&](const std::string& old_text, const std::string& new_text, std::vector<std::string> options) {
      write(dir / "old.py", old_text);
      write(dir / "new.py", new_text);
      ProcessSpec spec;
      spec.argv = {world.git, "diff", "--no-index", "--no-color"};
      for (auto& o : options) spec.argv.push_back(o);
      spec.argv.push_back((dir / "old.py").native());
      spec.argv.push_back((dir / "new.py").native());
      auto files = parse_diff(run_process(spec).out);
      return files.empty() ? DiffFile{} : files.front();
    };
    std::string old_text, new_text;
    for (int i = 1; i <= 40; ++i) old_text += "line_" + std::to_string(i) + " = " + std::to_string(i) + "\n";
    new_text = old_text;
    auto replace = [&](const std::string& from, const std::string& to) { new_text.replace(new_text.find(from), from.size(), to); };
    replace("line_1 = 1\n", "line_1 = 100\n");
    replace("line_12 = 12\n", "");
    replace("line_25 = 25\n", "line_25 = 25\nadded = True\n");
    replace("line_40 = 40\n", "line_40 = 41\n");
    for (const char* context : {"-U0", "-U1", "-U3"}) {
      auto file = run_diff(old_text, new_text, {context});
      require(file.hunks.size() >= 2, "a diff with several hunks");
      auto rebuilt = old_text_from(file, new_text);
      require(rebuilt && *rebuilt == old_text, std::string("the old text rebuilt with ") + context);
    }
    // With -w a whitespace-only change is context with the new side's text: rebuilt, it differs in whitespace only.
    {
      auto spaced = new_text;
      spaced.replace(spaced.find("line_5 = 5"), 10, "line_5  =  5");
      auto file = run_diff(old_text, spaced, {"-w", "-U3"});
      auto rebuilt = old_text_from(file, spaced);
      require(rebuilt && rebuilt->find("line_5  =  5") != std::string::npos, "with -w the rebuilt text has the new spacing");
    }
    // A text that doesn't agree with the diff: no rebuild, no colors.
    {
      auto file = run_diff(old_text, new_text, {"-U3"});
      auto other = new_text;
      other.replace(other.find("line_2 = 2"), 10, "line_2 = 9");
      require(!old_text_from(file, other), "a context line that differs from the text");
      DiffDetail detail = line_changes(file);
      require(!add_syntax(file, other, fcsyntax::language_named("Python"), fcsyntax::language_named("Python"), detail), "no colors then");
    }
    // A CR at the end of the text's lines (a working tree with CRLF, LF in the diff) still agrees.
    {
      auto file = run_diff(old_text, new_text, {"-U3"});
      std::string crlf;
      for (char c : new_text) crlf += c == '\n' ? std::string("\r\n") : std::string(1, c);
      require(old_text_from(file, crlf).has_value(), "CRLF in the text, LF in the diff");
    }
    // A new and a deleted file: the document's own lines are the whole text.
    {
      auto added = run_diff("", new_text, {"-U3"});
      require(old_text_from(added, new_text) == std::string(), "a new file has no old text");
      auto deleted = run_diff(old_text, "", {"-U3"});
      require(old_text_from(deleted, "") == old_text, "a deleted file's old text is its removed lines");
    }
    // Runs: a hunk that starts inside a comment opened above it, and a removed line colored from the old text.
    {
      std::string before = "x = 1\n'''\nstarts a string\n";
      for (int i = 0; i < 10; ++i) before += "inside " + std::to_string(i) + "\n";
      before += "'''\nname = 'old'\n";
      std::string after = before;
      after.replace(after.find("inside 7"), 8, "inside 8!");
      after.replace(after.find("name = 'old'"), 12, "name = 100");
      auto file   = run_diff(before, after, {"-U1"});
      auto detail = line_changes(file);
      require(add_syntax(file, after, fcsyntax::language_named("Python"), fcsyntax::language_named("Python"), detail) && detail.language == "Python",
              "colors added");
      size_t index = 0;
      for (const auto& hunk : file.hunks)
        for (const auto& line : hunk.lines) {
          const auto& d = detail.lines[index++];
          auto        kinds = std::string();
          for (uint32_t k = 0; k < d.syntax; ++k) kinds += "-csnktfCpv"[detail.runs[d.run_start + d.marks + k].kind];
          if (line.text.rfind("inside", 0) == 0) require(kinds == "s", "a line inside the string is string: " + line.text);
          if (line.text == "name = 'old'") require(line.kind == DiffLine::Kind::Removed && kinds == "s", "the removed line's string, from the old text");
          if (line.text == "name = 100") require(line.kind == DiffLine::Kind::Added && kinds == "n", "the added line's number, from the new text");
          // Marks come first, then the syntax runs.
          for (uint32_t k = 0; k < d.marks; ++k) require(detail.runs[d.run_start + k].kind == 0, "marks first");
        }
    }
  }
}


void patch() {
  GitWorld     world;
  std::mt19937 random(20261124);
  auto         dir = world.f / "patch";
  fs::create_directories(dir);
  world.run(dir, {"init", "-q"});
  auto make_lines = [&](int n) {
    std::vector<std::string> lines;
    for (int i = 0; i < n; ++i) lines.push_back("line " + std::to_string(random() % 1000));
    return lines;
  };
  auto join = [](const std::vector<std::string>& lines) {
    std::string text;
    for (const auto& l : lines) text += l + "\n";
    return text;
  };
  auto diff_of = [&](std::vector<std::string> args) {
    args.insert(args.begin(), {"diff", "--no-color", "-U100000", "--no-ext-diff"});
    auto files = parse_diff(world.run(dir, args));
    require(files.size() == 1, "one file in the diff");
    return files[0];
  };
  for (int trial = 0; trial < 40; ++trial) {
    auto base = make_lines(5 + int(random() % 30));
    auto edited = base;
    // Random edits: change, insert, delete.
    for (int e = 0, edits = 1 + int(random() % 6); e < edits; ++e) {
      auto at = edited.empty() ? 0 : random() % edited.size();
      switch (random() % 3) {
      case 0: if (!edited.empty()) edited[at] = "changed " + std::to_string(random() % 1000); break;
      case 1: edited.insert(edited.begin() + long(at), "inserted " + std::to_string(random() % 1000)); break;
      default: if (!edited.empty()) edited.erase(edited.begin() + long(at)); break;
      }
    }
    if (edited == base) edited.push_back("appended");
    write(dir / "f.txt", join(base));
    world.run(dir, {"add", "f.txt"});
    world.run(dir, {"commit", "-q", "-m", "base " + std::to_string(trial)});
    write(dir / "f.txt", join(edited));
    auto file = diff_of({"--", "f.txt"});
    int  total = 0;
    for (const auto& h : file.hunks) total += int(h.lines.size());
    std::set<int> chosen;
    for (int i = 0; i < total; ++i)
      if (random() % 2) chosen.insert(i);
    bool any_change = false;
    int  index      = 0;
    for (const auto& h : file.hunks)
      for (const auto& l : h.lines) {
        if (chosen.count(index) && (l.kind == DiffLine::Kind::Added || l.kind == DiffLine::Kind::Removed)) any_change = true;
        ++index;
      }
    if (!any_change) continue;
    // Stage the chosen lines: the index must be the base plus exactly those changes.
    auto staged_patch = partial_patch(file, chosen, PatchMode::Stage);
    world.run(dir, {"apply", "--cached", "--recount", "--unidiff-zero", "--whitespace=nowarn", "-"}, staged_patch);
    auto index_text = world.run(dir, {"show", ":f.txt"});
    require(index_text == expected_after(file, chosen, PatchMode::Stage, true, true), "trial " + std::to_string(trial) + ": staging chose the wrong lines");
    // Unstage some of the staged lines again.
    auto staged = diff_of({"--cached", "--", "f.txt"});
    int  staged_total = 0;
    for (const auto& h : staged.hunks) staged_total += int(h.lines.size());
    std::set<int> unchosen;
    for (int i = 0; i < staged_total; ++i)
      if (random() % 2) unchosen.insert(i);
    auto unstage_patch = partial_patch(staged, unchosen, PatchMode::Unstage);
    if (!unstage_patch.empty()) {
      world.run(dir, {"apply", "--cached", "-R", "--recount", "--unidiff-zero", "--whitespace=nowarn", "-"}, unstage_patch);
      require(world.run(dir, {"show", ":f.txt"}) == expected_after(staged, unchosen, PatchMode::Unstage, true, true),
              "trial " + std::to_string(trial) + ": unstaging chose the wrong lines");
    }
    // Discard some unstaged lines from the working tree.
    auto unstaged = diff_of({"--", "f.txt"});
    int  unstaged_total = 0;
    for (const auto& h : unstaged.hunks) unstaged_total += int(h.lines.size());
    std::set<int> discard;
    for (int i = 0; i < unstaged_total; ++i)
      if (random() % 2) discard.insert(i);
    auto discard_patch = partial_patch(unstaged, discard, PatchMode::Discard);
    if (!discard_patch.empty()) {
      world.run(dir, {"apply", "-R", "--recount", "--unidiff-zero", "--whitespace=nowarn", "-"}, discard_patch);
      require(read(dir / "f.txt") == expected_after(unstaged, discard, PatchMode::Discard, true, true),
              "trial " + std::to_string(trial) + ": discarding chose the wrong lines");
    }
    world.run(dir, {"reset", "-q", "--hard"});
  }
  // A whole hunk.
  write(dir / "f.txt", "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\n");
  world.run(dir, {"commit", "-qam", "letters"});
  write(dir / "f.txt", "A\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nN\n");
  auto two = parse_diff(world.run(dir, {"diff", "--no-color", "-U1", "--", "f.txt"}));
  require(two.size() == 1 && two[0].hunks.size() == 2, "two hunks with little context");
  world.run(dir, {"apply", "--cached", "--recount", "--unidiff-zero", "-"}, partial_patch(two[0], hunk_lines(two[0], 1), PatchMode::Stage));
  require(world.run(dir, {"show", ":f.txt"}) == "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nN\n", "only the second hunk is staged");
}

void snapshots() {
  GitWorld     world;
  UiDispatcher dispatcher;
  auto         dir = world.repo();
  write(dir / "app.cpp", "precious work\n");
  fs::create_directories(dir / "new" / "deep");
  write(dir / "new" / "deep" / "x.txt", "untracked work\n");
  auto context = world.context(dispatcher);
  auto paths   = *discover_repository(*context, dir.native()).paths;
  std::vector<std::string> skipped;
  std::string              error;
  auto oid = snapshot(*context, 1, paths, {"app.cpp", "new/"}, "test", {}, skipped, error);
  require(error.empty() && !oid.empty() && skipped.empty(), "a snapshot is made: " + error);
  require(world.run(dir, {"show", oid + ":app.cpp"}) == "precious work\n" && world.run(dir, {"show", oid + ":new/deep/x.txt"}) == "untracked work\n",
          "the snapshot holds the files byte for byte");
  auto refs = world.run(dir, {"for-each-ref", "--format=%(objectname)", "refs/file-commander/snapshots/"});
  require(refs.find(oid) != std::string::npos, "the snapshot is kept by a reference");
  require(world.run(dir, {"status", "--porcelain"}).find("refs") == std::string::npos, "the working tree is untouched");
  SnapshotLimits tiny;
  tiny.file_bytes = 3;
  skipped.clear();
  auto none = snapshot(*context, 1, paths, {"app.cpp"}, "too big", tiny, skipped, error);
  require(none.empty() && skipped == std::vector<std::string>{"app.cpp"}, "files over the limit are named, not kept");
}

// The facade's history edits and conflict tools, with a shell stand-in for fc-git-editor.
void rewrite() {
  GitWorld world;
  auto     dir = world.repo();
  for (auto name : {"two", "three"}) {
    write(dir / (std::string(name) + ".txt"), name);
    world.run(dir, {"add", "."});
    world.run(dir, {"commit", "-q", "-m", std::string("Add ") + name});
  }
  auto helper = world / "editor.sh";
  // Does what fc-git-editor does: the prepared to-do list, and the message for the commit the rebase is at.
  write(helper, "#!/bin/sh\n"
                "case \"$1\" in *git-rebase-todo) cp \"$FC_GIT_TODO\" \"$1\"; exit 0;; esac\n"
                "[ -n \"$FC_GIT_MESSAGES\" ] || exit 0\n"
                "done=\"$(dirname \"$1\")/rebase-merge/done\"\n"
                "[ -f \"$done\" ] || exit 0\n"
                "oid=$(grep -v '^#' \"$done\" | grep -v '^ *$' | tail -1 | awk '{print ($2 == \"-C\" || $2 == \"-c\") ? $3 : $2}')\n"
                "for f in \"$FC_GIT_MESSAGES\"/*.msg; do k=$(basename \"$f\" .msg); case \"$k\" in \"$oid\"*) cp \"$f\" \"$1\"; rm \"$f\"; exit 0;; esac;"
                " case \"$oid\" in \"$k\"*) cp \"$f\" \"$1\"; rm \"$f\"; exit 0;; esac; done\nexit 0\n");
  fs::permissions(helper, fs::perms::owner_all);
  setenv("XDG_CONFIG_HOME", (world / "config").c_str(), 1);
  fce::StartOptions options;
  options.left = options.right = dir.native();
  options.restore = false;
  options.recovery = false;
  require(fce::start(options).ok, "engine start");
  struct Stop { ~Stop() { fce::stop(); } } stop;
  auto settle = [&](auto predicate, const std::string& message) {
    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    while (!predicate() && std::chrono::steady_clock::now() < end) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    fce::drain();
    require(predicate(), message);
  };
  fce::git_configure("", {}, "", helper.native());
  settle([] { return fce::git_program().ready; }, "git found");
  auto tab = fce::git_open(dir.native(), true);
  settle([&] { return fce::git_repo(tab).loaded && fce::git_history_state(tab).complete; }, "repository opened");
  auto rows = fce::git_history_rows(tab, 0, 10);
  require(rows.size() == 3, "three commits");
  // Squash "Add three" into "Add two" with a new message.
  std::string todo = "pick " + rows[1].oid + " Add two\nsquash " + rows[0].oid + " Add three\n";
  auto id = fce::git_rewrite(tab, "Squash", rows[2].oid, todo, {rows[0].oid}, {"Add two and three\n"}, false, false, false);
  require(id != 0, "the rewrite starts");
  fce::GitActionResultList results;
  settle([&] {
    for (auto& r : fce::git_take_results()) results.push_back(r);
    return !results.empty();
  }, "the rewrite finishes");
  require(results[0].ok, "the rewrite succeeds: " + results[0].message + " " + results[0].output);
  auto log = world.run(dir, {"log", "--format=%s"});
  require(log == "Add two and three\nInitial commit\n", "two commits, the squashed one with its new message: " + log);
  auto take = [&](const std::string& what) {
    std::optional<fce::GitActionResult> mine;
    settle([&] {
      for (auto& r : fce::git_take_results()) mine = r;
      return mine.has_value();
    }, what + " finishes");
    for (int i = 0; i < 400 && (fce::git_repo(tab).busy || fce::git_repo(tab).refreshing); ++i) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    return *mine;
  };
  // A planned rebase that pauses before a reword: Continue gets the message still to come.
  for (auto name : {"four", "five"}) {
    write(dir / (std::string(name) + ".txt"), name);
    world.run(dir, {"add", "."});
    world.run(dir, {"commit", "-q", "-m", std::string("Add ") + name});
  }
  settle([&] { return fce::git_history_state(tab).complete && fce::git_history_rows(tab, 0, 10).size() == 4; }, "four commits");
  rows = fce::git_history_rows(tab, 0, 10);
  todo = "pick " + rows[1].oid + "\nbreak\nreword " + rows[0].oid + "\n";
  require(fce::git_rewrite(tab, "Plan", rows[2].oid, todo, {rows[0].oid}, {"Add the fifth file\n"}, false, false, false) != 0, "the plan starts");
  auto paused = take("the plan");
  require(paused.ok && fce::git_repo(tab).operation == "rebase", "the plan pauses: " + paused.message + " " + paused.output);
  require(fce::git_repo(tab).operation_stop == "break", "at the pause");
  auto went_on = (fce::git_run(tab, "Continue", {{{"rebase", "--continue"}}}, 0), take("continue"));
  require(went_on.ok && fce::git_repo(tab).operation.empty(), "the plan finishes: " + went_on.message + " " + went_on.output);
  log = world.run(dir, {"log", "-1", "--format=%s"});
  require(log == "Add the fifth file\n", "the reword after the pause has its message: " + log);
  // Edit Contents: the commit is taken apart, its changes staged; Save Changes recommits them and replays the rest.
  settle([&] { return fce::git_history_rows(tab, 0, 10).size() == 4 && fce::git_history_rows(tab, 0, 1)[0].subject == "Add the fifth file"; }, "history");
  rows = fce::git_history_rows(tab, 0, 10);
  todo = "edit " + rows[1].oid + "\npick " + rows[0].oid + "\n";
  require(fce::git_rewrite(tab, "Edit Contents", rows[2].oid, todo, {}, {}, false, true, false) != 0, "editing starts");
  auto editing = take("edit contents");
  require(editing.ok && fce::git_repo(tab).operation_stop == "edit", "stopped to edit: " + editing.message);
  require(fce::git_repo(tab).head_oid == rows[2].oid && fce::git_repo(tab).staged == 1, "the commit's changes are staged on its parent");
  write(dir / "four.txt", "four, edited");
  fce::git_stage(tab, {"four.txt"});
  take("stage");
  auto saved = (fce::git_run(tab, "Save Changes", {{{"commit", "-q", "-F", "-"}, false, false, "Add four, edited\n"}, {{"rebase", "--continue"}}}, 0), take("save"));
  require(saved.ok && fce::git_repo(tab).operation.empty(), "saved: " + saved.message + " " + saved.output);
  log = world.run(dir, {"log", "--format=%s"});
  require(log == "Add the fifth file\nAdd four, edited\nAdd two and three\nInitial commit\n", "the edited commit and the one after it: " + log);
  require(world.run(dir, {"show", "HEAD~1:four.txt"}) == "four, edited", "with the edit");
  // A conflict, read into blocks and resolved.
  world.run(dir, {"switch", "-q", "-c", "other", "HEAD~1"});
  write(dir / "app.cpp", "int main() {\n  return 7;\n}\n");
  world.run(dir, {"commit", "-qam", "Seven"});
  world.run(dir, {"switch", "-q", "main"});
  write(dir / "app.cpp", "int main() {\n  return 8;\n}\n");
  world.run(dir, {"commit", "-qam", "Eight"});
  ProcessSpec merge;
  merge.argv = {world.git, "-C", dir.native(), "merge", "other"};
  run_process(merge);
  settle([&] { return fce::git_repo(tab).operation == "merge" && fce::git_repo(tab).conflicted == 1; }, "the merge stops with a conflict");
  fce::git_request_conflict(tab, "app.cpp");
  settle([&] { return fce::git_conflict(tab, "app.cpp").loaded; }, "the conflict is read");
  auto conflict = fce::git_conflict(tab, "app.cpp");
  int blocks = 0;
  for (const auto& b : conflict.blocks)
    if (b.conflict) {
      ++blocks;
      require(b.ours == "  return 8;\n" && b.theirs == "  return 7;\n" && b.base == "  return 0;\n", "ours, base and theirs");
    }
  require(blocks == 1, "one conflict block");
  fce::git_save_resolution(tab, "app.cpp", "int main() {\n  return 15;\n}\n", true);
  results.clear();
  settle([&] {
    for (auto& r : fce::git_take_results()) results.push_back(r);
    return !results.empty() && fce::git_repo(tab).conflicted == 0;
  }, "resolved");
  require(world.run(dir, {"show", ":app.cpp"}) == "int main() {\n  return 15;\n}\n", "the resolution is staged");
}

// Spec 12.6 and 26: action then undo gives back the starting repository; action, undo, redo gives the state after
// the action; undo after an outside change to a reference refuses and changes nothing.
void undo() {
  GitWorld world;
  auto     dir    = world.repo();
  auto     remote = world / "remote.git";
  world.run(dir, {"init", "-q", "--bare", remote.native()});
  world.run(dir, {"remote", "add", "origin", remote.native()});
  setenv("XDG_CONFIG_HOME", (world / "config").c_str(), 1);
  fce::StartOptions options;
  options.left = options.right = dir.native();
  options.restore              = false;
  options.recovery             = false;
  require(fce::start(options).ok, "engine start");
  struct Stop {
    ~Stop() { fce::stop(); }
  } stop;
  auto settle = [&](auto predicate, const std::string& message) {
    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    while (!predicate() && std::chrono::steady_clock::now() < end) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    fce::drain();
    require(predicate(), message);
  };
  fce::git_configure("", {}, "", "");
  settle([] { return fce::git_program().ready; }, "git found");
  auto tab = fce::git_open(dir.native(), true);
  settle([&] { return fce::git_repo(tab).loaded; }, "repository opened");
  // Waits for the action's result.
  auto finish = [&](uint64_t id, const std::string& what) {
    require(id != 0, what + " starts");
    std::optional<fce::GitActionResult> mine;
    settle([&] {
      for (auto& r : fce::git_take_results())
        if (r.id == id) mine = r;
      return mine.has_value();
    }, what + " finishes");
    // Let the refresh after the action land.
    auto waited = std::chrono::steady_clock::now();
    for (int i = 0; i < 400 && (fce::git_repo(tab).busy || fce::git_repo(tab).refreshing); ++i) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    if (std::getenv("FC_TEST_TIMING"))
      std::cerr << what << ": refresh " << std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - waited).count() << " ms\n";
    fce::drain();
    return *mine;
  };
  auto quiet = [&](std::vector<std::string> args) {
    ProcessSpec spec;
    spec.argv = {world.git, "-C", dir.native()};
    spec.argv.insert(spec.argv.end(), args.begin(), args.end());
    auto r = run_process(spec);
    return r.ok() ? r.out : "(" + std::to_string(r.exit_code) + ")";
  };
  // References, HEAD, upstreams, stashes, the index tree and every file of the working tree.
  auto fingerprint = [&] {
    std::string out = quiet({"for-each-ref", "--format=%(refname) %(objectname) %(upstream)", "refs/heads", "refs/tags"});
    out += "HEAD " + quiet({"symbolic-ref", "-q", "HEAD"}) + quiet({"rev-parse", "HEAD"});
    out += "stashes " + quiet({"stash", "list", "--format=%H %s"});
    out += "index " + quiet({"write-tree"});
    std::vector<std::string> files;
    for (auto it = fs::recursive_directory_iterator(dir); it != fs::recursive_directory_iterator(); ++it) {
      if (it->path().filename() == ".git") {
        it.disable_recursion_pending();
        continue;
      }
      if (fs::is_regular_file(it->path())) files.push_back(it->path().lexically_relative(dir).native());
    }
    std::sort(files.begin(), files.end());
    for (const auto& f : files) {
      std::ifstream     in((dir / f).native(), std::ios::binary);
      std::stringstream s;
      s << in.rdbuf();
      out += "file " + f + "\n" + s.str() + "\n";
    }
    return out;
  };
  auto wait_change = [&](const std::string& path) {
    settle([&] {
      for (const auto& c : fce::git_changes(tab))
        if (c.path == path) return true;
      return false;
    }, "the change to " + path + " shows");
  };
  // The contract for one action.
  auto check = [&](const std::string& what, auto act) {
    auto before = fingerprint();
    auto r      = finish(act(), what);
    require(r.ok, what + " succeeds: " + r.message + " " + r.output);
    auto after = fingerprint();
    require(after != before, what + " changes something");
    auto list = fce::git_undo_list(tab);
    require(!list.empty() && list.back().name == r.name && !list.back().undone, what + " is in the undo list");
    auto u = finish(fce::git_undo(tab), "undo " + what);
    require(u.ok, "undo " + what + " succeeds: " + u.message + " " + u.output);
    require(fingerprint() == before, "undo " + what + " gives back the starting repository:\n--- before\n" + before + "\n--- now\n" + fingerprint());
    auto d = finish(fce::git_redo(tab), "redo " + what);
    require(d.ok, "redo " + what + " succeeds: " + d.message + " " + d.output);
    require(fingerprint() == after, "redo " + what + " gives the state after it:\n--- after\n" + after + "\n--- now\n" + fingerprint());
    return r;
  };
  using Steps = fce::GitStepList;
  auto run = [&](const std::string& name, Steps steps) { return [=] { return fce::git_run(tab, name, steps, 0); }; };

  write(dir / "app.cpp", "int main() {\n  return 1;\n}\n");
  finish(fce::git_stage(tab, {"app.cpp"}), "stage");
  auto commit = check("commit", [&] {
    fce::GitCommitOptions o;
    o.message = "Return one\n";
    return fce::git_commit_changes(tab, o);
  });
  {
    // Undoing a commit puts its message back for the message box.
    auto u = finish(fce::git_undo(tab), "undo the commit again");
    require(u.value == "Return one\n\n" || u.value == "Return one\n", "the undone commit's message comes back: [" + u.value + "]");
    finish(fce::git_redo(tab), "redo the commit again");
  }
  write(dir / "README.md", "# Project\n\nSecond line.\n");
  finish(fce::git_stage(tab, {"README.md"}), "stage");
  check("amend", [&] {
    fce::GitCommitOptions o;
    o.message = "Return one, and a README line\n";
    o.amend   = true;
    return fce::git_commit_changes(tab, o);
  });
  check("new branch", run("New Branch", {{{"branch", "topic"}}}));
  check("checkout", run("Check Out", {{{"switch", "topic"}}}));
  check("checkout back", run("Check Out", {{{"switch", "main"}}}));
  check("upstream", run("Set Upstream", {{{"config", "branch.topic.remote", "origin"}}, {{"config", "branch.topic.merge", "refs/heads/topic"}}, {{"branch", "-f", "topic", "HEAD~1"}}}));
  check("delete branch", run("Delete Branch", {{{"branch", "-D", "topic"}}}));
  check("tag", run("New Tag", {{{"tag", "v1"}}}));
  // A merge of a commit on feature.
  world.run(dir, {"switch", "-q", "feature"});
  write(dir / "feature.txt", "feature\n");
  world.run(dir, {"add", "feature.txt"});
  world.run(dir, {"commit", "-q", "-m", "Feature"});
  world.run(dir, {"switch", "-q", "main"});
  check("merge", run("Merge", {{{"merge", "--no-edit", "feature"}}}));
  check("mixed reset", [&] { return fce::git_reset(tab, "HEAD~1", 1); });
  finish(fce::git_undo(tab), "back from the mixed reset");
  write(dir / "app.cpp", "int main() {\n  return 2;\n}\n");
  wait_change("app.cpp");
  check("hard reset", [&] { return fce::git_reset(tab, "HEAD~1", 3); });
  finish(fce::git_undo(tab), "back from the hard reset");
  require(quiet({"show", "HEAD:feature.txt"}) == "feature\n", "back on the merge");
  wait_change("app.cpp");
  check("discard", [&] { return fce::git_discard(tab, {"app.cpp"}); });
  write(dir / "notes.txt", "notes\n");
  wait_change("notes.txt");
  check("delete untracked", [&] { return fce::git_delete_untracked(tab, {"notes.txt"}); });
  // Discard one line of two changed ones.
  write(dir / "app.cpp", "int main() {\n  return 3;\n}\n// end\n");
  wait_change("app.cpp");
  {
    fce::GitDiffQuery query;
    query.kind = 1;
    query.path = "app.cpp";
    auto key   = fce::git_request_diff(tab, query);
    settle([&] { return fce::git_diff(tab, key).loaded; }, "the diff loads");
    auto    doc = fce::git_diff(tab, key);
    int64_t row = -1;
    for (size_t i = 0; i < doc.lines.size(); ++i)
      if (doc.lines[i].kind == 1 && doc.lines[i].text.find("end") != std::string::npos) row = int64_t(i);
    require(row >= 0, "the added line is in the diff");
    // The edited return line is paired with its new text, as rows of the list (the hunk header counted), and marked.
    int64_t old_return = -1, new_return = -1;
    for (size_t i = 0; i < doc.lines.size(); ++i) {
      if (doc.lines[i].text.find("return") == std::string::npos) continue;
      if (doc.lines[i].kind == 2) old_return = int64_t(i);
      if (doc.lines[i].kind == 1) new_return = int64_t(i);
    }
    require(old_return > 0 && new_return > 0 && doc.lines[size_t(old_return)].pair == new_return && doc.lines[size_t(new_return)].pair == old_return,
            "the edited line pairs by row");
    const auto& marked = doc.lines[size_t(new_return)];
    require(marked.mark_count == 1 && doc.runs.at(marked.run_start).start == 9 && doc.runs.at(marked.run_start).length == 1, "the new number is marked");
    // The same diff ignoring whitespace is not what git would apply: no patch is made from it (spec 7.3).
    query.ignore_whitespace = true;
    auto wkey = fce::git_request_diff(tab, query);
    settle([&] { return fce::git_diff(tab, wkey).loaded; }, "the diff ignoring whitespace loads");
    require(fce::git_apply_lines(tab, wkey, {0}, 0) == 0 && fce::git_apply_lines(tab, wkey, {0}, 2) == 0,
            "lines of a diff ignoring whitespace are neither staged nor discarded");
    check("discard lines", [&] { return fce::git_apply_lines(tab, key, {row}, 2); });
  }
  // Under diff rules a hunk with unimportant lines (hidden in the app) is still git's hunk: staging it stages them too.
  {
    write(dir / "rules.swift", "func area() -> Int {\n  let w = width\n  return w * height // area\n}\n");
    world.run(dir, {"add", "rules.swift"});
    world.run(dir, {"commit", "-q", "-m", "Rules"});
    write(dir / "rules.swift", "func area() -> Int {\n    let w = width\n  return w * height * scale // the area\n}\n");
    wait_change("rules.swift");
    fce::GitDiffRuleSet set;
    set.name     = "All other files";
    set.leading  = true;
    set.comments = true;
    fce::GitDiffDetailOptions options;
    options.rules = {set};
    fce::git_set_diff_detail(options);
    fce::GitDiffQuery query;
    query.kind = 1;
    query.path = "rules.swift";
    auto key   = fce::git_request_diff(tab, query);
    settle([&] { return fce::git_diff(tab, key).loaded && !fce::git_diff(tab, key).lines.empty(); }, "the diff loads under the rules");
    auto    doc = fce::git_diff(tab, key);
    int64_t header = -1;
    int     quiet  = 0;
    for (size_t i = 0; i < doc.lines.size(); ++i) {
      if (doc.lines[i].kind == 4 && header < 0) header = int64_t(i);
      if ((doc.lines[i].kind == 1 || doc.lines[i].kind == 2) && (doc.lines[i].flags & 1)) ++quiet;
    }
    require(header >= 0 && quiet == 2, "the reindented pair is unimportant: " + std::to_string(quiet));
    require(finish(fce::git_apply_lines(tab, key, {header}, 0), "stage a hunk with unimportant lines").ok, "the hunk stages");
    const auto staged = world.run(dir, {"diff", "--cached", "--", "rules.swift"});
    require(staged.find("+    let w = width") != std::string::npos && staged.find("* scale") != std::string::npos, "the whole hunk is staged: " + staged);
    fce::git_set_diff_detail({});
    world.run(dir, {"reset", "-q", "--hard"});
  }
  // Stashes: push with an untracked file and a staged change, pop, drop, apply.
  write(dir / "README.md", "# Project\n\nThird line.\n");
  finish(fce::git_stage(tab, {"README.md"}), "stage");
  write(dir / "scratch.txt", "scratch\n");
  wait_change("scratch.txt");
  check("stash", run("Stash", {{{"stash", "push", "--include-untracked"}}}));
  check("pop", run("Pop Stash", {{{"stash", "pop", "--index", "stash@{0}"}}}));
  finish(fce::git_run(tab, "Stash", {{{"stash", "push", "--include-untracked"}}}, 0), "stash again");
  check("drop", run("Drop Stash", {{{"stash", "drop", "stash@{0}"}}}));
  finish(fce::git_undo(tab), "the stash back");
  check("apply", run("Apply Stash", {{{"stash", "apply", "--index", "stash@{0}"}}}));
  // A push is listed and stepped over, never undone.
  world.run(dir, {"reset", "-q", "--hard"});
  world.run(dir, {"clean", "-qfd"});
  auto pushed = finish(fce::git_run(tab, "Push", {{{"push", "origin", "main"}}}, 0), "push");
  require(pushed.ok, "push succeeds: " + pushed.message);
  require(fce::git_undo_list(tab).back().kind == "remote", "the push is listed as remote");
  auto refused = finish(fce::git_undo(tab), "undo the push");
  require(!refused.ok && refused.message.find("can't be undone") != std::string::npos, "a push can't be undone: " + refused.message);
  // Something else moves the branch: undo refuses and changes nothing.
  write(dir / "app.cpp", "int main() {\n  return 4;\n}\n");
  finish(fce::git_stage(tab, {"app.cpp"}), "stage");
  fce::GitCommitOptions o;
  o.message = "Return four\n";
  require(finish(fce::git_commit_changes(tab, o), "commit").ok, "commit");
  world.run(dir, {"commit", "-q", "--allow-empty", "-m", "Outside"});
  auto outside = fingerprint();
  auto u       = finish(fce::git_undo(tab), "undo after an outside change");
  require(!u.ok && u.message.find("moved since") != std::string::npos, "undo refuses: " + u.message);
  require(fingerprint() == outside, "and changes nothing");
  // The list survives a restart (it lives in the profile).
  auto count = fce::git_undo_list(tab).size();
  require(count >= 10, "the list holds the actions: " + std::to_string(count));
  (void)commit;
}

// Spec 12.4: a commit's file or hunk change, or its reverse, applied to the working tree and left unstaged.
void apply() {
  GitWorld world;
  auto     dir = world.repo();
  const std::string middle = "// a\n// b\n// c\n// d\n// e\n// f\n// g\n// h\n";
  write(dir / "app.cpp", "int main() {\n  return 0;\n}\n" + middle + "// end\n");
  world.run(dir, {"commit", "-qam", "Longer"});
  write(dir / "app.cpp", "int main() {\n  return 1;\n}\n" + middle + "// the end\n");
  world.run(dir, {"commit", "-qam", "Two changes"});
  setenv("XDG_CONFIG_HOME", (world / "config").c_str(), 1);
  fce::StartOptions options;
  options.left = options.right = dir.native();
  options.restore              = false;
  options.recovery             = false;
  require(fce::start(options).ok, "engine start");
  struct Stop {
    ~Stop() { fce::stop(); }
  } stop;
  auto settle = [&](auto predicate, const std::string& message) {
    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    while (!predicate() && std::chrono::steady_clock::now() < end) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    fce::drain();
    require(predicate(), message);
  };
  fce::git_configure("", {}, "", "");
  settle([] { return fce::git_program().ready; }, "git found");
  auto tab = fce::git_open(dir.native(), true);
  settle([&] { return fce::git_repo(tab).loaded && !fce::git_repo(tab).head_oid.empty(); }, "repository opened");
  auto head = fce::git_repo(tab).head_oid;
  fce::GitDiffQuery query;
  query.kind   = 0;
  query.commit = head;
  query.base   = world.run(dir, {"rev-parse", "HEAD~1"}).substr(0, 40);  // As the commit page asks: against the parent.
  query.path   = "app.cpp";
  auto key     = fce::git_request_diff(tab, query);
  settle([&] { return fce::git_diff(tab, key).loaded; }, "the commit's diff loads");
  auto doc = fce::git_diff(tab, key);
  std::vector<int64_t> hunks;
  for (size_t i = 0; i < doc.lines.size(); ++i)
    if (doc.lines[i].kind == 4) hunks.push_back(int64_t(i));
  require(hunks.size() == 2, "two hunks: " + std::to_string(hunks.size()) + "\n" + doc.text);
  auto finish = [&](uint64_t id, const std::string& what) {
    require(id != 0, what + " starts");
    std::optional<fce::GitActionResult> mine;
    settle([&] {
      for (auto& r : fce::git_take_results())
        if (r.id == id) mine = r;
      return mine.has_value();
    }, what + " finishes");
    require(mine->ok, what + ": " + mine->message + " " + mine->output);
  };
  auto file = [&] {
    std::ifstream     in((dir / "app.cpp").native(), std::ios::binary);
    std::stringstream s;
    s << in.rdbuf();
    return s.str();
  };
  // Revert the second hunk only: the comment lines go, return 1 stays.
  finish(fce::git_apply_lines(tab, key, {hunks[1]}, 4), "revert a hunk");
  require(file() == "int main() {\n  return 1;\n}\n" + middle + "// end\n", "the second hunk is reverted: " + file());
  require(world.run(dir, {"diff", "--cached", "--name-only"}).empty(), "nothing staged");
  // Revert the whole file's change: as in the parent.
  world.run(dir, {"checkout", "--", "app.cpp"});
  finish(fce::git_apply_lines(tab, key, hunks, 4), "revert the file's change");
  require(file() == "int main() {\n  return 0;\n}\n" + middle + "// end\n", "the file as in the parent: " + file());
  // And apply it again: as in the commit.
  finish(fce::git_apply_lines(tab, key, hunks, 3), "apply the file's change");
  require(file() == world.run(dir, {"show", "HEAD:app.cpp"}), "the file as in the commit");
  require(world.run(dir, {"status", "--porcelain"}).empty(), "the same as HEAD, so nothing changed");
  // A change that no longer applies as is goes through a three-way merge.
  world.run(dir, {"switch", "-q", "feature"});
  write(dir / "app.cpp", "// header\nint main() {\n  return 0;\n}\n" + middle + "// end\n");
  world.run(dir, {"commit", "-qam", "Header"});
  settle([&] { return fce::git_repo(tab).branch == "feature"; }, "on feature");
  finish(fce::git_apply_lines(tab, key, hunks, 3), "apply onto a changed file");
  require(file().rfind("// header\nint main() {\n  return 1;", 0) == 0, "merged with the other change: " + file());
  require(world.run(dir, {"diff", "--cached", "--name-only"}).empty(), "and unstaged");
}

// Spec 14: the query language, its errors, moments, and queries run against a repository.
void search() {
  // Errors say where the query stops making sense.
  auto error = [](const std::string& q) {
    auto parsed = parse_query(q);
    if (!parsed.ok()) return parsed.error + "@" + std::to_string(parsed.error_at);
    Query       query;
    std::string e;
    size_t      at = 0;
    SearchContext context;
    if (!query.prepare(parsed, context, e, at)) return e + "@" + std::to_string(at);
    return std::string();
  };
  require(error("fix author:ana").empty(), "a plain query parses");
  require(error("author:") == "\"author:\" needs a value@0", "a field needs a value: " + error("author:"));
  require(error("fix (author:ana") == "The \"(\" isn't closed@4", "an open parenthesis: " + error("fix (author:ana"));
  require(error("fix) x").rfind("A \")\" without", 0) == 0, "a stray parenthesis: " + error("fix) x"));
  require(error("colour:red") == "There is no field \"colour:\"@0", "unknown fields are named: " + error("colour:red"));
  require(error("lines:1-2") == "\"lines:\" needs a \"file:\"@0", "lines needs a file: " + error("lines:1-2"));
  require(error("file:a lines:1-2 path:x").find("can't be combined") != std::string::npos, "lines and path");
  require(error("after:someday").rfind("Can't read \"someday\" as a date", 0) == 0, "bad dates are named");
  require(error("is:pretty").rfind("\"is:\" takes", 0) == 0, "is: lists its values");
  require(error("\"open quote").rfind("The quote isn't closed", 0) == 0, "an open quote");
  require(error("-is:merge not author:x (a or b) and c").empty(), "not, -, or, and, parentheses");
  // Moments, in UTC here.
  const int64_t now = 1795521600;  // 2026-11-24T12:00:00Z
  auto m = parse_moment("2026-11", now, 0);
  require(m && m->start == 1793491200 && m->end == 1796083200, "a month is its whole span");
  m = parse_moment("2026-11-24T10:30Z", now, 0);
  require(m && m->start == 1795516200 && m->end == m->start + 60, "a minute with a zone");
  m = parse_moment("2026-11-24T10:30+01:00", now, 0);
  require(m && m->start == 1795512600, "a zone offset");
  m = parse_moment("yesterday", now, 0);
  require(m && m->start == 1795392000 && m->end == 1795478400, "yesterday");
  m = parse_moment("2w", now, 0);
  require(m && m->start == now - 14 * 86400, "two weeks ago");
  require(!parse_moment("2026-13", now, 0), "no thirteenth month");
  require(path_pathspec("src/") == ":(top,glob)src/**" && path_pathspec("macos/**/*.swift") == ":(top,glob)macos/**/*.swift", "path patterns");

  // A repository with two authors, a rename, a body word and a merge.
  GitWorld world;
  auto     dir = world.repo();
  auto commit = [&](const std::string& who, const std::string& date, const std::string& message) {
    ProcessSpec spec;
    spec.argv = {world.git, "-C", dir.native(), "-c", "user.name=" + who, "-c", "user.email=" + lower_ascii(who) + "@example.org", "commit", "-q", "-m",
                 message};
    spec.set  = {{"GIT_AUTHOR_DATE", date}, {"GIT_COMMITTER_DATE", date}};
    require(run_process(spec).ok(), "commit " + message);
  };
  fs::create_directories(dir / "src" / "deep");
  write(dir / "src" / "deep" / "lanes.cpp", "const int kMaxLanes = 8;\n");
  world.run(dir, {"add", "."});
  commit("Ivo", "2026-11-02T10:00:00Z", "Add lanes\n\nThe zebra word lives in the body.");
  world.run(dir, {"mv", "app.cpp", "main.cpp"});
  commit("Ana", "2026-11-03T10:00:00Z", "Rename app to main");
  write(dir / "main.cpp", "int main() {\n  return 2;\n}\n");
  world.run(dir, {"add", "."});
  commit("Ana", "2026-11-05T10:00:00Z", "Fix the return value");
  world.run(dir, {"switch", "-q", "feature"});
  write(dir / "README.md", "# Project\n\nFeature line.\n");
  world.run(dir, {"add", "."});
  commit("Ivo", "2026-11-06T10:00:00Z", "fix readme wording");
  world.run(dir, {"switch", "-q", "main"});
  ProcessSpec merge;
  merge.argv = {world.git, "-C", dir.native(), "merge", "-q", "--no-ff", "-m", "Merge feature", "feature"};
  merge.set  = {{"GIT_AUTHOR_DATE", "2026-11-07T10:00:00Z"}, {"GIT_COMMITTER_DATE", "2026-11-07T10:00:00Z"}};
  require(run_process(merge).ok(), "merge");
  UiDispatcher dispatcher;
  auto         context = world.context(dispatcher);
  GitCommand   all;
  all.cwd  = dir.native();
  all.args = {"log", std::string("--format=tformat:") + kLogFormat, "--date-order", "--branches", "HEAD", "--"};
  auto commits = parse_log(run_git(*context, all, 1, "test", false).out);
  require(commits.size() == 6, "six commits: " + std::to_string(commits.size()));
  auto run = [&](const std::string& q) {
    Query         query;
    SearchContext sc;
    sc.me_name      = "Ana";
    sc.me_email     = "ana@example.org";
    sc.now          = now;
    sc.local_offset = 0;
    sc.scope        = {"--branches", "HEAD"};
    std::string e;
    size_t      at = 0;
    require(query.prepare(parse_query(q), sc, e, at), "the query " + q + " runs: " + e);
    TermResults results;
    for (const auto& term : query.git_terms()) {
      GitCommand c;
      c.cwd  = dir.native();
      c.args = term.args;
      auto r = run_git(*context, c, 1, "test", false);
      require(r.ok(), "git term " + term.key + ": " + r.err);
      results[term.key] = parse_term(term, r.out);
    }
    std::string out;
    for (const auto& c : commits)
      if (query.matches(c, results)) out += (out.empty() ? "" : "|") + c.subject;
    return out;
  };
  require(run("fix") == "fix readme wording|Fix the return value", "a word ignores case: " + run("fix"));
  require(run("Fix") == "Fix the return value", "an upper-case letter makes it exact: " + run("Fix"));
  require(run("zebra") == "Add lanes", "a word in a body is found by git: " + run("zebra"));
  require(run("author:ivo -is:merge") == "fix readme wording|Add lanes", "author and not: " + run("author:ivo -is:merge"));
  require(run("author:me") == "Merge feature|Fix the return value|Rename app to main|Initial commit", "author:me is the configured identity: " + run("author:me"));
  require(run("path:src/**/*.cpp") == "Add lanes", "a glob crosses folders: " + run("path:src/**/*.cpp"));
  require(run("path:src/") == "Add lanes", "a folder: " + run("path:src/"));
  require(run("file:main.cpp") == "Fix the return value|Rename app to main|Initial commit", "a file through its rename: " + run("file:main.cpp"));
  require(run("text:kMaxLanes") == "Add lanes", "text added: " + run("text:kMaxLanes"));
  require(run("after:2026-11-03 before:2026-11-06") == "Fix the return value|Rename app to main", "dates: " + run("after:2026-11-03 before:2026-11-06"));
  require(run("date:2026-11-06") == "fix readme wording", "a day: " + run("date:2026-11-06"));
  require(run("(author:ana or author:ivo) subject:readme") == "fix readme wording", "or in parentheses: " + run("(author:ana or author:ivo) subject:readme"));
  require(run("is:merge") == "Merge feature" && run("parents:>1") == "Merge feature", "merges");
  require(run("is:root") == "Initial commit", "the root");
  require(run("file:main.cpp lines:2-2") == "Fix the return value|Initial commit", "the history of a line: " + run("file:main.cpp lines:2-2"));
  require(run("on:feature -on:main").empty() && run("range:main..feature").empty(), "feature is merged into main");
  require(run(commits.back().oid.substr(0, 9)) == "Initial commit", "a bare hash prefix");
  require(run("hash:" + commits.back().oid.substr(0, 7)) == "Initial commit", "hash:");
  require(run("/^(Fix|Add) /") == "Fix the return value|Add lanes", "a regular expression on the subject: " + run("/^(Fix|Add) /"));
}

// Spec 15.2: blame of the working tree and of a commit, filled in as git reports it.
void blame() {
  GitWorld world;
  auto     dir = world.repo();
  auto commit = [&](const std::string& who, const std::string& message) {
    ProcessSpec spec;
    spec.argv = {world.git, "-C", dir.native(), "-c", "user.name=" + who, "-c", "user.email=" + lower_ascii(who) + "@example.org", "commit", "-qam", message};
    require(run_process(spec).ok(), "commit " + message);
  };
  write(dir / "app.cpp", "int main() {\n  return 0;\n}\n// by ivo\n");
  commit("Ivo", "Ivo's line");
  write(dir / "app.cpp", "int main() {\n  return 3;\n}\n// by ivo\n");
  commit("Ana", "Return three");
  write(dir / "picture.bin", std::string("\x89PNG\0\0\0", 7));
  world.run(dir, {"add", "picture.bin"});
  commit("Ana", "A picture");
  write(dir / "app.cpp", "int main() {\n  return 3;\n}\n// by ivo\n// not committed\n");
  setenv("XDG_CONFIG_HOME", (world / "config").c_str(), 1);
  fce::StartOptions options;
  options.left = options.right = dir.native();
  options.restore              = false;
  options.recovery             = false;
  require(fce::start(options).ok, "engine start");
  struct Stop {
    ~Stop() { fce::stop(); }
  } stop;
  auto settle = [&](auto predicate, const std::string& message) {
    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    while (!predicate() && std::chrono::steady_clock::now() < end) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    fce::drain();
    require(predicate(), message);
  };
  fce::git_configure("", {}, "", "");
  settle([] { return fce::git_program().ready; }, "git found");
  auto tab = fce::git_open(dir.native(), true);
  settle([&] { return fce::git_repo(tab).loaded; }, "repository opened");
  // The working tree: the uncommitted line, Ana's change, Ivo's line, the initial lines.
  auto key = fce::git_request_blame(tab, "app.cpp", "", false, false, true, false);
  settle([&] { return fce::git_blame(tab, key).done; }, "the working tree's blame finishes");
  auto b = fce::git_blame(tab, key);
  require(!b.failed && b.lines.size() == 5, "five lines: " + b.error);
  std::vector<std::string> who(5);
  int64_t covered = 0;
  for (const auto& run : b.runs) {
    require(run.commit >= 0, "every run names its commit");
    const auto& c = b.commits[size_t(run.commit)];
    for (int64_t i = run.start; i < run.start + run.count; ++i) who[size_t(i)] = c.uncommitted ? "uncommitted" : c.author;
    covered += run.count;
  }
  require(covered == 5, "the runs cover every line");
  require(who[0] == "Ana Test" && who[1] == "Ana" && who[3] == "Ivo" && who[4] == "uncommitted",
          "who changed each line: " + who[0] + "," + who[1] + "," + who[2] + "," + who[3] + "," + who[4]);
  // Blame Before This Change: the run of line 2 knows its parent version.
  const GitBlameRun* second = nullptr;
  for (const auto& run : b.runs)
    if (run.start <= 1 && 1 < run.start + run.count) second = &run;
  require(second && !second->previous_oid.empty() && second->previous_path == "app.cpp", "line 2 has a version before its change");
  auto before = fce::git_request_blame(tab, second->previous_path, second->previous_oid, false, false, true, false);
  settle([&] { return fce::git_blame(tab, before).done; }, "the earlier blame finishes");
  auto earlier = fce::git_blame(tab, before);
  require(earlier.lines.size() == 4 && earlier.lines[1] == "  return 0;", "the file as it was before");
  // A binary file is refused in words.
  auto picture = fce::git_request_blame(tab, "picture.bin", "", false, false, true, false);
  settle([&] { return fce::git_blame(tab, picture).failed; }, "binary refused");
  require(fce::git_blame(tab, picture).binary, "as a binary file");
}

// Spec 15.3: the tree at a commit: copies of a file or folder as of a commit, restoring a version, comparing with the working tree.
void tree() {
  GitWorld world;
  auto     dir = world.repo();
  fs::create_directories(dir / "docs" / "deep");
  write(dir / "docs" / "a.md", "A, first\n");
  write(dir / "docs" / "deep" / "b.md", "B, first\n");
  world.run(dir, {"add", "."});
  world.run(dir, {"commit", "-qm", "Docs"});
  auto first = world.run(dir, {"rev-parse", "HEAD"}).substr(0, 40);
  write(dir / "docs" / "a.md", "A, second\n");
  world.run(dir, {"commit", "-qam", "Second"});
  write(dir / "docs" / "a.md", "A, uncommitted\n");
  setenv("XDG_CONFIG_HOME", (world / "config").c_str(), 1);
  fce::StartOptions options;
  options.left = options.right = dir.native();
  options.restore              = false;
  options.recovery             = false;
  require(fce::start(options).ok, "engine start");
  struct Stop {
    ~Stop() { fce::stop(); }
  } stop;
  auto settle = [&](auto predicate, const std::string& message) {
    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    while (!predicate() && std::chrono::steady_clock::now() < end) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    fce::drain();
    require(predicate(), message);
  };
  fce::git_configure("", {}, "", "");
  settle([] { return fce::git_program().ready; }, "git found");
  auto tab = fce::git_open(dir.native(), true);
  settle([&] { return fce::git_repo(tab).loaded; }, "repository opened");
  auto finish = [&](uint64_t id, const std::string& what) {
    require(id != 0, what + " starts");
    std::optional<fce::GitActionResult> mine;
    settle([&] {
      for (auto& r : fce::git_take_results())
        if (r.id == id) mine = r;
      return mine.has_value();
    }, what + " finishes");
    require(mine->ok, what + ": " + mine->message + " " + mine->output);
    for (int i = 0; i < 400 && (fce::git_repo(tab).busy || fce::git_repo(tab).refreshing); ++i) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
  };
  auto read = [](const Filepath& file) {
    std::ifstream     in(file.native(), std::ios::binary);
    std::stringstream s;
    s << in.rdbuf();
    return s.str();
  };
  auto out = world / "out";
  fs::create_directories(out);
  finish(fce::git_save_version(tab, first, "docs/a.md", (out / "a.md").native()), "save a file");
  require(read(out / "a.md") == "A, first\n", "the file as of the first commit");
  finish(fce::git_save_version(tab, first, "docs", (out / "docs").native()), "save a folder");
  require(read(out / "docs" / "a.md") == "A, first\n" && read(out / "docs" / "deep" / "b.md") == "B, first\n", "the folder with everything below");
  // Compare with Working Tree: the first commit against the file as it is now.
  fce::GitDiffQuery compare;
  compare.kind = 4;
  compare.base = first;
  compare.path = "docs/a.md";
  auto key     = fce::git_request_diff(tab, compare);
  settle([&] { return fce::git_diff(tab, key).loaded; }, "the comparison loads");
  auto diff = fce::git_diff(tab, key);
  require(diff.text.find("-A, first") != std::string::npos && diff.text.find("+A, uncommitted") != std::string::npos, "first against now: " + diff.text);
  // Restore This Version keeps a copy; undo brings back the uncommitted text, redo the version again.
  finish(fce::git_restore_version(tab, first, "docs/a.md"), "restore");
  require(read(dir / "docs" / "a.md") == "A, first\n", "the version is in the working tree");
  finish(fce::git_undo(tab), "undo the restore");
  require(read(dir / "docs" / "a.md") == "A, uncommitted\n", "undo brings the uncommitted text back");
  finish(fce::git_redo(tab), "redo the restore");
  require(read(dir / "docs" / "a.md") == "A, first\n", "redo restores the version again");
}

// Spec 20.6: a repository on an SSH host, through a stand-in ssh that runs the command here as sshd would.
void remote() {
  GitWorld world;
  auto     dir  = world.repo();
  auto     fake = world / "fake-ssh";
  write(fake, "#!/bin/sh\n"
              "# Drops the options and the host, then runs the remote command with sh -c, as sshd does.\n"
              "while [ $# -gt 0 ]; do case \"$1\" in -o) shift 2;; -T) shift;; --) shift; break;; *) shift;; esac; done\n"
              "exec /bin/sh -c \"$*\"\n");
  fs::permissions(fake, fs::perms::owner_all);
  setenv("FC_SSH_BIN", fake.c_str(), 1);
  setenv("XDG_CONFIG_HOME", (world / "config").c_str(), 1);
  fce::StartOptions options;
  options.left = options.right = dir.native();
  options.restore              = false;
  options.recovery             = false;
  require(fce::start(options).ok, "engine start");
  struct Stop {
    ~Stop() {
      fce::stop();
      unsetenv("FC_SSH_BIN");
    }
  } stop;
  auto settle = [&](auto predicate, const std::string& message, int seconds = 30) {
    auto end = std::chrono::steady_clock::now() + std::chrono::seconds(seconds);
    while (!predicate() && std::chrono::steady_clock::now() < end) {
      fce::drain();
      std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    fce::drain();
    require(predicate(), message);
  };
  uint64_t tab = 0;
  auto finish = [&](uint64_t id, const std::string& what) {
    require(id != 0, what + " starts");
    std::optional<fce::GitActionResult> mine;
    settle([&] {
      for (auto& r : fce::git_take_results())
        if (r.id == id) mine = r;
      return mine.has_value();
    }, what + " finishes");
    require(mine->ok, what + ": " + mine->message + " " + mine->output);
    // The refresh after the action, as the list shows it.
    settle([&] { return !fce::git_repo(tab).busy && !fce::git_repo(tab).refreshing; }, what + " is read again");
  };
  fce::git_configure("", {}, "", "");
  settle([] { return fce::git_program().ready; }, "git found");
  const std::string host = "ssh://testhost" + dir.native();
  tab = fce::git_open(host, true);
  settle([&] { return fce::git_repo(tab).loaded; }, "the repository on the host opens: " + fce::git_repo(tab).status_error);
  auto info = fce::git_repo(tab);
  // git reports the host's real path (/private/var/… for /var/… here).
  require(info.path == "ssh://testhost" + fs::canonical(dir).native() && info.branch == "main", "its path keeps the host: " + info.path);
  require(info.git_dir.rfind("ssh://testhost/", 0) == 0, "and so does its Git directory: " + info.git_dir);
  settle([&] { return fce::git_history_state(tab).complete && fce::git_history_state(tab).count == 1; }, "its history");
  // A change is seen by polling, staged and committed there.
  write(dir / "app.cpp", "int main() {\n  return 9;\n}\n");
  settle([&] { return fce::git_repo(tab).unstaged == 1; }, "polling sees the change", 20);
  finish(fce::git_stage(tab, {"app.cpp"}), "stage on the host");
  require(fce::git_repo(tab).staged == 1, "staged");
  fce::GitCommitOptions o;
  o.message = "Nine on the host\n";
  finish(fce::git_commit_changes(tab, o), "commit on the host");
  require(world.run(dir, {"log", "-1", "--format=%s"}) == "Nine on the host\n", "the commit is there");
  // Blame of the working tree reads the file over the connection.
  auto key = fce::git_request_blame(tab, "app.cpp", "", false, false, true, false);
  settle([&] { return fce::git_blame(tab, key).done; }, "blame on the host");
  require(fce::git_blame(tab, key).lines.size() == 3, "blame has the file's lines");
  // Discard keeps a snapshot (made there) and undo brings the text back.
  write(dir / "app.cpp", "int main() {\n  return 10;\n}\n");
  settle([&] { return fce::git_repo(tab).unstaged == 1; }, "the next change", 20);
  bool seen = false;
  for (const auto& c : fce::git_changes(tab)) seen |= c.path == "app.cpp";
  require(seen, "the change is listed");
  finish(fce::git_discard(tab, {"app.cpp"}), "discard on the host");
  require(world.run(dir, {"show", "HEAD:app.cpp"}) == "int main() {\n  return 9;\n}\n", "HEAD unchanged");
  finish(fce::git_undo(tab), "undo the discard");
  std::ifstream     in((dir / "app.cpp").native());
  std::stringstream s;
  s << in.rdbuf();
  require(s.str() == "int main() {\n  return 10;\n}\n", "the discarded text is back: " + s.str());
  // History edits on the host: a squash, through a shell script written to the host's Git directory.
  world.run(dir, {"commit", "-qam", "Ten"});
  world.run(dir, {"commit", "-q", "--allow-empty", "-m", "Empty one"});
  settle([&] { return fce::git_history_state(tab).complete && fce::git_history_rows(tab, 0, 1).size() == 1 &&
                      fce::git_history_rows(tab, 0, 1)[0].subject == "Empty one"; }, "the new commits are listed", 20);
  auto rows  = fce::git_history_rows(tab, 0, 3);
  auto todo  = "pick " + rows[1].oid + "\nsquash " + rows[0].oid + "\n";
  finish(fce::git_rewrite(tab, "Squash", rows[2].oid, todo, {rows[0].oid}, {"Ten, squashed on the host\n"}, false, false, false), "squash on the host");
  require(world.run(dir, {"log", "-1", "--format=%s"}) == "Ten, squashed on the host\n", "the squash with its message: " + world.run(dir, {"log", "-2", "--format=%s"}));
  for (auto it = fs::directory_iterator(dir / ".git"); it != fs::directory_iterator(); ++it)
    require(it->path().filename().native().rfind("fc-rewrite-", 0) != 0, "the helper's folder is removed from the Git directory");
  // The planner on a range with a merge: git builds the list (--rebase-merges) and the helper changes the actions.
  auto before = world.run(dir, {"rev-parse", "HEAD"}).substr(0, 40);
  world.run(dir, {"switch", "-q", "-c", "side"});
  write(dir / "side.txt", "side\n");
  world.run(dir, {"add", "side.txt"});
  world.run(dir, {"commit", "-qm", "Side work"});
  world.run(dir, {"switch", "-q", "main"});
  world.run(dir, {"merge", "-q", "--no-ff", "-m", "Merge side", "side"});
  write(dir / "after.txt", "after\n");
  world.run(dir, {"add", "after.txt"});
  world.run(dir, {"commit", "-qm", "After the merge"});
  auto after = world.run(dir, {"rev-parse", "HEAD"}).substr(0, 40);
  settle([&] { return fce::git_repo(tab).head_oid == after; }, "the new commits are read", 20);
  finish(fce::git_rewrite(tab, "Reword", before, after + " reword\n", {after}, {"After the merge, reworded\n"}, false, false, false, true),
         "reword past a merge on the host");
  require(world.run(dir, {"log", "-1", "--format=%s"}) == "After the merge, reworded\n", "the reword: " + world.run(dir, {"log", "-3", "--format=%s"}));
  require(world.run(dir, {"rev-list", "--merges", "--count", before + "..HEAD"}) == "1\n", "the merge is kept");
  world.run(dir, {"branch", "-D", "side"});
  // A merge that stops: the operation is read through one call.
  world.run(dir, {"switch", "-q", "feature"});
  write(dir / "app.cpp", "int main() {\n  return 11;\n}\n");
  world.run(dir, {"commit", "-qam", "Eleven"});
  world.run(dir, {"switch", "-q", "main"});
  ProcessSpec merge;
  merge.argv = {world.git, "-C", dir.native(), "merge", "feature"};
  run_process(merge);
  settle([&] { return fce::git_repo(tab).operation == "merge" && fce::git_repo(tab).conflicted == 1; }, "the merge in progress is read", 20);
}

// Spec 13.3: the merge in blocks, the changes that merged by themselves told apart from the conflicts.
void merge3() {
  GitWorld   world;
  auto       dir = world / "merge3";
  fs::create_directories(dir);
  const std::string base = "a\nb\nc\nd\ne\nf\ng\n", ours = "a\nB\nc\nd\ne\nF1\ng\n", theirs = "a\nb\nc\nd\ne\nF2\ng\nh\n";
  write(dir / "base", base);
  write(dir / "ours", ours);
  write(dir / "theirs", theirs);
  auto diff = [&](const char* other) {
    ProcessSpec spec;
    spec.argv = {world.git, "diff", "--no-index", "--no-color", "-U0", (dir / "base").native(), (dir / other).native()};
    return run_process(spec).out;
  };
  auto blocks = three_way_blocks(base, ours, theirs, diff("ours"), diff("theirs"));
  std::string shape;
  for (const auto& b : blocks) shape += b.conflict ? "[conflict:" + b.ours + "|" + b.theirs + "]" : b.side.empty() ? b.text : "<" + b.side + ":" + b.text + ">";
  require(shape == "a\n<ours:B\n>c\nd\ne\n[conflict:F1\n|F2\n]g\n<theirs:h\n>", "the blocks: " + shape);
  ProcessSpec merge;
  merge.argv = {world.git, "merge-file", "-p", (dir / "ours").native(), (dir / "base").native(), (dir / "theirs").native()};
  require(run_process(merge).exit_code == 1, "git merge-file finds the same one conflict");
  // Both sides making the same change merges by itself too.
  auto same = three_way_blocks("x\n", "y\n", "y\n", "@@ -1 +1 @@\n-x\n+y\n", "@@ -1 +1 @@\n-x\n+y\n");
  require(same.size() == 1 && !same[0].conflict && same[0].side == "both" && same[0].text == "y\n", "the same change on both sides");
}

int main(int argc, char** argv) {
  try {
    // One case, several, or all of them.
    std::vector<std::string> names;
    for (int i = 1; i < argc; ++i) names.push_back(argv[i]);
    if (names.empty()) names.push_back("all");
    // The engine starts once per process (stop closes it for good), so with several cases each engine case runs in a
    // process of its own.
    const bool alone = names.size() == 1 && names[0] != "all";
    auto       child = [&](const char* name) {
      ProcessSpec spec;
      spec.argv   = {argv[0], name};
      auto result = run_process(spec);
      std::cout << result.out;
      require(result.ok(), std::string("git ") + name + ": " + result.err);
    };
    for (const auto& name : names) {
      bool found = false;
#define RUN(n)                         \
  if (name == #n || name == "all") {   \
    n();                               \
    found = true;                      \
    std::cout << "PASS git " #n "\n"; \
  }
#define RUN_ENGINE(n)                  \
  if (name == #n || name == "all") {   \
    if (alone) {                       \
      n();                             \
      std::cout << "PASS git " #n "\n"; \
    } else {                           \
      child(#n);                       \
    }                                  \
    found = true;                      \
  }
      RUN(process) RUN(program) RUN(parse) RUN(discover) RUN(status) RUN(refs) RUN(log) RUN(watch) RUN(service) RUN(graph) RUN(history)
      RUN(commit) RUN(diff) RUN(detail) RUN(rules) RUN(syntax) RUN(syntax_speed) RUN(patch) RUN(snapshots) RUN(search) RUN(merge3) RUN_ENGINE(rewrite) RUN_ENGINE(undo) RUN_ENGINE(apply) RUN_ENGINE(blame) RUN_ENGINE(tree) RUN_ENGINE(remote)
      require(found, "unknown git case " + name);
    }
  } catch (const std::exception& e) {
    std::cerr << e.what() << "\n";
    return 1;
  }
}
