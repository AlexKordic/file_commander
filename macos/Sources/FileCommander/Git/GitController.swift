import AppKit
import ExplainerKit
import FCKit
import Observation

/// The Git view's state outside the engine: which tab is shown, the snapshots
/// the views draw, and the commands that act on repository tabs. Snapshots are
/// refreshed whenever the engine's Git revision moves.
@MainActor @Observable
final class GitController {
  @ObservationIgnored weak var app: AppController?
  @ObservationIgnored var engine: Engine { Engine.shared }

  private(set) var program = GitProgram()
  private(set) var tabs: [GitTab] = []
  private(set) var activeTab: UInt64 = 0
  private(set) var repo = GitRepo()
  private(set) var recent: [GitRecent] = []
  /// The start page is shown in place of a repository (New Tab, or no repository yet).
  var startPage = false
  /// Why the focused folder can't be shown (a server folder, before M7), shown as a banner.
  private(set) var notice: String?
  /// Bumped to ask the Git view to take the keyboard.
  private(set) var focusRequest = 0

  // The active repository's tables.
  private(set) var refs: [GitRef] = []
  private(set) var stashes: [GitStash] = []
  private(set) var changes: [GitChange] = []
  private(set) var history = GitHistoryState()
  /// Moves whenever anything of the repository changed; views that ask the engine on demand read it.
  var tick: UInt64 = 0

  /// What the detail area follows (spec 5.6).
  enum Selection: Hashable {
    case workingTree
    case commit(String)
    case commits([String])
  }

  /// A tab's own view state, kept while the app runs.
  struct TabState {
    var selection = Selection.workingTree
    var unfolded: Set<String> = []          // File rows unfolded, by page and path.
    var foldedGroups: Set<String> = []      // Section headers folded.
    var back: [Selection] = []
    var forward: [Selection] = []
    var referencesFilter = ""
    var foldedFolders: Set<String> = []
    /// The Changes page's rows met so far, by row key: each starts folded or unfolded once, then stays as it was left (spec 7.1).
    var changesMet: Set<String> = []
  }
  private(set) var tabStates: [UInt64: TabState] = [:]

  var state: TabState {
    get { tabStates[activeTab] ?? TabState() }
    set { tabStates[activeTab] = newValue; rememberView() }
  }

  /// What is selected in the History list.
  var selection: Selection { state.selection }

  /// The merge editor's file, shown in the detail area until it is saved or left (spec 13.3).
  var mergePath: String?

  /// The commits selected in the History list (one or several).
  var selectedOIDs: [String] {
    switch selection {
    case .commit(let oid): return [oid]
    case .commits(let list): return list
    case .workingTree: return []
    }
  }

  /// The History list's table, for moving the keyboard to it.
  @ObservationIgnored weak var historyTable: NSTableView?
  /// Bumped to put the keyboard into the References panel's filter.
  private(set) var focusReferencesFilter = 0
  /// The diff line last clicked or moved to, for Open in Editor (F4).
  @ObservationIgnored var cursor: (path: String, line: GitDiffLine)?
  /// Diffs the user asked to see past the size limits.
  var forced: Set<GitDiffQuery> = []
  /// The command running for this view, and the last one's result, for the status strip.
  var running: String?
  var lastResult: (ok: Bool, text: String)?
  /// The last result came from an action that went into the undo list: the status strip offers Undo.
  var lastUndoable = false
  var logShown = false
  /// The rebase's steps unfolded under its banner.
  var showRebaseSteps = false
  /// 0 the command log, 1 Recent Actions.
  var logTab = 0

  // MARK: Search (spec 14)

  private(set) var search = GitSearch()
  /// What the search field holds (the engine runs it shortly after).
  var searchText = ""
  var searchFocusRequest = 0
  @ObservationIgnored var searchDebounce: DispatchWorkItem?
  /// Commits whose page shows every file although a file term is in the query.
  var showAllFiles: Set<String> = []
  /// Commits whose page shows the whole tree (All Files, spec 15.3).
  var allFilesCommits: Set<String> = []
  @ObservationIgnored private var unfoldedMergesStorage: Set<String> = []
  /// The detail area's width, for the Auto diff style.
  var detailWidth: CGFloat = 0
  /// Edit Staged Version's file, pinned while it is open.
  var stagedEditPath: String?
  /// The merge editor working for `fc git mergetool`.
  var mergeTool: GitMergeToolSession?
  /// Repositories whose LFS banner was dismissed this session.
  var lfsBannerDismissed: Set<String> = []
  /// A Files command waiting for its repository to be read.
  @ObservationIgnored var pendingFiles: (item: String, folder: Bool, action: FilesAction, since: Date)?

  // MARK: Pinned pages (spec 13.3, 15.2)

  /// Which page the detail area shows: the selection's, or a pinned one.
  var detailTab: DetailTab = .selection
  var blameTarget: GitBlameTarget?
  var blameBack: [GitBlameTarget] = []
  var blameForward: [GitBlameTarget] = []
  // The blame page's switches are kept in Settings › Git, so they survive a restart.
  var blameIgnoreWhitespace: Bool {
    get { app?.preferences.git.blameIgnoreWhitespace ?? false }
    set { app?.preferences.git.blameIgnoreWhitespace = newValue }
  }
  var blameFollowMoves: Bool {
    get { app?.preferences.git.blameFollowMoves ?? false }
    set { app?.preferences.git.blameFollowMoves = newValue }
  }
  var blameSkipListed: Bool {
    get { app?.preferences.git.blameSkipListed ?? true }
    set { app?.preferences.git.blameSkipListed = newValue }
  }

  // MARK: The composer (spec 7.5, 7.6)

  private(set) var identity = GitIdentity()
  var setAuthorShown = false
  private(set) var messageFocusRequest = 0
  var messageHeight: CGFloat = 96
  /// Drafts by repository and branch, kept across switching, tabs and restarts.
  @ObservationIgnored private var drafts: [String: String] = [:]
  @ObservationIgnored private var draftsLoaded = false
  private var draftKey: String { repo.path + "\u{1f}" + (repo.detached ? "(detached)" : repo.branch) }

  var message: String {
    get {
      _ = tick
      loadDrafts()
      if let draft = drafts[draftKey] { return draft }
      // A merge, revert or cherry-pick brings the message git prepared; an empty box starts from commit.template.
      if !repo.operationMessage.isEmpty { return repo.operationMessage }
      // Edit Contents: the commit's own message, for Save Changes.
      if editingContents, let detail = commit(repo.operationIncoming) { return detail.message }
      return identity.templateText
    }
    set {
      loadDrafts()
      drafts[draftKey] = newValue
      tick &+= 1
      saveDrafts()
    }
  }

  private var profile: URL { URL(fileURLWithPath: engine.profileDirectory).appendingPathComponent("git") }

  private func loadDrafts() {
    guard !draftsLoaded else { return }
    draftsLoaded = true
    if let data = try? Data(contentsOf: profile.appendingPathComponent("drafts.json")),
       let saved = try? JSONDecoder().decode([String: String].self, from: data) {
      drafts = saved
    }
  }

  private func saveDrafts() {
    try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(drafts.filter { !$0.value.isEmpty }) {
      try? data.write(to: profile.appendingPathComponent("drafts.json"), options: .atomic)
    }
  }

  /// Messages committed from File Commander in this repository, newest first.
  var earlierMessages: [String] {
    let url = profile.appendingPathComponent("messages.json")
    guard let data = try? Data(contentsOf: url), let all = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [] }
    return all[repo.path] ?? []
  }

  private func rememberMessage(_ text: String) {
    let url = profile.appendingPathComponent("messages.json")
    var all = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) } ?? [:]
    var list = (all[repo.path] ?? []).filter { $0 != text }
    list.insert(text, at: 0)
    all[repo.path] = Array(list.prefix(app?.preferences.git.messageHistory ?? 30))
    try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(all) { try? data.write(to: url, options: .atomic) }
  }

  /// The message without comment lines, as git will keep it.
  var cleanMessage: String {
    let comment = identity.commentChar.isEmpty ? "#" : identity.commentChar
    let lines = message.components(separatedBy: "\n").filter { identity.cleanup == "verbatim" || !$0.hasPrefix(comment) }
    return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  struct CommitState {
    var title: String
    var enabled: Bool
    var files: Int
  }

  /// The Commit button's face: what it will do, or why it can't (spec 7.6).
  var commitState: CommitState {
    let staged = changes.filter { $0.group == .staged }.count
    let conflicts = changes.filter { $0.group == .conflicts }.count
    if busyCommitting { return CommitState(title: "Committing…", enabled: false, files: staged) }
    if conflicts > 0 { return CommitState(title: conflicts == 1 ? "Resolve 1 Conflict First" : "Resolve \(conflicts) Conflicts First", enabled: false, files: staged) }
    if repo.operation == "merge" && staged >= 0 {
      return CommitState(title: "Continue Merge", enabled: !cleanMessage.isEmpty, files: staged)
    }
    if editingContents { return CommitState(title: "Save Changes", enabled: true, files: staged) }
    if repo.operation == "rebase" { return CommitState(title: "Continue Rebase", enabled: true, files: staged) }
    if repo.operation == "cherry-pick" { return CommitState(title: "Continue Cherry-pick", enabled: !continueText.isEmpty, files: staged) }
    if repo.operation == "revert" { return CommitState(title: "Continue Revert", enabled: !continueText.isEmpty, files: staged) }
    if staged == 0 { return CommitState(title: "Nothing Staged", enabled: false, files: 0) }
    if cleanMessage.isEmpty { return CommitState(title: "Write a Message", enabled: false, files: staged) }
    if repo.unborn { return CommitState(title: "Commit to \(repo.branch.isEmpty ? "main" : repo.branch)", enabled: true, files: staged) }
    return CommitState(title: staged == 1 ? "Commit 1 File" : "Commit \(staged) Files", enabled: true, files: staged)
  }

  var canAmend: Bool { !repo.unborn && !busyCommitting && changes.allSatisfy { $0.group != .conflicts } }
  private(set) var busyCommitting = false
  @ObservationIgnored private var pendingCommit: UInt64 = 0

  enum CommitForm { case commit, amend, commitWithoutHooks, amendWithoutHooks }

  /// What continuing a cherry-pick or revert commits with.
  private var continueText: String { cleanMessage.isEmpty ? repo.operationMessage : cleanMessage }

  func commit(_ form: CommitForm) {
    // During a rebase, cherry-pick or revert the main button goes on with it (spec 7.6, 13.1).
    if form == .commit, ["rebase", "cherry-pick", "revert"].contains(repo.operation) { continueOperation(); return }
    let amend = form == .amend || form == .amendWithoutHooks
    if amend ? !canAmend : !commitState.enabled { NSSound.beep(); return }
    var options = GitCommitOptions()
    options.amend = amend
    options.noVerify = form == .commitWithoutHooks || form == .amendWithoutHooks
    options.message = cleanMessage
    if amend && options.message.isEmpty {
      // An empty box keeps the last commit's message.
      options.message = engine.gitHeadMessage(activeTab)
      if options.message.isEmpty { app?.flash("Reading the last commit; try again"); return }
    }
    if amend, let app, let upstreamHasIt = Optional(repo.hasUpstream && repo.ahead == 0), upstreamHasIt {
      let alert = NSAlert()
      alert.messageText = "Amend a commit that is already on \(repo.upstream)?"
      alert.informativeText = "The last commit is already on the remote branch. Amending replaces it here only; pushing then needs to replace the remote branch."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Amend Anyway")
      guard alert.runModal() == .alertSecondButtonReturn else { return }
      _ = app
    }
    busyCommitting = true
    running = amend ? "Amending…" : "Committing…"
    pendingCommit = engine.gitCommitChanges(activeTab, options)
    if pendingCommit == 0 { busyCommitting = false; running = nil }
  }

  func setAuthor(name: String, email: String, global: Bool) {
    engine.gitSetConfig(activeTab, key: "user.name", value: name, global: global)
    engine.gitSetConfig(activeTab, key: "user.email", value: email, global: global)
  }

  func focusMessage() {
    select(.workingTree)
    messageFocusRequest &+= 1
  }

  // MARK: Staging (spec 7.2, 7.3)

  @ObservationIgnored private var pendingActions: Set<UInt64> = []

  func track(_ id: UInt64, _ text: String) {
    guard id != 0 else { return }
    pendingActions.insert(id)
    running = text
  }

  func stage(_ files: [GitChange]) {
    guard !files.isEmpty else { return }
    track(engine.gitStage(activeTab, paths: files.map(\.path)), "Staging…")
  }

  func unstage(_ files: [GitChange]) {
    guard !files.isEmpty else { return }
    track(engine.gitUnstage(activeTab, paths: files.map(\.path)), "Unstaging…")
  }

  /// Discard (tracked) or delete (untracked), after saying what goes (spec 23).
  func discard(_ files: [GitChange]) {
    let tracked = files.filter { $0.group == .workingDirectory }
    let untracked = files.filter { $0.group == .untracked }
    guard !tracked.isEmpty || !untracked.isEmpty else { return }
    let alert = NSAlert()
    alert.alertStyle = .warning
    if !tracked.isEmpty && untracked.isEmpty {
      let lines = tracked.reduce(Int64(0)) { $0 + $1.added + $1.removed }
      alert.messageText = tracked.count == 1 ? "Discard changes to \(tracked[0].path)?" : "Discard changes to \(tracked.count) files?"
      alert.informativeText = "\(lines) changed lines go back to what is staged or committed. A copy is kept, so Undo can bring them back."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: tracked.count == 1 ? "Discard Changes" : "Discard \(tracked.count) Files")
    } else if tracked.isEmpty {
      alert.messageText = untracked.count == 1 ? "Delete \(untracked[0].path)?" : "Delete \(untracked.count) untracked files?"
      alert.informativeText = "Git doesn't know these files. A copy is kept, so Undo can bring them back."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: untracked.count == 1 ? "Delete File" : "Delete \(untracked.count) Files")
    } else {
      alert.messageText = "Discard changes to \(tracked.count) files and delete \(untracked.count) untracked files?"
      alert.informativeText = "A copy is kept, so Undo can bring them back."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Discard and Delete")
    }
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    let run = { [weak self] in
      guard let self else { return }
      if !tracked.isEmpty { self.track(self.engine.gitDiscard(self.activeTab, paths: tracked.map(\.path)), "Discarding…") }
      if !untracked.isEmpty { self.track(self.engine.gitDeleteUntracked(self.activeTab, paths: untracked.map(\.path)), "Deleting…") }
    }
    if let window = app?.mainWindow {
      alert.beginSheetModal(for: window) { response in if response == .alertSecondButtonReturn { run() } }
    } else if alert.runModal() == .alertSecondButtonReturn {
      run()
    }
  }

  /// Stages, unstages or discards lines of a diff (rows of GitDiff.lines; a hunk header row means its hunk).
  func applyLines(_ query: GitDiffQuery, rows: [Int], mode: Int) {
    if Self.ignoresWhitespace(query) {
      app?.flash("Ignore Whitespace is on, so this diff isn't what Git would apply; switch it off in View to stage or discard lines")
      NSSound.beep()
      return
    }
    let key = engine.gitRequestDiff(activeTab, query)
    let id = engine.gitApplyLines(activeTab, key: key, lines: rows, mode: mode)
    if id == 0 { NSSound.beep() }
    track(id, ["Staging…", "Unstaging…", "Discarding…", "Applying…", "Reverting…"][min(max(mode, 0), 4)])
  }

  // MARK: Branches, remotes, sync (spec 9, 10)

  /// What to do when an action finishes (a retry offer, a selection).
  @ObservationIgnored var followUps: [UInt64: (GitActionResult) -> Void] = [:]
  /// The command running for this repository, with git's progress (spec 18.1).
  private(set) var progress = GitRunning()

  /// The remotes: those with branches, and those only configured so far (spec 9.6).
  var remoteNames: [String] {
    let fromRefs = refs.filter { $0.kind == .remote }.compactMap { $0.name.split(separator: "/").first.map(String.init) }
    return Array(Set(fromRefs + engine.gitRemotes(activeTab))).sorted()
  }

  func config(_ key: String) -> String { engine.gitConfig(activeTab, key) }

  /// Runs the steps a sheet built, as one action.
  @discardableResult
  func run(_ name: String, _ steps: [GitStep], refresh: Int = 0, then: ((GitActionResult) -> Void)? = nil) -> UInt64 {
    let id = engine.gitRun(activeTab, name: name, steps: steps, refresh: refresh)
    track(id, name + "…")
    if let then, id != 0 { followUps[id] = then }
    return id
  }

  func runIn(_ folder: String, name: String, steps: [GitStep], open: String) {
    let id = engine.gitRun(in: folder, name: name, steps: steps, open: open)
    track(id, name + "…")
    followUps[id] = { [weak self] result in
      if result.ok { self?.startPage = false }
    }
  }

  func cancelRunning() { engine.gitCancel(activeTab) }

  // MARK: Stashes (spec 11)

  func applyStash(_ stash: GitStash) {
    run("Apply Stash", [GitStep(["stash", "apply", "--index", stash.name])]) { [weak self] result in
      if !result.ok && result.errorKind == "conflict" { self?.app?.flash("The stash was kept; resolve the conflicts first") }
    }
  }

  func popStash(_ stash: GitStash) {
    run("Pop Stash", [GitStep(["stash", "pop", "--index", stash.name])]) { [weak self] result in
      if !result.ok && result.errorKind == "conflict" { self?.app?.flash("The stash was kept (git's rule); resolve the conflicts first") }
    }
  }

  func dropStash(_ stash: GitStash) {
    let alert = NSAlert()
    alert.messageText = "Drop the stash “\(stash.subject)”?"
    alert.informativeText = "Undo can bring it back."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Drop Stash")
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    run("Drop Stash", [GitStep(["stash", "drop", stash.name])])
  }

  func clearStashes() {
    guard !stashes.isEmpty else { return }
    let alert = NSAlert()
    alert.messageText = "Clear all \(stashes.count) stashes?"
    alert.informativeText = "Every stash is removed."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Clear \(stashes.count) Stashes")
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    run("Clear Stashes", [GitStep(["stash", "clear"])])
  }

  func branchFromStash(_ stash: GitStash) {
    let alert = NSAlert()
    alert.messageText = "New branch from “\(stash.subject)”"
    alert.informativeText = "Checks out the commit the stash was made on, as a new branch, and pops the stash there."
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    alert.accessoryView = field
    alert.addButton(withTitle: "Create Branch")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let name = field.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
    if let problem = gitNameProblem(name, existing: refs.filter { $0.kind == .branch }.map(\.name)) { app?.flash(problem); return }
    run("New Branch from Stash", [GitStep(["stash", "branch", name, stash.name])])
  }

  /// Check Out (spec 9.3): a branch, a remote branch (its local branch), or a tag or commit, detached.
  func checkout(_ ref: GitRef) {
    var steps: [GitStep]
    switch ref.kind {
    case .branch:
      if ref.current { return }
      steps = [GitStep(["switch", ref.name])]
    case .remote:
      let local = String(ref.name.split(separator: "/", maxSplits: 1).last ?? "")
      if refs.contains(where: { $0.kind == .branch && $0.name == local }) {
        steps = [GitStep(["switch", local])]
      } else {
        steps = [GitStep(["switch", "-c", local, "--track", ref.name])]
      }
    default:
      steps = [GitStep(["switch", "--detach", ref.name])]
    }
    runCheckout(steps, label: ref.name)
  }

  func checkoutCommit(_ oid: String) { runCheckout([GitStep(["switch", "--detach", oid])], label: String(oid.prefix(7))) }

  private func runCheckout(_ steps: [GitStep], label: String) {
    run("Check Out", steps) { [weak self] result in
      guard let self, !result.ok, result.errorKind == "local_changes" else { return }
      // Uncommitted changes in the way: bring them along, never force (spec 9.3).
      let alert = NSAlert()
      alert.messageText = "Uncommitted changes are in the way of \(label)"
      alert.informativeText = "Bring them along puts them aside, checks out \(label), and puts them back. If they don't fit, they stay put aside as a stash."
      alert.addButton(withTitle: "Bring Changes Along")
      alert.addButton(withTitle: "Cancel")
      guard alert.runModal() == .alertFirstButtonReturn else { return }
      self.run("Check Out", [GitStep(["stash", "push", "--include-untracked", "-m", "File Commander: checking out \(label)"])] + steps
               + [GitStep(["stash", "pop", "--index"])])
    }
  }

  /// Delete a branch (spec 9.3): merged ones plainly; one with commits nowhere else only after saying so.
  func deleteBranch(_ ref: GitRef) {
    if ref.kind == .remote {
      let parts = ref.name.split(separator: "/", maxSplits: 1).map(String.init)
      guard parts.count == 2 else { return }
      let alert = NSAlert()
      alert.messageText = "Delete \(parts[1]) on \(parts[0])?"
      alert.informativeText = "This changes the remote; it can't be undone here."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Delete on \(parts[0])")
      guard alert.runModal() == .alertSecondButtonReturn else { return }
      run("Delete Remote Branch", [GitStep(["push", "--progress", parts[0], "--delete", parts[1]], prompt: true)])
      return
    }
    guard ref.kind == .branch, !ref.current else { return }
    run("Delete Branch", [GitStep(["branch", "-d", ref.name])]) { [weak self] result in
      guard let self, !result.ok, result.output.contains("not fully merged") else { return }
      let alert = NSAlert()
      alert.messageText = "\(ref.name) has commits that are on no other branch"
      alert.informativeText = "Deleting it makes them hard to find. Undo can bring the branch back."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Delete Anyway")
      guard alert.runModal() == .alertSecondButtonReturn else { return }
      self.run("Delete Branch", [GitStep(["branch", "-D", ref.name])])
    }
  }

  func deleteTag(_ ref: GitRef) {
    let alert = NSAlert()
    alert.messageText = "Delete the tag \(ref.name)?"
    alert.informativeText = "Only here; tags on remotes stay."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Delete Tag")
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    run("Delete Tag", [GitStep(["tag", "-d", ref.name])])
  }

  func removeRemote(_ name: String) {
    let count = refs.filter { $0.kind == .remote && $0.name.hasPrefix(name + "/") }.count
    let alert = NSAlert()
    alert.messageText = "Remove the remote \(name)?"
    alert.informativeText = "\(count) remote branches go with it; local branches that track them lose their upstream."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Remove Remote")
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    run("Remove Remote", [GitStep(["remote", "remove", name])])
  }

  /// Go to Commit…: a hash prefix of the loaded history, or any revision git understands.
  func goToRevision(_ revision: String) {
    guard !revision.isEmpty else { return }
    if engine.gitHistoryIndex(activeTab, oid: revision) != nil,
       let row = engine.gitHistoryRows(activeTab, from: engine.gitHistoryIndex(activeTab, oid: revision)!, count: 1).first {
      select(.commit(row.oid))
      return
    }
    run("Go to Commit", [GitStep(["rev-parse", "--verify", "--end-of-options", revision + "^{commit}"])], refresh: 1) { [weak self] result in
      guard let self else { return }
      let oid = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
      if result.ok, !oid.isEmpty { self.select(.commit(oid)) } else { self.app?.flash("No commit \(revision)") }
    }
  }

  /// The toolbar's Fetch, Pull and Push: the defaults, or their sheets (spec 10).
  func fetch() { run("Fetch", [GitStep(["fetch", "--progress", "--all"], prompt: true)]) }

  func pull() {
    guard repo.hasUpstream else { app?.sheet = .git(.pull); return }
    let rebase = config("pull.rebase"), ff = config("pull.ff")
    if rebase.isEmpty && ff.isEmpty && repo.ahead > 0 && repo.behind > 0 {
      // Diverged and nothing configured: ask instead of guessing.
      app?.sheet = .git(.pull)
      return
    }
    run("Pull", [GitStep(["pull", "--progress"] + (rebase.isEmpty && ff.isEmpty ? ["--ff-only"] : []), prompt: true)])
  }

  func push() {
    guard repo.hasUpstream, !repo.branch.isEmpty else { app?.sheet = .git(.push); return }
    run("Push", [GitStep(["push", "--progress"], prompt: true)]) { [weak self] result in
      guard let self, !result.ok, result.errorKind == "push_rejected" else { return }
      // The remote has commits we don't have (spec 10.3).
      let alert = NSAlert()
      alert.messageText = "The remote has commits you don't have"
      alert.informativeText = "Pull them first, then push."
      alert.addButton(withTitle: "Pull, then Push")
      alert.addButton(withTitle: "Cancel")
      guard alert.runModal() == .alertFirstButtonReturn else { return }
      self.run("Pull and Push", [GitStep(["pull", "--progress", "--no-rebase"], prompt: true), GitStep(["push", "--progress"], prompt: true)])
    }
  }

  /// Results of finished actions: the status strip, the error lines, and what follows a commit.
  private func takeResults() {
    for result in engine.gitTakeResults() {
      Trace.write("git result \(result.name): ok \(result.ok) \(result.errorKind) \(result.message)" + (result.ok ? "" : "\n" + result.output.suffix(2000)))
      pendingActions.remove(result.id)
      if let followUp = followUps.removeValue(forKey: result.id) {
        DispatchQueue.main.async { followUp(result) }
      }
      if result.id == pendingCommit {
        pendingCommit = 0
        busyCommitting = false
        if result.ok {
          rememberMessage(cleanMessage)
          message = ""
          select(.workingTree, remember: false)
        } else if result.errorKind == "hook_failed" {
          let alert = NSAlert()
          alert.messageText = "A hook stopped the commit"
          alert.informativeText = String(result.output.suffix(4000))
          alert.runModal()
        }
      }
      lastResult = (result.ok, result.message.isEmpty ? result.name : result.message)
      lastUndoable = result.ok && undoList.last.map { !$0.undone && !$0.remote && $0.name == result.name } == true
      if !result.ok { engine.reportError(result.message.isEmpty ? result.name + " failed" : result.message) }
    }
    if pendingActions.isEmpty && pendingCommit == 0 { running = nil }
  }

  func log(reads: Bool) -> [GitLogEntry] {
    _ = tick
    return engine.gitLog(activeTab, reads: reads)
  }

  /// Commit details by hash (they never change once read).
  @ObservationIgnored private var commitCache: [String: GitCommit] = [:]
  /// Diff documents by key, with the engine's version of each.
  @ObservationIgnored private var diffCache: [String: GitDiff] = [:]

  // MARK: Lifecycle

  func start(app: AppController) {
    self.app = app
    configure()
    reload()
    observe()
  }

  /// Quitting writes the views that were waiting to be saved.
  func stop() {
    for work in viewSaves.values { work.perform(); work.cancel() }
    viewSaves = [:]
  }

  /// Hands Settings › Git to the engine; it looks for git again.
  func configure() {
    guard let app else { return }
    let tools = Bundle.main.executableURL?.deletingLastPathComponent()
    let askpass = ProcessInfo.processInfo.environment["SSH_ASKPASS"] ?? tools?.appendingPathComponent("fc-askpass").path ?? ""
    let helper = tools?.appendingPathComponent("fc-git-editor").path ?? ""
    engine.gitConfigure(binary: app.preferences.git.binary, environment: app.preferences.git.env, askpass: askpass, editor: helper)
    engine.gitSetUndoLimits(days: app.preferences.git.undoDays, entries: app.preferences.git.undoEntries)
    configureDiffs()
  }

  /// Hands the diff settings to the engine: the size limits, and whether documents carry syntax colors (spec 8.1, 8.7).
  func configureDiffs() {
    guard let prefs = app?.preferences.git else { return }
    engine.gitSetDiffLimits(lines: prefs.largeDiffLines, bytes: prefs.largeFileMB * 1024 * 1024)
    // Every set goes, those with no rule on too: a file one matches has nothing ignored, rather than falling through.
    patternStates = engine.gitSetDiffDetail(marks: true, syntax: prefs.syntaxColors, rules: prefs.diffRules.contains(where: \.any) ? prefs.diffRules : [])
  }

  /// The diff rules' patterns: whether each compiled, and whether matching gave up on it (spec 8.3), by the index of the set
  /// in Settings.
  var patternStates: [GitPatternState] = []

  /// The pattern states now, with those switched off since the rules were set.
  func refreshPatternStates() {
    let states = engine.gitDiffRuleState()
    if states != patternStates { patternStates = states }
  }

  /// The syntax colors for a light or dark window, read again when Fresh's settings or user themes change.
  @ObservationIgnored private var palettes: [Bool: (palette: GitSyntaxPalette?, stamp: [Date?], checked: Date)] = [:]
  func syntaxPalette(dark: Bool) -> GitSyntaxPalette? {
    guard app?.preferences.git.syntaxColors ?? true else { return nil }
    if let cached = palettes[dark], Date().timeIntervalSince(cached.checked) < 2 { return cached.palette }
    let stamp = GitSyntaxPalette.stamp(source: palettes[dark]?.palette?.source)
    if let cached = palettes[dark], cached.stamp == stamp {
      palettes[dark] = (cached.palette, stamp, Date())
      return cached.palette
    }
    let palette = GitSyntaxPalette.load(dark: dark)
    palettes[dark] = (palette, GitSyntaxPalette.stamp(source: palette?.source), Date())
    return palette
  }

  private func observe() {
    withObservationTracking {
      _ = engine.gitRevision
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self?.reload()
          self?.observe()
        }
      }
    }
  }

  /// Takes new snapshots from the engine; views redraw only for what changed.
  func reload() {
    let program = engine.gitProgram
    if program != self.program { self.program = program }
    let tabs = engine.gitTabs
    if tabs != self.tabs { self.tabs = tabs }
    let active = engine.gitActiveTab
    let tabMoved = active != activeTab
    if tabMoved { activeTab = active }
    let repo = engine.gitRepo(active)
    let repoMoved = repo != self.repo
    if repoMoved { self.repo = repo }
    let recent = engine.gitRecent
    if recent != self.recent { self.recent = recent }
    if tabs.isEmpty && !startPage { startPage = true }
    if repo.present {
      let refs = engine.gitRefs(active)
      if refs != self.refs { self.refs = refs }
      let stashes = engine.gitStashes(active)
      if stashes != self.stashes { self.stashes = stashes }
      let changes = engine.gitChanges(active)
      let changesMoved = changes != self.changes
      if changesMoved { self.changes = changes }
      let history = engine.gitHistoryState(active)
      if history != self.history { self.history = history }
      let search = engine.gitSearchState(active)
      if search != self.search {
        // Another tab: its own query in the field.
        if search.query != self.search.query && searchDebounce == nil { searchText = search.query }
        self.search = search
      }
      let identity = engine.gitIdentity(active)
      if identity != self.identity { self.identity = identity }
      let progress = engine.gitRunning(active)
      if progress != self.progress { self.progress = progress }
      if tabMoved || repoMoved || changesMoved { meetChanges() }
    } else {
      if !refs.isEmpty { refs = [] }
      if !stashes.isEmpty { stashes = [] }
      if !changes.isEmpty { changes = [] }
      if history != GitHistoryState() { history = GitHistoryState() }
    }
    tick &+= 1
    takeResults()
    performPendingFiles()
  }

  // MARK: Commits and diffs on demand

  /// A commit's details; asks the engine and returns nil until they arrive (read `tick` to be redrawn).
  func commit(_ oid: String, againstParent: Int = 0) -> GitCommit? {
    _ = tick
    let key = "\(activeTab):\(oid):\(againstParent)"
    if let cached = commitCache[key] { return cached }
    let commit = engine.gitCommit(activeTab, oid: oid, againstParent: againstParent)
    guard commit.loaded || commit.failed else {
      engine.gitRequestCommit(activeTab, oid: oid, againstParent: againstParent)
      return nil
    }
    if commit.failed { dropRestoredSelection(failed: oid) }
    if commitCache.count > 500 { commitCache.removeAll() }
    commitCache[key] = commit
    return commit
  }

  /// A diff document; nil until it arrives. Kept as long as the engine's version of it is the same.
  func diff(_ query: GitDiffQuery) -> GitDiff? {
    _ = tick
    let key = engine.gitRequestDiff(activeTab, query)
    let version = engine.gitDiffVersion(activeTab, key: key)
    guard version != 0 else { return nil }
    let cacheKey = "\(activeTab)\u{1f}" + key
    if let cached = diffCache[cacheKey], cached.version == version { return cached }
    let diff = engine.gitDiff(activeTab, key: key)
    if diffCache.count > 300 { diffCache.removeAll() }
    diffCache[cacheKey] = diff
    if loadedRules.count > 2000 { loadedRules.removeAll() }
    loadedRules[query] = diff.unimportantOnly
    return diff
  }

  /// Whether a file's diff, once read, has only changes the diff rules say don't matter (spec 8.3); no diff is read to learn it.
  @ObservationIgnored private var loadedRules: [GitDiffQuery: Bool] = [:]
  func unimportantOnly(_ query: GitDiffQuery) -> Bool {
    _ = tick
    return loadedRules[query] ?? false
  }

  /// The diff of a file of the Changes page.
  func changeQuery(_ change: GitChange) -> GitDiffQuery {
    let kind: GitDiffQuery.Kind
    switch change.group {
    case .staged: kind = .staged
    case .untracked: kind = .untracked
    default: kind = .unstaged
    }
    var q = query(kind, path: change.path, oldPath: change.origPath)
    q.force = forced.contains(where: { $0.path == change.path && $0.kind == kind })
    return q
  }

  /// The diff of a file of a commit, against the parent the page compares with.
  func commitQuery(_ commit: GitCommit, _ file: GitFileChange) -> GitDiffQuery {
    let base = commit.parents.isEmpty ? "-" : commit.parents[min(commit.againstParent, commit.parents.count - 1)]
    var q = query(.commit, path: file.path, oldPath: file.origPath, commit: commit.oid, base: base)
    q.force = forced.contains(where: { $0.path == file.path && $0.commit == commit.oid })
    return q
  }

  /// Whether the files of a page start unfolded: Small is at most 10 files and 1 000 changed lines (spec 21).
  static func startsUnfolded(_ rule: GitPreferences.Unfold, files: Int, lines: Int64) -> Bool {
    rule == .always || (rule == .small && files <= 10 && lines <= 1000)
  }

  /// Small commits start unfolded (Settings › Git: files of a commit start…).
  func unfoldSmallCommit(_ commit: GitCommit) {
    guard let prefs = app?.preferences.git else { return }
    let lines = commit.files.reduce(Int64(0)) { $0 + $1.added + $1.removed }
    guard Self.startsUnfolded(prefs.unfoldCommitFiles, files: commit.files.count, lines: lines) else { return }
    var s = state
    let marker = "commit-unfolded:" + commit.oid
    guard !s.unfolded.contains(marker) else { return }
    s.unfolded.insert(marker)
    for file in commit.files { s.unfolded.insert("commit:\(commit.oid):\(file.path)") }
    state = s
  }

  /// Rows new to the Changes page start folded or unfolded as Settings › Git says; a row that left its group forgets how it was, so it arrives anew when it comes back (spec 7.1). False when nothing changed.
  static func meet(_ changes: [GitChange], rule: GitPreferences.Unfold, in state: inout TabState) -> Bool {
    let keys = Set(changes.map(\.rowKey))
    let stale = state.unfolded.contains { $0.hasPrefix("changes:") && !keys.contains($0) }
    guard keys != state.changesMet || stale else { return false }
    state.unfolded = state.unfolded.filter { !$0.hasPrefix("changes:") || keys.contains($0) }
    let lines = changes.reduce(Int64(0)) { $0 + $1.added + $1.removed }
    if startsUnfolded(rule, files: changes.count, lines: lines) { state.unfolded.formUnion(keys.subtracting(state.changesMet)) }
    state.changesMet = keys
    return true
  }

  /// Meets the active tab's Changes page once its status is read and its saved view is back.
  private func meetChanges() {
    guard let app, repo.present, repo.loaded, activeTab != 0, viewRestored.contains(activeTab) else { return }
    var s = state
    if Self.meet(changes, rule: app.preferences.git.unfoldChanges, in: &s) { state = s }
  }

  /// Settings › Git changed how the Changes page's rows start: the rows there now start over under it, keeping those already unfolded.
  func changesRuleChanged() {
    for id in tabStates.keys { tabStates[id]?.changesMet = [] }
    meetChanges()
  }

  /// Open in Editor (F4) on a file of the repository, at a line of the working-tree file.
  func openInEditor(path: String, line: Int) {
    guard let app, repo.present else { return }
    let full = repo.path + "/" + path
    // On a host the Editor opens it through its SSH editing; here it must still be in the working tree.
    guard isOnHost || FileManager.default.fileExists(atPath: full) else {
      app.flash("\(path) is not in the working tree")
      return
    }
    if let error = app.engine.openFileInEditor(full, side: app.engine.focusedSide) { app.engine.reportError(error) }
    _ = line  // Opening at the line needs Fresh's open-location to take a line (spec 20.5, item 7).
  }

  /// Moves the keyboard to the selected page.
  func focusDetail() {
    focusRequest &+= 1
  }

  /// The diff query for the current settings.
  func query(_ kind: GitDiffQuery.Kind, path: String, oldPath: String = "", commit: String = "", base: String = "") -> GitDiffQuery {
    var q = GitDiffQuery()
    q.kind = kind
    q.path = path
    q.oldPath = oldPath
    q.commit = commit
    q.base = base
    if let prefs = app?.preferences.git {
      q.context = contextLines ?? prefs.diffContext
      q.ignoreWhitespace = ignoreWhitespace
      q.algorithm = prefs.diffAlgorithm == .git ? "" : prefs.diffAlgorithm.rawValue
    }
    return q
  }

  /// View › Ignore Whitespace and the context size, for this session (spec 8.2, 8.3).
  var ignoreWhitespace = false
  var contextLines: Int?

  // MARK: Selection and navigation (spec 5.5)

  func select(_ selection: Selection, remember: Bool = true) {
    var s = state
    // Another selection shows its page; pinned pages stay in their tabs.
    detailTab = .selection
    guard s.selection != selection else { return }
    restoredSelection = nil
    if remember {
      s.back.append(s.selection)
      if s.back.count > 200 { s.back.removeFirst() }
      s.forward = []
    }
    s.selection = selection
    state = s
  }

  func goBack() {
    var s = state
    guard let previous = s.back.popLast() else { return }
    s.forward.append(s.selection)
    s.selection = previous
    state = s
  }

  func goForward() {
    var s = state
    guard let next = s.forward.popLast() else { return }
    s.back.append(s.selection)
    s.selection = next
    state = s
  }

  /// Selects the commit a reference points at, if it is in the loaded history.
  func reveal(oid: String) {
    guard !oid.isEmpty else { return }
    select(.commit(oid))
  }

  func isUnfolded(_ key: String) -> Bool { state.unfolded.contains(key) }
  func setUnfolded(_ key: String, _ unfolded: Bool) {
    var s = state
    if unfolded { s.unfolded.insert(key) } else { s.unfolded.remove(key) }
    state = s
  }
  func isGroupFolded(_ key: String) -> Bool { state.foldedGroups.contains(key) }
  func setGroupFolded(_ key: String, _ folded: Bool) {
    var s = state
    if folded { s.foldedGroups.insert(key) } else { s.foldedGroups.remove(key) }
    state = s
  }

  /// The options the History list is loaded with, from Settings › Git and the hidden references.
  func applyHistoryOptions(hidden: [String]? = nil) {
    guard let app, activeTab != 0 else { return }
    let prefs = app.preferences.git
    let order = prefs.historyOrder == .authorDate ? 1 : prefs.historyOrder == .topological ? 2 : 0
    let hiddenRefs = hidden ?? refs.filter(\.hidden).map(\.full)
    engine.gitSetHistoryOptions(activeTab, order: order, limit: prefs.historyLimit, firstParent: firstParentsOnly, currentOnly: currentBranchOnly,
                                hidden: hiddenRefs)
    engine.gitSetHistoryFolding(activeTab, fold: !prefs.unfoldMerges, unfolded: Array(unfoldedMerges))
  }

  /// Merges unfolded by hand, for this session (spec 5.3).
  var unfoldedMerges: Set<String> {
    get { unfoldedMergesStorage }
    set {
      unfoldedMergesStorage = newValue
      guard let app else { return }
      engine.gitSetHistoryFolding(activeTab, fold: !app.preferences.git.unfoldMerges, unfolded: Array(newValue))
    }
  }

  func setMergeUnfolded(_ oid: String, _ unfold: Bool) {
    if unfold { unfoldedMerges.insert(oid) } else { unfoldedMerges.remove(oid) }
  }

  /// View › Current Branch Only, View › First Parents Only; kept in Settings › Git, so they survive a restart.
  var currentBranchOnly: Bool {
    get { app?.preferences.git.currentBranchOnly ?? false }
    set { app?.preferences.git.currentBranchOnly = newValue; applyHistoryOptions() }
  }
  var firstParentsOnly: Bool {
    get { app?.preferences.git.firstParentsOnly ?? false }
    set { app?.preferences.git.firstParentsOnly = newValue; applyHistoryOptions() }
  }

  /// Hides a reference (or shows it again) in the graph (spec 9.2).
  func setHidden(_ ref: GitRef, _ hidden: Bool) {
    var set = Set(refs.filter(\.hidden).map(\.full))
    if hidden { set.insert(ref.full) } else { set.remove(ref.full) }
    applyHistoryOptions(hidden: Array(set).sorted())
    saveVisibility(Array(set).sorted())
  }

  func showOnly(_ ref: GitRef) {
    let others = refs.filter { $0.full != ref.full && $0.kind != .tag }.map(\.full)
    applyHistoryOptions(hidden: others.sorted())
    saveVisibility(others.sorted())
  }

  func showAll() {
    applyHistoryOptions(hidden: [])
    saveVisibility([])
  }

  /// Visibility is kept per repository in the profile (git/<id>/visibility.json).
  private func visibilityURL(_ path: String) -> URL {
    let id = String(path.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 16)
    return URL(fileURLWithPath: engine.profileDirectory).appendingPathComponent("git/\(id)/visibility.json")
  }

  private func saveVisibility(_ hidden: [String]) {
    guard repo.present else { return }
    let url = visibilityURL(repo.path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONSerialization.data(withJSONObject: ["hidden": hidden], options: [.prettyPrinted, .sortedKeys]) {
      try? data.write(to: url, options: .atomic)
    }
  }

  /// Applies the saved visibility once a repository's tab is ready.
  @ObservationIgnored private var visibilityApplied: Set<UInt64> = []
  func restoreVisibility() {
    guard repo.present, activeTab != 0, !visibilityApplied.contains(activeTab) else { return }
    visibilityApplied.insert(activeTab)
    let url = visibilityURL(repo.path)
    guard let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let hidden = object["hidden"] as? [String] else {
      applyHistoryOptions(hidden: [])
      return
    }
    applyHistoryOptions(hidden: hidden)
  }

  /// The tab's view (selection, folds) is kept per repository too, in git/<id>/view.json beside the visibility.
  private func viewURL(_ path: String) -> URL { visibilityURL(path).deletingLastPathComponent().appendingPathComponent("view.json") }
  @ObservationIgnored private var viewRestored: Set<UInt64> = []
  @ObservationIgnored private var viewSaves: [URL: DispatchWorkItem] = [:]
  /// The selection the last restore put back, until it is shown or replaced: a commit that is gone gives way to the working tree.
  @ObservationIgnored private var restoredSelection: Selection?

  /// Saves the active tab's view shortly after it changes. Nothing is saved before the saved view was put back, so a launch can't overwrite it.
  private func rememberView() {
    guard repo.present, activeTab != 0, viewRestored.contains(activeTab) else { return }
    let saved = GitSavedView(state), url = viewURL(repo.path)
    viewSaves[url]?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.viewSaves[url] = nil
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      if let data = try? encoder.encode(saved) { try? data.write(to: url, options: .atomic) }
    }
    viewSaves[url] = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
  }

  /// Puts a repository tab's saved view back the first time the tab is shown.
  func restoreView() {
    guard repo.present, activeTab != 0, !viewRestored.contains(activeTab) else { return }
    viewRestored.insert(activeTab)
    defer { meetChanges() }
    guard let data = try? Data(contentsOf: viewURL(repo.path)),
          let saved = try? JSONDecoder().decode(GitSavedView.self, from: data) else { return }
    var s = state
    let before = s.selection
    saved.apply(to: &s)
    if s.selection != before { restoredSelection = s.selection }
    state = s
  }

  /// A restored commit that can't be read any more (rebased away, garbage collected) gives way to the working tree.
  private func dropRestoredSelection(failed oid: String) {
    guard let restored = restoredSelection, GitSavedView.oids(restored).contains(oid) else { return }
    restoredSelection = nil
    DispatchQueue.main.async { [weak self] in
      guard let self, self.selection == restored else { return }
      var s = self.state
      s.selection = .workingTree
      self.state = s
    }
  }

  var activeTabInfo: GitTab? { tabs.first { $0.id == activeTab } }

  /// What the detail area shows, for explainers: "changes", "commit:<short hash>", "commits:<n>", "start".
  var selectionDescription: String {
    if startPage { return "start" }
    switch selection {
    case .workingTree: return "changes"
    case .commit(let oid): return "commit:" + String(oid.prefix(7))
    case .commits(let list): return "commits:\(list.count)"
    }
  }

  /// The subject of the checked-out commit.
  var headSubject: String {
    guard !repo.headOID.isEmpty, let index = engine.gitHistoryIndex(activeTab, oid: repo.headOID) else { return "" }
    return engine.gitHistoryRows(activeTab, from: index, count: 1).first?.subject ?? ""
  }

  // MARK: Showing

  func shown() {
    focusRequest &+= 1
    app?.gitMenus.update()
  }

  func hidden() {
    app?.gitMenus.update()
  }

  /// Opens the repository of the focused folder, as switching to Git does (spec 4.1).
  func followCurrentFolder() {
    guard let app, app.preferences.git.followPane else { return }
    let pane = engine.focusedPane
    switch pane.kind {
    case .local:
      notice = nil
      open(pane.path, quietly: true)
    case .remote:
      // A folder on an SSH host: git runs there, through the pane's connection (spec 20.6).
      notice = nil
      open(pane.path, quietly: true)
    case .archive:
      notice = nil
    }
  }

  /// Opens the repository containing `folder` in a tab. Quietly: a folder in no repository leaves the view as it was.
  func open(_ folder: String, quietly: Bool = false) {
    guard !folder.isEmpty else { return }
    if quietly && engine.gitTab(for: folder) == 0 && !Self.mightBeRepository(folder) { return }
    let tab = engine.gitOpen(folder)
    if tab != 0 { startPage = false }
    reload()
  }

  /// A cheap check before asking git: is there a .git above the folder?
  static func mightBeRepository(_ folder: String) -> Bool {
    var url = URL(fileURLWithPath: folder).standardizedFileURL
    while true {
      if FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) { return true }
      let parent = url.deletingLastPathComponent()
      if parent.path == url.path { return false }
      url = parent
    }
  }

  func activate(_ tab: UInt64) {
    startPage = false
    engine.gitActivate(tab)
    reload()
    focusRequest &+= 1
  }

  func close(_ tab: UInt64) {
    engine.gitClose(tab)
    reload()
  }

  /// Puts a tab where another one is: before it when coming from the right, after it when coming from the left.
  func moveTab(_ tab: UInt64, onto target: UInt64) {
    guard tab != target, tabs.contains(where: { $0.id == tab }), let index = tabs.firstIndex(where: { $0.id == target }) else { return }
    engine.gitMoveTab(tab, to: index)
    reload()
  }

  /// Open Repository…: a folder chosen in a panel.
  func chooseRepository() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.message = "Choose a folder inside a Git repository."
    panel.prompt = "Open"
    if !engine.focusedPane.path.isEmpty, engine.focusedPane.kind == .local {
      panel.directoryURL = URL(fileURLWithPath: engine.focusedPane.path)
    }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    open(url.path)
  }

  /// Show in Files: the folder (or the file, selected) in the focused pane.
  func showInFiles(_ path: String, side: Int? = nil) {
    guard let app else { return }
    if path.hasPrefix("ssh://") {
      // On a host: the folder (the parent of a file whose name has a dot) in the pane, over its SSH connection.
      let pane = side ?? engine.focusedSide
      app.leaveGit(to: .files)
      let name = (path as NSString).lastPathComponent
      if name.contains(".") && path != repo.path {
        // NSString writes ssh:/host/… for the parent, which locations read as well.
        engine.navigate(pane, to: (path as NSString).deletingLastPathComponent, focus: name)
      } else {
        engine.navigate(pane, to: path)
      }
      app.focusPane(pane)
      return
    }
    let url = URL(fileURLWithPath: path)
    var isFolder: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
    let pane = side ?? engine.focusedSide
    app.leaveGit(to: .files)
    if exists && !isFolder.boolValue {
      engine.navigate(pane, to: url.deletingLastPathComponent().path, focus: url.lastPathComponent)
    } else {
      engine.navigate(pane, to: path)
    }
    app.focusPane(pane)
  }

  // MARK: Menus

  /// A command's title in Git's menus (some read differently for what is selected).
  func menuTitle(for command: CommandInfo) -> String { command.title }

  /// Whether a command can run now, for menus and the palette.
  func canRun(_ id: String) -> Bool {
    switch id {
    case "tab_close", "tab_next", "tab_prev": return !tabs.isEmpty
    case "refresh_dir": return repo.present
    case "git_continue": return !repo.operation.isEmpty
    case "git_skip": return ["rebase", "cherry-pick", "revert", "am"].contains(repo.operation)
    case "git_abort": return !repo.operation.isEmpty && repo.operation != "bisect"
    case "git_undo": return undoTarget != nil
    case "git_redo": return redoTarget != nil
    default: return blockedReason(id) == nil && engine.isAvailable(id)
    }
  }

  /// Commands that would tangle the operation in progress (spec 13.1): why they can't run now, or nil.
  func blockedReason(_ id: String) -> String? {
    guard !repo.operation.isEmpty, repo.operation != "bisect" else { return nil }
    let tangled: Set<String> = ["git_checkout", "git_merge", "git_pull", "git_rebase", "git_rebase_interactive", "git_edit_message", "git_edit_contents",
                                "git_squash_parent", "git_squash_selected", "git_fixup_selected", "git_drop", "git_move_up", "git_move_down",
                                "git_cherry_pick", "git_revert", "git_reset", "git_pull_push"]
    guard tangled.contains(id) else { return nil }
    return "A \(repo.operation) is in progress: continue or abort it first"
  }

  // MARK: Keys

  /// A key pressed in the main window while Git is shown. True when it ran a command.
  func handleKey(_ event: NSEvent, chord: KeyChord, window: NSWindow) -> Bool {
    guard let app else { return false }
    // Typing into a field (search, the commit message) keeps its keys, except chords and function keys.
    if window.firstResponder is NSText {
      let function = chord.key.count > 1 && chord.key.hasPrefix("F") && Int(chord.key.dropFirst()) != nil
      if chord.modifiers.intersection([.command, .control]).isEmpty && !function { return false }
    }
    // The History list keeps its own keys (arrows, Space marks commits).
    let inList = window.firstResponder is NSTableView
    if inList && chord.modifiers.isEmpty && ["Space", "Up", "Down", "Home", "End", "PageUp", "PageDown"].contains(chord.key) { return false }
    if let id = app.keymap.command(for: chord, mode: .git) {
      app.run(id, keyEvent: event)
      return true
    }
    // The page's own keys when nothing else has the keyboard.
    if !inList && !(window.firstResponder is NSText) && !(window.firstResponder is GitDiffLinesView) && pageKey(chord) { return true }
    return false
  }

  /// Where a new branch or tag starts: the selected commit, else HEAD.
  var selectedStart: (String, String) {
    if case .commit(let oid) = selection { return (oid, String(oid.prefix(7))) }
    return ("HEAD", repo.branch.isEmpty ? "HEAD" : repo.branch)
  }

  /// The file row the keyboard is on in the Changes page (spec 7.2).
  var pageCursor: String?

  /// Space and Discard on what the keyboard is on: lines chosen in a diff, else the file row.
  func stageOrDiscardAtCursor(discard: Bool) {
    if let diff = activeDiff, let rows = diff.rows(), !rows.isEmpty, diff.query.kind != .commit {
      let mode = discard ? 2 : diff.query.kind == .staged ? 1 : 0
      if discard && diff.query.kind == .staged { NSSound.beep(); return }
      applyLines(diff.query, rows: rows, mode: mode)
      return
    }
    guard let key = pageCursor, let change = changes.first(where: { $0.rowKey == key }) else { return }
    if discard {
      self.discard([change])
    } else if change.group == .staged {
      unstage([change])
    } else {
      stage([change])
    }
  }

  /// The diff that has the keyboard, with the rows chosen in it.
  @ObservationIgnored weak var activeDiff: GitDiffLinesView?
  /// Asks the diff under this row key to take the keyboard.
  @ObservationIgnored var diffFocusRequest: String?

  /// Whether a diff ignores whitespace: then it isn't what Git would apply, so nothing is staged, discarded or applied
  /// from it (spec 7.3). An untracked file's text is read whole, so the switch doesn't change it.
  static func ignoresWhitespace(_ query: GitDiffQuery) -> Bool { query.ignoreWhitespace && query.kind != .untracked }

  /// The buttons on a hunk's header row: one per action, or under Ignore Whitespace one that says so and switches it off.
  static func hunkActions(_ query: GitDiffQuery) -> [String] {
    let actions: [String]
    switch query.kind {
    case .unstaged, .untracked: actions = ["Discard Hunk…", "Stage Hunk"]
    case .staged: actions = ["Unstage Hunk"]
    case .commit: actions = ["Revert Hunk", "Apply Hunk"]
    default: return []
    }
    guard ignoresWhitespace(query) else { return actions }
    switch query.kind {
    case .staged: return ["Stop Ignoring Whitespace to Unstage"]
    case .commit: return ["Stop Ignoring Whitespace to Revert or Apply"]
    default: return ["Stop Ignoring Whitespace to Stage or Discard"]
    }
  }

  /// A hunk button, or the same command for chosen lines (spec 7.3).
  func hunkAction(_ query: GitDiffQuery, rows: [Int], action: Int) {
    // Under Ignore Whitespace the one button switches it off (spec 7.3).
    if Self.ignoresWhitespace(query) { ignoreWhitespace = false; return }
    switch query.kind {
    case .unstaged, .untracked:
      if action == 0 {
        let alert = NSAlert()
        alert.messageText = rows.count == 1 ? "Discard this change from \(query.path)?" : "Discard \(rows.count) lines from \(query.path)?"
        alert.informativeText = "A copy of the file is kept, so Undo can bring it back."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard")
        alert.buttons.first?.keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        applyLines(query, rows: rows, mode: 2)
      } else {
        applyLines(query, rows: rows, mode: 0)
      }
    case .staged:
      applyLines(query, rows: rows, mode: 1)
    case .commit:
      // A commit's hunk: its reverse, or itself, into the working tree, unstaged (spec 12.4).
      applyLines(query, rows: rows, mode: action == 0 ? 4 : 3)
    default:
      break
    }
  }

  /// Revert This File's Change, Cherry-pick This File's Change: every hunk of the file's diff in the commit.
  func applyFileChange(_ query: GitDiffQuery, revert: Bool, tries: Int = 0) {
    // The whole change, whitespace included, whatever the page shows.
    var query = query
    query.ignoreWhitespace = false
    guard let diff = diff(query) else {
      // Shown ignoring whitespace, the exact diff is read now; it takes a moment.
      if tries < 30 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.applyFileChange(query, revert: revert, tries: tries + 1) }
      } else {
        app?.flash("Reading the change; try again")
      }
      return
    }
    if diff.binary { app?.flash("A binary file's change can't be applied in parts; check out the file from the commit instead"); return }
    let rows = diff.lines.indices.filter { diff.lines[$0].kind == .hunkHeader }
    guard !rows.isEmpty else { return }
    applyLines(query, rows: rows, mode: revert ? 4 : 3)
  }

  /// The file rows of the page, in order, as the keyboard walks them.
  var pageRows: [String] {
    switch selection {
    case .workingTree:
      var out: [String] = []
      for group in GitChange.Group.allCases where !isGroupFolded("changes:\(group.rawValue)") {
        for change in changes where change.group == group { out.append(change.rowKey) }
      }
      return out
    case .commit(let oid):
      guard !isGroupFolded("commit:files"), let commit = commit(oid) else { return [] }
      return commit.files.map { "commit:\(oid):\($0.path)" }
    case .commits:
      return []
    }
  }

  /// Leaving a diff by Esc or past its ends: the keyboard goes to the file's row, or the next or previous one.
  func leaveDiff(down: Bool?) {
    let rows = pageRows
    if let down, let current = pageCursor, let index = rows.firstIndex(of: current) {
      let next = index + (down ? 1 : -1)
      if rows.indices.contains(next) {
        pageCursor = rows[next]
        if isUnfolded(rows[next]) && down { diffFocusRequest = rows[next] }
      }
    }
    if diffFocusRequest == nil { app?.mainWindow?.makeFirstResponder(nil) }
    tick &+= 1
  }

  /// Keys of the page while it has the keyboard (no list, field or diff does): rows, folding, into the diff.
  func pageKey(_ chord: KeyChord) -> Bool {
    guard chord.modifiers.isEmpty else { return false }
    let rows = pageRows
    guard !rows.isEmpty else { return false }
    let index = pageCursor.flatMap { rows.firstIndex(of: $0) }
    switch chord.key {
    case "Down":
      pageCursor = rows[min(rows.count - 1, (index ?? -1) + 1)]
    case "Up":
      pageCursor = rows[max(0, (index ?? 1) - 1)]
    case "Right":
      if let key = pageCursor { setUnfolded(key, true) }
    case "Left":
      if let key = pageCursor { setUnfolded(key, false) }
    case "Enter", "Return":
      if let key = pageCursor {
        setUnfolded(key, true)
        diffFocusRequest = key
        tick &+= 1
      }
    default:
      return false
    }
    return true
  }

  /// Unfold All, Fold All: every file of the page shown.
  func unfoldAll(_ unfold: Bool) {
    var s = state
    switch selection {
    case .workingTree:
      for change in changes {
        if unfold { s.unfolded.insert(change.rowKey) } else { s.unfolded.remove(change.rowKey) }
      }
    case .commit(let oid):
      if let commit = commit(oid) {
        for file in commit.files {
          let key = "commit:\(oid):\(file.path)"
          if unfold { s.unfolded.insert(key) } else { s.unfolded.remove(key) }
        }
      }
    case .commits: break
    }
    state = s
  }

  // MARK: Commands while Git is shown

  /// The global commands that act on repository tabs while Git is shown. True when handled.
  func run(_ id: String) -> Bool {
    if let reason = blockedReason(id) { app?.flash(reason); return true }
    switch id {
    case "tab_new":
      startPage = true
      return true
    case "tab_close":
      if startPage && !tabs.isEmpty { startPage = false } else if activeTab != 0 { close(activeTab) }
      return true
    case "tab_next", "tab_prev":
      guard !tabs.isEmpty else { return true }
      let index = tabs.firstIndex { $0.id == activeTab } ?? 0
      let step = id == "tab_next" ? 1 : -1
      activate(tabs[(index + step + tabs.count) % tabs.count].id)
      return true
    case "refresh_dir":
      if activeTab != 0 { engine.gitRefresh(activeTab) }
      return true
    case "git_back": goBack(); return true
    case "git_forward": goForward(); return true
    case "git_go_head":
      if !repo.headOID.isEmpty { select(.commit(repo.headOID)) }
      return true
    case "git_go_working_tree": select(.workingTree); return true
    case "git_checkout": app?.sheet = .git(.pick(.checkout)); return true
    case "git_new_branch":
      let (start, label) = selectedStart
      app?.sheet = .git(.newBranch(start: start, label: label, prefix: ""))
      return true
    case "git_merge": app?.sheet = .git(.pick(.merge)); return true
    case "git_rebase": app?.sheet = .git(.pick(.rebase)); return true
    case "git_rebase_interactive":
      if let oid = selectedOIDs.first, oid != repo.headOID {
        app?.sheet = .git(.planner(base: oid, label: String(oid.prefix(7))))
      } else if repo.hasUpstream {
        app?.sheet = .git(.planner(base: repo.upstream, label: repo.upstream))
      } else {
        app?.sheet = .git(.pick(.planner))
      }
      return true
    case "git_delete_branch": app?.sheet = .git(.pick(.deleteBranch)); return true
    case "git_rename_branch":
      if !repo.branch.isEmpty { app?.sheet = .git(.renameBranch(repo.branch)) }
      return true
    case "git_set_upstream": app?.sheet = .git(.pick(.upstream)); return true
    case "git_unset_upstream":
      if !repo.branch.isEmpty { run("Remove Upstream", [GitStep(["branch", "--unset-upstream", repo.branch])]) }
      return true
    case "git_fetch": fetch(); return true
    case "git_fetch_options": app?.sheet = .git(.fetch); return true
    case "git_pull": pull(); return true
    case "git_pull_options": app?.sheet = .git(.pull); return true
    case "git_push": push(); return true
    case "git_push_options": app?.sheet = .git(.push); return true
    case "git_new_tag":
      let (start, label) = selectedStart
      app?.sheet = .git(.newTag(commit: start, label: label))
      return true
    case "git_add_remote": app?.sheet = .git(.addRemote); return true
    case "git_clone": app?.sheet = .git(.clone); return true
    case "git_create": app?.sheet = .git(.create); return true
    case "git_open": chooseRepository(); return true
    case "git_cancel": cancelRunning(); return true
    case "git_continue": continueOperation(); return true
    case "git_search": searchFocusRequest &+= 1; return true
    case "git_pin": pinCursorFile(); return true
    case "git_unfold_merges":
      // View › Unfold All Merges: the standing choice (git.unfold_merges).
      app?.preferences.git.unfoldMerges.toggle()
      applyHistoryOptions()
      return true
    case "git_file_history":
      if let file = cursorFile { fileHistory(file.path) } else { app?.flash("Put the cursor on a file first") }
      return true
    case "git_show_in_git": fromFiles(.show); return true
    case "git_editor_blame": fromEditor("blame"); return true
    case "git_editor_history": fromEditor("history"); return true
    case "git_editor_line_history": fromEditor("line"); return true
    case "git_editor_changes": fromEditor("changes"); return true
    case "git_add_submodule": app?.sheet = .git(.addSubmodule); return true
    case "git_apply_patch": app?.sheet = .git(.applyPatch(nil)); return true
    case "git_lfs_patterns": app?.sheet = .git(.lfsPatterns); return true
    case "git_custom_commands": app?.sheet = .git(.customCommands); return true
    case "git_repo_settings": app?.sheet = .git(.repoSettings); return true
    case "git_commit_options": app?.sheet = .git(.commitOptions); return true
    case "git_diff_style":
      // Unified or side by side; Auto follows the width again from Settings.
      let current = app?.preferences.git.diffStyle ?? .auto
      let shownSideBySide = current == .sideBySide || (current == .auto && autoSideBySide)
      app?.preferences.git.diffStyle = shownSideBySide ? .unified : .sideBySide
      return true
    case "git_stage_pattern": stageByPattern(unstage: false); return true
    case "git_unstage_pattern": stageByPattern(unstage: true); return true
    case "git_flow_setup": app?.sheet = .git(.workflowSetup); return true
    case "git_flow_start":
      if workflow == nil { app?.sheet = .git(.workflowSetup) } else { app?.sheet = .git(.workflowStart) }
      return true
    case "git_flow_finish", "git_flow_publish", "git_flow_rebase":
      guard let w = workflow, w.kind(of: repo.branch) != nil else { app?.flash("Check out a feature, bugfix, release, hotfix or support branch first"); return true }
      if id == "git_flow_finish" { app?.sheet = .git(.workflowFinish(repo.branch)) }
      if id == "git_flow_publish" { publishWorkflowBranch(repo.branch) }
      if id == "git_flow_rebase" { rebaseWorkflowBranch(repo.branch) }
      return true
    case "git_lfs_fetch": lfsFetch(); return true
    case "git_lfs_track":
      if let file = cursorFile { app?.sheet = .git(.lfsTrack(file.path)) } else { app?.flash("Put the cursor on a file first") }
      return true
    case "git_create_patch":
      if !selectedOIDs.isEmpty { createPatch(.commits(selectedOIDs)) } else { createPatch(.staged) }
      return true
    case "git_copy_patch":
      if !selectedOIDs.isEmpty { copyPatch(.commits(selectedOIDs)) } else { copyPatch(.staged) }
      return true
    case "git_files_apply_patch": fromFiles(.applyPatch); return true
    case "git_update_submodules": updateSubmodule(nil); return true
    case "git_new_worktree": app?.sheet = .git(.newWorktree); return true
    case "git_prune_worktrees": run("Prune Worktrees", [GitStep(["worktree", "prune"])]); return true
    case "git_files_history": fromFiles(.history); return true
    case "git_files_blame": fromFiles(.blame); return true
    case "git_tree_at_commit":
      if case .commit(let oid) = selection { showAllFiles(oid, !allFilesCommits.contains(oid)) } else { app?.flash("Select a commit first") }
      return true
    case "git_blame":
      if let file = cursorFile { openBlame(file.path, rev: file.rev) } else { app?.flash("Put the cursor on a file first") }
      return true
    case "git_save_query": saveQuery(); return true
    case "git_undo": undo(); return true
    case "git_redo": redo(); return true
    case "git_recent_actions": logTab = 1; logShown = true; return true
    case "git_skip": skipOperation(); return true
    case "git_abort": abortOperation(); return true
    case "git_revert":
      if !selectedOIDs.isEmpty { app?.sheet = .git(.revert(selectedOIDs)) }
      return true
    case "git_cherry_pick":
      if !selectedOIDs.isEmpty { app?.sheet = .git(.cherryPick(selectedOIDs)) }
      return true
    case "git_reset":
      if let oid = selectedOIDs.first { app?.sheet = .git(.reset(oid)) }
      return true
    case "git_edit_message":
      if let oid = selectedOIDs.first { app?.sheet = .git(.editMessage(oid)) }
      return true
    case "git_edit_contents":
      if let oid = selectedOIDs.first { editContents(oid) }
      return true
    case "git_squash_parent":
      if let oid = selectedOIDs.first { app?.sheet = .git(.squashParent(oid)) }
      return true
    case "git_squash_selected":
      if selectedOIDs.count > 1 { app?.sheet = .git(.squashSelected(selectedOIDs)) }
      return true
    case "git_fixup_selected":
      if selectedOIDs.count > 1 { squashSelected(selectedOIDs, fixup: true, message: "") }
      return true
    case "git_drop": drop(selectedOIDs); return true
    case "git_move_up", "git_move_down":
      if let oid = selectedOIDs.first { move(oid, up: id == "git_move_up") }
      return true
    case "git_stash":
      run("Stash", [GitStep(["stash", "push", "--include-untracked"])])
      return true
    case "git_stash_options": app?.sheet = .git(.stash); return true
    case "git_pop_stash":
      if stashes.isEmpty { NSSound.beep() } else { popStash(stashes[0]) }
      return true
    case "git_clear_stashes": clearStashes(); return true
    case "git_commit": commit(.commit); return true
    case "git_amend": commit(.amend); return true
    case "git_commit_no_hooks": commit(.commitWithoutHooks); return true
    case "git_amend_no_hooks": commit(.amendWithoutHooks); return true
    case "git_stage_all": track(engine.gitStageAll(activeTab, trackedOnly: false), "Staging…"); return true
    case "git_stage_changed": track(engine.gitStageAll(activeTab, trackedOnly: true), "Staging…"); return true
    case "git_unstage_all": track(engine.gitUnstageAll(activeTab), "Unstaging…"); return true
    case "git_focus_message": focusMessage(); return true
    case "git_earlier_messages":
      if let first = earlierMessages.first { message = first }
      return true
    case "git_wrap_paragraph":
      (app?.mainWindow?.firstResponder as? GitMessageTextView)?.wrapParagraph()
      return true
    case "git_stage_toggle", "git_discard":
      stageOrDiscardAtCursor(discard: id == "git_discard")
      return true
    case "git_go_parent", "git_go_second_parent":
      guard case .commit(let oid) = selection, let commit = commit(oid) else { return true }
      let index = id == "git_go_parent" ? 0 : 1
      if commit.parents.indices.contains(index) { select(.commit(commit.parents[index])) }
      return true
    case "git_go_child":
      guard case .commit(let oid) = selection, let index = engine.gitHistoryIndex(activeTab, oid: oid), index > 0 else { return true }
      // The nearest newer commit that has this one as a parent.
      for row in engine.gitHistoryRows(activeTab, from: max(0, index - 400), count: index - max(0, index - 400)).reversed() {
        if let c = self.commit(row.oid), c.parents.contains(oid) {
          select(.commit(row.oid))
          break
        }
      }
      return true
    case "git_focus_references", "git_filter_references":
      focusReferencesFilter &+= 1
      return true
    case "git_focus_history":
      if let table = historyTable { table.window?.makeFirstResponder(table) }
      return true
    case "git_focus_detail":
      focusDetail()
      return true
    case "git_unfold_all", "git_fold_all":
      unfoldAll(id == "git_unfold_all")
      return true
    case "git_toggle_whitespace":
      ignoreWhitespace.toggle()
      return true
    case "git_toggle_unimportant":
      app?.preferences.git.ignoreUnimportant.toggle()
      return true
    case "git_toggle_wrap":
      // On or off for the diffs as they are shown now; Settings › Git sets Automatic again.
      let style = app?.preferences.git.diffStyle ?? .auto
      let shownSideBySide = style == .sideBySide || (style == .auto && autoSideBySide)
      app?.preferences.git.wrap = wraps(sideBySide: shownSideBySide) ? .off : .on
      return true
    case "git_more_context", "git_less_context", "git_whole_file":
      let current = contextLines ?? app?.preferences.git.diffContext ?? 3
      let steps = [0, 1, 3, 10, 25, 100000]
      if id == "git_whole_file" { contextLines = current >= 100000 ? nil : 100000 }
      else if id == "git_more_context" { contextLines = steps.first { $0 > current } ?? current }
      else { contextLines = steps.last { $0 < current } ?? 0 }
      return true
    case "git_current_branch_only": currentBranchOnly.toggle(); return true
    case "git_first_parents_only": firstParentsOnly.toggle(); return true
    case "git_show_all_refs": showAll(); return true
    case "git_command_log": logShown.toggle(); return true
    case "git_copy_hash":
      if case .commit(let oid) = selection {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(oid, forType: .string)
        app?.flash("Copied \(oid.prefix(7))")
      }
      return true
    case "git_go_reference", "git_go_commit":
      app?.sheet = .git(.pick(id == "git_go_reference" ? .reference : .commit))
      return true
    case "open_in_editor":
      if let cursor { openInEditor(path: cursor.path, line: cursor.line.newLine > 0 ? cursor.line.newLine : cursor.line.oldLine) }
      return true
    case "target_left", "target_right":
      if repo.present { showInFiles(repo.path, side: id == "target_left" ? 0 : 1) }
      return true
    default:
      return false
    }
  }
}
