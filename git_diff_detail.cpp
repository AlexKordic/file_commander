#include "git_diff_detail.hpp"

#include <algorithm>
#include <atomic>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>

namespace fcgit {
namespace {

// A word (ASCII letters, digits, `_`, and the bytes of 2-byte UTF-8 sequences, so Latin, Greek and Cyrillic words stay
// whole) or one other character (a 3- or 4-byte UTF-8 sequence is one token, so a mark never splits a character).
// Space, tab and CR are not tokens: they are what lies between tokens.
struct Token {
  uint32_t start = 0, length = 0;
  bool     word = false;
  bool     counted = true;  // Counts for the pairing and the share changed; not when the rules take it out (a comment).
  uint32_t id  = 0;         // The same text has the same id within a block.
  uint32_t key = 0;         // What comparing sees: the id of the text as the rules see it; a token taken out compares by its own text.
};

constexpr uint32_t kOwnText = 0x80000000u;  // In a key: compared by its own text, apart from the rules' keys.

bool word_byte(uint8_t c) {
  return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || (c >= 0x80 && c <= 0xDF);
}

bool space_byte(uint8_t c) { return c == ' ' || c == '\t' || c == '\r'; }

void tokenize(std::string_view text, std::vector<Token>& out) {
  out.clear();
  const size_t n = text.size();
  size_t       i = 0;
  while (i < n) {
    const auto c = uint8_t(text[i]);
    if (space_byte(c)) {
      ++i;
      continue;
    }
    Token t;
    t.start = uint32_t(i);
    if (c >= 0xE0) {
      i = std::min(n, i + (c >= 0xF0 ? 4 : 3));
    } else if (word_byte(c)) {
      while (i < n && word_byte(uint8_t(text[i]))) ++i;
      t.word = true;
    } else {
      ++i;
    }
    t.length = uint32_t(i - t.start);
    out.push_back(t);
  }
}

struct Line {
  std::string_view                           text;
  const LineView*                            view = nullptr;  // How the rules see it; nullptr without rules.
  std::vector<Token>                         tokens;
  std::vector<std::pair<uint32_t, uint32_t>> bag;  // (key, weight) of its counted tokens as a multiset, sorted by key.
  uint32_t                                   weight = 0;  // Of its counted tokens.
  int                                        pair   = -1;  // Index of its partner in the other side of the block.
};

class Ids {
 public:
  uint32_t of(std::string_view text) { return _map.emplace(text, uint32_t(_map.size())).first->second; }

 private:
  std::unordered_map<std::string_view, uint32_t> _map;
};

uint32_t weight_of(const Token& t, const LineChangeOptions& o) { return t.word ? o.word_weight : 1; }

// Whether a byte range overlaps one of the sorted ranges the rules took out.
bool taken_out(const std::vector<std::pair<uint32_t, uint32_t>>& ranges, uint32_t start, uint32_t end) {
  auto at = std::upper_bound(ranges.begin(), ranges.end(), std::make_pair(start, UINT32_MAX));
  if (at != ranges.begin() && std::prev(at)->second > start) return true;
  return at != ranges.end() && at->first < end;
}

void prepare(Line& line, Ids& ids, const LineChangeOptions& o) {
  tokenize(line.text, line.tokens);
  line.weight = 0;
  line.bag.clear();
  line.bag.reserve(line.tokens.size());
  const LineView* view = line.view;
  for (auto& t : line.tokens) {
    t.id = ids.of(line.text.substr(t.start, t.length));
    if (view && (view->absent || taken_out(view->ignored, t.start, t.start + t.length))) {
      // Taken out by the rules: compared by its own text where it is compared at all, and not counted.
      t.counted = false;
      t.key     = t.id | kOwnText;
      continue;
    }
    t.key        = view && !view->key.empty() ? ids.of(std::string_view(view->key).substr(t.start, t.length)) : t.id;
    const auto w = weight_of(t, o);
    line.weight += w;
    line.bag.emplace_back(t.key, w);
  }
  std::sort(line.bag.begin(), line.bag.end());
  size_t k = 0;
  for (size_t i = 0; i < line.bag.size(); ++i) {
    if (k > 0 && line.bag[k - 1].first == line.bag[i].first) line.bag[k - 1].second += line.bag[i].second;
    else line.bag[k++] = line.bag[i];
  }
  line.bag.resize(k);
}

// The weight two lines share as multisets of tokens, over all their weight: 2 · common / (a + b). Lines without tokens are
// similar only to each other.
double similarity(const Line& a, const Line& b) {
  if (a.weight + b.weight == 0) return 1.0;
  uint32_t common = 0;
  size_t   i = 0, j = 0;
  while (i < a.bag.size() && j < b.bag.size()) {
    if (a.bag[i].first < b.bag[j].first) ++i;
    else if (a.bag[i].first > b.bag[j].first) ++j;
    else {
      common += std::min(a.bag[i].second, b.bag[j].second);
      ++i;
      ++j;
    }
  }
  return 2.0 * common / double(a.weight + b.weight);
}

// The tokens of `a` and `b` that stay: the common start and end, then the longest common subsequence by weight of the rest.
// A middle longer than `line_tokens` on a side stays out whole: it counts as changed.
void common_tokens(const Line& a, const Line& b, const LineChangeOptions& o, std::vector<char>& keep_a, std::vector<char>& keep_b) {
  const auto& ta = a.tokens;
  const auto& tb = b.tokens;
  keep_a.assign(ta.size(), 0);
  keep_b.assign(tb.size(), 0);
  size_t head = 0;
  while (head < ta.size() && head < tb.size() && ta[head].key == tb[head].key) {
    keep_a[head] = keep_b[head] = 1;
    ++head;
  }
  size_t ea = ta.size(), eb = tb.size();
  while (ea > head && eb > head && ta[ea - 1].key == tb[eb - 1].key) {
    --ea;
    --eb;
    keep_a[ea] = keep_b[eb] = 1;
  }
  const size_t n = ea - head, m = eb - head;
  if (n == 0 || m == 0 || n > o.line_tokens || m > o.line_tokens) return;
  // best[i][j]: the most weight a[i..] and b[j..] can keep.
  std::vector<uint32_t> best((n + 1) * (m + 1), 0);
  auto                  at = [&](size_t i, size_t j) -> uint32_t& { return best[i * (m + 1) + j]; };
  for (size_t i = n; i-- > 0;)
    for (size_t j = m; j-- > 0;) {
      uint32_t v = std::max(at(i + 1, j), at(i, j + 1));
      if (ta[head + i].key == tb[head + j].key) v = std::max(v, at(i + 1, j + 1) + weight_of(ta[head + i], o));
      at(i, j) = v;
    }
  size_t i = 0, j = 0;
  while (i < n && j < m) {
    if (ta[head + i].key == tb[head + j].key && at(i, j) == at(i + 1, j + 1) + weight_of(ta[head + i], o)) {
      keep_a[head + i] = keep_b[head + j] = 1;
      ++i;
      ++j;
    } else if (at(i + 1, j) >= at(i, j + 1)) {
      ++i;
    } else {
      ++j;
    }
  }
}

// Whether more than the cutoff of either line's counted weight changed.
bool too_changed(const Line& a, const Line& b, const std::vector<char>& keep_a, const std::vector<char>& keep_b, const LineChangeOptions& o) {
  uint32_t kept_a = 0, kept_b = 0;
  for (size_t k = 0; k < a.tokens.size(); ++k)
    if (keep_a[k] && a.tokens[k].counted) kept_a += weight_of(a.tokens[k], o);
  for (size_t k = 0; k < b.tokens.size(); ++k)
    if (keep_b[k] && b.tokens[k].counted) kept_b += weight_of(b.tokens[k], o);
  const double changed_a = a.weight ? 1.0 - double(kept_a) / a.weight : 0, changed_b = b.weight ? 1.0 - double(kept_b) / b.weight : 0;
  return std::max(changed_a, changed_b) > o.changed_cutoff;
}

// The changes of a pair from its kept tokens: runs of changed tokens between kept ones, joined over short gaps but never across
// the edge of what the rules take out; kept tokens whose own texts differ (letter case under the rules); then the space where the
// tokens around it are the same but the space differs, only the part that differs.
std::vector<PairChange> changes_of(const Line& a, const Line& b, const std::vector<char>& keep_a, const std::vector<char>& keep_b,
                                   const LineChangeOptions& o) {
  const auto&             ta = a.tokens;
  const auto&             tb = b.tokens;
  std::vector<PairChange> out;
  struct Span {
    size_t i0, i1, j0, j1;
  };
  // Whether the tokens of a span (and of what lies between two) are all counted or all taken out.
  auto uniform = [&](size_t i0, size_t i1, size_t j0, size_t j1) {
    int seen = -1;
    for (size_t k = i0; k < i1; ++k) {
      if (seen >= 0 && seen != int(ta[k].counted)) return false;
      seen = int(ta[k].counted);
    }
    for (size_t k = j0; k < j1; ++k) {
      if (seen >= 0 && seen != int(tb[k].counted)) return false;
      seen = int(tb[k].counted);
    }
    return true;
  };
  std::vector<Span> spans;
  size_t            i = 0, j = 0;
  while (i < ta.size() || j < tb.size()) {
    if (i < ta.size() && j < tb.size() && keep_a[i] && keep_b[j]) {
      ++i;
      ++j;
      continue;
    }
    const size_t i0 = i, j0 = j;
    while (i < ta.size() && !keep_a[i]) ++i;
    while (j < tb.size() && !keep_b[j]) ++j;
    if (i == i0 && j == j0) break;  // Kept tokens always come in matched pairs, so this can't happen; it guards the loop.
    // Joined to the one before when what stays between them is a few characters and no word, all on one side of the rules.
    if (!spans.empty()) {
      auto&    last  = spans.back();
      uint32_t chars = 0;
      bool     word  = false;
      for (size_t k = last.i1; k < i0; ++k) {
        ++chars;
        word = word || ta[k].word;
      }
      if (!word && chars <= o.join_gap && uniform(last.i0, i, last.j0, j)) {
        last.i1 = i;
        last.j1 = j;
        continue;
      }
    }
    spans.push_back({i0, i, j0, j});
  }
  auto range = [](const std::vector<Token>& t, std::string_view text, size_t from, size_t to, uint32_t& start, uint32_t& length) {
    if (to > from) {
      start  = t[from].start;
      length = t[to - 1].start + t[to - 1].length - start;
    } else {
      // Nothing on this side: where the other side's text went in, just before the next token.
      start  = from < t.size() ? t[from].start : uint32_t(text.size());
      length = 0;
    }
  };
  for (const auto& s : spans) {
    PairChange c;
    range(ta, a.text, s.i0, s.i1, c.a_start, c.a_length);
    range(tb, b.text, s.j0, s.j1, c.b_start, c.b_length);
    out.push_back(c);
  }
  // Kept tokens whose own texts differ: the rules compare them equal.
  i = 0;
  j = 0;
  while (true) {
    while (i < ta.size() && !keep_a[i]) ++i;
    while (j < tb.size() && !keep_b[j]) ++j;
    if (i >= ta.size() || j >= tb.size()) break;
    if (ta[i].id != tb[j].id) {
      PairChange c{ta[i].start, ta[i].length, tb[j].start, tb[j].length};
      c.same_by_rules = true;
      out.push_back(c);
    }
    ++i;
    ++j;
  }
  auto space = [&](size_t from_a, size_t to_a, size_t from_b, size_t to_b, uint8_t where) {
    const auto ga = a.text.substr(from_a, to_a - from_a), gb = b.text.substr(from_b, to_b - from_b);
    if (ga == gb) return;
    size_t head = 0;
    while (head < ga.size() && head < gb.size() && ga[head] == gb[head]) ++head;
    size_t tail = 0;
    while (tail < ga.size() - head && tail < gb.size() - head && ga[ga.size() - 1 - tail] == gb[gb.size() - 1 - tail]) ++tail;
    PairChange c;
    c.whitespace = true;
    c.space      = where == kSpaceInner && (ga.empty() || gb.empty()) ? kSpaceInserted : where;
    c.a_start    = uint32_t(from_a + head);
    c.a_length   = uint32_t(ga.size() - head - tail);
    c.b_start    = uint32_t(from_b + head);
    c.b_length   = uint32_t(gb.size() - head - tail);
    out.push_back(c);
  };
  // Before the first token (all of a line without tokens), after the last, and between kept neighbors.
  space(0, ta.empty() ? a.text.size() : ta.front().start, 0, tb.empty() ? b.text.size() : tb.front().start, kSpaceLeading);
  if (!ta.empty() && !tb.empty()) space(ta.back().start + ta.back().length, a.text.size(), tb.back().start + tb.back().length, b.text.size(), kSpaceTrailing);
  i = 0;
  j = 0;
  while (true) {
    while (i < ta.size() && !keep_a[i]) ++i;
    while (j < tb.size() && !keep_b[j]) ++j;
    if (i + 1 >= ta.size() || j + 1 >= tb.size()) break;
    if (keep_a[i + 1] && keep_b[j + 1])
      space(ta[i].start + ta[i].length, ta[i + 1].start, tb[j].start + tb[j].length, tb[j + 1].start, kSpaceInner);
    ++i;
    ++j;
  }
  std::sort(out.begin(), out.end(), [](const PairChange& x, const PairChange& y) {
    return x.b_start != y.b_start ? x.b_start < y.b_start : x.a_start < y.a_start;
  });
  return out;
}

// A boundary moved back to the start of the UTF-8 character it falls in.
size_t char_start(std::string_view text, size_t at) {
  while (at > 0 && at < text.size() && (uint8_t(text[at]) & 0xC0) == 0x80) --at;
  return at;
}

// A line too long to compare by tokens: the bytes between the common start and the common end changed.
PairDiff diff_long(std::string_view a, std::string_view b, const LineChangeOptions& o) {
  PairDiff     out;
  const size_t limit = std::min(a.size(), b.size());
  size_t       head  = 0;
  while (head < limit && a[head] == b[head]) ++head;
  head        = char_start(a, head);
  size_t tail = 0;
  while (tail < limit - head && a[a.size() - 1 - tail] == b[b.size() - 1 - tail]) ++tail;
  // The end moves forward to a character's start on both sides.
  while (tail > 0 && (uint8_t(a[a.size() - tail]) & 0xC0) == 0x80) --tail;
  const size_t ca = a.size() - head - tail, cb = b.size() - head - tail;
  if (ca == 0 && cb == 0) return out;
  if (double(ca) / double(std::max<size_t>(a.size(), 1)) > o.changed_cutoff || double(cb) / double(std::max<size_t>(b.size(), 1)) > o.changed_cutoff) {
    out.too_changed = true;
    return out;
  }
  PairChange c{uint32_t(head), uint32_t(ca), uint32_t(head), uint32_t(cb)};
  out.changes.push_back(c);
  return out;
}

constexpr size_t kLongLine = 10000;  // Bytes; a longer line is compared by its common start and end (spec 8.7 cuts it there for display).

PairDiff diff_prepared(const Line& a, const Line& b, const LineChangeOptions& o, std::vector<char>& keep_a, std::vector<char>& keep_b) {
  if (a.text.size() > kLongLine || b.text.size() > kLongLine) return diff_long(a.text, b.text, o);
  PairDiff out;
  common_tokens(a, b, o, keep_a, keep_b);
  if (too_changed(a, b, keep_a, keep_b, o)) {
    out.too_changed = true;
    return out;
  }
  out.changes = changes_of(a, b, keep_a, keep_b, o);
  return out;
}

// What the rules leave of a part of a line: its bytes outside what they take out, whitespace as they say, letters folded.
std::string part(std::string_view text, const LineView& view, uint32_t start, uint32_t length, const DiffRuleSet& rules) {
  std::string out;
  bool        space = false;
  for (uint32_t k = start; k < start + length && k < text.size(); ++k) {
    if (taken_out(view.ignored, k, k + 1)) continue;
    const char c = text[k];
    if (space_byte(uint8_t(c))) {
      space = true;
      continue;
    }
    if (space && !out.empty() && !rules.all_space) out += ' ';
    space = false;
    out += rules.letter_case && c >= 'A' && c <= 'Z' ? char(c - 'A' + 'a') : c;
  }
  return out;
}

// Whether a range lies right beside something the rules took out (the space before a comment at a line's end).
bool beside(const LineView& view, uint32_t start, uint32_t length) {
  for (const auto& [a, b] : view.ignored)
    if (a == start + length || b == start) return true;
  return false;
}

// Marks each change of a pair unimportant or not (spec 8.3); true when all of them are.
bool classify(std::vector<PairChange>& changes, std::string_view a, std::string_view b, const LineView& va, const LineView& vb, const DiffRuleSet& rules) {
  bool all = true;
  for (auto& c : changes) {
    bool quiet = false;
    if (c.same_by_rules) {
      quiet = true;
    } else if (c.whitespace) {
      const auto only_cr = [](std::string_view s) { return s.find_first_not_of('\r') == std::string_view::npos; };
      const bool cr      = c.space == kSpaceTrailing && only_cr(a.substr(c.a_start, c.a_length)) && only_cr(b.substr(c.b_start, c.b_length));
      quiet = rules.all_space || (cr && rules.line_ends) || (c.space == kSpaceLeading && rules.leading) || (c.space == kSpaceTrailing && rules.trailing) ||
              (c.space == kSpaceInner && rules.amount) || beside(va, c.a_start, c.a_length) || beside(vb, c.b_start, c.b_length);
    } else {
      quiet = part(a, va, c.a_start, c.a_length, rules) == part(b, vb, c.b_start, c.b_length, rules);
    }
    c.unimportant = quiet;
    all           = all && quiet;
  }
  return all;
}

// Pairs the removed and added lines of one block: the order-keeping set of pairs with the largest sum of similarities, each
// at least the threshold; or, for a block too large for that, each removed line with the most similar added line near its
// proportional place. Returns the cells the full pairing spent.
size_t pair_block(std::vector<Line>& removed, std::vector<Line>& added, bool cheap, const LineChangeOptions& o) {
  const size_t R = removed.size(), A = added.size();
  if (!cheap) {
    std::vector<float> score(R * A), best((R + 1) * (A + 1), 0.f);
    for (size_t i = 0; i < R; ++i)
      for (size_t j = 0; j < A; ++j) score[i * A + j] = float(similarity(removed[i], added[j]));
    auto at = [&](size_t i, size_t j) -> float& { return best[i * (A + 1) + j]; };
    for (size_t i = R; i-- > 0;)
      for (size_t j = A; j-- > 0;) {
        float       v = std::max(at(i + 1, j), at(i, j + 1));
        const float s = score[i * A + j];
        if (s >= o.pair_threshold) v = std::max(v, at(i + 1, j + 1) + s);
        at(i, j) = v;
      }
    size_t i = 0, j = 0;
    while (i < R && j < A) {
      const float s = score[i * A + j];
      if (s >= o.pair_threshold && at(i, j) == at(i + 1, j + 1) + s) {
        removed[i].pair = int(j);
        added[j].pair   = int(i);
        ++i;
        ++j;
      } else if (at(i + 1, j) >= at(i, j + 1)) {
        ++i;
      } else {
        ++j;
      }
    }
    return R * A;
  }
  size_t next = 0;
  for (size_t i = 0; i < R && next < A; ++i) {
    const size_t guess = std::max(next, size_t(double(i) * double(A) / double(R)));
    const size_t from = std::max(next, guess > 8 ? guess - 8 : size_t(0)), to = std::min(A, guess + 9);
    double       top  = 0;
    size_t       pick = A;
    for (size_t j = from; j < to; ++j) {
      const double s = similarity(removed[i], added[j]);
      if (s >= o.pair_threshold && s > top) {
        top  = s;
        pick = j;
      }
    }
    if (pick < A) {
      removed[i].pair  = int(pick);
      added[pick].pair = int(i);
      next             = pick + 1;
    }
  }
  return 0;
}

// The settings snapshot, and its generation readable without the lock.
std::mutex                            settings_mutex;
std::shared_ptr<const DetailSettings> settings = std::make_shared<DetailSettings>();
std::atomic<uint64_t>                 generation{0};

// A text's lines, split at '\n' only; nothing after a final newline.
std::vector<std::string_view> text_lines(std::string_view text) {
  std::vector<std::string_view> lines;
  size_t                        start = 0;
  while (start < text.size()) {
    const auto nl = text.find('\n', start);
    if (nl == std::string_view::npos) {
      lines.push_back(text.substr(start));
      break;
    }
    lines.push_back(text.substr(start, nl - start));
    start = nl + 1;
  }
  return lines;
}

// Where a hunk's new lines start: after new_start when it has none (a deletion sits after that line), else at it.
size_t first_new_line(const DiffHunk& hunk) { return size_t(std::max(0, hunk.new_count == 0 ? hunk.new_start + 1 : hunk.new_start)); }

}  // namespace

std::shared_ptr<const DetailSettings> detail_settings() {
  std::lock_guard lock(settings_mutex);
  return settings;
}

uint64_t detail_generation() { return generation.load(); }

void set_detail_settings(DetailSettings next) {
  std::lock_guard lock(settings_mutex);
  next.generation = generation.load() + 1;
  settings        = std::make_shared<const DetailSettings>(std::move(next));
  generation.store(settings->generation);
}

std::optional<std::string> old_text_from(const DiffFile& file, std::string_view new_text) {
  const auto lines = text_lines(new_text);
  auto       agrees = [&](const DiffLine& line) {
    if (line.new_line < 1 || size_t(line.new_line) > lines.size()) return false;
    const auto have = lines[size_t(line.new_line) - 1];
    return have == line.text || (!have.empty() && have.back() == '\r' && have.substr(0, have.size() - 1) == line.text);
  };
  std::string old;
  old.reserve(new_text.size() + 64);
  size_t next = 1;  // The next new line to copy, 1-based.
  auto   copy = [&](size_t to) {  // New lines [next, to).
    for (; next < to && next <= lines.size(); ++next) {
      old += lines[next - 1];
      old += '\n';
    }
  };
  for (const auto& hunk : file.hunks) {
    const size_t first = first_new_line(hunk);
    if (first < next) return std::nullopt;  // Hunks out of order: not a diff this can follow.
    copy(first);
    next = first;
    for (const auto& line : hunk.lines) {
      switch (line.kind) {
      case DiffLine::Kind::Context:
        if (!agrees(line)) return std::nullopt;
        old += line.text;
        old += '\n';
        ++next;
        break;
      case DiffLine::Kind::Added:
        if (!agrees(line)) return std::nullopt;
        ++next;
        break;
      case DiffLine::Kind::Removed:
        old += line.text;
        old += '\n';
        break;
      case DiffLine::Kind::NoNewline: break;
      }
    }
  }
  copy(lines.size() + 1);
  return old;
}

std::optional<SideTokens> tokenize_sides(const DiffFile& file, std::string_view new_text, const fcsyntax::Language* old_language,
                                         const fcsyntax::Language* new_language) {
  if (!old_language && !new_language) return std::nullopt;
  const auto old_text = old_text_from(file, new_text);
  if (!old_text) return std::nullopt;
  SideTokens sides;
  sides.old_language = old_language ? old_language : new_language;
  sides.new_language = new_language ? new_language : old_language;
  sides.old_tokens   = fcsyntax::tokenize(*sides.old_language, *old_text);
  sides.new_tokens   = fcsyntax::tokenize(*sides.new_language, new_text);
  return sides;
}

void add_syntax_runs(const DiffFile& file, const SideTokens& sides, DiffDetail& detail) {
  size_t total = 0;
  for (const auto& hunk : file.hunks) total += hunk.lines.size();
  detail.lines.resize(total);
  // Each line's marks, then its syntax runs, into a new run list.
  std::vector<DiffRun> runs;
  runs.reserve(detail.runs.size() + total * 3);
  size_t index = 0;
  for (const auto& hunk : file.hunks)
    for (const auto& line : hunk.lines) {
      auto&          d     = detail.lines[index++];
      const uint32_t start = uint32_t(runs.size());
      for (uint32_t k = 0; k < d.marks; ++k) runs.push_back(detail.runs[d.run_start + k]);
      d.run_start = start;
      d.syntax    = 0;
      const bool              removed = line.kind == DiffLine::Kind::Removed;
      const fcsyntax::Tokens& tokens  = removed ? sides.old_tokens : sides.new_tokens;
      const int               number  = removed ? line.old_line : line.new_line;
      if (line.kind == DiffLine::Kind::NoNewline || number < 1 || size_t(number) > tokens.lines()) continue;
      const auto from = tokens.line_first[size_t(number) - 1], to = tokens.line_first[size_t(number)];
      if (to - from > 0xFFFF) continue;
      for (auto r = from; r < to; ++r) runs.push_back({tokens.runs[r].start, tokens.runs[r].length, uint8_t(tokens.runs[r].category), 0});
      d.syntax = uint16_t(to - from);
    }
  detail.runs     = std::move(runs);
  detail.language = sides.new_language->name;
}

bool add_syntax(const DiffFile& file, std::string_view new_text, const fcsyntax::Language* old_language, const fcsyntax::Language* new_language,
                DiffDetail& detail) {
  const auto sides = tokenize_sides(file, new_text, old_language, new_language);
  if (!sides) return false;
  add_syntax_runs(file, *sides, detail);
  return true;
}

PairDiff diff_pair(std::string_view removed, std::string_view added, const LineChangeOptions& options) {
  Ids               ids;
  Line              a, b;
  std::vector<char> keep_a, keep_b;
  a.text = removed;
  b.text = added;
  prepare(a, ids, options);
  prepare(b, ids, options);
  return diff_prepared(a, b, options, keep_a, keep_b);
}

DiffDetail line_changes(const DiffFile& file, const LineChangeOptions& options, const RuleLines* rules) {
  DiffDetail detail;
  size_t     total = 0;
  for (const auto& hunk : file.hunks) total += hunk.lines.size();
  detail.lines.resize(total);
  const auto* views = rules && rules->set && rules->views && rules->views->size() == total ? rules->views : nullptr;
  const auto* set   = views ? rules->set : nullptr;
  // Marks gathered as (line, run), then sorted into each line's place.
  std::vector<std::pair<uint32_t, DiffRun>> marks;
  std::vector<char>                         keep_a, keep_b;
  std::vector<Line>                         removed, added;
  std::vector<uint32_t>                     removed_at, added_at;
  std::vector<const std::string*>           normal_a, normal_b;
  size_t                                    spent = 0, base = 0, changed = 0, quiet = 0;
  for (const auto& hunk : file.hunks) {
    const auto& lines = hunk.lines;
    size_t      i     = 0;
    while (i < lines.size()) {
      if (lines[i].kind == DiffLine::Kind::Context || lines[i].kind == DiffLine::Kind::NoNewline) {
        ++i;
        continue;
      }
      // A block: the changed lines between two context lines, removed ones first; a "no newline" marker may sit among them.
      removed.clear();
      added.clear();
      removed_at.clear();
      added_at.clear();
      for (; i < lines.size() && lines[i].kind != DiffLine::Kind::Context; ++i) {
        const auto at = uint32_t(base + i);
        if (lines[i].kind == DiffLine::Kind::Removed) {
          removed.emplace_back().text = lines[i].text;
          removed.back().view         = views ? &(*views)[at] : nullptr;
          removed_at.push_back(at);
        } else if (lines[i].kind == DiffLine::Kind::Added) {
          added.emplace_back().text = lines[i].text;
          added.back().view         = views ? &(*views)[at] : nullptr;
          added_at.push_back(at);
        }
      }
      changed += removed.size() + added.size();
      // Under rules: lines left out, and a block whose lines, the left-out ones aside, read the same in the same order.
      bool block_quiet = false;
      if (set) {
        normal_a.clear();
        normal_b.clear();
        for (const auto at : removed_at)
          if (!(*views)[at].absent) normal_a.push_back(&(*views)[at].normal);
        for (const auto at : added_at)
          if (!(*views)[at].absent) normal_b.push_back(&(*views)[at].normal);
        block_quiet = normal_a.size() == normal_b.size() &&
                      std::equal(normal_a.begin(), normal_a.end(), normal_b.begin(), [](const std::string* x, const std::string* y) { return *x == *y; });
        for (const auto at : removed_at)
          if (block_quiet || (*views)[at].absent) detail.lines[at].flags |= kLineUnimportant;
        for (const auto at : added_at)
          if (block_quiet || (*views)[at].absent) detail.lines[at].flags |= kLineUnimportant;
      }
      if (!removed.empty() && !added.empty()) {
        Ids ids;
        for (auto& line : removed) prepare(line, ids, options);
        for (auto& line : added) prepare(line, ids, options);
        const size_t cells = removed.size() * added.size();
        const bool   cheap = cells > options.block_cells || spent + cells > options.document_cells;
        detail.cheap       = detail.cheap || cheap;
        spent             += pair_block(removed, added, cheap, options);
        for (size_t r = 0; r < removed.size(); ++r) {
          if (removed[r].pair < 0) continue;
          const auto a_at = removed_at[r], b_at = added_at[size_t(removed[r].pair)];
          auto&      a = removed[r];
          auto&      b = added[size_t(a.pair)];
          detail.lines[a_at].pair = int32_t(b_at);
          detail.lines[b_at].pair = int32_t(a_at);
          auto diff = diff_prepared(a, b, options, keep_a, keep_b);
          // Under rules a pair is unimportant when all its changes are.
          if (set && !diff.too_changed && classify(diff.changes, a.text, b.text, *a.view, *b.view, *set)) {
            detail.lines[a_at].flags |= kLineUnimportant;
            detail.lines[b_at].flags |= kLineUnimportant;
          }
          for (const auto& c : diff.changes) {
            const uint8_t flags = uint8_t((c.whitespace ? kMarkWhitespace : 0) | (c.unimportant || block_quiet ? kMarkUnimportant : 0));
            if (c.a_length) marks.push_back({a_at, DiffRun{c.a_start, c.a_length, 0, flags}});
            if (c.b_length) marks.push_back({b_at, DiffRun{c.b_start, c.b_length, 0, flags}});
          }
        }
      }
      for (const auto at : removed_at) quiet += detail.lines[at].flags & kLineUnimportant;
      for (const auto at : added_at) quiet += detail.lines[at].flags & kLineUnimportant;
    }
    base += lines.size();
  }
  detail.unimportant_only = set && changed > 0 && quiet == changed;
  std::stable_sort(marks.begin(), marks.end(), [](const auto& x, const auto& y) {
    return x.first != y.first ? x.first < y.first : x.second.start < y.second.start;
  });
  detail.runs.reserve(marks.size());
  for (size_t k = 0; k < marks.size();) {
    size_t end = k;
    while (end < marks.size() && marks[end].first == marks[k].first) ++end;
    // A line can't list more marks than its count holds; such a line (a huge one whose spaces all changed) gets none.
    if (end - k <= 0xFFFF) {
      auto& line     = detail.lines[marks[k].first];
      line.run_start = uint32_t(detail.runs.size());
      line.marks     = uint16_t(end - k);
      for (size_t m = k; m < end; ++m) detail.runs.push_back(marks[m].second);
    }
    k = end;
  }
  return detail;
}

}  // namespace fcgit
