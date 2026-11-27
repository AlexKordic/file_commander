import AppKit
import FCKit
import SwiftUI

/// Operations in progress, conflicts and rewriting history (spec 12, 13).
extension GitController {
  // MARK: The operation banner (spec 13.1)

  private var operationVerb: String {
    switch repo.operation {
    case "rebase": return "rebase"
    case "cherry-pick": return "cherry-pick"
    case "revert": return "revert"
    case "am": return "am"
    default: return "merge"
    }
  }

  func continueOperation() {
    if repo.conflicted > 0 { app?.flash(repo.conflicted == 1 ? "Resolve the conflict first" : "Resolve the \(repo.conflicted) conflicts first"); return }
    switch repo.operation {
    case "merge":
      // The message git prepared, or what the box holds.
      commit(.commit)
    case "bisect":
      run("End Bisect", [GitStep(["bisect", "reset"])])
    case "rebase" where editingContents:
      saveEditedContents()
    case "cherry-pick", "revert":
      let staged = changes.filter { $0.group == .staged }.count
      var steps: [GitStep] = []
      if staged == 0 {
        // The change is already there: skip the commit, or make it empty on purpose (spec 13.1).
        let alert = NSAlert()
        alert.messageText = "The commit became empty"
        alert.informativeText = "Its changes are already on this branch."
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Commit Anyway")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: skipOperation(); return
        case .alertSecondButtonReturn: steps.append(GitStep(["commit", "--allow-empty", "-F", "-", "--cleanup=strip"], prompt: true, input: continueMessage))
        default: return
        }
      } else {
        steps.append(GitStep(["commit", "-F", "-", "--cleanup=strip"], prompt: true, input: continueMessage))
      }
      // The rest of a sequence, if there is one.
      steps.append(GitStep([operationVerb, "--continue"], prompt: true, allowFailure: true))
      run("Continue", steps) { [weak self] result in
        if result.ok { self?.message = "" }
      }
    default:
      run("Continue", [GitStep([operationVerb, "--continue"], prompt: true)])
    }
  }

  /// The message for continuing: the box, or what git prepared.
  private var continueMessage: String { cleanMessage.isEmpty ? repo.operationMessage : cleanMessage }

  func skipOperation() {
    guard ["rebase", "cherry-pick", "revert", "am"].contains(repo.operation) else { return }
    run("Skip", [GitStep([operationVerb, "--skip"], prompt: true)])
  }

  func abortOperation() {
    guard !repo.operation.isEmpty, repo.operation != "bisect" else { return }
    let resolved = changes.filter { $0.group == .staged }.count
    if resolved > 0 {
      let alert = NSAlert()
      alert.messageText = "Abort the \(repo.operation)?"
      alert.informativeText = "The repository goes back to how it was before it started; \(resolved) staged resolutions are thrown away."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Abort")
      alert.buttons.first?.keyEquivalent = "\u{1b}"
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    run("Abort", [GitStep([operationVerb, "--abort"])])
  }

  // MARK: Conflicted files (spec 13.2)

  func takeSide(_ change: GitChange, ours: Bool) {
    if change.conflict.contains("deleted") {
      // One side deleted the file: keeping it (`ours` true) or deleting it is the choice.
      let keep = ours
      run(keep ? "Keep the File" : "Delete the File", keep ? [GitStep(["add", "--", change.path])] : [GitStep(["rm", "-q", "--", change.path])])
      return
    }
    run(ours ? "Take Ours" : "Take Theirs", [GitStep(["checkout", ours ? "--ours" : "--theirs", "--", change.path]), GitStep(["add", "--", change.path])])
  }

  func markResolved(_ change: GitChange) {
    if let data = workingFile(change.path).flatMap({ $0 }), let text = String(data: data, encoding: .utf8),
       text.contains("\n<<<<<<< ") || text.hasPrefix("<<<<<<< ") {
      let alert = NSAlert()
      alert.messageText = "\(change.path) still has conflict markers"
      alert.informativeText = "Mark it as resolved anyway?"
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Mark as Resolved")
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    run("Mark as Resolved", [GitStep(["add", "--", change.path])])
  }

  /// Puts a resolved file back into conflict, recreating the markers from what git remembers of the conflict (spec 13.2).
  func markUnresolved(_ change: GitChange) {
    run("Mark as Unresolved", [GitStep(["checkout", "-m", "--", change.path])])
  }

  func openMergeEditor(_ path: String) {
    if let session = mergeTool, session.merged == path { openMergeTool(session); return }
    engine.gitRequestConflict(activeTab, path: path)
    mergePath = path
    detailTab = .merge
  }

  func conflict(_ path: String) -> GitConflict? {
    _ = tick
    let conflict = engine.gitConflict(activeTab, path: path)
    return conflict.loaded || conflict.failed ? conflict : nil
  }

  func saveResolution(_ path: String, text: String, stage: Bool, resolved: Bool = true) {
    // fc git mergetool: the result goes to the merged file, and fc learns how it ended.
    if let session = mergeTool, session.merged == path {
      do {
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        finishMergeTool(resolved ? "saved" : "unresolved")
      } catch {
        app?.flash("Can't write \(path)")
        return
      }
      mergePath = nil
      detailTab = .selection
      return
    }
    track(engine.gitSaveResolution(activeTab, path: path, text: text, stage: stage), stage ? "Saving and staging…" : "Saving…")
    mergePath = nil
    detailTab = blameTarget != nil && detailTab == .blame ? .blame : .selection
  }

  // MARK: Revert, cherry-pick, reset (spec 12.4, 12.5)

  /// Newest first: one revert commit per commit (spec 12.4). `mainline` is the parent of a merge to keep (1 the first).
  func revertSteps(_ oids: [String], mainline: Int, noCommit: Bool) -> [GitStep] {
    let ordered = oids.sorted { (engine.gitHistoryIndex(activeTab, oid: $0) ?? 0) < (engine.gitHistoryIndex(activeTab, oid: $1) ?? 0) }
    return ordered.map { oid in
      let merge = (commit(oid)?.parents.count ?? 1) > 1
      return GitStep(["revert", noCommit ? "--no-commit" : "--no-edit"] + (merge ? ["-m", String(mainline)] : []) + [oid], prompt: true)
    }
  }

  func revert(_ oids: [String], mainline: Int = 1, noCommit: Bool = false) {
    guard !oids.isEmpty else { return }
    run(oids.count == 1 ? "Revert" : "Revert \(oids.count) Commits", revertSteps(oids, mainline: mainline, noCommit: noCommit))
  }

  /// Oldest first, as they appear in history from the bottom. empty: 0 skip (drop), 1 keep, 2 stop.
  func cherryPickSteps(_ oids: [String], recordOrigin: Bool, noCommit: Bool, empty: Int) -> [GitStep] {
    let ordered = oids.sorted { (engine.gitHistoryIndex(activeTab, oid: $0) ?? 0) > (engine.gitHistoryIndex(activeTab, oid: $1) ?? 0) }
    var args = ["cherry-pick"]
    if recordOrigin { args.append("-x") }
    if noCommit { args.append("--no-commit") }
    let newEnough = program.version.hasPrefix("2.") && (Int(program.version.split(separator: ".").dropFirst().first ?? "") ?? 0) >= 45
    if !noCommit {
      switch empty {
      case 0: args.append(newEnough ? "--empty=drop" : "--allow-empty")
      case 1: args += newEnough ? ["--empty=keep"] : ["--allow-empty", "--keep-redundant-commits"]
      default: if newEnough { args.append("--empty=stop") }
      }
    }
    return [GitStep(args + ordered, prompt: true)]
  }

  func cherryPick(_ oids: [String], recordOrigin: Bool = false, noCommit: Bool = false, empty: Int = 0) {
    guard !oids.isEmpty else { return }
    run(oids.count == 1 ? "Cherry-pick" : "Cherry-pick \(oids.count) Commits", cherryPickSteps(oids, recordOrigin: recordOrigin, noCommit: noCommit, empty: empty))
  }

  func reset(to oid: String, mode: Int) {
    track(engine.gitReset(activeTab, commit: oid, mode: mode), "Resetting…")
  }

  // MARK: Editing history (spec 12.1, 12.2)

  /// The commits from `oid` up to HEAD along first parents, oldest first; nil when `oid` isn't on that chain or a merge is in it.
  func chain(to oid: String) -> [GitHistoryRow]? {
    guard !repo.headOID.isEmpty else { return nil }
    var rows: [GitHistoryRow] = []
    var current = repo.headOID
    while true {
      guard let index = engine.gitHistoryIndex(activeTab, oid: current), let row = engine.gitHistoryRows(activeTab, from: index, count: 1).first else {
        return nil
      }
      if row.parents > 1 { return nil }
      rows.append(row)
      if row.oid == oid { return rows.reversed() }
      guard let parent = row.parentOIDs.first else { return nil }
      current = parent
      if rows.count > 5000 { return nil }
    }
  }

  /// Why a history edit can't start, or nil.
  func rewriteProblem(_ oid: String) -> String? {
    if !repo.operation.isEmpty { return "A \(repo.operation) is in progress" }
    if chain(to: oid) == nil { return "Only commits of the current branch, with no merge after them, can be edited" }
    return nil
  }

  /// Warns before rewriting commits that a remote branch already has (spec 12).
  private func confirmPublished(_ rows: [GitHistoryRow]) -> Bool {
    let remotes = refs.filter { $0.kind == .remote }
    let published = rows.contains { row in remotes.contains { $0.target == row.oid } } || (repo.hasUpstream && repo.ahead < rows.count)
    guard published else { return true }
    let alert = NSAlert()
    alert.messageText = "Rewrite commits that are already on \(repo.upstream.isEmpty ? "a remote" : repo.upstream)?"
    alert.informativeText = "Others who have the old commits will need to deal with the change, and pushing will need to replace the remote branch."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Rewrite Anyway")
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    return alert.runModal() == .alertSecondButtonReturn
  }

  private func baseArgument(for oldest: GitHistoryRow) -> String { oldest.parentOIDs.first ?? "--root" }

  /// Runs a prepared to-do list from the parent of the oldest commit (or the root); each message goes with the commit git asks it at.
  private func rewrite(_ name: String, rows: [GitHistoryRow], lines: [String], messages: [(key: String, text: String)], editContents: Bool = false) {
    guard let oldest = rows.first, confirmPublished(rows) else { return }
    runPlan(name, base: baseArgument(for: oldest), lines: lines, messages: messages, autostash: !changes.isEmpty, editContents: editContents)
  }

  func editMessage(_ oid: String, message: String) {
    if oid == repo.headOID {
      // On HEAD: amend the message only, whatever is staged.
      run("Edit Message", [GitStep(["commit", "--amend", "--only", "--allow-empty", "-F", "-", "--cleanup=strip"], prompt: true, input: message)])
      return
    }
    guard let rows = chain(to: oid) else { app?.flash(rewriteProblem(oid) ?? ""); return }
    let lines = rows.map { ($0.oid == oid ? "reword " : "pick ") + $0.oid }
    rewrite("Edit Message", rows: rows, lines: lines, messages: [(oid, message)])
  }

  func squashParent(_ oid: String, message: String) { squashIntoParent(oid, message: message) }

  func squashIntoParent(_ oid: String, message: String) {
    guard let all = chain(to: oid), let index = all.firstIndex(where: { $0.oid == oid }), let parentOID = all[index].parentOIDs.first,
          let rows = chain(to: parentOID) else { app?.flash("The commit and its parent must be on the current branch"); return }
    let lines = rows.map { ($0.oid == oid ? "squash " : "pick ") + $0.oid }
    rewrite("Squash into Parent", rows: rows, lines: lines, messages: [(oid, message)])
  }

  /// Squash or fix up a contiguous selection into its oldest commit.
  func squashSelected(_ oids: [String], fixup: Bool, message: String) {
    let ordered = oids.sorted { (engine.gitHistoryIndex(activeTab, oid: $0) ?? 0) > (engine.gitHistoryIndex(activeTab, oid: $1) ?? 0) }
    guard let oldest = ordered.first, let rows = chain(to: oldest) else { app?.flash("Select commits of the current branch"); return }
    let chosen = Set(ordered)
    // A contiguous run: the chosen commits follow each other on the branch.
    guard rows.prefix(ordered.count).allSatisfy({ chosen.contains($0.oid) }), let newest = rows.prefix(ordered.count).last else {
      app?.flash("Select commits that follow each other")
      return
    }
    let lines = rows.map { row -> String in
      if row.oid == oldest { return "pick " + row.oid }
      return (chosen.contains(row.oid) ? (fixup ? "fixup " : "squash ") : "pick ") + row.oid
    }
    rewrite(fixup ? "Fix Up" : "Squash", rows: rows, lines: lines, messages: fixup ? [] : [(newest.oid, message)])
  }

  func drop(_ oids: [String]) {
    let ordered = oids.sorted { (engine.gitHistoryIndex(activeTab, oid: $0) ?? 0) > (engine.gitHistoryIndex(activeTab, oid: $1) ?? 0) }
    guard let oldest = ordered.first, let rows = chain(to: oldest) else { app?.flash("Select commits of the current branch"); return }
    let alert = NSAlert()
    alert.messageText = oids.count == 1 ? "Drop this commit?" : "Drop \(oids.count) commits?"
    alert.informativeText = "Their changes leave the branch. Undo can bring them back."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: oids.count == 1 ? "Drop Commit" : "Drop \(oids.count) Commits")
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    let chosen = Set(ordered)
    rewrite("Drop", rows: rows, lines: rows.map { (chosen.contains($0.oid) ? "drop " : "pick ") + $0.oid }, messages: [])
  }

  /// Moves a commit one place up (towards HEAD) or down.
  func move(_ oid: String, up: Bool) {
    guard let all = chain(to: oid), let index = all.firstIndex(where: { $0.oid == oid }) else { app?.flash(rewriteProblem(oid) ?? ""); return }
    if up {
      guard index + 1 < all.count else { return }
      var rows = all
      rows.swapAt(index, index + 1)
      rewrite("Move Up", rows: all, lines: rows.map { "pick " + $0.oid }, messages: [])
    } else {
      guard let parentOID = all[index].parentOIDs.first, let rows = chain(to: parentOID), rows.count >= 2 else { return }
      var order = rows
      order.swapAt(0, 1)
      rewrite("Move Down", rows: rows, lines: order.map { "pick " + $0.oid }, messages: [])
    }
  }

  /// Edit Contents: stops at the commit with its changes; Continue recommits them (spec 12.1).
  func editContents(_ oid: String) {
    guard let rows = chain(to: oid) else { app?.flash(rewriteProblem(oid) ?? ""); return }
    rewrite("Edit Contents", rows: rows, lines: rows.map { ($0.oid == oid ? "edit " : "pick ") + $0.oid }, messages: [], editContents: true)
  }
}

// MARK: - Undo and redo (spec 12.6)

extension GitController {
  /// The repository's undo list, oldest first.
  var undoList: [GitUndoEntry] {
    _ = tick
    return engine.gitUndoList(activeTab)
  }

  /// The action Undo would undo, and the one Redo would redo.
  var undoTarget: GitUndoEntry? { undoList.last { !$0.undone } }
  var redoTarget: GitUndoEntry? { undoList.first { $0.undone } }

  func undo(backTo: UInt64 = 0) {
    guard let target = undoTarget else { app?.flash("Nothing to undo"); return }
    lastUndoable = false
    if backTo == 0, target.remote {
      // Steps over it with the reason; the next Undo goes further back.
      track(engine.gitUndo(activeTab), "")
      return
    }
    if backTo == 0, published(target) && !confirmUndoPublished(target) { return }
    let id = engine.gitUndo(activeTab, backTo: backTo)
    guard id != 0 else { return }
    followUps[id] = { [weak self] result in
      // An undone commit's message comes back to an empty message box.
      guard let self, result.ok, !result.value.isEmpty, self.cleanMessage.isEmpty else { return }
      self.message = result.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    track(id, "Undoing…")
  }

  func redo(upTo: UInt64 = 0) {
    guard redoTarget != nil else { app?.flash("Nothing to redo"); return }
    lastUndoable = false
    track(engine.gitRedo(activeTab, upTo: upTo), "Redoing…")
  }

  /// A commit-making action whose commit a remote branch has by now.
  private func published(_ entry: GitUndoEntry) -> Bool {
    guard entry.kind == "soft" || entry.kind == "normal", repo.hasUpstream else { return false }
    return repo.ahead == 0 && refs.contains { $0.kind == .remote && $0.target == repo.headOID }
  }

  private func confirmUndoPublished(_ entry: GitUndoEntry) -> Bool {
    let alert = NSAlert()
    alert.messageText = "Undo \(entry.name)? \(repo.upstream) already has the result"
    alert.informativeText = "The branch goes back here only; pushing afterwards will need to replace the remote branch."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Undo")
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    return alert.runModal() == .alertSecondButtonReturn
  }

  /// Recent Actions: undo every action back to `entry` after saying what that involves.
  func undo(backTo entry: GitUndoEntry) {
    let list = undoList
    guard let index = list.firstIndex(where: { $0.id == entry.id }) else { return }
    let involved = list[index...].filter { !$0.undone }.reversed()
    guard !involved.isEmpty else { return }
    let alert = NSAlert()
    alert.messageText = involved.count == 1 ? "Undo \(entry.name)?" : "Undo \(involved.count) actions?"
    alert.informativeText = involved.map { "• " + $0.name + ($0.remote ? " (on a remote: stays as it is)" : "") }.joined(separator: "\n")
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: involved.count == 1 ? "Undo" : "Undo \(involved.count) Actions")
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    undo(backTo: entry.id)
  }
}

/// Recent Actions (spec 18.2): the undo list, newest first.
struct GitRecentActionsView: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let list = Array(git.undoList.reversed())
    VStack(spacing: 0) {
      if list.isEmpty {
        ContentUnavailableView("No actions yet", systemImage: "arrow.uturn.backward",
                               description: Text("What you do here from File Commander is listed, and can be undone."))
      } else {
        List(list) { entry in
          HStack {
            Image(systemName: entry.remote ? "icloud" : entry.undone ? "arrow.uturn.forward" : "checkmark.circle")
              .foregroundStyle(entry.undone ? Color.secondary : entry.remote ? Color.blue : Color.green)
            VStack(alignment: .leading, spacing: 1) {
              Text(entry.name).fontWeight(.medium).foregroundStyle(entry.undone ? .secondary : .primary)
              Text(Date(timeIntervalSince1970: entry.time).formatted(date: .abbreviated, time: .shortened)
                   + (entry.remote ? " · on a remote, can't be undone here" : entry.undone ? " · undone" : ""))
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if entry.undone {
              Button("Redo to Here") { git.redo(upTo: entry.id) }.controlSize(.small)
            } else if !entry.remote {
              Button("Undo to Here…") { git.undo(backTo: entry) }.controlSize(.small)
            }
          }
          .padding(.vertical, 2)
        }
      }
    }
    .explainerAnchor("git.recent_actions")
  }
}

// MARK: - Sheets for history edits

struct GitResetSheet: View {
  let oid: String
  @Environment(AppController.self) private var app
  @State private var mode = 1

  var body: some View {
    let git = app.git
    let branch = git.repo.branch.isEmpty ? "HEAD" : git.repo.branch
    // The commits that leave the branch, and those no other branch, tag or remote branch holds (spec 12.5).
    let leaving = git.preview(["rev-list", "--count", oid + "..HEAD"]).flatMap { Int($0.out.trimmingCharacters(in: .whitespacesAndNewlines)) }
    var lostArgs = ["rev-list", "--count", "HEAD", "--not", oid]
    let _ = { if !git.repo.branch.isEmpty { lostArgs.append("--exclude=" + git.repo.branch) } }()
    let lost = git.preview(lostArgs + ["--branches", "--tags", "--remotes"]).flatMap { Int($0.out.trimmingCharacters(in: .whitespacesAndNewlines)) }
    SheetFrame(title: "Reset \(branch) to \(oid.prefix(7))") {
      if let leaving, leaving > 0 {
        Text((leaving == 1 ? "1 commit leaves \(branch)" : "\(leaving) commits leave \(branch)")
             + (lost.map { $0 == 0 ? "; other references still hold them." : "; \($0) of them no other reference holds (Undo can bring them back)." } ?? "."))
          .font(.callout).foregroundStyle(.secondary)
      }
      Picker("Mode", selection: $mode) {
        Text("Soft: keep the staged changes, and stage the difference").tag(0)
        Text("Mixed: unstage everything; the difference shows as changes").tag(1)
        Text("Keep: move the working tree, keeping uncommitted changes").tag(2)
        Text("Hard: discard uncommitted changes").tag(3)
      }
      .pickerStyle(.radioGroup)
      if mode == 3 {
        Text("Uncommitted changes to tracked files are discarded. A copy is kept, so Undo can bring them back.")
          .foregroundStyle(.red).font(.callout)
      }
      GitCommandPreview(steps: [GitStep(["reset", ["--soft", "--mixed", "--keep", "--hard"][mode], oid])])
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button(mode == 3 ? "Discard Changes and Reset" : "Reset") {
        app.sheet = nil
        git.reset(to: oid, mode: mode)
      }
      .keyboardShortcut(mode == 3 ? nil : .defaultAction)
    }
  }
}

/// A message to edit: Edit Message, and the joined messages of a squash.
struct GitMessageSheet: View {
  let title: String
  let initial: String
  let action: (String) -> Void
  @Environment(AppController.self) private var app
  @State private var text = ""
  @State private var edited = false

  var body: some View {
    SheetFrame(title: title, width: 620) {
      TextEditor(text: Binding(get: { text }, set: { text = $0; edited = true })).font(app.theme.font("git.composer.text")).frame(height: 200)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Save") {
        app.sheet = nil
        action(text.trimmingCharacters(in: .whitespacesAndNewlines))
      }
      .keyboardShortcut("s", modifiers: .command)
      .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      .explainerAnchor("git.sheet.save") {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        app.sheet = nil
        action(text.trimmingCharacters(in: .whitespacesAndNewlines))
      }
    }
    .onAppear { text = initial }
    // The messages may still be on their way when the sheet opens; they fill it until the user types.
    .onChange(of: initial) { if !edited { text = initial } }
  }
}

// MARK: - Cherry-pick and revert sheets (spec 12.4)

struct GitCherryPickSheet: View {
  let oids: [String]
  @Environment(AppController.self) private var app
  @State private var recordOrigin = false
  @State private var noCommit = false
  @State private var empty = 0

  var body: some View {
    let git = app.git
    let steps = git.cherryPickSteps(oids, recordOrigin: recordOrigin, noCommit: noCommit, empty: empty)
    let onto = git.repo.branch.isEmpty ? "HEAD" : git.repo.branch
    SheetFrame(title: oids.count == 1 ? "Cherry-pick \(git.commit(oids[0])?.subject ?? String(oids[0].prefix(7))) onto \(onto)" : "Cherry-pick \(oids.count) commits onto \(onto)") {
      Toggle("Add \u{201c}cherry picked from\u{201d} to the message", isOn: $recordOrigin)
      Toggle("Apply without committing", isOn: $noCommit)
      Picker("A commit that becomes empty", selection: $empty) {
        Text("Skip it").tag(0)
        Text("Keep it as an empty commit").tag(1)
        Text("Stop there").tag(2)
      }
      .disabled(noCommit)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Cherry-pick") {
        app.sheet = nil
        git.cherryPick(oids, recordOrigin: recordOrigin, noCommit: noCommit, empty: empty)
      }
      .keyboardShortcut(.defaultAction)
      .explainerAnchor("git.sheet.ok") {
        app.sheet = nil
        git.cherryPick(oids, recordOrigin: recordOrigin, noCommit: noCommit, empty: empty)
      }
    }
  }
}

struct GitRevertSheet: View {
  let oids: [String]
  @Environment(AppController.self) private var app
  @State private var mainline = 1
  @State private var noCommit = false

  var body: some View {
    let git = app.git
    let merges = oids.compactMap { git.commit($0) }.filter { $0.parents.count > 1 }
    let steps = git.revertSteps(oids, mainline: mainline, noCommit: noCommit)
    SheetFrame(title: oids.count == 1 ? "Revert \(git.commit(oids[0])?.subject ?? String(oids[0].prefix(7)))" : "Revert \(oids.count) commits",
               subtitle: oids.count == 1 ? "A new commit undoes its changes." : "One new commit per commit, newest first.") {
      if let merge = merges.first {
        Picker("Keep the changes of", selection: $mainline) {
          ForEach(Array(merge.parents.enumerated()), id: \.offset) { index, parent in
            Text("parent \(index + 1): \(git.commit(parent)?.subject ?? String(parent.prefix(7)))").tag(index + 1)
          }
        }
        .pickerStyle(.radioGroup)
      }
      Toggle("Revert without committing", isOn: $noCommit)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Revert") {
        app.sheet = nil
        git.revert(oids, mainline: mainline, noCommit: noCommit)
      }
      .keyboardShortcut(.defaultAction)
      .explainerAnchor("git.sheet.ok") {
        app.sheet = nil
        git.revert(oids, mainline: mainline, noCommit: noCommit)
      }
    }
  }
}
