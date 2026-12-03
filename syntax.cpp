#include "syntax.hpp"

#include <algorithm>
#include <boost/json.hpp>
#include <cstring>
#include <mutex>
#include <stdexcept>

#include "syntax_definitions.hpp"

namespace fcsyntax {

const char* category_name(Category c) {
  static const char* names[] = {"plain", "comment", "string", "number", "keyword", "type", "function", "constant", "preprocessor", "variable"};
  return int(c) < int(Category::Count) ? names[int(c)] : "plain";
}

void Language::prepare() {
  for (int c = 0; c < 256; ++c) {
    const bool alpha = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c >= 0x80;
    ident_start[c]   = alpha || identifier_start.find(char(c)) != std::string::npos;
    ident_char[c]    = alpha || (c >= '0' && c <= '9') || identifier_chars.find(char(c)) != std::string::npos;
    starters[c].clear();
  }
  auto add = [&](const std::string& text, uint8_t kind, size_t index) {
    if (!text.empty()) starters[uint8_t(text[0])].push_back({kind, uint16_t(index)});
  };
  // Within one first byte: comments and strings as listed (longer openings first), then line comments, then the rest.
  for (size_t i = 0; i < delimited.size(); ++i) {
    // A delimiter chosen where it starts, without a prefix, starts at the delimiter's characters (Swift's #"…"#).
    if (delimited[i].dynamic && delimited[i].prefix.empty()) {
      for (char d : delimited[i].delimiter_chars) starters[uint8_t(d)].push_back({1, uint16_t(i)});
    } else {
      add(delimited[i].prefix, 1, i);
    }
  }
  for (size_t i = 0; i < line_comments.size(); ++i) add(line_comments[i].text, 0, i);
  add(preprocessor, 2, 0);
  for (size_t i = 0; i < attributes.size(); ++i) add(attributes[i], 3, i);
  add(variable, 4, 0);
  if (heredoc) add("<", 5, 0);
  if (regex_literals) add("/", 6, 0);
}

namespace {

bool starts(std::string_view text, size_t at, std::string_view what) {
  return at <= text.size() && what.size() <= text.size() - at && std::memcmp(text.data() + at, what.data(), what.size()) == 0;
}
bool is_space(char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\f' || c == '\v'; }
bool is_digit(char c) { return c >= '0' && c <= '9'; }
bool is_alnum(char c) { return is_digit(c) || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }
char lower(char c) { return c >= 'A' && c <= 'Z' ? char(c - 'A' + 'a') : c; }
bool same_ignoring_case(std::string_view a, std::string_view b) {
  if (a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); ++i)
    if (lower(a[i]) != lower(b[i])) return false;
  return true;
}

// What a line starts inside of: a stack of frames; empty is plain code. A string or comment that began on an earlier line is
// a frame; code inside a string's interpolation ("\(…)", "${…}", "$(…)") is a frame on top of it, so quotes in it are strings
// of their own and its closing bracket returns to the string.
constexpr int    kHeredoc = -2, kCode = -3;
constexpr size_t kDeepest = 8;
struct Frame {
  int         rule  = -1;  // In Language::delimited; kHeredoc; kCode.
  int         depth = 0;   // Nested comments: how deep. Code: open brackets of the interpolation's kind.
  std::string delimiter;   // The delimiter chosen where it started, or the heredoc's word.
  bool        strip_tabs = false;
  char        open = 0, shut = 0;  // Code: the interpolation's brackets.
};
uint32_t signature(const std::vector<Frame>& stack) {
  if (stack.empty()) return 0;
  uint32_t h = 2166136261u;
  for (const auto& f : stack) {
    h = (h ^ uint32_t(f.rule + 5)) * 16777619u;
    h = (h ^ uint32_t(f.depth)) * 16777619u;
    for (char c : f.delimiter) h = (h ^ uint8_t(c)) * 16777619u;
  }
  return h | 1u;
}

class Tokenizer {
 public:
  Tokenizer(const Language& language, std::string_view text) : _lang(language), _text(text) {}

  Tokens run() {
    _out.runs.reserve(_text.size() / 12);
    _out.line_first.reserve(_text.size() / 30 + 2);
    _out.line_state.reserve(_text.size() / 30 + 2);
    while (_begin <= _text.size()) {
      const size_t nl = _text.find('\n', _begin);
      _end            = nl == std::string_view::npos ? _text.size() : nl;
      // No line after a final newline.
      if (_begin == _text.size() && _begin != 0 && _text.back() == '\n') break;
      _line = _text.substr(0, _end);
      _out.line_first.push_back(uint32_t(_out.runs.size()));
      _out.line_state.push_back(signature(_stack));
      _quiet = _end - _begin > kLongLine;
      line();
      if (nl == std::string_view::npos) break;
      _begin = nl + 1;
    }
    _out.line_first.push_back(uint32_t(_out.runs.size()));
    _out.line_state.push_back(signature(_stack));
    return std::move(_out);
  }

 private:
  enum Stop { Closed, Interpolation, LineEnd };
  struct Pending {
    std::string word;
    bool        strip_tabs;
  };

  const Language&      _lang;
  std::string_view     _text, _line;  // _line: the text up to this line's end, so a search can't run past it.
  size_t               _begin = 0, _end = 0;
  bool                 _quiet = false;
  std::vector<Frame>   _stack;
  std::vector<Pending> _heredocs;  // Opened on this line; their text starts on the next.
  Tokens               _out;

  void emit(size_t from, size_t to, Category category) {
    if (to <= from || category == Category::Plain || _quiet) return;
    const auto start = uint32_t(from - _begin), length = uint32_t(to - from);
    auto&      runs  = _out.runs;
    if (runs.size() > _out.line_first.back() && runs.back().category == category && runs.back().start + runs.back().length == start) {
      runs.back().length += length;
      return;
    }
    runs.push_back({start, length, category});
  }

  void push(Frame frame) {
    if (_stack.size() < kDeepest) _stack.push_back(std::move(frame));
  }

  void next_heredoc() {
    if (_heredocs.empty()) return;
    Frame frame;
    frame.rule       = kHeredoc;
    frame.delimiter  = _heredocs.front().word;
    frame.strip_tabs = _heredocs.front().strip_tabs;
    _heredocs.erase(_heredocs.begin());
    push(std::move(frame));
  }

  // Scans inside a string or comment from `at` to the line's end; `at` ends after the closing sequence, after an
  // interpolation's opening, or at the line's end.
  Stop scan_inside(const Delimited& rule, Frame& frame, size_t& at, bool at_line_start) {
    if (rule.dynamic) {
      const std::string closing = rule.close + frame.delimiter + rule.suffix;
      const auto        found   = _line.find(closing, at);
      if (found == std::string_view::npos) {
        at = _end;
        return LineEnd;
      }
      at = found + closing.size();
      return Closed;
    }
    if (rule.close_line_start) {
      size_t i = at;
      while (i < _end && is_space(_text[i])) ++i;
      const bool closes = at_line_start && starts(_line, i, rule.close);
      at                = _end;
      return closes ? Closed : LineEnd;
    }
    const char first = rule.close.empty() ? 0 : rule.close[0];
    for (size_t i = at; i < _end;) {
      const char c = _text[i];
      // An interpolation before an escape: "\(" in Swift starts code, it doesn't escape the bracket.
      for (const auto& opener : rule.interpolations)
        if (c == opener[0] && starts(_line, i, opener)) {
          at = i + opener.size();
          return Interpolation;
        }
      if (rule.escape && c == rule.escape) {
        i += 2;
        continue;
      }
      if (c == first && starts(_line, i, rule.close)) {
        i += rule.close.size();
        if (--frame.depth <= 0) {
          at = i;
          return Closed;
        }
        continue;
      }
      if (rule.nested && starts(_line, i, rule.prefix)) {
        ++frame.depth;
        i += rule.prefix.size();
        continue;
      }
      ++i;
    }
    at = _end;
    return LineEnd;
  }

  // Continues the string or comment on top of the stack from `pos`; at an interpolation a code frame goes on top of it.
  void continue_delimited(size_t& pos, bool at_line_start) {
    Frame&      frame = _stack.back();
    const auto& rule  = _lang.delimited[size_t(frame.rule)];
    size_t      at    = pos;
    const auto  why   = scan_inside(rule, frame, at, at_line_start);
    emit(pos, std::min(at, _end), rule.category);
    pos = std::min(at, _end);
    if (why == Closed) {
      _stack.pop_back();
    } else if (why == Interpolation) {
      Frame code;
      code.rule = kCode;
      code.open = _text[at - 1];
      code.shut = code.open == '(' ? ')' : '}';
      push(std::move(code));
    } else if (!rule.multiline) {
      // A string that must end on its line ends here, with what was opened inside it.
      _stack.pop_back();
    }
  }

  void line() {
    size_t pos = _begin;
    // "#!" on the first line is a comment in every language.
    if (_begin == 0 && _end >= 2 && _text[0] == '#' && _text[1] == '!') {
      emit(0, _end, Category::Comment);
      pos = _end;
    }
    // The line starts inside a heredoc.
    if (!_stack.empty() && _stack.back().rule == kHeredoc) {
      Frame& frame = _stack.back();
      size_t from  = pos;
      if (frame.strip_tabs)
        while (from < _end && _text[from] == '\t') ++from;
      size_t to = _end;
      if (to > from && _text[to - 1] == '\r') --to;
      const bool last = _text.substr(from, to - from) == frame.delimiter;
      emit(pos, _end, Category::String);
      if (last) {
        _stack.pop_back();
        next_heredoc();
      }
      pos = _end;
    }
    bool blank = true;  // Only space before `pos` on this line.
    int  prev  = 0;     // The token before: 0 none or an operator, 1 a value (a name, a number, a closing bracket), 2 a keyword.
    while (pos < _end || (pos == _end && pos == _begin && !_stack.empty() && _stack.back().rule >= 0)) {
      if (!_stack.empty() && _stack.back().rule >= 0) {
        const size_t before = pos;
        continue_delimited(pos, blank);
        blank = false;
        prev  = 1;
        if (pos == before && pos >= _end) break;
        continue;
      }
      const char c = _text[pos];
      if (is_space(c)) {
        ++pos;
        continue;
      }
      const bool at_line_start = blank;
      blank                    = false;
      if (at_line_start && _stack.empty() && line_rule(pos)) break;
      // The closing bracket of the interpolation this code is in: back to the string.
      if (!_stack.empty() && _stack.back().rule == kCode) {
        Frame& code = _stack.back();
        if (c == code.open) {
          ++code.depth;
        } else if (c == code.shut) {
          if (code.depth == 0) {
            _stack.pop_back();
            const auto category = !_stack.empty() && _stack.back().rule >= 0 ? _lang.delimited[size_t(_stack.back().rule)].category : Category::Plain;
            emit(pos, pos + 1, category);
            ++pos;
            continue;
          }
          --code.depth;
        }
      }
      if (starter(pos, at_line_start, prev)) continue;
      if (_lang.ident_start[uint8_t(c)]) {
        word(pos, at_line_start, prev);
        continue;
      }
      if (_lang.numbers && (is_digit(c) || (c == '.' && pos + 1 < _end && is_digit(_text[pos + 1]) && prev != 1 && (pos == _begin || _text[pos - 1] != '.')))) {
        number(pos);
        prev = 1;
        continue;
      }
      prev = (c == ')' || c == ']' || c == '}') ? 1 : 0;
      ++pos;
    }
    // The line is over: strings that must end on their line end, with what was opened inside them.
    while (!_stack.empty()) {
      const Frame& top = _stack.back();
      if (top.rule >= 0 && _lang.delimited[size_t(top.rule)].multiline) break;
      if (top.rule == kHeredoc) break;
      if (top.rule == kCode && _stack.size() >= 2) {
        // Code inside an interpolation stays open only when its string may span lines.
        const auto& below = _stack[_stack.size() - 2];
        if (below.rule >= 0 && _lang.delimited[size_t(below.rule)].multiline) break;
      }
      _stack.pop_back();
    }
    if (_stack.empty()) next_heredoc();
  }

  bool line_rule(size_t& pos) {
    for (const auto& rule : _lang.line_rules) {
      if (!starts(_line, pos, rule.prefix)) continue;
      if (rule.need_space) {
        size_t i = pos;
        while (i < _end && _text[i] == rule.prefix[0]) ++i;
        if (i < _end && _text[i] != ' ') continue;
      }
      emit(pos, _end, rule.category);
      pos = _end;
      return true;
    }
    return false;
  }

  // Comments, strings, directives, attributes, variables, heredocs and regular expressions that start at `pos`.
  bool starter(size_t& pos, bool at_line_start, int& prev) {
    for (const auto& s : _lang.starters[uint8_t(_text[pos])]) {
      switch (s.kind) {
      case 0: {
        const auto& lc = _lang.line_comments[s.index];
        if (!starts(_line, pos, lc.text) || (lc.line_start && !at_line_start)) break;
        if (lc.word_start && pos > _begin) {
          const char b = _text[pos - 1];
          if (!is_space(b) && b != ';' && b != '(' && b != '|' && b != '&') break;
        }
        emit(pos, _end, Category::Comment);
        pos = _end;
        return true;
      }
      case 1:
        if (delimited(pos, s.index, at_line_start)) {
          prev = 1;
          return true;
        }
        break;
      case 2:
        if (directive(pos, at_line_start)) return true;
        break;
      case 3: {
        // "@name", "#[name", "#![name": the mark and the name; what follows is ordinary code.
        const auto& prefix = _lang.attributes[s.index];
        if (!starts(_line, pos, prefix)) break;
        const size_t from = pos + prefix.size();
        size_t       stop = from;
        while (stop < _end && (_lang.ident_char[uint8_t(_text[stop])] || _text[stop] == '.' || (_text[stop] == ':' && stop + 1 < _end && _text[stop + 1] == ':'))) ++stop;
        if (stop == from) break;
        emit(pos, stop, Category::Preprocessor);
        pos  = stop;
        prev = 1;
        return true;
      }
      case 4:
        if (variable(pos)) {
          prev = 1;
          return true;
        }
        break;
      case 5:
        if (heredoc(pos)) return true;
        break;
      case 6:
        if (regex(pos, prev)) {
          prev = 1;
          return true;
        }
        break;
      default: break;
      }
    }
    return false;
  }

  bool delimited(size_t& pos, size_t index, bool at_line_start) {
    const auto& rule = _lang.delimited[index];
    if (!starts(_line, pos, rule.prefix) || (rule.line_start && !at_line_start)) return false;
    if (rule.word_start && pos > _begin && (is_alnum(_text[pos - 1]) || uint8_t(_text[pos - 1]) >= 0x80)) return false;
    size_t      inside = pos + rule.prefix.size();
    std::string delimiter;
    if (rule.dynamic) {
      size_t i = inside;
      if (!rule.delimiter_chars.empty()) {
        while (i < _end && int(i - inside) < rule.delimiter_max && rule.delimiter_chars.find(_text[i]) != std::string::npos) ++i;
      } else {
        while (i < _end && int(i - inside) < rule.delimiter_max && !starts(_line, i, rule.open) && rule.delimiter_except.find(_text[i]) == std::string::npos) ++i;
      }
      if (int(i - inside) < rule.delimiter_min || !starts(_line, i, rule.open)) return false;
      delimiter = std::string(_text.substr(inside, i - inside));
      inside    = i + rule.open.size();
    }
    if (rule.closed_on_line) {
      const std::string closing = rule.dynamic ? rule.close + delimiter + rule.suffix : rule.close;
      if (closing.empty() || _line.find(closing, inside) == std::string_view::npos) return false;
    }
    if (rule.char_literal) {
      // 'x', '\n', '\u{1F600}': one character or one escape; otherwise the quote is something else (a lifetime, an apostrophe).
      size_t i = inside;
      if (i < _end && _text[i] == rule.escape) {
        i += 2;
        while (i < _end && i - inside < 12 && _text[i] != rule.close[0]) ++i;
      } else if (i < _end) {
        const auto b = uint8_t(_text[i]);
        i += b < 0x80 ? 1 : b < 0xE0 ? 2 : b < 0xF0 ? 3 : 4;
      }
      if (i >= _end || i == inside || !starts(_line, i, rule.close)) return false;
      emit(pos, i + rule.close.size(), rule.category);
      pos = i + rule.close.size();
      return true;
    }
    Frame frame;
    frame.rule      = int(index);
    frame.depth     = 1;
    frame.delimiter = std::move(delimiter);
    const size_t first_run = _out.runs.size();
    emit(pos, inside, rule.category);
    pos = std::min(inside, _end);
    _stack.push_back(std::move(frame));
    const size_t depth = _stack.size();
    if (rule.line_start && rule.close_line_start) {
      // A fence's opening line is all of it.
      emit(pos, _end, rule.category);
      pos = _end;
    } else {
      continue_delimited(pos, false);
    }
    // A string right before the key mark is a key (JSON).
    if (_stack.size() < depth && rule.category == Category::String && _lang.string_keys && !_lang.key_before.empty() && _out.runs.size() > first_run) {
      size_t k = pos;
      while (k < _end && _text[k] == ' ') ++k;
      if (k < _end && _lang.key_before.find(_text[k]) != std::string::npos) _out.runs.back().category = Category::Variable;
    }
    return true;
  }

  bool directive(size_t& pos, bool at_line_start) {
    if (!starts(_line, pos, _lang.preprocessor) || (_lang.preprocessor_line_start && !at_line_start)) return false;
    const size_t after = pos + _lang.preprocessor.size();
    size_t       word  = after;
    while (word < _end && is_space(_text[word])) ++word;
    size_t stop = word;
    while (stop < _end && is_alnum(_text[stop])) ++stop;
    if (stop == word) return false;  // A lone "#".
    if (!_lang.preprocessor_line_start && word != after) return false;
    emit(pos, stop, Category::Preprocessor);
    const auto name = _text.substr(word, stop - word);
    pos             = stop;
    if (_lang.include_strings && (name == "include" || name == "import" || name == "include_next")) {
      size_t lt = pos;
      while (lt < _end && is_space(_text[lt])) ++lt;
      if (lt < _end && _text[lt] == '<') {
        const auto gt = _line.find('>', lt);
        if (gt != std::string_view::npos) {
          emit(lt, gt + 1, Category::String);
          pos = gt + 1;
        }
      }
    }
    return true;
  }

  bool variable(size_t& pos) {
    const size_t from = pos + _lang.variable.size();
    size_t       stop = from;
    if (from < _end && (_text[from] == '{' || _text[from] == '(')) {
      const char open = _text[from], shut = open == '{' ? '}' : ')';
      if (open == '(' && _lang.heredoc) return false;  // A shell's $( ) runs a command; it's not a name.
      int    level = 0;
      size_t k     = from;
      for (; k < _end; ++k) {
        if (_text[k] == open) ++level;
        else if (_text[k] == shut && --level == 0) break;
      }
      if (k >= _end) return false;
      stop = k + 1;
    } else {
      while (stop < _end && (is_alnum(_text[stop]) || _text[stop] == '_')) ++stop;
      if (stop == from && from < _end && std::strchr("?#@*!$-", _text[from])) stop = from + 1;
      if (stop == from) return false;
    }
    emit(pos, stop, Category::Variable);
    pos = stop;
    return true;
  }

  // <<WORD, <<-WORD, <<'WORD', <<"WORD", <<~WORD: the text from the next line up to a line that is WORD.
  bool heredoc(size_t& pos) {
    if (!starts(_line, pos, "<<") || starts(_line, pos, "<<<")) return false;
    size_t i     = pos + 2;
    bool   strip = false;
    if (i < _end && (_text[i] == '-' || _text[i] == '~')) {
      strip = true;
      ++i;
    }
    while (i < _end && _text[i] == ' ') ++i;
    char quote = 0;
    if (i < _end && (_text[i] == '\'' || _text[i] == '"')) quote = _text[i++];
    else if (i < _end && _text[i] == '\\') ++i;
    const size_t word = i;
    while (i < _end && (is_alnum(_text[i]) || _text[i] == '_')) ++i;
    if (i == word || is_digit(_text[word])) return false;
    std::string name(_text.substr(word, i - word));
    if (quote) {
      if (i >= _end || _text[i] != quote) return false;
      ++i;
    }
    emit(pos, i, Category::String);
    _heredocs.push_back({std::move(name), strip});
    pos = i;
    return true;
  }

  // A regular expression where a value can't stand: after an operator, an opening bracket, a keyword, or nothing.
  bool regex(size_t& pos, int prev) {
    if (prev == 1 || pos + 1 >= _end) return false;
    const char next = _text[pos + 1];
    if (next == '/' || next == '*' || next == ' ' || next == '=') return false;
    size_t i        = pos + 1;
    bool   in_class = false, closed = false;
    while (i < _end) {
      const char r = _text[i];
      if (r == '\\') {
        i += 2;
        continue;
      }
      if (r == '[') in_class = true;
      else if (r == ']') in_class = false;
      else if (r == '/' && !in_class) {
        closed = true;
        ++i;
        break;
      }
      ++i;
    }
    if (!closed || i > _end) return false;
    while (i < _end && is_alnum(_text[i])) ++i;  // Flags.
    emit(pos, i, Category::String);
    pos = i;
    return true;
  }

  void word(size_t& pos, bool at_line_start, int& prev) {
    size_t stop = pos + 1;
    while (stop < _end && _lang.ident_char[uint8_t(_text[stop])]) ++stop;
    const auto word = _text.substr(pos, stop - pos);
    // A string prefix (r"…", f'…', b"…"): the string starts here, and its run joins this one.
    if (!_lang.string_prefixes.empty() && stop < _end && (_text[stop] == '"' || _text[stop] == '\'') && word.size() <= 3) {
      for (const auto& p : _lang.string_prefixes)
        if (same_ignoring_case(word, p)) {
          emit(pos, stop, Category::String);
          pos = stop;
          return;
        }
    }
    auto category = Category::Plain;
    if (!_lang.words.empty()) {
      if (_lang.ignore_case && word.size() < 48) {
        char folded[48];
        for (size_t i = 0; i < word.size(); ++i) folded[i] = lower(word[i]);
        if (auto at = _lang.words.find(std::string_view(folded, word.size())); at != _lang.words.end()) category = at->second;
      } else if (auto at = _lang.words.find(word); at != _lang.words.end()) {
        category = at->second;
      }
    }
    if (category == Category::Plain && at_line_start && !_lang.line_words.empty()) {
      if (_lang.ignore_case && word.size() < 48) {
        char folded[48];
        for (size_t i = 0; i < word.size(); ++i) folded[i] = lower(word[i]);
        if (auto at = _lang.line_words.find(std::string_view(folded, word.size())); at != _lang.line_words.end()) category = at->second;
      } else if (auto at = _lang.line_words.find(word); at != _lang.line_words.end()) {
        category = at->second;
      }
    }
    if (category == Category::Plain) {
      if (_lang.calls && stop < _end && _text[stop] == '(') {
        category = Category::Function;
      } else if (_lang.macro_calls && stop + 1 < _end && _text[stop] == '!' && (_text[stop + 1] == '(' || _text[stop + 1] == '[' || _text[stop + 1] == '{')) {
        category = Category::Function;
      } else if (!_lang.key_before.empty() && (at_line_start || after_key_mark(pos))) {
        size_t k = stop;
        while (k < _end && _text[k] == ' ') ++k;
        const bool marked = k < _end && _lang.key_before.find(_text[k]) != std::string::npos;
        const bool before = !_lang.key_not_before.empty() && _line.find_first_of(_lang.key_not_before, k) != std::string_view::npos;
        if (marked && !before) category = Category::Variable;
      }
    }
    if (category == Category::Plain) {
      bool upper = false, low = false, other = false;
      for (char w : word) {
        if (w >= 'A' && w <= 'Z') upper = true;
        else if (w >= 'a' && w <= 'z') low = true;
        else if (!(is_digit(w) || w == '_')) other = true;
      }
      if (_lang.caps_constants && upper && !low && !other && word.size() > 1) category = Category::Constant;
      else if (_lang.capitalized_types && word[0] >= 'A' && word[0] <= 'Z' && low) category = Category::Type;
      else
        for (const auto& suffix : _lang.type_suffixes)
          if (word.size() > suffix.size() && word.substr(word.size() - suffix.size()) == suffix) {
            category = Category::Type;
            break;
          }
    }
    emit(pos, stop, category);
    prev = category == Category::Keyword ? 2 : 1;
    pos  = stop;
  }

  // Whether the last thing before `pos` on this line, space aside, is one of key_after's characters.
  bool after_key_mark(size_t pos) const {
    if (_lang.key_after.empty()) return false;
    size_t k = pos;
    while (k > _begin && is_space(_text[k - 1])) --k;
    return k > _begin && _lang.key_after.find(_text[k - 1]) != std::string::npos;
  }

  void number(size_t& pos) {
    const char c    = _text[pos];
    size_t     stop = pos + 1;
    const bool hex  = c == '0' && stop < _end && (_text[stop] == 'x' || _text[stop] == 'X');
    while (stop < _end) {
      const char n = _text[stop];
      if (is_alnum(n) || n == '_') {
        ++stop;
        continue;
      }
      if (n == '.' && stop + 1 < _end && is_digit(_text[stop + 1])) {
        ++stop;
        continue;
      }
      if (_lang.number_separator && n == _lang.number_separator && stop + 1 < _end && is_alnum(_text[stop + 1])) {
        ++stop;
        continue;
      }
      const char before = _text[stop - 1];
      if ((n == '+' || n == '-') && ((!hex && (before == 'e' || before == 'E')) || (hex && (before == 'p' || before == 'P'))) && stop + 1 < _end && is_digit(_text[stop + 1])) {
        ++stop;
        continue;
      }
      break;
    }
    emit(pos, stop, Category::Number);
    pos = stop;
  }
};

Category category_from(std::string_view name) {
  for (int i = 0; i < int(Category::Count); ++i)
    if (name == category_name(Category(i))) return Category(i);
  return Category::Plain;
}

struct Registry {
  std::vector<Language>                         list;
  std::unordered_map<std::string, const Language*> by_extension, by_filename, by_shebang;
};

const Registry& registry() {
  static Registry       r;
  static std::once_flag once;
  std::call_once(once, [] {
    // A definition that doesn't parse is left out here; the syntax tests parse each one and fail on it.
    for (auto json : syntax_definitions) {
      try {
        r.list.push_back(parse_language(json));
      } catch (const std::exception&) {
      }
    }
    for (const auto& language : r.list) {
      for (const auto& e : language.extensions) r.by_extension.emplace(e, &language);
      for (const auto& f : language.filenames) r.by_filename.emplace(f, &language);
      for (const auto& s : language.shebangs) r.by_shebang.emplace(s, &language);
    }
  });
  return r;
}

}  // namespace

Tokens tokenize(const Language& language, std::string_view text) { return Tokenizer(language, text).run(); }

Language parse_language(std::string_view text) {
  namespace json = boost::json;
  const auto  value = json::parse(text);
  const auto& o     = value.as_object();
  auto        str   = [](const json::object& obj, const char* key, std::string fallback = {}) {
    const auto* p = obj.if_contains(key);
    return p && p->is_string() ? std::string(p->as_string()) : fallback;
  };
  auto flag = [](const json::object& obj, const char* key, bool fallback = false) {
    const auto* p = obj.if_contains(key);
    return p && p->is_bool() ? p->as_bool() : fallback;
  };
  auto num = [](const json::object& obj, const char* key, int fallback) {
    const auto* p = obj.if_contains(key);
    return p && p->is_int64() ? int(p->as_int64()) : fallback;
  };
  auto list = [](const json::object& obj, const char* key) {
    std::vector<std::string> out;
    if (const auto* p = obj.if_contains(key); p && p->is_array())
      for (const auto& item : p->as_array()) out.emplace_back(item.as_string());
    return out;
  };
  Language lang;
  lang.name = str(o, "name");
  if (lang.name.empty()) throw std::runtime_error("a language definition without a name");
  lang.extensions       = list(o, "extensions");
  lang.filenames        = list(o, "filenames");
  lang.shebangs         = list(o, "shebangs");
  lang.ignore_case      = flag(o, "ignore_case");
  lang.identifier_start = str(o, "identifier_start");
  lang.identifier_chars = str(o, "identifier_chars");
  if (const auto* p = o.if_contains("line_comments"))
    for (const auto& item : p->as_array()) {
      LineComment lc;
      if (item.is_string()) {
        lc.text = std::string(item.as_string());
      } else {
        lc.text       = str(item.as_object(), "text");
        lc.word_start = flag(item.as_object(), "word_start");
        lc.line_start = flag(item.as_object(), "line_start");
      }
      lang.line_comments.push_back(std::move(lc));
    }
  auto delimited = [&](const char* key, Category category) {
    const auto* p = o.if_contains(key);
    if (!p) return;
    for (const auto& item : p->as_array()) {
      const auto& d = item.as_object();
      Delimited   rule;
      rule.category = category;
      if (const auto* c = d.if_contains("category")) rule.category = category_from(c->as_string());
      rule.prefix = str(d, "open");
      rule.close  = str(d, "close");
      if (const auto* dynamic = d.if_contains("delimiter")) {
        const auto& dd        = dynamic->as_object();
        rule.dynamic          = true;
        rule.prefix           = str(d, "prefix");
        rule.open             = str(d, "open");
        rule.suffix           = str(d, "suffix");
        rule.delimiter_chars  = str(dd, "chars");
        rule.delimiter_except = str(dd, "except");
        rule.delimiter_min    = num(dd, "min", 0);
        rule.delimiter_max    = num(dd, "max", 64);
      }
      const auto escape     = str(d, "escape");
      rule.escape           = escape.empty() ? 0 : escape[0];
      rule.multiline        = flag(d, "multiline");
      rule.nested           = flag(d, "nested");
      rule.char_literal     = flag(d, "char");
      rule.line_start       = flag(d, "line_start");
      rule.word_start       = flag(d, "word_start");
      rule.interpolations   = list(d, "interpolation");
      rule.close_line_start = flag(d, "close_line_start");
      rule.closed_on_line   = flag(d, "closed_on_line");
      // A delimiter chosen where it starts may be the whole opening and closing (Markdown's `…`, ``…``).
      const bool closes = !rule.close.empty() || rule.close_line_start || (rule.dynamic && (!rule.suffix.empty() || rule.delimiter_min > 0));
      if ((rule.prefix.empty() && !rule.dynamic) || !closes) throw std::runtime_error(lang.name + ": a comment or string without its opening or closing");
      lang.delimited.push_back(std::move(rule));
    }
  };
  delimited("block_comments", Category::Comment);
  delimited("strings", Category::String);
  if (const auto* p = o.if_contains("line_rules"))
    for (const auto& item : p->as_array()) {
      const auto& d = item.as_object();
      lang.line_rules.push_back({str(d, "prefix"), category_from(str(d, "category", "keyword")), flag(d, "need_space")});
    }
  if (const auto* p = o.if_contains("numbers")) {
    if (p->is_bool()) {
      lang.numbers = p->as_bool();
    } else {
      const auto separator  = str(p->as_object(), "separator");
      lang.number_separator = separator.empty() ? 0 : separator[0];
    }
  }
  if (const auto* p = o.if_contains("preprocessor")) {
    const auto& d                = p->as_object();
    lang.preprocessor            = str(d, "prefix");
    lang.preprocessor_line_start = flag(d, "line_start", true);
    lang.include_strings         = flag(d, "include_strings");
  }
  lang.attributes      = list(o, "attributes");
  lang.variable        = str(o, "variable");
  lang.string_prefixes = list(o, "string_prefixes");
  lang.type_suffixes   = list(o, "type_suffixes");
  lang.key_before      = str(o, "key_before");
  lang.key_after       = str(o, "key_after");
  lang.key_not_before  = str(o, "key_not_before");
  lang.string_keys     = flag(o, "string_keys");
  if (const auto* p = o.if_contains("heuristics")) {
    const auto& d          = p->as_object();
    lang.calls             = flag(d, "calls");
    lang.macro_calls       = flag(d, "macro_calls");
    lang.capitalized_types = flag(d, "capitalized_types");
    lang.caps_constants    = flag(d, "caps_constants");
  }
  lang.heredoc        = flag(o, "heredoc");
  lang.regex_literals = flag(o, "regex_literals");
  auto words          = [&](const char* key, Category category) {
    for (auto w : list(o, key)) {
      if (lang.ignore_case) std::transform(w.begin(), w.end(), w.begin(), lower);
      lang.words.emplace(std::move(w), category);
    }
  };
  words("keywords", Category::Keyword);
  for (auto w : list(o, "line_keywords")) {
    if (lang.ignore_case) std::transform(w.begin(), w.end(), w.begin(), lower);
    lang.line_words.emplace(std::move(w), Category::Keyword);
  }
  words("types", Category::Type);
  words("constants", Category::Constant);
  words("functions", Category::Function);
  lang.prepare();
  return lang;
}

const std::vector<Language>& languages() { return registry().list; }

const Language* language_named(std::string_view name) {
  for (const auto& language : registry().list)
    if (same_ignoring_case(language.name, name)) return &language;
  return nullptr;
}

const Language* language_for(std::string_view path, std::string_view first_line) {
  const auto& r     = registry();
  const auto  slash = path.rfind('/');
  std::string name(slash == std::string_view::npos ? path : path.substr(slash + 1));
  if (auto at = r.by_filename.find(name); at != r.by_filename.end()) return at->second;
  if (const auto dot = name.rfind('.'); dot != std::string::npos && dot + 1 < name.size()) {
    std::string extension = name.substr(dot + 1);
    std::transform(extension.begin(), extension.end(), extension.begin(), lower);
    if (auto at = r.by_extension.find(extension); at != r.by_extension.end()) return at->second;
  }
  if (first_line.substr(0, 2) == "#!") {
    // "#!/usr/bin/env -S python3 -u" is python; "#!/bin/bash" is bash; a version at the end goes ("python3.12").
    std::string_view rest = first_line.substr(2);
    std::string      program;
    while (!rest.empty()) {
      const auto from = rest.find_first_not_of(" \t\r");
      if (from == std::string_view::npos) break;
      rest            = rest.substr(from);
      const auto stop = std::min(rest.find_first_of(" \t\r"), rest.size());
      auto       item = rest.substr(0, stop);
      rest            = rest.substr(stop);
      if (const auto s = item.rfind('/'); s != std::string_view::npos) item = item.substr(s + 1);
      if (item == "env" || (!item.empty() && item[0] == '-')) continue;
      program = std::string(item);
      break;
    }
    while (!program.empty() && (is_digit(program.back()) || program.back() == '.')) program.pop_back();
    if (auto at = r.by_shebang.find(program); at != r.by_shebang.end()) return at->second;
  }
  return nullptr;
}

}  // namespace fcsyntax
