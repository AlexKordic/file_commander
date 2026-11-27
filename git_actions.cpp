#include "git_actions.hpp"

#include "git_repo.hpp"

#include <boost/filesystem.hpp>

#include <atomic>
#include <sys/stat.h>
#include <unistd.h>

namespace fcgit {

std::set<int> hunk_lines(const DiffFile& file, int hunk) {
  std::set<int> out;
  int           index = 0;
  for (int h = 0; h < int(file.hunks.size()); ++h) {
    for (size_t i = 0; i < file.hunks[size_t(h)].lines.size(); ++i, ++index)
      if (h == hunk) out.insert(index);
  }
  return out;
}

namespace {

std::string quote_path(const std::string& path) {
  // A path with characters git would quote is written quoted; the rest as is.
  bool plain = true;
  for (unsigned char c : path)
    if (c < 0x20 || c == '"' || c == '\\' || c == 0x7f) plain = false;
  if (plain) return path;
  std::string out = "\"";
  for (unsigned char c : path) {
    switch (c) {
    case '"': out += "\\\""; break;
    case '\\': out += "\\\\"; break;
    case '\n': out += "\\n"; break;
    case '\t': out += "\\t"; break;
    default:
      if (c < 0x20 || c == 0x7f) {
        char buffer[8];
        snprintf(buffer, sizeof buffer, "\\%03o", c);
        out += buffer;
      } else {
        out += char(c);
      }
    }
  }
  return out + "\"";
}

}  // namespace

std::string partial_patch(const DiffFile& file, const std::set<int>& chosen, PatchMode mode) {
  const bool reverse = mode != PatchMode::Stage;
  // Is every changed line chosen? Only then may the patch create or delete the file.
  bool whole = chosen.empty();
  if (!whole) {
    whole     = true;
    int index = 0;
    for (const auto& hunk : file.hunks)
      for (const auto& line : hunk.lines) {
        if ((line.kind == DiffLine::Kind::Added || line.kind == DiffLine::Kind::Removed) && !chosen.count(index)) whole = false;
        ++index;
      }
  }
  // Staging always goes into an existing entry (an untracked file is added with -N first).
  const bool creates = whole && file.new_file && mode != PatchMode::Stage;
  const bool deletes = whole && file.deleted;
  std::string body;
  bool        any = false;
  int         index = 0;
  for (const auto& hunk : file.hunks) {
    std::vector<std::string> lines;
    int  old_count = 0, new_count = 0;
    bool hunk_changes = false;
    // What the previous line became, so a "no newline" marker follows only a line that is kept.
    bool previous_kept = false;
    for (const auto& line : hunk.lines) {
      const bool picked = chosen.empty() || chosen.count(index);
      ++index;
      switch (line.kind) {
      case DiffLine::Kind::Context:
        lines.push_back(" " + line.text);
        ++old_count;
        ++new_count;
        previous_kept = true;
        break;
      case DiffLine::Kind::Added:
        if (picked) {
          lines.push_back("+" + line.text);
          ++new_count;
          hunk_changes = previous_kept = true;
        } else if (reverse) {
          // Reversing: an added line that stays is in the postimage, so it is context.
          lines.push_back(" " + line.text);
          ++old_count;
          ++new_count;
          previous_kept = true;
        } else {
          previous_kept = false;
        }
        break;
      case DiffLine::Kind::Removed:
        if (picked) {
          lines.push_back("-" + line.text);
          ++old_count;
          hunk_changes = previous_kept = true;
        } else if (!reverse) {
          // Staging: a removed line that stays is still in the index, so it is context.
          lines.push_back(" " + line.text);
          ++old_count;
          ++new_count;
          previous_kept = true;
        } else {
          previous_kept = false;
        }
        break;
      case DiffLine::Kind::NoNewline:
        if (previous_kept) lines.push_back("\\" + line.text);
        break;
      }
    }
    if (!hunk_changes) continue;
    any = true;
    body += "@@ -" + std::to_string(hunk.old_start) + "," + std::to_string(old_count) + " +" + std::to_string(hunk.old_start) + "," +
            std::to_string(new_count) + " @@\n";
    for (const auto& l : lines) body += l + "\n";
  }
  if (!any) return {};
  const auto  old_path = file.old_path.empty() ? file.new_path : file.old_path;
  const auto  new_path = file.new_path.empty() ? file.old_path : file.new_path;
  std::string header   = "diff --git " + quote_path("a/" + old_path) + " " + quote_path("b/" + new_path) + "\n";
  if (creates) header += "new file mode " + (file.new_mode.empty() ? std::string("100644") : file.new_mode) + "\n";
  else if (deletes) header += "deleted file mode " + (file.old_mode.empty() ? std::string("100644") : file.old_mode) + "\n";
  header += "--- " + (creates ? std::string("/dev/null") : quote_path("a/" + old_path)) + "\n";
  header += "+++ " + (deletes ? std::string("/dev/null") : quote_path("b/" + new_path)) + "\n";
  return header + body;
}

std::string snapshot(GitContext& context, uint64_t repo, const RepoPaths& paths, const std::vector<std::string>& files, const std::string& reason,
                     const SnapshotLimits& limits, std::vector<std::string>& skipped, std::string& error) {
  static std::atomic<int> counter{0};
  const auto&             work = paths.work;
  std::vector<std::string> kept;
  std::vector<std::string> modes;
  int64_t                  total = 0;
  if (auto where = split_host(work); !where.host.empty()) {
    // On a host: one call lists each file (folders by their files) with its kind, size and whether it is executable.
    std::string script = "cd " + sh_quote(where.path) + " || exit 1; for f in";
    for (const auto& file : files) script += " " + sh_quote(file);
    script += "; do if [ -L \"$f\" ]; then printf 'L\\t0\\t0\\t%s\\n' \"$f\"; elif [ -f \"$f\" ]; then x=0; [ -x \"$f\" ] && x=1;"
              " printf 'F\\t%s\\t%s\\t%s\\n' \"$(wc -c < \"$f\" | tr -d ' ')\" \"$x\" \"$f\";"
              " elif [ -d \"$f\" ]; then find \"$f\" -type f | while IFS= read -r g; do x=0; [ -x \"$g\" ] && x=1;"
              " printf 'F\\t%s\\t%s\\t%s\\n' \"$(wc -c < \"$g\" | tr -d ' ')\" \"$x\" \"$g\"; done; fi; done";
    ProcessSpec spec;
    spec.argv = ssh_prefix(where.host);
    spec.argv.push_back(script);
    spec.timeout = std::chrono::seconds(60);
    auto listed  = run_process(spec);
    for (const auto& line : split_lines(listed.out)) {
      auto a = line.find('\t'), b = line.find('\t', a + 1), c = line.find('\t', b + 1);
      if (a == std::string::npos || b == std::string::npos || c == std::string::npos) continue;
      auto    kind = line.substr(0, a);
      int64_t size = 0;
      try {
        size = std::stoll(line.substr(a + 1, b - a - 1));
      } catch (...) {}
      auto rel = line.substr(c + 1);
      while (rel.rfind("./", 0) == 0) rel = rel.substr(2);
      if (kind == "L") {
        kept.push_back(rel);
        modes.push_back("120000");
        continue;
      }
      if (size > limits.file_bytes || total + size > limits.total_bytes) {
        skipped.push_back(rel);
        continue;
      }
      total += size;
      kept.push_back(rel);
      modes.push_back(line.substr(b + 1, c - b - 1) == "1" ? "100755" : "100644");
    }
  }
  for (const auto& file : is_on_host(work) ? std::vector<std::string>{} : files) {
    struct stat st {};
    auto full = work + "/" + file;
    if (::lstat(full.c_str(), &st) != 0) continue;  // Nothing on disk to keep (a deleted file comes back from the index).
    if (S_ISDIR(st.st_mode)) {
      // A folder (untracked): every file in it.
      boost::system::error_code ec;
      for (boost::filesystem::recursive_directory_iterator it(full, ec), end; it != end && !ec; it.increment(ec)) {
        if (!it->is_regular_file(ec)) continue;
        auto rel = it->path().native().substr(work.size() + 1);
        auto size = int64_t(boost::filesystem::file_size(it->path(), ec));
        if (size > limits.file_bytes || total + size > limits.total_bytes) {
          skipped.push_back(rel);
          continue;
        }
        total += size;
        kept.push_back(rel);
        modes.push_back(::access(it->path().c_str(), X_OK) == 0 ? "100755" : "100644");
      }
      continue;
    }
    if (S_ISLNK(st.st_mode)) {
      kept.push_back(file);
      modes.push_back("120000");
      continue;
    }
    if (!S_ISREG(st.st_mode)) continue;
    if (st.st_size > limits.file_bytes || total + st.st_size > limits.total_bytes) {
      skipped.push_back(file);
      continue;
    }
    total += st.st_size;
    kept.push_back(file);
    modes.push_back((st.st_mode & S_IXUSR) ? "100755" : "100644");
  }
  if (kept.empty()) return {};
  // The files' bytes as they are on disk, without filters, so they come back exactly.
  GitCommand hash;
  hash.cwd        = work;
  hash.read       = false;
  hash.args       = {"hash-object", "-w", "--no-filters", "--stdin-paths"};
  hash.feed_input = true;
  for (const auto& file : kept) hash.input += file + "\n";
  auto hashed = run_git(context, hash, repo, "snapshot", true);
  if (!hashed.ok()) {
    error = "Couldn't keep a copy of the files: " + hashed.err;
    return {};
  }
  auto oids = split_lines(hashed.out);
  if (oids.size() != kept.size()) {
    error = "Couldn't keep a copy of the files";
    return {};
  }
  // The temporary index lives in the Git directory, as the host sees it when the repository is on one.
  auto index_at = paths.git_dir + "/fc-snapshot-index-" + std::to_string(::getpid()) + "-" + std::to_string(++counter);
  auto index    = split_host(index_at).path;
  struct Remove {
    std::string path;
    ~Remove() {
      if (is_on_host(path)) {
        std::string error;
        auto        where = split_host(path);
        auto        slash = where.path.rfind('/');
        remove_below(on_host(where.host, where.path.substr(0, slash)), {where.path.substr(slash + 1)}, error);
      } else {
        ::unlink(path.c_str());
      }
    }
  } remove{index_at};
  GitCommand update;
  update.cwd        = work;
  update.read       = false;
  update.args       = {"update-index", "--add", "-z", "--index-info"};
  update.env        = {{"GIT_INDEX_FILE", index}};
  update.feed_input = true;
  for (size_t i = 0; i < kept.size(); ++i) update.input += modes[i] + " " + oids[i] + "\t" + kept[i] + std::string(1, '\0');
  auto updated = run_git(context, update, repo, "snapshot", true);
  if (!updated.ok()) {
    error = "Couldn't keep a copy of the files: " + updated.err;
    return {};
  }
  GitCommand tree;
  tree.cwd  = work;
  tree.read = false;
  tree.args = {"write-tree"};
  tree.env  = {{"GIT_INDEX_FILE", index}};
  auto written = run_git(context, tree, repo, "snapshot", true);
  if (!written.ok()) {
    error = "Couldn't keep a copy of the files: " + written.err;
    return {};
  }
  GitCommand commit;
  commit.cwd  = work;
  commit.read = false;
  commit.args = {"commit-tree", split_lines(written.out).at(0), "-m", "File Commander snapshot: " + reason};
  // A snapshot needs no identity of the user's.
  commit.env = {{"GIT_AUTHOR_NAME", "File Commander"}, {"GIT_AUTHOR_EMAIL", "snapshots@file-commander.invalid"},
                {"GIT_COMMITTER_NAME", "File Commander"}, {"GIT_COMMITTER_EMAIL", "snapshots@file-commander.invalid"}};
  auto committed = run_git(context, commit, repo, "snapshot", true);
  if (!committed.ok()) {
    error = "Couldn't keep a copy of the files: " + committed.err;
    return {};
  }
  auto oid = split_lines(committed.out).at(0);
  GitCommand ref;
  ref.cwd  = work;
  ref.read = false;
  ref.args = {"update-ref", "refs/file-commander/snapshots/" + std::to_string(int64_t(now_seconds() * 1000)) + "-" + std::to_string(counter), oid};
  auto kept_ref = run_git(context, ref, repo, "snapshot", true);
  if (!kept_ref.ok()) {
    error = "Couldn't keep a copy of the files: " + kept_ref.err;
    return {};
  }
  return oid;
}

RefState read_state(GitContext& context, const RepoPaths& paths, uint64_t repo) {
  RefState   state;
  GitCommand refs;
  refs.cwd  = paths.work.empty() ? paths.git_dir : paths.work;
  refs.args = {"for-each-ref", "--format=%(refname)%00%(objectname)%00%(upstream:remotename)%00%(upstream:remoteref)", "refs/heads", "refs/tags"};
  auto r    = run_git(context, refs, repo, "undo", false);
  for (const auto& line : split_lines(r.out)) {
    std::vector<std::string> fields;
    size_t                   from = 0;
    for (size_t at; (at = line.find('\0', from)) != std::string::npos; from = at + 1) fields.push_back(line.substr(from, at - from));
    fields.push_back(line.substr(from));
    if (fields.size() < 2) continue;
    state.refs[fields[0]] = fields[1];
    if (fields.size() >= 4 && !fields[2].empty()) state.upstreams[fields[0]] = {fields[2], fields[3]};
  }
  GitCommand head = refs;
  head.args       = {"symbolic-ref", "-q", "HEAD"};
  auto h          = run_git(context, head, repo, "undo", false);
  if (h.ok()) state.head_ref = split_lines(h.out).empty() ? "" : split_lines(h.out)[0];
  GitCommand oid = refs;
  oid.args       = {"rev-parse", "--verify", "-q", "HEAD"};
  auto o         = run_git(context, oid, repo, "undo", false);
  if (o.ok() && !split_lines(o.out).empty()) state.head_oid = split_lines(o.out)[0];
  GitCommand stashes = refs;
  stashes.args       = {"stash", "list", "--format=%H%x00%gs"};
  auto s             = run_git(context, stashes, repo, "undo", false);
  for (const auto& line : split_lines(s.out)) {
    auto zero = line.find('\0');
    if (zero != std::string::npos) state.stashes.emplace_back(line.substr(0, zero), line.substr(zero + 1));
  }
  return state;
}

ActionResult apply_state(GitContext& context, const RepoPaths& paths, uint64_t repo, const RefState& from, const RefState& to,
                         const std::string& reset_mode, const std::string& snapshot, const std::vector<std::string>& snapshot_paths) {
  ActionResult r;
  auto         now = read_state(context, paths, repo);
  auto run = [&](std::vector<std::string> args, const std::string& what) {
    GitCommand command;
    command.cwd  = paths.work;
    command.read = false;
    command.args = std::move(args);
    auto result  = run_git(context, command, repo, "Undo", true);
    r.output += result.out + result.err;
    if (!result.ok()) {
      r.ok      = false;
      r.kind    = classify_error(result.exit_code, result.err, result.out);
      r.message = what + ": " + (split_lines(result.err).empty() ? std::string("failed") : split_lines(result.err)[0]);
    }
    return result.ok();
  };
  auto short_name = [](const std::string& ref) {
    for (const char* prefix : {"refs/heads/", "refs/tags/"})
      if (ref.rfind(prefix, 0) == 0) return ref.substr(std::string(prefix).size());
    return ref;
  };
  // Compare and swap: everything the action moved must still be where it left it (spec 12.6).
  if (now.head_ref != from.head_ref || now.head_oid != from.head_oid) {
    r.ok      = false;
    r.kind    = ErrorKind::Unknown;
    r.message = "HEAD moved since (" + (now.head_ref.empty() ? now.head_oid.substr(0, 7) : short_name(now.head_ref)) + "); nothing was changed";
    return r;
  }
  std::set<std::string> names;
  for (const auto& [name, oid] : from.refs) names.insert(name);
  for (const auto& [name, oid] : to.refs) names.insert(name);
  std::vector<std::string> moved;
  for (const auto& name : names) {
    auto was  = from.refs.count(name) ? from.refs.at(name) : std::string();
    auto want = to.refs.count(name) ? to.refs.at(name) : std::string();
    if (was == want) continue;
    moved.push_back(name);
    auto have = now.refs.count(name) ? now.refs.at(name) : std::string();
    if (have != was) {
      r.ok      = false;
      r.kind    = ErrorKind::Unknown;
      r.message = short_name(name) + (have.empty() ? " was deleted" : " moved") + " since; nothing was changed";
      return r;
    }
  }
  const bool switching = from.head_ref != to.head_ref || (to.head_ref.empty() && from.head_oid != to.head_oid);
  if (switching) {
    if (!to.head_ref.empty()) {
      // The branch must exist at its old place before we can switch to it.
      if (auto target = to.refs.find(to.head_ref); target != to.refs.end() && !now.refs.count(to.head_ref)) {
        if (!run({"update-ref", to.head_ref, target->second, std::string(target->second.size(), '0')}, "Restore " + short_name(to.head_ref))) return r;
        now.refs[to.head_ref] = target->second;
      }
      if (!run({"switch", "--quiet", short_name(to.head_ref)}, "Check out " + short_name(to.head_ref))) return r;
    } else if (!to.head_oid.empty()) {
      if (!run({"switch", "--quiet", "--detach", to.head_oid}, "Check out " + to.head_oid.substr(0, 7))) return r;
    }
    now = read_state(context, paths, repo);
  } else if (!now.head_ref.empty() && to.refs.count(now.head_ref) && now.head_oid != to.refs.at(now.head_ref)) {
    // The checked-out branch moves with reset, so the index and the working tree follow it.
    if (!run({"reset", "--quiet", reset_mode, to.refs.at(now.head_ref)}, "Move " + short_name(now.head_ref) + " back")) return r;
    now = read_state(context, paths, repo);
  } else if (now.head_ref.empty() && !to.head_oid.empty() && now.head_oid != to.head_oid) {
    if (!run({"reset", "--quiet", reset_mode, to.head_oid}, "Move HEAD back")) return r;
    now = read_state(context, paths, repo);
  }
  for (const auto& name : moved) {
    if (name == now.head_ref) continue;
    auto want = to.refs.count(name) ? to.refs.at(name) : std::string();
    auto have = now.refs.count(name) ? now.refs.at(name) : std::string();
    if (want == have) continue;
    if (want.empty()) {
      if (!run({"update-ref", "-d", name, have}, "Remove " + short_name(name))) return r;
    } else {
      if (!run({"update-ref", name, want, have.empty() ? std::string(want.size(), '0') : have}, "Restore " + short_name(name))) return r;
    }
  }
  // Upstreams the action changed, where nothing changed them again.
  for (const auto& [name, oid] : to.refs) {
    if (name.rfind("refs/heads/", 0) != 0) continue;
    auto want = to.upstreams.count(name) ? to.upstreams.at(name) : std::pair<std::string, std::string>{};
    auto was  = from.upstreams.count(name) ? from.upstreams.at(name) : std::pair<std::string, std::string>{};
    auto have = now.upstreams.count(name) ? now.upstreams.at(name) : std::pair<std::string, std::string>{};
    if (want == was || have != was) continue;
    auto branch = name.substr(11);
    if (want.first.empty()) {
      run({"config", "--unset", "branch." + branch + ".remote"}, "Unset the upstream");
      run({"config", "--unset", "branch." + branch + ".merge"}, "Unset the upstream");
      r.ok = true;  // Missing keys are fine.
      r.message.clear();
    } else if (!run({"config", "branch." + branch + ".remote", want.first}, "Restore the upstream") ||
               !run({"config", "branch." + branch + ".merge", want.second}, "Restore the upstream")) {
      return r;
    }
  }
  if (!snapshot.empty() && !snapshot_paths.empty()) {
    std::vector<std::string> args = {"restore", "--source=" + snapshot, "--worktree", "--"};
    args.insert(args.end(), snapshot_paths.begin(), snapshot_paths.end());
    if (!run(args, "Bring the files back")) return r;
  }
  return r;
}

}  // namespace fcgit
