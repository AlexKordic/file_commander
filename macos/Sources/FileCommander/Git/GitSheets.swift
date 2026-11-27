import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// The Git view's sheets (spec 9, 10, 4.4). Each shows the git commands it will run,
/// updated as options change (spec 17.1), and runs them as one action.
enum GitSheet: Equatable {
  case newBranch(start: String, label: String, prefix: String)
  case renameBranch(String)
  case merge(ref: String, label: String)
  case fetch
  case pull
  case push
  case newTag(commit: String, label: String)
  case addRemote
  case editRemote(String)
  case clone
  case create
  case pick(GitPickKind)
  case stash
  case reset(String)
  case addSubmodule
  case newWorktree
  case applyPatch(String?)
  case lfsTrack(String)
  case lfsPatterns
  case customCommands
  case repoSettings
  case workflowSetup
  case commitOptions
  case workflowStart
  case workflowFinish(String)
  case cherryPick([String])
  case revert([String])
  case rebase(ref: String, label: String)
  case planner(base: String, label: String)
  case editMessage(String)
  case squashParent(String)
  case squashSelected([String])

  var id: String {
    switch self {
    case .newBranch: return "git-new-branch"
    case .renameBranch: return "git-rename-branch"
    case .merge: return "git-merge"
    case .fetch: return "git-fetch"
    case .pull: return "git-pull"
    case .push: return "git-push"
    case .newTag: return "git-new-tag"
    case .addRemote: return "git-add-remote"
    case .editRemote: return "git-edit-remote"
    case .clone: return "git-clone"
    case .create: return "git-create"
    case .pick(let kind): return "git-pick-\(kind.rawValue)"
    case .stash: return "git-stash"
    case .reset: return "git-reset"
    case .addSubmodule: return "git-add-submodule"
    case .applyPatch: return "git-apply-patch"
    case .lfsTrack: return "git-lfs-track"
    case .lfsPatterns: return "git-lfs-patterns"
    case .customCommands: return "git-custom-commands"
    case .repoSettings: return "git-repo-settings"
    case .workflowSetup: return "git-workflow-setup"
    case .commitOptions: return "git-commit-options"
    case .workflowStart: return "git-workflow-start"
    case .workflowFinish: return "git-workflow-finish"
    case .newWorktree: return "git-new-worktree"
    case .cherryPick: return "git-cherry-pick"
    case .revert: return "git-revert"
    case .rebase: return "git-rebase"
    case .planner: return "git-planner"
    case .editMessage: return "git-edit-message"
    case .squashParent: return "git-squash-parent"
    case .squashSelected: return "git-squash-selected"
    }
  }
}

/// What a picker picks (spec 17.1: commands that need a choice continue as a picker).
enum GitPickKind: String, Equatable {
  case checkout, reference, commit, merge, rebase, planner, upstream, deleteBranch
}

struct GitSheetView: View {
  let sheet: GitSheet
  var body: some View {
    switch sheet {
    case .newBranch(let start, let label, let prefix): GitNewBranchSheet(start: start, label: label, prefix: prefix)
    case .renameBranch(let branch): GitRenameBranchSheet(branch: branch)
    case .merge(let ref, let label): GitMergeSheet(ref: ref, label: label)
    case .fetch: GitFetchSheet()
    case .pull: GitPullSheet()
    case .push: GitPushSheet()
    case .newTag(let commit, let label): GitNewTagSheet(commit: commit, label: label)
    case .addRemote: GitRemoteSheet(existing: nil)
    case .editRemote(let name): GitRemoteSheet(existing: name)
    case .clone: GitCloneSheet()
    case .create: GitCreateSheet()
    case .pick(let kind): GitPickerSheet(kind: kind)
    case .stash: GitStashSheet()
    case .reset(let oid): GitResetSheet(oid: oid)
    case .addSubmodule: GitAddSubmoduleSheet()
    case .applyPatch(let file): GitApplyPatchSheet(file: file)
    case .lfsTrack(let path): GitLFSTrackSheet(path: path)
    case .lfsPatterns: GitLFSPatternsSheet()
    case .customCommands: GitCustomCommandsSheet()
    case .repoSettings: GitRepoSettingsSheet()
    case .workflowSetup: GitWorkflowSetupSheet()
    case .commitOptions: GitCommitOptionsSheet()
    case .workflowStart: GitWorkflowStartSheet()
    case .workflowFinish(let branch): GitWorkflowFinishSheet(branch: branch)
    case .newWorktree: GitNewWorktreeSheet()
    case .cherryPick(let oids): GitCherryPickSheet(oids: oids)
    case .revert(let oids): GitRevertSheet(oids: oids)
    case .rebase(let ref, let label): GitRebaseSheet(ref: ref, label: label)
    case .planner(let base, let label): GitPlannerSheet(base: base, label: label)
    case .editMessage(let oid): GitHistoryMessageSheet(kind: .edit(oid))
    case .squashParent(let oid): GitHistoryMessageSheet(kind: .squashParent(oid))
    case .squashSelected(let oids): GitHistoryMessageSheet(kind: .squashSelected(oids))
    }
  }
}

/// The commands a sheet will run, as they will run (copyable).
struct GitCommandPreview: View {
  let steps: [GitStep]
  var body: some View {
    let text = steps.map { "git " + $0.args.map(GitCommandPreview.quote).joined(separator: " ") }.joined(separator: "\n")
    HStack(alignment: .top) {
      Text(text).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      Button {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      } label: { Image(systemName: "doc.on.doc") }
      .buttonStyle(.borderless).help("Copy the commands")
    }
    .padding(8)
    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    .explainerAnchor("git.sheet.command")
  }

  static func quote(_ arg: String) -> String {
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=@%+,^~"))
    if !arg.isEmpty && arg.unicodeScalars.allSatisfy({ safe.contains($0) }) { return arg }
    return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}

/// Why a branch or tag name can't be used, or nil (spec 9.3: checked as you type).
func gitNameProblem(_ name: String, existing: [String]) -> String? {
  if name.isEmpty { return "Enter a name" }
  if existing.contains(name) { return "\(name) already exists" }
  let bad: [String] = ["..", "~", "^", ":", "?", "*", "[", "\\", " ", "@{"]
  if let found = bad.first(where: { name.contains($0) }) { return "A name can't contain \(found == " " ? "spaces" : "“\(found)”")" }
  if name.hasPrefix("-") || name.hasPrefix("/") || name.hasSuffix("/") || name.hasSuffix(".") || name.hasSuffix(".lock") || name.contains("//") {
    return "That name is not allowed by git"
  }
  if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return "A name can't contain control characters" }
  return nil
}

// MARK: - Branches

struct GitNewBranchSheet: View {
  let start: String
  let label: String
  let prefix: String
  @Environment(AppController.self) private var app
  @State private var name = ""
  @State private var checkout = true
  @State private var track = true
  @FocusState private var nameFocused: Bool

  var body: some View {
    let git = app.git
    let cleaned = name.replacingOccurrences(of: " ", with: "-")
    let problem = gitNameProblem(cleaned, existing: git.refs.filter { $0.kind == .branch }.map(\.name))
    let remoteStart = git.refs.first { $0.kind == .remote && $0.name == start }
    let steps = stepsFor(cleaned, remote: remoteStart != nil)
    SheetFrame(title: "New Branch", subtitle: "Starting at \(label)") {
      TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($nameFocused).explainerAnchor("git.sheet.name")
      if let problem, !name.isEmpty { Text(problem).foregroundStyle(.red).font(.callout) }
      Toggle("Check it out", isOn: $checkout)
      if remoteStart != nil { Toggle("Track \(start)", isOn: $track) }
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Create Branch") {
        app.sheet = nil
        git.run("New Branch", steps)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(problem != nil)
      .explainerAnchor("git.sheet.ok") {
        guard problem == nil else { return }
        app.sheet = nil
        git.run("New Branch", steps)
      }
    }
    .onAppear {
      name = prefix.isEmpty ? "" : prefix + "/"
      DispatchQueue.main.async { nameFocused = true }
    }
  }

  private func stepsFor(_ name: String, remote: Bool) -> [GitStep] {
    if checkout {
      return [GitStep(["switch", "-c", name] + (remote && track ? ["--track"] : remote ? ["--no-track"] : []) + [start])]
    }
    return [GitStep(["branch"] + (remote && track ? ["--track"] : []) + [name, start])]
  }
}

struct GitRenameBranchSheet: View {
  let branch: String
  @Environment(AppController.self) private var app
  @State private var name = ""

  var body: some View {
    let git = app.git
    let cleaned = name.replacingOccurrences(of: " ", with: "-")
    let problem = cleaned == branch ? "That is its name already" : gitNameProblem(cleaned, existing: git.refs.filter { $0.kind == .branch }.map(\.name))
    let steps = [GitStep(["branch", "-m", branch, cleaned])]
    let upstream = git.refs.first { $0.kind == .branch && $0.name == branch }?.upstream ?? ""
    SheetFrame(title: "Rename \(branch)") {
      TextField("New name", text: $name).textFieldStyle(.roundedBorder)
      if let problem, !name.isEmpty { Text(problem).foregroundStyle(.red).font(.callout) }
      if !upstream.isEmpty {
        Text("The remote branch \(upstream) keeps its name.").font(.callout).foregroundStyle(.secondary)
      }
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Rename") {
        app.sheet = nil
        git.run("Rename Branch", steps)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(problem != nil)
    }
    .onAppear { name = branch }
  }
}

struct GitMergeSheet: View {
  let ref: String
  let label: String
  @Environment(AppController.self) private var app
  @State private var how = 0  // 0 fast-forward if possible, 1 always a merge commit, 2 squash
  @State private var review = false
  @State private var unrelated = false
  @State private var message = ""

  var body: some View {
    let git = app.git
    let current = git.repo.branch.isEmpty ? "HEAD" : git.repo.branch
    var args = ["merge"]
    switch how {
    case 1: args.append("--no-ff")
    case 2: args.append("--squash")
    default: args.append("--ff")
    }
    if review && how != 2 { args.append("--no-commit") }
    if unrelated { args.append("--allow-unrelated-histories") }
    if !message.isEmpty && how != 2 { args += ["-m", message] }
    args.append(ref)
    let steps = [GitStep(args)]
    return SheetFrame(title: "Merge \(label) into \(current)") {
      Picker("How", selection: $how) {
        Text("Fast-forward if possible").tag(0)
        Text("Always create a merge commit").tag(1)
        Text("Squash into one set of staged changes").tag(2)
      }
      .pickerStyle(.radioGroup)
      Toggle("Review before committing", isOn: $review).disabled(how == 2)
      Toggle("Allow unrelated histories", isOn: $unrelated)
      TextField("Message (optional)", text: $message).textFieldStyle(.roundedBorder).disabled(how == 2)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Merge") {
        app.sheet = nil
        git.run("Merge", steps)
      }
      .keyboardShortcut(.defaultAction)
      .explainerAnchor("git.sheet.ok") {
        app.sheet = nil
        git.run("Merge", steps)
      }
    }
    .onAppear { message = "Merge \(label) into \(current)" }
  }
}

// MARK: - Fetch, pull, push

struct GitFetchSheet: View {
  @Environment(AppController.self) private var app
  @State private var remote = ""
  @State private var prune = true
  @State private var tags = false

  var body: some View {
    let git = app.git
    let remotes = git.remoteNames
    var args = ["fetch", "--progress"]
    if remote.isEmpty { args.append("--all") }
    if prune { args.append("--prune") }
    if tags { args.append("--tags") }
    if !remote.isEmpty { args.append(remote) }
    let steps = [GitStep(args, prompt: true)]
    return SheetFrame(title: "Fetch") {
      Picker("From", selection: $remote) {
        Text("All remotes").tag("")
        ForEach(remotes, id: \.self) { Text($0).tag($0) }
      }
      Toggle("Prune branches deleted on the remote", isOn: $prune)
      Toggle("Fetch all tags", isOn: $tags)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Fetch") {
        app.sheet = nil
        git.run("Fetch", steps)
      }
      .keyboardShortcut(.defaultAction)
    }
  }
}

struct GitPullSheet: View {
  @Environment(AppController.self) private var app
  @State private var how = 0  // 0 fast-forward only, 1 merge, 2 rebase
  @State private var autostash = true
  @State private var source = ""

  var body: some View {
    let git = app.git
    let repo = git.repo
    let remoteBranches = git.refs.filter { $0.kind == .remote }.map(\.name)
    var args = ["pull", "--progress"]
    switch how {
    case 1: args.append("--no-rebase")
    case 2: args.append("--rebase")
    default: args.append("--ff-only")
    }
    if how == 2 && autostash { args.append("--autostash") }
    if !source.isEmpty && source != repo.upstream {
      let parts = source.split(separator: "/", maxSplits: 1).map(String.init)
      if parts.count == 2 { args += [parts[0], parts[1]] }
    }
    let steps = [GitStep(args, prompt: true)]
    return SheetFrame(title: "Pull into \(repo.branch)", subtitle: repo.hasUpstream ? "\(repo.behind) commits to receive from \(repo.upstream)" : "No upstream yet") {
      Picker("From", selection: $source) {
        ForEach(remoteBranches, id: \.self) { Text($0).tag($0) }
      }
      Picker("How", selection: $how) {
        Text("Fast-forward only").tag(0)
        Text("Merge").tag(1)
        Text("Rebase").tag(2)
      }
      .pickerStyle(.radioGroup)
      Toggle("Stash and reapply uncommitted changes", isOn: $autostash).disabled(how != 2)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Pull") {
        app.sheet = nil
        git.run("Pull", steps)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(source.isEmpty && !repo.hasUpstream)
    }
    .onAppear {
      source = repo.upstream.isEmpty ? (remoteBranches.first { $0.hasSuffix("/" + repo.branch) } ?? remoteBranches.first ?? "") : repo.upstream
      let rebase = git.config("pull.rebase")
      how = rebase == "true" || rebase == "merges" ? 2 : git.config("pull.ff") == "only" ? 0 : rebase == "false" ? 1 : 0
    }
  }
}

struct GitPushSheet: View {
  @Environment(AppController.self) private var app
  @State private var remote = ""
  @State private var target = ""
  @State private var setUpstream = true
  @State private var tags = false
  @State private var noVerify = false
  @State private var force = false

  var body: some View {
    let git = app.git
    let repo = git.repo
    let remotes = git.remoteNames
    var args = ["push", "--progress", "--porcelain"]
    if setUpstream { args.append("--set-upstream") }
    if tags { args.append("--follow-tags") }
    if noVerify { args.append("--no-verify") }
    if force {
      // Only ever with a lease: the remote refuses if its branch moved since our last fetch (spec 10.3).
      args += ["--force-with-lease=\(target)", "--force-if-includes"]
    }
    args += [remote, "\(repo.branch):\(target)"]
    let steps = [GitStep(args, prompt: true)]
    return SheetFrame(title: "Push \(repo.branch)", subtitle: repo.ahead > 0 ? "\(repo.ahead) commits to send" : "") {
      Picker("To", selection: $remote) { ForEach(remotes, id: \.self) { Text($0).tag($0) } }
      TextField("Remote branch", text: $target).textFieldStyle(.roundedBorder)
      if !target.isEmpty && target != repo.branch {
        Text("The branch is called \(target) on \(remote).").font(.callout).foregroundStyle(.orange)
      }
      Toggle("Set as upstream", isOn: $setUpstream)
      Toggle("Include tags that point into the pushed commits", isOn: $tags)
      Toggle("Skip the pre-push hook", isOn: $noVerify)
      Toggle("Replace the remote branch (force with lease)", isOn: $force)
      if force {
        Text("The push is refused if \(remote)/\(target) moved since the last fetch. Commits only on the remote branch are dropped from it.")
          .font(.callout).foregroundStyle(.red)
      }
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button(force ? "Replace Remote Branch" : "Push") {
        app.sheet = nil
        git.run("Push", steps)
      }
      .keyboardShortcut(force ? nil : .defaultAction)
      .disabled(remote.isEmpty || target.isEmpty || repo.branch.isEmpty)
    }
    .onAppear {
      let upstream = repo.upstream
      if let slash = upstream.firstIndex(of: "/"), !upstream.isEmpty {
        remote = String(upstream[..<slash])
        target = String(upstream[upstream.index(after: slash)...])
        setUpstream = false
      } else {
        remote = git.config("remote.pushDefault").isEmpty ? (remotes.contains("origin") ? "origin" : remotes.first ?? "") : git.config("remote.pushDefault")
        target = repo.branch
      }
    }
  }
}

// MARK: - Tags and remotes

struct GitNewTagSheet: View {
  let commit: String
  let label: String
  @Environment(AppController.self) private var app
  @State private var name = ""
  @State private var message = ""
  @State private var sign = false
  @State private var pushTo = ""

  var body: some View {
    let git = app.git
    let problem = gitNameProblem(name, existing: git.refs.filter { $0.kind == .tag }.map(\.name))
    var steps: [GitStep] = []
    var args = ["tag"]
    if sign { args.append("-s") }
    if !message.isEmpty && !sign { args.append("-a") }
    if !message.isEmpty || sign { args += ["-m", message.isEmpty ? name : message] }
    args += [name, commit]
    steps.append(GitStep(args, prompt: sign))
    if !pushTo.isEmpty { steps.append(GitStep(["push", "--progress", pushTo, "refs/tags/\(name)"], prompt: true)) }
    return SheetFrame(title: "New Tag", subtitle: "At \(label)") {
      TextField("Name", text: $name).textFieldStyle(.roundedBorder)
      if let problem, !name.isEmpty { Text(problem).foregroundStyle(.red).font(.callout) }
      TextField("Message (makes it an annotated tag)", text: $message, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
      Toggle("Sign", isOn: $sign)
      Picker("Push to", selection: $pushTo) {
        Text("Don't push").tag("")
        ForEach(git.remoteNames, id: \.self) { Text($0).tag($0) }
      }
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Create Tag") {
        app.sheet = nil
        git.run("New Tag", steps)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(problem != nil)
    }
  }
}

struct GitRemoteSheet: View {
  let existing: String?
  @Environment(AppController.self) private var app
  @State private var name = ""
  @State private var url = ""
  @State private var fetch = true

  var body: some View {
    let git = app.git
    let names = git.remoteNames.filter { $0 != existing }
    let problem = gitNameProblem(name, existing: names)
    var steps: [GitStep] = []
    if let existing {
      if name != existing { steps.append(GitStep(["remote", "rename", existing, name])) }
      if url != git.config("remote.\(existing).url") { steps.append(GitStep(["remote", "set-url", name, url])) }
    } else {
      steps.append(GitStep(["remote", "add", name, url]))
      if fetch { steps.append(GitStep(["fetch", "--progress", name], prompt: true)) }
    }
    return SheetFrame(title: existing == nil ? "Add Remote" : "Edit \(existing!)") {
      TextField("URL", text: $url).textFieldStyle(.roundedBorder)
        .onChange(of: url) { if existing == nil && name.isEmpty || name == suggestion(previous: true) { name = suggestion(previous: false) } }
      TextField("Name", text: $name).textFieldStyle(.roundedBorder)
      if let problem, !name.isEmpty { Text(problem).foregroundStyle(.red).font(.callout) }
      if existing == nil { Toggle("Fetch now", isOn: $fetch) }
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button(existing == nil ? "Add Remote" : "Save") {
        app.sheet = nil
        if !steps.isEmpty { git.run(existing == nil ? "Add Remote" : "Edit Remote", steps) }
      }
      .keyboardShortcut(.defaultAction)
      .disabled(problem != nil || url.isEmpty)
    }
    .onAppear {
      if let existing {
        name = existing
        url = git.config("remote.\(existing).url")
      } else if let clip = NSPasteboard.general.string(forType: .string), clip.contains("://") || clip.hasPrefix("git@") {
        url = clip.trimmingCharacters(in: .whitespacesAndNewlines)
        name = suggestion(previous: false)
      }
    }
  }

  @State private var lastSuggestion = ""
  /// origin for the first remote, otherwise the owner or the host of the URL (spec 9.6).
  private func suggestion(previous: Bool) -> String {
    if previous { return lastSuggestion }
    let value: String
    if app.git.remoteNames.isEmpty { value = "origin" } else {
      let cleaned = url.replacingOccurrences(of: "git@", with: "").replacingOccurrences(of: ":", with: "/")
      let parts = cleaned.split(separator: "/").map(String.init).filter { !$0.isEmpty && !$0.contains("http") }
      value = parts.count >= 3 ? parts[parts.count - 2] : parts.first?.split(separator: ".").first.map(String.init) ?? "upstream"
    }
    DispatchQueue.main.async { lastSuggestion = value }
    return value
  }
}

// MARK: - Clone and create (spec 4.4)

struct GitCloneSheet: View {
  @Environment(AppController.self) private var app
  @State private var url = ""
  @State private var parent = ""
  @State private var name = ""
  @State private var branch = ""
  @State private var shallow = false
  @State private var depth = 1
  @State private var blobless = false
  @State private var submodules = true

  var body: some View {
    var args = ["clone", "--progress"]
    if !branch.isEmpty { args += ["--branch", branch] }
    if shallow { args += ["--depth", String(depth)] }
    if blobless { args.append("--filter=blob:none") }
    if submodules { args.append("--recurse-submodules") }
    args += ["--", url, name]
    let steps = [GitStep(args, prompt: true)]
    let target = (parent as NSString).appendingPathComponent(name)
    let exists = FileManager.default.fileExists(atPath: target)
    return SheetFrame(title: "Clone") {
      TextField("URL", text: $url).textFieldStyle(.roundedBorder)
        .onChange(of: url) { name = GitCloneSheet.folderName(url) }
      HStack {
        TextField("Into", text: $parent).textFieldStyle(.roundedBorder)
        Button("Choose…") {
          let panel = NSOpenPanel()
          panel.canChooseDirectories = true
          panel.canChooseFiles = false
          if panel.runModal() == .OK, let chosen = panel.url { parent = chosen.path }
        }
      }
      TextField("Folder name", text: $name).textFieldStyle(.roundedBorder)
      if exists && !name.isEmpty { Text("\(target) already exists").foregroundStyle(.red).font(.callout) }
      DisclosureGroup("Options") {
        TextField("Branch (default: the remote's)", text: $branch).textFieldStyle(.roundedBorder)
        Toggle("Shallow", isOn: $shallow)
        if shallow { Stepper("Depth \(depth)", value: $depth, in: 1...10000) }
        Toggle("Without file contents until needed", isOn: $blobless)
        Toggle("Include submodules", isOn: $submodules)
      }
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Clone") {
        app.sheet = nil
        app.git.runIn(parent, name: "Clone", steps: steps, open: target)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(url.isEmpty || name.isEmpty || parent.isEmpty || exists)
    }
    .onAppear {
      let pane = app.engine.focusedPane
      parent = pane.kind == .local ? pane.path : NSHomeDirectory()
      if let clip = NSPasteboard.general.string(forType: .string), clip.contains("://") || clip.hasPrefix("git@") {
        url = clip.trimmingCharacters(in: .whitespacesAndNewlines)
        name = GitCloneSheet.folderName(url)
      }
    }
  }

  static func folderName(_ url: String) -> String {
    var last = url.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
    if last.hasSuffix(".git") { last.removeLast(4) }
    return last
  }
}

struct GitCreateSheet: View {
  @Environment(AppController.self) private var app
  @State private var folder = ""
  @State private var branch = "main"

  var body: some View {
    let steps = [GitStep(["init", "--initial-branch=\(branch)", folder])]
    let inside = GitController.mightBeRepository(folder) && FileManager.default.fileExists(atPath: folder)
    return SheetFrame(title: "Create Repository") {
      HStack {
        TextField("Folder", text: $folder).textFieldStyle(.roundedBorder)
        Button("Choose…") {
          let panel = NSOpenPanel()
          panel.canChooseDirectories = true
          panel.canChooseFiles = false
          panel.canCreateDirectories = true
          if panel.runModal() == .OK, let chosen = panel.url { folder = chosen.path }
        }
      }
      if inside { Text("This folder is already in a repository").foregroundStyle(.red).font(.callout) }
      TextField("First branch", text: $branch).textFieldStyle(.roundedBorder)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Create") {
        app.sheet = nil
        app.git.runIn((folder as NSString).deletingLastPathComponent, name: "Create Repository", steps: steps, open: folder)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(folder.isEmpty || inside || gitNameProblem(branch, existing: []) != nil)
    }
    .onAppear {
      let pane = app.engine.focusedPane
      folder = pane.kind == .local ? pane.path : ""
      let configured = app.git.config("init.defaultBranch")
      if !configured.isEmpty { branch = configured }
    }
  }
}

/// The message of an edit: the commit's own, or the joined messages of a squash.
struct GitHistoryMessageSheet: View {
  enum Kind { case edit(String), squashParent(String), squashSelected([String]) }
  let kind: Kind
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    switch kind {
    case .edit(let oid):
      GitMessageSheet(title: "Edit Message of \(oid.prefix(7))", initial: git.commit(oid)?.message ?? "") { git.editMessage(oid, message: $0) }
    case .squashParent(let oid):
      let commit = git.commit(oid)
      let parent = commit?.parents.first.flatMap { git.commit($0) }
      GitMessageSheet(title: "Squash into Parent", initial: [parent?.message, commit?.message].compactMap { $0 }.joined(separator: "\n\n")) {
        git.squashParent(oid, message: $0)
      }
    case .squashSelected(let oids):
      let ordered = oids.sorted { (app.engine.gitHistoryIndex(git.activeTab, oid: $0) ?? 0) > (app.engine.gitHistoryIndex(git.activeTab, oid: $1) ?? 0) }
      GitMessageSheet(title: "Squash \(oids.count) Commits", initial: ordered.compactMap { git.commit($0)?.message }.joined(separator: "\n\n")) {
        git.squashSelected(oids, fixup: false, message: $0)
      }
    }
  }
}

// MARK: - Stash (spec 11)

struct GitStashSheet: View {
  @Environment(AppController.self) private var app
  @State private var message = ""
  @State private var untracked = true
  @State private var keepIndex = false
  @State private var stagedOnly = false

  var body: some View {
    var args = ["stash", "push"]
    if !message.isEmpty { args += ["-m", message] }
    if stagedOnly { args.append("--staged") } else {
      if untracked { args.append("--include-untracked") }
      if keepIndex { args.append("--keep-index") }
    }
    let steps = [GitStep(args)]
    return SheetFrame(title: "Stash") {
      TextField("Message", text: $message).textFieldStyle(.roundedBorder)
      Toggle("Only staged changes", isOn: $stagedOnly)
      Toggle("Include untracked files", isOn: $untracked).disabled(stagedOnly)
      Toggle("Keep staged changes in place", isOn: $keepIndex).disabled(stagedOnly)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Stash") {
        app.sheet = nil
        app.git.run("Stash", steps)
      }
      .keyboardShortcut(.defaultAction)
    }
    .onAppear {
      let repo = app.git.repo
      message = "On \(repo.branch.isEmpty ? "HEAD" : repo.branch): " + (app.git.headSubject.isEmpty ? "work in progress" : app.git.headSubject)
    }
  }
}

// MARK: - Pickers

/// A palette-like list over references (or a field for a commit), for commands that need a choice.
struct GitPickerSheet: View {
  let kind: GitPickKind
  @Environment(AppController.self) private var app
  @State private var query = ""
  @State private var selection = 0
  @FocusState private var focused: Bool

  var title: String {
    switch kind {
    case .checkout: return "Check Out"
    case .reference: return "Go to Reference"
    case .commit: return "Go to Commit"
    case .merge: return "Merge into \(app.git.repo.branch)"
    case .rebase: return "Rebase \(app.git.repo.branch) onto"
    case .planner: return "Plan a Rebase onto"
    case .upstream: return "Set Upstream of \(app.git.repo.branch)"
    case .deleteBranch: return "Delete Branch"
    }
  }

  var body: some View {
    let items = matches
    VStack(spacing: 0) {
      HStack {
        Image(systemName: kind == .commit ? "number" : "arrow.triangle.branch").foregroundStyle(.secondary)
        TextField(kind == .commit ? "A hash, or any revision git understands" : title, text: $query)
          .textFieldStyle(.plain).font(.title3)
          .focused($focused)
          .onSubmit { choose(items) }
          .onKeyPress(.downArrow) { selection = min(selection + 1, max(items.count - 1, 0)); return .handled }
          .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
          .onKeyPress(.escape) { app.sheet = nil; return .handled }
          .explainerAnchor("git.picker.field")
      }
      .padding(14)
      Divider()
      if kind != .commit {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.full) { index, ref in
              HStack {
                Image(systemName: ref.kind == .tag ? "tag" : ref.kind == .remote ? "cloud" : "arrow.triangle.branch").foregroundStyle(.secondary)
                Text(ref.name).fontWeight(ref.current ? .bold : .regular)
                Spacer()
                Text(ref.subject).foregroundStyle(.secondary).lineLimit(1)
              }
              .padding(.horizontal, 12).padding(.vertical, 5)
              .background(index == selection ? Color.accentColor.opacity(0.2) : .clear)
              .contentShape(Rectangle())
              .onTapGesture { selection = index; choose(items) }
              .explainerAnchor("git.picker.row[name=\(ref.name)]") { selection = index; choose(items) }
            }
          }
        }
        .frame(height: 320)
      }
    }
    .frame(width: 560)
    .onAppear { DispatchQueue.main.async { focused = true } }
    .onChange(of: query) { selection = 0 }
  }

  private var matches: [GitRef] {
    var refs = app.git.refs
    switch kind {
    case .checkout, .reference: break
    case .merge, .rebase, .planner: refs = refs.filter { !$0.current && $0.kind != .tag || $0.kind == .tag }
    case .upstream: refs = refs.filter { $0.kind == .remote }
    case .deleteBranch: refs = refs.filter { $0.kind == .branch && !$0.current }
    case .commit: return []
    }
    let words = query.lowercased().split(separator: " ")
    return refs.filter { ref in words.allSatisfy { ref.name.lowercased().contains($0) } }
      .sorted { a, b in
        if a.kind != b.kind { return a.kind == .branch || (a.kind == .remote && b.kind == .tag) }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
      }
  }

  private func choose(_ items: [GitRef]) {
    let git = app.git
    if kind == .commit {
      app.sheet = nil
      git.goToRevision(query.trimmingCharacters(in: .whitespaces))
      return
    }
    guard items.indices.contains(selection) else { return }
    let ref = items[selection]
    app.sheet = nil
    switch kind {
    case .checkout: git.checkout(ref)
    case .reference: git.reveal(oid: ref.target)
    case .merge: DispatchQueue.main.async { app.sheet = .git(.merge(ref: ref.name, label: ref.name)) }
    case .rebase: DispatchQueue.main.async { app.sheet = .git(.rebase(ref: ref.name, label: ref.name)) }
    case .planner: DispatchQueue.main.async { app.sheet = .git(.planner(base: ref.name, label: ref.name)) }
    case .upstream: git.run("Set Upstream", [GitStep(["branch", "--set-upstream-to=\(ref.name)", git.repo.branch])], refresh: 0)
    case .deleteBranch: git.deleteBranch(ref)
    case .commit: break
    }
  }
}
