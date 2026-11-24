#include "git_search.hpp"

#include <algorithm>
#include <cctype>
#include <ctime>

namespace fcgit {

// --- Parsing (spec 14.1)

namespace {

const std::set<std::string> kFields = {"message", "subject", "author", "committer", "hash",  "tree",   "on",      "range", "path",
                                       "file",    "lines",   "text",   "regex",     "before", "after", "date",    "parents", "is"};
const std::set<std::string> kIs     = {"merge", "root", "signed", "unsigned", "mine", "local", "pushed", "shown", "head", "stash"};

std::string lower(std::string_view s) {
  std::string out(s);
  for (auto& c : out) c = char(std::tolower((unsigned char)c));
  return out;
}

bool is_hex(std::string_view s) {
  return !s.empty() && std::all_of(s.begin(), s.end(), [](char c) { return std::isxdigit((unsigned char)c); });
}

struct Parser {
  std::string_view text;
  size_t           pos = 0;
  std::string      error;
  size_t           error_at = 0;

  bool fail(const std::string& message, size_t at) {
    if (error.empty()) {
      error    = message;
      error_at = at;
    }
    return false;
  }
  void skip() {
    while (pos < text.size() && std::isspace((unsigned char)text[pos])) ++pos;
  }
  bool at_end() {
    skip();
    return pos >= text.size();
  }
  // A keyword (or, and, not) as a whole word, not a field.
  bool keyword(const char* word) {
    skip();
    size_t n = std::char_traits<char>::length(word);
    if (pos + n > text.size() || lower(text.substr(pos, n)) != word) return false;
    if (pos + n < text.size() && !std::isspace((unsigned char)text[pos + n]) && text[pos + n] != '(') return false;
    pos += n;
    return true;
  }
  bool peek(char c) {
    skip();
    return pos < text.size() && text[pos] == c;
  }

  std::shared_ptr<QueryNode> or_() {
    auto left = and_();
    if (!left) return nullptr;
    while (true) {
      auto save = pos;
      if (!keyword("or")) break;
      auto right = and_();
      if (!right) {
        if (error.empty()) fail("\"or\" needs something after it", save);
        return nullptr;
      }
      auto node  = std::make_shared<QueryNode>();
      node->kind = QueryNode::Kind::Or;
      node->at   = left->at;
      node->children = {left, right};
      left = node;
    }
    return left;
  }

  std::shared_ptr<QueryNode> and_() {
    auto left = unary();
    if (!left) return nullptr;
    while (true) {
      if (at_end() || peek(')')) break;
      auto save = pos;
      if (keyword("or")) {
        pos = save;
        break;
      }
      keyword("and");
      auto right = unary();
      if (!right) return nullptr;
      auto node  = std::make_shared<QueryNode>();
      node->kind = QueryNode::Kind::And;
      node->at   = left->at;
      node->children = {left, right};
      left = node;
    }
    return left;
  }

  std::shared_ptr<QueryNode> unary() {
    skip();
    auto start = pos;
    bool negate = false;
    if (keyword("not")) {
      negate = true;
    } else if (pos < text.size() && text[pos] == '-' && pos + 1 < text.size() && !std::isspace((unsigned char)text[pos + 1])) {
      ++pos;
      negate = true;
    }
    auto inner = primary();
    if (!inner) {
      if (negate && error.empty()) fail("\"not\" needs something after it", start);
      return nullptr;
    }
    if (!negate) return inner;
    auto node      = std::make_shared<QueryNode>();
    node->kind     = QueryNode::Kind::Not;
    node->at       = start;
    node->children = {inner};
    return node;
  }

  std::shared_ptr<QueryNode> primary() {
    skip();
    if (pos >= text.size()) {
      fail("The query ends too early", pos);
      return nullptr;
    }
    auto start = pos;
    if (text[pos] == ')') {
      fail("A \")\" without its \"(\"", pos);
      return nullptr;
    }
    if (text[pos] == '(') {
      ++pos;
      auto inner = or_();
      if (!inner) {
        if (error.empty()) fail("Nothing between the parentheses", start);
        return nullptr;
      }
      if (!peek(')')) {
        fail("The \"(\" isn't closed", start);
        return nullptr;
      }
      ++pos;
      return inner;
    }
    auto node = std::make_shared<QueryNode>();
    node->at  = start;
    // field:
    size_t name_end = pos;
    while (name_end < text.size() && std::isalpha((unsigned char)text[name_end])) ++name_end;
    if (name_end > pos && name_end < text.size() && text[name_end] == ':') {
      auto field = lower(text.substr(pos, name_end - pos));
      if (!kFields.count(field)) {
        fail("There is no field \"" + field + ":\"", start);
        return nullptr;
      }
      node->field = field;
      pos         = name_end + 1;
      if (pos >= text.size() || std::isspace((unsigned char)text[pos]) || text[pos] == ')') {
        fail("\"" + field + ":\" needs a value", start);
        return nullptr;
      }
    }
    if (!value(*node)) return nullptr;
    return node;
  }

  bool value(QueryNode& node) {
    auto start = pos;
    if (text[pos] == '"' || text[pos] == '/') {
      const char close = text[pos];
      ++pos;
      std::string out;
      while (pos < text.size() && text[pos] != close) {
        if (text[pos] == '\\' && pos + 1 < text.size() && (text[pos + 1] == close || (close == '"' && text[pos + 1] == '\\'))) {
          out += text[pos + 1];
          pos += 2;
          continue;
        }
        out += text[pos++];
      }
      if (pos >= text.size()) return fail(close == '"' ? "The quote isn't closed" : "The regular expression isn't closed with \"/\"", start);
      ++pos;
      node.value  = out;
      node.quoted = close == '"';
      node.regex  = close == '/';
      if (out.empty()) return fail("An empty value", start);
      return true;
    }
    while (pos < text.size() && !std::isspace((unsigned char)text[pos]) && text[pos] != ')') node.value += text[pos++];
    if (node.value.empty()) return fail("A value is missing", start);
    return true;
  }
};

}  // namespace

ParsedQuery parse_query(std::string_view text) {
  ParsedQuery out;
  Parser      p{text};
  if (p.at_end()) return out;
  out.root = p.or_();
  if (out.root && !p.at_end()) {
    if (p.peek(')'))
      p.fail("A \")\" without its \"(\"", p.pos);
    else
      p.fail("Can't read the query from here", p.pos);
  }
  if (!p.error.empty()) {
    out.root.reset();
    out.error    = p.error;
    out.error_at = p.error_at;
  }
  return out;
}

// --- Moments

int64_t local_offset_now() {
  std::time_t now = std::time(nullptr);
  std::tm     local{};
  localtime_r(&now, &local);
  return local.tm_gmtoff;
}

std::optional<Moment> parse_moment(std::string_view raw, int64_t now, int64_t local_offset) {
  auto text = lower(raw);
  const int64_t day = 86400;
  auto start_of_day = [&](int64_t t) {
    int64_t local = t + local_offset;
    int64_t floor = local - ((local % day) + day) % day;
    return floor - local_offset;
  };
  if (text == "today") return Moment{start_of_day(now), start_of_day(now) + day};
  if (text == "yesterday") return Moment{start_of_day(now) - day, start_of_day(now)};
  // 3d, 2w, 6m, 1y, 12h: that long ago.
  if (text.size() >= 2 && std::all_of(text.begin(), text.end() - 1, [](char c) { return std::isdigit((unsigned char)c); })) {
    int64_t n = 0;
    try {
      n = std::stoll(text.substr(0, text.size() - 1));
    } catch (...) { return std::nullopt; }
    int64_t unit = 0;
    switch (text.back()) {
    case 'h': unit = 3600; break;
    case 'd': unit = day; break;
    case 'w': unit = 7 * day; break;
    case 'm': unit = 30 * day; break;
    case 'y': unit = 365 * day; break;
    default: return std::nullopt;
    }
    return Moment{now - n * unit, now - n * unit + 1};
  }
  // YYYY[-MM[-DD[THH:MM[:SS]]]][zone]
  int    year = 0, month = 1, dayn = 1, hour = 0, minute = 0, second = 0;
  int    parts = 0;  // 1 year, 2 month, 3 day, 4 minute, 5 second
  size_t at    = 0;
  auto number  = [&](size_t digits, int& out) {
    if (at + digits > text.size()) return false;
    for (size_t i = 0; i < digits; ++i)
      if (!std::isdigit((unsigned char)text[at + i])) return false;
    out = std::stoi(text.substr(at, digits));
    at += digits;
    return true;
  };
  if (!number(4, year)) return std::nullopt;
  parts = 1;
  if (at < text.size() && text[at] == '-') {
    ++at;
    if (!number(2, month) || month < 1 || month > 12) return std::nullopt;
    parts = 2;
    if (at < text.size() && text[at] == '-') {
      ++at;
      if (!number(2, dayn) || dayn < 1 || dayn > 31) return std::nullopt;
      parts = 3;
      if (at < text.size() && (text[at] == 't' || text[at] == ' ')) {
        ++at;
        if (!number(2, hour) || at >= text.size() || text[at] != ':') return std::nullopt;
        ++at;
        if (!number(2, minute)) return std::nullopt;
        parts = 4;
        if (at < text.size() && text[at] == ':') {
          ++at;
          if (!number(2, second)) return std::nullopt;
          parts = 5;
        }
      }
    }
  }
  int64_t offset = local_offset;
  if (at < text.size()) {
    if (parts < 4) return std::nullopt;
    if (text[at] == 'z' && at + 1 == text.size()) {
      offset = 0;
    } else if ((text[at] == '+' || text[at] == '-') && text.size() - at == 6 && text[at + 3] == ':') {
      int sign = text[at] == '-' ? -1 : 1;
      ++at;
      int hh = 0, mm = 0;
      if (!number(2, hh)) return std::nullopt;
      ++at;
      if (!number(2, mm)) return std::nullopt;
      offset = sign * (hh * 3600 + mm * 60);
    } else {
      return std::nullopt;
    }
  }
  auto stamp = [&](int y, int mo, int d, int h, int mi, int s) {
    std::tm tm{};
    tm.tm_year = y - 1900;
    tm.tm_mon  = mo - 1;
    tm.tm_mday = d;
    tm.tm_hour = h;
    tm.tm_min  = mi;
    tm.tm_sec  = s;
    return int64_t(timegm(&tm)) - offset;
  };
  Moment m;
  m.start = stamp(year, month, dayn, hour, minute, second);
  switch (parts) {
  case 1: m.end = stamp(year + 1, 1, 1, 0, 0, 0); break;
  case 2: m.end = month == 12 ? stamp(year + 1, 1, 1, 0, 0, 0) : stamp(year, month + 1, 1, 0, 0, 0); break;
  case 3: m.end = m.start + day; break;
  case 4: m.end = m.start + 60; break;
  default: m.end = m.start + 1; break;
  }
  return m;
}

// --- Matching

bool smart_case_insensitive(std::string_view value) {
  return std::none_of(value.begin(), value.end(), [](char c) { return std::isupper((unsigned char)c); });
}

bool contains_text(std::string_view haystack, std::string_view needle, bool ignore_case) {
  if (needle.empty()) return true;
  if (!ignore_case) return haystack.find(needle) != std::string_view::npos;
  auto it = std::search(haystack.begin(), haystack.end(), needle.begin(), needle.end(),
                        [](char a, char b) { return std::tolower((unsigned char)a) == std::tolower((unsigned char)b); });
  return it != haystack.end();
}

std::string path_pathspec(const std::string& pattern) {
  auto p = pattern;
  while (p.rfind("./", 0) == 0) p = p.substr(2);
  if (!p.empty() && p.back() == '/') p += "**";
  return ":(top,glob)" + p;
}

TermResult parse_term_output(std::string_view text, bool paths) {
  TermResult  out;
  std::string current;
  size_t      start = 0;
  while (start < text.size()) {
    auto end  = text.find('\n', start);
    auto line = std::string(text.substr(start, end == std::string_view::npos ? std::string_view::npos : end - start));
    start     = end == std::string_view::npos ? text.size() : end + 1;
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.empty()) continue;
    auto first = line.substr(0, line.find(' '));
    if ((first.size() == 40 || first.size() == 64) && is_hex(first)) {
      current = first;
      out.oids.insert(current);
      continue;
    }
    if (paths && !current.empty()) out.paths[current].push_back(line);
  }
  out.done = true;
  return out;
}

TermResult parse_term(const GitTerm& term, std::string_view text) {
  if (term.key.rfind("tree:", 0) != 0 && term.key != "is:signature") return parse_term_output(text, term.paths);
  // "<hash> <tree>" or "<hash> <letter>"
  TermResult out;
  const auto prefix = term.key.rfind("tree:", 0) == 0 ? term.key.substr(5) : std::string();
  size_t     start  = 0;
  while (start < text.size()) {
    auto end  = text.find('\n', start);
    auto line = std::string(text.substr(start, end == std::string_view::npos ? std::string_view::npos : end - start));
    start     = end == std::string_view::npos ? text.size() : end + 1;
    auto space = line.find(' ');
    if (space == std::string::npos) continue;
    auto oid    = line.substr(0, space);
    auto second = line.substr(space + 1);
    if (term.key == "is:signature") {
      out.oids.insert(oid);
      out.paths[oid] = {second.empty() ? "N" : second.substr(0, 1)};
    } else if (lower(second).rfind(prefix, 0) == 0) {
      out.oids.insert(oid);
    }
  }
  out.done = true;
  return out;
}

std::string Query::add_git(GitTerm term) {
  for (const auto& t : _terms)
    if (t.key == term.key) return t.key;
  _terms.push_back(term);
  return term.key;
}

bool Query::prepare(const ParsedQuery& parsed, const SearchContext& context, std::string& error, size_t& error_at) {
  _root    = parsed.root;
  _context = context;
  _terms.clear();
  _keys.clear();
  _regexes.clear();
  _moments.clear();
  _file_keys.clear();
  _file_terms = _merges_wanted = false;
  if (!parsed.ok()) {
    error    = parsed.error;
    error_at = parsed.error_at;
    return false;
  }
  if (!_root) return true;
  // Rules over the whole query: lines: needs exactly one file: and no path:.
  std::vector<const QueryNode*> files, lines, paths;
  std::vector<const QueryNode*> stack = {_root.get()};
  while (!stack.empty()) {
    auto* n = stack.back();
    stack.pop_back();
    for (const auto& c : n->children) stack.push_back(c.get());
    if (n->kind != QueryNode::Kind::Term) continue;
    if (n->field == "file") files.push_back(n);
    if (n->field == "lines") lines.push_back(n);
    if (n->field == "path") paths.push_back(n);
    if (n->field == "parents" || (n->field == "is" && lower(n->value) == "merge")) _merges_wanted = true;
  }
  if (!lines.empty() && files.size() != 1) {
    error    = files.empty() ? "\"lines:\" needs a \"file:\"" : "\"lines:\" needs exactly one \"file:\"";
    error_at = lines.front()->at;
    return false;
  }
  if (!lines.empty() && !paths.empty()) {
    error    = "\"lines:\" can't be combined with \"path:\"";
    error_at = paths.front()->at;
    return false;
  }
  return compile(_root, error, error_at);
}

bool Query::compile(const std::shared_ptr<QueryNode>& node, std::string& error, size_t& error_at) {
  if (node->kind != QueryNode::Kind::Term) {
    for (const auto& c : node->children)
      if (!compile(c, error, error_at)) return false;
    return true;
  }
  auto fail = [&](const std::string& message) {
    error    = message;
    error_at = node->at;
    return false;
  };
  const auto& f   = node->field;
  const auto& v   = node->value;
  const bool  ic  = smart_case_insensitive(v);
  auto        log = [&](std::vector<std::string> extra, bool with_merges_rule) {
    std::vector<std::string> args = {"log", "--format=%H"};
    if (with_merges_rule && !_merges_wanted) args.push_back("--no-merges");
    args.insert(args.end(), extra.begin(), extra.end());
    args.insert(args.end(), _context.scope.begin(), _context.scope.end());
    return args;
  };
  // In-memory regular expressions.
  if (node->regex && (f.empty() || f == "message" || f == "subject" || f == "author" || f == "committer")) {
    try {
      _regexes.emplace(node.get(), std::regex(v, ic ? std::regex::ECMAScript | std::regex::icase : std::regex::ECMAScript));
    } catch (const std::regex_error&) { return fail("Can't read the regular expression"); }
  }
  if (f.empty() || f == "message") {
    // Subjects are in memory; the bodies need one git log --grep.
    std::vector<std::string> extra = {"--grep=" + v};
    extra.push_back(node->regex ? "--extended-regexp" : "--fixed-strings");
    if (ic) extra.push_back("--regexp-ignore-case");
    GitTerm t;
    t.key       = std::string("message:") + (node->regex ? "/" : "") + v + (ic ? "" : "#");
    t.args      = log(extra, false);
    _keys[node.get()] = add_git(t);
    return true;
  }
  if (f == "subject" || f == "author" || f == "committer") return true;
  if (f == "hash") return is_hex(v) ? true : fail("\"hash:\" takes hexadecimal digits");
  if (f == "tree") {
    if (!is_hex(v)) return fail("\"tree:\" takes hexadecimal digits");
    GitTerm t;
    t.key  = "tree:" + lower(v);
    t.args = {"log", "--format=%H %T"};
    t.args.insert(t.args.end(), _context.scope.begin(), _context.scope.end());
    _keys[node.get()] = add_git(t);
    return true;
  }
  if (f == "on" || f == "range") {
    if (v.rfind("-", 0) == 0) return fail("A revision can't start with \"-\"");
    if (f == "range" && v.find("..") == std::string::npos) return fail("\"range:\" takes a range such as main..feature");
    GitTerm t;
    t.key  = f + ":" + v;
    t.args = {"rev-list", v, "--"};
    _keys[node.get()] = add_git(t);
    return true;
  }
  if (f == "path") {
    GitTerm t;
    t.key   = "path:" + v;
    t.args  = log({"--name-only", "--full-history"}, true);
    t.args.push_back("--");
    t.args.push_back(path_pathspec(v));
    t.paths = true;
    _keys[node.get()] = add_git(t);
    _file_keys.push_back(t.key);
    _file_terms = true;
    return true;
  }
  if (f == "file") {
    GitTerm t;
    t.key   = "file:" + v;
    t.args  = log({"--name-only", "--follow"}, true);
    t.args.push_back("--");
    t.args.push_back(v);
    t.paths = true;
    _keys[node.get()] = add_git(t);
    _file_keys.push_back(t.key);
    _file_terms = true;
    return true;
  }
  if (f == "lines") {
    // The one file: of the query (checked in prepare).
    std::string file;
    std::vector<const QueryNode*> stack = {_root.get()};
    while (!stack.empty()) {
      auto* n = stack.back();
      stack.pop_back();
      for (const auto& c : n->children) stack.push_back(c.get());
      if (n->kind == QueryNode::Kind::Term && n->field == "file") file = n->value;
    }
    auto dash = v.find_first_of("-,");
    int  from = 0, to = 0;
    try {
      from = std::stoi(v.substr(0, dash));
      to   = dash == std::string::npos ? from : std::stoi(v.substr(dash + 1));
    } catch (...) { return fail("\"lines:\" takes a line or a range such as 120-180"); }
    if (from < 1 || to < from) return fail("\"lines:\" takes a line or a range such as 120-180");
    GitTerm t;
    t.key  = "lines:" + std::to_string(from) + "," + std::to_string(to) + ":" + file;
    t.args = {"log", "--format=%H", "--no-patch", "-L", std::to_string(from) + "," + std::to_string(to) + ":" + file, "HEAD"};
    t.slow = true;
    _keys[node.get()] = add_git(t);
    return true;
  }
  if (f == "text" || f == "regex") {
    GitTerm t;
    t.key = f + ":" + v + (ic ? "" : "#");
    std::vector<std::string> extra = {"--name-only"};
    if (f == "text") {
      extra.push_back("-S" + v);
      if (node->regex) extra.push_back("--pickaxe-regex");
    } else {
      extra.push_back("-G" + v);
    }
    if (ic) extra.push_back("--regexp-ignore-case");
    t.args  = log(extra, true);
    t.paths = true;
    t.slow  = true;
    _keys[node.get()] = add_git(t);
    _file_keys.push_back(t.key);
    _file_terms = true;
    return true;
  }
  if (f == "before" || f == "after" || f == "date") {
    auto m = parse_moment(v, _context.now, _context.local_offset);
    if (!m) return fail("Can't read \"" + v + "\" as a date (2026-11, 2026-11-24, yesterday, 2w)");
    _moments[node.get()] = *m;
    return true;
  }
  if (f == "parents") {
    auto digits = v.find_first_of("0123456789");
    auto op     = v.substr(0, digits);
    if (digits == std::string::npos || !(op.empty() || op == ">" || op == ">=" || op == "<" || op == "<=" || op == "=") ||
        v.find_first_not_of("0123456789", digits) != std::string::npos)
      return fail("\"parents:\" takes a number, optionally with >, >=, < or <=");
    return true;
  }
  if (f == "is") {
    auto what = lower(v);
    if (!kIs.count(what)) return fail("\"is:\" takes merge, root, signed, unsigned, mine, local, pushed, shown, head or stash");
    GitTerm t;
    t.key = "is:" + what;
    if (what == "head") t.args = {"rev-list", "HEAD", "--"};
    else if (what == "local") t.args = {"rev-list", "--branches", "HEAD", "--not", "--remotes", "--"};
    else if (what == "pushed") t.args = {"rev-list", "--remotes", "--"};
    else if (what == "signed" || what == "unsigned") {
      t.key  = "is:signature";
      t.args = {"log", "--format=%H %G?"};
      t.args.insert(t.args.end(), _context.scope.begin(), _context.scope.end());
      t.slow = true;
    } else {
      return true;  // merge, root, mine, shown, stash: in memory.
    }
    _keys[node.get()] = add_git(t);
    return true;
  }
  return fail("There is no field \"" + f + ":\"");
}

bool Query::matches(const LogRecord& commit, const TermResults& results) const {
  if (!_root) return true;
  return eval(*_root, commit, results);
}

bool Query::eval(const QueryNode& node, const LogRecord& commit, const TermResults& results) const {
  switch (node.kind) {
  case QueryNode::Kind::And: return eval(*node.children[0], commit, results) && eval(*node.children[1], commit, results);
  case QueryNode::Kind::Or: return eval(*node.children[0], commit, results) || eval(*node.children[1], commit, results);
  case QueryNode::Kind::Not: return !eval(*node.children[0], commit, results);
  case QueryNode::Kind::Term: return term(node, commit, results);
  }
  return false;
}

bool Query::term(const QueryNode& node, const LogRecord& c, const TermResults& results) const {
  const auto& f  = node.field;
  const auto& v  = node.value;
  const bool  ic = smart_case_insensitive(v);
  auto        in_git = [&]() {
    auto key = _keys.find(&node);
    if (key == _keys.end()) return false;
    auto r = results.find(key->second);
    return r != results.end() && r->second.oids.count(c.oid) > 0;
  };
  auto text = [&](const std::string& haystack) {
    auto re = _regexes.find(&node);
    if (re != _regexes.end()) return std::regex_search(haystack, re->second);
    return contains_text(haystack, v, ic);
  };
  auto time = [&] { return _context.author_dates ? c.author_time : c.commit_time; };
  if (f.empty() || f == "message") {
    if (f.empty() && !node.quoted && !node.regex && v.size() >= 7 && v.size() <= 64 && is_hex(v) && lower(c.oid).rfind(lower(v), 0) == 0) return true;
    return text(c.subject) || in_git();
  }
  if (f == "subject") return text(c.subject);
  if (f == "author" || f == "committer") {
    const auto& name  = f == "author" ? c.author : c.committer;
    const auto& email = f == "author" ? c.author_email : c.committer_email;
    if (lower(v) == "me") {
      return (!_context.me_email.empty() && lower(email) == lower(_context.me_email)) || (!_context.me_name.empty() && name == _context.me_name);
    }
    return text(name) || text(email);
  }
  if (f == "hash") return lower(c.oid).rfind(lower(v), 0) == 0;
  if (f == "tree") {
    auto key = _keys.find(&node);
    if (key == _keys.end()) return false;
    auto r = results.find(key->second);
    if (r == results.end()) return false;
    // "<hash> <tree>" lines were parsed as hashes; the tree prefix is checked in the facade's filtered result.
    return r->second.oids.count(c.oid) > 0;
  }
  if (f == "before" || f == "after" || f == "date") {
    const auto& m = _moments.at(&node);
    auto        t = time();
    if (f == "before") return t < m.start;
    if (f == "after") return t >= m.start;
    return t >= m.start && t < m.end;
  }
  if (f == "parents") {
    auto   digits = v.find_first_of("0123456789");
    auto   op     = v.substr(0, digits);
    size_t n      = size_t(std::stoul(v.substr(digits)));
    size_t p      = c.parents.size();
    if (op == ">") return p > n;
    if (op == ">=") return p >= n;
    if (op == "<") return p < n;
    if (op == "<=") return p <= n;
    return p == n;
  }
  if (f == "is") {
    auto what = lower(v);
    if (what == "merge") return c.parents.size() > 1;
    if (what == "root") return c.parents.empty();
    if (what == "mine") {
      return (!_context.me_email.empty() && lower(c.author_email) == lower(_context.me_email)) || (!_context.me_name.empty() && c.author == _context.me_name);
    }
    if (what == "shown") return _context.shown && _context.shown->count(c.oid);
    if (what == "stash") return _context.stashes && _context.stashes->count(c.oid);
    if (what == "signed" || what == "unsigned") {
      auto r = results.find("is:signature");
      if (r == results.end()) return false;
      auto s = r->second.paths.find(c.oid);  // The signature letter is kept as the "path".
      if (s == r->second.paths.end() || s->second.empty()) return false;
      return (s->second.front() != "N") == (what == "signed");
    }
    return in_git();
  }
  return in_git();
}

std::vector<std::string> Query::matched_paths(const std::string& oid, const TermResults& results) const {
  std::vector<std::string> out;
  for (const auto& key : _file_keys) {
    auto r = results.find(key);
    if (r == results.end()) continue;
    auto p = r->second.paths.find(oid);
    if (p == r->second.paths.end()) continue;
    for (const auto& path : p->second)
      if (std::find(out.begin(), out.end(), path) == out.end()) out.push_back(path);
  }
  return out;
}

}  // namespace fcgit
