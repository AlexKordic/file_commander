import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// A submodule as `git submodule status` and the configuration describe it (spec 16.1).
struct GitSubmodule: Identifiable, Hashable {
  var path = "", oid = "", describe = "", name = ""
  var initialized = true, moved = false, conflicted = false
  var url = "", configuredURL = ""
  var id: String { path }
  var urlDiffers: Bool { initialized && !configuredURL.isEmpty && !url.isEmpty && configuredURL != url }
}

/// A worktree from `git worktree list --porcelain` (spec 16.2).
struct GitWorktree: Identifiable, Hashable {
  var path = "", head = "", branch = ""
  var detached = false, bare = false, locked = false, prunable = false
  var lockReason = ""
  var id: String { path }
  var name: String { (path as NSString).lastPathComponent }
}

extension GitController {
  // MARK: Reading

  var submodules: [GitSubmodule] {
    guard let status = livePreview(["submodule", "status"]) else { return [] }
    var list: [GitSubmodule] = status.out.split(separator: "\n").compactMap { line in
      guard let first = line.first else { return nil }
      let body = line.dropFirst()
      let parts = body.split(separator: " ", maxSplits: 2).map(String.init)
      guard parts.count >= 2 else { return nil }
      var s = GitSubmodule(path: parts[1], oid: parts[0])
      s.describe = parts.count > 2 ? parts[2].trimmingCharacters(in: CharacterSet(charactersIn: "()")) : ""
      s.initialized = first != "-"
      s.moved = first == "+"
      s.conflicted = first == "U"
      return s
    }
    // Names and URLs: .gitmodules against the repository's configuration.
    let file = preview(["config", "-f", ".gitmodules", "--get-regexp", "^submodule\\..*\\.(path|url)$"])?.out ?? ""
    let local = preview(["config", "--get-regexp", "^submodule\\..*\\.url$"])?.out ?? ""
    var names: [String: String] = [:], urls: [String: String] = [:], configured: [String: String] = [:]
    for line in file.split(separator: "\n") {
      let kv = line.split(separator: " ", maxSplits: 1).map(String.init)
      guard kv.count == 2 else { continue }
      let key = kv[0]
      let name = String(key.dropFirst("submodule.".count).dropLast(key.hasSuffix(".path") ? 5 : 4))
      if key.hasSuffix(".path") { names[kv[1]] = name } else { urls[name] = kv[1] }
    }
    for line in local.split(separator: "\n") {
      let kv = line.split(separator: " ", maxSplits: 1).map(String.init)
      guard kv.count == 2 else { continue }
      configured[String(kv[0].dropFirst("submodule.".count).dropLast(4))] = kv[1]
    }
    for i in list.indices {
      let name = names[list[i].path] ?? list[i].path
      list[i].name = name
      list[i].url = urls[name] ?? ""
      list[i].configuredURL = configured[name] ?? ""
    }
    return list
  }

  /// Submodules whose working tree has changes, from the parent's status.
  func submoduleChanged(_ s: GitSubmodule) -> Bool { changes.contains { $0.path == s.path && $0.group != .staged } }

  var worktrees: [GitWorktree] {
    guard let read = livePreview(["worktree", "list", "--porcelain"]) else { return [] }
    var out: [GitWorktree] = []
    var current: GitWorktree?
    for line in read.out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      if line.hasPrefix("worktree ") {
        if let c = current { out.append(c) }
        current = GitWorktree(path: String(line.dropFirst(9)))
      } else if line.hasPrefix("HEAD ") {
        current?.head = String(line.dropFirst(5))
      } else if line.hasPrefix("branch ") {
        current?.branch = String(line.dropFirst(7)).replacingOccurrences(of: "refs/heads/", with: "")
      } else if line == "detached" {
        current?.detached = true
      } else if line == "bare" {
        current?.bare = true
      } else if line.hasPrefix("locked") {
        current?.locked = true
        current?.lockReason = line.count > 7 ? String(line.dropFirst(7)) : ""
      } else if line.hasPrefix("prunable") {
        current?.prunable = true
      }
    }
    if let c = current { out.append(c) }
    return out
  }

  func livePreview(_ args: [String]) -> GitRead? {
    _ = tick
    let read = engine.gitRead(activeTab, key: engine.gitRequestReadLive(activeTab, args: args))
    return read.loaded ? read : nil
  }

  // MARK: Submodule commands (spec 16.1)

  func submoduleCommand(_ name: String, _ args: [String], _ s: GitSubmodule?, recursive: Bool = false) {
    var full = args
    if recursive { full.append("--recursive") }
    if let s { full += ["--", s.path] }
    run(name, [GitStep(full, prompt: true)])
  }

  func initializeSubmodule(_ s: GitSubmodule?) { submoduleCommand(s == nil ? "Initialize Submodules" : "Initialize", ["submodule", "update", "--init"], s, recursive: s == nil) }
  func updateSubmodule(_ s: GitSubmodule?) { submoduleCommand(s == nil ? "Update Submodules" : "Update", ["submodule", "update", "--init"], s, recursive: true) }
  func syncSubmodule(_ s: GitSubmodule?) { submoduleCommand(s == nil ? "Sync Submodule URLs" : "Sync URL", ["submodule", "sync"], s, recursive: s == nil) }

  func removeSubmodule(_ s: GitSubmodule) {
    let alert = NSAlert()
    alert.messageText = "Remove the submodule \(s.path)?"
    alert.informativeText = "It is deinitialized and removed from the index and from .gitmodules; commit to record that."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Remove")
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    run("Remove Submodule", [GitStep(["submodule", "deinit", "-f", "--", s.path]), GitStep(["rm", "-f", "-q", "--", s.path])])
  }

  /// Open: the submodule as a repository tab, titled parent › submodule.
  func openSubmodule(_ s: GitSubmodule) {
    guard s.initialized else { app?.flash("Initialize it first"); return }
    let parent = repo.name
    open(repo.path + "/" + s.path)
    let alias = parent + " › " + s.path
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
      guard let self else { return }
      if let tab = self.tabs.first(where: { $0.path.hasSuffix("/" + s.path) }) { self.engine.gitRenameTab(tab.id, alias: alias) }
    }
  }

  // MARK: Worktree commands (spec 16.2)

  func lockWorktree(_ w: GitWorktree) {
    let alert = NSAlert()
    alert.messageText = "Lock the worktree \(w.name)"
    alert.informativeText = "A locked worktree isn't pruned or removed by mistake. Why is it locked?"
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.placeholderString = "Reason (optional)"
    alert.accessoryView = field
    alert.addButton(withTitle: "Lock")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let reason = field.stringValue.trimmingCharacters(in: .whitespaces)
    run("Lock Worktree", [GitStep(["worktree", "lock"] + (reason.isEmpty ? [] : ["--reason", reason]) + [w.path])])
  }

  func removeWorktree(_ w: GitWorktree) {
    let alert = NSAlert()
    alert.messageText = "Remove the worktree \(w.name)?"
    alert.informativeText = "Its folder \(w.path) is deleted. Uncommitted changes there are lost." + (w.locked ? " It is locked" + (w.lockReason.isEmpty ? "." : ": \(w.lockReason).") : "")
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: w.locked ? "Remove Anyway" : "Remove")
    alert.buttons.first?.keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    if w.locked {
      let second = NSAlert()
      second.messageText = "\(w.name) is locked. Remove it all the same?"
      second.addButton(withTitle: "Cancel")
      second.addButton(withTitle: "Remove")
      guard second.runModal() == .alertSecondButtonReturn else { return }
    }
    // Uncommitted changes need --force: removing was confirmed above.
    run("Remove Worktree", [GitStep(["worktree", "remove", "--force"] + (w.locked ? ["--force"] : []) + [w.path])])
  }
}

/// The Submodules section of the References panel.
struct GitSubmodulesSection: View {
  let expanded: Binding<Bool>
  let filter: String
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let list = git.submodules.filter { GitReferencesPanel.matches($0.path, filter) }
    if !list.isEmpty {
      Section(isExpanded: expanded) {
        ForEach(list) { s in
          HStack(spacing: 6) {
            Image(systemName: "shippingbox").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
              Text(s.path).lineLimit(1)
              Text(s.initialized ? (s.describe.isEmpty ? String(s.oid.prefix(7)) : s.describe) : "not initialized")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if s.moved { mark("arrow.triangle.swap", "At a different commit than recorded") }
            if git.submoduleChanged(s) { mark("pencil", "Has changed files") }
            if s.urlDiffers { mark("link", "The URL differs from .gitmodules") }
            if s.conflicted { mark("exclamationmark.triangle", "In conflict") }
          }
          .contentShape(Rectangle())
          .onTapGesture(count: 2) { git.openSubmodule(s) }
          .contextMenu {
            if s.initialized {
              Button("Open") { git.openSubmodule(s) }
              Button("Update") { git.updateSubmodule(s) }
            } else {
              Button("Initialize") { git.initializeSubmodule(s) }
            }
            Button("Sync URL") { git.syncSubmodule(s) }
            Button("Show in Files") { git.showInFiles(git.repo.path + "/" + s.path) }
            Divider()
            Button("Initialize All") { git.initializeSubmodule(nil) }
            Button("Update All") { git.updateSubmodule(nil) }
            Button("Sync All URLs") { git.syncSubmodule(nil) }
            let context: GitCommandContext = { var c = GitCommandContext(); c.submodule = s.path; c.path = s.path; return c }()
            ForEach(git.customCommands(where: "submodule", context)) { command in Button(command.title) { git.runCustom(command, context) } }
            Divider()
            Button("Remove…") { git.removeSubmodule(s) }
          }
          .explainerAnchor("git.submodule[path=\(s.path)]") { git.openSubmodule(s) }
        }
      } header: {
        HStack {
          Text("Submodules")
          Text("\(list.count)").foregroundStyle(.secondary)
        }
      }
    }
  }

  private func mark(_ image: String, _ help: String) -> some View {
    Image(systemName: image).font(.caption).foregroundStyle(.orange).help(help)
  }
}

/// The Worktrees section of the References panel.
struct GitWorktreesSection: View {
  let expanded: Binding<Bool>
  let filter: String
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let list = git.worktrees.filter { GitReferencesPanel.matches($0.path, filter) }
    // One worktree is the repository itself: the section shows when there are more.
    if list.count > 1 {
      Section(isExpanded: expanded) {
        ForEach(list) { w in
          let here = w.path == git.repo.path
          HStack(spacing: 6) {
            Image(systemName: here ? "folder.fill" : "folder").foregroundStyle(here ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
              Text(w.name).fontWeight(here ? .semibold : .regular).lineLimit(1)
              Text(w.bare ? "bare" : w.detached ? "detached at \(w.head.prefix(7))" : w.branch).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if w.locked { Image(systemName: "lock").font(.caption).foregroundStyle(.secondary).help(w.lockReason.isEmpty ? "Locked" : "Locked: \(w.lockReason)") }
            if w.prunable { Image(systemName: "questionmark.folder").font(.caption).foregroundStyle(.orange).help("Missing: Prune removes it") }
          }
          .help(w.path)
          .contentShape(Rectangle())
          .onTapGesture(count: 2) { if !here { git.open(w.path) } }
          .contextMenu {
            if !here { Button("Open") { git.open(w.path) } }
            Button("Show in Files") { git.showInFiles(w.path) }
            if w.locked { Button("Unlock") { git.run("Unlock Worktree", [GitStep(["worktree", "unlock", w.path])]) } } else if !here {
              Button("Lock…") { git.lockWorktree(w) }
            }
            if !here { Button("Remove…") { git.removeWorktree(w) } }
            let context: GitCommandContext = { var c = GitCommandContext(); c.worktree = w.path; return c }()
            ForEach(git.customCommands(where: "worktree", context)) { command in Button(command.title) { git.runCustom(command, context) } }
            Divider()
            Button("New Worktree…") { app.sheet = .git(.newWorktree) }
            Button("Prune Missing") { git.run("Prune Worktrees", [GitStep(["worktree", "prune"])]) }
          }
          .explainerAnchor("git.worktree[name=\(w.name)]") { if !here { git.open(w.path) } }
        }
      } header: {
        HStack {
          Text("Worktrees")
          Text("\(list.count)").foregroundStyle(.secondary)
        }
      }
    }
  }
}

/// Add Submodule… (spec 16.1).
struct GitAddSubmoduleSheet: View {
  @Environment(AppController.self) private var app
  @State private var url = ""
  @State private var path = ""
  @State private var branch = ""

  var body: some View {
    let git = app.git
    let suggested = path.isEmpty ? (url.split(separator: "/").last.map { String($0).replacingOccurrences(of: ".git", with: "") } ?? "") : path
    var args = ["submodule", "add"]
    if !branch.isEmpty { args += ["-b", branch] }
    args += ["--", url, suggested]
    let steps = [GitStep(args, prompt: true)]
    return SheetFrame(title: "Add Submodule") {
      TextField("URL", text: $url).textFieldStyle(.roundedBorder)
      TextField("Path in this repository", text: $path, prompt: Text(suggested.isEmpty ? "Path in this repository" : suggested)).textFieldStyle(.roundedBorder)
      TextField("Branch (optional)", text: $branch).textFieldStyle(.roundedBorder)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Add") {
        app.sheet = nil
        git.run("Add Submodule", steps)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(url.isEmpty || suggested.isEmpty)
    }
    .onAppear { if let clip = NSPasteboard.general.string(forType: .string), clip.contains("://") || clip.hasPrefix("git@") { url = clip } }
  }
}

/// New Worktree… (spec 16.2): a folder beside the repository, on an existing branch or a new one.
struct GitNewWorktreeSheet: View {
  @Environment(AppController.self) private var app
  @State private var folder = ""
  @State private var newBranch = true
  @State private var branch = ""
  @State private var start = "HEAD"
  @State private var loaded = false
  @FocusState private var nameFocused: Bool

  var body: some View {
    let git = app.git
    let locals = git.refs.filter { $0.kind == .branch && $0.worktree.isEmpty }.map(\.name)
    var args = ["worktree", "add"]
    if newBranch { args += ["-b", branch, folder, start] } else { args += [folder, branch] }
    let steps = [GitStep(args)]
    return SheetFrame(title: "New Worktree") {
      Picker("", selection: $newBranch) {
        Text("A new branch").tag(true)
        Text("An existing branch").tag(false)
      }
      .pickerStyle(.segmented).labelsHidden()
      if newBranch {
        TextField("Branch name", text: $branch).textFieldStyle(.roundedBorder).focused($nameFocused)
        TextField("Starting at", text: $start).textFieldStyle(.roundedBorder)
      } else {
        Picker("Branch", selection: $branch) {
          ForEach(locals, id: \.self) { Text($0).tag($0) }
        }
      }
      HStack {
        TextField("Folder", text: $folder).textFieldStyle(.roundedBorder)
        Button("Choose…") {
          let panel = NSSavePanel()
          panel.nameFieldStringValue = (folder as NSString).lastPathComponent
          panel.directoryURL = URL(fileURLWithPath: (folder as NSString).deletingLastPathComponent)
          if panel.runModal() == .OK, let url = panel.url { folder = url.path }
        }
      }
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Create") { create(steps) }
      .keyboardShortcut(.defaultAction)
      .disabled(folder.isEmpty || branch.isEmpty)
      .explainerAnchor("git.sheet.ok") { create(steps) }
    }
    .onChange(of: branch) { suggest() }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      if !newBranch, let first = locals.first { branch = first }
      suggest()
      DispatchQueue.main.async { nameFocused = true }
    }
  }

  private func create(_ steps: [GitStep]) {
    guard !folder.isEmpty, !branch.isEmpty else { return }
    app.sheet = nil
    // The new worktree is listed under Worktrees; Open there switches to it.
    app.git.run("New Worktree", steps)
  }

  /// A sibling of the repository named repo-branch.
  private func suggest() {
    let repo = app.git.repo.path
    let name = (repo as NSString).lastPathComponent + "-" + (branch.isEmpty ? "worktree" : branch.replacingOccurrences(of: "/", with: "-"))
    folder = ((repo as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
  }
}
