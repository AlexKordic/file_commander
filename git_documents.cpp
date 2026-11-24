#include "git_documents.hpp"
#include <boost/filesystem.hpp>
#include <sstream>

#include "git_repo.hpp"

#include <cstdlib>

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
    command.args.push_back(request.commit);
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
  std::ifstream in(absolute, std::ios::binary);
  if (!in) {
    doc.failed = true;
    doc.error  = "The file can't be read";
    return doc;
  }
  in.seekg(0, std::ios::end);
  auto size = int64_t(in.tellg());
  in.seekg(0);
  if (size > limits.bytes && !force) {
    doc.loaded    = true;
    doc.too_large = true;
    doc.note      = "new file, " + std::to_string(size) + " bytes";
    return doc;
  }
  std::string data(size_t(std::max<int64_t>(size, 0)), '\0');
  in.read(data.data(), std::streamsize(data.size()));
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

DiffDocument make_document(GitContext& context, uint64_t repo, const std::string& work, const std::string& object_format,
                           const DiffRequest& request, const DiffLimits& limits) {
  if (request.kind == DiffRequest::Kind::Untracked)
    return untracked_document(work + "/" + request.path, request.path, limits, request.force);
  DiffDocument doc;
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
  // Merge the three versions again, with the base shown, into blocks.
  std::string dir = "/tmp";
  if (const char* tmp = std::getenv("TMPDIR")) dir = tmp;
  std::string names[4];
  for (int stage = 1; stage <= 3; ++stage) {
    names[stage] = dir + "/fc-merge-" + std::to_string(::getpid()) + "-" + std::to_string(stage) + "-" + std::to_string(int64_t(now_seconds() * 1000));
    std::ofstream out(names[stage], std::ios::binary);
    out << stages[stage];
  }
  GitCommand merge;
  merge.cwd  = work;
  merge.args = {"merge-file", "-p", "--diff3", "-L", "ours", "-L", "base", "-L", "theirs", names[2], names[1], names[3]};
  auto r     = run_git(context, merge, repo, "conflict", false);
  for (int stage = 1; stage <= 3; ++stage) ::unlink(names[stage].c_str());
  // merge-file exits with the number of conflicts; a negative status is an error.
  if (!r.started || r.exit_code < 0 || r.exit_code > 127) {
    doc.failed = true;
    doc.error  = r.err.empty() ? "git merge-file failed" : r.err;
    return doc;
  }
  doc.blocks = parse_conflicts(r.out);
  doc.loaded = true;
  // Was the file edited by hand since? Its markers say what is left; the text between conflicts says whether it moved.
  std::ifstream in((boost::filesystem::path(work) / path).native(), std::ios::binary);
  if (in) {
    std::stringstream file;
    file << in.rdbuf();
    doc.file_blocks = parse_conflicts(file.str());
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

}  // namespace fcgit
