#pragma once

// Blame (spec 15.2): which commit last changed each line of a file, read from
// `git blame --incremental` as git reports it.

#include <cstdint>
#include <map>
#include <string>
#include <string_view>
#include <vector>

namespace fcgit {

struct BlameCommit {
  std::string oid, author, author_email, summary;
  int64_t     author_time = 0;
  bool        uncommitted = false;  // Changed in the working tree (all zeros).
  bool        boundary = false;
};

// A run of lines from one commit: where they are in the file blamed (0-based), and where they came from.
struct BlameGroup {
  std::string oid;
  int         source_line = 0, result_line = 0, count = 0;
  std::string filename;                     // The file's name in that commit (moves and renames).
  std::string previous_oid, previous_path;  // What the lines looked like before it, for Blame Before This Change.
};

// Feeds on `git blame --incremental` output in chunks of any size.
class BlameParser {
 public:
  void                                      feed(std::string_view chunk);
  std::vector<BlameGroup>                   take_groups();
  const std::map<std::string, BlameCommit>& commits() const { return _commits; }

 private:
  void                               line(const std::string& text);
  std::string                        _pending;
  std::map<std::string, BlameCommit> _commits;
  BlameGroup                         _group;
  bool                               _in_group = false;
  std::vector<BlameGroup>            _groups;
};

}  // namespace fcgit
