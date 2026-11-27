#pragma once

// The History list's data (spec 5): commits in display order with the lanes
// of the graph, laid out as commits stream in from git log.

#include "git_parse.hpp"

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace fcgit {

// One line of the graph in one row. Lanes are columns; kind says which part of the row it spans.
struct GraphSegment {
  enum Kind : uint8_t { Through = 0, IntoNode = 1, OutOfNode = 2 };
  uint16_t from = 0, to = 0;  // Lane at the start and at the end of the segment.
  uint8_t  color = 0;
  uint8_t  kind = Through;
};

struct GraphRow {
  uint16_t                  lane = 0;   // The commit's own lane.
  uint8_t                   color = 0;
  uint16_t                  width = 1;  // Lanes in use around this row.
  std::vector<GraphSegment> segments;
};

// Lays out the graph one commit at a time, in the order git log prints them
// (children before parents). The first parent continues in the commit's lane.
class GraphLayout {
 public:
  GraphRow add(const std::string& oid, const std::vector<std::string>& parents);
  void     reset();

 private:
  struct Lane {
    std::string expect;
    uint8_t     color = 0;
    bool        used = false;
  };
  int  free_lane(int avoid) const;
  std::vector<Lane> _lanes;
  uint8_t           _next_color = 0;
};

struct HistoryCommit {
  LogRecord record;
  GraphRow  graph;
  bool      folded = false;  // A merge whose side branch is folded away (spec 5.3).
};

struct HistoryTable {
  std::vector<HistoryCommit>               commits;
  std::unordered_map<std::string, int64_t> index;  // oid to row.
  bool                                     loading = false, complete = false;
  std::string                              error;
  uint64_t                                 revision = 0;
  uint64_t                                 generation = 0;  // Which load the rows belong to.
  bool                                     truncated = false;  // Stopped at the limit.
};

}  // namespace fcgit
