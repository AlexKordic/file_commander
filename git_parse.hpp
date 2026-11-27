#pragma once

// Parsers for the machine-readable output of git commands (spec appendix B).
// Pure functions: bytes in, values out. They never throw on malformed input;
// what can't be read is skipped and counted, never guessed.

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace fcgit {

struct GitVersion {
  int         major = 0, minor = 0, patch = 0;
  std::string text;  // As git printed it, e.g. "2.54.0 (Apple Git-157)".
  bool        at_least(int a, int b, int c = 0) const {
    if (major != a) return major > a;
    if (minor != b) return minor > b;
    return patch >= c;
  }
};
std::optional<GitVersion> parse_version(std::string_view text);

// `git rev-parse` output split into lines (without the newlines).
std::vector<std::string> split_lines(std::string_view text);
// Splits on a separator byte; a trailing separator does not make an empty last field.
std::vector<std::string_view> split(std::string_view text, char separator);

// --- status --porcelain=v2 --branch --show-stash -z
struct StatusEntry {
  enum class Kind { Changed, Renamed, Unmerged, Untracked, Ignored };
  Kind        kind = Kind::Changed;
  char        index = '.', worktree = '.';  // X and Y: what changed in the index and in the working tree.
  std::string submodule;                    // "N..." for a file, "S<c><m><u>" for a submodule.
  uint32_t    mode_head = 0, mode_index = 0, mode_worktree = 0;
  std::string oid_head, oid_index;
  char        rename_kind = 0;              // 'R' or 'C' for Renamed entries.
  int         score = 0;
  std::string path, orig_path;              // orig_path for renames and copies.
  bool        is_submodule() const { return !submodule.empty() && submodule[0] == 'S'; }
};
struct StatusBranch {
  std::string oid, head, upstream;  // head is "(detached)" when detached; oid "(initial)" before the first commit.
  bool        has_upstream_counts = false;
  int         ahead = 0, behind = 0;
  int         stashes = 0;
  bool        detached() const { return head == "(detached)"; }
  bool        initial() const { return oid == "(initial)"; }
};
struct Status {
  StatusBranch             branch;
  std::vector<StatusEntry> entries;
  int                      unreadable = 0;
};
Status parse_status(std::string_view z);

// --- for-each-ref with kRefFormat
extern const char* const kRefFormat;
struct RefRecord {
  std::string full;            // refs/heads/main
  std::string oid;             // What the ref points at (the tag object for annotated tags).
  std::string type;            // commit, tag
  std::string peeled;          // For annotated tags: the commit.
  std::string upstream;        // refs/remotes/origin/main
  std::string track;           // "ahead 2, behind 1", "gone" or empty.
  std::string push;            // The push destination ref.
  bool        head = false;    // The checked-out branch.
  std::string worktree;        // Path of the worktree that has it checked out.
  int64_t     date = 0;        // Unix seconds of the creator date.
  std::string subject;
  // Derived.
  int         ahead = 0, behind = 0;
  bool        gone = false;
  std::string target() const { return peeled.empty() ? oid : peeled; }
};
std::vector<RefRecord> parse_refs(std::string_view text);
void                   parse_track(RefRecord& ref);

// --- log with kLogFormat (tformat, fields NUL-separated, records newline-separated)
extern const char* const kLogFormat;
struct LogRecord {
  std::string              oid;
  std::vector<std::string> parents;
  std::string              author, author_email;
  int64_t                  author_time = 0;
  std::string              committer, committer_email;
  int64_t                  commit_time = 0;
  std::string              subject;
};
// Parses complete records; `rest` receives an incomplete trailing record (for streaming).
std::vector<LogRecord> parse_log(std::string_view text, std::string* rest = nullptr);

// --- diff --numstat -z
struct NumstatEntry {
  std::string path, orig_path;
  int64_t     added = 0, removed = 0;
  bool        binary = false;
};
std::vector<NumstatEntry> parse_numstat(std::string_view z);

// --- diff-tree / diff --raw -z
struct RawEntry {
  uint32_t    old_mode = 0, new_mode = 0;
  std::string old_oid, new_oid;
  char        status = 'M';  // A C D M R T U X
  int         score = 0;
  std::string path, orig_path;
};
std::vector<RawEntry> parse_raw(std::string_view z);

// --- unified diff of one or more files
struct DiffLine {
  enum class Kind : uint8_t { Context, Added, Removed, NoNewline };
  Kind        kind = Kind::Context;
  int         old_line = 0, new_line = 0;  // 1-based; 0 where the side has no line.
  std::string text;                        // Without the leading marker and the newline.
};
struct DiffHunk {
  int                   old_start = 0, old_count = 0, new_start = 0, new_count = 0;
  std::string           header;   // The whole @@ line.
  std::string           section;  // The text after the second @@.
  std::vector<DiffLine> lines;
};
struct DiffFile {
  std::string           old_path, new_path;
  std::string           old_mode, new_mode;
  bool                  binary = false, new_file = false, deleted = false, renamed = false, copied = false;
  int                   similarity = 0;
  std::vector<std::string> extended;  // Header lines between "diff --git" and the first hunk.
  std::vector<DiffHunk> hunks;
  int64_t               added() const;
  int64_t               removed() const;
};
std::vector<DiffFile> parse_diff(std::string_view text);

// --- worktree list --porcelain -z
struct WorktreeRecord {
  std::string path, head, branch;
  bool        bare = false, detached = false, locked = false, prunable = false;
  std::string lock_reason, prune_reason;
};
std::vector<WorktreeRecord> parse_worktrees(std::string_view z);

// --- stash list with kStashFormat
extern const char* const kStashFormat;
struct StashRecord {
  std::string name;  // stash@{0}
  std::string oid;
  int64_t     time = 0;
  std::string subject;  // "On main: message" or "WIP on main: abc subject"
  std::string base;     // The commit it was made on (its first parent).
};
std::vector<StashRecord> parse_stashes(std::string_view text);

// --- config --list -z --show-origin --show-scope
struct ConfigEntry {
  std::string scope, origin, key, value;
};
std::vector<ConfigEntry> parse_config(std::string_view z);

// "%o" formatting of a mode, and parsing one.
uint32_t parse_mode(std::string_view octal);

// What kind of failure git reported, from its exit status and messages (spec 18.1).
enum class ErrorKind {
  None,
  Unknown,
  NotRepository,
  Untrusted,
  Locked,
  AuthenticationFailed,
  PushRejected,
  NoUpstream,
  LocalChangesInTheWay,
  Conflict,
  HookFailed,
  NothingToCommit,
  NotFound,
  Cancelled,
};
const char* error_kind_name(ErrorKind kind);
ErrorKind   classify_error(int exit_code, std::string_view err, std::string_view out);

}  // namespace fcgit
