import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// One entry of `git ls-tree -l -z`: a file or a folder as of a commit.
struct GitTreeEntry: Identifiable, Hashable {
  var path = "", type = "", size: Int64 = -1
  var id: String { path }
  var isFolder: Bool { type == "tree" }
  var name: String { (path as NSString).lastPathComponent }

  static func parse(_ text: String) -> [GitTreeEntry] {
    text.split(separator: "\0").compactMap { record in
      guard let tab = record.firstIndex(of: "\t") else { return nil }
      let fields = record[..<tab].split(separator: " ", omittingEmptySubsequences: true)
      guard fields.count >= 4 else { return nil }
      return GitTreeEntry(path: String(record[record.index(after: tab)...]), type: String(fields[1]), size: Int64(fields[3]) ?? -1)
    }
    .sorted { a, b in a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending }
  }
}

/// The tree at a commit (spec 15.3).
extension GitController {
  func treeEntries(_ oid: String, folder: String) -> [GitTreeEntry]? {
    let args = folder.isEmpty ? ["ls-tree", "-l", "-z", oid] : ["ls-tree", "-l", "-z", oid, "--", folder + "/"]
    return preview(args).map { GitTreeEntry.parse($0.out) }
  }

  func allTreeFiles(_ oid: String) -> [GitTreeEntry]? {
    preview(["ls-tree", "-r", "-l", "-z", oid]).map { GitTreeEntry.parse($0.out) }
  }

  func showAllFiles(_ oid: String, _ on: Bool) {
    if on { allFilesCommits.insert(oid) } else { allFilesCommits.remove(oid) }
  }

  /// Save a Copy…: a file, or a folder with everything below it.
  func saveCopy(oid: String, entry: GitTreeEntry) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = entry.name
    panel.message = "Save \(entry.path) as of \(oid.prefix(7))"
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    track(engine.gitSaveVersion(activeTab, rev: oid, path: entry.path, destination: url.path), "Saving a copy…")
  }

  /// Open This Version: a copy in a temporary folder, opened in the Editor.
  func openVersion(oid: String, path: String) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("File Commander versions/\(oid.prefix(9))", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent((path as NSString).lastPathComponent)
    let id = engine.gitSaveVersion(activeTab, rev: oid, path: path, destination: file.path)
    guard id != 0 else { return }
    followUps[id] = { [weak self] result in
      guard let self, let app = self.app, result.ok else { return }
      if let error = app.engine.openFileInEditor(file.path, side: app.engine.focusedSide) { app.engine.reportError(error) }
    }
    track(id, "Opening \(path) as of \(oid.prefix(7))…")
  }

  func restoreVersion(oid: String, entry: GitTreeEntry) {
    let alert = NSAlert()
    alert.messageText = "Restore \(entry.path) as of \(oid.prefix(7))?"
    alert.informativeText = "The working tree's \(entry.isFolder ? "files there are" : "file is") replaced. A copy is kept, so Undo can bring \(entry.isFolder ? "them" : "it") back."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Restore")
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    track(engine.gitRestoreVersion(activeTab, rev: oid, path: entry.path), "Restoring…")
  }

  /// The file as of the commit against the working tree.
  func compareQuery(oid: String, path: String) -> GitDiffQuery {
    var q = GitDiffQuery()
    q.kind = .compare
    q.base = oid
    q.commit = ""
    q.path = path
    return q
  }
}

/// All Files on a commit page: the whole tree, folders one level at a time, with the commit's changes marked.
struct GitTreeView: View {
  let commit: GitCommit
  @Environment(AppController.self) private var app
  @State private var filter = ""
  @FocusState private var filterFocused: Bool

  var body: some View {
    let git = app.git
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
        TextField("Find File… (names, any letters in order)", text: $filter).textFieldStyle(.plain).focused($filterFocused)
          .explainerAnchor("git.tree.find") { filterFocused = true }
        if !filter.isEmpty { Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary) }
      }
      .padding(.horizontal, 22).padding(.vertical, 5)
      Divider()
      if filter.isEmpty {
        folder("", depth: 0)
      } else if let all = git.allTreeFiles(commit.oid) {
        let matches = all.filter { GitTreeView.fuzzy($0.path, filter) }.prefix(300)
        if matches.isEmpty { Text("No file matches").foregroundStyle(.secondary).padding(.horizontal, 22).padding(.vertical, 6) }
        ForEach(Array(matches)) { entry in GitTreeRow(commit: commit, entry: entry, depth: 0, showPath: true) }
      } else {
        ProgressView().controlSize(.small).padding(.horizontal, 22).padding(.vertical, 6)
      }
    }
    .explainerAnchor("git.tree")
  }

  @ViewBuilder private func folder(_ path: String, depth: Int) -> some View {
    if let entries = app.git.treeEntries(commit.oid, folder: path) {
      ForEach(entries) { entry in
        GitTreeRow(commit: commit, entry: entry, depth: depth, showPath: false)
        if entry.isFolder && app.git.isUnfolded("tree:\(commit.oid):\(entry.path)") {
          AnyView(folder(entry.path, depth: depth + 1))
        }
      }
    } else {
      ProgressView().controlSize(.small).padding(.leading, CGFloat(22 + depth * 16)).padding(.vertical, 4)
    }
  }

  /// Every letter of the query, in order, in the path (case ignored).
  static func fuzzy(_ path: String, _ query: String) -> Bool {
    var rest = Substring(query.lowercased())
    for c in path.lowercased() where c == rest.first {
      rest = rest.dropFirst()
      if rest.isEmpty { return true }
    }
    return rest.isEmpty
  }
}

/// A file or folder of the tree: unfolds to its contents (or to its comparison with the working tree).
struct GitTreeRow: View {
  let commit: GitCommit
  let entry: GitTreeEntry
  let depth: Int
  let showPath: Bool
  @Environment(AppController.self) private var app

  var key: String { "tree:\(commit.oid):\(entry.path)" }

  var body: some View {
    let git = app.git
    let unfolded = git.isUnfolded(key)
    let comparing = git.isUnfolded("compare:" + key)
    let status = commit.files.first { $0.path == entry.path }?.status
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: unfolded ? "chevron.down" : "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary).frame(width: 10)
        Image(systemName: entry.isFolder ? "folder" : "doc").foregroundStyle(entry.isFolder ? Color.accentColor : Color.secondary)
        Text(showPath ? entry.path : entry.name).lineLimit(1).truncationMode(.middle)
        if let status {
          Text(status).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(GitFileRow<EmptyView>.statusColor(status, theme: app.theme))
        }
        Spacer()
        if !entry.isFolder && entry.size >= 0 {
          Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
      }
      .padding(.leading, CGFloat(22 + depth * 16)).padding(.trailing, 12).padding(.vertical, 3)
      .contentShape(Rectangle())
      .onTapGesture { git.setUnfolded(key, !unfolded) }
      .contextMenu { menu(comparing: comparing) }
      .explainerAnchor("git.tree.row[path=\(entry.path)]") { git.setUnfolded(key, !unfolded) }
      if unfolded && !entry.isFolder {
        if comparing {
          GitInlineDiff(query: git.compareQuery(oid: commit.oid, path: entry.path), path: entry.path, workingTree: true, focusKey: "compare:" + key)
        } else {
          GitTreeFileContents(oid: commit.oid, path: entry.path, size: entry.size)
        }
      }
    }
  }

  @ViewBuilder private func menu(comparing: Bool) -> some View {
    let git = app.git
    if entry.isFolder {
      Button("Save a Copy…") { git.saveCopy(oid: commit.oid, entry: entry) }
      Button("Restore This Version to the Working Tree…") { git.restoreVersion(oid: commit.oid, entry: entry) }
      Button("Folder History") { git.folderHistory(entry.path) }
    } else {
      Button("Open This Version") { git.openVersion(oid: commit.oid, path: entry.path) }
      Button("Save a Copy…") { git.saveCopy(oid: commit.oid, entry: entry) }
      Button(comparing ? "Show This Version" : "Compare with Working Tree") {
        git.setUnfolded("compare:" + key, !comparing)
        git.setUnfolded(key, true)
      }
      Button("Restore This Version to the Working Tree…") { git.restoreVersion(oid: commit.oid, entry: entry) }
      Divider()
      Button("File History") { git.fileHistory(entry.path) }
      Button("Blame") { git.openBlame(entry.path, rev: commit.oid) }
    }
    Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.path, forType: .string) }
  }
}

/// A file's text as of the commit, read-only; binary files say so.
struct GitTreeFileContents: View {
  let oid: String
  let path: String
  let size: Int64
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    Group {
      if size > 4 * 1024 * 1024 {
        Text("A large file (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))): Open This Version or Save a Copy to read it.")
          .foregroundStyle(.secondary)
      } else if let read = git.preview(["cat-file", "blob", oid + ":" + path]) {
        if read.out.contains("\0") || (read.out.isEmpty && size > 0) {
          Text("A binary file (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))).").foregroundStyle(.secondary)
        } else {
          var lines = read.out.split(separator: "\n", omittingEmptySubsequences: false)
          let _ = { if lines.last == "" { lines.removeLast() } }()
          let shown = lines.prefix(3000)
          ScrollView(.horizontal) {
            Text(shown.enumerated().map { String(format: "%5d  ", $0.offset + 1) + $0.element }.joined(separator: "\n")
                 + (lines.count > shown.count ? "\n⋯ \(lines.count - shown.count) more lines" : ""))
              .font(app.theme.font("git.diff.text"))
              .textSelection(.enabled)
              .fixedSize()
              .padding(.vertical, 4)
          }
        }
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.leading, 40).padding(.trailing, 12)
    .background(Color(nsColor: .textBackgroundColor))
  }
}

extension GitController {
  /// Auto uses side by side when the detail area has room for git.side_by_side_min_columns characters.
  var autoSideBySide: Bool {
    guard let app else { return false }
    let font = app.theme.nsFont("git.diff.text")
    let width = ("0" as NSString).size(withAttributes: [.font: font]).width
    return detailWidth >= CGFloat(app.preferences.git.sideBySideMinColumns) * width
  }

  /// Whether long diff lines wrap (spec 8.3): Automatic wraps unified diffs and scrolls side-by-side ones sideways.
  func wraps(sideBySide: Bool) -> Bool {
    switch app?.preferences.git.wrap ?? .auto {
    case .on: return true
    case .off: return false
    case .auto: return !sideBySide
    }
  }

  /// Whether this diff is shown side by side (spec 8.1): files with one side only are always one column.
  func sideBySide(_ diff: GitDiff) -> Bool {
    guard let app, !diff.newFile, !diff.deleted else { return false }
    switch app.preferences.git.diffStyle {
    case .unified: return false
    case .sideBySide: return true
    case .auto: return autoSideBySide
    }
  }
}
