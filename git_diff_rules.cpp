#include "git_diff_rules.hpp"

#include <algorithm>
#include <atomic>
#include <boost/regex.hpp>
#include <chrono>
#include <locale>

#include "syntax.hpp"

namespace fcgit {

class CompiledRules {
 public:
  struct Pattern {
    boost::regex              re;
    bool                      ok = true;
    std::string               message;
    int                       position = -1;
    mutable std::atomic<bool> off{false};  // It made the engine give up; off until the rules change.
  };
  struct Set {
    DiffRuleSet                           rules;
    std::vector<std::unique_ptr<Pattern>> text, lines;
  };
  std::vector<Set> sets;
};

namespace {

using Clock = std::chrono::steady_clock;
// A document spends at most this long in patterns; then they stop for the rest of it.
constexpr auto   kPatternBudget = std::chrono::milliseconds(100);
// Longer lines aren't run through patterns (the regular expression engine's own bound is loose on long lines).
constexpr size_t kPatternLine   = 10000;

char lower(char c) { return c >= 'A' && c <= 'Z' ? char(c - 'A' + 'a') : c; }
bool is_ws(char c) { return c == ' ' || c == '\t' || c == '\r'; }

// The first sentence of Boost's message ("Unmatched [ … declaration.  The error occurred while parsing …").
std::string first_sentence(std::string text) {
  if (const auto stop = text.find(". "); stop != std::string::npos) text.resize(stop + 1);
  return text;
}

std::unique_ptr<CompiledRules::Pattern> compile(const std::string& source) {
  auto pattern = std::make_unique<CompiledRules::Pattern>();
  try {
    pattern->re.imbue(std::locale::classic());
    pattern->re.assign(source, boost::regex::perl);
  } catch (const boost::regex_error& e) {
    pattern->ok       = false;
    pattern->message  = first_sentence(e.what());
    pattern->position = int(e.position());
  } catch (const std::exception& e) {
    pattern->ok      = false;
    pattern->message = first_sentence(e.what());
  }
  return pattern;
}

// '*' any run of characters, '?' one; letters in any case.
bool glob(std::string_view mask, std::string_view text) {
  size_t m = 0, t = 0, star = std::string_view::npos, resume = 0;
  while (t < text.size()) {
    if (m < mask.size() && (mask[m] == '?' || lower(mask[m]) == lower(text[t]))) {
      ++m;
      ++t;
    } else if (m < mask.size() && mask[m] == '*') {
      star   = m++;
      resume = t;
    } else if (star != std::string_view::npos) {
      m = star + 1;
      t = ++resume;
    } else {
      return false;
    }
  }
  while (m < mask.size() && mask[m] == '*') ++m;
  return m == mask.size();
}

// What runs patterns in one document: the clock, and whether they stopped.
struct Budget {
  Clock::time_point deadline = Clock::now() + kPatternBudget;
  bool              stopped  = false;
  bool              gave_up  = false;  // A pattern was switched off.
  bool              usable() {
    if (!stopped && Clock::now() > deadline) stopped = true;
    return !stopped;
  }
};

// Runs a pattern on a line; false when it made the engine give up (it is then switched off).
template <class Body>
bool guarded(const CompiledRules::Pattern& pattern, Budget& budget, Body body) {
  if (!pattern.ok || pattern.off.load()) return true;
  try {
    body(pattern.re);
    return true;
  } catch (const std::runtime_error&) {
    pattern.off.store(true);
    budget.gave_up = true;
    return false;
  }
}

// Matches of a pattern in a line, widened to whole UTF-8 characters.
void matches(const boost::regex& re, std::string_view line, std::vector<std::pair<uint32_t, uint32_t>>& out) {
  const char* const        begin = line.data();
  const char* const        end   = begin + line.size();
  const char*              at    = begin;
  boost::match_flag_type   flags = boost::match_default;
  boost::cmatch            m;
  while (at <= end && boost::regex_search(at, end, m, re, flags)) {
    flags |= boost::match_prev_avail;
    if (m.length(0) == 0) {
      if (m[0].second >= end) break;
      at = m[0].second + 1;
      continue;
    }
    size_t from = size_t(m[0].first - begin), to = size_t(m[0].second - begin);
    while (from > 0 && (uint8_t(line[from]) & 0xC0) == 0x80) --from;
    while (to < line.size() && (uint8_t(line[to]) & 0xC0) == 0x80) ++to;
    out.push_back({uint32_t(from), uint32_t(to)});
    at = begin + to;
  }
}

// How one rule set sees one line, with the comment runs it may take out (spec 8.3).
LineView view_of(std::string_view text, const std::vector<std::pair<uint32_t, uint32_t>>& comments, const CompiledRules::Set& set, Budget& budget) {
  const auto& rules = set.rules;
  LineView    view;
  auto        line = text;
  // 1. With "line ends", a trailing CR is not part of the line.
  if (rules.line_ends && !line.empty() && line.back() == '\r') line.remove_suffix(1);
  const bool patterns = line.size() <= kPatternLine;
  // 2. A line a "lines matching" pattern finds is left out whole.
  if (patterns)
    for (const auto& pattern : set.lines) {
      if (!budget.usable()) break;
      bool found = false;
      guarded(*pattern, budget, [&](const boost::regex& re) { found = boost::regex_search(line.begin(), line.end(), re); });
      if (found) {
        view.absent = true;
        return view;
      }
    }
  // 3. What is taken out: comments, and the matches of "text matching" patterns.
  for (const auto& [a, b] : comments)
    if (a < line.size()) view.ignored.push_back({a, std::min<uint32_t>(b, uint32_t(line.size()))});
  if (patterns)
    for (const auto& pattern : set.text) {
      if (!budget.usable()) break;
      guarded(*pattern, budget, [&](const boost::regex& re) { matches(re, line, view.ignored); });
    }
  std::sort(view.ignored.begin(), view.ignored.end());
  std::vector<std::pair<uint32_t, uint32_t>> merged;
  for (const auto& r : view.ignored) {
    if (!merged.empty() && r.first <= merged.back().second) merged.back().second = std::max(merged.back().second, r.second);
    else merged.push_back(r);
  }
  view.ignored = std::move(merged);
  // 4. The normal form: what is left, one space where something was taken out between other text (none at either end), then
  //    whitespace and letters as the rules say.
  std::string left;
  left.reserve(line.size());
  bool   gap = false;
  size_t at  = 0;
  for (const auto& [a, b] : view.ignored) {
    for (; at < a; ++at) {
      if (gap && !is_ws(line[at])) {
        if (!left.empty()) left += ' ';
        gap = false;
      }
      if (!gap) left += line[at];
    }
    while (!left.empty() && is_ws(left.back())) left.pop_back();
    gap = true;
    at  = std::max<size_t>(at, b);
  }
  for (; at < line.size(); ++at) {
    if (gap && !is_ws(line[at])) {
      if (!left.empty()) left += ' ';
      gap = false;
    }
    if (!gap) left += line[at];
  }
  size_t first = 0, last = left.size();
  while (first < last && is_ws(left[first])) ++first;
  while (last > first && is_ws(left[last - 1])) --last;
  std::string& out = view.normal;
  if (!rules.leading && !rules.all_space) out.append(left, 0, first);
  for (size_t i = first; i < last;) {
    if (is_ws(left[i])) {
      size_t j = i;
      while (j < last && is_ws(left[j])) ++j;
      if (!rules.all_space) {
        if (rules.amount) out += ' ';
        else out.append(left, i, j - i);
      }
      i = j;
    } else {
      out += rules.letter_case ? lower(left[i]) : left[i];
      ++i;
    }
  }
  if (!rules.trailing && !rules.all_space) out.append(left, last, std::string::npos);
  // 5. Nothing left: the line is left out when something was taken out of it, or with "blank lines".
  if (first == last && (!view.ignored.empty() || rules.blank_lines)) view.absent = true;
  // The key pairing compares: the whole text, ignored bytes as spaces, letters folded.
  if (!view.ignored.empty() || rules.letter_case) {
    view.key.assign(text);
    for (const auto& [a, b] : view.ignored) std::fill(view.key.begin() + a, view.key.begin() + b, ' ');
    if (rules.letter_case) std::transform(view.key.begin(), view.key.end(), view.key.begin(), lower);
  }
  return view;
}

// A line's comment runs, from its side's tokens.
std::vector<std::pair<uint32_t, uint32_t>> comment_runs(const fcsyntax::Tokens* tokens, int number) {
  std::vector<std::pair<uint32_t, uint32_t>> out;
  if (!tokens || number < 1 || size_t(number) > tokens->lines()) return out;
  for (auto r = tokens->line_first[size_t(number) - 1]; r < tokens->line_first[size_t(number)]; ++r) {
    const auto& run = tokens->runs[r];
    if (run.category == fcsyntax::Category::Comment) out.push_back({run.start, run.start + run.length});
  }
  return out;
}

// The state a line starts in (one past the last line: the end).
uint32_t state_at(const fcsyntax::Tokens& tokens, int number) {
  if (tokens.line_state.empty()) return 0;
  return tokens.line_state[std::min<size_t>(size_t(std::max(number, 1)) - 1, tokens.line_state.size() - 1)];
}

}  // namespace

std::shared_ptr<CompiledRules> compile_rules(const std::vector<DiffRuleSet>& sets) {
  auto out = std::make_shared<CompiledRules>();
  for (const auto& rules : sets) {
    CompiledRules::Set set;
    set.rules = rules;
    for (const auto& p : rules.text_patterns) set.text.push_back(compile(p));
    for (const auto& p : rules.line_patterns) set.lines.push_back(compile(p));
    out->sets.push_back(std::move(set));
  }
  return out;
}

std::vector<PatternState> pattern_states(const CompiledRules& rules) {
  std::vector<PatternState> out;
  for (size_t s = 0; s < rules.sets.size(); ++s)
    for (int line = 0; line < 2; ++line) {
      const auto& list = line ? rules.sets[s].lines : rules.sets[s].text;
      for (size_t i = 0; i < list.size(); ++i)
        out.push_back({s, i, line == 1, list[i]->ok, list[i]->off.load(), list[i]->message, list[i]->position});
    }
  return out;
}

bool mask_matches(std::string_view masks, std::string_view path) {
  const auto slash = path.rfind('/');
  const auto name  = slash == std::string_view::npos ? path : path.substr(slash + 1);
  size_t     start = 0;
  while (start <= masks.size()) {
    auto stop = masks.find_first_of(";,", start);
    if (stop == std::string_view::npos) stop = masks.size();
    auto mask = masks.substr(start, stop - start);
    while (!mask.empty() && mask.front() == ' ') mask.remove_prefix(1);
    while (!mask.empty() && mask.back() == ' ') mask.remove_suffix(1);
    if (!mask.empty() && glob(mask, mask.find('/') != std::string_view::npos ? path : name)) return true;
    start = stop + 1;
  }
  return false;
}

const DiffRuleSet* rule_set_for(const CompiledRules& rules, std::string_view path, size_t* index) {
  for (size_t s = 0; s < rules.sets.size(); ++s) {
    const auto& set     = rules.sets[s].rules;
    bool        matched = set.masks.empty();
    for (const auto& mask : set.masks) matched = matched || mask_matches(mask, path);
    if (!matched) continue;
    if (index) *index = s;
    return set.any() ? &set : nullptr;
  }
  return nullptr;
}

std::vector<LineView> rule_views(const CompiledRules& rules, size_t set_index, const DiffFile& file, const fcsyntax::Tokens* old_tokens,
                                 const fcsyntax::Tokens* new_tokens, std::string& note) {
  std::vector<LineView> views;
  if (set_index >= rules.sets.size()) return views;
  const auto& set = rules.sets[set_index];
  size_t      total = 0;
  for (const auto& hunk : file.hunks) total += hunk.lines.size();
  views.resize(total);
  Budget budget;
  size_t base = 0;
  for (const auto& hunk : file.hunks) {
    const auto& lines    = hunk.lines;
    int         old_next = hunk.old_count == 0 ? hunk.old_start + 1 : hunk.old_start;
    int         new_next = hunk.new_count == 0 ? hunk.new_start + 1 : hunk.new_start;
    size_t      i        = 0;
    while (i < lines.size()) {
      if (lines[i].kind == DiffLine::Kind::Context) {
        ++old_next;
        ++new_next;
        ++i;
        continue;
      }
      if (lines[i].kind == DiffLine::Kind::NoNewline) {
        ++i;
        continue;
      }
      // A block: the changed lines between two context lines.
      const size_t from = i;
      int          removed = 0, added = 0;
      for (; i < lines.size() && lines[i].kind != DiffLine::Kind::Context; ++i) {
        removed += lines[i].kind == DiffLine::Kind::Removed;
        added += lines[i].kind == DiffLine::Kind::Added;
      }
      // Comments count as taken out only where the block leaves the lines around it as they were: the state at its first line
      // and after its last is the same in the old and in the new text. Otherwise (code commented out with /* and */ lines) its
      // comments are compared as text.
      const bool comments = set.rules.comments && old_tokens && new_tokens && state_at(*old_tokens, old_next) == state_at(*new_tokens, new_next) &&
                            state_at(*old_tokens, old_next + removed) == state_at(*new_tokens, new_next + added);
      for (size_t k = from; k < i; ++k) {
        const auto& line = lines[k];
        if (line.kind == DiffLine::Kind::NoNewline) continue;
        const bool removed_line = line.kind == DiffLine::Kind::Removed;
        const auto runs = comments ? comment_runs(removed_line ? old_tokens : new_tokens, removed_line ? line.old_line : line.new_line)
                                   : std::vector<std::pair<uint32_t, uint32_t>>{};
        views[base + k] = view_of(line.text, runs, set, budget);
      }
      old_next += removed;
      new_next += added;
    }
    base += lines.size();
  }
  if (budget.gave_up) note = "A pattern of the diff rules made matching give up; it is switched off until the rules change";
  else if (budget.stopped) note = "The patterns of the diff rules took too long and were stopped for this diff";
  return views;
}

PatternCheck check_pattern(const std::string& pattern, const std::string& sample) {
  PatternCheck out;
  auto         compiled = compile(pattern);
  out.ok                = compiled->ok;
  out.message           = compiled->message;
  out.position          = compiled->position;
  if (!out.ok) return out;
  Budget budget;
  if (!guarded(*compiled, budget, [&](const boost::regex& re) { matches(re, std::string_view(sample).substr(0, kPatternLine), out.ranges); })) {
    out.ok      = false;
    out.message = "Matching gives up on this pattern: it would be switched off";
  }
  return out;
}

}  // namespace fcgit
