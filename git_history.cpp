#include "git_history.hpp"

#include <algorithm>

namespace fcgit {

constexpr uint8_t kColors = 8;

void GraphLayout::reset() {
  _lanes.clear();
  _next_color = 0;
}

int GraphLayout::free_lane(int avoid) const {
  for (int i = 0; i < int(_lanes.size()); ++i)
    if (!_lanes[size_t(i)].used && i != avoid) return i;
  return int(_lanes.size());
}

GraphRow GraphLayout::add(const std::string& oid, const std::vector<std::string>& parents) {
  GraphRow row;
  int      node = -1;
  std::vector<int> converging;
  for (int i = 0; i < int(_lanes.size()); ++i) {
    const auto& lane = _lanes[size_t(i)];
    if (!lane.used || lane.expect != oid) continue;
    if (node < 0) node = i;
    else converging.push_back(i);
  }
  const bool expected = node >= 0;
  if (!expected) {
    node = free_lane(-1);
    if (node == int(_lanes.size())) _lanes.emplace_back();
    _lanes[size_t(node)].color = _next_color++ % kColors;
  }
  const uint8_t color = _lanes[size_t(node)].color;
  row.lane            = uint16_t(node);
  row.color           = color;
  int widest          = node;
  // Lanes that pass by, and lanes that end in this commit.
  for (int i = 0; i < int(_lanes.size()); ++i) {
    const auto& lane = _lanes[size_t(i)];
    if (!lane.used) continue;
    widest = std::max(widest, i);
    if (i == node) continue;
    if (std::find(converging.begin(), converging.end(), i) != converging.end()) continue;
    row.segments.push_back({uint16_t(i), uint16_t(i), lane.color, GraphSegment::Through});
  }
  if (expected) row.segments.push_back({uint16_t(node), uint16_t(node), color, GraphSegment::IntoNode});
  for (int j : converging) {
    row.segments.push_back({uint16_t(j), uint16_t(node), _lanes[size_t(j)].color, GraphSegment::IntoNode});
    _lanes[size_t(j)].used = false;
  }
  if (parents.empty()) {
    _lanes[size_t(node)].used = false;
  } else {
    _lanes[size_t(node)] = {parents[0], color, true};
    row.segments.push_back({uint16_t(node), uint16_t(node), color, GraphSegment::OutOfNode});
    for (size_t k = 1; k < parents.size(); ++k) {
      int target = -1;
      for (int i = 0; i < int(_lanes.size()); ++i)
        if (i != node && _lanes[size_t(i)].used && _lanes[size_t(i)].expect == parents[k]) {
          target = i;
          break;
        }
      if (target < 0) {
        target = free_lane(node);
        if (target == int(_lanes.size())) _lanes.emplace_back();
        _lanes[size_t(target)] = {parents[k], uint8_t(_next_color++ % kColors), true};
      }
      widest = std::max(widest, target);
      row.segments.push_back({uint16_t(node), uint16_t(target), _lanes[size_t(target)].color, GraphSegment::OutOfNode});
    }
  }
  while (!_lanes.empty() && !_lanes.back().used) _lanes.pop_back();
  row.width = uint16_t(widest + 1);
  return row;
}

}  // namespace fcgit
