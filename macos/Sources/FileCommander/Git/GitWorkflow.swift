import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// The branch workflow ("git flow", spec 16.5), with the keys the git-flow extension uses, so that a repository set up
/// by either works with both.
struct GitWorkflow: Equatable {
  var main = "main", develop = "develop"
  var prefixes: [String: String] = ["feature": "feature/", "bugfix": "bugfix/", "release": "release/", "hotfix": "hotfix/", "support": "support/"]
  var versionTag = ""

  static let kinds = ["feature", "bugfix", "release", "hotfix", "support"]

  /// Where a kind of branch starts.
  func base(_ kind: String) -> String { kind == "hotfix" || kind == "support" ? main : develop }

  /// The kind and the short name of a branch, when it has one of the prefixes.
  func kind(of branch: String) -> (kind: String, name: String)? {
    for kind in GitWorkflow.kinds {
      if let prefix = prefixes[kind], !prefix.isEmpty, branch.hasPrefix(prefix) { return (kind, String(branch.dropFirst(prefix.count))) }
    }
    return nil
  }
}

extension GitController {
  /// The repository's workflow, or nil when none is set up.
  /// Read from the repository's configuration table, which is current after every change.
  var workflow: GitWorkflow? {
    _ = tick
    let main = config("gitflow.branch.master"), develop = config("gitflow.branch.develop")
    guard !main.isEmpty, !develop.isEmpty else { return nil }
    var w = GitWorkflow(main: main, develop: develop)
    for kind in GitWorkflow.kinds {
      let prefix = config("gitflow.prefix.\(kind)")
      if !prefix.isEmpty { w.prefixes[kind] = prefix }
    }
    w.versionTag = config("gitflow.prefix.versiontag")
    return w
  }

  /// The workflow's commands show only where one is set up (spec 16.5).
  static let workflowCommands: Set<String> = ["git_flow_start", "git_flow_finish", "git_flow_publish", "git_flow_rebase"]
  func workflowHidden(_ id: String) -> Bool { GitController.workflowCommands.contains(id) && workflow == nil }

  func publishWorkflowBranch(_ branch: String) {
    let remote = remoteNames.contains("origin") ? "origin" : remoteNames.first ?? ""
    guard !remote.isEmpty else { app?.flash("Add a remote first"); return }
    run("Publish", [GitStep(["push", "--progress", "--set-upstream", remote, branch], prompt: true)])
  }

  func rebaseWorkflowBranch(_ branch: String) {
    guard let w = workflow, let k = w.kind(of: branch) else { return }
    if branch != repo.branch {
      run("Rebase on \(w.base(k.kind))", [GitStep(["rebase", w.base(k.kind), branch], prompt: true)])
    } else {
      run("Rebase on \(w.base(k.kind))", [GitStep(["rebase", w.base(k.kind)], prompt: true)])
    }
  }
}

/// Set Up Branch Workflow…: the long-lived branches and the prefixes, written to the repository's configuration.
struct GitWorkflowSetupSheet: View {
  @Environment(AppController.self) private var app
  @State private var w = GitWorkflow()
  @State private var loaded = false

  var body: some View {
    let git = app.git
    let branches = Set(git.refs.filter { $0.kind == .branch }.map(\.name))
    var steps: [GitStep] = [GitStep(["config", "gitflow.branch.master", w.main]), GitStep(["config", "gitflow.branch.develop", w.develop])]
    for kind in GitWorkflow.kinds { steps.append(GitStep(["config", "gitflow.prefix.\(kind)", w.prefixes[kind] ?? ""])) }
    steps.append(GitStep(["config", "gitflow.prefix.versiontag", w.versionTag]))
    if !branches.contains(w.develop) && branches.contains(w.main) { steps.append(GitStep(["branch", w.develop, w.main])) }
    return SheetFrame(title: "Set Up Branch Workflow", subtitle: "Long-lived main and develop branches; short-lived ones by prefix. The git-flow extension reads the same settings.") {
      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
        GridRow { Text("Releases on"); TextField("main", text: $w.main).textFieldStyle(.roundedBorder) }
        GridRow { Text("Development on"); TextField("develop", text: $w.develop).textFieldStyle(.roundedBorder) }
        ForEach(GitWorkflow.kinds, id: \.self) { kind in
          GridRow {
            Text(kind.capitalized + " prefix")
            TextField(kind + "/", text: Binding(get: { w.prefixes[kind] ?? "" }, set: { w.prefixes[kind] = $0 })).textFieldStyle(.roundedBorder)
          }
        }
        GridRow { Text("Version tag prefix"); TextField("v", text: $w.versionTag).textFieldStyle(.roundedBorder) }
      }
      if !branches.contains(w.main) { Text("\(w.main) doesn't exist yet").foregroundStyle(.orange).font(.callout) }
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Set Up") {
        app.sheet = nil
        git.run("Set Up Branch Workflow", steps)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(w.main.isEmpty || w.develop.isEmpty || w.main == w.develop)
      .explainerAnchor("git.sheet.ok") {
        app.sheet = nil
        git.run("Set Up Branch Workflow", steps)
      }
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      if let existing = git.workflow { w = existing } else if !branches.contains("main"), branches.contains("master") { w.main = "master" }
    }
  }
}

/// Start…: a branch of a kind, from the right base.
struct GitWorkflowStartSheet: View {
  @Environment(AppController.self) private var app
  @State private var kind = "feature"
  @State private var name = ""
  @FocusState private var focused: Bool

  var body: some View {
    let git = app.git
    let w = git.workflow ?? GitWorkflow()
    let branch = (w.prefixes[kind] ?? "") + name
    let steps = [GitStep(["switch", "-c", branch, w.base(kind)])]
    return SheetFrame(title: "Start a Branch") {
      Picker("Kind", selection: $kind) { ForEach(GitWorkflow.kinds, id: \.self) { Text($0.capitalized).tag($0) } }
        .pickerStyle(.segmented)
      TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused)
      Text("\(branch.isEmpty ? "—" : branch), from \(w.base(kind))").foregroundStyle(.secondary).font(.callout)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Start") {
        app.sheet = nil
        git.run("Start \(kind.capitalized)", steps)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
      .explainerAnchor("git.sheet.ok") {
        guard !name.isEmpty else { return }
        app.sheet = nil
        git.run("Start \(kind.capitalized)", steps)
      }
    }
    .onAppear { DispatchQueue.main.async { focused = true } }
  }
}

/// Finish…: merged where the scheme says, tagged for a release or a hotfix, then deleted; every step optional and shown.
struct GitWorkflowFinishSheet: View {
  let branch: String
  @Environment(AppController.self) private var app
  @State private var intoMain = true
  @State private var intoDevelop = true
  @State private var tag = true
  @State private var tagName = ""
  @State private var delete = true
  @State private var deleteRemote = false
  @State private var loaded = false

  var body: some View {
    let git = app.git
    let w = git.workflow ?? GitWorkflow()
    let kind = w.kind(of: branch)?.kind ?? "feature"
    let release = kind == "release" || kind == "hotfix"
    let upstream = git.refs.first { $0.kind == .branch && $0.name == branch }?.upstream ?? ""
    let steps = finishSteps(w, kind: kind, release: release, upstream: upstream)
    return SheetFrame(title: "Finish \(branch)", width: 600) {
      if release {
        Toggle("Merge into \(w.main)", isOn: $intoMain)
        HStack {
          Toggle("Tag it", isOn: $tag).disabled(!intoMain)
          TextField("Tag", text: $tagName).textFieldStyle(.roundedBorder).disabled(!tag || !intoMain)
        }
      }
      Toggle("Merge into \(w.develop)", isOn: $intoDevelop)
      Toggle("Delete \(branch)", isOn: $delete)
      if !upstream.isEmpty { Toggle("Delete it on the remote too (\(upstream))", isOn: $deleteRemote).disabled(!delete) }
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Finish") {
        app.sheet = nil
        git.run("Finish \(branch)", steps)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(steps.isEmpty)
      .explainerAnchor("git.sheet.ok") {
        app.sheet = nil
        git.run("Finish \(branch)", steps)
      }
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      intoMain = release
      tagName = w.versionTag + (w.kind(of: branch)?.name ?? "")
    }
  }

  private func finishSteps(_ w: GitWorkflow, kind: String, release: Bool, upstream: String) -> [GitStep] {
    var steps: [GitStep] = []
    let message = { (target: String) in "Merge branch '\(branch)' into \(target)" }
    if release && intoMain {
      steps += [GitStep(["switch", w.main]), GitStep(["merge", "--no-ff", "-m", message(w.main), branch])]
      if tag && !tagName.isEmpty { steps.append(GitStep(["tag", "-a", "-m", "\(kind.capitalized) \(tagName)", tagName])) }
    }
    if intoDevelop { steps += [GitStep(["switch", w.develop]), GitStep(["merge", "--no-ff", "-m", message(w.develop), branch])] }
    if delete && (intoDevelop || (release && intoMain)) {
      steps.append(GitStep(["branch", "-d", branch]))
      if deleteRemote, let slash = upstream.firstIndex(of: "/") {
        steps.append(GitStep(["push", String(upstream[..<slash]), "--delete", String(upstream[upstream.index(after: slash)...])], prompt: true))
      }
    }
    return steps
  }
}
