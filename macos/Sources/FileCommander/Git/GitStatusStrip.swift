import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// The status strip at the bottom of the Git view (spec 18.1): the running command, or the repository's state.
struct GitStatusStrip: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let repo = git.repo
    HStack(spacing: 10) {
      if git.progress.present {
        ProgressView().controlSize(.small)
        Text(git.progress.name).fontWeight(.medium)
        Text(git.progress.progress).lineLimit(1).truncationMode(.middle).monospacedDigit()
        Button("Cancel") { git.cancelRunning() }.buttonStyle(.link)
          .explainerAnchor("git.status.cancel") { git.cancelRunning() }
      } else if repo.busy || git.running != nil {
        ProgressView().controlSize(.small)
        Text(git.running ?? "Working…").lineLimit(1)
      } else if let last = git.lastResult {
        Image(systemName: last.ok ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(last.ok ? Color.secondary : Color.orange)
        Text(last.text).lineLimit(1)
        if git.lastUndoable, let target = git.undoTarget {
          Button("Undo") { git.undo() }.buttonStyle(.link)
            .help("Undo \(target.name)")
            .explainerAnchor("git.status.undo") { git.undo() }
        }
      } else {
        Text(GitStatusStrip.summary(repo, history: git.history)).lineLimit(1)
      }
      Spacer()
      if git.history.loading {
        Text("Reading history… \(git.history.count)").monospacedDigit()
      } else if git.history.truncated {
        Text("First \(git.history.count) commits").monospacedDigit()
      }
      Button {
        app.run("git_command_log")
      } label: {
        Label("Command Log", systemImage: "terminal")
      }
      .buttonStyle(.borderless)
      .help("The git commands File Commander ran")
      .explainerAnchor("git.status.log") { app.run("git_command_log") }
    }
    .font(app.theme.font("git.status_strip"))
    .foregroundStyle(app.theme.color("git.status_strip"))
    .padding(.horizontal, 12).padding(.vertical, 5)
    .background(Color(nsColor: .windowBackgroundColor))
    .overlay(alignment: .top) { Divider() }
    .popover(isPresented: Binding(get: { git.logShown }, set: { git.logShown = $0 }), arrowEdge: .top) {
      GitCommandLogView().frame(width: 760, height: 420)
    }
    .explainerAnchor("git.status")
  }

  static func summary(_ repo: GitRepo, history: GitHistoryState) -> String {
    var parts: [String] = []
    if repo.detached { parts.append("detached at \(repo.headOID.prefix(7))") } else if !repo.branch.isEmpty { parts.append("on \(repo.branch)") }
    if repo.ahead > 0 || repo.behind > 0 { parts.append("↑\(repo.ahead) ↓\(repo.behind) against \(repo.upstream)") }
    parts.append(GitRepositoryView.summary(repo).lowercased())
    return parts.joined(separator: " · ")
  }
}

/// The command log (spec 18.2): what File Commander ran, newest first.
struct GitCommandLogView: View {
  @Environment(AppController.self) private var app
  @State private var reads = false
  @State private var selection: UInt64?

  var body: some View {
    let git = app.git
    let entries = git.log(reads: reads)
    VStack(spacing: 0) {
      HStack {
        Picker("", selection: Binding(get: { git.logTab }, set: { git.logTab = $0 })) {
          Text("Command Log").tag(0)
          Text("Recent Actions").tag(1)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        Spacer()
        if git.logTab == 0 { Toggle("Show Reads", isOn: $reads).toggleStyle(.checkbox) }
      }
      .padding(10)
      Divider()
      if git.logTab == 1 {
        GitRecentActionsView()
      } else {
      HSplitView {
        List(entries, selection: $selection) { entry in
          VStack(alignment: .leading, spacing: 2) {
            HStack {
              Image(systemName: entry.running ? "clock" : entry.succeeded ? "checkmark.circle" : "xmark.octagon")
                .foregroundStyle(entry.running ? Color.secondary : entry.succeeded ? Color.green : Color.red)
              Text(entry.purpose.isEmpty ? "git" : entry.purpose).fontWeight(.medium)
              Spacer()
              Text(String(format: "%.0f ms", entry.milliseconds)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(entry.command).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
          }
          .tag(entry.id)
        }
        .frame(minWidth: 300)
        ScrollView {
          if let entry = entries.first(where: { $0.id == selection }) ?? entries.first {
            VStack(alignment: .leading, spacing: 8) {
              Text(entry.command).font(.callout.monospaced()).textSelection(.enabled)
              Text("in \(entry.folder) · exit \(entry.exitCode)\(entry.cancelled ? " · cancelled" : "")").font(.caption).foregroundStyle(.secondary)
              HStack {
                Button("Copy Command") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.command, forType: .string) }
                Button("Copy Output") {
                  NSPasteboard.general.clearContents(); NSPasteboard.general.setString(entry.output + entry.errors, forType: .string)
                }
              }
              if !entry.output.isEmpty { Text(entry.output).font(.caption.monospaced()).textSelection(.enabled) }
              if !entry.errors.isEmpty { Text(entry.errors).font(.caption.monospaced()).foregroundStyle(.red).textSelection(.enabled) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .frame(minWidth: 300)
      }
      }
    }
    .explainerAnchor("git.log")
  }
}

/// Banners between the tabs and the three areas (spec 3.5).
struct GitBanners: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let repo = app.git.repo
    VStack(spacing: 0) {
      if !repo.operation.isEmpty {
        let git = app.git
        var actions: [(String, () -> Void)] = []
        let _ = {
          if git.editingContents {
            actions.append(("Save Changes", { git.saveEditedContents() }))
            actions.append(("Cancel Editing", { git.cancelEditingContents() }))
          } else if repo.operation != "bisect" {
            actions.append((repo.operation == "merge" ? "Commit Merge" : "Continue", { git.continueOperation() }))
            if ["rebase", "cherry-pick", "revert", "am"].contains(repo.operation) { actions.append(("Skip", { git.skipOperation() })) }
            actions.append(("Abort", { git.abortOperation() }))
          } else {
            actions.append(("End Bisect", { git.continueOperation() }))
          }
        }()
        let _ = { if repo.operation == "rebase" && !repo.operationDone.isEmpty { actions.insert((git.showRebaseSteps ? "Hide Steps" : "Steps", { git.showRebaseSteps.toggle() }), at: 0) } }()
        GitBanner(kind: .warning, text: git.editingContents ? "Editing “\(git.commit(repo.operationIncoming)?.subject ?? String(repo.operationIncoming.prefix(7)))”: its changes are staged; stage, unstage and edit, then Save Changes" : GitBanners.operationText(git), actions: actions)
          .explainerAnchor("git.banner.operation")
        if git.showRebaseSteps && repo.operation == "rebase" {
          GitRebaseSteps(done: repo.operationDone, todo: repo.operationTodo)
        }
        Divider()
      }
      if app.git.usesLFS && app.git.hasLFSProgram == false && !app.git.lfsBannerDismissed.contains(repo.path) {
        GitBanner(kind: .warning, text: "This repository stores large files with Git LFS, but git-lfs isn't installed: those files show as small pointer files.",
                  actions: [("Dismiss", { app.git.lfsBannerDismissed.insert(repo.path) })])
        Divider()
      }
      let moved = app.git.submodules.filter(\.moved)
      if !moved.isEmpty && repo.operation.isEmpty {
        GitBanner(kind: .info, text: moved.count == 1 ? "The submodule \(moved[0].path) is not at the commit this repository records."
                                                     : "\(moved.count) submodules are not at the commits this repository records.",
                  actions: [("Update Submodules", { app.git.updateSubmodule(nil) })])
          .explainerAnchor("git.banner.submodules")
        Divider()
      }
      if repo.detached && !repo.unborn {
        GitBanner(kind: .info, text: "HEAD is detached at \(repo.headOID.prefix(7)): new commits here are on no branch.")
        Divider()
      }
      if repo.upstreamGone {
        GitBanner(kind: .info, text: "The upstream of \(repo.branch), \(repo.upstream), no longer exists.")
        Divider()
      }
    }
  }

  static func operationText(_ repo: GitRepo) -> String {
    let conflicts = repo.conflicted == 1 ? "; 1 file in conflict" : repo.conflicted > 1 ? "; \(repo.conflicted) files in conflict" : ""
    switch repo.operation {
    case "rebase":
      let step = repo.operationTotal > 0 ? ": commit \(repo.operationStep) of \(repo.operationTotal)" : ""
      return "Rebasing\(step)" + conflicts
    case "merge": return "Merging" + (conflicts.isEmpty ? "; ready to commit" : conflicts)
    case "cherry-pick": return "Cherry-picking" + conflicts
    case "revert": return "Reverting" + conflicts
    case "am": return "Applying patches"
    case "bisect": return "A bisect is in progress"
    default: return repo.operation
    }
  }

  /// The banner in words (spec 13.1): what, with which names, where it stands, and why it stopped.
  static func operationText(_ git: GitController) -> String {
    let repo = git.repo
    let sides = git.sideNames
    let conflicts = repo.conflicted == 1 ? "; 1 file in conflict" : repo.conflicted > 1 ? "; \(repo.conflicted) files in conflict" : ""
    let subject = git.commit(repo.operationIncoming).map { " “\($0.subject)”" } ?? ""
    switch repo.operation {
    case "rebase":
      let step = repo.operationTotal > 0 ? ": commit \(repo.operationStep) of \(repo.operationTotal)" : ""
      let why: String
      switch repo.operationStop {
      case "edit": why = conflicts.isEmpty ? "; stopped to edit it" : ""
      case "break": why = "; paused as planned"
      case "exec": why = "; a command of the plan failed"
      default: why = conflicts.isEmpty ? "; stopped (a hook, or a commit that became empty)" : ""
      }
      return "Rebasing \(sides.theirs) onto \(sides.ours)\(step)\(repo.operationStop == "break" ? "" : subject)" + conflicts + why
    case "merge": return "Merging \(sides.theirs) into \(sides.ours)" + (conflicts.isEmpty ? "; ready to commit" : conflicts)
    case "cherry-pick": return "Cherry-picking\(subject) onto \(sides.ours)" + (conflicts.isEmpty ? "; ready to continue" : conflicts)
    case "revert": return "Reverting\(subject)" + (conflicts.isEmpty ? "; ready to continue" : conflicts)
    default: return operationText(repo)
    }
  }
}

/// Git's part of the toolbar (spec 3.1): the branch, Fetch, Pull and Push with their counts.
struct GitToolbar: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let repo = git.repo
    Button {
      app.run("git_checkout")
    } label: {
      Label(repo.detached ? "detached" : (repo.branch.isEmpty ? "no branch" : repo.branch), systemImage: "arrow.triangle.branch")
        .labelStyle(.titleAndIcon)
    }
    .help("Check out another branch")
    .explainerAnchor("toolbar.git.branch") { app.run("git_checkout") }
    Button {
      if NSEvent.modifierFlags.contains(.option) { app.run("git_fetch_options") } else { app.run("git_fetch") }
    } label: {
      Label("Fetch", systemImage: "arrow.triangle.2.circlepath")
    }
    .help("Fetch every remote (⌥ for options)")
    .explainerAnchor("toolbar.git.fetch") { app.run("git_fetch") }
    Button {
      if NSEvent.modifierFlags.contains(.option) { app.run("git_pull_options") } else { app.run("git_pull") }
    } label: {
      Label(repo.behind > 0 ? "Pull \(repo.behind)" : "Pull", systemImage: "arrow.down.circle")
    }
    .help(repo.hasUpstream ? "Pull from \(repo.upstream) (⌥ for options)" : "Pull… (no upstream yet)")
    .explainerAnchor("toolbar.git.pull") { app.run("git_pull") }
    Button {
      if NSEvent.modifierFlags.contains(.option) { app.run("git_push_options") } else { app.run("git_push") }
    } label: {
      Label(repo.ahead > 0 ? "Push \(repo.ahead)" : "Push", systemImage: "arrow.up.circle")
    }
    .help(repo.hasUpstream ? "Push to \(repo.upstream) (⌥ for options)" : "Push… (no upstream yet)")
    .explainerAnchor("toolbar.git.push") { app.run("git_push") }
  }
}

/// A rebase's steps under its banner (spec 13.1): those done, the current one, and those to come.
struct GitRebaseSteps: View {
  let done: [String]
  let todo: [String]

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(Array(done.enumerated()), id: \.offset) { index, line in
          row(line, mark: index == done.count - 1 ? "arrowtriangle.right.fill" : "checkmark", style: index == done.count - 1 ? .primary : .secondary)
        }
        ForEach(Array(todo.enumerated()), id: \.offset) { _, line in row(line, mark: "circle", style: .secondary) }
      }
      .padding(.horizontal, 14).padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxHeight: 140)
    .background(Color.orange.opacity(0.05))
  }

  private func row(_ line: String, mark: String, style: HierarchicalShapeStyle) -> some View {
    let words = line.split(separator: " ", maxSplits: 2).map(String.init)
    return HStack(spacing: 6) {
      Image(systemName: mark).font(.caption2).foregroundStyle(style).frame(width: 12)
      Text(words.first ?? "").font(.caption.monospaced()).foregroundStyle(style).frame(width: 52, alignment: .leading)
      if words.count > 1 { Text(String(words[1].prefix(7))).font(.caption.monospaced()).foregroundStyle(.secondary) }
      if words.count > 2 { Text(words[2]).font(.caption).foregroundStyle(style).lineLimit(1) }
    }
  }
}
