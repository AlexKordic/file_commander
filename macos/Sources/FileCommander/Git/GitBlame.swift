import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// What a blame page shows: a file as of a revision ("" the working tree), with its options.
struct GitBlameTarget: Equatable, Codable {
  var path: String
  var rev = ""
  var line = 0  // The cursor's line, 0-based.
}

/// The pinned blame page (spec 15.2) and the detail area's tabs.
extension GitController {
  enum DetailTab: Equatable { case selection, blame, merge, staged, pin(String) }

  /// Blame on a file: the working tree by default, or as of a commit; a new target goes on the Back list.
  func openBlame(_ path: String, rev: String = "", line: Int = 0) {
    let target = GitBlameTarget(path: path, rev: rev, line: line)
    if let current = blameTarget, current != target {
      blameBack.append(current)
      blameForward = []
    }
    blameTarget = target
    detailTab = .blame
  }

  /// The file under the page cursor, with the commit it belongs to ("" for the working tree).
  var cursorFile: (path: String, rev: String)? {
    guard let key = pageCursor else { return nil }
    let parts = key.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 3 else { return nil }
    if parts[0] == "changes" { return (parts[2], "") }
    if parts[0] == "commit" { return (parts[2], parts[1]) }
    return nil
  }

  func closeBlame() {
    if let key = blameKey { engine.gitCancelBlame(activeTab, key: key) }
    blameTarget = nil
    blameBack = []
    blameForward = []
    if detailTab == .blame { detailTab = mergePath != nil ? .merge : .selection }
  }

  func blameGoBack() {
    guard let previous = blameBack.popLast(), let current = blameTarget else { return }
    blameForward.append(current)
    blameTarget = previous
  }

  func blameGoForward() {
    guard let next = blameForward.popLast(), let current = blameTarget else { return }
    blameBack.append(current)
    blameTarget = next
  }

  /// The engine's key for the page as it is now (options included); nil without a page.
  var blameKey: String? {
    guard let t = blameTarget else { return nil }
    return engine.gitRequestBlame(activeTab, path: t.path, rev: t.rev, ignoreWhitespace: blameIgnoreWhitespace, followMoves: blameFollowMoves,
                                  skipListed: blameSkipListed, reload: false)
  }

  func blame() -> GitBlame? {
    _ = tick
    guard let key = blameKey else { return nil }
    let b = engine.gitBlame(activeTab, key: key)
    return b.loaded || b.failed ? b : nil
  }

  /// Reads a working-tree blame again (after the file changed).
  func reloadBlame() {
    guard let t = blameTarget else { return }
    _ = engine.gitRequestBlame(activeTab, path: t.path, rev: t.rev, ignoreWhitespace: blameIgnoreWhitespace, followMoves: blameFollowMoves,
                               skipListed: blameSkipListed, reload: true)
    tick &+= 1
  }

  /// Blame Before This Change: the file as of the parent of the line's commit, at the same line, under its name then.
  func blameBefore(_ run: GitBlameRun, line: Int) {
    guard !run.previousOID.isEmpty else { app?.flash("This line came with the file's first version"); return }
    openBlame(run.previousPath.isEmpty ? blameTarget?.path ?? "" : run.previousPath, rev: run.previousOID, line: run.sourceLine + (line - run.start))
  }

  /// The repository's list of commits blame skips (blame.ignoreRevsFile), if it has one.
  var blameIgnoreFile: String? {
    let file = config("blame.ignoreRevsFile")
    // Editing the list on a host isn't offered; the option to skip it still is.
    guard !file.isEmpty, !isOnHost else { return nil }
    return file.hasPrefix("/") ? file : repo.path + "/" + file
  }

  func addToIgnoreList(_ oid: String) {
    guard let file = blameIgnoreFile else { return }
    let existing = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
    guard !existing.contains(oid) else { return }
    let text = existing + (existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n") + oid + "\n"
    do { try text.write(toFile: file, atomically: true, encoding: .utf8) } catch { app?.flash("Can't write \(file)"); return }
    reloadBlame()
  }
}

/// The tabs over the detail area when pages are pinned: Selection, Blame, the merge editor.
struct GitDetailTabs: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    HStack(spacing: 2) {
      tab("Selection", systemImage: "list.bullet.rectangle", selected: git.detailTab == .selection, close: nil) { git.detailTab = .selection }
      if let target = git.blameTarget {
        tab("Blame: " + (target.path as NSString).lastPathComponent, systemImage: "person.text.rectangle", selected: git.detailTab == .blame,
            close: { git.closeBlame() }) { git.detailTab = .blame }
      }
      if let path = git.stagedEditPath {
        tab("Staged: " + (path as NSString).lastPathComponent, systemImage: "square.and.pencil", selected: git.detailTab == .staged,
            close: { git.stagedEditPath = nil; if git.detailTab == .staged { git.detailTab = .selection } }) { git.detailTab = .staged }
      }
      ForEach(git.pins) { pin in
        tab(pin.title, systemImage: "pin", selected: git.detailTab == .pin(pin.id), close: { git.unpin(pin.id) }) { git.detailTab = .pin(pin.id) }
      }
      if let path = git.mergePath {
        tab("Merge: " + (path as NSString).lastPathComponent, systemImage: "arrow.triangle.merge", selected: git.detailTab == .merge,
            dot: git.hasMergeWork(path), close: { git.mergePath = nil; if git.detailTab == .merge { git.detailTab = .selection } }) { git.detailTab = .merge }
      }
      Spacer()
    }
    .padding(.horizontal, 8).padding(.top, 5)
    .background(Color(nsColor: .windowBackgroundColor))
    .overlay(alignment: .bottom) { Divider() }
  }

  private func tab(_ title: String, systemImage: String, selected: Bool, dot: Bool = false, close: (() -> Void)?, action: @escaping () -> Void) -> some View {
    HStack(spacing: 5) {
      Image(systemName: systemImage).font(.caption)
      Text(title).lineLimit(1)
      if dot { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
      if let close {
        Button(action: close) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }.buttonStyle(.borderless)
      }
    }
    .font(.callout)
    .padding(.horizontal, 10).padding(.vertical, 4)
    .background(selected ? Color(nsColor: .textBackgroundColor) : Color.clear, in: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
  }
}

/// The blame page: the text with a margin saying which commit last changed each line.
struct GitBlameView: View {
  @Environment(AppController.self) private var app
  @FocusState private var focused: Bool
  @State private var cursor = 0

  var body: some View {
    let git = app.git
    let target = git.blameTarget
    let blame = git.blame()
    VStack(spacing: 0) {
      header(target, blame)
      Divider()
      if let blame {
        if blame.failed {
          ContentUnavailableView(blame.binary ? "A binary file" : "Can't blame the file", systemImage: "doc.questionmark", description: Text(blame.error))
        } else {
          lines(blame)
        }
      } else {
        ProgressView("Reading \(target.map { ($0.path as NSString).lastPathComponent } ?? "")…").frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .onAppear { cursor = target?.line ?? 0; focused = true }
    .onChange(of: target) { cursor = target?.line ?? 0 }
    .explainerAnchor("git.blame")
  }

  private func header(_ target: GitBlameTarget?, _ blame: GitBlame?) -> some View {
    let git = app.git
    @Bindable var bindable = git
    let run = blame.flatMap { b in GitBlameView.run(at: cursor, in: b) }
    let commit = blame.flatMap { b in run.flatMap { b.commits.indices.contains($0.commit) ? b.commits[$0.commit] : nil } }
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Button { git.blameGoBack() } label: { Image(systemName: "chevron.left") }.disabled(git.blameBack.isEmpty).help("Back")
        Button { git.blameGoForward() } label: { Image(systemName: "chevron.right") }.disabled(git.blameForward.isEmpty).help("Forward")
        Text(target?.path ?? "").font(.headline).lineLimit(1).truncationMode(.head)
        Text("as of " + ((target?.rev ?? "").isEmpty ? "the working tree" : String(target!.rev.prefix(9)))).foregroundStyle(.secondary).lineLimit(1)
        if let blame, !blame.done && !blame.failed { ProgressView().controlSize(.small).help("Blame fills in as git reports it") }
        Spacer(minLength: 4)
        Toggle("Ignore Whitespace", isOn: $bindable.blameIgnoreWhitespace).toggleStyle(.checkbox)
        Toggle("Follow Moves", isOn: $bindable.blameFollowMoves).toggleStyle(.checkbox)
        if git.blameIgnoreFile != nil { Toggle("Skip Listed", isOn: $bindable.blameSkipListed).toggleStyle(.checkbox) }
        Button("Open in Editor") { if let target { git.openInEditor(path: target.path, line: cursor + 1) } }
          .disabled(!(target?.rev ?? "").isEmpty && false)
      }
      .controlSize(.small)
      Text(commit.map { $0.uncommitted ? "Not committed" : "\($0.oid.prefix(7)) \($0.summary) — \($0.author), \(GitFormat.date($0.time, format: app.preferences.git.timeFormat))" } ?? " ")
        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
  }

  static func run(at line: Int, in blame: GitBlame) -> GitBlameRun? {
    blame.runs.last { $0.start <= line && line < $0.start + $0.count }
  }

  /// Age buckets 1 (newest) to 8 (oldest), by the order of the commits' times in this file.
  static func ages(_ blame: GitBlame) -> [Int: Int] {
    let order = blame.commits.indices.filter { !blame.commits[$0].uncommitted }.sorted { blame.commits[$0].time > blame.commits[$1].time }
    var out: [Int: Int] = [:]
    for (rank, index) in order.enumerated() { out[index] = 1 + (order.count <= 1 ? 0 : rank * 7 / (order.count - 1)) }
    return out
  }

  private func lines(_ blame: GitBlame) -> some View {
    let git = app.git
    let font = app.theme.font("git.diff.text")
    let ages = GitBlameView.ages(blame)
    let cursorRun = GitBlameView.run(at: cursor, in: blame)
    let cursorCommit = cursorRun?.commit ?? -1
    // The line each line's run starts at, and its commit, for the margin.
    var lineRun = [Int](repeating: -1, count: blame.lines.count)
    for (index, run) in blame.runs.enumerated() {
      for line in max(0, run.start)..<min(blame.lines.count, run.start + run.count) { lineRun[line] = index }
    }
    let digits = String(blame.lines.count).count
    return ScrollViewReader { proxy in
      ScrollView([.vertical, .horizontal]) {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(blame.lines.indices, id: \.self) { line in
            let runIndex = lineRun[line]
            let run = runIndex >= 0 ? blame.runs[runIndex] : nil
            let commit = run.flatMap { blame.commits.indices.contains($0.commit) ? blame.commits[$0.commit] : nil }
            let first = run.map { $0.start == line } ?? false
            HStack(spacing: 0) {
              // The strip in the age color, and on a run's first line who and when.
              Rectangle()
                .fill(commit.map { $0.uncommitted ? app.theme.color("git.blame.uncommitted") : app.theme.color("git.blame.age\(ages[run!.commit] ?? 8)") }
                      ?? Color.clear)
                .frame(width: 4)
              Group {
                if first, let commit {
                  if commit.uncommitted {
                    Text("Not committed").foregroundStyle(.secondary)
                  } else {
                    Text("\(commit.oid.prefix(7)) ").font(.caption.monospaced()) + Text(commit.author.split(separator: " ").first.map(String.init) ?? commit.author)
                      + Text("  " + GitBlameView.age(commit.time)).foregroundStyle(.secondary)
                  }
                } else {
                  Text(" ")
                }
              }
              .font(.caption)
              .lineLimit(1)
              .frame(width: 190, alignment: .leading)
              .padding(.leading, 6)
              .help(commit.map { $0.uncommitted ? "Changed in the working tree" : "\($0.author) <\($0.email)>\n\(GitFormat.date($0.time))\n\($0.summary)" } ?? "")
              .onTapGesture {
                cursor = line
                if let commit, !commit.uncommitted { git.reveal(oid: commit.oid); git.detailTab = .blame }
              }
              Text(String(line + 1).leftPadded(digits)).font(font).foregroundStyle(.secondary).padding(.horizontal, 6)
              Text(blame.lines[line].isEmpty ? " " : blame.lines[line]).font(font).fixedSize().textSelection(.enabled)
              Spacer(minLength: 0)
            }
            .background(line == cursor ? Color.accentColor.opacity(0.18)
                        : run?.commit == cursorCommit && cursorCommit >= 0 ? Color.accentColor.opacity(runIndex >= 0 && blame.runs[runIndex].start == cursorRun?.start ? 0.10 : 0.05)
                        : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture { cursor = line; focused = true }
            .contextMenu { menu(blame, run: run, commit: commit, line: line) }
            .id(line)
          }
        }
        .padding(.vertical, 4)
      }
      .focusable()
      .focused($focused)
      .focusEffectDisabled()
      .onKeyPress(.downArrow) { cursor = min(cursor + 1, blame.lines.count - 1); proxy.scrollTo(cursor); return .handled }
      .onKeyPress(.upArrow) { cursor = max(cursor - 1, 0); proxy.scrollTo(cursor); return .handled }
      .onKeyPress(.return) {
        // Return: the line's commit in the History list, its page under Selection; blame stays open.
        if let run = cursorRun, blame.commits.indices.contains(run.commit), !blame.commits[run.commit].uncommitted {
          git.reveal(oid: blame.commits[run.commit].oid)
          git.detailTab = .selection
        }
        return .handled
      }
      .onAppear { if let line = git.blameTarget?.line, line > 0 { DispatchQueue.main.async { proxy.scrollTo(line, anchor: .center) } } }
      .onChange(of: git.blameTarget) { if let line = git.blameTarget?.line { DispatchQueue.main.async { proxy.scrollTo(line, anchor: .center) } } }
    }
  }

  @ViewBuilder private func menu(_ blame: GitBlame, run: GitBlameRun?, commit: GitBlameCommit?, line: Int) -> some View {
    let git = app.git
    let path = git.blameTarget?.path ?? ""
    if let run, let commit, !commit.uncommitted {
      Button("Blame Before This Change") { git.blameBefore(run, line: line) }
      Button("Show Commit") { git.reveal(oid: commit.oid); git.detailTab = .selection }
      Button("Copy Hash") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(commit.oid, forType: .string) }
      if git.blameIgnoreFile != nil { Button("Add This Commit to the List") { git.addToIgnoreList(commit.oid) } }
      Divider()
    }
    Button("History of This Line") { git.linesHistory(path, from: line + 1, to: line + 1) }
    Button("File History") { git.fileHistory(path) }
    Button("Open in Editor") { git.openInEditor(path: path, line: line + 1) }
    if (git.blameTarget?.rev ?? "").isEmpty { Button("Reload") { git.reloadBlame() } }
  }

  /// "3 d", "2 mo", "1 y": how long ago, short.
  static func age(_ time: Int64) -> String {
    let seconds = max(0, Date().timeIntervalSince1970 - Double(time))
    let days = seconds / 86400
    if days < 1 { return "\(max(1, Int(seconds / 3600))) h" }
    if days < 31 { return "\(Int(days)) d" }
    if days < 365 { return "\(Int(days / 30)) mo" }
    return "\(Int(days / 365)) y"
  }
}

private extension String {
  func leftPadded(_ width: Int) -> String { count >= width ? self : String(repeating: " ", count: width - count) + self }
}

// MARK: - From Files (spec 3.3)

extension GitController {
  enum FilesAction { case show, history, blame, applyPatch, lines(Int, Int), blameAt(Int), search(String), mergeTool(GitMergeToolSession), changes }

  /// Show in Git, File History, Blame on the item under the cursor in the focused pane: Git opens its repository and,
  /// once that is read, the page asked for.
  func fromFiles(_ action: FilesAction) {
    guard let app else { return }
    let side = engine.focusedSide
    let pane = engine.pane(side)
    guard pane.kind == .local else { app.flash("Repositories on servers open in a later version of the Git view"); return }
    let row = pane.cursorRow >= 0 ? engine.row(side, Int(pane.cursorRow)) : nil
    let item = (row.map { $0.name == ".." ? pane.path : $0.path } ?? pane.path)
    var isFolder: ObjCBool = false
    FileManager.default.fileExists(atPath: item, isDirectory: &isFolder)
    if case .blame = action, isFolder.boolValue { app.flash("Blame shows the lines of a file"); return }
    if case .applyPatch = action, isFolder.boolValue { app.flash("Choose a .patch or .diff file"); return }
    app.showGit(follow: false)
    open(isFolder.boolValue ? item : GitController.parent(of: item))
    pendingFiles = (item, isFolder.boolValue, action, Date())
    performPendingFiles()
  }

  /// Runs the Files action once the item's repository is the one shown.
  func performPendingFiles() {
    guard let pending = pendingFiles else { return }
    if Date().timeIntervalSince(pending.since) > 15 { pendingFiles = nil; return }
    guard repo.present, repo.loaded, !repo.path.isEmpty else { return }
    let root = repo.path.hasSuffix("/") ? repo.path : repo.path + "/"
    guard pending.item == repo.path || pending.item.hasPrefix(root) else { return }
    pendingFiles = nil
    let relative = pending.item == repo.path ? "" : String(pending.item.dropFirst(root.count))
    switch pending.action {
    case .show:
      if !relative.isEmpty && !pending.folder { search("file:" + GitController.quote(relative)) }
    case .history:
      if relative.isEmpty { return }
      if pending.folder { folderHistory(relative) } else { fileHistory(relative) }
    case .blame:
      openBlame(relative)
    case .applyPatch:
      app?.sheet = .git(.applyPatch(pending.item))
    case .lines(let from, let to):
      linesHistory(relative, from: from, to: to)
    case .blameAt(let line):
      openBlame(relative, line: line)
    case .search(let query):
      search(query)
    case .mergeTool(let session):
      openMergeTool(session)
    case .changes:
      // The working tree's page with the file's change unfolded.
      select(.workingTree)
      for change in changes where change.path == relative { setUnfolded("changes:\(change.group.rawValue):\(change.path)", true) }
      if !changes.contains(where: { $0.path == relative }) { app?.flash("\(relative) has no changes") }
    }
  }
}

// MARK: - fc git (spec 17.7)

/// `fc git mergetool`: the three files, where the result goes, and the file fc waits on.
struct GitMergeToolSession: Equatable {
  var base = "", ours = "", theirs = "", merged = "", result = ""
}

extension GitController {
  /// filecommander://git?action=…: from `fc git` in a terminal.
  func handle(url: URL) {
    guard let app, url.scheme == "filecommander", url.host == "git",
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
    var q: [String: String] = [:]
    for item in items { q[item.name] = item.value ?? "" }
    Trace.write("git url \(q["action"] ?? "show") \(q["path"] ?? q["merged"] ?? "")")
    let cwd = q["cwd"] ?? FileManager.default.homeDirectoryForCurrentUser.path
    let path = q["path"] ?? cwd
    var isFolder: ObjCBool = false
    FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
    // A folder on an SSH host can't be looked at from here: show, search and the folder history take it as a folder.
    if path.hasPrefix("ssh://") && ["show", "search", ""].contains(q["action"] ?? "") { isFolder = true }
    let folder = isFolder.boolValue ? path : GitController.parent(of: path)
    app.showGit(follow: false)
    NSApp.activate(ignoringOtherApps: true)
    let from = Int(q["from"] ?? "") ?? 0, to = Int(q["to"] ?? "") ?? 0
    switch q["action"] ?? "show" {
    case "log":
      open(folder)
      pendingFiles = (path, isFolder.boolValue, from > 0 ? .lines(from, max(from, to)) : .history, Date())
    case "blame":
      open(folder)
      pendingFiles = (path, false, .blameAt(max(0, from - 1)), Date())
    case "search":
      open(cwd)
      pendingFiles = (cwd, true, .search(q["query"] ?? ""), Date())
    case "mergetool":
      let session = GitMergeToolSession(base: q["base"] ?? "", ours: q["ours"] ?? "", theirs: q["theirs"] ?? "", merged: q["merged"] ?? "",
                                        result: q["result"] ?? "")
      let where_ = GitController.parent(of: session.merged)
      open(where_.isEmpty ? cwd : where_)
      pendingFiles = (where_.isEmpty ? cwd : where_, true, .mergeTool(session), Date())
    default:
      open(folder)
      pendingFiles = (path, isFolder.boolValue, .show, Date())
    }
    performPendingFiles()
  }

  func openMergeTool(_ session: GitMergeToolSession) {
    Trace.write("git mergetool \(session.merged)")
    mergeTool = session
    engine.gitRequestConflictFiles(activeTab, base: session.base, ours: session.ours, theirs: session.theirs, merged: session.merged)
    mergePath = session.merged
    detailTab = .merge
  }

  /// Tells the waiting fc how it ended: saved, unresolved (saved with markers) or cancelled.
  func finishMergeTool(_ outcome: String) {
    guard let session = mergeTool else { return }
    try? outcome.write(toFile: session.result, atomically: true, encoding: .utf8)
    mergeTool = nil
  }

  /// Settings › Git: makes File Commander git's merge tool (merge.tool fc).
  func installMergeTool() -> String? {
    guard let fc = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("fc").path,
          FileManager.default.isExecutableFile(atPath: fc) else { return "The fc program isn't in this app bundle" }
    let quoted = "'" + fc.replacingOccurrences(of: "'", with: "'\\''") + "'"
    let steps = [GitStep(["config", "--global", "merge.tool", "fc"]),
                 GitStep(["config", "--global", "mergetool.fc.cmd", quoted + " git mergetool \"$BASE\" \"$LOCAL\" \"$REMOTE\" -o \"$MERGED\""]),
                 GitStep(["config", "--global", "mergetool.fc.trustExitCode", "true"])]
    if activeTab != 0 { run("Use File Commander as the Merge Tool", steps) } else { return "Open a repository first" }
    return nil
  }
}

// MARK: - Repositories on SSH hosts (spec 20.6)

extension GitController {
  /// The repository is on an SSH host (its path is ssh://host/…).
  var isOnHost: Bool { repo.path.hasPrefix("ssh://") }

  /// A working-tree file's bytes: read here, or over the connection for a repository on a host (nil until it arrives).
  func workingFile(_ relative: String) -> Data?? {
    if !isOnHost { return .some(FileManager.default.contents(atPath: repo.path + "/" + relative)) }
    _ = tick
    let blob = engine.gitBlob(activeTab, key: engine.gitRequestBlob(activeTab, object: "worktree:" + relative))
    guard blob.loaded else { return nil }
    return .some(blob.ok ? blob.data : nil)
  }
}

// MARK: - From the Editor (spec 3.3)

extension GitController {
  /// The file shown in the Editor: among the files File Commander handed to it, the one named like the active tab.
  var editorFile: String? {
    guard let app else { return nil }
    // A tab's title may carry a mark for unsaved changes.
    let title = app.editor.title.trimmingCharacters(in: CharacterSet(charactersIn: " •●*+[]"))
    guard !title.isEmpty else { return nil }
    return app.engine.editorOpenedFiles.last { ($0 as NSString).lastPathComponent == title }
  }

  /// Blame This File, History of This File, Changes in This File from the Editor's Git menu.
  func fromEditor(_ action: String) {
    guard let app else { return }
    guard let path = editorFile else {
      app.flash("Git works on files opened from File Commander; open this one with F4 from a pane")
      return
    }
    // The cursor's line, as Fresh's status bar shows it: blame opens there, and History of This Line follows it.
    let line = app.editor.cursorLine
    if action == "line" && line == nil { app.flash("The editor doesn't show the cursor's line; turn on its position in the status bar"); return }
    let folder = GitController.parent(of: path)
    app.showGit(follow: false)
    open(folder)
    let what: FilesAction
    switch action {
    case "blame": what = line.map { .blameAt(max(0, $0 - 1)) } ?? .blame
    case "changes": what = .changes
    case "line": what = .lines(line ?? 1, line ?? 1)
    default: what = .history
    }
    pendingFiles = (path, false, what, Date())
    performPendingFiles()
  }
}

extension GitController {
  /// The folder a path is in, keeping ssh://host/ whole (NSString would make it ssh:/host).
  static func parent(of path: String) -> String {
    guard path.hasPrefix("ssh://") else { return (path as NSString).deletingLastPathComponent }
    let rest = path.dropFirst(6)
    guard let slash = rest.firstIndex(of: "/"), let last = rest.lastIndex(of: "/") else { return path }
    return "ssh://" + String(rest[..<(last == slash ? rest.index(after: slash) : last)])
  }
}

// MARK: - Pinned files (spec 6.4)

/// A file's diff kept as a page of its own: what to show, and its title.
struct GitPin: Codable, Equatable, Identifiable {
  var id: String
  var title: String
  var kind: Int  // GitDiffQuery.Kind
  var commit = "", base = "", path = "", oldPath = ""

  var query: GitDiffQuery {
    var q = GitDiffQuery()
    q.kind = GitDiffQuery.Kind(rawValue: kind) ?? .unstaged
    q.commit = commit
    q.base = base
    q.path = path
    q.oldPath = oldPath
    return q
  }
}

extension GitController {
  private var pinsFile: URL { URL(fileURLWithPath: engine.profileDirectory).appendingPathComponent("git/pins.json") }

  /// The repository's pinned files, restored on launch.
  var pins: [GitPin] {
    _ = tick
    guard let data = try? Data(contentsOf: pinsFile), let all = try? JSONDecoder().decode([String: [GitPin]].self, from: data) else { return [] }
    return all[repo.path] ?? []
  }

  private func savePins(_ pins: [GitPin]) {
    var all: [String: [GitPin]] = [:]
    if let data = try? Data(contentsOf: pinsFile), let saved = try? JSONDecoder().decode([String: [GitPin]].self, from: data) { all = saved }
    all[repo.path] = pins.isEmpty ? nil : pins
    try? FileManager.default.createDirectory(at: pinsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(all) { try? data.write(to: pinsFile, options: .atomic) }
    tick &+= 1
  }

  /// Pin: the file's diff as it is queried here, in a tab of its own.
  func pin(_ query: GitDiffQuery) {
    let id = "\(query.kind.rawValue):\(query.base):\(query.commit):\(query.path)"
    var list = pins
    if !list.contains(where: { $0.id == id }) {
      let at = query.commit.isEmpty ? (query.kind == .staged ? " (staged)" : "") : " @ " + String(query.commit.prefix(7))
      list.append(GitPin(id: id, title: (query.path as NSString).lastPathComponent + at, kind: query.kind.rawValue, commit: query.commit,
                         base: query.base, path: query.path, oldPath: query.oldPath))
      savePins(list)
    }
    detailTab = .pin(id)
  }

  func unpin(_ id: String) {
    savePins(pins.filter { $0.id != id })
    if detailTab == .pin(id) { detailTab = .selection }
  }

  /// ⌥Return on a file row: pin what the cursor is on.
  func pinCursorFile() {
    guard let key = pageCursor else { return }
    if key.hasPrefix("changes:"), let change = changes.first(where: { "changes:\($0.group.rawValue):\($0.path)" == key }) {
      pin(changeQuery(change))
    } else if case .commit(let oid) = selection, let commit = commit(oid), let file = commit.files.first(where: { key == "commit:\(oid):\($0.path)" }) {
      pin(commitQuery(commit, file))
    }
  }
}

/// A pinned file's page: its diff, whole, filling the detail area.
struct GitPinPage: View {
  let pin: GitPin
  @Environment(AppController.self) private var app

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(pin.path).font(.headline).lineLimit(1).truncationMode(.head)
        Text(pin.commit.isEmpty ? (pin.kind == GitDiffQuery.Kind.staged.rawValue ? "staged" : "working tree") : String(pin.commit.prefix(7)))
          .font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("Open in Editor") { app.git.openInEditor(path: pin.path, line: 0) }.controlSize(.small)
        Button("Close Page") { app.git.unpin(pin.id) }.controlSize(.small)
      }
      .padding(10)
      Divider()
      ScrollView {
        GitInlineDiff(query: pin.query, path: pin.path, workingTree: pin.commit.isEmpty, focusKey: "pin:" + pin.id)
          .padding(.vertical, 6)
      }
    }
    .explainerAnchor("git.pin")
  }
}
