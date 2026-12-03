internal import CFCEngine
internal import CxxStdlib
import Foundation

// The Git view's values and calls (doc/dev/git_spec.md, section 20.2). The
// engine runs git on its own workers; these calls never wait for git.

public struct GitProgram: Equatable, Sendable {
  public var ready = false, usable = false
  public var path = "", version = "", error = "", searched = ""
  public init() {}
}

public struct GitTab: Hashable, Sendable, Identifiable {
  public enum State: Int, Sendable { case opening, ready, failed }
  public var id: UInt64 = 0
  public var title = "", path = "", alias = ""
  public var state = State.opening
  public var error = "", errorKind = "", owner = ""
  public var changes = false
  public var branch = ""
  public init() {}
}

public struct GitRecent: Hashable, Sendable, Identifiable {
  public var path = "", name = ""
  public var opened = 0.0
  public var exists = true
  public var id: String { path }
  public init() {}
}

public struct GitRepo: Equatable, Sendable {
  public var present = false
  public var id: UInt64 = 0, revision: UInt64 = 0
  public var name = "", path = "", gitDirectory = ""
  public var bare = false, shallow = false, detached = false, unborn = false
  public var branch = "", headOID = "", upstream = ""
  public var ahead = 0, behind = 0, stashes = 0
  public var hasUpstream = false, upstreamGone = false
  public var operation = ""
  public var operationStep = 0, operationTotal = 0
  public var operationHead = "", operationOnto = "", operationMessage = ""
  /// The commit being merged, applied or reverted, and where a rebase stopped (pick, edit, break, reword…).
  public var operationIncoming = "", operationStop = ""
  public var operationDone: [String] = [], operationTodo: [String] = []
  public var staged = 0, unstaged = 0, untracked = 0, conflicted = 0
  public var loaded = false, refreshing = false, busy = false
  public var statusMilliseconds = 0.0
  public var statusError = ""
  public init() {}
  public var changeCount: Int { staged + unstaged + untracked + conflicted }
}

public struct GitLogEntry: Hashable, Sendable, Identifiable {
  public var id: UInt64 = 0
  public var command = "", folder = "", purpose = "", output = "", errors = "", errorKind = ""
  public var changing = false, running = false, cancelled = false
  public var started = 0.0, milliseconds = 0.0
  public var exitCode = -1
  public init() {}
  public var succeeded: Bool { !running && exitCode == 0 && !cancelled }
}

public extension Engine {
  var gitProgram: GitProgram {
    let p = fce.git_program()
    var out = GitProgram()
    out.ready = p.ready
    out.usable = p.usable
    out.path = String(p.path)
    out.version = String(p.version)
    out.error = String(p.error)
    out.searched = String(p.searched)
    return out
  }

  /// Settings › Git: the program ("" finds it), extra environment as NAME=VALUE, and the helpers.
  func gitConfigure(binary: String, environment: [String], askpass: String, editor: String) {
    fce.git_configure(std.string(binary), Engine.cxx(environment), std.string(askpass), std.string(editor))
  }

  var gitTabs: [GitTab] {
    fce.git_tabs().map { t in
      var tab = GitTab()
      tab.id = t.id
      tab.title = String(t.title)
      tab.path = String(t.path)
      tab.alias = String(t.alias)
      tab.state = GitTab.State(rawValue: Int(t.state)) ?? .failed
      tab.error = String(t.error)
      tab.errorKind = String(t.error_kind)
      tab.owner = String(t.owner)
      tab.changes = t.changes
      tab.branch = String(t.branch)
      return tab
    }
  }
  var gitActiveTab: UInt64 { fce.git_active_tab() }
  @discardableResult func gitOpen(_ folder: String, activate: Bool = true) -> UInt64 {
    let tab = fce.git_open(std.string(folder), activate); drain(); return tab
  }
  func gitTab(for folder: String) -> UInt64 { fce.git_tab_for(std.string(folder)) }
  func gitActivate(_ tab: UInt64) { fce.git_activate(tab); drain() }
  func gitClose(_ tab: UInt64) { fce.git_close(tab); drain() }
  func gitMoveTab(_ tab: UInt64, to index: Int) { fce.git_move_tab(tab, Int32(index)); drain() }
  func gitRenameTab(_ tab: UInt64, alias: String) { fce.git_rename_tab(tab, std.string(alias)); drain() }
  @discardableResult func gitReopenClosed() -> UInt64 { let tab = fce.git_reopen_closed(); drain(); return tab }
  func gitTrust(_ tab: UInt64) { fce.git_trust(tab); drain() }
  func gitRefresh(_ tab: UInt64) { fce.git_refresh(tab); drain() }

  var gitRecent: [GitRecent] {
    fce.git_recent().map { r in
      var recent = GitRecent()
      recent.path = String(r.path)
      recent.name = String(r.name)
      recent.opened = r.opened
      recent.exists = r.exists
      return recent
    }
  }
  func gitForgetRecent(_ path: String) { fce.git_forget_recent(std.string(path)); drain() }

  func gitRepo(_ tab: UInt64) -> GitRepo {
    let r = fce.git_repo(tab)
    var repo = GitRepo()
    repo.present = r.present
    repo.id = r.id
    repo.revision = r.revision
    repo.name = String(r.name)
    repo.path = String(r.path)
    repo.gitDirectory = String(r.git_dir)
    repo.bare = r.bare
    repo.shallow = r.shallow
    repo.detached = r.detached
    repo.unborn = r.unborn
    repo.branch = String(r.branch)
    repo.headOID = String(r.head_oid)
    repo.upstream = String(r.upstream)
    repo.ahead = Int(r.ahead)
    repo.behind = Int(r.behind)
    repo.stashes = Int(r.stashes)
    repo.hasUpstream = r.has_upstream
    repo.upstreamGone = r.upstream_gone
    repo.operation = String(r.operation)
    repo.operationStep = Int(r.operation_step)
    repo.operationTotal = Int(r.operation_total)
    repo.operationHead = String(r.operation_head)
    repo.operationOnto = String(r.operation_onto)
    repo.operationMessage = String(r.operation_message)
    repo.operationIncoming = String(r.operation_incoming)
    repo.operationStop = String(r.operation_stop)
    repo.operationDone = Engine.strings(r.operation_done)
    repo.operationTodo = Engine.strings(r.operation_todo)
    repo.staged = Int(r.staged)
    repo.unstaged = Int(r.unstaged)
    repo.untracked = Int(r.untracked)
    repo.conflicted = Int(r.conflicted)
    repo.loaded = r.loaded
    repo.refreshing = r.refreshing
    repo.busy = r.busy
    repo.statusMilliseconds = r.status_ms
    repo.statusError = String(r.status_error)
    return repo
  }

  func gitLog(_ tab: UInt64, reads: Bool) -> [GitLogEntry] {
    fce.git_log(tab, reads).map { e in
      var entry = GitLogEntry()
      entry.id = e.id
      entry.command = String(e.command)
      entry.folder = String(e.folder)
      entry.purpose = String(e.purpose)
      entry.output = String(e.output)
      entry.errors = String(e.errors)
      entry.errorKind = String(e.error_kind)
      entry.changing = e.changing
      entry.running = e.running
      entry.cancelled = e.cancelled
      entry.started = e.started
      entry.milliseconds = e.ms
      entry.exitCode = Int(e.exit_code)
      return entry
    }
  }
}

// MARK: - References, history, commits, diffs, changes (M1)

public struct GitRef: Hashable, Sendable, Identifiable {
  public enum Kind: String, Sendable { case branch, remote, tag, other }
  public var full = "", name = "", remote = "", oid = "", target = "", upstream = "", worktree = "", subject = ""
  public var kind = Kind.branch
  public var ahead = 0, behind = 0
  public var current = false, gone = false, annotated = false, hidden = false
  public var date: Int64 = 0
  public var id: String { full }
  public init() {}
}

public struct GitStash: Hashable, Sendable, Identifiable {
  public var name = "", oid = "", subject = ""
  public var time: Int64 = 0
  public var id: String { name }
  public init() {}
}

public struct GitGraphSegment: Hashable, Sendable {
  public enum Kind: Int, Sendable { case through, intoNode, outOfNode }
  public var from = 0, to = 0, color = 0
  public var kind = Kind.through
}

public struct GitHistoryRow: Hashable, Sendable, Identifiable {
  public var index: Int64 = 0
  public var oid = "", subject = "", author = "", email = "", committer = ""
  public var authorTime: Int64 = 0, commitTime: Int64 = 0
  public var parents = 0
  public var lane = 0, color = 0, width = 1
  public var segments: [GitGraphSegment] = []
  /// "kind:name": current, branch, remote, tag, head.
  public var refs: [String] = []
  public var parentOIDs: [String] = []
  public var isHead = false
  /// A merge whose side branch is folded away (spec 5.3).
  public var folded = false
  public var id: String { oid }
  public init() {}
}

public struct GitHistoryState: Equatable, Sendable {
  public var count: Int64 = 0
  public var loading = false, complete = false, truncated = false
  public var error = ""
  public var revision: UInt64 = 0, generation: UInt64 = 0
  public init() {}
}

public struct GitFileChange: Hashable, Sendable, Identifiable {
  public var path = "", origPath = "", status = ""
  public var added: Int64 = 0, removed: Int64 = 0
  public var binary = false, submodule = false, modeChanged = false
  public var score = 0
  public var oldMode: UInt32 = 0, newMode: UInt32 = 0
  public var id: String { origPath.isEmpty ? path : origPath + "\u{1f}" + path }
  public init() {}
}

public struct GitCommit: Equatable, Sendable {
  public var loaded = false, failed = false
  public var error = "", oid = "", tree = ""
  public var parents: [String] = []
  public var author = "", authorEmail = "", committer = "", committerEmail = ""
  public var authorTime: Int64 = 0, commitTime: Int64 = 0
  public var signature = "none", signer = "", key = ""
  public var message = ""
  public var files: [GitFileChange] = []
  public var againstParent = 0
  public init() {}
  public var subject: String { String(message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "") }
  public var body: String {
    guard let newline = message.firstIndex(of: "\n") else { return "" }
    return message[message.index(after: newline)...].trimmingCharacters(in: .newlines)
  }
}

public struct GitDiffQuery: Hashable, Sendable {
  public enum Kind: Int, Sendable { case commit, unstaged, staged, untracked, compare }
  public var kind = Kind.unstaged
  public var commit = "", base = "", path = "", oldPath = "", algorithm = ""
  public var context = 3
  public var ignoreWhitespace = false, force = false
  public init() {}
}

public struct GitDiffLine: Hashable, Sendable {
  public enum Kind: Int, Sendable { case context, added, removed, noNewline, hunkHeader }
  public var kind = Kind.context
  public var oldLine = 0, newLine = 0, hunk = -1
  public var text = ""
  /// The row of its partner: a removed line's added line and back (spec 8.1); -1 for none.
  public var pair = -1
  /// Its runs in `GitDiff.runs`: `markCount` change marks sorted by start, then `syntaxCount` syntax runs.
  public var runStart = 0, markCount = 0, syntaxCount = 0
  public var flags: UInt8 = 0

  public init(kind: Kind = .context, oldLine: Int = 0, newLine: Int = 0, hunk: Int = -1, text: String = "", pair: Int = -1) {
    self.kind = kind
    self.oldLine = oldLine
    self.newLine = newLine
    self.hunk = hunk
    self.text = text
    self.pair = pair
  }
}

extension GitDiffLine {
  /// Whether a line's runs, which count bytes of the engine's text, hold for its Swift text: invalid UTF-8 is repaired on the
  /// way into Swift with U+FFFD, which is never shorter, so a different length means the offsets moved and the runs go.
  public static func runsHold(_ text: String, engineBytes: Int) -> Bool { text.utf8.count == engineBytes }
}

/// A range of a diff line's text in UTF-8 bytes: a change mark (kind 0) or a syntax run.
public struct GitDiffRun: Hashable, Sendable {
  public var start: UInt32 = 0, length: UInt32 = 0
  public var kind: UInt8 = 0, flags: UInt8 = 0
  /// Mark flags: only whitespace changed; the rules say it doesn't matter.
  public static let whitespace: UInt8 = 1, unimportant: UInt8 = 2

  public init(start: UInt32 = 0, length: UInt32 = 0, kind: UInt8 = 0, flags: UInt8 = 0) {
    self.start = start
    self.length = length
    self.kind = kind
    self.flags = flags
  }
}

public struct GitDiff: Equatable, Sendable {
  public var loaded = false, failed = false, binary = false, tooLarge = false, newFile = false, deleted = false
  public var error = "", note = "", path = "", oldPath = "", text = ""
  public var added: Int64 = 0, removed: Int64 = 0
  public var hunks = 0
  public var version: UInt64 = 0
  public var lines: [GitDiffLine] = []
  public var runs: [GitDiffRun] = []
  /// The language of the syntax runs; empty without colors.
  public var language = ""
  /// Every changed line is unimportant under the diff rules (spec 8.3).
  public var unimportantOnly = false
  public init() {}

  /// A line's syntax runs, after its marks.
  public func syntax(_ line: GitDiffLine) -> ArraySlice<GitDiffRun> {
    let start = line.runStart + line.markCount
    guard line.syntaxCount > 0, start + line.syntaxCount <= runs.count else { return [] }
    return runs[start..<start + line.syntaxCount]
  }

  /// A line's change marks.
  public func marks(_ line: GitDiffLine) -> ArraySlice<GitDiffRun> {
    guard line.markCount > 0, line.runStart + line.markCount <= runs.count else { return [] }
    return runs[line.runStart..<line.runStart + line.markCount]
  }
}

/// One rule set of Settings › Git › Diff Rules (spec 8.3): which differences don't matter for files its masks match. The first
/// set that matches a file applies; one without masks matches every file.
public struct GitDiffRuleSet: Codable, Hashable, Sendable, Identifiable {
  public var id = UUID()
  public var name = ""
  public var masks: [String] = []
  public var leading = false, trailing = false, amount = false, allSpace = false
  public var blankLines = false, lineEnds = false, comments = false, letterCase = false
  public var textPatterns: [String] = [], linePatterns: [String] = []
  public init(name: String = "", masks: [String] = []) {
    self.name = name
    self.masks = masks
  }

  /// Every field is optional, so a file from an older version keeps its values.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
    id = value(.id, UUID())
    name = value(.name, "")
    masks = value(.masks, [])
    leading = value(.leading, false)
    trailing = value(.trailing, false)
    amount = value(.amount, false)
    allSpace = value(.allSpace, false)
    blankLines = value(.blankLines, false)
    lineEnds = value(.lineEnds, false)
    comments = value(.comments, false)
    letterCase = value(.letterCase, false)
    textPatterns = value(.textPatterns, [])
    linePatterns = value(.linePatterns, [])
  }

  /// Whether any rule of the set is on.
  public var any: Bool {
    leading || trailing || amount || allSpace || blankLines || lineEnds || comments || letterCase || !textPatterns.isEmpty || !linePatterns.isEmpty
  }
}

/// A pattern of a rule set: whether it compiled (why not, and where), and whether matching gave up on it since.
public struct GitPatternState: Hashable, Sendable {
  public var set = 0, index = 0
  public var line = false
  public var ok = true, off = false
  public var message = ""
  public var position = -1
}

/// A pattern tried on a sample line.
public struct GitPatternCheck: Hashable, Sendable {
  public var ok = true
  public var message = ""
  public var position = -1
  /// What it matches, in UTF-8 bytes of the sample.
  public var matches: [Range<Int>] = []
}

public struct GitChange: Hashable, Sendable, Identifiable {
  public enum Group: Int, Sendable, CaseIterable { case conflicts, workingDirectory, untracked, staged }
  public var path = "", origPath = "", status = "", conflict = ""
  public var group = Group.workingDirectory
  public var added: Int64 = 0, removed: Int64 = 0
  public var binary = false, submodule = false, modeChanged = false, intentToAdd = false, folder = false
  public var id: String { "\(group.rawValue)\u{1f}\(path)" }
  public init() {}
}

public extension Engine {
  func gitRefs(_ tab: UInt64) -> [GitRef] {
    fce.git_refs(tab).map { r in
      var ref = GitRef()
      ref.full = String(r.full)
      ref.name = String(r.name)
      ref.kind = GitRef.Kind(rawValue: String(r.kind)) ?? .other
      ref.remote = String(r.remote)
      ref.oid = String(r.oid)
      ref.target = String(r.target)
      ref.upstream = String(r.upstream)
      ref.worktree = String(r.worktree)
      ref.subject = String(r.subject)
      ref.ahead = Int(r.ahead)
      ref.behind = Int(r.behind)
      ref.current = r.current
      ref.gone = r.gone
      ref.annotated = r.annotated
      ref.hidden = r.hidden
      ref.date = r.date
      return ref
    }
  }

  func gitStashes(_ tab: UInt64) -> [GitStash] {
    fce.git_stashes(tab).map { s in
      var stash = GitStash()
      stash.name = String(s.name)
      stash.oid = String(s.oid)
      stash.subject = String(s.subject)
      stash.time = s.time
      return stash
    }
  }

  func gitHistoryState(_ tab: UInt64) -> GitHistoryState {
    let s = fce.git_history_state(tab)
    var state = GitHistoryState()
    state.count = s.count
    state.loading = s.loading
    state.complete = s.complete
    state.truncated = s.truncated
    state.error = String(s.error)
    state.revision = s.revision
    state.generation = s.generation
    return state
  }

  func gitHistoryRows(_ tab: UInt64, from: Int, count: Int) -> [GitHistoryRow] {
    Engine.historyRows(fce.git_history_rows(tab, Int64(from), Int64(count)))
  }

  internal static func historyRows(_ rows: fce.GitHistoryRows) -> [GitHistoryRow] {
    rows.map { r in
      var row = GitHistoryRow()
      row.index = r.index
      row.oid = String(r.oid)
      row.subject = String(r.subject)
      row.author = String(r.author)
      row.email = String(r.email)
      row.committer = String(r.committer)
      row.authorTime = r.author_time
      row.commitTime = r.commit_time
      row.parents = Int(r.parents)
      row.lane = Int(r.lane)
      row.color = Int(r.color)
      row.width = Int(r.width)
      row.segments = r.segments.map {
        GitGraphSegment(from: Int($0.from), to: Int($0.to), color: Int($0.color), kind: GitGraphSegment.Kind(rawValue: Int($0.kind)) ?? .through)
      }
      row.refs = Engine.strings(r.refs)
      row.parentOIDs = Engine.strings(r.parent_oids)
      row.folded = r.folded
      row.isHead = r.head
      return row
    }
  }

  func gitHistoryIndex(_ tab: UInt64, oid: String) -> Int? {
    let index = fce.git_history_index(tab, std.string(oid))
    return index < 0 ? nil : Int(index)
  }

  func gitSetHistoryFolding(_ tab: UInt64, fold: Bool, unfolded: [String]) {
    fce.git_set_history_folding(tab, fold, Engine.cxx(unfolded))
    drain()
  }

  func gitSetHistoryOptions(_ tab: UInt64, order: Int, limit: Int, firstParent: Bool, currentOnly: Bool, hidden: [String]) {
    fce.git_set_history_options(tab, Int32(order), Int64(limit), firstParent, currentOnly, Engine.cxx(hidden))
  }

  func gitRequestCommit(_ tab: UInt64, oid: String, againstParent: Int = 0) {
    fce.git_request_commit(tab, std.string(oid), Int32(againstParent))
  }

  func gitCommit(_ tab: UInt64, oid: String, againstParent: Int = 0) -> GitCommit {
    let c = fce.git_commit(tab, std.string(oid), Int32(againstParent))
    var commit = GitCommit()
    commit.loaded = c.loaded
    commit.failed = c.failed
    commit.error = String(c.error)
    commit.oid = String(c.oid)
    commit.tree = String(c.tree)
    commit.parents = Engine.strings(c.parents)
    commit.author = String(c.author)
    commit.authorEmail = String(c.author_email)
    commit.committer = String(c.committer)
    commit.committerEmail = String(c.committer_email)
    commit.authorTime = c.author_time
    commit.commitTime = c.commit_time
    commit.signature = String(c.signature)
    commit.signer = String(c.signer)
    commit.key = String(c.key)
    commit.message = String(c.message)
    commit.againstParent = Int(c.against_parent)
    commit.files = c.files.map { f in
      var file = GitFileChange()
      file.path = String(f.path)
      file.origPath = String(f.orig_path)
      file.status = String(f.status)
      file.added = f.added
      file.removed = f.removed
      file.binary = f.binary
      file.submodule = f.submodule
      file.modeChanged = f.mode_changed
      file.score = Int(f.score)
      file.oldMode = f.old_mode
      file.newMode = f.new_mode
      return file
    }
    return commit
  }

  /// Asks for a diff document; returns its key (the document arrives with a later revision).
  func gitRequestDiff(_ tab: UInt64, _ query: GitDiffQuery) -> String {
    var q = fce.GitDiffQuery()
    q.kind = Int32(query.kind.rawValue)
    q.commit = std.string(query.commit)
    q.base = std.string(query.base)
    q.path = std.string(query.path)
    q.old_path = std.string(query.oldPath)
    q.algorithm = std.string(query.algorithm)
    q.context = Int32(query.context)
    q.ignore_whitespace = query.ignoreWhitespace
    q.force = query.force
    return String(fce.git_request_diff(tab, q))
  }

  func gitDiff(_ tab: UInt64, key: String) -> GitDiff {
    let d = fce.git_diff(tab, std.string(key))
    var diff = GitDiff()
    diff.loaded = d.loaded
    diff.failed = d.failed
    diff.binary = d.binary
    diff.tooLarge = d.too_large
    diff.newFile = d.new_file
    diff.deleted = d.deleted
    diff.error = String(d.error)
    diff.note = String(d.note)
    diff.path = String(d.path)
    diff.oldPath = String(d.old_path)
    diff.text = String(d.text)
    diff.added = d.added
    diff.removed = d.removed
    diff.hunks = Int(d.hunks)
    diff.version = d.version
    diff.lines = d.lines.map {
      var line = GitDiffLine(kind: GitDiffLine.Kind(rawValue: Int($0.kind)) ?? .context, oldLine: Int($0.old_line), newLine: Int($0.new_line),
                             hunk: Int($0.hunk), text: String($0.text), pair: Int($0.pair))
      if GitDiffLine.runsHold(line.text, engineBytes: $0.text.size()) {
        line.runStart = Int($0.run_start)
        line.markCount = Int($0.mark_count)
        line.syntaxCount = Int($0.syntax_count)
      }
      line.flags = $0.flags
      return line
    }
    diff.runs = d.runs.map { GitDiffRun(start: $0.start, length: $0.length, kind: $0.kind, flags: $0.flags) }
    diff.language = String(d.language)
    diff.unimportantOnly = d.unimportant_only
    return diff
  }

  func gitDiffVersion(_ tab: UInt64, key: String) -> UInt64 { fce.git_diff_version(tab, std.string(key)) }

  func gitSetDiffLimits(lines: Int, bytes: Int) { fce.git_set_diff_limits(Int64(lines), Int64(bytes)) }

  /// What diff documents carry beside git's lines: changes inside lines, syntax colors, the diff rules. Returns the state
  /// of every pattern of the rules.
  @discardableResult
  func gitSetDiffDetail(marks: Bool, syntax: Bool, rules: [GitDiffRuleSet] = []) -> [GitPatternState] {
    var options = fce.GitDiffDetailOptions()
    options.marks = marks
    options.syntax = syntax
    for set in rules {
      var r = fce.GitDiffRuleSet()
      r.name = std.string(set.name)
      for mask in set.masks { r.masks.push_back(std.string(mask)) }
      r.leading = set.leading
      r.trailing = set.trailing
      r.amount = set.amount
      r.all_space = set.allSpace
      r.blank_lines = set.blankLines
      r.line_ends = set.lineEnds
      r.comments = set.comments
      r.letter_case = set.letterCase
      for p in set.textPatterns { r.text_patterns.push_back(std.string(p)) }
      for p in set.linePatterns { r.line_patterns.push_back(std.string(p)) }
      options.rules.push_back(r)
    }
    return Self.patternStates(fce.git_set_diff_detail(options))
  }

  /// The patterns' states now: those switched off since the rules were set too.
  func gitDiffRuleState() -> [GitPatternState] { Self.patternStates(fce.git_diff_rule_state()) }

  private static func patternStates(_ states: fce.GitPatternStates) -> [GitPatternState] {
    states.map {
      GitPatternState(set: Int($0.set), index: Int($0.index), line: $0.line, ok: $0.ok, off: $0.off, message: String($0.message), position: Int($0.position))
    }
  }

  /// The language the diffs color a file in, by its name; empty for none.
  func gitLanguage(for path: String) -> String { String(fce.git_language_for(std.string(path))) }

  /// A pattern tried on a sample line: whether it compiles, and the UTF-8 byte ranges it matches.
  func gitCheckDiffPattern(_ pattern: String, sample: String) -> GitPatternCheck {
    let c = fce.git_check_diff_pattern(std.string(pattern), std.string(sample))
    return GitPatternCheck(ok: c.ok, message: String(c.message), position: Int(c.position),
                           matches: c.matches.map { Int($0.start)..<Int($0.start + $0.length) })
  }

  func gitChanges(_ tab: UInt64) -> [GitChange] {
    fce.git_changes(tab).map { c in
      var change = GitChange()
      change.path = String(c.path)
      change.origPath = String(c.orig_path)
      change.status = String(c.status)
      change.conflict = String(c.conflict)
      change.group = GitChange.Group(rawValue: Int(c.group)) ?? .workingDirectory
      change.added = c.added
      change.removed = c.removed
      change.binary = c.binary
      change.submodule = c.submodule
      change.modeChanged = c.mode_changed
      change.intentToAdd = c.intent_to_add
      change.folder = c.folder
      return change
    }
  }
}

// MARK: - Changing the working tree and the index (M2)

public struct GitActionResult: Sendable {
  public var id: UInt64 = 0, tab: UInt64 = 0
  public var name = ""
  public var ok = true
  public var errorKind = "", message = "", output = "", value = ""
  public init() {}
}

public struct GitCommitOptions: Sendable {
  public var message = "", author = "", date = ""
  public var amend = false, noVerify = false, signoff = false, allowEmpty = false, all = false
  /// 0 as configured, 1 sign, 2 don't sign.
  public var sign = 0
  public init() {}
}

public struct GitIdentity: Equatable, Sendable {
  public var name = "", email = "", origin = ""
  public var signs = false
  public var commentChar = "#", cleanup = "", templateText = ""
  public init() {}
}

public extension Engine {
  func gitTakeResults() -> [GitActionResult] {
    fce.git_take_results().map { r in
      var result = GitActionResult()
      result.id = r.id
      result.tab = r.tab
      result.name = String(r.name)
      result.ok = r.ok
      result.errorKind = String(r.error_kind)
      result.message = String(r.message)
      result.output = String(r.output)
      result.value = String(r.value)
      return result
    }
  }

  @discardableResult func gitStage(_ tab: UInt64, paths: [String]) -> UInt64 { let id = fce.git_stage(tab, Engine.cxx(paths)); drain(); return id }
  @discardableResult func gitUnstage(_ tab: UInt64, paths: [String]) -> UInt64 { let id = fce.git_unstage(tab, Engine.cxx(paths)); drain(); return id }
  @discardableResult func gitDiscard(_ tab: UInt64, paths: [String]) -> UInt64 { let id = fce.git_discard(tab, Engine.cxx(paths)); drain(); return id }
  @discardableResult func gitDeleteUntracked(_ tab: UInt64, paths: [String]) -> UInt64 {
    let id = fce.git_delete_untracked(tab, Engine.cxx(paths)); drain(); return id
  }
  @discardableResult func gitStageAll(_ tab: UInt64, trackedOnly: Bool) -> UInt64 { let id = fce.git_stage_all(tab, trackedOnly); drain(); return id }
  @discardableResult func gitUnstageAll(_ tab: UInt64) -> UInt64 { let id = fce.git_unstage_all(tab); drain(); return id }

  /// mode: 0 stage, 1 unstage, 2 discard. `lines` index GitDiff.lines; a hunk header row stands for its hunk.
  @discardableResult func gitApplyLines(_ tab: UInt64, key: String, lines: [Int], mode: Int) -> UInt64 {
    var list = fce.GitLineList()
    for line in lines { list.push_back(Int64(line)) }
    let id = fce.git_apply_lines(tab, std.string(key), list, Int32(mode))
    drain()
    return id
  }

  @discardableResult func gitCommitChanges(_ tab: UInt64, _ options: GitCommitOptions) -> UInt64 {
    var o = fce.GitCommitOptions()
    o.message = std.string(options.message)
    o.author = std.string(options.author)
    o.date = std.string(options.date)
    o.amend = options.amend
    o.no_verify = options.noVerify
    o.signoff = options.signoff
    o.allow_empty = options.allowEmpty
    o.all = options.all
    o.sign = Int32(options.sign)
    let id = fce.git_commit_changes(tab, o)
    drain()
    return id
  }

  func gitConfig(_ tab: UInt64, _ key: String) -> String { String(fce.git_config_get(tab, std.string(key))) }

  func gitIdentity(_ tab: UInt64) -> GitIdentity {
    let i = fce.git_identity(tab)
    var identity = GitIdentity()
    identity.name = String(i.name)
    identity.email = String(i.email)
    identity.origin = String(i.origin)
    identity.signs = i.signs
    identity.commentChar = String(i.comment_char)
    identity.cleanup = String(i.cleanup)
    identity.templateText = String(i.template_text)
    return identity
  }

  func gitHeadMessage(_ tab: UInt64) -> String { String(fce.git_head_message(tab)) }

  @discardableResult func gitSetConfig(_ tab: UInt64, key: String, value: String, global: Bool) -> UInt64 {
    let id = fce.git_set_config(tab, std.string(key), std.string(value), global)
    drain()
    return id
  }
}

// MARK: - Commands built by sheets (M3)

public struct GitStep: Sendable {
  public var args: [String]
  public var prompt = false, allowFailure = false
  public var input = ""
  public init(_ args: [String], prompt: Bool = false, allowFailure: Bool = false, input: String = "") {
    self.args = args
    self.prompt = prompt
    self.allowFailure = allowFailure
    self.input = input
  }
}

public struct GitRunning: Equatable, Sendable {
  public var present = false
  public var name = "", progress = "", command = ""
  public var started = 0.0
  public init() {}
}

public extension Engine {
  private static func steps(_ steps: [GitStep]) -> fce.GitStepList {
    var list = fce.GitStepList()
    for s in steps {
      var step = fce.GitStep()
      step.args = Engine.cxx(s.args)
      step.prompt = s.prompt
      step.allow_failure = s.allowFailure
      step.input = std.string(s.input)
      list.push_back(step)
    }
    return list
  }

  /// Runs the steps as one action in the tab's repository. refresh 0 reads everything again afterwards.
  @discardableResult func gitRun(_ tab: UInt64, name: String, steps: [GitStep], refresh: Int = 0) -> UInt64 {
    let id = fce.git_run(tab, std.string(name), Engine.steps(steps), Int32(refresh))
    drain()
    return id
  }

  /// Runs the steps in a folder without a repository tab (clone, create); `open` is opened in a tab afterwards.
  @discardableResult func gitRun(in folder: String, name: String, steps: [GitStep], open: String) -> UInt64 {
    let id = fce.git_run_in(std.string(folder), std.string(name), Engine.steps(steps), std.string(open))
    drain()
    return id
  }

  func gitRunning(_ tab: UInt64) -> GitRunning {
    let r = fce.git_running(tab)
    var running = GitRunning()
    running.present = r.present
    running.name = String(r.name)
    running.progress = String(r.progress)
    running.command = String(r.command)
    running.started = r.started
    return running
  }

  func gitCancel(_ tab: UInt64) { fce.git_cancel(tab) }

  func gitRemotes(_ tab: UInt64) -> [String] { Engine.strings(fce.git_remotes(tab)) }
}

// MARK: - Conflicts and rewriting (M4)

public struct GitRead: Equatable, Sendable {
  public var loaded = false, ok = false
  public var out = "", err = ""
}

public struct GitConflictBlock: Hashable, Sendable {
  public var conflict = false
  public var text = "", ours = "", base = "", theirs = ""
  /// A change that merged by itself: "ours", "theirs" or "both"; empty for text neither side changed.
  public var side = ""
}

public struct GitConflict: Equatable, Sendable {
  public var loaded = false, failed = false, binary = false
  public var error = "", path = ""
  public var blocks: [GitConflictBlock] = []
  /// The file was edited since the conflict arose; `fileBlocks` are read from its markers.
  public var edited = false
  public var fileBlocks: [GitConflictBlock] = []
  public init() {}
}

public extension Engine {
  func gitRequestConflict(_ tab: UInt64, path: String) { fce.git_request_conflict(tab, std.string(path)) }

  /// fc git mergetool: three files, read with gitConflict(tab, path: merged).
  func gitRequestConflictFiles(_ tab: UInt64, base: String, ours: String, theirs: String, merged: String) {
    fce.git_request_conflict_files(tab, std.string(base), std.string(ours), std.string(theirs), std.string(merged))
  }

  func gitConflict(_ tab: UInt64, path: String) -> GitConflict {
    let c = fce.git_conflict(tab, std.string(path))
    var conflict = GitConflict()
    conflict.loaded = c.loaded
    conflict.failed = c.failed
    conflict.binary = c.binary
    conflict.error = String(c.error)
    conflict.path = String(c.path)
    conflict.blocks = c.blocks.map { GitConflictBlock(conflict: $0.conflict, text: String($0.text), ours: String($0.ours), base: String($0.base), theirs: String($0.theirs), side: String($0.side)) }
    conflict.edited = c.edited
    conflict.fileBlocks = c.file_blocks.map { GitConflictBlock(conflict: $0.conflict, text: String($0.text), ours: String($0.ours), base: String($0.base), theirs: String($0.theirs), side: String($0.side)) }
    return conflict
  }

  /// A file or folder as of `rev`, written to `destination` (spec 15.3).
  @discardableResult func gitSaveVersion(_ tab: UInt64, rev: String, path: String, destination: String) -> UInt64 {
    let id = fce.git_save_version(tab, std.string(rev), std.string(path), std.string(destination))
    drain()
    return id
  }

  @discardableResult func gitRestoreVersion(_ tab: UInt64, rev: String, path: String) -> UInt64 {
    let id = fce.git_restore_version(tab, std.string(rev), std.string(path))
    drain()
    return id
  }

  @discardableResult func gitSaveResolution(_ tab: UInt64, path: String, text: String, stage: Bool) -> UInt64 {
    let id = fce.git_save_resolution(tab, std.string(path), std.string(text), stage)
    drain()
    return id
  }

  /// mode: 0 soft, 1 mixed, 2 keep, 3 hard (a snapshot is taken first).
  @discardableResult func gitReset(_ tab: UInt64, commit: String, mode: Int) -> UInt64 {
    let id = fce.git_reset(tab, std.string(commit), Int32(mode))
    drain()
    return id
  }

  /// An interactive rebase with a prepared to-do list; each message goes with the commit git asks at (spec 12.3).
  @discardableResult func gitRewrite(_ tab: UInt64, name: String, base: String, todo: String, messageKeys: [String], messages: [String],
                                     autostash: Bool, editContents: Bool, updateRefs: Bool, keepMerges: Bool = false) -> UInt64 {
    let id = fce.git_rewrite(tab, std.string(name), std.string(base), std.string(todo), Engine.cxx(messageKeys), Engine.cxx(messages), autostash,
                             editContents, updateRefs, keepMerges)
    drain()
    return id
  }

  /// A read-only command for a preview: returns its key; the answer comes with `gitRead`.
  func gitRequestRead(_ tab: UInt64, args: [String]) -> String { String(fce.git_request_read(tab, Engine.cxx(args))) }
  /// The same, read again whenever the working tree or the references change.
  func gitRequestReadLive(_ tab: UInt64, args: [String]) -> String { String(fce.git_request_read_live(tab, Engine.cxx(args))) }

  func gitRead(_ tab: UInt64, key: String) -> GitRead {
    let r = fce.git_read(tab, std.string(key))
    return GitRead(loaded: r.loaded, ok: r.ok, out: String(r.out), err: String(r.err))
  }
}

// MARK: - Undo and redo (spec 12.6)

public struct GitUndoEntry: Identifiable, Hashable, Sendable {
  public var id: UInt64 = 0
  public var name = "", kind = ""
  public var time: Double = 0
  public var undone = false
  /// A push or another change on a remote: listed, never undone.
  public var remote: Bool { kind == "remote" }
}

public extension Engine {
  /// The actions done in the tab's repository, oldest first.
  func gitUndoList(_ tab: UInt64) -> [GitUndoEntry] {
    fce.git_undo_list(tab).map { GitUndoEntry(id: $0.id, name: String($0.name), kind: String($0.kind), time: $0.time, undone: $0.undone) }
  }

  /// Undoes the newest action, or every one back to `backTo`. 0 when there is nothing to undo.
  @discardableResult func gitUndo(_ tab: UInt64, backTo: UInt64 = 0) -> UInt64 {
    let id = fce.git_undo(tab, backTo)
    drain()
    return id
  }

  @discardableResult func gitRedo(_ tab: UInt64, upTo: UInt64 = 0) -> UInt64 {
    let id = fce.git_redo(tab, upTo)
    drain()
    return id
  }

  func gitSetUndoLimits(days: Int, entries: Int) { fce.git_set_undo_limits(Int32(days), Int32(entries)) }
}

// MARK: - Search (spec 14)

public struct GitSearch: Equatable, Sendable {
  public var active = false, running = false, fileTerms = false
  public var query = "", error = ""
  public var errorAt = -1, count = 0
  public var revision: UInt64 = 0
  public init() {}
}

public extension Engine {
  func gitSearch(_ tab: UInt64, query: String) {
    fce.git_search(tab, std.string(query))
    drain()
  }

  func gitSearchState(_ tab: UInt64) -> GitSearch {
    let s = fce.git_search_state(tab)
    var out = GitSearch()
    out.active = s.active
    out.running = s.running
    out.fileTerms = s.file_terms
    out.query = String(s.query)
    out.error = String(s.error)
    out.errorAt = Int(s.error_at)
    out.count = Int(s.count)
    out.revision = s.revision
    return out
  }

  func gitSearchRows(_ tab: UInt64, from: Int, count: Int) -> [GitHistoryRow] {
    Engine.historyRows(fce.git_search_rows(tab, Int64(from), Int64(count)))
  }

  func gitSearchIndex(_ tab: UInt64, oid: String) -> Int? {
    let i = fce.git_search_index(tab, std.string(oid))
    return i < 0 ? nil : Int(i)
  }

  func gitSearchPaths(_ tab: UInt64, oid: String) -> [String] { Engine.strings(fce.git_search_paths(tab, std.string(oid))) }

  func gitSearchPeople(_ tab: UInt64, prefix: String, committers: Bool) -> [String] {
    Engine.strings(fce.git_search_people(tab, std.string(prefix), committers))
  }
}

// MARK: - Blame (spec 15.2)

public struct GitBlameCommit: Hashable, Sendable {
  public var oid = "", author = "", email = "", summary = ""
  public var time: Int64 = 0
  public var uncommitted = false
}

public struct GitBlameRun: Hashable, Sendable {
  public var start = 0, count = 0, commit = -1, sourceLine = 0
  public var filename = "", previousOID = "", previousPath = ""
}

public struct GitBlame: Equatable, Sendable {
  public var loaded = false, done = false, failed = false, binary = false
  public var error = "", path = "", rev = ""
  public var lines: [String] = []
  public var runs: [GitBlameRun] = []
  public var commits: [GitBlameCommit] = []
  public var version: UInt64 = 0
  public init() {}
}

public extension Engine {
  func gitRequestBlame(_ tab: UInt64, path: String, rev: String, ignoreWhitespace: Bool, followMoves: Bool, skipListed: Bool, reload: Bool) -> String {
    let key = String(fce.git_request_blame(tab, std.string(path), std.string(rev), ignoreWhitespace, followMoves, skipListed, reload))
    if reload { drain() }
    return key
  }

  func gitBlame(_ tab: UInt64, key: String) -> GitBlame {
    // The whole document is copied only when it changed.
    let version = fce.git_blame_version(tab, std.string(key))
    if let cached = blameCache[key], cached.version == version { return cached }
    let b = fce.git_blame(tab, std.string(key))
    var out = GitBlame()
    out.loaded = b.loaded
    out.done = b.done
    out.failed = b.failed
    out.binary = b.binary
    out.error = String(b.error)
    out.path = String(b.path)
    out.rev = String(b.rev)
    out.lines = Engine.strings(b.lines)
    out.runs = b.runs.map {
      GitBlameRun(start: Int($0.start), count: Int($0.count), commit: Int($0.commit), sourceLine: Int($0.source_line), filename: String($0.filename),
                  previousOID: String($0.previous_oid), previousPath: String($0.previous_path))
    }
    out.commits = b.commits.map {
      GitBlameCommit(oid: String($0.oid), author: String($0.author), email: String($0.email), summary: String($0.summary), time: $0.time,
                     uncommitted: $0.uncommitted)
    }
    out.version = b.version
    blameCache[key] = out
    return out
  }

  func gitCancelBlame(_ tab: UInt64, key: String) { fce.git_cancel_blame(tab, std.string(key)) }
}

// MARK: - Blobs (spec 8.5)

public struct GitBlob: Equatable, Sendable {
  public var loaded = false, ok = false
  public var error = ""
  public var data = Data()
}

public extension Engine {
  /// A file's bytes as of a revision: "rev:path", or ":path" for the staged version.
  func gitRequestBlob(_ tab: UInt64, object: String, reload: Bool = false) -> String {
    String(fce.git_request_blob(tab, std.string(object), reload))
  }

  func gitBlob(_ tab: UInt64, key: String) -> GitBlob {
    let b = fce.git_blob(tab, std.string(key))
    var out = GitBlob()
    out.loaded = b.loaded
    out.ok = b.ok
    out.error = String(b.error)
    if b.ok { out.data = Data(Array(b.data)) }
    return out
  }
}

public extension Engine {
  /// Edit Staged Version: the text becomes the file's staged contents.
  @discardableResult func gitWriteStaged(_ tab: UInt64, path: String, text: String) -> UInt64 {
    let id = fce.git_write_staged(tab, std.string(path), std.string(text))
    drain()
    return id
  }
}
