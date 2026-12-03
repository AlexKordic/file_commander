#pragma once
// Syntax colors (spec 8.1): a tokenizer driven by language definitions, which are data (syntax/*.json, built into the engine).
// It finds comments, strings, numbers, keywords, types and the like, line by line, and the state each line starts in. No Git
// in it, so any text page can use it.

#include <cstdint>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace fcsyntax {

// What a run of text is; operators and punctuation are plain.
enum class Category : uint8_t { Plain = 0, Comment, String, Number, Keyword, Type, Function, Constant, Preprocessor, Variable, Count };
const char* category_name(Category c);

// A colored run of one line, in bytes of the line.
struct Run {
  uint32_t start = 0, length = 0;
  Category category = Category::Plain;
};

// A comment or a string: an opening and a closing sequence. With a delimiter chosen where it starts, the opening is
// prefix + delimiter + open, and the closing close + delimiter + suffix (R"x(…)x", r#"…"#, #"…"#, [==[…]==]).
struct Delimited {
  std::string              prefix;
  bool                     dynamic = false;
  std::string              delimiter_chars, delimiter_except;  // The delimiter: characters from a set, or any but these.
  int                      delimiter_min = 0, delimiter_max = 0;
  std::string              open, close, suffix;
  char                     escape = 0;
  bool                     multiline = false, nested = false, char_literal = false, line_start = false, word_start = false;
  bool                     close_line_start = false;  // Closes only at a line's start (Markdown fences).
  bool                     closed_on_line   = false;  // Only a string when it closes on its line (Markdown's `code`); else plain.
  std::vector<std::string> interpolations;            // "\(", "${", "$(": code up to the matching bracket.
  Category                 category = Category::String;
};

struct LineComment {
  std::string text;
  bool        word_start = false, line_start = false;
};

// A line that starts with `prefix` is one run (a Markdown heading, a TOML section).
struct LineRule {
  std::string prefix;
  Category    category   = Category::Keyword;
  bool        need_space = false;  // The prefix's characters must be followed by a space ("# Title", not "#tag").
};

struct Language {
  std::string              name;
  std::vector<std::string> extensions, filenames, shebangs;
  bool                     ignore_case = false;
  std::string              identifier_start, identifier_chars;  // Extra characters, such as `$` or `-`.
  std::vector<LineComment> line_comments;
  std::vector<Delimited>   delimited;  // Block comments, then strings, each in the order they are tried.
  std::vector<LineRule>    line_rules;
  bool                     numbers          = true;
  char                     number_separator = 0;
  std::string              preprocessor;  // "#"
  bool                     preprocessor_line_start = true, include_strings = false;
  std::vector<std::string> attributes;       // "@", "#[", "#!["
  std::string              variable;         // "$"
  std::vector<std::string> string_prefixes;  // r, b, f, u8… right before a quote.
  std::vector<std::string> type_suffixes;    // "_t"
  std::string              key_before;       // ":" or "=": a name (or a string, with string_keys) right before it is a key…
  std::string              key_after;        // …at a line's start, or after one of these ("{;" in CSS)…
  std::string              key_not_before;   // …unless one of these follows later on the line ("{": a CSS selector such as a:hover {).
  bool                     string_keys = false;
  bool calls = false, macro_calls = false, capitalized_types = false, caps_constants = false, heredoc = false, regex_literals = false;
  struct Hash {
    using is_transparent = void;
    size_t operator()(std::string_view v) const { return std::hash<std::string_view>{}(v); }
  };
  std::unordered_map<std::string, Category, Hash, std::equal_to<>> words;
  std::unordered_map<std::string, Category, Hash, std::equal_to<>> line_words;  // Keywords only as a line's first word (Dockerfile).

  // Made from the above by prepare().
  struct Starter {
    uint8_t  kind;  // 0 line comment, 1 delimited, 2 preprocessor, 3 attribute, 4 variable, 5 heredoc, 6 regular expression
    uint16_t index;
  };
  std::vector<Starter> starters[256];
  bool                 ident_start[256] = {}, ident_char[256] = {};
  void                 prepare();
};

struct Tokens {
  std::vector<Run>      runs;        // Every line's runs in order; touching runs of one category are one run.
  std::vector<uint32_t> line_first;  // Line i has runs [line_first[i], line_first[i + 1]); one more entry than lines.
  std::vector<uint32_t> line_state;  // The state at the start of line i: 0 in plain code; equal when the states are. One more for the end.
  size_t                lines() const { return line_first.empty() ? 0 : line_first.size() - 1; }
};

// Lines end at '\n' only, so a CR stays in its line, as in a diff's lines. A line over `long_line` bytes is scanned for the
// state but gets no runs.
constexpr size_t kLongLine = 10000;
Tokens tokenize(const Language& language, std::string_view text);

// A language definition from its JSON text; throws std::exception on a malformed one.
Language parse_language(std::string_view json);

// The built-in languages (syntax/*.json), read once.
const std::vector<Language>& languages();
// A file's language: by its exact name, then its extension (any case), then a "#!" first line; nullptr for none.
const Language* language_for(std::string_view path, std::string_view first_line = {});
const Language* language_named(std::string_view name);

}  // namespace fcsyntax
