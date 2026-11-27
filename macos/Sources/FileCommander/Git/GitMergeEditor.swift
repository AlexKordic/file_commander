import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// What the merge editor holds for one file while it is open, left, or the app restarts (spec 13.3).
struct GitMergeState: Codable, Equatable {
  /// Block index to the text the result has there; absent blocks are unresolved.
  var choices: [Int: String] = [:]
  /// nil until decided for a file edited by hand: false from the three versions, true from the file's own markers.
  var fromFile: Bool?
  /// Blocks whose text was typed rather than taken.
  var edited: Set<Int> = []
}

extension GitController {
  private var mergeStatesFile: URL {
    URL(fileURLWithPath: engine.profileDirectory).appendingPathComponent("git/merges.json")
  }

  private func mergeKey(_ path: String) -> String { repo.path + "\u{1f}" + path }

  private func loadMergeStates() -> [String: GitMergeState] {
    guard let data = try? Data(contentsOf: mergeStatesFile) else { return [:] }
    return (try? JSONDecoder().decode([String: GitMergeState].self, from: data)) ?? [:]
  }

  func mergeState(_ path: String) -> GitMergeState { loadMergeStates()[mergeKey(path)] ?? GitMergeState() }

  func setMergeState(_ path: String, _ state: GitMergeState?) {
    var all = loadMergeStates()
    all[mergeKey(path)] = state
    try? FileManager.default.createDirectory(at: mergeStatesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(all) { try? data.write(to: mergeStatesFile, options: .atomic) }
  }

  /// A conflicted file left in the merge editor with work in it (its row shows a dot).
  func hasMergeWork(_ path: String) -> Bool { !mergeState(path).choices.isEmpty }

  /// The two sides of a conflict by name (spec 13.2): what you are on or building, and what comes in.
  var sideNames: (ours: String, theirs: String) {
    if mergeTool != nil { return ("local", "remote") }
    let current = repo.branch.isEmpty ? String(repo.headOID.prefix(7)) : repo.branch
    func name(of oid: String) -> String {
      guard !oid.isEmpty else { return "" }
      if let ref = refs.first(where: { $0.kind == .branch && !$0.target.isEmpty && (oid.hasPrefix($0.target) || $0.target.hasPrefix(oid)) }) {
        return ref.name
      }
      if let ref = refs.first(where: { $0.kind != .tag && !$0.target.isEmpty && (oid.hasPrefix($0.target) || $0.target.hasPrefix(oid)) }) {
        return ref.name
      }
      return String(oid.prefix(7))
    }
    switch repo.operation {
    case "merge":
      // "Merge branch 'feature'", "Merge remote-tracking branch 'origin/x'"
      let first = repo.operationMessage.split(separator: "\n").first.map(String.init) ?? ""
      if let open = first.firstIndex(of: "'"), let close = first[first.index(after: open)...].firstIndex(of: "'") {
        return (current, String(first[first.index(after: open)..<close]))
      }
      return (current, name(of: repo.operationIncoming))
    case "rebase":
      let head = repo.operationHead.hasPrefix("refs/heads/") ? String(repo.operationHead.dropFirst(11)) : name(of: repo.operationIncoming)
      return (name(of: repo.operationOnto), head)
    default:
      return (current, name(of: repo.operationIncoming))
    }
  }
}

/// The merge editor (spec 13.3): each conflict with the two sides left and right, read-only, and the result in the
/// middle to take into or type in; everything the sides agree on is already merged. Save and Stage writes the file and
/// marks it resolved.
struct GitMergeEditor: View {
  let path: String
  @Environment(AppController.self) private var app
  @State private var state = GitMergeState()
  @State private var loadedPath = ""
  @State private var current: Int?
  @State private var showBase = false
  @State private var asked = false

  var body: some View {
    let git = app.git
    let conflict = git.conflict(path)
    let blocks = blocks(conflict)
    let conflicts = blocks.indices.filter { blocks[$0].conflict }
    let left = conflicts.filter { state.choices[$0] == nil }
    let sides = git.sideNames
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Button { leave() } label: { Image(systemName: "chevron.backward") }
          .buttonStyle(.borderless)
          .help("Back to the changes; the merge editor keeps its work")
        VStack(alignment: .leading, spacing: 1) {
          Text(path).font(.headline).lineLimit(1).truncationMode(.head)
          Text(conflicts.isEmpty ? " " : left.isEmpty ? "All resolved" : "\(left.count) of \(conflicts.count) left")
            .font(.caption).foregroundStyle(left.isEmpty ? Color.green : Color.secondary).lineLimit(1)
        }
        .layoutPriority(1)
        Spacer(minLength: 4)
        Button { step(-1, conflicts) } label: { Image(systemName: "chevron.up") }
          .keyboardShortcut(.upArrow, modifiers: .option).help("Previous conflict (⌥↑)")
        Button { step(1, conflicts) } label: { Image(systemName: "chevron.down") }
          .keyboardShortcut(.downArrow, modifiers: .option).help("Next conflict (⌥↓)")
        Toggle("Base", isOn: $showBase).toggleStyle(.checkbox).help("The common ancestor's text under the result")
        Button("Cancel") { cancel() }
        Menu {
          Button("Save Without Staging") { save(blocks, stage: false) }
        } label: {
          Text("Save and Stage")
        } primaryAction: {
          save(blocks, stage: true)
        }
        .menuStyle(.borderedButton)
        .fixedSize()
        .keyboardShortcut("s", modifiers: .command)
        .explainerAnchor("git.merge.save") { save(blocks, stage: true) }
      }
      .padding(10)
      // The keyboard's take commands act on the current conflict.
      .background {
        Group {
          Button("") { take(.left, blocks) }.keyboardShortcut(.leftArrow, modifiers: .option)
          Button("") { take(.right, blocks) }.keyboardShortcut(.rightArrow, modifiers: .option)
          Button("") { take(.both, blocks) }.keyboardShortcut(.rightArrow, modifiers: [.option, .shift])
        }
        .opacity(0)
      }
      Divider()
      HStack(spacing: 8) {
        Text("\(sides.ours) (current)").frame(maxWidth: .infinity, alignment: .leading)
        Text("Result").frame(maxWidth: .infinity, alignment: .leading)
        Text("\(sides.theirs) (incoming)").frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      .padding(.horizontal, 12).padding(.vertical, 4)
      Divider()
      if let conflict {
        if conflict.failed {
          ContentUnavailableView("Can't read the conflict", systemImage: "exclamationmark.triangle", description: Text(conflict.error))
        } else if conflict.binary {
          ContentUnavailableView("A binary file", systemImage: "doc", description: Text("Take one side's version from the file's row."))
        } else {
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                  if block.conflict || !block.side.isEmpty {
                    // A conflict, or a change that merged by itself and can be overruled the same way.
                    GitMergeBlockView(block: block, index: index, showBase: showBase, current: current == index, state: $state, sides: sides)
                      .id(index)
                      .onTapGesture { current = index }
                  } else {
                    GitMergeCommonView(text: block.text)
                  }
                }
              }
              .padding(12)
            }
            .onChange(of: current) { if let current { withAnimation { proxy.scrollTo(current, anchor: .center) } } }
          }
          .onAppear { ask(conflict) }
        }
      } else {
        ProgressView("Reading the three versions…").frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .onAppear { load() }
    .onChange(of: path) { load() }
    .onChange(of: state) { app.git.setMergeState(path, state) }
    .explainerAnchor("git.merge")
  }

  private func load() {
    guard loadedPath != path else { return }
    loadedPath = path
    state = app.git.mergeState(path)
    current = nil
    asked = false
  }

  private func blocks(_ conflict: GitConflict?) -> [GitConflictBlock] {
    guard let conflict else { return [] }
    return state.fromFile == true && conflict.edited ? conflict.fileBlocks : conflict.blocks
  }

  /// A file edited by hand since the conflict arose: go on from it, or start over (spec 13.3).
  private func ask(_ conflict: GitConflict) {
    guard conflict.edited, state.fromFile == nil, !asked else { return }
    asked = true
    DispatchQueue.main.async {
      let alert = NSAlert()
      alert.messageText = "\(path) was edited since the conflict arose"
      alert.informativeText = "Go on from the file, with its remaining markers as the conflicts, or start over from the three versions."
      alert.addButton(withTitle: "Continue from the File")
      alert.addButton(withTitle: "Start Over from the Three Versions")
      state.fromFile = alert.runModal() == .alertFirstButtonReturn
      state.choices = [:]
      state.edited = []
    }
  }

  enum Take { case left, right, both }

  private func take(_ what: Take, _ blocks: [GitConflictBlock]) {
    let conflicts = blocks.indices.filter { blocks[$0].conflict }
    guard let index = current ?? conflicts.first(where: { state.choices[$0] == nil }) ?? conflicts.first else { return }
    let block = blocks[index]
    current = index
    switch what {
    case .left: state.choices[index] = block.ours
    case .right: state.choices[index] = block.theirs
    case .both:
      // Again: right then left.
      state.choices[index] = state.choices[index] == block.ours + block.theirs ? block.theirs + block.ours : block.ours + block.theirs
    }
    state.edited.remove(index)
  }

  private func step(_ by: Int, _ conflicts: [Int]) {
    guard !conflicts.isEmpty else { return }
    let unresolved = conflicts.filter { state.choices[$0] == nil }
    let pool = unresolved.isEmpty ? conflicts : unresolved
    guard let at = current else { current = by > 0 ? pool.first : pool.last; return }
    current = by > 0 ? (pool.first { $0 > at } ?? pool.first) : (pool.last { $0 < at } ?? pool.last)
  }

  /// Back to the changes: the editor stays pinned in its tab with its work.
  private func leave() { app.git.detailTab = .selection }

  private func cancel() {
    if !state.choices.isEmpty {
      let alert = NSAlert()
      alert.messageText = "Leave the merge editor without saving?"
      alert.informativeText = "The resolutions made here are thrown away; the file stays as it is."
      alert.addButton(withTitle: "Keep Editing")
      alert.addButton(withTitle: "Throw Away")
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    app.git.setMergeState(path, nil)
    state = GitMergeState()
    app.git.finishMergeTool("cancelled")
    app.git.mergePath = nil
    app.git.detailTab = .selection
  }

  private func save(_ blocks: [GitConflictBlock], stage: Bool) {
    let left = blocks.indices.filter { blocks[$0].conflict && state.choices[$0] == nil }.count
    if left > 0 {
      let alert = NSAlert()
      alert.messageText = left == 1 ? "1 conflict is unresolved" : "\(left) conflicts are unresolved"
      alert.informativeText = "They will be saved with conflict markers."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Save Anyway")
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    let sides = app.git.sideNames
    var text = ""
    for (index, block) in blocks.enumerated() {
      guard block.conflict else { text += state.choices[index] ?? block.text; continue }
      if var choice = state.choices[index] {
        // git.trim_on_merge_save: trailing spaces go from lines that were typed.
        if app.preferences.git.trimOnMergeSave && state.edited.contains(index) {
          choice = choice.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: "[ \t]+$", with: "", options: .regularExpression) }.joined(separator: "\n")
        }
        text += choice
        continue
      }
      text += "<<<<<<< \(sides.ours)\n" + block.ours + "=======\n" + block.theirs + ">>>>>>> \(sides.theirs)\n"
    }
    app.git.setMergeState(path, nil)
    state = GitMergeState()
    app.git.saveResolution(path, text: text, stage: stage && left == 0, resolved: left == 0)
  }
}

/// Text both sides agree on, the same in all three columns; long stretches are shortened in view.
struct GitMergeCommonView: View {
  let text: String
  @Environment(AppController.self) private var app

  var body: some View {
    let shown = GitMergeCommonView.trimmed(text)
    HStack(alignment: .top, spacing: 8) {
      ForEach(0..<3, id: \.self) { _ in
        Text(shown).font(app.theme.font("git.diff.text")).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .lineLimit(nil)
      }
    }
    .textSelection(.enabled)
  }

  static func trimmed(_ text: String) -> String {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    if lines.last == "" { lines.removeLast() }
    guard lines.count > 8 else { return lines.joined(separator: "\n") }
    return (lines.prefix(3) + ["⋯ \(lines.count - 6) lines the same on both sides"] + lines.suffix(3)).joined(separator: "\n")
  }
}

/// One conflict: left and right read-only, the result between them with what to take, aligned by filler.
struct GitMergeBlockView: View {
  let block: GitConflictBlock
  let index: Int
  let showBase: Bool
  let current: Bool
  @Binding var state: GitMergeState
  let sides: (ours: String, theirs: String)
  @Environment(AppController.self) private var app

  var body: some View {
    let font = app.theme.nsFont("git.diff.text")
    let lineHeight = ceil(font.ascender - font.descender + font.leading) + 1
    // A change that merged by itself starts as git merged it.
    let merged = !block.conflict
    let choice = state.choices[index] ?? (merged ? block.text : nil)
    let lines = max(GitMergeBlockView.count(block.ours), GitMergeBlockView.count(block.theirs), GitMergeBlockView.count(choice ?? ""), 1)
    let height = CGFloat(lines) * lineHeight + 12
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .top, spacing: 8) {
        side(block.ours, tint: app.theme.color("git.diff.removed.line"), height: height, help: "\(sides.ours)'s version (ours)")
        result(choice, height: height)
        side(block.theirs, tint: app.theme.color("git.diff.added.line"), height: height, help: "\(sides.theirs)'s version (theirs)")
      }
      if showBase {
        HStack(alignment: .top, spacing: 8) {
          Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
          VStack(alignment: .leading, spacing: 2) {
            Text("Base").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            side(block.base, tint: Color.secondary.opacity(0.12), height: CGFloat(max(GitMergeBlockView.count(block.base), 1)) * lineHeight + 12, help: "The common ancestor")
          }
          Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
        }
      }
      HStack(spacing: 6) {
        Button("Take Left") { set(block.ours) }.help("⌥←")
        Button("Take Both") { set(choice == block.ours + block.theirs ? block.theirs + block.ours : block.ours + block.theirs) }.help("⌥⇧→; again for right then left")
        Button("Take Neither") { set("") }
        Button("Take Right") { set(block.theirs) }.help("⌥→")
          .explainerAnchor("git.merge.take_theirs[\(index)]") { set(block.theirs) }
        if merged {
          if state.choices[index] != nil { Button("As Merged") { state.choices[index] = nil; state.edited.remove(index) } }
        } else if choice != nil {
          Button("Unresolve") { state.choices[index] = nil; state.edited.remove(index) }
        }
        Spacer()
        if state.edited.contains(index) { Label("Edited by hand", systemImage: "pencil").font(.caption).foregroundStyle(.secondary) }
        if merged {
          Text(block.side == "both" ? "Both sides made this change" : "Merged from \(block.side == "ours" ? sides.ours : sides.theirs)")
            .font(.caption).foregroundStyle(.secondary)
        } else {
          Text(choice == nil ? "Unresolved" : "Resolved").font(.caption).foregroundStyle(choice == nil ? Color.orange : Color.green)
        }
      }
      .controlSize(.small)
    }
    .padding(8)
    .background(RoundedRectangle(cornerRadius: 6).fill(merged ? mergedTint.opacity(0.35) : Color.accentColor.opacity(current ? 0.06 : 0)))
    .overlay(RoundedRectangle(cornerRadius: 6).stroke(merged ? Color.secondary.opacity(0.35) : choice == nil ? Color.orange : Color.green.opacity(0.6),
                                                       lineWidth: current ? 2 : 1))
  }

  private func set(_ text: String) {
    state.choices[index] = text
    state.edited.remove(index)
  }

  /// A merged-by-itself change is tinted lightly in the color of the side it came from (spec 13.3).
  private var mergedTint: Color {
    block.side == "ours" ? app.theme.color("git.diff.removed.line") : block.side == "theirs" ? app.theme.color("git.diff.added.line") : Color.secondary.opacity(0.15)
  }

  static func count(_ text: String) -> Int {
    guard !text.isEmpty else { return 0 }
    return text.split(separator: "\n", omittingEmptySubsequences: false).count - (text.hasSuffix("\n") ? 1 : 0)
  }

  private func side(_ text: String, tint: Color, height: CGFloat, help: String) -> some View {
    Text(text.isEmpty ? " " : String(text.dropLast(text.hasSuffix("\n") ? 1 : 0)))
      .font(app.theme.font("git.diff.text"))
      .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
      .padding(.horizontal, 6)
      .background(tint, in: RoundedRectangle(cornerRadius: 4))
      .textSelection(.enabled)
      .help(help)
  }

  @ViewBuilder private func result(_ choice: String?, height: CGFloat) -> some View {
    if let choice {
      TextEditor(text: Binding(get: { choice }, set: { state.choices[index] = $0; state.edited.insert(index) }))
        .font(app.theme.font("git.diff.text"))
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: max(height, 400))
        .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
    } else {
      Text("▸ unresolved ◂")
        .font(app.theme.font("git.diff.text"))
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, minHeight: height)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
    }
  }
}
