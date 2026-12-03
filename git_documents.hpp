#pragma once

// What the detail area shows (spec 6, 7, 8): a commit's header, message and
// files, and the diff of one file as a document of lines.

#include "git_core.hpp"
#include "git_diff_detail.hpp"
#include "git_parse.hpp"

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace fcgit {

struct RepoPaths;

// --- A commit (git show -s with kCommitFormat, then diff-tree for its files)
extern const char* const kCommitFormat;
struct CommitDetail {
  std::string                         oid, tree;
  std::vector<std::string>            parents;
  std::string                         author, author_email, committer, committer_email;
  int64_t                             author_time = 0, commit_time = 0;
  char                                signature = 'N';  // %G?: G good, B bad, U good untrusted, X/Y expired, R revoked, E can't check, N none
  std::string                         signer, key;
  std::string                         message;
  std::vector<RawEntry>               files;
  std::map<std::string, NumstatEntry> counts;  // By path.
  bool                                loaded = false;
  std::string                         error;
  int                                 against_parent = 0;  // Which parent the files are compared with.
};
std::optional<CommitDetail> parse_commit(std::string_view text);

// The tree with nothing in it, for the parent of a root commit.
std::string empty_tree(const std::string& object_format);

// --- The diff of one file
struct DiffRequest {
  enum class Kind { Commit, Unstaged, Staged, Untracked, Compare };
  Kind        kind = Kind::Unstaged;
  std::string commit, base;      // Commit: base is its parent (empty: the first; "-" for a root). Compare: base..commit.
  std::string path, old_path;
  int         context = 3;
  bool        ignore_whitespace = false;
  std::string algorithm;         // Empty: as git is configured.
  bool        force = false;     // Compute even past the size limits.
  std::string key() const;
  bool        working_tree() const {
    return kind == Kind::Unstaged || kind == Kind::Staged || kind == Kind::Untracked || (kind == Kind::Compare && commit.empty());
  }
};

struct DiffDocument {
  bool        loaded = false, failed = false, binary = false, too_large = false;
  // Made with -w: a line that changed only in whitespace is context with the new side's text, so the document is not
  // what git would apply and is never the source of a patch (spec 7.3).
  bool        whitespace_ignored = false;
  std::string error;
  DiffFile    file;   // Hunks and lines; one file.
  DiffDetail  detail; // Pairs and marks of the lines of `file` (spec 8.1).
  std::string text;   // Git's unified diff as it printed it.
  int64_t     added = 0, removed = 0;
  std::string note;   // Mode changes, submodule moves, line ends: said in words.
};

// Size limits (Settings › Git): a diff past them is not computed until forced (spec 8.7).
struct DiffLimits {
  int64_t lines = 20000;
  int64_t bytes = 5 * 1024 * 1024;
};

// --- A conflicted file (spec 13.3): the three versions and the blocks git could not merge.
struct ConflictBlock {
  bool        conflict = false;  // A common (merged) stretch, or a conflict.
  std::string text;              // For common stretches: what the result has.
  std::string ours, base, theirs;
  // A change that merged by itself (spec 13.3): "ours" or "theirs" changed it, or "both" the same way; empty for text
  // neither side changed. The merge editor lets it be overruled.
  std::string side;
};
struct ConflictDocument {
  bool                       loaded = false, failed = false, binary = false;
  std::string                error, path;
  std::string                ours_label, theirs_label;
  std::vector<ConflictBlock> blocks;
  // The working-tree file was edited since the conflict arose: its own blocks, read from its markers (spec 13.3).
  bool                       edited = false;
  std::vector<ConflictBlock> file_blocks;
};
// Reads stages 1, 2 and 3 of `path` and merges them again with diff3 markers, then splits the result into blocks.
ConflictDocument make_conflict(struct GitContext& context, uint64_t repo, const std::string& work, const std::string& path);
// The same from three files (fc git mergetool, spec 17.7): base, ours and theirs as given; `merged` is what is edited.
ConflictDocument make_conflict_files(struct GitContext& context, uint64_t repo, const std::string& cwd, const std::string& base, const std::string& ours,
                                     const std::string& theirs, const std::string& merged);
// The merge in blocks from git's own diffs of base against each side, with the changes that merged by themselves told
// apart (diff3's grouping). `conflicts` is how many git merge-file found: the blocks are kept only when they agree.
std::vector<ConflictBlock> three_way_blocks(const std::string& base, const std::string& ours, const std::string& theirs, const std::string& base_ours_diff,
                                            const std::string& base_theirs_diff);
// Splits text with diff3 conflict markers into blocks.
std::vector<ConflictBlock> parse_conflicts(std::string_view text);

// The git command for a diff (all kinds but Untracked, which is read from disk).
GitCommand   diff_command(const std::string& cwd, const DiffRequest& request, const std::string& object_format);
// Runs it, or reads the untracked file, and parses the result.
DiffDocument make_document(struct GitContext& context, uint64_t repo, const std::string& work, const std::string& object_format,
                           const DiffRequest& request, const DiffLimits& limits);
// An untracked file as a diff with every line added.
DiffDocument untracked_document(const std::string& absolute, const std::string& path, const DiffLimits& limits, bool force);

}  // namespace fcgit
