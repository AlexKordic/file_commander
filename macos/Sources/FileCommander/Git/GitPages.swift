import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// The detail area (spec 3.2): the page of what is selected in the History list.
struct GitDetailPane: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    VStack(spacing: 0) {
      // Pinned pages (the merge editor, blame) keep their tabs while other selections show their pages.
      if git.mergePath != nil || git.blameTarget != nil || git.stagedEditPath != nil || !git.pins.isEmpty { GitDetailTabs() }
      if case .pin(let id) = git.detailTab, let pin = git.pins.first(where: { $0.id == id }) {
        GitPinPage(pin: pin)
      } else if git.detailTab == .staged, let path = git.stagedEditPath {
        GitStagedEditor(path: path)
      } else if git.detailTab == .merge, let path = git.mergePath {
        GitMergeEditor(path: path)
      } else if git.detailTab == .blame, git.blameTarget != nil {
        GitBlameView()
      } else {
        switch git.selection {
        case .workingTree:
          GitChangesPage()
      case .commit(let oid):
        GitCommitPage(oid: oid)
        case .commits(let oids):
          GitCommitsPage(oids: oids)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .textBackgroundColor))
    .background(GeometryReader { g in Color.clear.onAppear { git.detailWidth = g.size.width }.onChange(of: g.size.width) { git.detailWidth = g.size.width } })
    .explainerAnchor("git.detail")
  }
}

// MARK: - Changes

/// The working tree (spec 7): the commit message and button come first (M2), then the groups of files.
struct GitChangesPage: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let groups: [(GitChange.Group, String)] = [
      (.conflicts, "Conflicts"), (.workingDirectory, "Working Directory"), (.untracked, "Untracked Files"), (.staged, "Staged Files"),
    ]
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
        GitComposer()
        ForEach(groups, id: \.0) { group, title in
          let files = git.changes.filter { $0.group == group }
          if group != .conflicts || !files.isEmpty {
            GitGroupHeader(title: title, count: files.count, key: "changes:\(group.rawValue)", group: group)
            if !git.isGroupFolded("changes:\(group.rawValue)") {
              ForEach(files) { change in
                GitChangeSection(change: change)
              }
            }
          }
        }
        Color.clear.frame(height: 40)
      }
    }
    .explainerAnchor("git.changes")
  }
}

/// A group of the Changes page: its title, count and buttons.
struct GitGroupHeader: View {
  let title: String
  let count: Int
  let key: String
  let group: GitChange.Group?
  @Environment(AppController.self) private var app

  var body: some View {
    let folded = app.git.isGroupFolded(key)
    HStack(spacing: 6) {
      Image(systemName: folded ? "chevron.right" : "chevron.down").font(.caption.weight(.semibold)).frame(width: 12)
      Text(title).font(app.theme.font("git.section.header")).foregroundStyle(app.theme.color("git.section.header"))
      if count >= 0 {
        Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          .padding(.horizontal, 6).padding(.vertical, 1)
          .background(Color.secondary.opacity(0.12), in: Capsule())
      }
      Spacer()
      if let group { GitGroupButtons(group: group, count: count) }
    }
    .padding(.horizontal, 12).padding(.vertical, 7)
    .opacity(count == 0 ? 0.55 : 1)
    .contentShape(Rectangle())
    .onTapGesture { app.git.setGroupFolded(key, !folded) }
    .contextMenu {
      // The staged or the unstaged changes as a patch (spec 16.4).
      if group == .staged || group == .workingDirectory {
        let source: GitController.PatchSource = group == .staged ? .staged : .unstaged
        Button("Create Patch…") { app.git.createPatch(source) }
        Button("Copy as Patch") { app.git.copyPatch(source) }
      }
    }
    .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
    .overlay(alignment: .bottom) { Divider() }
    .explainerAnchor("git.group[name=\(title)]") { app.git.setGroupFolded(key, !folded) }
  }
}

extension GitChange {
  /// Its row's key on the Changes page, for folding and the keyboard: "changes:<group>:<path>".
  var rowKey: String { "changes:\(group.rawValue):\(path)" }
}

/// One file of the Changes page: its row, pinned while its diff scrolls under it, and the diff when unfolded.
struct GitChangeSection: View {
  let change: GitChange
  @Environment(AppController.self) private var app

  var key: String { change.rowKey }

  var body: some View {
    let unfolded = app.git.isUnfolded(key)
    Section {
      if unfolded {
        GitInlineDiff(query: app.git.changeQuery(change), path: change.path, workingTree: true, focusKey: key)
      }
    } header: {
      GitFileRow(status: change.status, path: change.path, origPath: change.origPath, added: change.added, removed: change.removed,
                 binary: change.binary, marks: GitChangeSection.marks(change) + (app.git.lfsFiles.contains(change.path) ? ["LFS"] : [])
                   + (app.git.unimportantOnly(app.git.changeQuery(change)) ? ["unimportant changes only"] : []),
                 unfolded: unfolded, key: key) {
        GitChangeButtons(change: change)
      }
    }
  }

  static func marks(_ change: GitChange) -> [String] {
    var marks: [String] = []
    if !change.conflict.isEmpty { marks.append(change.conflict) }
    if change.submodule { marks.append("submodule") }
    if change.modeChanged { marks.append("mode changed") }
    if change.intentToAdd { marks.append("new, not yet added") }
    if change.folder { marks.append("folder") }
    return marks
  }
}

/// A file row: triangle, status letter, path with the folder dimmed, line counts, marks and its buttons.
struct GitFileRow<Buttons: View>: View {
  let status: String
  let path: String
  let origPath: String
  let added: Int64
  let removed: Int64
  let binary: Bool
  let marks: [String]
  let unfolded: Bool
  let key: String
  /// Blame as of this commit ("" for the working tree).
  var blameRev = ""
  /// More context-menu items: a title and what it does.
  var menu: [(String, () -> Void)] = []
  @ViewBuilder var buttons: Buttons
  @Environment(AppController.self) private var app
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: unfolded ? "chevron.down" : "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary).frame(width: 10)
      Text(status == "?" ? "?" : status)
        .font(.system(size: 11, weight: .bold, design: .monospaced))
        .foregroundStyle(GitFileRow.statusColor(status, theme: app.theme))
        .frame(width: 14)
      pathText
      ForEach(marks, id: \.self) { mark in
        Text(mark).font(.caption2).foregroundStyle(.secondary)
          .padding(.horizontal, 5).padding(.vertical, 1)
          .background(Color.secondary.opacity(0.12), in: Capsule())
      }
      Spacer(minLength: 8)
      if binary {
        Text("binary").font(.caption).foregroundStyle(.secondary)
      } else if added + removed > 0 {
        HStack(spacing: 4) {
          if added > 0 { Text("+\(added)").foregroundStyle(app.theme.color("git.status.added")) }
          if removed > 0 { Text("−\(removed)").foregroundStyle(app.theme.color("git.status.deleted")) }
        }
        .font(.caption.monospacedDigit())
      }
      buttons.opacity(hovering ? 1 : 0.75)
    }
    .padding(.leading, 22).padding(.trailing, 12).padding(.vertical, 5)
    .background(app.git.pageCursor == key ? Color.accentColor.opacity(0.14) : Color(nsColor: .textBackgroundColor))
    .overlay(alignment: .bottom) { if unfolded { Divider() } }
    .contentShape(Rectangle())
    .onTapGesture(count: 2) {
      app.git.pageCursor = key
      app.git.setUnfolded(key, !unfolded)
    }
    .onTapGesture {
      // A click on the row puts the keyboard on it; the triangle folds and unfolds.
      app.git.pageCursor = key
      app.mainWindow?.makeFirstResponder(nil)
    }
    .overlay(alignment: .leading) {
      Color.clear.frame(width: 34).contentShape(Rectangle()).onTapGesture { app.git.setUnfolded(key, !unfolded) }
    }
    .onHover { hovering = $0 }
    .help(origPath.isEmpty ? path : "\(origPath) → \(path)")
    .contextMenu {
      Button(unfolded ? "Fold" : "Unfold") { app.git.setUnfolded(key, !unfolded) }
      Button("Open in Editor") { app.git.openInEditor(path: path, line: 0) }
      Button("Show in Files") { app.git.showInFiles(app.git.repo.path + "/" + path) }
      Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string) }
      Divider()
      Button("Pin") { app.git.pageCursor = key; app.git.pinCursorFile() }
      Button("File History") { app.git.fileHistory(path) }
      Button("Blame") { app.git.openBlame(path, rev: blameRev) }
      if app.git.usesLFS || app.git.hasLFSProgram == true {
        Divider()
        if app.git.lfsFiles.contains(path) {
          Button("Lock") { app.git.lfsLock(path, unlock: false) }
          Button("Unlock") { app.git.lfsLock(path, unlock: true) }
          Button("Force Unlock…") { app.git.lfsLock(path, unlock: true, force: true) }
        } else {
          Button("Track with LFS…") { app.sheet = .git(.lfsTrack(path)) }
        }
      }
      let folder = (path as NSString).deletingLastPathComponent
      if !folder.isEmpty { Button("Folder History") { app.git.folderHistory(folder) } }
      if !menu.isEmpty {
        Divider()
        ForEach(menu.indices, id: \.self) { index in Button(menu[index].0) { menu[index].1() } }
      }
      let context: GitCommandContext = { var c = GitCommandContext(); c.path = path; c.commit = blameRev; return c }()
      let custom = app.git.customCommands(where: blameRev.isEmpty ? "changes" : "file", context) + (blameRev.isEmpty ? app.git.customCommands(where: "file", context) : [])
      if !custom.isEmpty {
        Divider()
        ForEach(custom) { command in Button(command.title) { app.git.runCustom(command, context) } }
      }
    }
    .explainerAnchor("git.file[path=\(path)]") { app.git.setUnfolded(key, !unfolded) }
    .explainerAnchor("git.file.blame[path=\(path)]") { app.git.openBlame(path, rev: blameRev) }
  }

  private var pathText: some View {
    let shown = path.hasSuffix("/") ? String(path.dropLast()) : path
    let folder = (shown as NSString).deletingLastPathComponent
    let name = (shown as NSString).lastPathComponent + (path.hasSuffix("/") ? "/" : "")
    return HStack(spacing: 0) {
      if !origPath.isEmpty && origPath != path {
        Text(origPath + " → ").foregroundStyle(.secondary)
      }
      if !folder.isEmpty { Text(folder + "/").foregroundStyle(.secondary) }
      Text(name)
    }
    .lineLimit(1)
    .truncationMode(.head)
  }

  static func statusColor(_ status: String, theme: ThemeStore) -> Color {
    switch status {
    case "A": return theme.color("git.status.added")
    case "D": return theme.color("git.status.deleted")
    case "R", "C": return theme.color("git.status.renamed")
    case "?": return theme.color("git.status.untracked")
    case "U": return theme.color("git.status.conflicted")
    default: return theme.color("git.status.modified")
    }
  }
}

/// A diff under its file row: the document when it has arrived, else a line saying why not.
struct GitInlineDiff: View {
  let query: GitDiffQuery
  let path: String
  let workingTree: Bool
  var focusKey: String?
  @Environment(AppController.self) private var app
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let git = app.git
    let palette = git.syntaxPalette(dark: colorScheme == .dark)
    Group {
      if git.submodules.contains(where: { $0.path == path }) {
        // A submodule's change is the commits between the recorded and the present one (spec 16.1).
        GitSubmoduleChange(query: query, path: path)
      } else if let diff = git.diff(query) {
        if diff.failed {
          note(diff.error.isEmpty ? "The diff can't be read" : diff.error, systemImage: "exclamationmark.triangle")
        } else if diff.tooLarge {
          HStack {
            note("A large change: +\(diff.added) −\(diff.removed). It is not shown until you ask.", systemImage: "doc.text.magnifyingglass")
            Button("Show Anyway") {
              var forced = query
              forced.force = true
              _ = git.diff(forced)
              git.forced.insert(query)
            }
          }
        } else if diff.binary {
          // Pictures compared as pictures; other binary files as a card per side (spec 8.5).
          GitBinaryDiff(query: query, path: path, oldPath: query.oldPath)
        } else if diff.lines.isEmpty {
          note(diff.note.isEmpty ? "No changes to show" : diff.note, systemImage: "equal")
        } else {
          VStack(alignment: .leading, spacing: 0) {
            if !diff.note.isEmpty { note(diff.note, systemImage: "info.circle") }
            if git.sideBySide(diff) {
              // Side by side: reading, not staging lines (spec 8.1).
              GitSideBySideLines(diff: diff, query: query, theme: app.theme, palette: palette, hiding: app.preferences.git.ignoreUnimportant, wraps: git.wraps(sideBySide: true),
                                 onOpenInEditor: { line in git.openInEditor(path: path, line: line.newLine > 0 ? line.newLine : line.oldLine) })
            } else {
            GitDiffLines(diff: diff, theme: app.theme, palette: palette, hiding: app.preferences.git.ignoreUnimportant, wraps: git.wraps(sideBySide: false), query: query, controller: git, focusKey: focusKey,
                         onCursor: { line in git.cursor = (path, line) },
                         onOpenInEditor: { line in git.openInEditor(path: path, line: line.newLine > 0 ? line.newLine : line.oldLine) })
            }
          }
        }
      } else {
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          Text("Reading the diff…").foregroundStyle(.secondary)
        }
        .padding(.horizontal, 44).padding(.vertical, 8)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func note(_ text: String, systemImage: String) -> some View {
    Label(text, systemImage: systemImage)
      .font(.callout)
      .foregroundStyle(.secondary)
      .padding(.horizontal, 44).padding(.vertical, 6)
  }
}

// MARK: - A commit

/// A commit's page (spec 6): header, message, then its files that unfold to their diffs.
struct GitCommitPage: View {
  let oid: String
  @Environment(AppController.self) private var app
  @State private var againstParent = 0

  var body: some View {
    let git = app.git
    if let commit = git.commit(oid, againstParent: againstParent) {
      if commit.failed {
        ContentUnavailableView("Can't read the commit", systemImage: "exclamationmark.triangle", description: Text(commit.error))
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            GitCommitHeader(commit: commit, againstParent: $againstParent)
            // A search with path:, file:, text: or regex: shows only the files that matched (spec 14.2).
            let matched = git.searchPaths(commit.oid)
            let files = matched.map { paths in commit.files.filter { paths.contains($0.path) || (!$0.origPath.isEmpty && paths.contains($0.origPath)) } } ?? commit.files
            let tree = git.allFilesCommits.contains(commit.oid)
            HStack {
              GitGroupHeader(title: tree ? "All Files" : "Files", count: tree ? -1 : files.count, key: "commit:files", group: nil)
              Picker("", selection: Binding(get: { tree }, set: { git.showAllFiles(commit.oid, $0) })) {
                Text("Changed").tag(false)
                Text("All Files").tag(true)
              }
              .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
              .padding(.trailing, 12)
              .explainerAnchor("git.commit.all_files") { git.showAllFiles(commit.oid, !tree) }
            }
            if tree {
              GitTreeView(commit: commit)
            } else {
            if matched != nil {
              HStack {
                Text("\(files.count) of \(commit.files.count) files matched the search").font(.caption).foregroundStyle(.secondary)
                Button("Show All Files") { git.showAllFiles.insert(commit.oid) }.buttonStyle(.link).font(.caption)
                  .explainerAnchor("git.commit.show_all") { git.showAllFiles.insert(commit.oid) }
              }
              .padding(.horizontal, 22).padding(.vertical, 4)
            }
            if !git.isGroupFolded("commit:files") {
              ForEach(files) { file in
                GitCommitFileSection(commit: commit, file: file)
              }
            }
            }
            Color.clear.frame(height: 40)
          }
        }
        .id(oid)
        .onAppear {
          git.unfoldSmallCommit(commit)
          // File history: the file is unfolded on every commit's page.
          if let paths = git.searchPaths(commit.oid), paths.count <= 3 {
            for file in commit.files where paths.contains(file.path) || paths.contains(file.origPath) { git.setUnfolded("commit:\(commit.oid):\(file.path)", true) }
          }
        }
        .explainerAnchor("git.commit")
      }
    } else {
      ProgressView("Reading the commit…").frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

struct GitCommitFileSection: View {
  let commit: GitCommit
  let file: GitFileChange
  @Environment(AppController.self) private var app

  var key: String { "commit:\(commit.oid):\(file.path)" }

  var body: some View {
    let unfolded = app.git.isUnfolded(key)
    Section {
      if unfolded {
        GitInlineDiff(query: app.git.commitQuery(commit, file), path: file.path, workingTree: false, focusKey: key)
      }
    } header: {
      var marks: [String] = []
      let _ = {
        if file.submodule { marks.append("submodule") }
        if file.modeChanged { marks.append("mode changed") }
        if file.score > 0 && file.score < 100 && (file.status == "R" || file.status == "C") { marks.append("\(file.score)% similar") }
        if app.git.lfsFiles.contains(file.path) { marks.append("LFS") }
        if app.git.unimportantOnly(app.git.commitQuery(commit, file)) { marks.append("unimportant changes only") }
      }()
      let query = app.git.commitQuery(commit, file)
      let git = app.git
      GitFileRow(status: file.status, path: file.path, origPath: file.origPath, added: file.added, removed: file.removed,
                 binary: file.binary, marks: marks, unfolded: unfolded, key: key,
                 blameRev: commit.oid,
                 menu: [("Revert This File's Change", { git.applyFileChange(query, revert: true) }),
                        ("Cherry-pick This File's Change", { git.applyFileChange(query, revert: false) }),
                        ("Create Patch…", { git.createPatch(.commitFile(commit.oid, file.path)) }),
                        ("Copy as Patch", { git.copyPatch(.commitFile(commit.oid, file.path)) })]) { EmptyView() }
    }
  }
}

struct GitCommitHeader: View {
  let commit: GitCommit
  @Binding var againstParent: Int
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    VStack(alignment: .leading, spacing: 10) {
      Text(git.linkified(commit.subject)).font(.title3.weight(.semibold)).textSelection(.enabled)
        .explainerAnchor("git.commit.subject")
      if !commit.body.isEmpty {
        Text(git.linkified(commit.body)).font(app.theme.font("git.diff.text")).textSelection(.enabled).foregroundStyle(.primary.opacity(0.85))
      }
      Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
        GridRow {
          Text("Commit").foregroundStyle(.secondary)
          HStack(spacing: 6) {
            Text(String(commit.oid.prefix(12))).font(.callout.monospaced())
            Button {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(commit.oid, forType: .string)
              app.flash("Copied \(commit.oid.prefix(7))")
            } label: { Image(systemName: "doc.on.doc") }
            .buttonStyle(.borderless).help("Copy the full hash")
          }
        }
        GridRow {
          Text("Author").foregroundStyle(.secondary)
          HStack(spacing: 6) {
            GitInitials(name: commit.author)
            Text("\(commit.author) <\(commit.authorEmail)>").textSelection(.enabled)
            Text(GitFormat.date(commit.authorTime, format: app.preferences.git.timeFormat)).foregroundStyle(.secondary)
              .help(GitFormat.full(commit.authorTime))
          }
        }
        if commit.committer != commit.author || commit.commitTime != commit.authorTime {
          GridRow {
            Text("Committer").foregroundStyle(.secondary)
            HStack(spacing: 6) {
              Text("\(commit.committer) <\(commit.committerEmail)>").textSelection(.enabled)
              Text(GitFormat.date(commit.commitTime, format: app.preferences.git.timeFormat)).foregroundStyle(.secondary)
                .help(GitFormat.full(commit.commitTime))
            }
          }
        }
        if !commit.parents.isEmpty {
          GridRow {
            Text(commit.parents.count > 1 ? "Parents" : "Parent").foregroundStyle(.secondary)
            HStack(spacing: 8) {
              ForEach(Array(commit.parents.enumerated()), id: \.offset) { index, parent in
                Button(String(parent.prefix(7))) { git.select(.commit(parent)) }
                  .buttonStyle(.link).font(.callout.monospaced())
                  .help(index == 0 ? "First parent" : "Parent \(index + 1)")
              }
            }
          }
        }
        if commit.signature != "none" {
          GridRow {
            Text("Signature").foregroundStyle(.secondary)
            Label(GitCommitHeader.signatureText(commit), systemImage: commit.signature == "good" ? "checkmark.seal" : "exclamationmark.triangle")
              .foregroundStyle(commit.signature == "good" ? app.theme.color("git.signature.good")
                               : commit.signature == "bad" ? app.theme.color("git.signature.bad") : app.theme.color("git.signature.unknown"))
          }
        }
        GridRow {
          Text("Changes").foregroundStyle(.secondary)
          let added = commit.files.reduce(Int64(0)) { $0 + $1.added }, removed = commit.files.reduce(Int64(0)) { $0 + $1.removed }
          Text("\(commit.files.count) files, +\(added) −\(removed)").font(.callout.monospacedDigit())
        }
      }
      .font(.callout)
      if commit.parents.count > 1 {
        Picker("Compare with", selection: $againstParent) {
          ForEach(0..<commit.parents.count, id: \.self) { index in
            Text(index == 0 ? "First Parent" : "Parent \(index + 1)").tag(index)
          }
        }
        .pickerStyle(.segmented).fixedSize()
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .bottom) { Divider() }
    .explainerAnchor("git.commit.header")
  }

  static func signatureText(_ commit: GitCommit) -> String {
    let who = commit.signer.isEmpty ? "" : " by \(commit.signer)"
    switch commit.signature {
    case "good": return "Good signature" + who
    case "bad": return "Bad signature" + who
    case "untrusted": return "Good signature, key not trusted" + who
    case "expired": return "Expired signature or key" + who
    case "revoked": return "Revoked key" + who
    case "unknown_key": return "Can't check: key \(commit.key) not available"
    default: return "Not signed"
    }
  }
}

/// A circle with someone's initials, colored from the name; no pictures are fetched.
struct GitInitials: View {
  let name: String
  var body: some View {
    let initials = name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    let hue = Double(name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % 360) / 360
    Text(initials.isEmpty ? "?" : initials)
      .font(.system(size: 9, weight: .bold))
      .foregroundStyle(.white)
      .frame(width: 18, height: 18)
      .background(Color(hue: hue, saturation: 0.45, brightness: 0.7), in: Circle())
  }
}

/// Several commits selected (spec 5.6): two are compared; more are listed.
struct GitCommitsPage: View {
  let oids: [String]
  @Environment(AppController.self) private var app

  var body: some View {
    // Two commits: their trees compared; more: the list with what can be done to them all (spec 5.6).
    if oids.count == 2 {
      GitComparePage(oids: oids)
    } else {
      GitManyCommitsPage(oids: oids)
    }
  }
}

/// Two commits compared, older to newer, with Swap (spec 5.6).
struct GitComparePage: View {
  let oids: [String]
  @Environment(AppController.self) private var app
  @State private var swapped = false

  var body: some View {
    let git = app.git
    // Older first: the one further down the History list.
    let ordered = oids.sorted { (app.engine.gitHistoryIndex(git.activeTab, oid: $0) ?? 0) > (app.engine.gitHistoryIndex(git.activeTab, oid: $1) ?? 0) }
    let base = swapped ? ordered[1] : ordered[0]
    let target = swapped ? ordered[0] : ordered[1]
    let files = GitComparePage.parse(git.preview(["diff", "--name-status", "-z", "-M", base, target, "--"])?.out ?? "")
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
        VStack(alignment: .leading, spacing: 6) {
          Text("Comparing two commits").font(.title3.weight(.semibold))
          HStack(spacing: 6) {
            commitLabel(base)
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            commitLabel(target)
            Spacer()
            Button("Swap") { swapped.toggle() }.controlSize(.small)
              .explainerAnchor("git.compare.swap") { swapped.toggle() }
          }
          Text(files.count == 1 ? "1 file differs" : "\(files.count) files differ").font(.callout).foregroundStyle(.secondary)
        }
        .padding(16)
        ForEach(files, id: \.path) { file in
          GitCompareFileSection(base: base, target: target, status: file.status, path: file.path, origPath: file.origPath)
        }
        Color.clear.frame(height: 40)
      }
    }
    .explainerAnchor("git.compare")
  }

  private func commitLabel(_ oid: String) -> some View {
    let subject = app.git.commit(oid)?.subject ?? ""
    return Button { app.git.select(.commit(oid)) } label: {
      Text(oid.prefix(7)).font(.callout.monospaced()) + Text(subject.isEmpty ? "" : " " + subject).font(.callout)
    }
    .buttonStyle(.link)
    .lineLimit(1)
  }

  /// `git diff --name-status -z`: a status, then one path, or two for a rename or a copy.
  static func parse(_ text: String) -> [(status: String, path: String, origPath: String)] {
    let fields = text.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    var out: [(String, String, String)] = []
    var i = 0
    while i < fields.count {
      let status = String(fields[i].prefix(1))
      if (status == "R" || status == "C") && i + 2 < fields.count {
        out.append((status, fields[i + 2], fields[i + 1]))
        i += 3
      } else if i + 1 < fields.count {
        out.append((status, fields[i + 1], ""))
        i += 2
      } else {
        break
      }
    }
    return out
  }
}

/// One file of a comparison: its row, and its diff when unfolded.
struct GitCompareFileSection: View {
  let base: String
  let target: String
  let status: String
  let path: String
  let origPath: String
  @Environment(AppController.self) private var app

  var body: some View {
    let key = "compare:\(base):\(target):\(path)"
    let unfolded = app.git.isUnfolded(key)
    var query = GitDiffQuery()
    query.kind = .compare
    query.base = base
    query.commit = target
    query.path = path
    query.oldPath = origPath
    return Section {
      if unfolded { GitInlineDiff(query: query, path: path, workingTree: false, focusKey: key) }
    } header: {
      GitFileRow(status: status, path: path, origPath: origPath, added: -1, removed: -1, binary: false, marks: [], unfolded: unfolded, key: key,
                 blameRev: target) { EmptyView() }
    }
  }
}

/// More than two commits: the list with totals and the commands that take several (spec 5.6).
struct GitManyCommitsPage: View {
  let oids: [String]
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let ordered = oids.sorted { (app.engine.gitHistoryIndex(git.activeTab, oid: $0) ?? 0) < (app.engine.gitHistoryIndex(git.activeTab, oid: $1) ?? 0) }
    let details = ordered.compactMap { git.commit($0) }
    let added = details.reduce(Int64(0)) { $0 + $1.files.reduce(0) { $0 + max($1.added, 0) } }
    let removed = details.reduce(Int64(0)) { $0 + $1.files.reduce(0) { $0 + max($1.removed, 0) } }
    let authors = Set(details.map(\.author)).count
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Text("\(oids.count) commits selected").font(.title3.weight(.semibold))
        Text("\(authors == 1 ? "1 author" : "\(authors) authors") · +\(added) −\(removed) lines").foregroundStyle(.secondary)
        HStack {
          Button("Cherry-pick…") { app.sheet = .git(.cherryPick(oids)) }
          Button("Revert…") { app.sheet = .git(.revert(oids)) }
          Button("Squash…") { app.sheet = .git(.squashSelected(oids)) }
          Button("Fix Up") { git.squashSelected(oids, fixup: true, message: "") }
          Button("Drop…") { git.drop(oids) }
        }
        .controlSize(.small)
        HStack {
          Button("Create Patches…") { git.createPatch(.commits(oids)) }
          Button("Copy Hashes") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ordered.joined(separator: "\n"), forType: .string)
          }
        }
        .controlSize(.small)
        Divider()
        ForEach(ordered, id: \.self) { oid in
          let c = git.commit(oid)
          Button { git.select(.commit(oid)) } label: {
            HStack(spacing: 8) {
              Text(oid.prefix(7)).font(.callout.monospaced()).foregroundStyle(.secondary)
              Text(c?.subject ?? "").lineLimit(1)
              Spacer()
              if let c { Text(c.author).font(.caption).foregroundStyle(.secondary) }
            }
          }
          .buttonStyle(.plain)
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// The commits a submodule moved by: `git diff --submodule=log`, with < for commits it left behind.
struct GitSubmoduleChange: View {
  let query: GitDiffQuery
  let path: String
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    var args = ["diff", "--submodule=log"]
    switch query.kind {
    case .staged: args.append("--cached")
    case .commit, .compare:
      args.append(query.base.isEmpty || query.base == "-" ? "4b825dc642cb6eb9a060e54bf8d69288fbee4904" : query.base)
      if !query.commit.isEmpty { args.append(query.commit) }
    default: break
    }
    args += ["--", path]
    let lines = (git.livePreview(args)?.out ?? "").split(separator: "\n").map(String.init)
    return VStack(alignment: .leading, spacing: 2) {
      if lines.isEmpty {
        Text("No commits between the recorded and the present commit").foregroundStyle(.secondary)
      }
      ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        HStack(spacing: 6) {
          if trimmed.hasPrefix(">") {
            Image(systemName: "plus.circle").foregroundStyle(.green)
            Text(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
          } else if trimmed.hasPrefix("<") {
            Image(systemName: "minus.circle").foregroundStyle(.red)
            Text(trimmed.dropFirst().trimmingCharacters(in: .whitespaces)).foregroundStyle(.secondary)
          } else {
            Text(trimmed).font(.caption).foregroundStyle(.secondary)
          }
        }
        .font(.callout)
      }
    }
    .padding(.horizontal, 44).padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
