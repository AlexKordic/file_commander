#pragma once

// Search (spec 14): our query language, parsed into a tree; terms answered from the
// history in memory where they can be, and the rest by one git command each whose
// commits the engine combines itself (and, or, not).

#include "git_parse.hpp"

#include <cstdint>
#include <memory>
#include <optional>
#include <regex>
#include <set>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace fcgit {

struct QueryNode {
  enum class Kind { And, Or, Not, Term };
  Kind                                    kind = Kind::Term;
  std::vector<std::shared_ptr<QueryNode>> children;
  // A term: the field ("" for a bare value), the value as written without quotes or slashes.
  std::string field, value;
  bool        regex = false, quoted = false;
  size_t      at = 0;  // Where it starts in the query.
};

struct ParsedQuery {
  std::shared_ptr<QueryNode> root;  // Null for an empty query.
  std::string                error;  // In words, when it can't be run.
  size_t                     error_at = 0;
  bool                       ok() const { return error.empty(); }
};
ParsedQuery parse_query(std::string_view text);

// --- Moments (spec 14.1): an absolute or relative time, as a span [start, end) in Unix seconds.
struct Moment {
  int64_t start = 0, end = 0;
};
// `now` and the local zone offset in seconds (east positive) make results testable.
std::optional<Moment> parse_moment(std::string_view text, int64_t now, int64_t local_offset);
int64_t               local_offset_now();

// Values ignore case unless they have an upper-case letter.
bool smart_case_insensitive(std::string_view value);
bool contains_text(std::string_view haystack, std::string_view needle, bool ignore_case);

// A pattern of path: as a git pathspec: `*` stays in a folder, `**` crosses folders, a trailing `/` means below.
std::string path_pathspec(const std::string& pattern);

// The parts of a query that need git: each becomes one command whose output lists commit hashes, and
// for file terms the paths they matched.
struct GitTerm {
  std::string              key;   // The term as text, for the cache and to find its result.
  std::vector<std::string> args;  // After "git".
  bool                     paths = false;  // Output: a hash line, then the matched paths (--name-only), records blank-line separated.
  bool                     slow = false;   // Cached for the session (text:, regex:, lines:).
};

// What the evaluator needs to know beyond the commit itself.
struct SearchContext {
  std::string                    me_name, me_email;  // author:me
  int64_t                        now = 0, local_offset = 0;
  bool                           author_dates = false;  // The History list is ordered by author date.
  std::vector<std::string>       scope;  // The revisions every git term starts from.
  const std::unordered_set<std::string>* shown = nullptr;  // is:shown
  const std::unordered_set<std::string>* stashes = nullptr; // is:stash
};

// The results of git terms, by key: the commits, and the paths each matched.
struct TermResult {
  bool                                                          done = false;
  std::unordered_set<std::string>                               oids;
  std::unordered_map<std::string, std::vector<std::string>>     paths;
};
using TermResults = std::unordered_map<std::string, TermResult>;

class Query {
 public:
  // Checks the rules that need the whole query (spec 14.1) and lists its git terms. False with `error` set when it can't run.
  bool prepare(const ParsedQuery& parsed, const SearchContext& context, std::string& error, size_t& error_at);
  const std::vector<GitTerm>& git_terms() const { return _terms; }
  // Whether the commit matches, with what is known so far: a git term not done yet matches nothing.
  bool matches(const LogRecord& commit, const TermResults& results) const;
  // The paths the file terms matched in this commit (empty when the query has none).
  std::vector<std::string> matched_paths(const std::string& oid, const TermResults& results) const;
  bool has_file_terms() const { return _file_terms; }
  // Merges count for path:, file:, text: and regex: only when the query asks about them.
  bool merges_wanted() const { return _merges_wanted; }

 private:
  struct Compiled;
  bool        compile(const std::shared_ptr<QueryNode>& node, std::string& error, size_t& error_at);
  bool        eval(const QueryNode& node, const LogRecord& commit, const TermResults& results) const;
  bool        term(const QueryNode& node, const LogRecord& commit, const TermResults& results) const;
  std::string add_git(GitTerm term);

  std::shared_ptr<QueryNode>                       _root;
  SearchContext                                    _context;
  std::vector<GitTerm>                             _terms;
  std::unordered_map<const QueryNode*, std::string> _keys;     // A term's git key.
  std::unordered_map<const QueryNode*, std::regex>  _regexes;  // A /regex/ value matched in memory.
  std::unordered_map<const QueryNode*, Moment>      _moments;
  std::vector<std::string>                          _file_keys;
  bool                                              _file_terms = false, _merges_wanted = false;
};

// Parses the output of a git term: hashes, or with `paths` hash lines followed by paths.
TermResult parse_term_output(std::string_view text, bool paths);
// The output of one of the query's git terms, with the filters some need (a tree prefix, the signature letter).
TermResult parse_term(const GitTerm& term, std::string_view text);

}  // namespace fcgit
