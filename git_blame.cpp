#include "git_blame.hpp"

#include <algorithm>

namespace fcgit {

void BlameParser::feed(std::string_view chunk) {
  _pending.append(chunk);
  size_t start = 0;
  while (true) {
    auto end = _pending.find('\n', start);
    if (end == std::string::npos) break;
    line(_pending.substr(start, end - start));
    start = end + 1;
  }
  _pending.erase(0, start);
}

std::vector<BlameGroup> BlameParser::take_groups() { return std::exchange(_groups, {}); }

void BlameParser::line(const std::string& text) {
  auto space = text.find(' ');
  auto key   = text.substr(0, space);
  auto value = space == std::string::npos ? std::string() : text.substr(space + 1);
  // "<hash> <source> <result> <count>" opens a group.
  if (!_in_group || ((key.size() == 40 || key.size() == 64) && std::all_of(key.begin(), key.end(), [](char c) { return std::isxdigit((unsigned char)c); }))) {
    if ((key.size() == 40 || key.size() == 64) && std::all_of(key.begin(), key.end(), [](char c) { return std::isxdigit((unsigned char)c); })) {
      _group     = BlameGroup{};
      _group.oid = key;
      int numbers[3] = {0, 0, 0};
      size_t at = space;
      for (int i = 0; i < 3 && at != std::string::npos; ++i) {
        auto next = text.find(' ', at + 1);
        try {
          numbers[i] = std::stoi(text.substr(at + 1, next == std::string::npos ? std::string::npos : next - at - 1));
        } catch (...) {}
        at = next;
      }
      _group.source_line = numbers[0] - 1;
      _group.result_line = numbers[1] - 1;
      _group.count       = numbers[2];
      _in_group          = true;
      auto& c            = _commits[key];
      c.oid              = key;
      c.uncommitted      = key.find_first_not_of('0') == std::string::npos;
      return;
    }
    if (!_in_group) return;
  }
  auto& c = _commits[_group.oid];
  if (key == "author") c.author = value;
  else if (key == "author-mail") c.author_email = value.size() >= 2 && value.front() == '<' ? value.substr(1, value.size() - 2) : value;
  else if (key == "author-time") {
    try {
      c.author_time = std::stoll(value);
    } catch (...) {}
  } else if (key == "summary") c.summary = value;
  else if (key == "boundary") c.boundary = true;
  else if (key == "previous") {
    auto s               = value.find(' ');
    _group.previous_oid  = value.substr(0, s);
    _group.previous_path = s == std::string::npos ? std::string() : value.substr(s + 1);
  } else if (key == "filename") {
    // The last line of a group.
    _group.filename = value;
    _groups.push_back(_group);
    _in_group = false;
  }
}

}  // namespace fcgit
