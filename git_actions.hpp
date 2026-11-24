#pragma once

// Changing the index, the working tree and history (spec 7, 11): the patch
// that stages chosen lines, snapshots that keep what a discard throws away,
// and the steps of each action.

#include "git_parse.hpp"

#include <cstdint>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

namespace fcgit {

// Which way a partial patch goes.
enum class PatchMode {
  Stage,    // Applied to the index from an unstaged diff.
  Unstage,  // Applied in reverse to the index from a staged diff.
  Discard,  // Applied in reverse to the working tree from an unstaged diff.
};

// A patch with only the chosen changed lines of `file`. `chosen` holds indexes into the
// lines of all hunks in order (hunk by hunk, line by line); an empty set means every line.
// Returns an empty string when nothing chosen is a change.
std::string partial_patch(const DiffFile& file, const std::set<int>& chosen, PatchMode mode);

// The chosen line indexes of one whole hunk.
std::set<int> hunk_lines(const DiffFile& file, int hunk);

struct GitContext;
struct RepoPaths;

// Where a repository's branches, tags, HEAD and stashes are: what undo restores (spec 12.6).
struct RefState {
  std::map<std::string, std::string>               refs;  // refs/heads/*, refs/tags/* to their object.
  std::map<std::string, std::pair<std::string, std::string>> upstreams;  // Branch to branch.<name>.remote and .merge.
  std::string                                      head_ref, head_oid;  // head_ref is empty when detached.
  std::vector<std::pair<std::string, std::string>> stashes;  // Newest first: commit and message.
  bool operator==(const RefState&) const = default;
};
RefState read_state(GitContext& context, const RepoPaths& paths, uint64_t repo);

// What an action did, for the status strip and the error lines (spec 18.1).
struct ActionResult {
  bool                     ok = true;
  ErrorKind                kind = ErrorKind::None;
  std::string              message;  // One line, in words.
  std::string              output;   // What git printed.
  std::string              value;    // An action's product, such as a snapshot or a new commit.
  std::vector<std::string> snapshot_paths;  // The files a snapshot in `value` holds, for undo.
  std::optional<RefState>  before, after;   // Filled in by the undo recorder.
  std::string              undo_kind;       // Set by an action that knows better than its starter (UndoEntry::kind).
  std::string              undo_message;    // A commit's message; a discarded patch.
  std::string              undo_stash;      // The stash an apply used.
  bool                     rebase_done = false;  // A rebase step that left no rebase in progress.
};

// One entry of the undo list.
struct UndoEntry {
  uint64_t                 id = 0;
  std::string              name;
  double                   time = 0;
  RefState                 before, after;
  std::string              snapshot;
  std::vector<std::string> snapshot_paths;
  std::string              kind;     // normal, soft, mixed, hard, remote, stash, pop, apply, discard, delete.
  std::string              message;  // A commit's message, back in the message box when it is undone.
  std::string              stash;    // The stash an apply used.
};
// Goes from `from` to `to`: refuses when a reference the action moved is no longer where it left it; then the checked-out
// branch (switch, or reset with `reset_mode`), the other references, upstreams, and the snapshot's files.
ActionResult apply_state(GitContext& context, const RepoPaths& paths, uint64_t repo, const RefState& from, const RefState& to,
                         const std::string& reset_mode, const std::string& snapshot, const std::vector<std::string>& snapshot_paths);

// Copies the working-tree files at `paths` into git's object store and keeps them under
// refs/file-commander/snapshots/ (spec 23, rule 1). Returns the snapshot commit, or empty with `skipped` saying why.
struct SnapshotLimits {
  int64_t file_bytes = 50ll * 1024 * 1024, total_bytes = 500ll * 1024 * 1024;
};
std::string snapshot(GitContext& context, uint64_t repo, const RepoPaths& paths, const std::vector<std::string>& files, const std::string& reason,
                     const SnapshotLimits& limits, std::vector<std::string>& skipped, std::string& error);

}  // namespace fcgit
