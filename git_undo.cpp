#include "git_undo.hpp"

#include "git_parse.hpp"
#include "git_repo.hpp"
#include "settings.hpp"

#include <boost/filesystem.hpp>
#include <boost/json.hpp>

#include <fstream>
#include <set>
#include <sstream>

namespace fcgit {
namespace json = boost::json;

void UndoBook::add(UndoEntry entry, int days, int limit) {
  entries.resize(done);
  entry.id = next++;
  entries.push_back(std::move(entry));
  const double oldest = now_seconds() - double(days) * 86400.0;
  size_t       drop   = 0;
  while (drop < entries.size() && (entries[drop].time < oldest || entries.size() - drop > size_t(std::max(limit, 1)))) ++drop;
  entries.erase(entries.begin(), entries.begin() + long(drop));
  done = entries.size();
}

boost::filesystem::path repo_profile_dir(const boost::filesystem::path& profile, const std::string& repo_path) {
  // FNV-1a: stable across runs and platforms, unlike std::hash.
  uint64_t hash = 1469598103934665603ull;
  for (unsigned char c : repo_path) hash = (hash ^ c) * 1099511628211ull;
  char id[17];
  snprintf(id, sizeof id, "%016llx", static_cast<unsigned long long>(hash));
  return profile / "git" / id;
}

namespace {
json::object state_json(const RefState& s) {
  json::object refs;
  for (const auto& [name, oid] : s.refs) refs[name] = oid;
  json::object ups;
  for (const auto& [name, up] : s.upstreams) ups[name] = json::array{up.first, up.second};
  json::array stashes;
  for (const auto& [oid, message] : s.stashes) stashes.push_back(json::array{oid, message});
  return {{"refs", refs}, {"upstreams", ups}, {"head_ref", s.head_ref}, {"head_oid", s.head_oid}, {"stashes", stashes}};
}
std::string str(const json::object& o, const char* key) {
  auto at = o.find(key);
  return at != o.end() && at->value().is_string() ? std::string(at->value().as_string()) : std::string();
}
RefState state_from(const json::value& v) {
  RefState s;
  if (!v.is_object()) return s;
  const auto& o = v.as_object();
  if (auto at = o.find("refs"); at != o.end() && at->value().is_object())
    for (const auto& [name, oid] : at->value().as_object())
      if (oid.is_string()) s.refs[std::string(name)] = std::string(oid.as_string());
  if (auto at = o.find("upstreams"); at != o.end() && at->value().is_object())
    for (const auto& [name, up] : at->value().as_object())
      if (up.is_array() && up.as_array().size() == 2 && up.as_array()[0].is_string() && up.as_array()[1].is_string())
        s.upstreams[std::string(name)] = {std::string(up.as_array()[0].as_string()), std::string(up.as_array()[1].as_string())};
  if (auto at = o.find("stashes"); at != o.end() && at->value().is_array())
    for (const auto& pair : at->value().as_array())
      if (pair.is_array() && pair.as_array().size() == 2 && pair.as_array()[0].is_string() && pair.as_array()[1].is_string())
        s.stashes.emplace_back(std::string(pair.as_array()[0].as_string()), std::string(pair.as_array()[1].as_string()));
  s.head_ref = str(o, "head_ref");
  s.head_oid = str(o, "head_oid");
  return s;
}
}  // namespace

UndoBook load_undo(const boost::filesystem::path& file) {
  UndoBook      book;
  std::ifstream in(file.native(), std::ios::binary);
  if (!in) return book;
  std::stringstream text;
  text << in.rdbuf();
  boost::system::error_code ec;
  auto                      root = json::parse(text.str(), ec);
  if (ec || !root.is_object()) return book;
  const auto& o = root.as_object();
  if (auto at = o.find("entries"); at != o.end() && at->value().is_array())
    for (const auto& v : at->value().as_array()) {
      if (!v.is_object()) continue;
      const auto& e = v.as_object();
      UndoEntry   entry;
      entry.name     = str(e, "name");
      entry.snapshot = str(e, "snapshot");
      entry.kind     = str(e, "kind");
      entry.message  = str(e, "message");
      entry.stash    = str(e, "stash");
      if (auto t = e.find("time"); t != e.end() && t->value().is_number()) entry.time = t->value().to_number<double>();
      if (auto t = e.find("id"); t != e.end() && t->value().is_number()) entry.id = t->value().to_number<uint64_t>();
      if (auto t = e.find("before"); t != e.end()) entry.before = state_from(t->value());
      if (auto t = e.find("after"); t != e.end()) entry.after = state_from(t->value());
      if (auto t = e.find("paths"); t != e.end() && t->value().is_array())
        for (const auto& p : t->value().as_array())
          if (p.is_string()) entry.snapshot_paths.emplace_back(p.as_string());
      book.entries.push_back(std::move(entry));
    }
  book.done = book.entries.size();
  if (auto at = o.find("done"); at != o.end() && at->value().is_number()) book.done = std::min(book.entries.size(), at->value().to_number<size_t>());
  for (const auto& e : book.entries) book.next = std::max(book.next, e.id + 1);
  return book;
}

void save_undo(const boost::filesystem::path& file, const UndoBook& book) {
  json::array entries;
  for (const auto& e : book.entries) {
    json::array paths;
    for (const auto& p : e.snapshot_paths) paths.push_back(json::string(p));
    entries.push_back(json::object{{"id", e.id},         {"name", e.name},        {"time", e.time},    {"kind", e.kind},
                                   {"message", e.message}, {"stash", e.stash}, {"before", state_json(e.before)}, {"after", state_json(e.after)},
                                   {"snapshot", e.snapshot}, {"paths", paths}});
  }
  json::object root{{"version", 1}, {"done", book.done}, {"entries", entries}};
  boost::system::error_code ec;
  boost::filesystem::create_directories(file.parent_path(), ec);
  SettingsStore::atomic_write(file, json::serialize(root));
}

ActionResult unpop(GitContext& context, const RepoPaths& paths, uint64_t repo, const std::string& stash) {
  ActionResult r;
  auto run = [&](std::vector<std::string> args, const std::string& input = "", bool feed = false) {
    GitCommand command;
    command.cwd        = paths.work;
    command.read       = false;
    command.args       = std::move(args);
    command.input      = input;
    command.feed_input = feed;
    auto result        = run_git(context, command, repo, "Undo", true);
    if (!result.ok()) {
      r.ok      = false;
      r.kind    = classify_error(result.exit_code, result.err, result.out);
      r.message = "Take the stashed changes out: " + (split_lines(result.err).empty() ? std::string("failed") : split_lines(result.err)[0]);
    }
    return result;
  };
  // The working-tree changes the stash holds, taken back out; then the files it staged are unstaged.
  auto patch = run({"diff", "--binary", stash + "^1", stash});
  if (!r.ok) return r;
  if (!patch.out.empty()) {
    run({"apply", "-R", "--whitespace=nowarn"}, patch.out, true);
    if (!r.ok) return r;
  }
  auto staged = run({"diff", "--name-only", "-z", stash + "^1", stash + "^2"});
  if (!r.ok) return r;
  std::vector<std::string> files;
  std::string              current;
  for (char c : staged.out) {
    if (c == '\0') {
      if (!current.empty()) files.push_back(current);
      current.clear();
    } else {
      current += c;
    }
  }
  if (!files.empty()) {
    std::vector<std::string> args = {"restore", "--staged", "--"};
    args.insert(args.end(), files.begin(), files.end());
    run(args);
    if (!r.ok) return r;
  }
  // A stash made with --include-untracked keeps those files in a third parent.
  GitCommand third;
  third.cwd  = paths.work;
  third.args = {"ls-tree", "-r", "-z", "--name-only", stash + "^3"};
  auto listed = run_git(context, third, repo, "Undo", false);
  if (listed.ok()) {
    std::vector<std::string> untracked;
    current.clear();
    for (char c : listed.out) {
      if (c == '\0') {
        if (!current.empty()) untracked.push_back(current);
        current.clear();
      } else {
        current += c;
      }
    }
    std::string error;
    remove_inside(paths.work, untracked, error);
    if (!error.empty()) {
      r.ok      = false;
      r.message = error;
    }
  }
  return r;
}

int remove_inside(const std::string& work, const std::vector<std::string>& paths, std::string& error) {
  // Here or on a host (spec 20.6).
  if (is_on_host(work)) return std::max(0, remove_below(work, paths, error));
  int  removed = 0;
  auto root    = boost::filesystem::path(work).lexically_normal();
  for (const auto& path : paths) {
    auto full = (root / path).lexically_normal();
    auto rel  = full.lexically_relative(root);
    if (rel.empty() || rel.native() == "." || rel.native().rfind("..", 0) == 0 || rel.native() == ".git" || rel.native().rfind(".git/", 0) == 0) continue;
    boost::system::error_code ec;
    removed += boost::filesystem::remove_all(full, ec) > 0;
    if (ec && error.empty()) error = "Couldn't remove " + path + ": " + ec.message();
  }
  return removed;
}

namespace {
struct Runner {
  GitContext&      context;
  const RepoPaths& paths;
  uint64_t         repo;
  ActionResult&    r;
  bool operator()(std::vector<std::string> args, const std::string& what) {
    GitCommand command;
    command.cwd  = paths.work;
    command.read = false;
    command.args = std::move(args);
    auto result  = run_git(context, command, repo, "Undo", true);
    r.output += result.out + result.err;
    if (result.ok()) return true;
    r.ok      = false;
    r.kind    = classify_error(result.exit_code, result.err, result.out);
    r.message = what + ": " + (split_lines(result.err).empty() ? std::string("failed") : split_lines(result.err)[0]);
    return false;
  }
};
int stash_index(const RefState& state, const std::string& oid) {
  for (size_t i = 0; i < state.stashes.size(); ++i)
    if (state.stashes[i].first == oid) return int(i);
  return -1;
}
std::vector<std::string> nul_list(const std::string& text) {
  std::vector<std::string> out;
  std::string              current;
  for (char c : text) {
    if (c == '\0') {
      if (!current.empty()) out.push_back(current);
      current.clear();
    } else {
      current += c;
    }
  }
  if (!current.empty()) out.push_back(current);
  return out;
}
}  // namespace

ActionResult restore_stashes(GitContext& context, const RepoPaths& paths, uint64_t repo, const UndoEntry& entry, bool undo) {
  ActionResult r;
  Runner       run{context, paths, repo, r};
  const auto&  target = undo ? entry.before : entry.after;
  if (entry.kind == "apply") {
    if (undo) return unpop(context, paths, repo, entry.stash);
    run({"stash", "apply", "--index", entry.stash}, "Apply the stash again");
    return r;
  }
  auto now = read_state(context, paths, repo);
  // Stashes that are there but shouldn't be: popped back into the working tree, or dropped.
  const bool pop_extra = (undo && entry.kind == "stash") || (!undo && entry.kind == "pop");
  for (const auto& [oid, message] : std::vector(now.stashes)) {
    if (stash_index(target, oid) >= 0) continue;
    auto index = stash_index(read_state(context, paths, repo), oid);
    if (index < 0) continue;
    auto name = "stash@{" + std::to_string(index) + "}";
    if (!(pop_extra ? run({"stash", "pop", "--index", "--quiet", name}, "Put the stashed changes back") : run({"stash", "drop", "--quiet", name}, "Drop the stash")))
      return r;
  }
  // Stashes that should be there but aren't, oldest first so that the newest ends on top.
  const bool take_out = (undo && entry.kind == "pop") || (!undo && entry.kind == "stash");
  now = read_state(context, paths, repo);
  for (auto it = target.stashes.rbegin(); it != target.stashes.rend(); ++it) {
    if (stash_index(now, it->first) >= 0) continue;
    if (!run({"stash", "store", "-m", it->second, it->first}, "Bring the stash back")) return r;
    if (take_out) {
      auto out = unpop(context, paths, repo, it->first);
      if (!out.ok) return out;
    }
  }
  return r;
}

ActionResult undo_entry(GitContext& context, const RepoPaths& paths, uint64_t repo, const UndoEntry& entry, bool undo) {
  ActionResult r;
  const auto&  from = undo ? entry.after : entry.before;
  const auto&  to   = undo ? entry.before : entry.after;
  std::string  mode = entry.kind == "soft" ? "--soft" : entry.kind == "mixed" ? "--mixed" : "--keep";
  std::string  snapshot_oid;
  // Redoing what loses work keeps a copy again first (spec 23, rule 1).
  const bool files_only = entry.kind == "discard" || entry.kind == "delete" || entry.kind == "discard_lines" || entry.kind == "restore";
  if (!undo && (entry.kind == "hard" || files_only)) {
    std::vector<std::string> files = entry.snapshot_paths;
    if (entry.kind == "hard") {
      GitCommand changed;
      changed.cwd  = paths.work;
      changed.args = {"diff", "--name-only", "-z", "HEAD"};
      files        = nul_list(run_git(context, changed, repo, "Redo", false).out);
    }
    if (!files.empty()) {
      std::vector<std::string> skipped;
      std::string              error;
      snapshot_oid = snapshot(context, repo, paths, files, "Redo " + entry.name, {}, skipped, error);
      if (!error.empty()) {
        r.ok      = false;
        r.message = error + "; nothing was redone";
        return r;
      }
      r.value          = snapshot_oid;
      r.snapshot_paths = files;
    }
    if (entry.kind == "hard") mode = "--hard";
  }
  Runner run{context, paths, repo, r};
  if (files_only) {
    if (undo) {
      auto out = apply_state(context, paths, repo, from, to, mode, entry.snapshot, entry.snapshot_paths);
      out.value = r.value;
      return out;
    }
    if (entry.kind == "discard") {
      std::vector<std::string> args = {"restore", "--worktree", "--"};
      args.insert(args.end(), entry.snapshot_paths.begin(), entry.snapshot_paths.end());
      run(args, "Discard again");
    } else if (entry.kind == "restore") {
      std::vector<std::string> args = {"restore", "--source=" + entry.message, "--worktree", "--"};
      args.insert(args.end(), entry.snapshot_paths.begin(), entry.snapshot_paths.end());
      run(args, "Restore the version again");
    } else if (entry.kind == "discard_lines") {
      GitCommand apply;
      apply.cwd        = paths.work;
      apply.read       = false;
      apply.args       = {"apply", "--recount", "--unidiff-zero", "--whitespace=nowarn", "-R", "-"};
      apply.input      = entry.message;
      apply.feed_input = true;
      auto result      = run_git(context, apply, repo, "Redo", true);
      if (!result.ok()) {
        r.ok      = false;
        r.message = "Discard the lines again: " + (split_lines(result.err).empty() ? std::string("failed") : split_lines(result.err)[0]);
      }
    } else {
      std::string error;
      remove_inside(paths.work, entry.snapshot_paths, error);
      if (!error.empty()) {
        r.ok      = false;
        r.message = error;
      }
    }
    return r;
  }
  auto out = apply_state(context, paths, repo, from, to, mode, undo ? entry.snapshot : std::string(), entry.snapshot_paths);
  if (!out.ok) return out;
  auto stashes = restore_stashes(context, paths, repo, entry, undo);
  stashes.output = out.output + stashes.output;
  stashes.value  = r.value;
  stashes.snapshot_paths = r.snapshot_paths;
  return stashes;
}

}  // namespace fcgit
