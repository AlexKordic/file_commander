#include "git_documents.hpp"
#include <boost/filesystem.hpp>
#include <sstream>

#include "git_repo.hpp"
#include "syntax.hpp"

#include <cstdlib>
#include <filesystem>

#include <fstream>
#include <unistd.h>

namespace fcgit {

const char* const kCommitFormat = "%H%x00%T%x00%P%x00%an%x00%ae%x00%at%x00%cn%x00%ce%x00%ct%x00%G?%x00%GS%x00%GK%x00%B";

std::optional<CommitDetail> parse_commit(std::string_view text) {
  CommitDetail out;
  std::vector<std::string_view> fields;
  size_t                        start = 0;
  for (int i = 0; i < 12; ++i) {
    auto end = text.find('\0', start);
    if (end == std::string_view::npos) return std::nullopt;
    fields.push_back(text.substr(start, end - start));
    start = end + 1;
  }
  auto number = [](std::string_view s) {
    int64_t v = 0;
    for (char c : s)
      if (c >= '0' && c <= '9') v = v * 10 + (c - '0');
    return v;
  };
  out.oid  = std::string(fields[0]);
  out.tree = std::string(fields[1]);
  for (auto p : split(fields[2], ' '))
    if (!p.empty()) out.parents.emplace_back(p);
  out.author          = std::string(fields[3]);
  out.author_email    = std::string(fields[4]);
  out.author_time     = number(fields[5]);
  out.committer       = std::string(fields[6]);
  out.committer_email = std::string(fields[7]);
  out.commit_time     = number(fields[8]);
  out.signature       = fields[9].empty() ? 'N' : fields[9][0];
  out.signer          = std::string(fields[10]);
  out.key             = std::string(fields[11]);
  out.message         = std::string(text.substr(start));
  while (!out.message.empty() && (out.message.back() == '\n' || out.message.back() == '\r')) out.message.pop_back();
  if (out.oid.empty()) return std::nullopt;
  return out;
}

std::string empty_tree(const std::string& object_format) {
  return object_format == "sha256" ? "6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321"
                                   : "4b825dc642cb6eb9a060e54bf8d69288fbee4904";
}

std::string DiffRequest::key() const {
  static const char* kinds[] = {"commit", "unstaged", "staged", "untracked", "compare"};
  std::string        out     = kinds[int(kind)];
  out += '\x1f' + base + '\x1f' + commit + '\x1f' + old_path + '\x1f' + path + '\x1f' + std::to_string(context) +
         (ignore_whitespace ? "w" : "") + '\x1f' + algorithm + (force ? "\x1f!" : "");
  return out;
}

GitCommand diff_command(const std::string& cwd, const DiffRequest& request, const std::string& object_format) {
  GitCommand command;
  command.cwd  = cwd;
  command.args = {"diff", "--no-ext-diff", "--no-color", "-U" + std::to_string(request.context), "--submodule=short"};
  if (request.ignore_whitespace) command.args.push_back("-w");
  if (!request.algorithm.empty()) command.args.push_back("--diff-algorithm=" + request.algorithm);
  switch (request.kind) {
  case DiffRequest::Kind::Commit:
  case DiffRequest::Kind::Compare:
    command.args.push_back("-M");
    command.args.push_back(request.base.empty() || request.base == "-" ? empty_tree(object_format) : request.base);
    // Compare without a commit: the base against the working tree (spec 15.3, Compare with Working Tree).
    if (!request.commit.empty() || request.kind == DiffRequest::Kind::Commit) command.args.push_back(request.commit);
    break;
  case DiffRequest::Kind::Staged:
    command.args.push_back("--cached");
    command.args.push_back("-M");
    break;
  case DiffRequest::Kind::Unstaged:
  case DiffRequest::Kind::Untracked: break;
  }
  command.args.push_back("--");
  if (!request.old_path.empty() && request.old_path != request.path) command.args.push_back(request.old_path);
  command.args.push_back(request.path);
  return command;
}

namespace {

std::string mode_text(const std::string& mode) {
  if (mode == "100755") return "executable";
  if (mode == "100644") return "regular file";
  if (mode == "120000") return "symbolic link";
  if (mode == "160000") return "submodule";
  return mode;
}

void describe(DiffDocument& doc) {
  const auto& f = doc.file;
  std::vector<std::string> notes;
  if (!f.old_mode.empty() && !f.new_mode.empty() && f.old_mode != f.new_mode)
    notes.push_back("mode " + f.old_mode + " → " + f.new_mode + " (" + mode_text(f.old_mode) + " → " + mode_text(f.new_mode) + ")");
  if (f.renamed) notes.push_back("renamed from " + f.old_path + (f.similarity ? " (" + std::to_string(f.similarity) + "% similar)" : ""));
  if (f.copied) notes.push_back("copied from " + f.old_path);
  if (f.binary) notes.push_back("binary file");
  for (const auto& hunk : f.hunks)
    for (const auto& line : hunk.lines)
      if (line.text.rfind("Subproject commit ", 0) == 0) {
        notes.push_back("submodule moved");
        goto done;
      }
done:
  std::string joined;
  for (const auto& n : notes) joined += (joined.empty() ? "" : "; ") + n;
  doc.note = joined;
}

}  // namespace

DiffDocument untracked_document(const std::string& absolute, const std::string& path, const DiffLimits& limits, bool force) {
  DiffDocument doc;
  doc.file.new_path = doc.file.old_path = path;
  doc.file.new_file = true;
  std::string data;
  int64_t     size = 0;
  if (is_on_host(absolute)) {
    // On a host the file comes over the connection whole.
    auto read = read_file(absolute);
    if (!read) {
      doc.failed = true;
      doc.error  = "The file can't be read";
      return doc;
    }
    data = std::move(*read);
    size = int64_t(data.size());
    if (size > limits.bytes && !force) {
      doc.loaded    = true;
      doc.too_large = true;
      doc.note      = "new file, " + std::to_string(size) + " bytes";
      return doc;
    }
  } else {
    std::ifstream in(absolute, std::ios::binary);
    if (!in) {
      doc.failed = true;
      doc.error  = "The file can't be read";
      return doc;
    }
    in.seekg(0, std::ios::end);
    size = int64_t(in.tellg());
    in.seekg(0);
    if (size > limits.bytes && !force) {
      doc.loaded    = true;
      doc.too_large = true;
      doc.note      = "new file, " + std::to_string(size) + " bytes";
      return doc;
    }
    data.assign(size_t(std::max<int64_t>(size, 0)), '\0');
    in.read(data.data(), std::streamsize(data.size()));
  }
  if (data.find('\0', 0) != std::string::npos && data.find('\0') < 8000) {
    doc.loaded      = true;
    doc.binary      = true;
    doc.file.binary = true;
    doc.note        = "new binary file, " + std::to_string(size) + " bytes";
    return doc;
  }
  DiffHunk hunk;
  int      line_no = 0;
  size_t   start   = 0;
  bool     final_newline = data.empty() || data.back() == '\n';
  while (start < data.size()) {
    auto end = data.find('\n', start);
    auto line = data.substr(start, end == std::string::npos ? std::string::npos : end - start);
    if (!line.empty() && line.back() == '\r') {
      // Kept as is: the view shows the carriage return.
    }
    DiffLine l;
    l.kind     = DiffLine::Kind::Added;
    l.new_line = ++line_no;
    l.text     = std::move(line);
    hunk.lines.push_back(std::move(l));
    if (end == std::string::npos) break;
    start = end + 1;
  }
  if (!final_newline) {
    DiffLine marker;
    marker.kind = DiffLine::Kind::NoNewline;
    marker.text = " No newline at end of file";
    hunk.lines.push_back(std::move(marker));
  }
  hunk.old_start = 0;
  hunk.old_count = 0;
  hunk.new_start = line_no ? 1 : 0;
  hunk.new_count = line_no;
  hunk.header    = "@@ -0,0 +" + std::to_string(hunk.new_start) + "," + std::to_string(line_no) + " @@";
  doc.text       = "diff --git a/" + path + " b/" + path + "\nnew file mode 100644\n--- /dev/null\n+++ b/" + path + "\n" + hunk.header + "\n";
  for (const auto& l : hunk.lines) doc.text += (l.kind == DiffLine::Kind::NoNewline ? "\\" : "+") + l.text + "\n";
  if (line_no) doc.file.hunks.push_back(std::move(hunk));
  doc.added  = line_no;
  doc.loaded = true;
  doc.note   = "new file";
  return doc;
}

namespace {

// The text of the diff's new side, for its syntax colors; nothing when it can't be read or is past the size limit. A new file's
// added lines are its whole text and a deleted file has none, so neither is read.
std::optional<std::string> new_side_text(GitContext& context, uint64_t repo, const std::string& work, const DiffRequest& request,
                                         const DiffDocument& doc, const DiffLimits& limits) {
  const auto& file = doc.file;
  if (file.deleted) return std::string();
  if (file.new_file || request.kind == DiffRequest::Kind::Untracked) {
    std::string text;
    for (const auto& hunk : file.hunks)
      for (const auto& line : hunk.lines)
        if (line.kind == DiffLine::Kind::Added) {
          text += line.text;
          text += '\n';
        }
    return text;
  }
  const bool working = request.kind == DiffRequest::Kind::Unstaged || (request.kind == DiffRequest::Kind::Compare && request.commit.empty());
  if (working) {
    const auto path = work + "/" + file.new_path;
    if (!is_on_host(path)) {
      std::error_code error;
      const auto      size = std::filesystem::file_size(path, error);
      if (error || int64_t(size) > limits.bytes) return std::nullopt;
    }
    auto data = read_file(path);
    if (!data || int64_t(data->size()) > limits.bytes) return std::nullopt;
    return data;
  }
  GitCommand command;
  command.cwd  = work;
  command.args = {"cat-file", "blob", (request.kind == DiffRequest::Kind::Staged ? std::string() : request.commit) + ":" + file.new_path};
  CancelToken token;
  size_t      seen   = 0;
  auto        result = run_git(context, command, repo, "diff", false, &token, [&](std::string_view chunk, bool error) {
    if (!error && (seen += chunk.size()) > size_t(limits.bytes)) token.cancel();
  });
  if (!result.ok()) return std::nullopt;
  return std::move(result.out);
}

bool special_mode(const std::string& mode) { return mode == "160000" || mode == "120000"; }  // A submodule, a symbolic link.

// The file's two texts tokenized, when its language is known and its new text can be read; a name without an extension may be
// a script whose first line says what it is.
std::optional<SideTokens> side_tokens(GitContext& context, uint64_t repo, const std::string& work, const DiffRequest& request,
                                      const DiffLimits& limits, const DiffDocument& doc) {
  const auto& file = doc.file;
  if (special_mode(file.new_mode) || special_mode(file.old_mode)) return std::nullopt;
  const auto* new_language = fcsyntax::language_for(file.new_path);
  const auto* old_language = file.old_path != file.new_path ? fcsyntax::language_for(file.old_path) : new_language;
  const auto  slash        = file.new_path.rfind('/');
  const auto  name         = file.new_path.substr(slash == std::string::npos ? 0 : slash + 1);
  const bool  shebang      = !new_language && !old_language && name.find('.') == std::string::npos;
  if (!new_language && !old_language && !shebang) return std::nullopt;
  auto text = new_side_text(context, repo, work, request, doc, limits);
  if (!text) return std::nullopt;
  if (shebang) {
    std::string_view first = file.deleted && !file.hunks.empty() && !file.hunks[0].lines.empty() ? std::string_view(file.hunks[0].lines[0].text)
                                                                                                    : std::string_view(*text).substr(0, text->find('\n'));
    new_language = old_language = fcsyntax::language_for(file.new_path, first);
    if (!new_language) return std::nullopt;
  }
  return tokenize_sides(file, *text, old_language, new_language);
}

// Pairs and marks, syntax colors and the diff rules, as Settings › Git asks (spec 8.1, 8.3). The document arrives with all of
// it at once.
void add_detail(GitContext& context, uint64_t repo, const std::string& work, const DiffRequest& request, const DiffLimits& limits,
                DiffDocument& doc) {
  const auto settings   = detail_settings();
  doc.detail            = DiffDetail{};
  doc.detail.generation = settings->generation;
  const auto& file      = doc.file;
  if (!doc.loaded || doc.binary || doc.too_large || file.hunks.empty()) return;
  size_t     set_index = 0;
  const auto path      = file.deleted ? file.old_path : file.new_path;
  const auto* set      = settings->rules ? rule_set_for(*settings->rules, path, &set_index) : nullptr;
  // The texts are read and tokenized for the colors, and for the comments rule.
  std::optional<SideTokens> sides;
  if (settings->syntax || (set && set->comments)) sides = side_tokens(context, repo, work, request, limits, doc);
  std::vector<LineView> views;
  std::string           note;
  if (set) views = rule_views(*settings->rules, set_index, file, sides ? &sides->old_tokens : nullptr, sides ? &sides->new_tokens : nullptr, note);
  const RuleLines rules{&views, set};
  doc.detail            = line_changes(file, {}, set ? &rules : nullptr);
  doc.detail.generation = settings->generation;
  if (!settings->marks) {
    for (auto& line : doc.detail.lines) line.marks = 0;
    doc.detail.runs.clear();
  }
  if (settings->syntax && sides) add_syntax_runs(file, *sides, doc.detail);
  if (!note.empty()) doc.note += (doc.note.empty() ? "" : "; ") + note;
}

DiffDocument git_document(GitContext& context, uint64_t repo, const std::string& work, const std::string& object_format,
                          const DiffRequest& request, const DiffLimits& limits) {
  DiffDocument doc;
  doc.whitespace_ignored = request.ignore_whitespace;
  auto         command = diff_command(work, request, object_format);
  auto         result  = run_git(context, command, repo, "diff", false);
  if (!result.ok()) {
    doc.failed = true;
    doc.error  = result.started ? result.err : result.spawn_error;
    return doc;
  }
  doc.loaded = true;
  if (int64_t(result.out.size()) > limits.bytes && !request.force) {
    doc.too_large = true;
    // Count lines without keeping them.
    for (size_t i = 0; i < result.out.size(); ++i)
      if (result.out[i] == '\n' && i + 1 < result.out.size()) {
        doc.added += result.out[i + 1] == '+';
        doc.removed += result.out[i + 1] == '-';
      }
    return doc;
  }
  auto files = parse_diff(result.out);
  if (!files.empty()) doc.file = std::move(files.front());
  else {
    doc.file.old_path = request.old_path.empty() ? request.path : request.old_path;
    doc.file.new_path = request.path;
  }
  doc.added   = doc.file.added();
  doc.removed = doc.file.removed();
  doc.binary  = doc.file.binary;
  if (doc.added + doc.removed > limits.lines && !request.force) {
    doc.too_large = true;
    doc.file.hunks.clear();
  } else {
    doc.text = std::move(result.out);
  }
  describe(doc);
  return doc;
}

}  // namespace

DiffDocument make_document(GitContext& context, uint64_t repo, const std::string& work, const std::string& object_format,
                           const DiffRequest& request, const DiffLimits& limits) {
  auto doc = request.kind == DiffRequest::Kind::Untracked ? untracked_document(work + "/" + request.path, request.path, limits, request.force)
                                                         : git_document(context, repo, work, object_format, request, limits);
  add_detail(context, repo, work, request, limits, doc);
  return doc;
}

std::vector<ConflictBlock> parse_conflicts(std::string_view text) {
  std::vector<ConflictBlock> out;
  ConflictBlock              common;
  enum { Common, Ours, Base, Theirs } state = Common;
  ConflictBlock block;
  size_t        start = 0;
  auto          flush_common = [&] {
    if (!common.text.empty()) out.push_back(std::move(common));
    common = ConflictBlock{};
  };
  while (start < text.size()) {
    auto end  = text.find('\n', start);
    auto line = text.substr(start, end == std::string_view::npos ? std::string_view::npos : end - start + 1);
    start     = end == std::string_view::npos ? text.size() : end + 1;
    auto marker = [&](const char* m) { return line.size() >= 7 && line.substr(0, 7) == m && (line.size() == 7 || line[7] == ' ' || line[7] == '\n'); };
    if (state == Common && marker("<<<<<<<")) {
      flush_common();
      block          = ConflictBlock{};
      block.conflict = true;
      state          = Ours;
      continue;
    }
    if (state == Ours && marker("|||||||")) { state = Base; continue; }
    if ((state == Ours || state == Base) && marker("=======")) { state = Theirs; continue; }
    if (state == Theirs && marker(">>>>>>>")) {
      out.push_back(std::move(block));
      state = Common;
      continue;
    }
    switch (state) {
    case Common: common.text.append(line); break;
    case Ours: block.ours.append(line); break;
    case Base: block.base.append(line); break;
    case Theirs: block.theirs.append(line); break;
    }
  }
  if (state != Common) {
    // Markers that don't close: keep what was read as text.
    common.text += block.ours + block.base + block.theirs;
  }
  flush_common();
  return out;
}

namespace {
// The lines of a text, each with its newline (the last may have none).
std::vector<std::string> keep_lines(const std::string& text) {
  std::vector<std::string> out;
  size_t                   start = 0;
  while (start < text.size()) {
    auto end = text.find('\n', start);
    if (end == std::string::npos) {
      out.push_back(text.substr(start));
      break;
    }
    out.push_back(text.substr(start, end - start + 1));
    start = end + 1;
  }
  return out;
}

struct Change {
  int base_start = 0, base_len = 0, new_start = 0, new_len = 0;
  int side = 0;  // 0 ours, 1 theirs
};

// `git diff -U0` hunk headers: the base range each one replaces, and the new range.
std::vector<Change> changes_of(const std::string& diff, int side) {
  std::vector<Change> out;
  for (const auto& line : split_lines(diff)) {
    if (line.rfind("@@ -", 0) != 0) continue;
    int a = 0, b = 1, c = 0, d = 1;
    auto parse = [](const std::string& range, int& start, int& len) {
      auto comma = range.find(',');
      try {
        start = std::stoi(range.substr(0, comma));
        len   = comma == std::string::npos ? 1 : std::stoi(range.substr(comma + 1));
      } catch (...) {}
    };
    auto minus = line.find(' ', 4);
    auto plus  = line.find(' ', minus + 1);
    if (minus == std::string::npos || plus == std::string::npos) continue;
    parse(line.substr(4, minus - 4), a, b);
    parse(line.substr(minus + 2, plus - minus - 2), c, d);
    Change ch;
    ch.base_start = b == 0 ? a : a - 1;  // A pure insertion goes after line a.
    ch.base_len   = b;
    ch.new_start  = d == 0 ? c : c - 1;
    ch.new_len    = d;
    ch.side       = side;
    out.push_back(ch);
  }
  return out;
}
}  // namespace

std::vector<ConflictBlock> three_way_blocks(const std::string& base_text, const std::string& ours_text, const std::string& theirs_text,
                                            const std::string& base_ours_diff, const std::string& base_theirs_diff) {
  const auto base = keep_lines(base_text), ours = keep_lines(ours_text), theirs = keep_lines(theirs_text);
  auto       all  = changes_of(base_ours_diff, 0);
  auto       more = changes_of(base_theirs_diff, 1);
  all.insert(all.end(), more.begin(), more.end());
  std::stable_sort(all.begin(), all.end(), [](const Change& x, const Change& y) { return x.base_start < y.base_start; });
  auto join = [&](int from, int to) {
    std::string s;
    for (int i = std::max(0, from); i < std::min<int>(to, int(base.size())); ++i) s += base[size_t(i)];
    return s;
  };
  std::vector<ConflictBlock> out;
  auto common = [&](const std::string& text) {
    if (text.empty()) return;
    if (!out.empty() && !out.back().conflict && out.back().side.empty()) out.back().text += text;
    else out.push_back(ConflictBlock{false, text, "", "", "", ""});
  };
  int    at = 0;
  size_t i  = 0;
  while (i < all.size()) {
    // A region: the changes whose base ranges overlap (or meet at an insertion point).
    int  start = all[i].base_start, end = all[i].base_start + all[i].base_len;
    auto first = i++;
    while (i < all.size() && (all[i].base_start < end || (all[i].base_start == end && (all[i].base_len == 0 || end == start)))) {
      end = std::max(end, all[i].base_start + all[i].base_len);
      ++i;
    }
    common(join(at, start));
    // Each side's text for the region: base with that side's changes put in.
    auto side_text = [&](int side) {
      const auto& lines = side == 0 ? ours : theirs;
      std::string s;
      int         pos = start;
      bool        any = false;
      for (auto k = first; k < i; ++k) {
        if (all[k].side != side) continue;
        any = true;
        s += join(pos, all[k].base_start);
        for (int n = all[k].new_start; n < all[k].new_start + all[k].new_len && n < int(lines.size()); ++n) s += lines[size_t(n)];
        pos = all[k].base_start + all[k].base_len;
      }
      s += join(pos, end);
      return std::make_pair(any, s);
    };
    auto [changed_ours, o] = side_text(0);
    auto [changed_theirs, th] = side_text(1);
    ConflictBlock b;
    b.base   = join(start, end);
    b.ours   = o;
    b.theirs = th;
    if (changed_ours && changed_theirs && o != th) {
      b.conflict = true;
    } else {
      b.side = changed_ours && changed_theirs ? "both" : changed_ours ? "ours" : "theirs";
      b.text = changed_ours ? o : th;
    }
    out.push_back(std::move(b));
    at = end;
  }
  common(join(at, int(base.size())));
  return out;
}

ConflictDocument make_conflict(GitContext& context, uint64_t repo, const std::string& work, const std::string& path) {
  ConflictDocument doc;
  doc.path = path;
  std::string stages[4];
  bool        present[4] = {false, false, false, false};
  for (int stage = 1; stage <= 3; ++stage) {
    GitCommand show;
    show.cwd   = work;
    show.args  = {"show", ":" + std::to_string(stage) + ":" + path};
    auto r     = run_git(context, show, repo, "conflict", false);
    present[stage] = r.ok();
    if (r.ok()) stages[stage] = std::move(r.out);
  }
  if (!present[2] && !present[3]) {
    doc.failed = true;
    doc.error  = "The file is not in conflict any more";
    return doc;
  }
  for (int stage = 1; stage <= 3; ++stage)
    if (stages[stage].find('\0') != std::string::npos) doc.binary = true;
  if (doc.binary) {
    doc.loaded = true;
    return doc;
  }
  // Merge the three versions again, with the base shown, into blocks. The versions go to a temporary folder where git
  // runs: here, or the host's /tmp for a repository on an SSH host.
  const auto host = split_host(work).host;
  std::string dir = host.empty() ? std::string("/tmp") : std::string("/tmp");
  if (const char* tmp = std::getenv("TMPDIR"); tmp && host.empty()) dir = tmp;
  std::string names[4];
  for (int stage = 1; stage <= 3; ++stage) {
    names[stage] = dir + "/fc-merge-" + std::to_string(::getpid()) + "-" + std::to_string(stage) + "-" + std::to_string(int64_t(now_seconds() * 1000));
    write_file(on_host(host, names[stage]), stages[stage]);
  }
  GitCommand merge;
  merge.cwd  = work;
  merge.args = {"merge-file", "-p", "--diff3", "-L", "ours", "-L", "base", "-L", "theirs", names[2], names[1], names[3]};
  auto r     = run_git(context, merge, repo, "conflict", false);
  // Git's own diffs of the base against each side, for the changes that merged by themselves.
  std::string diffs[2];
  for (int side = 0; side < 2; ++side) {
    GitCommand diff;
    diff.cwd  = work;
    diff.args = {"diff", "--no-index", "--no-color", "--no-ext-diff", "-U0", names[1], names[side == 0 ? 2 : 3]};
    diffs[side] = run_git(context, diff, repo, "conflict", false).out;
  }
  if (host.empty()) {
    for (int stage = 1; stage <= 3; ++stage) ::unlink(names[stage].c_str());
  } else {
    std::string error;
    std::vector<std::string> files;
    for (int stage = 1; stage <= 3; ++stage) files.push_back(names[stage].substr(5));
    remove_below(on_host(host, "/tmp"), files, error);
  }
  // merge-file exits with the number of conflicts; a negative status is an error.
  if (!r.started || r.exit_code < 0 || r.exit_code > 127) {
    doc.failed = true;
    doc.error  = r.err.empty() ? "git merge-file failed" : r.err;
    return doc;
  }
  doc.blocks = parse_conflicts(r.out);
  // The same merge with the changes that merged by themselves marked, when it finds the conflicts git found.
  auto marked = three_way_blocks(stages[1], stages[2], stages[3], diffs[0], diffs[1]);
  if (std::count_if(marked.begin(), marked.end(), [](const ConflictBlock& b) { return b.conflict; }) == r.exit_code) doc.blocks = std::move(marked);
  doc.loaded = true;
  // Was the file edited by hand since? Its markers say what is left; the text between conflicts says whether it moved.
  if (auto file = read_file(work + "/" + path)) {
    doc.file_blocks = parse_conflicts(*file);
    auto shape      = [](const std::vector<ConflictBlock>& blocks) {
      std::string out;
      for (const auto& b : blocks) out += b.conflict ? std::string("\x01") : b.text;
      return out;
    };
    doc.edited = shape(doc.file_blocks) != shape(doc.blocks);
    if (!doc.edited) doc.file_blocks.clear();
  }
  return doc;
}

ConflictDocument make_conflict_files(GitContext& context, uint64_t repo, const std::string& cwd, const std::string& base, const std::string& ours,
                                     const std::string& theirs, const std::string& merged) {
  ConflictDocument doc;
  doc.path = merged;
  for (const auto* file : {&base, &ours, &theirs}) {
    std::ifstream in(*file, std::ios::binary);
    if (!in && !file->empty()) {
      doc.failed = true;
      doc.error  = "Can't read " + *file;
      return doc;
    }
    std::string head(8000, '\0');
    in.read(head.data(), std::streamsize(head.size()));
    head.resize(size_t(in.gcount()));
    if (head.find('\0') != std::string::npos) doc.binary = true;
  }
  if (doc.binary) {
    doc.loaded = true;
    return doc;
  }
  GitCommand merge;
  merge.cwd  = cwd;
  merge.args = {"merge-file", "-p", "--diff3", "-L", "ours", "-L", "base", "-L", "theirs", ours, base.empty() ? "/dev/null" : base, theirs};
  auto r     = run_git(context, merge, repo, "mergetool", false);
  if (r.exit_code < 0 || !r.started) {
    doc.failed = true;
    doc.error  = r.err.empty() ? "git merge-file failed" : r.err;
    return doc;
  }
  doc.blocks = parse_conflicts(r.out);
  // The changes that merged by themselves, marked, when the grouping finds the conflicts git found.
  std::string diffs[2];
  for (int side = 0; side < 2; ++side) {
    GitCommand diff;
    diff.cwd  = cwd;
    diff.args = {"diff", "--no-index", "--no-color", "--no-ext-diff", "-U0", base.empty() ? "/dev/null" : base, side == 0 ? ours : theirs};
    diffs[side] = run_git(context, diff, repo, "mergetool", false).out;
  }
  auto text = [](const std::string& file) { return file.empty() ? std::string() : read_file(file).value_or(std::string()); };
  auto marked = three_way_blocks(text(base), text(ours), text(theirs), diffs[0], diffs[1]);
  if (std::count_if(marked.begin(), marked.end(), [](const ConflictBlock& b) { return b.conflict; }) == r.exit_code) doc.blocks = std::move(marked);
  doc.loaded = true;
  return doc;
}

}  // namespace fcgit
