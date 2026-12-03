#pragma once
// Unimportant differences (spec 8.3): rules per file type say which differences don't matter (whitespace, comments, letter
// case, the user's own patterns). This file decides how the rules see each changed line; git_diff_detail.cpp then pairs and
// compares the lines that way. git_diff_rules.cpp is the only file with Boost.Regex in it.

#include <cstdint>
#include <memory>
#include <string>
#include <string_view>
#include <utility>
#include <vector>
#include "git_parse.hpp"

namespace fcsyntax {
struct Tokens;
}

namespace fcgit {

// One rule set of Settings › Git › Diff Rules. The first set whose mask matches a file applies; a set without masks matches
// every file ("All other files").
struct DiffRuleSet {
  std::string              name;
  std::vector<std::string> masks;  // "*.swift", "*.c;*.h"; a mask with a '/' matches the path in the repository, else the file's name; any case.
  bool                     leading = false, trailing = false, amount = false, all_space = false;  // Whitespace: where it changed.
  bool                     blank_lines = false, line_ends = false, comments = false, letter_case = false;
  std::vector<std::string> text_patterns;  // Text matching one is left out of both sides before comparing.
  std::vector<std::string> line_patterns;  // A line matching one is left out whole.
  bool                     any() const {
    return leading || trailing || amount || all_space || blank_lines || line_ends || comments || letter_case || !text_patterns.empty() || !line_patterns.empty();
  }
};

// A pattern's state: whether it compiled (the message's first sentence and where), and whether it was switched off since
// because it made the regular expression engine give up.
struct PatternState {
  size_t      set = 0, index = 0;
  bool        line = false;  // A "lines matching" pattern, else "text matching".
  bool        ok = true, off = false;
  std::string message;
  int         position = -1;
};

// The rule sets with their patterns compiled: one immutable object the read pool's jobs share (a pattern switched off is the
// only thing that changes, atomically).
class CompiledRules;
std::shared_ptr<CompiledRules> compile_rules(const std::vector<DiffRuleSet>& sets);
std::vector<PatternState>      pattern_states(const CompiledRules& rules);
// The set that applies to a path; nullptr when none does or it has no rule switched on.
const DiffRuleSet*             rule_set_for(const CompiledRules& rules, std::string_view path, size_t* index = nullptr);
bool                           mask_matches(std::string_view masks, std::string_view path);

// How the rules see one hunk line.
struct LineView {
  bool                                       absent = false;  // Left out: a "lines matching" pattern matched, or nothing is left of it.
  std::vector<std::pair<uint32_t, uint32_t>> ignored;         // Byte ranges taken out (comments, matches of "text matching"), sorted, apart.
  std::string                                normal;          // What is left of the line, as the rules compare it.
  std::string                                key;             // The line as pairing compares it: ignored bytes as spaces, letters folded. Empty: the line itself.
};

// The views of every hunk line under one rule set (empty for context lines). The comment runs come from the tokens of each
// side; a block that changes whether the lines around it are inside a comment or string has its comments compared as text.
// `note` says so when the patterns stopped early.
std::vector<LineView> rule_views(const CompiledRules& rules, size_t set, const DiffFile& file, const fcsyntax::Tokens* old_tokens,
                                 const fcsyntax::Tokens* new_tokens, std::string& note);

// A pattern tried on a sample line, for Settings' live check: whether it compiles, and the byte ranges it matches.
struct PatternCheck {
  bool                                       ok = true;
  std::string                                message;
  int                                        position = -1;
  std::vector<std::pair<uint32_t, uint32_t>> ranges;
};
PatternCheck check_pattern(const std::string& pattern, const std::string& sample);

}  // namespace fcgit
