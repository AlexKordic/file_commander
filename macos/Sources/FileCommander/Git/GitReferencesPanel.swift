import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// The References panel (spec 9.1): branches, remotes, tags and stashes, with folders for names with "/".
struct GitReferencesPanel: View {
  @Environment(AppController.self) private var app
  @FocusState private var filterFocused: Bool

  var body: some View {
    let git = app.git
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
        TextField("Filter", text: Binding(get: { git.state.referencesFilter }, set: { git.state.referencesFilter = $0 }))
          .textFieldStyle(.plain)
          .focused($filterFocused)
          .explainerAnchor("git.refs.filter")
        if git.refs.contains(where: \.hidden) {
          Button("Show All") { git.showAll() }.buttonStyle(.link).font(.caption)
            .explainerAnchor("git.refs.show_all") { git.showAll() }
        }
      }
      .padding(.horizontal, 10).padding(.vertical, 6)
      Divider()
      List {
        let filter = git.state.referencesFilter
        let branches = git.refs.filter { $0.kind == .branch && GitReferencesPanel.matches($0.name, filter) }
        let remotes = git.refs.filter { $0.kind == .remote && GitReferencesPanel.matches($0.name, filter) }
        let tags = git.refs.filter { $0.kind == .tag && GitReferencesPanel.matches($0.name, filter) }
        let stashes = git.stashes.filter { GitReferencesPanel.matches($0.subject, filter) }
        GitRefSection(title: "Branches", key: "branches", refs: branches, strip: 0)
        GitRefSection(title: "Remotes", key: "remotes", refs: remotes, strip: 0)
        GitRefSection(title: "Tags", key: "tags", refs: tags, strip: 0, sortByDate: false)
        Section(isExpanded: expanded("stashes")) {
          ForEach(stashes) { stash in
            HStack {
              Image(systemName: "tray.and.arrow.down").foregroundStyle(.secondary)
              Text(stash.subject).lineLimit(1)
              Spacer()
              Text(GitFormat.date(stash.time)).font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { git.select(.commit(stash.oid)) }
            .contextMenu {
              Button("Apply") { git.applyStash(stash) }
              Button("Pop") { git.popStash(stash) }
              Button("New Branch from Stash…") { git.branchFromStash(stash) }
              let context: GitCommandContext = { var c = GitCommandContext(); c.stash = stash.name; c.commit = stash.oid; return c }()
              ForEach(git.customCommands(where: "stash", context)) { command in Button(command.title) { git.runCustom(command, context) } }
              Divider()
              Button("Drop…") { git.dropStash(stash) }
            }
            .explainerAnchor("git.stash[name=\(stash.name)]") { git.select(.commit(stash.oid)) }
          }
        } header: {
          sectionHeader("Stashes", count: git.stashes.count)
        }
        GitSubmodulesSection(expanded: expanded("submodules"), filter: filter)
        GitWorktreesSection(expanded: expanded("worktrees"), filter: filter)
      }
      .listStyle(.sidebar)
    }
    .onChange(of: git.focusReferencesFilter) { filterFocused = true }
    .explainerAnchor("git.refs")
  }

  static func matches(_ name: String, _ filter: String) -> Bool {
    let words = filter.lowercased().split(separator: " ")
    guard !words.isEmpty else { return true }
    let lower = name.lowercased()
    return words.allSatisfy { lower.contains($0) }
  }

  private func expanded(_ key: String) -> Binding<Bool> {
    Binding(get: { !app.git.state.foldedFolders.contains("section:" + key) }, set: { open in
      if open { app.git.state.foldedFolders.remove("section:" + key) } else { app.git.state.foldedFolders.insert("section:" + key) }
    })
  }

  private func sectionHeader(_ title: String, count: Int) -> some View {
    HStack {
      Text(title)
      Text("\(count)").foregroundStyle(.secondary)
    }
    .explainerAnchor("git.refs.section[name=\(title)]")
  }
}

/// One section of references, as folders and rows.
struct GitRefSection: View {
  let title: String
  let key: String
  let refs: [GitRef]
  let strip: Int
  var sortByDate = false
  @Environment(AppController.self) private var app

  var body: some View {
    Section(isExpanded: expanded) {
      ForEach(GitRefNode.tree(refs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, current: currentFolders)) { node in
        GitRefNodeView(node: node, depth: 0)
      }
    } header: {
      HStack {
        Text(title)
        Text("\(refs.count)").foregroundStyle(.secondary)
      }
      .explainerAnchor("git.refs.section[name=\(title)]")
    }
  }

  private var currentFolders: Set<String> {
    guard let current = refs.first(where: \.current) else { return [] }
    var out = Set<String>()
    var parts = current.name.split(separator: "/").map(String.init)
    parts.removeLast()
    var path = ""
    for part in parts {
      path = path.isEmpty ? part : path + "/" + part
      out.insert(path)
    }
    return out
  }

  private var expanded: Binding<Bool> {
    Binding(get: { !app.git.state.foldedFolders.contains("section:" + key) }, set: { open in
      if open { app.git.state.foldedFolders.remove("section:" + key) } else { app.git.state.foldedFolders.insert("section:" + key) }
    })
  }
}

/// A folder or a reference in the tree of names.
struct GitRefNode: Identifiable {
  var id: String
  var name: String
  var ref: GitRef?
  var children: [GitRefNode] = []
  var containsCurrent = false

  static func tree(_ refs: [GitRef], current: Set<String>) -> [GitRefNode] {
    var root: [GitRefNode] = []
    for ref in refs {
      let parts = ref.name.split(separator: "/").map(String.init)
      insert(ref, parts: parts[...], into: &root, prefix: "", current: current)
    }
    return root
  }

  private static func insert(_ ref: GitRef, parts: ArraySlice<String>, into nodes: inout [GitRefNode], prefix: String, current: Set<String>) {
    guard let first = parts.first else { return }
    let path = prefix.isEmpty ? first : prefix + "/" + first
    if parts.count == 1 {
      nodes.append(GitRefNode(id: ref.full, name: first, ref: ref))
      return
    }
    if let index = nodes.firstIndex(where: { $0.ref == nil && $0.name == first }) {
      insert(ref, parts: parts.dropFirst(), into: &nodes[index].children, prefix: path, current: current)
    } else {
      var folder = GitRefNode(id: "folder:" + (ref.kind == .remote ? "r/" : ref.kind == .tag ? "t/" : "b/") + path, name: first)
      folder.containsCurrent = current.contains(path)
      insert(ref, parts: parts.dropFirst(), into: &folder.children, prefix: path, current: current)
      nodes.append(folder)
    }
  }
}

struct GitRefNodeView: View {
  let node: GitRefNode
  let depth: Int
  @Environment(AppController.self) private var app

  var body: some View {
    if let ref = node.ref {
      GitRefRow(ref: ref)
    } else {
      DisclosureGroup(isExpanded: Binding(get: { !app.git.state.foldedFolders.contains(node.id) }, set: { open in
        if open { app.git.state.foldedFolders.remove(node.id) } else { app.git.state.foldedFolders.insert(node.id) }
      })) {
        ForEach(node.children) { child in GitRefNodeView(node: child, depth: depth + 1) }
      } label: {
        let isRemote = node.id.hasPrefix("folder:r/") && depth == 0
        Label(node.name, systemImage: isRemote ? "cloud" : "folder")
          .foregroundStyle(node.containsCurrent ? Color.accentColor : .primary)
          .contextMenu {
            if isRemote {
              Button("Fetch \(node.name)") { app.git.run("Fetch", [GitStep(["fetch", "--progress", "--prune", node.name], prompt: true)]) }
              Button("Edit…") { app.sheet = .git(.editRemote(node.name)) }
              Button("Copy URL") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(app.git.config("remote.\(node.name).url"), forType: .string)
              }
              Divider()
              Button("Remove…") { app.git.removeRemote(node.name) }
            } else {
              Button("New Branch in \(node.name)…") { app.sheet = .git(.newBranch(start: "HEAD", label: app.git.repo.branch, prefix: node.name)) }
            }
          }
      }
    }
  }
}

/// A branch, remote branch or tag: name, ahead and behind, the eye that hides it from the graph.
struct GitRefRow: View {
  let ref: GitRef
  @Environment(AppController.self) private var app
  @State private var hovering = false

  var body: some View {
    let git = app.git
    HStack(spacing: 5) {
      Image(systemName: ref.kind == .tag ? "tag" : ref.current ? "checkmark.circle.fill" : "arrow.triangle.branch")
        .foregroundStyle(ref.current ? app.theme.color("git.ref.current") : .secondary)
        .imageScale(.small)
      Text((ref.name as NSString).lastPathComponent)
        .fontWeight(ref.current ? .bold : .regular)
        .lineLimit(1)
      if ref.gone {
        Text("upstream gone").font(.caption2).foregroundStyle(app.theme.color("git.ref.gone"))
      }
      Spacer(minLength: 4)
      if ref.ahead > 0 { Text("↑\(ref.ahead)").font(.caption.monospacedDigit()).foregroundStyle(app.theme.color("git.ref.ahead")) }
      if ref.behind > 0 { Text("↓\(ref.behind)").font(.caption.monospacedDigit()).foregroundStyle(app.theme.color("git.ref.behind")) }
      if hovering || ref.hidden {
        Button {
          git.setHidden(ref, !ref.hidden)
        } label: {
          Image(systemName: ref.hidden ? "eye.slash" : "eye")
        }
        .buttonStyle(.borderless)
        .help(ref.hidden ? "Show in the graph" : "Hide from the graph")
      }
    }
    .opacity(ref.hidden || ref.gone ? 0.5 : 1)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture { git.reveal(oid: ref.target) }
    .help(GitRefRow.tooltip(ref))
    .onTapGesture(count: 2) { git.checkout(ref) }
    .contextMenu {
      if !ref.current { Button(ref.kind == .remote ? "Check Out as Local Branch" : ref.kind == .tag ? "Check Out (Detached)" : "Check Out") { git.checkout(ref) } }
      Button("New Branch from \(ref.name)…") { app.sheet = .git(.newBranch(start: ref.name, label: ref.name, prefix: "")) }
      Button("Search Commits on This \(ref.kind == .tag ? "Tag" : "Branch")") { git.searchBranch(ref.name) }
      if !ref.current && !git.repo.branch.isEmpty {
        Button("Merge into \(git.repo.branch)…") { app.sheet = .git(.merge(ref: ref.name, label: ref.name)) }
        Button("Rebase \(git.repo.branch) onto This…") { app.sheet = .git(.rebase(ref: ref.name, label: ref.name)) }
      }
      if ref.kind == .branch, let w = git.workflow, let k = w.kind(of: ref.name) {
        Divider()
        Button("Finish \(k.kind.capitalized)…") { app.sheet = .git(.workflowFinish(ref.name)) }
        if ref.upstream.isEmpty { Button("Publish") { git.publishWorkflowBranch(ref.name) } }
        Button("Rebase on \(w.base(k.kind))") { git.rebaseWorkflowBranch(ref.name) }
        Divider()
      }
      if ref.kind == .branch {
        Button("Rename…") { app.sheet = .git(.renameBranch(ref.name)) }
        if !ref.current { Button("Delete…") { git.deleteBranch(ref) } }
        if ref.current { Button("Set Upstream…") { app.sheet = .git(.pick(.upstream)) } }
        if !ref.upstream.isEmpty { Button("Remove Upstream") { git.run("Remove Upstream", [GitStep(["branch", "--unset-upstream", ref.name])]) } }
      }
      if ref.kind == .remote { Button("Delete on Remote…") { git.deleteBranch(ref) } }
      if ref.kind == .tag {
        Button("Delete…") { git.deleteTag(ref) }
        ForEach(git.remoteNames, id: \.self) { remote in
          Button("Push to \(remote)") { git.run("Push Tag", [GitStep(["push", "--progress", remote, "refs/tags/\(ref.name)"], prompt: true)]) }
        }
      }
      let context: GitCommandContext = {
        var c = GitCommandContext()
        c.ref = ref.name
        c.commit = ref.target
        if ref.kind == .tag { c.tag = ref.name }
        if ref.kind == .remote { c.remote = ref.remote }
        return c
      }()
      let custom = git.customCommands(where: ref.kind == .tag ? "tag" : ref.kind == .remote ? "remote_branch" : "branch", context)
      if !custom.isEmpty {
        Divider()
        ForEach(custom) { command in Button(command.title) { git.runCustom(command, context) } }
      }
      Divider()
      Button(ref.hidden ? "Show in Graph" : "Hide from Graph") { git.setHidden(ref, !ref.hidden) }
      Button("Show Only This") { git.showOnly(ref) }
      Button("Show All") { git.showAll() }
      Divider()
      Button("Copy Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(ref.name, forType: .string) }
    }
    .explainerAnchor("git.ref[name=\(ref.name)]") { git.reveal(oid: ref.target) }
  }

  static func tooltip(_ ref: GitRef) -> String {
    var lines = [ref.name]
    if !ref.subject.isEmpty { lines.append(ref.subject) }
    if !ref.upstream.isEmpty { lines.append("tracks \(ref.upstream)" + (ref.gone ? " (gone)" : "")) }
    if !ref.worktree.isEmpty { lines.append("checked out in \(ref.worktree)") }
    return lines.joined(separator: "\n")
  }
}
