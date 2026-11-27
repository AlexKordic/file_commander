#include "git_parse.hpp"

#include <charconv>
#include <cstring>

namespace fcgit {
namespace {

template <class T> bool to_number(std::string_view text, T& out) {
  if (text.empty()) return false;
  auto [end, ec] = std::from_chars(text.data(), text.data() + text.size(), out);
  return ec == std::errc() && end == text.data() + text.size();
}

int64_t number_or(std::string_view text, int64_t fallback = 0) {
  int64_t value = fallback;
  return to_number(text, value) ? value : fallback;
}

bool starts_with(std::string_view text, std::string_view prefix) { return text.substr(0, prefix.size()) == prefix; }

// Splits `line` into exactly `count` space-separated fields, the last one taking the rest.
std::vector<std::string_view> fields(std::string_view line, size_t count) {
  std::vector<std::string_view> out;
  size_t                        start = 0;
  while (out.size() + 1 < count) {
    auto space = line.find(' ', start);
    if (space == std::string_view::npos) break;
    out.push_back(line.substr(start, space - start));
    start = space + 1;
  }
  out.push_back(line.substr(start));
  return out;
}

}  // namespace

std::optional<GitVersion> parse_version(std::string_view text) {
  constexpr std::string_view prefix = "git version ";
  auto                       at     = text.find(prefix);
  if (at == std::string_view::npos) return std::nullopt;
  auto rest = text.substr(at + prefix.size());
  while (!rest.empty() && (rest.back() == '\n' || rest.back() == '\r')) rest.remove_suffix(1);
  GitVersion version;
  version.text = std::string(rest);
  int  parts[3] = {0, 0, 0};
  size_t i = 0;
  int    part = 0;
  bool   any = false;
  while (i < rest.size() && part < 3) {
    char c = rest[i];
    if (c >= '0' && c <= '9') {
      parts[part] = parts[part] * 10 + (c - '0');
      any         = true;
    } else if (c == '.') {
      ++part;
    } else {
      break;
    }
    ++i;
  }
  if (!any) return std::nullopt;
  version.major = parts[0];
  version.minor = parts[1];
  version.patch = parts[2];
  return version;
}

std::vector<std::string> split_lines(std::string_view text) {
  std::vector<std::string> out;
  for (auto line : split(text, '\n')) {
    if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
    out.emplace_back(line);
  }
  return out;
}

std::vector<std::string_view> split(std::string_view text, char separator) {
  std::vector<std::string_view> out;
  size_t                        start = 0;
  while (start < text.size()) {
    auto end = text.find(separator, start);
    if (end == std::string_view::npos) {
      out.push_back(text.substr(start));
      break;
    }
    out.push_back(text.substr(start, end - start));
    start = end + 1;
  }
  return out;
}

uint32_t parse_mode(std::string_view octal) {
  uint32_t mode = 0;
  for (char c : octal) {
    if (c < '0' || c > '7') return 0;
    mode = mode * 8 + uint32_t(c - '0');
  }
  return mode;
}

// --- status

Status parse_status(std::string_view z) {
  Status out;
  auto   records = split(z, '\0');
  for (size_t i = 0; i < records.size(); ++i) {
    auto record = records[i];
    if (record.empty()) continue;
    if (record[0] == '#') {
      auto f = fields(record, 3);
      if (f.size() < 2) continue;
      auto key   = f[1];
      auto value = f.size() > 2 ? f[2] : std::string_view();
      if (key == "branch.oid") out.branch.oid = std::string(value);
      else if (key == "branch.head") out.branch.head = std::string(value);
      else if (key == "branch.upstream") out.branch.upstream = std::string(value);
      else if (key == "branch.ab") {
        auto ab = fields(value, 2);
        if (ab.size() == 2) {
          out.branch.has_upstream_counts = true;
          out.branch.ahead               = int(number_or(ab[0].substr(ab[0].starts_with("+") ? 1 : 0)));
          out.branch.behind              = int(number_or(ab[1].substr(ab[1].starts_with("-") ? 1 : 0)));
        }
      } else if (key == "stash") {
        out.branch.stashes = int(number_or(value));
      }
      continue;
    }
    StatusEntry entry;
    switch (record[0]) {
    case '1': {
      auto f = fields(record, 9);
      if (f.size() != 9 || f[1].size() != 2) {
        ++out.unreadable;
        continue;
      }
      entry.kind          = StatusEntry::Kind::Changed;
      entry.index         = f[1][0];
      entry.worktree      = f[1][1];
      entry.submodule     = std::string(f[2]);
      entry.mode_head     = parse_mode(f[3]);
      entry.mode_index    = parse_mode(f[4]);
      entry.mode_worktree = parse_mode(f[5]);
      entry.oid_head      = std::string(f[6]);
      entry.oid_index     = std::string(f[7]);
      entry.path          = std::string(f[8]);
      break;
    }
    case '2': {
      auto f = fields(record, 10);
      if (f.size() != 10 || f[1].size() != 2 || i + 1 >= records.size()) {
        ++out.unreadable;
        continue;
      }
      entry.kind          = StatusEntry::Kind::Renamed;
      entry.index         = f[1][0];
      entry.worktree      = f[1][1];
      entry.submodule     = std::string(f[2]);
      entry.mode_head     = parse_mode(f[3]);
      entry.mode_index    = parse_mode(f[4]);
      entry.mode_worktree = parse_mode(f[5]);
      entry.oid_head      = std::string(f[6]);
      entry.oid_index     = std::string(f[7]);
      if (!f[8].empty()) {
        entry.rename_kind = f[8][0];
        entry.score       = int(number_or(f[8].substr(1)));
      }
      entry.path      = std::string(f[9]);
      entry.orig_path = std::string(records[++i]);
      break;
    }
    case 'u': {
      auto f = fields(record, 11);
      if (f.size() != 11 || f[1].size() != 2) {
        ++out.unreadable;
        continue;
      }
      entry.kind          = StatusEntry::Kind::Unmerged;
      entry.index         = f[1][0];
      entry.worktree      = f[1][1];
      entry.submodule     = std::string(f[2]);
      entry.mode_worktree = parse_mode(f[6]);
      entry.path          = std::string(f[10]);
      break;
    }
    case '?':
    case '!': {
      if (record.size() < 3) {
        ++out.unreadable;
        continue;
      }
      entry.kind     = record[0] == '?' ? StatusEntry::Kind::Untracked : StatusEntry::Kind::Ignored;
      entry.index    = record[0];
      entry.worktree = record[0];
      entry.path     = std::string(record.substr(2));
      break;
    }
    default: ++out.unreadable; continue;
    }
    out.entries.push_back(std::move(entry));
  }
  return out;
}

// --- refs

const char* const kRefFormat =
  "%(refname)%00%(objectname)%00%(objecttype)%00%(*objectname)%00%(upstream)%00%(upstream:track,nobracket)%00%(push)%00%(HEAD)%00%("
  "worktreepath)%00%(creatordate:unix)%00%(contents:subject)";

void parse_track(RefRecord& ref) {
  ref.ahead = ref.behind = 0;
  ref.gone               = ref.track == "gone";
  for (auto part : split(ref.track, ',')) {
    while (!part.empty() && part.front() == ' ') part.remove_prefix(1);
    if (starts_with(part, "ahead ")) ref.ahead = int(number_or(part.substr(6)));
    else if (starts_with(part, "behind ")) ref.behind = int(number_or(part.substr(7)));
  }
}

std::vector<RefRecord> parse_refs(std::string_view text) {
  std::vector<RefRecord> out;
  for (auto line : split(text, '\n')) {
    auto f = split(line, '\0');
    // split() drops a trailing empty field; pad to the expected count.
    if (f.size() < 2) continue;
    while (f.size() < 11) f.push_back({});
    RefRecord ref;
    ref.full     = std::string(f[0]);
    ref.oid      = std::string(f[1]);
    ref.type     = std::string(f[2]);
    ref.peeled   = std::string(f[3]);
    ref.upstream = std::string(f[4]);
    ref.track    = std::string(f[5]);
    ref.push     = std::string(f[6]);
    ref.head     = f[7] == "*";
    ref.worktree = std::string(f[8]);
    ref.date     = number_or(f[9]);
    ref.subject  = std::string(f[10]);
    parse_track(ref);
    if (!ref.full.empty()) out.push_back(std::move(ref));
  }
  return out;
}

// --- log

const char* const kLogFormat = "%H%x00%P%x00%an%x00%ae%x00%at%x00%cn%x00%ce%x00%ct%x00%s";

std::vector<LogRecord> parse_log(std::string_view text, std::string* rest) {
  std::vector<LogRecord> out;
  size_t                 start = 0;
  while (start < text.size()) {
    auto end = text.find('\n', start);
    if (end == std::string_view::npos) {
      if (rest) *rest = std::string(text.substr(start));
      return out;
    }
    auto line = text.substr(start, end - start);
    start     = end + 1;
    auto f    = split(line, '\0');
    if (f.size() < 8) continue;
    while (f.size() < 9) f.push_back({});
    LogRecord record;
    record.oid = std::string(f[0]);
    for (auto parent : split(f[1], ' '))
      if (!parent.empty()) record.parents.emplace_back(parent);
    record.author          = std::string(f[2]);
    record.author_email    = std::string(f[3]);
    record.author_time     = number_or(f[4]);
    record.committer       = std::string(f[5]);
    record.committer_email = std::string(f[6]);
    record.commit_time     = number_or(f[7]);
    record.subject         = std::string(f[8]);
    if (!record.oid.empty()) out.push_back(std::move(record));
  }
  if (rest) rest->clear();
  return out;
}

// --- numstat

std::vector<NumstatEntry> parse_numstat(std::string_view z) {
  std::vector<NumstatEntry> out;
  auto                      records = split(z, '\0');
  for (size_t i = 0; i < records.size(); ++i) {
    auto record = records[i];
    // "added\tremoved\tpath", or "added\tremoved\t" followed by old and new paths as records of their own.
    auto t1 = record.find('\t');
    if (t1 == std::string_view::npos) continue;
    auto t2 = record.find('\t', t1 + 1);
    if (t2 == std::string_view::npos) continue;
    NumstatEntry entry;
    auto         a = record.substr(0, t1), r = record.substr(t1 + 1, t2 - t1 - 1);
    entry.binary  = a == "-" || r == "-";
    entry.added   = entry.binary ? 0 : number_or(a);
    entry.removed = entry.binary ? 0 : number_or(r);
    auto path     = record.substr(t2 + 1);
    if (path.empty()) {
      if (i + 2 >= records.size()) break;
      entry.orig_path = std::string(records[++i]);
      entry.path      = std::string(records[++i]);
    } else {
      entry.path = std::string(path);
    }
    out.push_back(std::move(entry));
  }
  return out;
}

// --- raw

std::vector<RawEntry> parse_raw(std::string_view z) {
  std::vector<RawEntry> out;
  auto                  records = split(z, '\0');
  for (size_t i = 0; i < records.size(); ++i) {
    auto record = records[i];
    if (record.empty() || record[0] != ':') continue;
    // A combined diff (merges) starts with "::"; those are read elsewhere.
    if (record.size() > 1 && record[1] == ':') {
      ++i;
      continue;
    }
    auto f = fields(record.substr(1), 5);
    if (f.size() != 5 || f[4].empty()) continue;
    RawEntry entry;
    entry.old_mode = parse_mode(f[0]);
    entry.new_mode = parse_mode(f[1]);
    entry.old_oid  = std::string(f[2]);
    entry.new_oid  = std::string(f[3]);
    entry.status   = f[4][0];
    entry.score    = int(number_or(f[4].substr(1)));
    if (i + 1 >= records.size()) break;
    if (entry.status == 'R' || entry.status == 'C') {
      if (i + 2 >= records.size()) break;
      entry.orig_path = std::string(records[++i]);
      entry.path      = std::string(records[++i]);
    } else {
      entry.path = std::string(records[++i]);
    }
    out.push_back(std::move(entry));
  }
  return out;
}

// --- unified diff

int64_t DiffFile::added() const {
  int64_t n = 0;
  for (const auto& hunk : hunks)
    for (const auto& line : hunk.lines) n += line.kind == DiffLine::Kind::Added;
  return n;
}

int64_t DiffFile::removed() const {
  int64_t n = 0;
  for (const auto& hunk : hunks)
    for (const auto& line : hunk.lines) n += line.kind == DiffLine::Kind::Removed;
  return n;
}

namespace {

// "-12,3" or "+7" into start and count.
void range(std::string_view text, int& start, int& count) {
  if (!text.empty() && (text[0] == '-' || text[0] == '+')) text.remove_prefix(1);
  auto comma = text.find(',');
  start      = int(number_or(text.substr(0, comma)));
  count      = comma == std::string_view::npos ? 1 : int(number_or(text.substr(comma + 1)));
}

bool parse_hunk_header(std::string_view line, DiffHunk& hunk) {
  // @@ -a,b +c,d @@ section
  if (!starts_with(line, "@@ ")) return false;
  auto close = line.find(" @@", 3);
  if (close == std::string_view::npos) return false;
  auto ranges = split(line.substr(3, close - 3), ' ');
  if (ranges.size() != 2) return false;
  range(ranges[0], hunk.old_start, hunk.old_count);
  range(ranges[1], hunk.new_start, hunk.new_count);
  hunk.header = std::string(line);
  auto after  = line.substr(close + 3);
  if (!after.empty() && after[0] == ' ') after.remove_prefix(1);
  hunk.section = std::string(after);
  return true;
}

std::string unquote_path(std::string_view text) {
  // Paths with special characters are quoted C-style unless core.quotePath=false; tabs and newlines still are.
  if (text.size() < 2 || text.front() != '"' || text.back() != '"') return std::string(text);
  std::string out;
  for (size_t i = 1; i + 1 < text.size(); ++i) {
    char c = text[i];
    if (c != '\\' || i + 2 >= text.size()) {
      out += c;
      continue;
    }
    char e = text[++i];
    switch (e) {
    case 'n': out += '\n'; break;
    case 't': out += '\t'; break;
    case '"': out += '"'; break;
    case '\\': out += '\\'; break;
    case 'a': out += '\a'; break;
    case 'b': out += '\b'; break;
    case 'f': out += '\f'; break;
    case 'r': out += '\r'; break;
    case 'v': out += '\v'; break;
    default:
      if (e >= '0' && e <= '7' && i + 2 < text.size()) {
        int value = (e - '0') * 64 + (text[i + 1] - '0') * 8 + (text[i + 2] - '0');
        out += char(value);
        i += 2;
      } else {
        out += e;
      }
    }
  }
  return out;
}

std::string strip_side(std::string_view path) {
  auto p = unquote_path(path);
  if (p.size() > 2 && (p.compare(0, 2, "a/") == 0 || p.compare(0, 2, "b/") == 0)) return p.substr(2);
  return p;
}

}  // namespace

std::vector<DiffFile> parse_diff(std::string_view text) {
  std::vector<DiffFile> out;
  DiffFile*             file = nullptr;
  DiffHunk*             hunk = nullptr;
  int                   old_line = 0, new_line = 0;
  for (auto line : split(text, '\n')) {
    if (starts_with(line, "diff --git ") || starts_with(line, "diff --cc ") || starts_with(line, "diff --combined ")) {
      out.emplace_back();
      file = &out.back();
      hunk = nullptr;
      // "diff --git a/x b/x": both paths are filled again from ---/+++ or rename lines when present.
      auto rest = line.substr(line.find(' ', 5) + 1);
      if (starts_with(line, "diff --git ")) {
        auto mid = rest.find(" b/");
        if (rest.size() > 2 && rest[0] == 'a' && rest[1] == '/' && mid != std::string_view::npos) {
          file->old_path = std::string(rest.substr(2, mid - 2));
          file->new_path = std::string(rest.substr(mid + 3));
        }
      } else {
        file->old_path = file->new_path = std::string(rest);
      }
      continue;
    }
    if (!file) continue;
    if (hunk && !line.empty() && (line[0] == ' ' || line[0] == '+' || line[0] == '-' || line[0] == '\\')) {
      DiffLine entry;
      switch (line[0]) {
      case ' ':
        entry.kind     = DiffLine::Kind::Context;
        entry.old_line = old_line++;
        entry.new_line = new_line++;
        break;
      case '+':
        entry.kind     = DiffLine::Kind::Added;
        entry.new_line = new_line++;
        break;
      case '-':
        entry.kind     = DiffLine::Kind::Removed;
        entry.old_line = old_line++;
        break;
      default: entry.kind = DiffLine::Kind::NoNewline; break;
      }
      entry.text = std::string(line.substr(1));
      hunk->lines.push_back(std::move(entry));
      continue;
    }
    if (hunk && line.empty()) {
      // An empty context line can lose its leading space in some tools; treat it as context only inside the hunk's counts.
      int seen_old = 0, seen_new = 0;
      for (const auto& l : hunk->lines) {
        seen_old += l.kind == DiffLine::Kind::Context || l.kind == DiffLine::Kind::Removed;
        seen_new += l.kind == DiffLine::Kind::Context || l.kind == DiffLine::Kind::Added;
      }
      if (seen_old < hunk->old_count && seen_new < hunk->new_count) {
        DiffLine entry;
        entry.old_line = old_line++;
        entry.new_line = new_line++;
        hunk->lines.push_back(std::move(entry));
      }
      continue;
    }
    DiffHunk candidate;
    if (parse_hunk_header(line, candidate)) {
      file->hunks.push_back(std::move(candidate));
      hunk     = &file->hunks.back();
      old_line = hunk->old_start;
      new_line = hunk->new_start;
      continue;
    }
    hunk = nullptr;
    file->extended.emplace_back(line);
    if (starts_with(line, "--- ")) {
      auto p = line.substr(4);
      if (p != "/dev/null") file->old_path = strip_side(p);
    } else if (starts_with(line, "+++ ")) {
      auto p = line.substr(4);
      if (p != "/dev/null") file->new_path = strip_side(p);
    } else if (starts_with(line, "new file mode ")) {
      file->new_file = true;
      file->new_mode = std::string(line.substr(14));
    } else if (starts_with(line, "deleted file mode ")) {
      file->deleted  = true;
      file->old_mode = std::string(line.substr(18));
    } else if (starts_with(line, "old mode ")) {
      file->old_mode = std::string(line.substr(9));
    } else if (starts_with(line, "new mode ")) {
      file->new_mode = std::string(line.substr(9));
    } else if (starts_with(line, "rename from ")) {
      file->renamed  = true;
      file->old_path = unquote_path(line.substr(12));
    } else if (starts_with(line, "rename to ")) {
      file->renamed  = true;
      file->new_path = unquote_path(line.substr(10));
    } else if (starts_with(line, "copy from ")) {
      file->copied   = true;
      file->old_path = unquote_path(line.substr(10));
    } else if (starts_with(line, "copy to ")) {
      file->copied   = true;
      file->new_path = unquote_path(line.substr(8));
    } else if (starts_with(line, "similarity index ")) {
      file->similarity = int(number_or(line.substr(17, line.size() - 18)));
    } else if (starts_with(line, "Binary files ") || starts_with(line, "GIT binary patch")) {
      file->binary = true;
    } else if (starts_with(line, "index ")) {
      // "index abc..def 100644": the mode is the file's when unchanged.
      auto space = line.find(' ', 6);
      if (space != std::string_view::npos && file->old_mode.empty() && file->new_mode.empty()) {
        file->old_mode = file->new_mode = std::string(line.substr(space + 1));
      }
    }
  }
  return out;
}

// --- worktrees

std::vector<WorktreeRecord> parse_worktrees(std::string_view z) {
  std::vector<WorktreeRecord> out;
  WorktreeRecord*             current = nullptr;
  for (auto field : split(z, '\0')) {
    if (field.empty()) {
      current = nullptr;
      continue;
    }
    if (starts_with(field, "worktree ")) {
      out.emplace_back();
      current       = &out.back();
      current->path = std::string(field.substr(9));
      continue;
    }
    if (!current) continue;
    if (starts_with(field, "HEAD ")) current->head = std::string(field.substr(5));
    else if (starts_with(field, "branch ")) current->branch = std::string(field.substr(7));
    else if (field == "bare") current->bare = true;
    else if (field == "detached") current->detached = true;
    else if (field == "locked" || starts_with(field, "locked ")) {
      current->locked = true;
      if (field.size() > 7) current->lock_reason = std::string(field.substr(7));
    } else if (field == "prunable" || starts_with(field, "prunable ")) {
      current->prunable = true;
      if (field.size() > 9) current->prune_reason = std::string(field.substr(9));
    }
  }
  return out;
}

// --- stashes

const char* const kStashFormat = "%gd%x00%H%x00%ct%x00%gs%x00%P";

std::vector<StashRecord> parse_stashes(std::string_view text) {
  std::vector<StashRecord> out;
  for (auto line : split(text, '\n')) {
    auto f = split(line, '\0');
    if (f.size() < 3) continue;
    while (f.size() < 5) f.push_back({});
    StashRecord record;
    record.name    = std::string(f[0]);
    record.oid     = std::string(f[1]);
    record.time    = number_or(f[2]);
    record.subject = std::string(f[3]);
    record.base    = std::string(f[4].substr(0, f[4].find(' ')));
    out.push_back(std::move(record));
  }
  return out;
}

// --- config

std::vector<ConfigEntry> parse_config(std::string_view z) {
  std::vector<ConfigEntry> out;
  auto                     records = split(z, '\0');
  for (size_t i = 0; i + 2 < records.size(); i += 3) {
    ConfigEntry entry;
    entry.scope  = std::string(records[i]);
    entry.origin = std::string(records[i + 1]);
    auto kv      = records[i + 2];
    auto nl      = kv.find('\n');
    entry.key    = std::string(kv.substr(0, nl));
    if (nl != std::string_view::npos) entry.value = std::string(kv.substr(nl + 1));
    out.push_back(std::move(entry));
  }
  return out;
}

// --- errors

const char* error_kind_name(ErrorKind kind) {
  switch (kind) {
  case ErrorKind::None: return "none";
  case ErrorKind::Unknown: return "unknown";
  case ErrorKind::NotRepository: return "not_repository";
  case ErrorKind::Untrusted: return "untrusted";
  case ErrorKind::Locked: return "locked";
  case ErrorKind::AuthenticationFailed: return "authentication_failed";
  case ErrorKind::PushRejected: return "push_rejected";
  case ErrorKind::NoUpstream: return "no_upstream";
  case ErrorKind::LocalChangesInTheWay: return "local_changes";
  case ErrorKind::Conflict: return "conflict";
  case ErrorKind::HookFailed: return "hook_failed";
  case ErrorKind::NothingToCommit: return "nothing_to_commit";
  case ErrorKind::NotFound: return "not_found";
  case ErrorKind::Cancelled: return "cancelled";
  }
  return "unknown";
}

ErrorKind classify_error(int exit_code, std::string_view err, std::string_view out) {
  if (exit_code == 0) return ErrorKind::None;
  auto has = [&](std::string_view needle) { return err.find(needle) != std::string_view::npos || out.find(needle) != std::string_view::npos; };
  if (has("detected dubious ownership")) return ErrorKind::Untrusted;
  if (has("not a git repository")) return ErrorKind::NotRepository;
  if (has("index.lock") && (has("File exists") || has("Unable to create"))) return ErrorKind::Locked;
  if (has("Authentication failed") || has("Permission denied (publickey") || has("could not read Username") ||
      has("could not read Password") || has("terminal prompts disabled"))
    return ErrorKind::AuthenticationFailed;
  if (has("[rejected]") || has("non-fast-forward") || has("fetch first") || has("Updates were rejected")) return ErrorKind::PushRejected;
  if (has("There is no tracking information") || has("has no upstream branch")) return ErrorKind::NoUpstream;
  if (has("would be overwritten by") || has("Please commit your changes or stash them")) return ErrorKind::LocalChangesInTheWay;
  if (has("CONFLICT") || has("Automatic merge failed") || has("could not apply")) return ErrorKind::Conflict;
  if (has("hook") && (has("failed") || has("declined") || has("exit"))) return ErrorKind::HookFailed;
  if (has("nothing to commit") || has("no changes added to commit") || has("nothing added to commit")) return ErrorKind::NothingToCommit;
  if (has("did not match any") || has("unknown revision") || has("bad revision") || has("not a valid object name") || has("does not exist"))
    return ErrorKind::NotFound;
  return ErrorKind::Unknown;
}

}  // namespace fcgit
