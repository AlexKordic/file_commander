import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// One commit in a preview or the rebase planner, read with `log --format=%H%x00%P%x00%m%x00%s%x00%B%x1e`.
struct GitPlanCommit: Identifiable, Hashable {
  var oid = "", parents: [String] = [], mark = "", subject = "", message = ""
  var id: String { oid }

  static let format = "--format=%H%x00%P%x00%m%x00%s%x00%B%x1e"

  static func parse(_ text: String) -> [GitPlanCommit] {
    text.split(separator: "\u{1e}").compactMap { record in
      let fields = record.trimmingCharacters(in: .newlines).split(separator: "\0", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
      guard fields.count == 5, !fields[0].isEmpty else { return nil }
      return GitPlanCommit(oid: fields[0], parents: fields[1].split(separator: " ").map(String.init), mark: fields[2], subject: fields[3],
                           message: fields[4].trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }
}

extension GitController {
  /// A read-only git command for a preview; nil until it arrives (spec 9.5, 12.3).
  func preview(_ args: [String]) -> GitRead? {
    _ = tick
    let key = engine.gitRequestRead(activeTab, args: args)
    let read = engine.gitRead(activeTab, key: key)
    return read.loaded ? read : nil
  }

  /// The commits a rebase onto `base` replays, oldest first ("--root" for all of them).
  func planCommits(base: String) -> [GitPlanCommit]? {
    let args = base == "--root" ? ["log", "--reverse", GitPlanCommit.format, "HEAD"]
                                : ["log", "--reverse", GitPlanCommit.format, "--right-only", "--cherry-pick", base + "...HEAD"]
    return preview(args).map { GitPlanCommit.parse($0.out) }
  }

  /// Runs a plan: the to-do list, and the messages paired with the commit git will ask at (spec 12.3).
  func runPlan(_ name: String, base: String, lines: [String], messages: [(key: String, text: String)], autostash: Bool, editContents: Bool = false,
               updateRefs: Bool? = nil, keepMerges: Bool = false) {
    let update = updateRefs ?? (config("rebase.updateRefs").lowercased() == "true")
    Trace.write("git plan \(name) onto \(base): " + lines.joined(separator: " | ") + "; messages for " + messages.map { String($0.key.prefix(7)) }.joined(separator: ", "))
    let id = engine.gitRewrite(activeTab, name: name, base: base, todo: lines.joined(separator: "\n") + "\n", messageKeys: messages.map(\.key),
                               messages: messages.map(\.text), autostash: autostash, editContents: editContents, updateRefs: update,
                               keepMerges: keepMerges)
    if id == 0 { app?.flash("The history editor helper is missing") }
    track(id, name + "…")
  }


  /// Stopped at a commit taken apart by Edit Contents: its changes are staged on its parent (spec 12.1).
  var editingContents: Bool {
    repo.operation == "rebase" && repo.operationStop == "edit" && !repo.operationIncoming.isEmpty && !repo.headOID.hasPrefix(repo.operationIncoming)
      && !repo.operationIncoming.hasPrefix(repo.headOID)
  }

  /// Save Changes: recommits what is staged with the message in the box, then replays the later commits.
  func saveEditedContents() {
    let staged = changes.filter { $0.group == .staged }.count
    var steps: [GitStep] = []
    if staged > 0 {
      let message = cleanMessage.isEmpty ? (commit(repo.operationIncoming)?.message ?? "") : cleanMessage
      guard !message.isEmpty else { app?.flash("Write a message for the commit"); return }
      steps.append(GitStep(["commit", "-F", "-", "--cleanup=strip"], prompt: true, input: message))
    } else {
      let alert = NSAlert()
      alert.messageText = "Nothing is staged"
      alert.informativeText = "Without staged changes the commit goes away. Stage what it should keep, or go on without it."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Go On Without It")
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    steps.append(GitStep(["rebase", "--continue"], prompt: true))
    run("Save Changes", steps) { [weak self] result in
      if result.ok { self?.message = "" }
    }
  }

  func cancelEditingContents() {
    run("Cancel Editing", [GitStep(["rebase", "--abort"])])
  }
}

// MARK: - Rebase onto (spec 9.5)

struct GitRebaseSheet: View {
  let ref: String
  let label: String
  @Environment(AppController.self) private var app
  @State private var autostash = true
  @State private var keepMerges = false
  @State private var updateRefs = false
  @State private var loaded = false

  var body: some View {
    let git = app.git
    let current = git.repo.branch.isEmpty ? "HEAD" : git.repo.branch
    let read = git.preview(["log", GitPlanCommit.format, "--cherry-mark", "--right-only", ref + "...HEAD"])
    let commits = read.map { GitPlanCommit.parse($0.out) } ?? []
    let replayed = commits.filter { $0.mark != "=" }
    let skipped = commits.filter { $0.mark == "=" }
    let merges = replayed.contains { $0.parents.count > 1 }
    var args = ["rebase"]
    if autostash && !git.changes.isEmpty { args.append("--autostash") }
    if keepMerges { args.append("--rebase-merges") }
    if updateRefs { args.append("--update-refs") }
    args.append(ref)
    let steps = [GitStep(args, prompt: true)]
    return SheetFrame(title: "Rebase \(current) onto \(label)", width: 600) {
      if read == nil {
        ProgressView("Reading the commits…").frame(maxWidth: .infinity)
      } else if replayed.isEmpty {
        Text(skipped.isEmpty ? "\(label) already has everything of \(current); the branch just moves." : "\(label) already has all \(skipped.count) commits of \(current).")
          .foregroundStyle(.secondary)
      } else {
        Text(replayed.count == 1 ? "1 commit is replayed:" : "\(replayed.count) commits are replayed:")
        ScrollView {
          VStack(alignment: .leading, spacing: 2) {
            ForEach(replayed) { c in
              HStack { Text(c.oid.prefix(7)).font(.caption.monospaced()).foregroundStyle(.secondary); Text(c.subject).lineLimit(1) }
            }
            ForEach(skipped) { c in
              HStack {
                Text(c.oid.prefix(7)).font(.caption.monospaced()).foregroundStyle(.secondary)
                Text(c.subject).lineLimit(1).strikethrough().foregroundStyle(.secondary)
                Text("already in \(label)").font(.caption).foregroundStyle(.secondary)
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 180)
      }
      if !git.changes.isEmpty { Toggle("Stash and reapply uncommitted changes", isOn: $autostash) }
      Toggle("Keep merge commits", isOn: $keepMerges).disabled(!merges && !keepMerges)
      Toggle("Move other branches in the range along", isOn: $updateRefs)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Plan…") {
        app.sheet = nil
        DispatchQueue.main.async { app.sheet = .git(.planner(base: ref, label: label)) }
      }
      .help(merges ? "Reword, edit or drop commits first; the merges are kept" : "Reorder, reword, squash or drop the commits first")
      Spacer()
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Rebase") { start(steps) }
        .keyboardShortcut(.defaultAction)
        .disabled(read == nil)
        .explainerAnchor("git.sheet.ok") { start(steps) }
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      let configured = git.config("rebase.autoStash").lowercased()
      autostash = configured.isEmpty || configured == "true"
      updateRefs = git.config("rebase.updateRefs").lowercased() == "true"
    }
  }

  private func start(_ steps: [GitStep]) {
    let git = app.git
    // Published commits get a warning (spec 12).
    if git.repo.hasUpstream && git.repo.ahead == 0 && git.repo.behind == 0 {
      let alert = NSAlert()
      alert.messageText = "Rebase commits that are already on \(git.repo.upstream)?"
      alert.informativeText = "Others who have them will need to deal with the change, and pushing will need to replace the remote branch."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Rebase Anyway")
      alert.buttons.first?.keyEquivalent = "\u{1b}"
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    app.sheet = nil
    git.run("Rebase", steps)
  }
}

// MARK: - The rebase planner (spec 12.3)

struct GitPlannerSheet: View {
  let base: String
  let label: String
  @Environment(AppController.self) private var app

  enum Action: String, CaseIterable, Identifiable {
    case keep = "pick", reword, edit, squash, fixup, drop
    var id: String { rawValue }
    var title: String {
      switch self {
      case .keep: return "Keep"
      case .reword: return "Reword"
      case .edit: return "Edit"
      case .squash: return "Squash"
      case .fixup: return "Fix Up"
      case .drop: return "Drop"
      }
    }
  }

  struct Row: Identifiable, Hashable {
    var commit: GitPlanCommit
    var action: Action = .keep
    var pause = false
    var message = ""       // For reword: the new message.
    var groupMessage = ""  // For the first row of a squash group: the joined message.
    var id: String { commit.oid }
  }

  @State private var rows: [Row] = []
  @State private var selection: String?
  @State private var autostash = true
  @State private var loaded = false

  var body: some View {
    let git = app.git
    let commits = git.planCommits(base: base)
    let merges = keepMerges
    let problem = self.problem
    SheetFrame(title: "Plan the Rebase onto \(label)",
               subtitle: merges ? "The range has merge commits: they are kept (--rebase-merges), so commits keep their order and can't be squashed."
                                : "Oldest at the top. Drag rows, or ⌥↑ ⌥↓, to reorder.", width: 720) {
      if commits == nil {
        ProgressView("Reading the commits…").frame(maxWidth: .infinity, minHeight: 120)
      } else if rows.isEmpty {
        Text("No commits to plan.").foregroundStyle(.secondary)
      } else {
        List(selection: $selection) {
          ForEach($rows) { $row in
            rowView($row).tag(row.id)
          }
          .onMove { from, to in if !merges { rows.move(fromOffsets: from, toOffset: to) } }
        }
        .frame(minHeight: 260, maxHeight: 420)
        .explainerAnchor("git.planner")
        HStack {
          Button("Move Up") { move(-1) }.keyboardShortcut(.upArrow, modifiers: .option).disabled(selection == nil || merges)
          Button("Move Down") { move(1) }.keyboardShortcut(.downArrow, modifiers: .option).disabled(selection == nil || merges)
          Spacer()
          if let problem { Text(problem).foregroundStyle(.orange).font(.callout) }
        }
        .controlSize(.small)
      }
      if !git.changes.isEmpty { Toggle("Stash and reapply uncommitted changes", isOn: $autostash) }
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Start") { start() }
        .keyboardShortcut(.defaultAction)
        .disabled(rows.isEmpty || problem != nil)
        .explainerAnchor("git.sheet.ok") { start() }
    }
    .onAppear(perform: load)
    .onChange(of: commits) { load() }
  }

  /// Merges in the range: git builds the list and keeps them; only actions change (spec 12.3).
  private var keepMerges: Bool { rows.contains { $0.commit.parents.count > 1 } }

  private func load() {
    guard !loaded, let commits = app.git.planCommits(base: base) else { return }
    loaded = true
    rows = commits.map { Row(commit: $0) }
    let configured = app.git.config("rebase.autoStash").lowercased()
    autostash = configured.isEmpty || configured == "true"
  }

  /// Rows that join the one above them.
  private func joins(_ index: Int) -> Bool { rows[index].action == .squash || rows[index].action == .fixup }

  /// The squash group a row starts: the indices of the rows that join it.
  private func group(startingAt index: Int) -> [Int] {
    var out: [Int] = []
    var next = index + 1
    while next < rows.count, joins(next) { out.append(next); next += 1 }
    return out
  }

  private var problem: String? {
    guard let first = rows.firstIndex(where: { $0.action != .drop }) else { return rows.isEmpty ? nil : "Every commit is dropped" }
    if joins(first) { return "The first commit kept can't be squashed into one above it" }
    for (index, row) in rows.enumerated() where joins(index) && index > 0 && rows[index - 1].action == .drop {
      return "\(row.commit.subject.prefix(30)) joins a dropped commit"
    }
    return nil
  }

  @ViewBuilder private func rowView(_ row: Binding<Row>) -> some View {
    let index = rows.firstIndex { $0.id == row.wrappedValue.id } ?? 0
    let joined = joins(index)
    let members = group(startingAt: index)
    let isMerge = row.wrappedValue.commit.parents.count > 1
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        if joined { Image(systemName: "arrow.turn.left.up").foregroundStyle(.secondary).padding(.leading, 8) }
        if isMerge {
          Text("Merge, kept").foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
        } else {
        Picker("", selection: row.action) {
          ForEach(keepMerges ? Action.allCases.filter { $0 != .squash && $0 != .fixup } : Action.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .frame(width: 100)
        .explainerAnchor("git.planner.squash[\(index)]") { rows[index].action = .squash }
        }
        Text(row.wrappedValue.commit.oid.prefix(7)).font(.caption.monospaced()).foregroundStyle(.secondary)
        Text(row.wrappedValue.commit.subject).lineLimit(1)
          .strikethrough(row.wrappedValue.action == .drop)
          .foregroundStyle(row.wrappedValue.action == .drop ? .secondary : .primary)
        Spacer()
        Toggle("Pause after", isOn: row.pause).toggleStyle(.checkbox).controlSize(.small)
      }
      if row.wrappedValue.action == .reword {
        messageEditor(row.message, placeholder: row.wrappedValue.commit.message)
      }
      if !joined, members.contains(where: { rows[$0].action == .squash }) {
        Text("The joined commit's message:").font(.caption).foregroundStyle(.secondary)
        messageEditor(row.groupMessage, placeholder: ([row.wrappedValue.commit.message] + members.map { rows[$0].commit.message }).joined(separator: "\n\n"))
      }
    }
    .padding(.vertical, 2)
  }

  private func messageEditor(_ text: Binding<String>, placeholder: String) -> some View {
    TextEditor(text: text)
      .font(app.theme.font("git.composer.text"))
      .frame(height: 70)
      .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
      .onAppear { if text.wrappedValue.isEmpty { text.wrappedValue = placeholder } }
  }

  private func move(_ by: Int) {
    guard let selection, let index = rows.firstIndex(where: { $0.id == selection }) else { return }
    let target = index + by
    guard rows.indices.contains(target) else { return }
    rows.swapAt(index, target)
  }

  private func start() {
    guard problem == nil else { return }
    if keepMerges {
      // Changes to git's own list: "<hash> <action> [break]" for the commits that aren't simply kept.
      var changes: [String] = []
      var messages: [(key: String, text: String)] = []
      for row in rows where row.commit.parents.count <= 1 && (row.action != .keep || row.pause) {
        changes.append(row.commit.oid + " " + row.action.rawValue + (row.pause ? " break" : ""))
        if row.action == .reword { messages.append((row.commit.oid, row.message.isEmpty ? row.commit.message : row.message)) }
      }
      guard !changes.isEmpty else { app.flash("Nothing to change"); return }
      app.sheet = nil
      let git = app.git
      git.runPlan("Rebase Interactively", base: base, lines: changes, messages: messages, autostash: autostash && !git.changes.isEmpty, keepMerges: true)
      return
    }
    var lines: [String] = []
    var messages: [(key: String, text: String)] = []
    for (index, row) in rows.enumerated() {
      lines.append(row.action.rawValue + " " + row.commit.oid)
      if row.action == .reword { messages.append((row.commit.oid, row.message.isEmpty ? row.commit.message : row.message)) }
      if !joins(index) {
        let members = group(startingAt: index)
        // git asks for the joined message at the group's last commit, when any of it is a squash.
        if let last = members.last, members.contains(where: { rows[$0].action == .squash }) {
          let joined = ([row.commit.message] + members.map { rows[$0].commit.message }).joined(separator: "\n\n")
          messages.append((rows[last].commit.oid, row.groupMessage.isEmpty ? joined : row.groupMessage))
        }
      }
      // A pause comes after the row's squash group, so that the group stays one commit.
      if row.pause && (index + 1 >= rows.count || !joins(index + 1)) { lines.append("break") }
    }
    // A pause asked on a row inside a group goes after the group.
    for (index, row) in rows.enumerated() where row.pause && index + 1 < rows.count && joins(index + 1) {
      if let end = (index + 1..<rows.count).first(where: { $0 + 1 >= rows.count || !joins($0 + 1) }),
         let at = lines.firstIndex(where: { $0.hasSuffix(rows[end].commit.oid) }), !lines.indices.contains(at + 1) || lines[at + 1] != "break" {
        lines.insert("break", at: at + 1)
      }
    }
    app.sheet = nil
    let git = app.git
    git.runPlan("Rebase Interactively", base: base, lines: lines, messages: messages, autostash: autostash && !git.changes.isEmpty)
  }
}
