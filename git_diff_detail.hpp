#pragma once
// What a diff shows beyond Git's lines (spec 8.1): the removed and added lines of a change block paired by similarity,
// and the characters that changed inside each pair. Pure functions over a parsed diff, with no Git in them.

#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>
#include "git_diff_rules.hpp"
#include "git_parse.hpp"
#include "syntax.hpp"

namespace fcgit {

// A range of one line's text, in bytes: a change mark (kind 0), or a syntax run (kind: its fcsyntax::Category).
struct DiffRun {
  uint32_t start = 0, length = 0;
  uint8_t  kind = 0, flags = 0;
  bool     operator==(const DiffRun&) const = default;
};
// Flags of a change mark.
enum : uint8_t {
  kMarkWhitespace  = 1,  // Only the space between the same tokens changed.
  kMarkUnimportant = 2,  // The rules say it doesn't matter.
};
// Flags of a line.
enum : uint8_t {
  kLineUnimportant = 1,  // Left out by the rules, in a block or a pair whose changes all don't matter.
};

// What one line of the document's hunks has, for every line of every hunk in order (context and "no newline" lines too).
struct DiffLineDetail {
  int32_t  pair      = -1;  // The partner's index among the hunks' lines: a removed line's added line, and back.
  uint32_t run_start = 0;   // Its runs in DiffDetail::runs: first `marks` marks sorted by start, then `syntax` syntax runs.
  uint16_t marks = 0, syntax = 0;
  uint8_t  flags = 0;
  bool     operator==(const DiffLineDetail&) const = default;
};

struct DiffDetail {
  std::vector<DiffLineDetail> lines;
  std::vector<DiffRun>        runs;
  bool                        cheap = false;  // A block was paired the cheap way (too large for the full pairing).
  std::string                 language;       // The new side's language, when the lines have syntax runs.
  bool                        unimportant_only = false;  // Every changed line is unimportant under the rules.
  uint64_t                    generation = 0;  // Of the settings it was made with.
  bool                        operator==(const DiffDetail&) const = default;
};

// What the detail pass does (Settings › Git), as one immutable snapshot the read pool's jobs share. Setting it raises the
// generation, and documents made with an older one are made again.
struct DetailSettings {
  bool                           marks = true, syntax = true;
  std::shared_ptr<CompiledRules> rules;  // Settings › Git › Diff Rules; nullptr for none.
  uint64_t                       generation = 0;
};
std::shared_ptr<const DetailSettings> detail_settings();
uint64_t                              detail_generation();
void                                  set_detail_settings(DetailSettings settings);

struct LineChangeOptions {
  double   pair_threshold = 0.5;      // Two lines pair when their similarity is at least this.
  double   changed_cutoff = 0.7;      // A pair with more than this share of either line's weight changed keeps its pairing but gets no marks.
  uint32_t join_gap       = 2;        // Two changes join over unchanged text of at most this many characters, none of them a word.
  size_t   block_cells    = 250000;   // A block of more removed × added lines than this is paired the cheap way…
  size_t   document_cells = 2000000;  // …and so is every block once a document has spent this many.
  size_t   line_tokens    = 400;      // Past this many tokens on a side of a pair's middle, the middle counts as changed whole.
  uint32_t word_weight    = 3;        // What a word weighs; any other character weighs 1.
};

// Where a change of whitespace is: before the first token, after the last, between two kept ones, or put in where one
// side had none ("a,b" → "a, b").
enum : uint8_t { kSpaceNone = 0, kSpaceLeading, kSpaceTrailing, kSpaceInner, kSpaceInserted };

// One change inside a pair of lines: bytes [a_start, a_start + a_length) of the removed line became bytes
// [b_start, b_start + b_length) of the added line; either range may be empty.
struct PairChange {
  uint32_t a_start = 0, a_length = 0, b_start = 0, b_length = 0;
  bool     whitespace = false;      // Only the space between the same tokens changed…
  uint8_t  space      = kSpaceNone;  // …and where.
  bool     same_by_rules = false;   // Tokens the rules compare equal although their texts differ (letter case).
  bool     unimportant   = false;   // The rules say it doesn't matter.
};

// The changes between two lines that are a pair, and whether too much changed for marks. Exposed for the tests.
struct PairDiff {
  std::vector<PairChange> changes;
  bool                    too_changed = false;
};
PairDiff diff_pair(std::string_view removed, std::string_view added, const LineChangeOptions& options = {});

// The rules for one document: how they see each hunk line, and the set they come from.
struct RuleLines {
  const std::vector<LineView>* views = nullptr;
  const DiffRuleSet*           set   = nullptr;
};

// Pairs and change marks for every hunk line of a file's diff. With rules, lines are paired and compared as the rules see
// them, and the lines, pairs and marks that don't matter are flagged unimportant (spec 8.3).
DiffDetail line_changes(const DiffFile& file, const LineChangeOptions& options = {}, const RuleLines* rules = nullptr);

// The old text of a file rebuilt from its new text and the diff's hunks: the lines between hunks as they are, each hunk's
// context and removed lines in its place. Nothing when a context or added line isn't the new text's line of its number
// (the file changed since the diff, or a filter changed it), a CR at the end of the text's line aside.
std::optional<std::string> old_text_from(const DiffFile& file, std::string_view new_text);

// Both sides of a file tokenized: the new text, and the old one rebuilt from it; nothing when they don't agree with the diff.
struct SideTokens {
  fcsyntax::Tokens          old_tokens, new_tokens;
  const fcsyntax::Language* old_language = nullptr;
  const fcsyntax::Language* new_language = nullptr;
};
std::optional<SideTokens> tokenize_sides(const DiffFile& file, std::string_view new_text, const fcsyntax::Language* old_language,
                                         const fcsyntax::Language* new_language);
// Gives every hunk line its syntax runs, after its marks: a removed line those of its line in the old text, a context or added
// line those of its line in the new text.
void add_syntax_runs(const DiffFile& file, const SideTokens& sides, DiffDetail& detail);
// Both of the above; false, and no runs, when the texts don't agree with the diff.
bool add_syntax(const DiffFile& file, std::string_view new_text, const fcsyntax::Language* old_language, const fcsyntax::Language* new_language,
                DiffDetail& detail);

}  // namespace fcgit
