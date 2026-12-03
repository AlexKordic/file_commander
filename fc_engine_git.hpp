#pragma once

// The Git view's part of the facade (doc/dev/git_spec.md, section 20.2).
// Included by fc_engine.hpp; the same rules hold: value types only, every
// function on the main thread, changes announced by Changes::git_revision.

#include <cstdint>
#include <string>
#include <vector>

namespace fce {

using GitStringList = std::vector<std::string>;

struct GitProgramInfo {
  bool        ready = false;   // The search for git has finished.
  bool        usable = false;
  std::string path, version, error, searched;
};
GitProgramInfo git_program();
// Settings › Git: the program ("" finds it), extra environment ("NAME=VALUE"), the askpass and editor helpers.
void git_configure(const std::string& binary, const GitStringList& environment, const std::string& askpass, const std::string& editor);

// Repository tabs (spec 4.2). State: 0 opening, 1 ready, 2 failed.
struct GitTabInfo {
  uint64_t    id = 0;
  std::string title, path, alias;
  int         state = 0;
  std::string error, error_kind, owner;
  bool        changes = false;  // The working tree has uncommitted changes (the tab's dot).
  std::string branch;
};
using GitTabList = std::vector<GitTabInfo>;
GitTabList git_tabs();
uint64_t   git_active_tab();
// Opens the repository containing `folder` (or activates its tab); returns the tab.
uint64_t git_open(const std::string& folder, bool activate);
// The tab of the repository containing `folder`, if open; 0 otherwise. Never starts git.
uint64_t git_tab_for(const std::string& folder);
void     git_activate(uint64_t tab);
void     git_close(uint64_t tab);
void     git_move_tab(uint64_t tab, int to);
void     git_rename_tab(uint64_t tab, const std::string& alias);
uint64_t git_reopen_closed();
void     git_trust(uint64_t tab);
void     git_refresh(uint64_t tab);

struct GitRecentInfo {
  std::string path, name;
  double      opened = 0;
  bool        exists = true;
};
using GitRecentList = std::vector<GitRecentInfo>;
GitRecentList git_recent();
void          git_forget_recent(const std::string& path);

// One repository (spec 3.1, 5.1).
struct GitRepoInfo {
  bool        present = false;
  uint64_t    id = 0, revision = 0;
  std::string name, path, git_dir;
  bool        bare = false, shallow = false, detached = false, unborn = false;
  std::string branch, head_oid, upstream;
  int         ahead = 0, behind = 0, stashes = 0;
  bool        has_upstream = false, upstream_gone = false;
  std::string operation;  // "", merge, rebase, cherry-pick, revert, am, bisect
  int         operation_step = 0, operation_total = 0;
  std::string operation_head, operation_onto, operation_message;
  std::string operation_incoming, operation_stop;       // The commit being applied; where a rebase stopped (pick, edit, break…).
  GitStringList operation_done, operation_todo;         // A rebase's steps, as git wrote them.
  int         staged = 0, unstaged = 0, untracked = 0, conflicted = 0;
  bool        loaded = false, refreshing = false, busy = false;
  double      status_ms = 0;
  std::string status_error;
};
GitRepoInfo git_repo(uint64_t tab);

// The command log (spec 18.2), newest first.
struct GitLogInfo {
  uint64_t    id = 0;
  std::string command, folder, purpose, output, errors, error_kind;
  bool        changing = false, running = false, cancelled = false;
  double      started = 0, ms = 0;
  int         exit_code = -1;
};
using GitLogList = std::vector<GitLogInfo>;
GitLogList git_log(uint64_t tab, bool reads);
uint64_t   git_log_revision();

// --- References (spec 9.1). kind: branch, remote, tag.
struct GitRefInfo {
  std::string full, name, kind, remote, oid, target, upstream, worktree, subject;
  int         ahead = 0, behind = 0;
  bool        current = false, gone = false, annotated = false, hidden = false;
  int64_t     date = 0;
};
using GitRefList = std::vector<GitRefInfo>;
GitRefList git_refs(uint64_t tab);

struct GitStashInfo {
  std::string name, oid, subject;
  int64_t     time = 0;
};
using GitStashList = std::vector<GitStashInfo>;
GitStashList git_stashes(uint64_t tab);

// --- History (spec 5). Segment kinds: 0 through, 1 into the commit, 2 out of it.
struct GitGraphSegment {
  int from = 0, to = 0, color = 0, kind = 0;
};
using GitGraphSegments = std::vector<GitGraphSegment>;
struct GitHistoryRow {
  int64_t          index = 0;
  std::string      oid, subject, author, email, committer;
  int64_t          author_time = 0, commit_time = 0;
  int              parents = 0;
  int              lane = 0, color = 0, width = 1;
  GitGraphSegments segments;
  GitStringList    refs;  // "kind:name" with kind head, branch, remote, tag; the current branch first.
  GitStringList    parent_oids;
  bool             head = false;
  bool             folded = false;  // A merge whose side branch is folded away.
};
using GitHistoryRows = std::vector<GitHistoryRow>;
struct GitHistoryState {
  int64_t     count = 0;
  bool        loading = false, complete = false, truncated = false;
  std::string error;
  uint64_t    revision = 0, generation = 0;  // A new generation is a new list; within one, rows only get added.
};
GitHistoryState git_history_state(uint64_t tab);
GitHistoryRows  git_history_rows(uint64_t tab, int64_t from, int64_t count);
int64_t         git_history_index(uint64_t tab, const std::string& oid);  // -1 when not loaded.
// order: 0 commit date, 1 author date, 2 topological.
void            git_set_history_options(uint64_t tab, int order, int64_t limit, bool first_parent, bool current_only, const GitStringList& hidden);
// Folded merges (spec 5.3): on, with the merges unfolded by hand.
void            git_set_history_folding(uint64_t tab, bool fold, const GitStringList& unfolded);

// --- A commit (spec 6).
struct GitFileChange {
  std::string path, orig_path, status;  // A M D R C T U X
  int64_t     added = 0, removed = 0;
  bool        binary = false, submodule = false, mode_changed = false;
  int         score = 0;
  uint32_t    old_mode = 0, new_mode = 0;
};
using GitFileChanges = std::vector<GitFileChange>;
struct GitCommitInfo {
  bool           loaded = false, failed = false;
  std::string    error;
  std::string    oid, tree;
  GitStringList  parents;
  std::string    author, author_email, committer, committer_email;
  int64_t        author_time = 0, commit_time = 0;
  std::string    signature, signer, key;  // signature: good, bad, untrusted, expired, revoked, unknown_key, cannot_check, none
  std::string    message;
  GitFileChanges files;
  int            against_parent = 0;
};
void          git_request_commit(uint64_t tab, const std::string& oid, int against_parent);
GitCommitInfo git_commit(uint64_t tab, const std::string& oid, int against_parent);

// --- The diff of one file (spec 8). kind: 0 commit, 1 unstaged, 2 staged, 3 untracked, 4 compare.
struct GitDiffQuery {
  int         kind = 1;
  std::string commit, base, path, old_path, algorithm;
  int         context = 3;
  bool        ignore_whitespace = false, force = false;
};
// Line kinds: 0 context, 1 added, 2 removed, 3 no newline marker, 4 hunk header.
struct GitDiffLine {
  int         kind = 0, old_line = 0, new_line = 0, hunk = -1;
  std::string text;
  int         pair = -1;  // The row of its partner: a removed line's added line and back (spec 8.1); -1 for none.
  uint32_t    run_start = 0;  // Its runs in GitDiffInfo::runs: mark_count change marks sorted by start, then syntax_count syntax runs.
  uint16_t    mark_count = 0, syntax_count = 0;
  uint8_t     flags = 0;
};
using GitDiffLines = std::vector<GitDiffLine>;
// A range of a line's text in bytes. A change mark has kind 0 and flags 1 (only whitespace changed) and 2 (unimportant).
struct GitDiffRun {
  uint32_t start = 0, length = 0;
  uint8_t  kind = 0, flags = 0;
};
using GitDiffRuns = std::vector<GitDiffRun>;
struct GitDiffInfo {
  bool          loaded = false, failed = false, binary = false, too_large = false, new_file = false, deleted = false;
  std::string   error, note, path, old_path, text;
  int64_t       added = 0, removed = 0;
  int           hunks = 0;
  uint64_t      version = 0;  // Goes up whenever the document is read again.
  GitDiffLines  lines;
  GitDiffRuns   runs;
  std::string   language;  // Of the syntax runs: the new side's language, empty without colors.
  bool          unimportant_only = false;  // Every changed line is unimportant under the diff rules (spec 8.3).
};
uint64_t    git_diff_version(uint64_t tab, const std::string& key);  // 0 while not loaded; cheap.
std::string git_request_diff(uint64_t tab, const GitDiffQuery& query);  // The document's key.
GitDiffInfo git_diff(uint64_t tab, const std::string& key);
void        git_set_diff_limits(int64_t lines, int64_t bytes);
// One rule set of Settings › Git › Diff Rules (spec 8.3): the first whose masks match a file applies; one without masks
// matches every file.
struct GitDiffRuleSet {
  std::string              name;
  std::vector<std::string> masks;
  bool                     leading = false, trailing = false, amount = false, all_space = false;
  bool                     blank_lines = false, line_ends = false, comments = false, letter_case = false;
  std::vector<std::string> text_patterns, line_patterns;
};
using GitDiffRuleSets = std::vector<GitDiffRuleSet>;
// What every diff document carries beside git's lines (Settings › Git): changes inside lines, syntax colors, the diff rules.
// Documents made with other settings are made again, the old one shown meanwhile.
struct GitDiffDetailOptions {
  bool            marks = true, syntax = true;
  GitDiffRuleSets rules;
};
// A pattern of a rule set: whether it compiled (the message and where), and whether it was switched off since because it made
// matching give up.
struct GitPatternState {
  int         set = 0, index = 0;
  bool        line = false;  // A "lines matching" pattern, else "text matching".
  bool        ok = true, off = false;
  std::string message;
  int         position = -1;
};
using GitPatternStates = std::vector<GitPatternState>;
GitPatternStates git_set_diff_detail(const GitDiffDetailOptions& options);
GitPatternStates git_diff_rule_state();
// A pattern tried on a sample line, for Settings: whether it compiles, and what it matches (runs of the sample, in bytes).
struct GitPatternCheck {
  bool        ok = true;
  std::string message;
  int         position = -1;
  GitDiffRuns matches;
};
GitPatternCheck git_check_diff_pattern(const std::string& pattern, const std::string& sample);
// The language the diffs color a file in, by its name ("" for none).
std::string git_language_for(const std::string& path);

// --- The working tree (spec 7). group: 0 conflicts, 1 working directory, 2 untracked, 3 staged.
struct GitChangeInfo {
  std::string path, orig_path, status, conflict;
  int         group = 1;
  int64_t     added = 0, removed = 0;
  bool        binary = false, submodule = false, mode_changed = false, intent_to_add = false, folder = false;
};
using GitChangeList = std::vector<GitChangeInfo>;
GitChangeList git_changes(uint64_t tab);

// --- Changing the working tree and the index (spec 7). Each returns an action id; the
// result comes back through git_take_results once git has finished.
struct GitActionResult {
  uint64_t    id = 0, tab = 0;
  std::string name;
  bool        ok = true;
  std::string error_kind, message, output, value;
};
using GitActionResultList = std::vector<GitActionResult>;
GitActionResultList git_take_results();

// --- Undo and redo (spec 12.6): the actions done here, oldest first; `undone` ones can be redone.
struct GitUndoInfo {
  uint64_t    id = 0;
  std::string name, kind;  // kind "remote" can't be undone.
  double      time = 0;
  bool        undone = false;
};
using GitUndoList = std::vector<GitUndoInfo>;
GitUndoList git_undo_list(uint64_t tab);
// Undoes the newest action in effect, or every one back to `back_to` (an id; 0 for one). The result's value is the
// message of an undone commit. 0 when there is nothing to undo.
uint64_t git_undo(uint64_t tab, uint64_t back_to = 0);
uint64_t git_redo(uint64_t tab, uint64_t up_to = 0);
void     git_set_undo_limits(int days, int entries);

uint64_t git_stage(uint64_t tab, const GitStringList& paths);
uint64_t git_unstage(uint64_t tab, const GitStringList& paths);
uint64_t git_discard(uint64_t tab, const GitStringList& paths);          // Takes a snapshot first.
uint64_t git_delete_untracked(uint64_t tab, const GitStringList& paths); // Takes a snapshot first.
uint64_t git_stage_all(uint64_t tab, bool tracked_only);
uint64_t git_unstage_all(uint64_t tab);
// Lines of a diff document by their index in GitDiffInfo::lines (hunk header rows choose their hunk).
// mode: 0 stage, 1 unstage, 2 discard.
using GitLineList = std::vector<int64_t>;
// mode 0 stage, 1 unstage, 2 discard (working tree), 3 apply a commit's change to the working tree, 4 revert it there.
uint64_t git_apply_lines(uint64_t tab, const std::string& diff_key, const GitLineList& lines, int mode);

struct GitCommitOptions {
  std::string message, author, date;
  bool        amend = false, no_verify = false, signoff = false, allow_empty = false, all = false;
  int         sign = 0;  // 0 as configured, 1 sign, 2 don't sign.
};
uint64_t git_commit_changes(uint64_t tab, const GitCommitOptions& options);
// Edit Staged Version (spec 7.4): the text becomes the file's staged contents; the working tree is left alone.
uint64_t git_write_staged(uint64_t tab, const std::string& path, const std::string& text);

// The repository's git configuration (spec 21).
std::string git_config_get(uint64_t tab, const std::string& key);
struct GitIdentity {
  std::string name, email, origin;  // origin: the file the values come from.
  bool        signs = false;        // The next commit will be signed (commit.gpgSign).
  std::string comment_char = "#", cleanup, template_text;
};
GitIdentity git_identity(uint64_t tab);

// The last commit's message, for Amend.
std::string git_head_message(uint64_t tab);
// --- Branches, remotes, tags, sync (spec 9, 10). The app's sheets build the commands and show them first.
struct GitStep {
  GitStringList args;
  bool          prompt = false;         // May ask for credentials (network commands, signing).
  bool          allow_failure = false;  // The action goes on when this step fails.
  std::string   input;
};
using GitStepList = std::vector<GitStep>;
// refresh: 0 everything, else the engine's refresh flags.
uint64_t git_run(uint64_t tab, const std::string& name, const GitStepList& steps, int refresh);
// The command running for a tab: its action and git's last progress line.
struct GitRunning {
  bool        present = false;
  std::string name, progress, command;
  double      started = 0;
};
GitRunning git_running(uint64_t tab);
void       git_cancel(uint64_t tab);
// Runs without a repository tab (clone, create): `folder` is where it runs. The result opens `open` in a tab on success.
uint64_t git_run_in(const std::string& folder, const std::string& name, const GitStepList& steps, const std::string& open);

// --- Conflicts and rewriting history (spec 12, 13).
struct GitConflictBlock {
  bool        conflict = false;
  std::string text, ours, base, theirs;
  std::string side;  // A change that merged by itself: "ours", "theirs" or "both"; empty for unchanged text.
};
using GitConflictBlocks = std::vector<GitConflictBlock>;
struct GitConflictInfo {
  bool              loaded = false, failed = false, binary = false;
  std::string       error, path;
  GitConflictBlocks blocks;
  bool              edited = false;  // The file was edited since the conflict arose; file_blocks are read from its markers.
  GitConflictBlocks file_blocks;
};
void            git_request_conflict(uint64_t tab, const std::string& path);
// fc git mergetool: the conflict of three files; read with git_conflict(tab, merged).
void            git_request_conflict_files(uint64_t tab, const std::string& base, const std::string& ours, const std::string& theirs,
                                           const std::string& merged);
GitConflictInfo git_conflict(uint64_t tab, const std::string& path);  // Not loaded until it arrives.
// Writes the merged text to the working tree and, with `stage`, marks the file resolved.
uint64_t git_save_resolution(uint64_t tab, const std::string& path, const std::string& text, bool stage);
// The tree at a commit (spec 15.3): a file or folder as of `rev` written to `destination` (a folder goes there whole).
uint64_t git_save_version(uint64_t tab, const std::string& rev, const std::string& path, const std::string& destination);
// Restore This Version to the Working Tree: a snapshot of the files first, then the version over them.
uint64_t git_restore_version(uint64_t tab, const std::string& rev, const std::string& path);
// reset --soft, --mixed, --keep or --hard (mode 0..3); hard keeps a snapshot of the changed files first.
uint64_t git_reset(uint64_t tab, const std::string& commit, int mode);
// An interactive rebase from `base` (a commit, or "--root") with a prepared to-do list. `message_keys` and `messages`
// pair a commit with the message git will ask for at it: a reworded commit, or the last commit of a squash. When it
// stops (an edit, a pause, a conflict), Continue gets the messages still to come. With `edit_contents` the commit it
// stops at for editing is taken apart: its changes staged, so that Save Changes recommits them. With `update_refs`
// other branches pointing into the range move along.
// With `keep_merges` git builds the list itself (--rebase-merges) and `todo` holds changes to it instead: lines of
// "<hash> <action> [break]" for the commits whose "pick" becomes another action.
uint64_t git_rewrite(uint64_t tab, const std::string& name, const std::string& base, const std::string& todo, const GitStringList& message_keys,
                     const GitStringList& messages, bool autostash, bool edit_contents, bool update_refs, bool keep_merges = false);

// A file's bytes as of a revision ("rev:path", ":path" for the staged version, "worktree:path" for the working tree, here or on
// an SSH host), binary-safe (spec 8.5).
struct GitBlobInfo {
  bool                 loaded = false, ok = false;
  std::string          error;
  std::vector<uint8_t> data;
};
std::string git_request_blob(uint64_t tab, const std::string& object, bool reload);  // The key.
GitBlobInfo git_blob(uint64_t tab, const std::string& key);

// A read-only git command run in the background, for previews in sheets; cached until the references change.
struct GitReadInfo {
  bool        loaded = false, ok = false;
  std::string out, err;
};
std::string git_request_read(uint64_t tab, const GitStringList& args);  // The key.
// The same, read again whenever anything in the repository changes (the working tree included).
std::string git_request_read_live(uint64_t tab, const GitStringList& args);
GitReadInfo git_read(uint64_t tab, const std::string& key);

// --- Search (spec 14): the History list narrowed by a query in our language.
struct GitSearchInfo {
  bool        active = false;   // A query is in force (the list shows its results).
  bool        running = false;  // Terms that need git are still running.
  bool        file_terms = false;  // path:, file:, text: or regex: are in it: commit pages show only the files that matched.
  std::string query, error;     // error: why the query can't run; the last good results stay.
  int64_t     error_at = -1;
  int64_t     count = 0;
  uint64_t    revision = 0;     // Goes up whenever the results change.
};
// Runs a query ("" ends the search). Terms needing git are started right away; the app debounces typing.
void              git_search(uint64_t tab, const std::string& query);
GitSearchInfo     git_search_state(uint64_t tab);
GitHistoryRows    git_search_rows(uint64_t tab, int64_t from, int64_t count);  // In History order, without the graph.
int64_t           git_search_index(uint64_t tab, const std::string& oid);       // -1 when not among the results.
GitStringList     git_search_paths(uint64_t tab, const std::string& oid);       // The files the file terms matched in it.
// Completion for author: and committer: (names and emails seen in the loaded history, most frequent first).
GitStringList     git_search_people(uint64_t tab, const std::string& prefix, bool committers);

// --- Blame (spec 15.2): which commit last changed each line, filled in as git reports it.
struct GitBlameCommit {
  std::string oid, author, email, summary;
  int64_t     time = 0;
  bool        uncommitted = false;
};
struct GitBlameRun {
  int64_t     start = 0, count = 0;  // Lines of the text, 0-based.
  int         commit = -1;           // In `commits`.
  int64_t     source_line = 0;       // Where the run starts in that commit's version.
  std::string filename, previous_oid, previous_path;
};
using GitBlameCommits = std::vector<GitBlameCommit>;
using GitBlameRuns    = std::vector<GitBlameRun>;
struct GitBlameInfo {
  bool            loaded = false, done = false, failed = false, binary = false;
  std::string     error, path, rev;
  GitStringList   lines;  // The text as of `rev` (the working tree when empty).
  GitBlameRuns    runs;   // In line order.
  GitBlameCommits commits;
  uint64_t        version = 0;  // Goes up with every batch.
};
// `rev` empty: the working tree. `reload` reads it again (after the file changed).
std::string  git_request_blame(uint64_t tab, const std::string& path, const std::string& rev, bool ignore_whitespace, bool follow_moves,
                               bool skip_listed, bool reload);
GitBlameInfo git_blame(uint64_t tab, const std::string& key);
uint64_t     git_blame_version(uint64_t tab, const std::string& key);
void         git_cancel_blame(uint64_t tab, const std::string& key);

// The remotes configured for the repository (remote.<name>.url).
GitStringList git_remotes(uint64_t tab);

// Sets a configuration value in the repository, or for the user (global).
uint64_t git_set_config(uint64_t tab, const std::string& key, const std::string& value, bool global);

}  // namespace fce
