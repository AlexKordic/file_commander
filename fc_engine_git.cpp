#include "fc_engine_git.hpp"

#include "fc_engine_git_internal.hpp"
#include "git_undo.hpp"
#include "git_search.hpp"
#include "git_blame.hpp"
#include "git_service.hpp"
#include "syntax.hpp"

#include <boost/filesystem.hpp>

#include <algorithm>
#include <fstream>
#include <map>
#include <thread>
#include <set>
#include <sstream>
#include <unordered_map>

namespace fce {
namespace {

std::unique_ptr<fcgit::GitService>& service() {
  static std::unique_ptr<fcgit::GitService> instance;
  return instance;
}

fcgit::GitService* git() { return service().get(); }

int state_of(fcgit::GitTab::State state) {
  switch (state) {
  case fcgit::GitTab::State::Opening: return 0;
  case fcgit::GitTab::State::Ready: return 1;
  case fcgit::GitTab::State::Failed: return 2;
  }
  return 2;
}

std::string base_name(const std::string& path) {
  auto name = boost::filesystem::path(path).filename().native();
  return name.empty() || name == "." ? path : name;
}

}  // namespace

void git_start(std::function<void(std::function<void()>)> post, std::function<void()> signal, const std::string& profile_dir) {
  service() = std::make_unique<fcgit::GitService>(std::move(post), std::move(signal), profile_dir);
}

void git_stop() {
  if (auto* g = git()) g->stop();
  service().reset();
}

uint64_t git_revision() {
  auto* g = git();
  if (!g) return 0;
  uint64_t revision = g->revision() * 1000003ull + g->log().revision();
  for (const auto& tab : g->tabs())
    if (tab.repo) revision = revision * 31 + tab.repo->revision();
  return revision;
}

GitProgramInfo git_program() {
  GitProgramInfo out;
  auto*          g = git();
  if (!g) return out;
  out.ready = g->program_ready();
  if (!out.ready) return out;
  const auto& p = g->program();
  out.usable    = p.usable();
  out.path      = p.path;
  out.version   = p.version.text;
  out.error     = p.error;
  out.searched  = p.searched;
  return out;
}

void git_configure(const std::string& binary, const GitStringList& environment, const std::string& askpass, const std::string& editor) {
  auto* g = git();
  if (!g) return;
  std::vector<std::pair<std::string, std::string>> env;
  for (const auto& entry : environment) {
    auto eq = entry.find('=');
    if (eq == std::string::npos || eq == 0) continue;
    env.emplace_back(entry.substr(0, eq), entry.substr(eq + 1));
  }
  g->configure(binary, std::move(env), askpass, editor);
}

GitTabList git_tabs() {
  GitTabList out;
  auto*      g = git();
  if (!g) return out;
  for (const auto& tab : g->tabs()) {
    GitTabInfo info;
    info.id         = tab.id;
    info.path       = tab.path();
    info.alias      = tab.alias;
    info.title      = tab.alias.empty() ? (tab.repo ? tab.repo->name() : base_name(tab.requested)) : tab.alias;
    info.state      = state_of(tab.state);
    info.error      = tab.error;
    info.error_kind = fcgit::error_kind_name(tab.kind);
    info.owner      = tab.owner;
    if (tab.repo) {
      const auto& s = tab.repo->status();
      info.changes  = !s.entries.empty();
      info.branch   = s.branch.detached() ? "" : s.branch.head;
    }
    out.push_back(std::move(info));
  }
  return out;
}

uint64_t git_active_tab() { return git() ? git()->active() : 0; }
uint64_t git_open(const std::string& folder, bool activate) { return git() ? git()->open(folder, activate) : 0; }
uint64_t git_tab_for(const std::string& folder) { return git() ? git()->tab_for(folder) : 0; }
void     git_activate(uint64_t tab) {
  if (auto* g = git()) g->activate(tab);
}
void git_close(uint64_t tab) {
  if (auto* g = git()) g->close(tab);
}
void git_move_tab(uint64_t tab, int to) {
  if (auto* g = git()) g->move(tab, to);
}
void git_rename_tab(uint64_t tab, const std::string& alias) {
  if (auto* g = git()) g->rename(tab, alias);
}
uint64_t git_reopen_closed() { return git() ? git()->reopen_closed() : 0; }
void     git_trust(uint64_t tab) {
  if (auto* g = git()) g->trust(tab);
}
void git_refresh(uint64_t tab) {
  if (auto* repo = git() ? git()->repository(tab) : nullptr) repo->refresh(fcgit::RefreshAll);
}

GitRecentList git_recent() {
  GitRecentList out;
  auto*         g = git();
  if (!g) return out;
  for (const auto& r : g->recent()) {
    GitRecentInfo info;
    info.path   = r.path;
    info.name   = base_name(r.path);
    info.opened = r.opened;
    boost::system::error_code ec;
    info.exists = boost::filesystem::is_directory(r.path, ec);
    out.push_back(std::move(info));
  }
  return out;
}

void git_forget_recent(const std::string& path) {
  if (auto* g = git()) g->forget(path);
}

GitRepoInfo git_repo(uint64_t tab) {
  GitRepoInfo out;
  auto*       g    = git();
  auto*       repo = g ? g->repository(tab) : nullptr;
  if (!repo) return out;
  const auto& paths  = repo->paths();
  const auto& status = repo->status();
  const auto& refs   = repo->refs();
  const auto& op     = repo->operation();
  out.present        = true;
  out.id             = repo->id();
  out.revision       = repo->revision();
  out.name           = repo->name();
  out.path           = paths.work.empty() ? paths.git_dir : paths.work;
  out.git_dir        = paths.git_dir;
  out.bare           = paths.bare;
  out.shallow        = paths.shallow;
  out.detached       = refs.loaded ? refs.head_ref.empty() : status.branch.detached();
  out.unborn         = status.branch.initial() || (refs.loaded && refs.head_oid.empty());
  out.branch         = refs.head_ref.rfind("refs/heads/", 0) == 0 ? refs.head_ref.substr(11) : (status.branch.detached() ? "" : status.branch.head);
  out.head_oid       = refs.loaded ? refs.head_oid : (status.branch.initial() ? "" : status.branch.oid);
  out.upstream       = status.branch.upstream;
  out.has_upstream   = !status.branch.upstream.empty();
  out.ahead          = status.branch.ahead;
  out.behind         = status.branch.behind;
  out.stashes        = int(repo->stashes().stashes.size());
  if (out.has_upstream && !status.branch.has_upstream_counts) out.upstream_gone = true;
  out.operation         = fcgit::operation_name(op.kind);
  out.operation_step    = op.step;
  out.operation_total   = op.total;
  out.operation_head    = op.head_name;
  out.operation_onto    = op.onto;
  out.operation_message  = op.message;
  out.operation_incoming = op.incoming;
  out.operation_stop     = op.stop;
  out.operation_done     = op.done;
  out.operation_todo     = op.todo;
  for (const auto& e : status.entries) {
    using K = fcgit::StatusEntry::Kind;
    if (e.kind == K::Unmerged) ++out.conflicted;
    else if (e.kind == K::Untracked) ++out.untracked;
    else if (e.kind != K::Ignored) {
      if (e.index != '.') ++out.staged;
      if (e.worktree != '.') ++out.unstaged;
    }
  }
  out.loaded       = status.loaded || paths.bare;
  out.refreshing   = repo->refreshing();
  out.busy         = repo->busy();
  out.status_ms    = repo->last_status_ms();
  out.status_error = status.error;
  return out;
}

GitLogList git_log(uint64_t tab, bool reads) {
  GitLogList out;
  auto*      g = git();
  if (!g) return out;
  for (auto& e : g->log().entries(tab, reads)) {
    GitLogInfo info;
    info.id         = e.id;
    info.command    = e.display;
    info.folder     = e.cwd;
    info.purpose    = e.purpose;
    info.output     = e.out;
    info.errors     = e.err;
    info.error_kind = e.error_kind;
    info.changing   = e.changing;
    info.running    = e.running;
    info.cancelled  = e.cancelled;
    info.started    = e.started;
    info.ms         = e.ms;
    info.exit_code  = e.exit_code;
    out.push_back(std::move(info));
  }
  return out;
}

uint64_t git_log_revision() { return git() ? git()->log().revision() : 0; }

// --- M1: references, history, commits, diffs, changes

namespace {

fcgit::Repository* repo_of(uint64_t tab) { return git() ? git()->repository(tab) : nullptr; }

std::string short_ref(const std::string& full, std::string* kind = nullptr, std::string* remote = nullptr) {
  auto strip = [&](const char* prefix, const char* k) {
    std::string p(prefix);
    if (full.rfind(p, 0) != 0) return false;
    if (kind) *kind = k;
    return true;
  };
  if (strip("refs/heads/", "branch")) return full.substr(11);
  if (strip("refs/remotes/", "remote")) {
    auto name = full.substr(13);
    if (remote) *remote = name.substr(0, name.find('/'));
    return name;
  }
  if (strip("refs/tags/", "tag")) return full.substr(10);
  if (kind) *kind = "other";
  return full;
}

bool is_remote_head(const std::string& full) {
  return full.rfind("refs/remotes/", 0) == 0 && full.size() > 5 && full.compare(full.size() - 5, 5, "/HEAD") == 0;
}

// Ref labels by commit, rebuilt when the references change.
struct LabelCache {
  uint64_t                                                    repo = 0, revision = ~0ull;
  std::unordered_map<std::string, std::vector<std::string>>   labels;
};

const std::vector<std::string>* labels_for(fcgit::Repository& repo, const std::string& oid) {
  static LabelCache cache;
  const auto&       refs = repo.refs();
  const auto revision = refs.revision * 1000003ull + repo.stashes().revision;
  if (cache.repo != repo.id() || cache.revision != revision) {
    cache.repo     = repo.id();
    cache.revision = revision;
    cache.labels.clear();
    // Stashes as side labels on the commit they were made on (spec 5.1), after the references.
    for (const auto& stash : repo.stashes().stashes) {
      if (stash.base.empty()) continue;
      auto subject = stash.subject;
      if (auto colon = subject.find(": "); colon != std::string::npos) subject = subject.substr(colon + 2);
      cache.labels[stash.base].push_back("stash:" + subject);
    }
    if (refs.head_ref.empty() && !refs.head_oid.empty()) cache.labels[refs.head_oid].push_back("head:HEAD");
    for (const auto& ref : refs.refs) {
      if (is_remote_head(ref.full)) continue;
      std::string kind;
      auto        name = short_ref(ref.full, &kind);
      if (kind == "other") continue;
      auto& list = cache.labels[ref.target()];
      if (ref.full == refs.head_ref) list.insert(list.begin(), "current:" + name);
      else list.push_back(kind + ":" + name);
    }
  }
  auto at = cache.labels.find(oid);
  return at == cache.labels.end() ? nullptr : &at->second;
}

std::string signature_name(char c) {
  switch (c) {
  case 'G': return "good";
  case 'B': return "bad";
  case 'U': return "untrusted";
  case 'X':
  case 'Y': return "expired";
  case 'R': return "revoked";
  case 'E': return "unknown_key";
  default: return "none";
  }
}

fcgit::DiffLimits& limits() {
  static fcgit::DiffLimits value;
  return value;
}

}  // namespace

GitRefList git_refs(uint64_t tab) {
  GitRefList out;
  auto*      repo = repo_of(tab);
  if (!repo) return out;
  const auto& refs   = repo->refs();
  const auto& hidden = repo->history_options().hidden;
  for (const auto& ref : refs.refs) {
    if (is_remote_head(ref.full)) continue;
    GitRefInfo info;
    info.full      = ref.full;
    info.name      = short_ref(ref.full, &info.kind, &info.remote);
    if (info.kind == "other") continue;
    info.oid       = ref.oid;
    info.target    = ref.target();
    info.upstream  = ref.upstream.empty() ? "" : short_ref(ref.upstream);
    info.worktree  = ref.worktree;
    info.subject   = ref.subject;
    info.ahead     = ref.ahead;
    info.behind    = ref.behind;
    info.current   = ref.full == refs.head_ref;
    info.gone      = ref.gone;
    info.annotated = ref.type == "tag";
    info.date      = ref.date;
    info.hidden    = std::find(hidden.begin(), hidden.end(), ref.full) != hidden.end();
    out.push_back(std::move(info));
  }
  return out;
}

GitStashList git_stashes(uint64_t tab) {
  GitStashList out;
  auto*        repo = repo_of(tab);
  if (!repo) return out;
  for (const auto& s : repo->stashes().stashes) out.push_back({s.name, s.oid, s.subject, s.time});
  return out;
}

GitHistoryState git_history_state(uint64_t tab) {
  GitHistoryState out;
  auto*           repo = repo_of(tab);
  if (!repo) return out;
  const auto& h = repo->history();
  out.count     = int64_t(h.commits.size());
  out.loading   = h.loading;
  out.complete  = h.complete;
  out.truncated = h.truncated;
  out.error      = h.error;
  out.revision   = h.revision;
  out.generation = h.generation;
  return out;
}

GitHistoryRows git_history_rows(uint64_t tab, int64_t from, int64_t count) {
  GitHistoryRows out;
  auto*          repo = repo_of(tab);
  if (!repo) return out;
  const auto& h    = repo->history();
  const auto& head = repo->refs().head_oid;
  auto        end  = std::min<int64_t>(int64_t(h.commits.size()), from + count);
  for (int64_t i = std::max<int64_t>(0, from); i < end; ++i) {
    const auto&   c = h.commits[size_t(i)];
    GitHistoryRow row;
    row.index       = i;
    row.oid         = c.record.oid;
    row.subject     = c.record.subject;
    row.author      = c.record.author;
    row.email       = c.record.author_email;
    row.committer   = c.record.committer;
    row.author_time = c.record.author_time;
    row.commit_time = c.record.commit_time;
    row.parents     = int(c.record.parents.size());
    row.parent_oids = c.record.parents;
    row.folded      = c.folded;
    row.lane        = c.graph.lane;
    row.color       = c.graph.color;
    row.width       = c.graph.width;
    row.segments.reserve(c.graph.segments.size());
    for (const auto& s : c.graph.segments) row.segments.push_back({s.from, s.to, s.color, int(s.kind)});
    if (auto* labels = labels_for(*repo, row.oid)) row.refs = *labels;
    row.head = row.oid == head;
    out.push_back(std::move(row));
  }
  return out;
}

int64_t git_history_index(uint64_t tab, const std::string& oid) {
  auto* repo = repo_of(tab);
  if (!repo) return -1;
  const auto& index = repo->history().index;
  auto        at    = index.find(oid);
  if (at != index.end()) return at->second;
  // A unique prefix of a hash.
  if (oid.size() >= 4 && oid.size() < 40) {
    int64_t found = -1;
    for (const auto& [full, row] : index)
      if (full.compare(0, oid.size(), oid) == 0) {
        if (found >= 0) return -1;
        found = row;
      }
    return found;
  }
  return -1;
}

void git_set_history_options(uint64_t tab, int order, int64_t limit, bool first_parent, bool current_only, const GitStringList& hidden) {
  auto* repo = repo_of(tab);
  if (!repo) return;
  fcgit::HistoryOptions options;
  options.order        = order == 1 ? fcgit::HistoryOptions::Order::AuthorDate
                                    : order == 2 ? fcgit::HistoryOptions::Order::Topological : fcgit::HistoryOptions::Order::CommitDate;
  options.limit        = std::max<int64_t>(1000, limit);
  options.first_parent = first_parent;
  options.current_only = current_only;
  options.hidden       = hidden;
  options.fold_merges  = repo->history_options().fold_merges;
  options.unfolded     = repo->history_options().unfolded;
  repo->set_history_options(std::move(options));
}

void git_set_history_folding(uint64_t tab, bool fold, const GitStringList& unfolded) {
  auto* repo = repo_of(tab);
  if (!repo) return;
  auto options        = repo->history_options();
  options.fold_merges = fold;
  options.unfolded    = std::set<std::string>(unfolded.begin(), unfolded.end());
  repo->set_history_options(std::move(options));
}

void git_request_commit(uint64_t tab, const std::string& oid, int against_parent) {
  if (auto* repo = repo_of(tab)) repo->request_commit(oid, against_parent);
}

GitCommitInfo git_commit(uint64_t tab, const std::string& oid, int against_parent) {
  GitCommitInfo out;
  auto*         repo = repo_of(tab);
  if (!repo) return out;
  const auto* c = repo->commit(oid, against_parent);
  if (!c) return out;
  out.loaded          = c->loaded;
  out.failed          = !c->loaded;
  out.error           = c->error;
  out.oid             = c->oid;
  out.tree            = c->tree;
  out.parents         = c->parents;
  out.author          = c->author;
  out.author_email    = c->author_email;
  out.committer       = c->committer;
  out.committer_email = c->committer_email;
  out.author_time     = c->author_time;
  out.commit_time     = c->commit_time;
  out.signature       = signature_name(c->signature);
  out.signer          = c->signer;
  out.key             = c->key;
  out.message         = c->message;
  out.against_parent  = c->against_parent;
  for (const auto& f : c->files) {
    GitFileChange change;
    change.path         = f.path;
    change.orig_path    = f.orig_path;
    change.status       = std::string(1, f.status);
    change.score        = f.score;
    change.old_mode     = f.old_mode;
    change.new_mode     = f.new_mode;
    change.submodule    = f.old_mode == 0160000 || f.new_mode == 0160000;
    change.mode_changed = f.old_mode && f.new_mode && f.old_mode != f.new_mode;
    if (auto at = c->counts.find(f.path); at != c->counts.end()) {
      change.added   = at->second.added;
      change.removed = at->second.removed;
      change.binary  = at->second.binary;
    }
    out.files.push_back(std::move(change));
  }
  return out;
}

std::string git_request_diff(uint64_t tab, const GitDiffQuery& query) {
  auto* repo = repo_of(tab);
  if (!repo) return {};
  fcgit::DiffRequest request;
  request.kind              = fcgit::DiffRequest::Kind(std::clamp(query.kind, 0, 4));
  request.commit            = query.commit;
  request.base              = query.base;
  request.path              = query.path;
  request.old_path          = query.old_path;
  request.context           = std::clamp(query.context, 0, 100000);
  request.ignore_whitespace = query.ignore_whitespace;
  request.algorithm         = query.algorithm;
  request.force             = query.force;
  repo->set_diff_limits(limits());
  return repo->request_diff(request);
}

GitDiffInfo git_diff(uint64_t tab, const std::string& key) {
  GitDiffInfo out;
  auto*       repo = repo_of(tab);
  if (!repo) return out;
  const auto* doc = repo->diff(key);
  if (!doc) return out;
  out.loaded    = doc->loaded;
  out.failed    = doc->failed;
  out.binary    = doc->binary;
  out.too_large = doc->too_large;
  out.new_file  = doc->file.new_file;
  out.deleted   = doc->file.deleted;
  out.error     = doc->error;
  out.note      = doc->note;
  out.path      = doc->file.new_path;
  out.old_path  = doc->file.old_path;
  out.text      = doc->text;
  out.added     = doc->added;
  out.removed   = doc->removed;
  out.hunks     = int(doc->file.hunks.size());
  out.version   = repo->diff_version(key);
  // The detail counts hunk lines; the rows put a header before each hunk, so a hunk line's row is its index plus the
  // headers before it.
  const auto&           detail = doc->detail.lines;
  std::vector<int>      row_of;
  row_of.reserve(detail.size());
  int row = 0;
  for (const auto& hunk : doc->file.hunks) {
    ++row;
    for (size_t i = 0; i < hunk.lines.size(); ++i) row_of.push_back(row++);
  }
  out.lines.reserve(size_t(row));
  int    hunk_index = 0;
  size_t index      = 0;
  for (const auto& hunk : doc->file.hunks) {
    GitDiffLine header;
    header.kind = 4;
    header.hunk = hunk_index;
    header.text = hunk.header;
    out.lines.push_back(std::move(header));
    for (const auto& line : hunk.lines) {
      GitDiffLine l;
      l.kind     = int(line.kind);
      l.old_line = line.old_line;
      l.new_line = line.new_line;
      l.hunk     = hunk_index;
      l.text     = line.text;
      if (index < detail.size()) {
        const auto& d  = detail[index];
        l.pair         = d.pair >= 0 && size_t(d.pair) < row_of.size() ? row_of[size_t(d.pair)] : -1;
        l.run_start    = d.run_start;
        l.mark_count   = d.marks;
        l.syntax_count = d.syntax;
        l.flags        = d.flags;
      }
      out.lines.push_back(std::move(l));
      ++index;
    }
    ++hunk_index;
  }
  out.runs.reserve(doc->detail.runs.size());
  for (const auto& r : doc->detail.runs) out.runs.push_back({r.start, r.length, r.kind, r.flags});
  out.language         = doc->detail.language;
  out.unimportant_only = doc->detail.unimportant_only;
  return out;
}

namespace {
GitPatternStates pattern_states_of(const fcgit::CompiledRules* rules) {
  GitPatternStates out;
  if (!rules) return out;
  for (const auto& p : fcgit::pattern_states(*rules)) out.push_back({int(p.set), int(p.index), p.line, p.ok, p.off, p.message, p.position});
  return out;
}
}  // namespace

GitPatternStates git_set_diff_detail(const GitDiffDetailOptions& options) {
  fcgit::DetailSettings settings;
  settings.marks  = options.marks;
  settings.syntax = options.syntax;
  std::vector<fcgit::DiffRuleSet> sets;
  for (const auto& r : options.rules) {
    fcgit::DiffRuleSet set;
    set.name          = r.name;
    set.masks         = r.masks;
    set.leading       = r.leading;
    set.trailing      = r.trailing;
    set.amount        = r.amount;
    set.all_space     = r.all_space;
    set.blank_lines   = r.blank_lines;
    set.line_ends     = r.line_ends;
    set.comments      = r.comments;
    set.letter_case   = r.letter_case;
    set.text_patterns = r.text_patterns;
    set.line_patterns = r.line_patterns;
    sets.push_back(std::move(set));
  }
  if (!sets.empty()) settings.rules = fcgit::compile_rules(sets);
  auto states = pattern_states_of(settings.rules.get());
  fcgit::set_detail_settings(std::move(settings));
  return states;
}

GitPatternStates git_diff_rule_state() { return pattern_states_of(fcgit::detail_settings()->rules.get()); }

std::string git_language_for(const std::string& path) {
  const auto* language = fcsyntax::language_for(path);
  return language ? language->name : std::string();
}

GitPatternCheck git_check_diff_pattern(const std::string& pattern, const std::string& sample) {
  const auto      check = fcgit::check_pattern(pattern, sample);
  GitPatternCheck out;
  out.ok       = check.ok;
  out.message  = check.message;
  out.position = check.position;
  for (const auto& [a, b] : check.ranges) out.matches.push_back({a, b - a, 0, 0});
  return out;
}

uint64_t git_diff_version(uint64_t tab, const std::string& key) {
  auto* repo = repo_of(tab);
  return repo && repo->diff(key) ? repo->diff_version(key) : 0;
}

void git_set_diff_limits(int64_t lines, int64_t bytes) {
  limits().lines = std::max<int64_t>(100, lines);
  limits().bytes = std::max<int64_t>(64 * 1024, bytes);
}

GitChangeList git_changes(uint64_t tab) {
  GitChangeList out;
  auto*         repo = repo_of(tab);
  if (!repo) return out;
  const auto& status = repo->status();
  auto conflict_text = [](char x, char y) -> std::string {
    std::string xy{x, y};
    if (xy == "DD") return "both deleted";
    if (xy == "AU") return "added here";
    if (xy == "UD") return "deleted there, changed here";
    if (xy == "UA") return "added there";
    if (xy == "DU") return "deleted here, changed there";
    if (xy == "AA") return "both added";
    return "both changed";
  };
  for (const auto& e : status.entries) {
    using K = fcgit::StatusEntry::Kind;
    if (e.kind == K::Ignored) continue;
    if (e.kind == K::Unmerged) {
      GitChangeInfo c;
      c.path     = e.path;
      c.group    = 0;
      c.status   = "U";
      c.conflict = conflict_text(e.index, e.worktree);
      c.submodule = e.is_submodule();
      out.push_back(std::move(c));
      continue;
    }
    if (e.kind == K::Untracked) {
      GitChangeInfo c;
      c.path   = e.path;
      c.group  = 2;
      c.status = "?";
      c.folder = !e.path.empty() && e.path.back() == '/';
      out.push_back(std::move(c));
      continue;
    }
    if (e.index != '.') {
      GitChangeInfo c;
      c.path         = e.path;
      c.orig_path    = e.orig_path;
      c.group        = 3;
      c.status       = std::string(1, e.index);
      c.submodule    = e.is_submodule();
      c.mode_changed = e.mode_head && e.mode_index && e.mode_head != e.mode_index;
      if (auto at = status.staged_counts.find(e.path); at != status.staged_counts.end()) {
        c.added   = at->second.added;
        c.removed = at->second.removed;
        c.binary  = at->second.binary;
      }
      out.push_back(std::move(c));
    }
    if (e.worktree != '.') {
      GitChangeInfo c;
      c.path          = e.path;
      c.group         = 1;
      c.status        = std::string(1, e.worktree);
      c.submodule     = e.is_submodule();
      c.intent_to_add = e.index == '.' && e.worktree == 'A';
      c.mode_changed  = e.mode_index && e.mode_worktree && e.mode_index != e.mode_worktree;
      if (auto at = status.unstaged_counts.find(e.path); at != status.unstaged_counts.end()) {
        c.added   = at->second.added;
        c.removed = at->second.removed;
        c.binary  = at->second.binary;
      }
      out.push_back(std::move(c));
    }
  }
  std::stable_sort(out.begin(), out.end(), [](const GitChangeInfo& a, const GitChangeInfo& b) {
    if (a.group != b.group) return a.group < b.group;
    return a.path < b.path;
  });
  return out;
}

}  // namespace fce

// --- M2: changing the working tree and the index

namespace fce {
namespace {

struct ResultQueue {
  std::vector<GitActionResult> results;
  uint64_t                     next = 1;
};
ResultQueue& queue() {
  static ResultQueue value;
  return value;
}

struct UndoLimits {
  int days = 30, entries = 200;
};
UndoLimits& undo_limits() {
  static UndoLimits value;
  return value;
}

// The undo list of each repository, by its path, loaded from the profile when first needed (spec 12.6).
std::map<std::string, fcgit::UndoBook>& undo_books() {
  static std::map<std::string, fcgit::UndoBook> value;
  return value;
}
std::string repo_key(fcgit::Repository* repo) { return repo->paths().work.empty() ? repo->paths().git_dir : repo->paths().work; }
bool        has_profile() { return git() && !git()->profile().empty(); }
boost::filesystem::path undo_file(fcgit::Repository* repo) { return fcgit::repo_profile_dir(git()->profile(), repo_key(repo)) / "undo.json"; }
fcgit::UndoBook& book_of(fcgit::Repository* repo) {
  auto key = repo_key(repo);
  auto at  = undo_books().find(key);
  if (at == undo_books().end()) at = undo_books().emplace(key, has_profile() ? fcgit::load_undo(undo_file(repo)) : fcgit::UndoBook{}).first;
  return at->second;
}
void save_book(fcgit::Repository* repo) {
  if (!has_profile()) return;
  try {
    fcgit::save_undo(undo_file(repo), book_of(repo));
  } catch (const std::exception&) {
    // The list stays in memory; the next change tries again.
  }
}

// Runs an action and puts its result in the queue for the app. With an undo kind, the state of the
// references is read before and after, and the action goes into the undo list (spec 12.6).
uint64_t start_action(uint64_t tab, const std::string& name, fcgit::Repository::ActionSteps steps, unsigned refresh = fcgit::RefreshAll,
                      std::string undo_kind = "", std::function<void(fcgit::ActionResult&)> finish = {}) {
  auto* repo = repo_of(tab);
  if (!repo) return 0;
  auto id = queue().next++;
  if (!undo_kind.empty())
    steps = [inner = std::move(steps), undo_kind](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t repo_id) {
      auto before = fcgit::read_state(c, p, repo_id);
      auto r      = inner(c, p, repo_id);
      r.before    = std::move(before);
      r.after     = fcgit::read_state(c, p, repo_id);
      if (r.undo_kind.empty()) r.undo_kind = undo_kind;
      if (r.undo_kind == "soft" && r.ok && r.after->head_oid != r.before->head_oid) {
        fcgit::GitCommand message;
        message.cwd    = p.work;
        message.args   = {"log", "-1", "--format=%B", "HEAD"};
        r.undo_message = fcgit::run_git(c, message, repo_id, "undo", false).out;
      }
      return r;
    };
  repo->action(name, std::move(steps), [id, tab, name, finish](fcgit::ActionResult r) {
    if (finish) finish(r);
    if (r.ok && r.before && r.after) {
      const auto& kind     = r.undo_kind;
      const bool  files    = kind == "discard" || kind == "delete" || kind == "discard_lines" || kind == "restore";
      const bool  changed  = !(*r.before == *r.after);
      const bool  snapshot = !r.value.empty() && !r.snapshot_paths.empty();
      if (auto* repo = repo_of(tab); repo && (changed || kind == "remote" || kind == "apply" || (files && snapshot))) {
        fcgit::UndoEntry entry;
        entry.name    = name;
        entry.time    = fcgit::now_seconds();
        entry.before  = *r.before;
        entry.after   = *r.after;
        entry.kind    = kind;
        entry.message = r.undo_message;
        entry.stash   = r.undo_stash;
        if (snapshot) {
          entry.snapshot       = r.value;
          entry.snapshot_paths = r.snapshot_paths;
        }
        book_of(repo).add(std::move(entry), undo_limits().days, undo_limits().entries);
        save_book(repo);
        repo->notify();
      }
    }
    GitActionResult out;
    out.id         = id;
    out.tab        = tab;
    out.name       = name;
    out.ok         = r.ok;
    out.error_kind = fcgit::error_kind_name(r.kind);
    out.message    = r.message;
    out.output     = r.output;
    out.value      = r.value;
    queue().results.push_back(std::move(out));
  }, refresh);
  return id;
}

std::string first_line(const std::string& text) {
  for (const auto& line : fcgit::split_lines(text)) {
    auto l = line;
    for (const char* prefix : {"fatal: ", "error: "})
      if (l.rfind(prefix, 0) == 0) l = l.substr(std::string(prefix).size());
    if (!l.empty()) return l;
  }
  return text;
}

// One git command as a step; fills `result` when it fails.
bool step(fcgit::GitContext& context, uint64_t repo, const fcgit::RepoPaths& paths, std::vector<std::string> args, const std::string& name,
          fcgit::ActionResult& result, const std::string& input = "", bool feed = false, bool prompt = false) {
  fcgit::GitCommand command;
  command.cwd        = paths.work.empty() ? paths.git_dir : paths.work;
  command.read       = false;
  command.prompt     = prompt;
  command.args       = std::move(args);
  command.input      = input;
  command.feed_input = feed;
  auto r             = fcgit::run_git(context, command, repo, name, true);
  result.output += r.out + r.err;
  if (r.ok()) return true;
  result.ok      = false;
  result.kind    = r.cancelled ? fcgit::ErrorKind::Cancelled : fcgit::classify_error(r.exit_code, r.err, r.out);
  result.message = name + " failed: " + first_line(r.err.empty() ? (r.started ? r.out : r.spawn_error) : r.err);
  return false;
}

std::vector<std::string> without(const std::vector<std::string>& all, const std::vector<std::string>& skipped) {
  std::vector<std::string> out;
  for (const auto& p : all)
    if (std::find(skipped.begin(), skipped.end(), p) == skipped.end()) out.push_back(p);
  return out;
}

std::vector<std::string> with_paths(std::vector<std::string> args, const GitStringList& paths) {
  args.push_back("--");
  args.insert(args.end(), paths.begin(), paths.end());
  return args;
}

}  // namespace

GitActionResultList git_take_results() { return std::exchange(queue().results, {}); }

void git_set_undo_limits(int days, int entries) {
  undo_limits().days    = std::max(days, 1);
  undo_limits().entries = std::max(entries, 1);
}

GitUndoList git_undo_list(uint64_t tab) {
  GitUndoList out;
  auto*       repo = repo_of(tab);
  if (!repo) return out;
  const auto& book = book_of(repo);
  for (size_t i = 0; i < book.entries.size(); ++i) {
    const auto& e = book.entries[i];
    out.push_back({e.id, e.name, e.kind, e.time, i >= book.done});
  }
  return out;
}

namespace {
// Undoes entries from the newest in effect down to `stop` (inclusive), or redoes from the oldest undone up to it.
uint64_t step_book(uint64_t tab, uint64_t stop, bool undo) {
  auto* repo = repo_of(tab);
  if (!repo) return 0;
  auto&                         book = book_of(repo);
  std::vector<fcgit::UndoEntry> todo;
  if (undo) {
    for (size_t i = book.done; i-- > 0;) {
      todo.push_back(book.entries[i]);
      if (book.entries[i].id == stop || stop == 0) break;
    }
  } else {
    for (size_t i = book.done; i < book.entries.size(); ++i) {
      todo.push_back(book.entries[i]);
      if (book.entries[i].id == stop || stop == 0) break;
    }
  }
  if (todo.empty()) return 0;
  auto progress = std::make_shared<std::vector<std::pair<uint64_t, fcgit::ActionResult>>>();
  const auto name = std::string(undo ? "Undo " : "Redo ") + (todo.size() == 1 ? todo[0].name : std::to_string(todo.size()) + " Actions");
  return start_action(tab, name, [todo, undo, progress, name](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    std::string         messages;
    for (const auto& entry : todo) {
      if (entry.kind == "remote") {
        // A push changed a remote: nothing to do here; the list steps over it (spec 12.6).
        progress->emplace_back(entry.id, fcgit::ActionResult{});
        if (todo.size() == 1) {
          r.ok      = false;
          r.message = entry.name + " can't be " + (undo ? "undone" : "redone") + " here";
          return r;
        }
        continue;
      }
      auto one = fcgit::undo_entry(c, p, id, entry, undo);
      r.output += one.output;
      if (!one.ok) {
        r.ok      = false;
        r.kind    = one.kind;
        r.message = std::string(undo ? "Undo " : "Redo ") + entry.name + " stopped: " + one.message;
        return r;
      }
      progress->emplace_back(entry.id, std::move(one));
      if (undo && entry.kind == "soft") messages = entry.message;
    }
    r.value   = messages;  // The undone commit's message, for the message box.
    r.message = name + " done";
    return r;
  }, fcgit::RefreshAll, "", [tab, undo, progress](fcgit::ActionResult&) {
    auto* repo = repo_of(tab);
    if (!repo) return;
    auto& book = book_of(repo);
    for (const auto& [entry_id, result] : *progress) {
      if (undo) {
        if (book.done > 0 && book.entries[book.done - 1].id == entry_id) --book.done;
      } else if (book.done < book.entries.size() && book.entries[book.done].id == entry_id) {
        auto& e = book.entries[book.done];
        // A redo that kept a new copy: the next undo brings back that one.
        if (!result.value.empty() && !result.snapshot_paths.empty()) {
          e.snapshot       = result.value;
          e.snapshot_paths = result.snapshot_paths;
        }
        ++book.done;
      }
    }
    if (!progress->empty()) {
      save_book(repo);
      repo->notify();
    }
  });
}
}  // namespace

uint64_t git_undo(uint64_t tab, uint64_t back_to) { return step_book(tab, back_to, true); }
uint64_t git_redo(uint64_t tab, uint64_t up_to) { return step_book(tab, up_to, false); }

uint64_t git_stage(uint64_t tab, const GitStringList& paths) {
  return start_action(tab, "Stage", [paths](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    if (step(c, id, p, with_paths({"add", "-A"}, paths), "Stage", r)) r.message = paths.size() == 1 ? "Staged " + paths[0] : "Staged " + std::to_string(paths.size()) + " files";
    return r;
  });
}

uint64_t git_unstage(uint64_t tab, const GitStringList& paths) {
  auto* repo = repo_of(tab);
  if (!repo) return 0;
  const bool unborn = repo->refs().head_oid.empty();
  return start_action(tab, "Unstage", [paths, unborn](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    // Before the first commit there is no HEAD to restore from: the entries leave the index.
    auto args = unborn ? with_paths({"rm", "--cached", "-r", "-q"}, paths) : with_paths({"restore", "--staged"}, paths);
    if (step(c, id, p, args, "Unstage", r)) r.message = paths.size() == 1 ? "Unstaged " + paths[0] : "Unstaged " + std::to_string(paths.size()) + " files";
    return r;
  });
}

uint64_t git_discard(uint64_t tab, const GitStringList& paths) {
  return start_action(tab, "Discard", [paths](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult      r;
    std::vector<std::string> skipped;
    std::string              error;
    r.value = fcgit::snapshot(c, id, p, paths, "Discard " + (paths.size() == 1 ? paths[0] : std::to_string(paths.size()) + " files"), {}, skipped,
                              error);
    if (!error.empty()) {
      r.ok      = false;
      r.kind    = fcgit::ErrorKind::Unknown;
      r.message = error + "; nothing was discarded";
      return r;
    }
    r.snapshot_paths = without(paths, skipped);
    if (step(c, id, p, with_paths({"restore", "--worktree"}, paths), "Discard", r))
      r.message = (paths.size() == 1 ? "Discarded changes to " + paths[0] : "Discarded changes to " + std::to_string(paths.size()) + " files") +
                  (skipped.empty() ? "" : "; " + std::to_string(skipped.size()) + " files were too large to keep for undo");
    return r;
  }, fcgit::RefreshAll, "discard");
}

uint64_t git_delete_untracked(uint64_t tab, const GitStringList& paths) {
  return start_action(tab, "Delete", [paths](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult      r;
    std::vector<std::string> skipped;
    std::string              error;
    r.value = fcgit::snapshot(c, id, p, paths, "Delete " + (paths.size() == 1 ? paths[0] : std::to_string(paths.size()) + " files"), {}, skipped,
                              error);
    if (!error.empty()) {
      r.ok      = false;
      r.message = error + "; nothing was deleted";
      return r;
    }
    r.snapshot_paths = without(paths, skipped);
    int removed = 0;
    for (const auto& path : paths) {
      // Only inside the working tree, never the repository itself; here or on a host.
      std::string error;
      auto        n = fcgit::remove_below(p.work, {path}, error);
      if (n > 0) removed += n;
      if (!error.empty()) {
        r.ok      = false;
        r.message = "Couldn't delete " + path + ": " + error;
        return r;
      }
    }
    r.message = "Deleted " + (paths.size() == 1 ? paths[0] : std::to_string(paths.size()) + " untracked files") +
                (skipped.empty() ? "" : "; " + std::to_string(skipped.size()) + " were too large to keep for undo");
    return r;
  }, fcgit::RefreshAll, "delete");
}

uint64_t git_stage_all(uint64_t tab, bool tracked_only) {
  return start_action(tab, tracked_only ? "Stage Changed Files" : "Stage Everything", [tracked_only](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    if (step(c, id, p, {"add", tracked_only ? "-u" : "-A", "--", ":/"}, "Stage", r)) r.message = tracked_only ? "Staged all changed files" : "Staged everything";
    return r;
  });
}

uint64_t git_unstage_all(uint64_t tab) {
  auto* repo = repo_of(tab);
  if (!repo) return 0;
  const bool unborn = repo->refs().head_oid.empty();
  return start_action(tab, "Unstage Everything", [unborn](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    auto args = unborn ? std::vector<std::string>{"rm", "--cached", "-r", "-q", "--", ":/"} : std::vector<std::string>{"reset", "-q"};
    if (step(c, id, p, args, "Unstage", r)) r.message = "Unstaged everything";
    return r;
  });
}

namespace {
// Applies part of a commit's change, or its reverse, to the working tree, unstaged (spec 12.4). When it doesn't apply
// cleanly, a three-way merge is tried, which leaves conflict markers in the file.
uint64_t apply_commit_change(uint64_t tab, const fcgit::DiffDocument& doc, const std::set<int>& chosen, bool reverse) {
  size_t total = 0;
  for (const auto& h : doc.file.hunks) total += h.lines.size();
  const bool whole = chosen.size() == total;
  // The whole file: git's own patch, whose index line lets a three-way merge find the base.
  auto patch = whole ? doc.text : fcgit::partial_patch(doc.file, chosen, fcgit::PatchMode::Stage);
  if (patch.empty()) return 0;
  const auto path = doc.file.deleted ? doc.file.old_path : doc.file.new_path;
  const auto name = std::string(reverse ? "Revert " : "Apply ") + (whole ? "File's Change" : "Hunk");
  return start_action(tab, name, [patch, path, reverse, whole, name](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    std::vector<std::string> skipped;
    std::string              error;
    boost::system::error_code ec;
    if ((void)ec, fcgit::path_exists(p.work + "/" + path)) {
      fcgit::snapshot(c, id, p, {path}, name + " " + path, {}, skipped, error);
      if (!error.empty()) {
        r.ok      = false;
        r.message = error + "; nothing was changed";
        return r;
      }
    }
    auto apply = [&](std::vector<std::string> extra) {
      fcgit::GitCommand command;
      command.cwd        = p.work;
      command.read       = false;
      command.args       = {"apply", "--recount", "--whitespace=nowarn"};
      command.args.insert(command.args.end(), extra.begin(), extra.end());
      if (reverse) command.args.push_back("-R");
      command.args.push_back("-");
      command.input      = patch;
      command.feed_input = true;
      return fcgit::run_git(c, command, id, name, true);
    };
    auto plain = apply(whole ? std::vector<std::string>{} : std::vector<std::string>{"--unidiff-zero"});
    r.output   = plain.out + plain.err;
    if (plain.ok()) {
      r.message = std::string(reverse ? "Reverted the change to " : "Applied the change to ") + path;
      return r;
    }
    if (!whole) {
      r.ok      = false;
      r.message = "The hunk doesn't apply to " + path + " as it is now";
      return r;
    }
    auto merged = apply({"--3way"});
    r.output += merged.out + merged.err;
    if (merged.ok()) {
      // --3way updates the index; the change stays unstaged.
      fcgit::GitCommand unstage;
      unstage.cwd  = p.work;
      unstage.read = false;
      unstage.args = {"restore", "--staged", "--", path};
      fcgit::run_git(c, unstage, id, name, true);
      r.message = std::string(reverse ? "Reverted" : "Applied") + " the change to " + path + " with a three-way merge";
      return r;
    }
    r.ok      = false;
    r.message = merged.err.find("conflict") != std::string::npos || merged.out.find("conflict") != std::string::npos
                  ? "Conflicts in " + path + ": the markers are in the file"
                  : "The change doesn't apply to " + path + ": " + first_line(merged.err);
    return r;
  }, fcgit::RefreshAll);
}
}  // namespace

uint64_t git_apply_lines(uint64_t tab, const std::string& diff_key, const GitLineList& lines, int mode) {
  auto* repo = repo_of(tab);
  if (!repo) return 0;
  const auto* doc = repo->diff(diff_key);
  if (!doc || !doc->loaded || doc->too_large || doc->binary || doc->whitespace_ignored) return 0;
  // Rows of the app's list: a hunk header row stands for its whole hunk.
  std::set<int> chosen;
  int64_t       row = 0;
  int           index = 0;
  for (int h = 0; h < int(doc->file.hunks.size()); ++h) {
    const bool whole_hunk = std::find(lines.begin(), lines.end(), row) != lines.end();
    ++row;
    for (size_t i = 0; i < doc->file.hunks[size_t(h)].lines.size(); ++i, ++row, ++index)
      if (whole_hunk || std::find(lines.begin(), lines.end(), row) != lines.end()) chosen.insert(index);
  }
  if (chosen.empty()) return 0;
  if (mode == 3 || mode == 4) return apply_commit_change(tab, *doc, chosen, mode == 4);
  const auto patch_mode = mode == 0 ? fcgit::PatchMode::Stage : mode == 1 ? fcgit::PatchMode::Unstage : fcgit::PatchMode::Discard;
  auto       patch      = fcgit::partial_patch(doc->file, chosen, patch_mode);
  if (patch.empty()) return 0;
  const auto path      = doc->file.new_path;
  const bool untracked = doc->file.new_file && diff_key.rfind("untracked", 0) == 0;
  const auto name      = mode == 0 ? "Stage Lines" : mode == 1 ? "Unstage Lines" : "Discard Lines";
  return start_action(tab, name, [patch, mode, path, untracked, name](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    // An untracked file is recorded as "new, not yet added" so that its lines can be staged.
    if (untracked && !step(c, id, p, {"add", "-N", "--", path}, name, r)) return r;
    if (mode == 2) {
      std::vector<std::string> skipped;
      std::string              error;
      r.value = fcgit::snapshot(c, id, p, {path}, std::string("Discard lines of ") + path, {}, skipped, error);
      if (!error.empty()) {
        r.ok      = false;
        r.message = error + "; nothing was discarded";
        return r;
      }
      if (skipped.empty()) r.snapshot_paths = {path};
      r.undo_message = patch;
    }
    std::vector<std::string> args = {"apply", "--recount", "--unidiff-zero", "--whitespace=nowarn"};
    if (mode != 2) args.push_back("--cached");
    if (mode != 0) args.push_back("-R");
    args.push_back("-");
    if (step(c, id, p, args, name, r, patch, true)) r.message = std::string(mode == 0 ? "Staged" : mode == 1 ? "Unstaged" : "Discarded") + " lines of " + path;
    return r;
  }, fcgit::RefreshAll, mode == 2 ? "discard_lines" : "");
}

uint64_t git_commit_changes(uint64_t tab, const GitCommitOptions& options) {
  auto* repo = repo_of(tab);
  if (!repo) return 0;
  std::vector<std::string> args = {"commit", "-F", "-"};
  // The message box is an editor: comments go unless commit.cleanup says otherwise.
  if (!repo->config().find("commit.cleanup")) args.push_back("--cleanup=strip");
  if (options.amend) args.push_back("--amend");
  if (options.no_verify) args.push_back("--no-verify");
  if (options.signoff) args.push_back("--signoff");
  if (options.allow_empty) args.push_back("--allow-empty");
  if (options.all) args.push_back("--all");
  if (options.sign == 1) args.push_back("-S");
  if (options.sign == 2) args.push_back("--no-gpg-sign");
  if (!options.author.empty()) args.push_back("--author=" + options.author);
  if (!options.date.empty()) args.push_back("--date=" + options.date);
  const auto name = std::string(options.amend ? "Amend" : "Commit") + (options.no_verify ? " Without Hooks" : "");
  return start_action(tab, name, [args, options, name](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    // Committing a merge: undo puts the branch back and the working tree with it, not a staged merge result.
    boost::system::error_code ec;
    if (fcgit::path_exists(p.git_dir + "/MERGE_HEAD")) r.undo_kind = "normal";
    // Signing may ask for a passphrase.
    if (!step(c, id, p, args, name, r, options.message, true, true)) {
      if (r.kind == fcgit::ErrorKind::Unknown && r.output.find("hook") != std::string::npos) r.kind = fcgit::ErrorKind::HookFailed;
      return r;
    }
    fcgit::GitCommand head;
    head.cwd    = p.work;
    head.args   = {"rev-parse", "HEAD"};
    auto oid    = fcgit::run_git(c, head, id, "commit", false);
    r.value     = fcgit::split_lines(oid.out).empty() ? "" : fcgit::split_lines(oid.out)[0];
    r.message   = std::string(options.amend ? "Amended " : "Committed ") + r.value.substr(0, 7);
    return r;
  }, fcgit::RefreshAll, "soft");
}

uint64_t git_write_staged(uint64_t tab, const std::string& path, const std::string& text) {
  return start_action(tab, "Edit Staged Version", [path, text](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    auto run = [&](std::vector<std::string> args, const std::string& input, bool feed) {
      fcgit::GitCommand command;
      command.cwd        = p.work.empty() ? p.git_dir : p.work;
      command.read       = false;
      command.args       = std::move(args);
      command.input      = input;
      command.feed_input = feed;
      return fcgit::run_git(c, command, id, "Edit Staged Version", true);
    };
    // The staged entry's mode stays; the new contents get a blob of their own.
    auto entry = run({"ls-files", "-s", "--", path}, "", false);
    auto mode  = entry.out.substr(0, entry.out.find(' '));
    if (!entry.ok() || mode.size() != 6) {
      r.ok      = false;
      r.message = path + " isn't staged";
      return r;
    }
    auto blob = run({"hash-object", "-w", "--stdin", "--path", path}, text, true);
    auto oid  = fcgit::split_lines(blob.out);
    if (!blob.ok() || oid.empty()) {
      r.ok      = false;
      r.message = "Couldn't store the text: " + first_line(blob.err);
      return r;
    }
    auto updated = run({"update-index", "--cacheinfo", mode + "," + oid[0] + "," + path}, "", false);
    r.output     = updated.out + updated.err;
    if (!updated.ok()) {
      r.ok      = false;
      r.message = "Couldn't stage the text: " + first_line(updated.err);
      return r;
    }
    r.message = "The staged version of " + path + " was changed";
    return r;
  });
}

std::string git_config_get(uint64_t tab, const std::string& key) {
  auto* repo = repo_of(tab);
  if (!repo) return {};
  auto* entry = repo->config().find(key);
  return entry ? entry->value : std::string();
}

GitIdentity git_identity(uint64_t tab) {
  GitIdentity out;
  auto*       repo = repo_of(tab);
  if (!repo) return out;
  const auto& config = repo->config();
  if (auto* name = config.find("user.name")) {
    out.name   = name->value;
    out.origin = name->origin;
  }
  if (auto* email = config.find("user.email")) out.email = email->value;
  if (auto* sign = config.find("commit.gpgsign")) out.signs = sign->value == "true" || sign->value == "1" || sign->value == "yes" || sign->value == "on";
  if (auto* comment = config.find("core.commentchar")) out.comment_char = comment->value == "auto" ? "#" : comment->value;
  if (auto* cleanup = config.find("commit.cleanup")) out.cleanup = cleanup->value;
  if (auto* templ = config.find("commit.template")) {
    // A template path is relative to the home folder when it starts with ~.
    auto path = templ->value;
    if (path.rfind("~/", 0) == 0 && std::getenv("HOME")) path = std::string(std::getenv("HOME")) + path.substr(1);
    std::ifstream in(path, std::ios::binary);
    if (in) {
      std::stringstream text;
      text << in.rdbuf();
      out.template_text = text.str();
    }
  }
  return out;
}

namespace {
std::map<uint64_t, std::shared_ptr<fcgit::CancelToken>>& cancels() {
  static std::map<uint64_t, std::shared_ptr<fcgit::CancelToken>> value;
  return value;
}
}  // namespace

namespace {
// Messages still to come for a rebase that stopped, by repository path (spec 12.3).
std::map<std::string, std::string>& pending_messages() {
  static std::map<std::string, std::string> value;
  return value;
}
bool rebase_in_progress(const fcgit::RepoPaths& p) {
  boost::system::error_code ec;
  (void)ec;
  return fcgit::path_exists(p.git_dir + "/rebase-merge") || fcgit::path_exists(p.git_dir + "/rebase-apply");
}
std::string quoted_helper() {
  auto* g = git();
  return g ? "'" + g->context()->environment.helper + "'" : "";
}
}  // namespace

uint64_t git_run(uint64_t tab, const std::string& name, const GitStepList& steps, int refresh) {
  auto token = std::make_shared<fcgit::CancelToken>();
  cancels()[tab] = token;
  // How undo treats it, from what it runs (spec 12.6).
  std::string kind = "normal", stash_name;
  int         stash_steps = 0;
  bool        remote = false, commit = false;
  for (const auto& s : steps) {
    if (s.args.empty()) continue;
    remote |= s.args[0] == "push";
    commit |= s.args[0] == "commit";
    if (s.args[0] == "stash" && s.args.size() > 1) {
      ++stash_steps;
      const auto& sub = s.args[1];
      kind            = sub == "push" ? "stash" : sub == "pop" || sub == "branch" ? "pop" : sub == "apply" ? "apply" : "normal";
      if (sub == "apply") stash_name = s.args.back();
    }
  }
  if (stash_steps != 1) kind = "normal";
  if (commit && stash_steps == 0) kind = "soft";
  if (remote) kind = "remote";
  // Continuing a planned rebase: its messages still to come go with it.
  std::string messages_dir, helper;
  bool        rebase_step = false;
  if (auto* repo = repo_of(tab)) {
    for (const auto& s : steps) rebase_step |= s.args.size() > 1 && s.args[0] == "rebase" && (s.args[1] == "--continue" || s.args[1] == "--skip" || s.args[1] == "--abort");
    auto at = pending_messages().find(repo_key(repo));
    if (rebase_step && at != pending_messages().end()) {
      messages_dir = at->second;
      helper       = quoted_helper();
      if (fcgit::is_on_host(messages_dir)) {
        // On a host: the script next to the messages, and the paths as the host sees them.
        auto folder  = fcgit::split_host(boost::filesystem::path(messages_dir).parent_path().native()).path;
        helper       = "sh " + fcgit::sh_quote(folder + "/editor.sh");
        messages_dir = folder + "/messages";
      }
    }
  }
  const auto repo_path = repo_of(tab) ? repo_key(repo_of(tab)) : std::string();
  auto finish = [repo_path, messages_dir, rebase_step](fcgit::ActionResult& r) {
    if (!rebase_step || !r.rebase_done) return;
    auto at = pending_messages().find(repo_path);
    if (at == pending_messages().end()) return;
    boost::system::error_code ec;
    auto folder = boost::filesystem::path(at->second).parent_path();
    if (fcgit::is_on_host(folder.native())) {
      std::string error;
      fcgit::remove_below(folder.parent_path().native(), {folder.filename().native()}, error);
    } else {
      boost::filesystem::remove_all(folder, ec);
    }
    pending_messages().erase(at);
  };
  return start_action(tab, name, [steps, name, token, kind, stash_name, messages_dir, helper, rebase_step](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    if (kind == "apply") {
      fcgit::GitCommand which;
      which.cwd    = p.work;
      which.args   = {"rev-parse", "--verify", "-q", stash_name};
      auto lines   = fcgit::split_lines(fcgit::run_git(c, which, id, "undo", false).out);
      r.undo_stash = lines.empty() ? "" : lines[0];
    }
    {
      boost::system::error_code ec;
      (void)ec;
      if (kind == "soft" && fcgit::path_exists(p.git_dir + "/MERGE_HEAD")) r.undo_kind = "normal";
    }
    for (const auto& s : steps) {
      if (token->cancelled()) {
        r.ok      = false;
        r.kind    = fcgit::ErrorKind::Cancelled;
        r.message = name + " was cancelled";
        return r;
      }
      fcgit::GitCommand command;
      command.cwd        = p.work.empty() ? p.git_dir : p.work;
      command.read       = false;
      command.prompt     = s.prompt;
      command.args       = s.args;
      command.input      = s.input;
      command.feed_input = !s.input.empty();
      if (!messages_dir.empty() && !helper.empty() && !s.args.empty() && s.args[0] == "rebase")
        command.env = {{"GIT_EDITOR", helper}, {"FC_GIT_MESSAGES", messages_dir}};
      auto result        = fcgit::run_git(c, command, id, name, true, token.get());
      r.output += result.out + result.err;
      if (result.ok() || s.allow_failure) continue;
      r.ok      = false;
      r.kind    = result.cancelled ? fcgit::ErrorKind::Cancelled : fcgit::classify_error(result.exit_code, result.err, result.out);
      r.message = result.cancelled ? name + " was cancelled" : name + " failed: " + first_line(result.err.empty() ? result.out : result.err);
      // On an SSH host, git can't ask this Mac for a password of the host's own remotes (spec 20.6).
      if (r.kind == fcgit::ErrorKind::AuthenticationFailed && fcgit::is_on_host(p.work))
        r.message += ". The host's git can't ask for a password from here: give " + fcgit::split_host(p.work).host +
                     " an SSH key or a credential helper for that remote";
      return r;
    }
    r.message = name + " done";
    r.rebase_done = rebase_step && !rebase_in_progress(p);
    return r;
  }, refresh == 0 ? fcgit::RefreshAll : unsigned(refresh), kind, finish);
}

GitRunning git_running(uint64_t tab) {
  GitRunning out;
  auto*      g = git();
  if (!g) return out;
  for (const auto& entry : g->log().entries(tab, false)) {
    if (!entry.running) continue;
    out.present = true;
    out.name    = entry.purpose;
    out.command = entry.display;
    out.started = entry.started;
    // The last progress line: git rewrites it with carriage returns.
    auto text = entry.err.empty() ? entry.out : entry.err;
    while (!text.empty() && (text.back() == '\n' || text.back() == '\r')) text.pop_back();
    auto cut = text.find_last_of("\r\n");
    out.progress = cut == std::string::npos ? text : text.substr(cut + 1);
    break;
  }
  return out;
}

void git_cancel(uint64_t tab) {
  auto at = cancels().find(tab);
  if (at != cancels().end() && at->second) at->second->cancel();
}

uint64_t git_run_in(const std::string& folder, const std::string& name, const GitStepList& steps, const std::string& open) {
  auto* g = git();
  if (!g) return 0;
  auto id      = queue().next++;
  auto token   = std::make_shared<fcgit::CancelToken>();
  cancels()[0] = token;
  auto context = g->context();
  std::thread([context, folder, name, steps, open, token, id] {
    fcgit::ActionResult r;
    for (const auto& s : steps) {
      fcgit::GitCommand command;
      command.cwd    = folder;
      command.read   = false;
      command.prompt = s.prompt;
      command.args   = s.args;
      auto result    = fcgit::run_git(*context, command, 0, name, true, token.get());
      r.output += result.out + result.err;
      if (result.ok() || s.allow_failure) continue;
      r.ok      = false;
      r.kind    = result.cancelled ? fcgit::ErrorKind::Cancelled : fcgit::classify_error(result.exit_code, result.err, result.out);
      r.message = result.cancelled ? name + " was cancelled" : name + " failed: " + first_line(result.err.empty() ? result.out : result.err);
      break;
    }
    if (r.ok) r.message = name + " done";
    context->post([r, id, name, open] {
      GitActionResult out;
      out.id         = id;
      out.name       = name;
      out.ok         = r.ok;
      out.error_kind = fcgit::error_kind_name(r.kind);
      out.message    = r.message;
      out.output     = r.output;
      out.value      = open;
      if (r.ok && !open.empty())
        if (auto* g = git()) out.tab = g->open(open, true);
      queue().results.push_back(std::move(out));
    });
    if (context->changed) context->changed();
  }).detach();
  return id;
}

namespace {
std::map<std::string, fcgit::ConflictDocument>& conflicts() {
  static std::map<std::string, fcgit::ConflictDocument> value;
  return value;
}
std::set<std::string>& conflicts_pending() {
  static std::set<std::string> value;
  return value;
}
}  // namespace

void git_request_conflict(uint64_t tab, const std::string& path) {
  auto* repo = repo_of(tab);
  if (!repo) return;
  auto key = std::to_string(tab) + "\x1f" + path;
  if (conflicts_pending().count(key)) return;
  conflicts_pending().insert(key);
  auto context = git()->context();
  auto work    = repo->paths().work;
  auto id      = repo->id();
  repo->background<fcgit::ConflictDocument>(
    [context, id, work, path] { return fcgit::make_conflict(*context, id, work, path); },
    [key, tab](fcgit::ConflictDocument doc) {
      conflicts_pending().erase(key);
      conflicts()[key] = std::move(doc);
      if (auto* repo = repo_of(tab)) repo->notify();
    });
}

void git_request_conflict_files(uint64_t tab, const std::string& base, const std::string& ours, const std::string& theirs,
                                const std::string& merged) {
  auto* repo = repo_of(tab);
  if (!repo) return;
  auto key = std::to_string(tab) + "\x1f" + merged;
  if (conflicts_pending().count(key)) return;
  conflicts_pending().insert(key);
  auto context = git()->context();
  auto cwd     = repo->paths().work.empty() ? repo->paths().git_dir : repo->paths().work;
  auto id      = repo->id();
  repo->background<fcgit::ConflictDocument>(
    [context, id, cwd, base, ours, theirs, merged] { return fcgit::make_conflict_files(*context, id, cwd, base, ours, theirs, merged); },
    [key, tab](fcgit::ConflictDocument doc) {
      conflicts_pending().erase(key);
      conflicts()[key] = std::move(doc);
      if (auto* repo = repo_of(tab)) repo->notify();
    });
}

GitConflictInfo git_conflict(uint64_t tab, const std::string& path) {
  GitConflictInfo out;
  auto            at = conflicts().find(std::to_string(tab) + "\x1f" + path);
  if (at == conflicts().end()) return out;
  const auto& doc = at->second;
  out.loaded      = doc.loaded;
  out.failed      = doc.failed;
  out.binary      = doc.binary;
  out.error       = doc.error;
  out.path        = doc.path;
  for (const auto& b : doc.blocks) out.blocks.push_back({b.conflict, b.text, b.ours, b.base, b.theirs, b.side});
  out.edited = doc.edited;
  for (const auto& b : doc.file_blocks) out.file_blocks.push_back({b.conflict, b.text, b.ours, b.base, b.theirs, b.side});
  return out;
}

uint64_t git_save_resolution(uint64_t tab, const std::string& path, const std::string& text, bool stage) {
  conflicts().erase(std::to_string(tab) + "\x1f" + path);
  return start_action(tab, stage ? "Save and Stage" : "Save", [path, text, stage](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    if (!fcgit::write_file(p.work + "/" + path, text)) {
      r.ok      = false;
      r.message = "Couldn't write " + path;
      return r;
    }
    if (stage && !step(c, id, p, {"add", "--", path}, "Mark as Resolved", r)) return r;
    r.message = stage ? "Resolved " + path : "Saved " + path;
    return r;
  });
}

uint64_t git_save_version(uint64_t tab, const std::string& rev, const std::string& path, const std::string& destination) {
  return start_action(tab, "Save a Copy", [rev, path, destination](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    fcgit::GitCommand   type;
    type.cwd  = p.work.empty() ? p.git_dir : p.work;
    type.args = {"cat-file", "-t", rev + ":" + path};
    auto kind = fcgit::split_lines(fcgit::run_git(c, type, id, "Save a Copy", false).out);
    if (kind.empty()) {
      r.ok      = false;
      r.message = path + " isn't in " + rev.substr(0, 9);
      return r;
    }
    if (kind[0] == "blob") {
      fcgit::GitCommand blob = type;
      blob.args = {"cat-file", "blob", rev + ":" + path};
      auto data = fcgit::run_git(c, blob, id, "Save a Copy", false);
      std::ofstream out(destination, std::ios::binary | std::ios::trunc);
      out << data.out;
      if (!data.ok() || !out) {
        r.ok      = false;
        r.message = "Couldn't write " + destination;
        return r;
      }
      r.message = "Saved " + path + " as of " + rev.substr(0, 7);
      return r;
    }
    // A folder: everything below it, through git archive and tar.
    fcgit::GitCommand archive = type;
    archive.args = {"archive", "--format=tar", rev, "--", path};
    auto tar     = fcgit::run_git(c, archive, id, "Save a Copy", false);
    if (!tar.ok()) {
      r.ok      = false;
      r.message = "git archive failed: " + first_line(tar.err);
      return r;
    }
    boost::system::error_code ec;
    boost::filesystem::create_directories(destination, ec);
    // The destination is the folder itself: what is below path/ goes straight into it.
    auto trimmed = path;
    while (!trimmed.empty() && trimmed.back() == '/') trimmed.pop_back();
    auto        depth = trimmed.empty() ? 0 : std::count(trimmed.begin(), trimmed.end(), '/') + 1;
    fcgit::ProcessSpec untar;
    untar.argv       = {"/usr/bin/tar", "-x", "-f", "-", "-C", destination};
    if (depth > 0) untar.argv.push_back("--strip-components=" + std::to_string(depth));
    untar.input      = tar.out;
    untar.feed_input = true;
    auto x           = fcgit::run_process(untar);
    if (!x.ok()) {
      r.ok      = false;
      r.message = "Couldn't unpack into " + destination + ": " + first_line(x.err);
      return r;
    }
    r.message = "Saved " + path + " as of " + rev.substr(0, 7);
    return r;
  });
}

uint64_t git_restore_version(uint64_t tab, const std::string& rev, const std::string& path) {
  return start_action(tab, "Restore This Version", [rev, path](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult      r;
    std::vector<std::string> skipped;
    std::string              error;
    boost::system::error_code ec;
    if ((void)ec, fcgit::path_exists(p.work + "/" + path)) {
      r.value = fcgit::snapshot(c, id, p, {path}, "Restore " + path + " as of " + rev.substr(0, 7), {}, skipped, error);
      if (!error.empty()) {
        r.ok      = false;
        r.message = error + "; nothing was restored";
        return r;
      }
      if (skipped.empty()) r.snapshot_paths = {path};
    }
    r.undo_message = rev;
    if (step(c, id, p, {"restore", "--source=" + rev, "--worktree", "--", path}, "Restore This Version", r))
      r.message = "Restored " + path + " as of " + rev.substr(0, 7);
    return r;
  }, fcgit::RefreshAll, "restore");
}

uint64_t git_reset(uint64_t tab, const std::string& commit, int mode) {
  static const char* modes[] = {"--soft", "--mixed", "--keep", "--hard"};
  mode = std::clamp(mode, 0, 3);
  std::vector<std::string> changed;
  if (auto* repo = repo_of(tab))
    for (const auto& e : repo->status().entries)
      if (e.kind != fcgit::StatusEntry::Kind::Untracked && e.kind != fcgit::StatusEntry::Kind::Ignored) changed.push_back(e.path);
  return start_action(tab, "Reset", [commit, mode, changed](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    if (mode == 3 && !changed.empty()) {
      std::vector<std::string> skipped;
      std::string              error;
      r.value = fcgit::snapshot(c, id, p, changed, "Hard reset", {}, skipped, error);
      if (!error.empty()) {
        r.ok      = false;
        r.message = error + "; nothing was reset";
        return r;
      }
      r.snapshot_paths = without(changed, skipped);
    }
    if (step(c, id, p, {"reset", modes[mode], commit}, "Reset", r)) r.message = "Reset to " + commit.substr(0, 7);
    return r;
  }, fcgit::RefreshAll, mode == 0 ? "soft" : mode == 1 ? "mixed" : mode == 3 ? "hard" : "normal");
}


namespace {
// fc-git-editor for a host (spec 12.3, 20.6): the prepared to-do list, and the message for the commit the rebase is at.
const char* const kHostEditorScript =
  "#!/bin/sh\n"
  "case \"$1\" in *git-rebase-todo)\n"
  "  if [ -n \"$FC_GIT_TODO\" ]; then cp \"$FC_GIT_TODO\" \"$1\"; exit 0; fi\n"
  "  if [ -n \"$FC_GIT_ACTIONS\" ]; then awk 'NR==FNR { a[$1]=$2; b[$1]=$3; next } ($1==\"pick\"||$1==\"p\") { for (k in a) if (index($2,k)==1 || index(k,$2)==1)"
  " { $1=a[k]; print; if (b[k]==\"break\") print \"break\"; next } } { print }' \"$FC_GIT_ACTIONS\" \"$1\" > \"$1.fc\" && mv \"$1.fc\" \"$1\"; fi\n"
  "  exit 0;;\n"
  "esac\n"
  "[ -n \"$FC_GIT_MESSAGES\" ] || exit 0\n"
  "done=\"$(dirname \"$1\")/rebase-merge/done\"\n"
  "[ -f \"$done\" ] || exit 0\n"
  "oid=$(grep -v '^#' \"$done\" | grep -v '^ *$' | tail -1 | awk '{print ($2 == \"-C\" || $2 == \"-c\") ? $3 : $2}')\n"
  "for f in \"$FC_GIT_MESSAGES\"/*.msg; do [ -f \"$f\" ] || continue; k=$(basename \"$f\" .msg);"
  " case \"$k\" in \"$oid\"*) cp \"$f\" \"$1\"; rm \"$f\"; exit 0;; esac;"
  " case \"$oid\" in \"$k\"*) cp \"$f\" \"$1\"; rm \"$f\"; exit 0;; esac; done\n"
  "exit 0\n";
}  // namespace

uint64_t git_rewrite(uint64_t tab, const std::string& name, const std::string& base, const std::string& todo, const GitStringList& message_keys,
                     const GitStringList& messages, bool autostash, bool edit_contents, bool update_refs, bool keep_merges) {
  auto* g    = git();
  auto* repo = repo_of(tab);
  if (!g || !repo || message_keys.size() != messages.size()) return 0;
  auto editor = g->context()->environment.helper;
  // Here the helper is fc-git-editor; on a host a shell script doing the same is put in the Git directory.
  if (editor.empty() && !fcgit::is_on_host(repo->paths().work)) return 0;
  // Other branches pointing into the range get an update-ref line after their commit (or its squash group).
  std::string plan = todo;
  if (update_refs && !keep_merges) {
    std::map<std::string, std::vector<std::string>> branches;  // oid -> refs
    for (const auto& r : repo->refs().refs)
      if (r.full.rfind("refs/heads/", 0) == 0 && !r.head && r.worktree.empty()) branches[r.oid].push_back(r.full);
    auto lines = fcgit::split_lines(todo);
    std::string out;
    for (size_t i = 0; i < lines.size(); ++i) {
      out += lines[i] + "\n";
      auto first = lines[i].find(' ');
      if (first == std::string::npos) continue;
      auto rest   = lines[i].substr(first + 1);
      auto oid    = rest.substr(0, rest.find(' '));
      auto at     = branches.find(oid);
      // The group ends where the next line isn't a squash or fixup.
      bool group_goes_on = i + 1 < lines.size() && (lines[i + 1].rfind("squash ", 0) == 0 || lines[i + 1].rfind("fixup ", 0) == 0);
      if (at != branches.end() && !group_goes_on && lines[i].rfind("drop ", 0) != 0)
        for (const auto& ref : at->second) out += "update-ref " + ref + "\n";
    }
    plan = out;
  }
  const auto key = repo_key(repo);
  return start_action(tab, name, [name, base, plan, message_keys, messages, autostash, edit_contents, editor, key, keep_merges, update_refs](
                                   fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    boost::system::error_code ec;
    const bool on_host = fcgit::is_on_host(p.git_dir);
    // Here: a temporary folder; on a host: one in its Git directory, with the editor as a shell script.
    auto dir = on_host ? boost::filesystem::path(p.git_dir) / boost::filesystem::unique_path("fc-rewrite-%%%%-%%%%")
                       : boost::filesystem::temp_directory_path() / boost::filesystem::unique_path("fc-rewrite-%%%%-%%%%");
    if (!on_host) boost::filesystem::create_directories(dir / "messages", ec);
    auto put = [&](const boost::filesystem::path& file, const std::string& data) {
      if (on_host) return fcgit::write_file(file.native(), data);
      std::ofstream out(file.native(), std::ios::binary);
      out << data;
      return bool(out);
    };
    put(dir / (keep_merges ? "actions" : "todo"), plan);
    for (size_t i = 0; i < messages.size(); ++i) put(dir / "messages" / (message_keys[i] + ".msg"), messages[i]);
    if (on_host) put(dir / "messages" / ".keep", "");
    // What fc-git-editor does, for a host's shell.
    if (on_host) put(dir / "editor.sh", kHostEditorScript);
    auto host_dir = fcgit::split_host(dir.native()).path;
    // git runs its editors through a shell; the helper's path is quoted for it.
    auto quoted = on_host ? "sh " + fcgit::sh_quote(host_dir + "/editor.sh") : "'" + editor + "'";
    fcgit::GitCommand command;
    command.cwd    = p.work;
    command.read   = false;
    command.prompt = true;  // Re-signing rewritten commits may ask for a passphrase.
    command.args   = {"rebase", "-i"};
    if (autostash) command.args.push_back("--autostash");
    if (keep_merges) {
      // git builds the list, merges included; the helper changes actions in it.
      command.args.push_back("--rebase-merges");
      if (update_refs) command.args.push_back("--update-refs");
    }
    command.args.push_back(base);
    command.env = {{"GIT_SEQUENCE_EDITOR", quoted}, {"GIT_EDITOR", quoted}, {"FC_GIT_MESSAGES", host_dir + "/messages"}};
    command.env.push_back(keep_merges ? std::make_pair(std::string("FC_GIT_ACTIONS"), host_dir + "/actions") : std::make_pair(std::string("FC_GIT_TODO"), host_dir + "/todo"));
    auto result = fcgit::run_git(c, command, id, name, true);
    r.output    = result.out + result.err;
    const bool stopped = rebase_in_progress(p);
    if (stopped) {
      // Continue will need the messages still to come; the folder stays until the rebase ends.
      r.value = (dir / "messages").native();
      auto op = fcgit::read_operation(c, p, id);
      if (edit_contents && result.ok() && op.stop == "edit") {
        // Take the commit apart: its changes staged, the commit gone until Save Changes.
        fcgit::GitCommand soft;
        soft.cwd  = p.work;
        soft.read = false;
        soft.args = {"reset", "--soft", "HEAD~1"};
        fcgit::run_git(c, soft, id, name, true);
      }
      if (result.ok()) {
        r.message = op.stop == "edit" ? "Stopped to edit " + op.incoming.substr(0, 7) : op.stop == "break" ? "Paused" : name + " stopped";
        return r;
      }
    } else if (on_host) {
      std::string error;
      fcgit::remove_below(p.git_dir, {dir.filename().native()}, error);
    } else {
      boost::filesystem::remove_all(dir, ec);
    }
    if (!result.ok()) {
      r.ok      = false;
      r.kind    = fcgit::classify_error(result.exit_code, result.err, result.out);
      r.message = name + " stopped: " + first_line(result.err.empty() ? result.out : result.err);
      return r;
    }
    r.message = name + " done";
    return r;
  }, fcgit::RefreshAll, "normal", [key](fcgit::ActionResult& r) {
    // A stopped rebase keeps its messages for Continue (the value is the folder; the app doesn't need it).
    if (!r.value.empty() && r.value.find("fc-rewrite-") != std::string::npos) {
      pending_messages()[key] = r.value;
      r.value.clear();
    }
  });
}

namespace {
struct ReadEntry {
  GitReadInfo   info;
  GitStringList args;
  uint64_t      revision = 0;
  bool          pending  = false;
  bool          live     = false;  // Follows every change of the repository, not only its references.
};
// Live reads follow the status, the references and the configuration; finishing a read changes none of them, so it can't set
// itself off again.
uint64_t read_revision(fcgit::Repository& repo, bool live) {
  return live ? (repo.status().revision * 1000003ull + repo.refs().revision) * 1000033ull + repo.config().revision : repo.refs().revision;
}
std::string request_read(uint64_t tab, const GitStringList& args, bool live);
std::map<std::string, ReadEntry>& reads() {
  static std::map<std::string, ReadEntry> value;
  return value;
}
}  // namespace

namespace {
std::map<std::string, std::pair<GitBlobInfo, bool>>& blobs() {  // key -> (blob, pending)
  static std::map<std::string, std::pair<GitBlobInfo, bool>> value;
  return value;
}
}  // namespace

std::string git_request_blob(uint64_t tab, const std::string& object, bool reload) {
  auto* repo = repo_of(tab);
  if (!repo) return "";
  auto key   = std::to_string(tab) + "\x1f" + object;
  auto& slot = blobs()[key];
  if (slot.second || (slot.first.loaded && !reload)) return key;
  slot.second  = true;
  auto context = git()->context();
  auto paths   = repo->paths();
  auto id      = repo->id();
  repo->background<GitBlobInfo>(
    [context, paths, id, object] {
      GitBlobInfo info;
      // "worktree:path": the working tree's file, here or on the host.
      if (object.rfind("worktree:", 0) == 0) {
        auto data   = fcgit::read_file(paths.work + "/" + object.substr(9));
        info.loaded = true;
        info.ok     = data.has_value();
        if (data) info.data.assign(data->begin(), data->end());
        else info.error = "Can't read " + object.substr(9);
        return info;
      }
      fcgit::GitCommand command;
      command.cwd  = paths.work.empty() ? paths.git_dir : paths.work;
      command.args = {"cat-file", "blob", object};
      auto r       = fcgit::run_git(*context, command, id, "picture", false);
      info.loaded = true;
      info.ok     = r.ok();
      if (r.ok()) info.data.assign(r.out.begin(), r.out.end());
      else info.error = first_line(r.err);
      return info;
    },
    [key, tab](GitBlobInfo info) {
      auto& slot  = blobs()[key];
      slot.first  = std::move(info);
      slot.second = false;
      if (auto* repo = repo_of(tab)) repo->notify();
    });
  return key;
}

GitBlobInfo git_blob(uint64_t tab, const std::string& key) {
  (void)tab;
  auto at = blobs().find(key);
  return at == blobs().end() ? GitBlobInfo{} : at->second.first;
}

std::string git_request_read(uint64_t tab, const GitStringList& args) { return request_read(tab, args, false); }
std::string git_request_read_live(uint64_t tab, const GitStringList& args) { return request_read(tab, args, true); }

namespace {
std::string request_read(uint64_t tab, const GitStringList& args, bool live) {
  auto* repo = repo_of(tab);
  if (!repo) return "";
  std::string key = std::to_string(tab) + (live ? "\x1elive" : "");
  for (const auto& a : args) key += "\x1f" + a;
  auto& entry    = reads()[key];
  auto  revision = read_revision(*repo, live);
  entry.args     = args;
  entry.live     = live;
  if (entry.pending || (entry.info.loaded && entry.revision == revision)) return key;
  entry.pending  = true;
  auto context   = git()->context();
  auto paths     = repo->paths();
  auto id        = repo->id();
  repo->background<GitReadInfo>(
    [context, paths, id, args] {
      fcgit::GitCommand command;
      command.cwd  = paths.work.empty() ? paths.git_dir : paths.work;
      command.args = args;
      auto result  = fcgit::run_git(*context, command, id, "preview", false);
      GitReadInfo info;
      info.loaded = true;
      info.ok     = result.ok();
      info.out    = result.out;
      info.err    = result.err;
      return info;
    },
    [key, tab, revision](GitReadInfo info) {
      auto& entry    = reads()[key];
      entry.info     = std::move(info);
      entry.revision = revision;
      entry.pending  = false;
      if (auto* repo = repo_of(tab)) repo->notify();
    });
  return key;
}
}  // namespace

GitReadInfo git_read(uint64_t tab, const std::string& key) {
  auto at = reads().find(key);
  if (at == reads().end()) return {};
  // The references moved since: read again; meanwhile the old answer stands.
  if (auto* repo = repo_of(tab); repo && at->second.revision != read_revision(*repo, at->second.live) && !at->second.pending) {
    auto args = at->second.args;
    request_read(tab, args, at->second.live);
  }
  return reads()[key].info;
}

namespace {
struct Search {
  std::string                              query;
  fcgit::Query                             compiled;
  bool                                     active = false, own_scope = false;
  std::string                              error;
  int64_t                                  error_at = -1;
  fcgit::TermResults                       results;
  int                                      running = 0;
  uint64_t                                 generation = 0, revision = 0;
  std::shared_ptr<fcgit::CancelToken>      cancel;
  // The commits searched: the History list's when it covers every reference, else a log of our own.
  std::vector<fcgit::LogRecord>            scope;
  bool                                     scope_loading = false;
  uint64_t                                 scope_refs = 0;
  std::unordered_set<std::string>          shown, stashes;
  // The results: rows of the scope, in History order.
  std::vector<int64_t>                     rows;
  std::unordered_map<std::string, int64_t> index;
  uint64_t                                 rows_history = ~0ull;
};
std::map<uint64_t, Search>& searches() {
  static std::map<uint64_t, Search> value;
  return value;
}
// Slow terms (text:, regex:, lines:, signatures) for the session, by the term and the references' revision.
std::map<std::string, fcgit::TermResult>& slow_terms() {
  static std::map<std::string, fcgit::TermResult> value;
  return value;
}

bool history_covers_scope(fcgit::Repository& repo) {
  const auto& o = repo.history_options();
  return o.hidden.empty() && !o.first_parent && !o.current_only && repo.history().complete && !repo.history().truncated;
}

const fcgit::LogRecord* scope_commit(fcgit::Repository& repo, const Search& s, int64_t i) {
  if (s.own_scope) return i < int64_t(s.scope.size()) ? &s.scope[size_t(i)] : nullptr;
  const auto& h = repo.history().commits;
  return i < int64_t(h.size()) ? &h[size_t(i)].record : nullptr;
}
int64_t scope_size(fcgit::Repository& repo, const Search& s) { return s.own_scope ? int64_t(s.scope.size()) : int64_t(repo.history().commits.size()); }

void rebuild_rows(fcgit::Repository& repo, Search& s) {
  s.rows.clear();
  s.index.clear();
  if (!s.active) return;
  const auto n = scope_size(repo, s);
  for (int64_t i = 0; i < n; ++i) {
    const auto* c = scope_commit(repo, s, i);
    if (c && s.compiled.matches(*c, s.results)) {
      s.index[c->oid] = int64_t(s.rows.size());
      s.rows.push_back(i);
    }
  }
  s.rows_history = s.own_scope ? s.scope.size() : repo.history().revision;
  ++s.revision;
}

std::vector<std::string> scope_revisions(fcgit::Repository& repo, const Search& s, bool stash) {
  std::vector<std::string> out = {"--branches", "--remotes", "--tags"};
  if (!repo.refs().head_oid.empty()) out.push_back("HEAD");
  if (stash)
    for (const auto& st : repo.stashes().stashes) out.push_back(st.oid);
  (void)s;
  return out;
}

void start_terms(uint64_t tab, fcgit::Repository& repo, Search& s) {
  auto generation = s.generation;
  auto context    = git()->context();
  auto paths      = repo.paths();
  auto id         = repo.id();
  auto cancel     = s.cancel;
  auto refs_rev   = repo.refs().revision;
  for (const auto& term : s.compiled.git_terms()) {
    auto cache_key = term.key + "@" + std::to_string(refs_rev);
    if (term.slow) {
      auto at = slow_terms().find(cache_key);
      if (at != slow_terms().end()) {
        s.results[term.key] = at->second;
        continue;
      }
    }
    ++s.running;
    repo.background<fcgit::TermResult>(
      [context, paths, id, term, cancel] {
        fcgit::GitCommand command;
        command.cwd  = paths.work.empty() ? paths.git_dir : paths.work;
        command.args = term.args;
        auto r       = fcgit::run_git(*context, command, id, "search", false, cancel.get());
        if (!r.ok() && !r.cancelled && r.out.empty()) {
          fcgit::TermResult failed;
          failed.done = true;
          return failed;
        }
        return fcgit::parse_term(term, r.out);
      },
      [tab, generation, term, cache_key](fcgit::TermResult result) {
        auto at = searches().find(tab);
        if (at == searches().end() || at->second.generation != generation) return;
        auto& s = at->second;
        if (term.slow) slow_terms()[cache_key] = result;
        s.results[term.key] = std::move(result);
        --s.running;
        if (auto* repo = repo_of(tab)) {
          rebuild_rows(*repo, s);
          repo->notify();
        }
      });
  }
}
}  // namespace

void git_search(uint64_t tab, const std::string& query) {
  auto* repo = repo_of(tab);
  if (!repo) return;
  auto& s = searches()[tab];
  if (s.active && query == s.query && s.error.empty()) return;
  if (s.cancel) s.cancel->cancel();
  s.cancel = std::make_shared<fcgit::CancelToken>();
  ++s.generation;
  s.query = query;
  auto parsed = fcgit::parse_query(query);
  if (!parsed.root && parsed.ok()) {
    // An empty query: the graph comes back.
    s.active  = false;
    s.error.clear();
    s.error_at = -1;
    s.rows.clear();
    s.index.clear();
    s.running = 0;
    ++s.revision;
    repo->notify();
    return;
  }
  fcgit::SearchContext context;
  if (const auto* name = repo->config().find("user.name")) context.me_name = name->value;
  if (const auto* email = repo->config().find("user.email")) context.me_email = email->value;
  context.now          = int64_t(std::time(nullptr));
  context.local_offset = fcgit::local_offset_now();
  context.author_dates = repo->history_options().order == fcgit::HistoryOptions::Order::AuthorDate;
  const bool stash     = query.find("is:stash") != std::string::npos;
  context.scope        = scope_revisions(*repo, s, stash);
  s.shown.clear();
  for (const auto& c : repo->history().commits) s.shown.insert(c.record.oid);
  s.stashes.clear();
  for (const auto& st : repo->stashes().stashes) s.stashes.insert(st.oid);
  context.shown   = &s.shown;
  context.stashes = &s.stashes;
  fcgit::Query compiled;
  std::string  error;
  size_t       error_at = 0;
  if (!compiled.prepare(parsed, context, error, error_at)) {
    // The last good results stay; the field says where the query stops making sense.
    s.error    = error;
    s.error_at = int64_t(error_at);
    ++s.revision;
    repo->notify();
    return;
  }
  s.error.clear();
  s.error_at = -1;
  s.compiled = std::move(compiled);
  s.active   = true;
  s.results.clear();
  s.running  = 0;
  // The scope: the History list's commits when they cover every reference, else our own log of them.
  s.own_scope = stash || !history_covers_scope(*repo);
  if (s.own_scope && (s.scope_refs != repo->refs().revision || stash) && !s.scope_loading) {
    s.scope.clear();
    s.scope_loading = true;
    ++s.running;
    auto generation = s.generation;
    auto ctx        = git()->context();
    auto paths      = repo->paths();
    auto id         = repo->id();
    auto args       = std::vector<std::string>{"log", std::string("--format=tformat:") + fcgit::kLogFormat, "--date-order"};
    args.insert(args.end(), context.scope.begin(), context.scope.end());
    args.push_back("--");
    auto refs_rev = repo->refs().revision;
    repo->background<std::vector<fcgit::LogRecord>>(
      [ctx, paths, id, args] {
        fcgit::GitCommand command;
        command.cwd  = paths.work.empty() ? paths.git_dir : paths.work;
        command.args = args;
        return fcgit::parse_log(fcgit::run_git(*ctx, command, id, "search", false).out);
      },
      [tab, generation, refs_rev](std::vector<fcgit::LogRecord> commits) {
        auto at = searches().find(tab);
        if (at == searches().end()) return;
        auto& s         = at->second;
        s.scope         = std::move(commits);
        s.scope_loading = false;
        s.scope_refs    = refs_rev;
        if (s.generation == generation) --s.running;
        if (auto* repo = repo_of(tab)) {
          rebuild_rows(*repo, s);
          repo->notify();
        }
      });
  }
  start_terms(tab, *repo, s);
  rebuild_rows(*repo, s);
  repo->notify();
}

GitSearchInfo git_search_state(uint64_t tab) {
  GitSearchInfo out;
  auto*         repo = repo_of(tab);
  auto          at   = searches().find(tab);
  if (!repo || at == searches().end()) return out;
  auto& s = at->second;
  // The History list grew since: the new commits are tested too.
  if (s.active && !s.own_scope && s.rows_history != repo->history().revision) rebuild_rows(*repo, s);
  out.active     = s.active;
  out.running    = s.running > 0;
  out.file_terms = s.compiled.has_file_terms();
  out.query      = s.query;
  out.error      = s.error;
  out.error_at   = s.error_at;
  out.count      = int64_t(s.rows.size());
  out.revision   = s.revision;
  return out;
}

GitHistoryRows git_search_rows(uint64_t tab, int64_t from, int64_t count) {
  GitHistoryRows out;
  auto*          repo = repo_of(tab);
  auto           at   = searches().find(tab);
  if (!repo || at == searches().end() || !at->second.active) return out;
  auto&       s    = at->second;
  const auto& head = repo->refs().head_oid;
  auto        end  = std::min<int64_t>(int64_t(s.rows.size()), from + count);
  for (int64_t i = std::max<int64_t>(0, from); i < end; ++i) {
    const auto* c = scope_commit(*repo, s, s.rows[size_t(i)]);
    if (!c) continue;
    GitHistoryRow row;
    row.index       = i;
    row.oid         = c->oid;
    row.subject     = c->subject;
    row.author      = c->author;
    row.email       = c->author_email;
    row.committer   = c->committer;
    row.author_time = c->author_time;
    row.commit_time = c->commit_time;
    row.parents     = int(c->parents.size());
    row.parent_oids = c->parents;
    if (auto* labels = labels_for(*repo, row.oid)) row.refs = *labels;
    row.head = row.oid == head;
    out.push_back(std::move(row));
  }
  return out;
}

int64_t git_search_index(uint64_t tab, const std::string& oid) {
  auto at = searches().find(tab);
  if (at == searches().end() || !at->second.active) return -1;
  auto i = at->second.index.find(oid);
  if (i != at->second.index.end()) return i->second;
  if (oid.size() >= 4 && oid.size() < 40)
    for (const auto& [full, row] : at->second.index)
      if (full.compare(0, oid.size(), oid) == 0) return row;
  return -1;
}

GitStringList git_search_people(uint64_t tab, const std::string& prefix, bool committers) {
  GitStringList out;
  auto*         repo = repo_of(tab);
  if (!repo) return out;
  std::unordered_map<std::string, int> seen;
  const bool ic = fcgit::smart_case_insensitive(prefix);
  for (const auto& c : repo->history().commits) {
    const auto& name  = committers ? c.record.committer : c.record.author;
    const auto& email = committers ? c.record.committer_email : c.record.author_email;
    if (fcgit::contains_text(name, prefix, ic) || fcgit::contains_text(email, prefix, ic)) ++seen[name];
  }
  std::vector<std::pair<std::string, int>> sorted(seen.begin(), seen.end());
  std::sort(sorted.begin(), sorted.end(), [](const auto& a, const auto& b) { return a.second != b.second ? a.second > b.second : a.first < b.first; });
  for (size_t i = 0; i < sorted.size() && i < 20; ++i) out.push_back(sorted[i].first);
  return out;
}

GitStringList git_search_paths(uint64_t tab, const std::string& oid) {
  auto at = searches().find(tab);
  if (at == searches().end() || !at->second.active) return {};
  return at->second.compiled.matched_paths(oid, at->second.results);
}

namespace {
struct BlameEntry {
  GitBlameInfo                        info;
  std::map<std::string, int>          commit_index;
  std::shared_ptr<fcgit::CancelToken> cancel;
  uint64_t                            generation = 0;
};
std::map<std::string, BlameEntry>& blames() {
  static std::map<std::string, BlameEntry> value;
  return value;
}

// What a worker hands the main thread: the text, then batches of runs and the commits they name.
struct BlameBatch {
  bool                                     text = false, done = false, failed = false, binary = false;
  std::string                              error;
  std::vector<std::string>                 lines;
  std::vector<fcgit::BlameGroup>           groups;
  std::map<std::string, fcgit::BlameCommit> commits;
};

void apply_blame(uint64_t tab, const std::string& key, uint64_t generation, BlameBatch batch) {
  auto at = blames().find(key);
  if (at == blames().end() || at->second.generation != generation) return;
  auto& e = at->second;
  if (batch.text) {
    e.info.lines  = std::move(batch.lines);
    e.info.loaded = true;
  }
  e.info.binary |= batch.binary;
  if (batch.failed) {
    e.info.failed = true;
    e.info.error  = batch.error;
  }
  for (const auto& [oid, c] : batch.commits) {
    auto found = e.commit_index.find(oid);
    if (found == e.commit_index.end()) {
      found = e.commit_index.emplace(oid, int(e.info.commits.size())).first;
      e.info.commits.push_back({});
    }
    auto& out       = e.info.commits[size_t(found->second)];
    out.oid         = c.oid;
    out.author      = c.author;
    out.email       = c.author_email;
    out.summary     = c.summary;
    out.time        = c.author_time;
    out.uncommitted = c.uncommitted;
  }
  for (const auto& g : batch.groups) {
    GitBlameRun run;
    run.start         = g.result_line;
    run.count         = g.count;
    run.source_line   = g.source_line;
    run.commit        = e.commit_index.count(g.oid) ? e.commit_index[g.oid] : -1;
    run.filename      = g.filename;
    run.previous_oid  = g.previous_oid;
    run.previous_path = g.previous_path;
    e.info.runs.push_back(std::move(run));
  }
  if (!batch.groups.empty())
    std::sort(e.info.runs.begin(), e.info.runs.end(), [](const GitBlameRun& a, const GitBlameRun& b) { return a.start < b.start; });
  if (batch.done) e.info.done = true;
  ++e.info.version;
  if (auto* repo = repo_of(tab)) repo->notify();
}
}  // namespace

std::string git_request_blame(uint64_t tab, const std::string& path, const std::string& rev, bool ignore_whitespace, bool follow_moves,
                              bool skip_listed, bool reload) {
  auto* repo = repo_of(tab);
  if (!repo) return "";
  auto key = std::to_string(tab) + "\x1f" + path + "\x1f" + rev + "\x1f" + (ignore_whitespace ? "w" : "") + (follow_moves ? "m" : "") +
             (skip_listed ? "s" : "");
  auto existing = blames().find(key);
  if (existing != blames().end() && !reload) return key;
  if (existing != blames().end() && existing->second.cancel) existing->second.cancel->cancel();
  auto& e      = blames()[key];
  auto  generation = e.generation + 1;
  e            = BlameEntry{};
  e.generation = generation;
  e.info.path  = path;
  e.info.rev   = rev;
  e.cancel     = std::make_shared<fcgit::CancelToken>();
  auto context = git()->context();
  auto paths   = repo->paths();
  auto id      = repo->id();
  auto cancel  = e.cancel;
  std::vector<std::string> args = {"blame", "--incremental"};
  if (ignore_whitespace) args.push_back("-w");
  if (follow_moves) {
    args.push_back("-M");
    args.push_back("-C");
  }
  if (!skip_listed) args.push_back("--ignore-revs-file=");
  if (!rev.empty()) args.push_back(rev);
  args.push_back("--");
  args.push_back(path);
  repo->background<int>(
    [context, paths, id, cancel, args, path, rev, key, tab, generation] {
      auto post = [&](BlameBatch batch) {
        auto shared = std::make_shared<BlameBatch>(std::move(batch));
        context->post([tab, key, generation, shared] { apply_blame(tab, key, generation, std::move(*shared)); });
      };
      // The text first, so that it shows at once.
      BlameBatch text;
      text.text = true;
      std::string content;
      if (rev.empty()) {
        auto file = fcgit::read_file(paths.work + "/" + path);
        if (!file) {
          text.failed = true;
          text.error  = "Can't read " + path;
          post(std::move(text));
          return 0;
        }
        content = std::move(*file);
      } else {
        fcgit::GitCommand show;
        show.cwd  = paths.work.empty() ? paths.git_dir : paths.work;
        show.args = {"cat-file", "blob", rev + ":" + path};
        auto r    = fcgit::run_git(*context, show, id, "blame", false, cancel.get());
        if (!r.ok()) {
          text.failed = true;
          text.error  = path + " isn't in " + rev.substr(0, 12);
          post(std::move(text));
          return 0;
        }
        content = std::move(r.out);
      }
      if (content.substr(0, 8000).find('\0') != std::string::npos) {
        // Blame of a binary file is refused in words.
        text.binary = true;
        text.failed = true;
        text.error  = path + " is a binary file; blame shows lines of text";
        post(std::move(text));
        return 0;
      }
      size_t start = 0;
      while (start < content.size()) {
        auto end = content.find('\n', start);
        text.lines.push_back(content.substr(start, end == std::string::npos ? std::string::npos : end - start));
        start = end == std::string::npos ? content.size() : end + 1;
      }
      post(std::move(text));
      // Then the margin, most recent commits first, in batches.
      fcgit::BlameParser parser;
      std::set<std::string> sent;
      auto last = std::chrono::steady_clock::now();
      auto flush = [&](bool done) {
        BlameBatch batch;
        batch.groups = parser.take_groups();
        for (const auto& g : batch.groups)
          if (!sent.count(g.oid) || done) {
            sent.insert(g.oid);
            batch.commits[g.oid] = parser.commits().at(g.oid);
          }
        batch.done = done;
        if (!batch.groups.empty() || done) post(std::move(batch));
        last = std::chrono::steady_clock::now();
      };
      fcgit::GitCommand command;
      command.cwd  = paths.work.empty() ? paths.git_dir : paths.work;
      command.args = args;
      auto r = fcgit::run_git(*context, command, id, "blame", false, cancel.get(), [&](std::string_view chunk, bool error) {
        if (error) return;
        parser.feed(chunk);
        if (std::chrono::steady_clock::now() - last > std::chrono::milliseconds(120)) flush(false);
      });
      flush(true);
      if (!r.ok() && !r.cancelled) {
        BlameBatch failed;
        failed.failed = true;
        failed.error  = first_line(r.err);
        post(std::move(failed));
      }
      return 0;
    },
    [](int) {});
  return key;
}

GitBlameInfo git_blame(uint64_t tab, const std::string& key) {
  (void)tab;
  auto at = blames().find(key);
  return at == blames().end() ? GitBlameInfo{} : at->second.info;
}

uint64_t git_blame_version(uint64_t tab, const std::string& key) {
  (void)tab;
  auto at = blames().find(key);
  return at == blames().end() ? 0 : at->second.info.version;
}

void git_cancel_blame(uint64_t tab, const std::string& key) {
  (void)tab;
  auto at = blames().find(key);
  if (at != blames().end() && at->second.cancel) at->second.cancel->cancel();
}

GitStringList git_remotes(uint64_t tab) {
  GitStringList out;
  auto*         repo = repo_of(tab);
  if (!repo) return out;
  for (const auto& entry : repo->config().entries) {
    const auto& key = entry.key;
    if (key.rfind("remote.", 0) != 0 || key.size() < 12 || key.compare(key.size() - 4, 4, ".url") != 0) continue;
    auto name = key.substr(7, key.size() - 11);
    if (std::find(out.begin(), out.end(), name) == out.end()) out.push_back(name);
  }
  return out;
}

uint64_t git_set_config(uint64_t tab, const std::string& key, const std::string& value, bool global) {
  return start_action(tab, "Set " + key, [key, value, global](fcgit::GitContext& c, const fcgit::RepoPaths& p, uint64_t id) {
    fcgit::ActionResult r;
    std::vector<std::string> args = {"config"};
    if (global) args.push_back("--global");
    args.push_back(key);
    args.push_back(value);
    if (step(c, id, p, args, "Set " + key, r)) r.message = key + " is now " + value + (global ? " for all repositories" : "");
    return r;
  }, fcgit::RefreshConfig);
}

std::string git_head_message(uint64_t tab) {
  auto* repo = repo_of(tab);
  if (!repo || repo->refs().head_oid.empty()) return {};
  // Read synchronously on purpose only from the cache: the commit page requests it.
  const auto* commit = repo->commit(repo->refs().head_oid, 0);
  if (!commit) {
    repo->request_commit(repo->refs().head_oid, 0);
    return {};
  }
  return commit->message;
}

}  // namespace fce
