import ExplainerKit
import FCKit
import SwiftUI

/// The Git view: repository tabs, banners, and the repository (or the start page).
struct GitView: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    VStack(spacing: 0) {
      if git.program.ready && git.program.usable {
        GitTabBar()
        if let notice = git.notice {
          GitBanner(kind: .info, text: notice)
        }
        Divider()
        if git.startPage || git.tabs.isEmpty {
          GitStartPage()
        } else if let tab = git.activeTabInfo {
          GitTabContent(tab: tab)
        } else {
          GitStartPage()
        }
      } else if git.program.ready {
        GitMissingProgram(program: git.program)
      } else {
        ProgressView("Looking for git…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .explainerAnchor("git.view")
  }
}

/// One repository tab's content: opening, failed, or the repository.
struct GitTabContent: View {
  let tab: GitTab
  @Environment(AppController.self) private var app

  var body: some View {
    switch tab.state {
    case .opening:
      ProgressView("Opening \(tab.title)…")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .failed:
      GitTabFailure(tab: tab)
    case .ready:
      GitRepositoryView()
    }
  }
}

struct GitTabFailure: View {
  let tab: GitTab
  @Environment(AppController.self) private var app

  var body: some View {
    ContentUnavailableView {
      Label(tab.errorKind == "untrusted" ? "Git doesn't trust this repository" : "Can't open \(tab.title)",
            systemImage: tab.errorKind == "untrusted" ? "lock.shield" : "exclamationmark.triangle")
    } description: {
      VStack(spacing: 6) {
        Text(tab.error)
        if tab.errorKind == "untrusted" {
          Text("Git refuses repositories that belong to another user. Trusting it adds the folder to your safe.directory setting, the same as `git config --global --add safe.directory`.")
            .font(.callout).foregroundStyle(.secondary)
        }
        Text(tab.path).font(.callout.monospaced()).foregroundStyle(.secondary)
      }
    } actions: {
      if tab.errorKind == "untrusted" {
        Button("Trust This Repository") { app.engine.gitTrust(tab.id) }
          .explainerAnchor("git.trust") { app.engine.gitTrust(tab.id) }
      }
      Button("Close") { app.git.close(tab.id) }
    }
  }
}

/// No usable git: what was searched and how to get one.
struct GitMissingProgram: View {
  let program: GitProgram
  @Environment(AppController.self) private var app

  var body: some View {
    ContentUnavailableView {
      Label("Git is needed", systemImage: "exclamationmark.triangle")
    } description: {
      VStack(spacing: 6) {
        Text(program.error)
        if !program.searched.isEmpty {
          Text("Looked in: \(program.searched)").font(.callout).foregroundStyle(.secondary)
        }
      }
    } actions: {
      Button("Install Command Line Tools") {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["--install"]
        try? process.run()
      }
      Button("Settings…") { app.openSettings(tab: .git) }
      Button("Look Again") { app.git.configure() }
    }
  }
}

/// Repository tabs, like a pane's tabs.
struct GitTabBar: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    HStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 2) {
          ForEach(git.tabs) { tab in
            GitTabButton(tab: tab, active: !git.startPage && tab.id == git.activeTab)
          }
          if git.startPage && !git.tabs.isEmpty {
            HStack(spacing: 4) {
              Image(systemName: "plus.rectangle.on.folder")
              Text("New Tab")
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
          }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
      }
      Button {
        git.startPage = true
      } label: {
        Image(systemName: "plus")
      }
      .buttonStyle(.borderless)
      .help("New Tab: open another repository")
      .padding(.trailing, 10)
      .explainerAnchor("git.tabs.new") { git.startPage = true }
    }
    .frame(height: 30)
    .explainerAnchor("git.tabs")
  }
}

struct GitTabButton: View {
  let tab: GitTab
  let active: Bool
  @Environment(AppController.self) private var app
  @State private var hovering = false
  @State private var dropTarget = false

  /// What a dragged tab carries: its id, marked so that other dragged text isn't taken for a tab.
  static func payload(_ id: UInt64) -> String { "file-commander-git-tab:\(id)" }
  static func tab(in payload: String) -> UInt64? {
    let prefix = "file-commander-git-tab:"
    return payload.hasPrefix(prefix) ? UInt64(payload.dropFirst(prefix.count)) : nil
  }

  var body: some View {
    HStack(spacing: 5) {
      if tab.state == .opening {
        ProgressView().controlSize(.mini)
      } else if tab.state == .failed {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).imageScale(.small)
      }
      Text(tab.title).lineLimit(1)
      if tab.changes {
        Circle().fill(Color.accentColor).frame(width: 6, height: 6).help("Uncommitted changes")
      }
      Button {
        app.git.close(tab.id)
      } label: {
        Image(systemName: "xmark").imageScale(.small)
      }
      .buttonStyle(.borderless)
      .opacity(hovering || active ? 1 : 0)
      .help("Close Tab")
    }
    .padding(.horizontal, 10).padding(.vertical, 4)
    .background(active ? Color.accentColor.opacity(0.18) : (hovering ? Color.secondary.opacity(0.08) : .clear),
                in: RoundedRectangle(cornerRadius: 6))
    .overlay {
      if dropTarget { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2) }
    }
    .contentShape(Rectangle())
    .onTapGesture { app.git.activate(tab.id) }
    // Drag a tab onto another to put it there.
    .draggable(GitTabButton.payload(tab.id))
    .dropDestination(for: String.self) { items, _ in
      guard let moved = items.first.flatMap(GitTabButton.tab(in:)), moved != tab.id else { return false }
      app.git.moveTab(moved, onto: tab.id)
      return true
    } isTargeted: { dropTarget = $0 }
    .onHover { hovering = $0 }
    .help([tab.path, tab.branch.isEmpty ? nil : "on \(tab.branch)"].compactMap { $0 }.joined(separator: "\n"))
    .contextMenu {
      Button("Close Tab") { app.git.close(tab.id) }
      Button("Show in Files") { app.git.showInFiles(tab.path) }
    }
    .explainerAnchor("git.tab[name=\(tab.title)]") { app.git.activate(tab.id) }
  }
}

/// A line under the tabs that says something about the repository's state.
struct GitBanner: View {
  enum Kind { case info, warning, danger }
  let kind: Kind
  let text: String
  var actions: [(String, () -> Void)] = []

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: kind == .info ? "info.circle" : "exclamationmark.triangle.fill")
        .foregroundStyle(kind == .info ? Color.accentColor : (kind == .warning ? .orange : .red))
      Text(text).lineLimit(2)
      Spacer()
      ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
        Button(action.0, action: action.1)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 6)
    .background((kind == .info ? Color.accentColor : (kind == .warning ? Color.orange : Color.red)).opacity(0.08))
  }
}

/// No repository shown: open one, or pick a recent one.
struct GitStartPage: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    VStack(alignment: .leading, spacing: 18) {
      Text("Git").font(.largeTitle.weight(.semibold))
      HStack(spacing: 10) {
        Button {
          git.chooseRepository()
        } label: {
          Label("Open Repository…", systemImage: "folder")
        }
        .explainerAnchor("git.start.open") { git.chooseRepository() }
        let pane = app.engine.focusedPane
        if pane.kind == .local, !pane.path.isEmpty {
          Button {
            git.open(pane.path)
          } label: {
            Label("Open \((pane.path as NSString).lastPathComponent)", systemImage: "arrow.down.right.square")
          }
          .help("The repository of the focused pane's folder")
          .explainerAnchor("git.start.focused") { git.open(pane.path) }
        }
      }
      if !git.recent.isEmpty {
        Text("Recent").font(.headline)
        List {
          ForEach(git.recent) { recent in
            HStack {
              Image(systemName: "folder").foregroundStyle(.secondary)
              VStack(alignment: .leading, spacing: 1) {
                Text(recent.name)
                Text(recent.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
              }
              Spacer()
              if !recent.exists {
                Button("Remove") { app.engine.gitForgetRecent(recent.path) }
              }
            }
            .opacity(recent.exists ? 1 : 0.5)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if recent.exists { git.open(recent.path) } }
            .onTapGesture { if recent.exists { git.open(recent.path) } }
            .explainerAnchor("git.start.recent[name=\(recent.name)]") { git.open(recent.path) }
          }
        }
        .listStyle(.inset)
        .frame(maxWidth: 640)
      }
      Spacer()
    }
    .padding(28)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .dropDestination(for: URL.self) { urls, _ in
      for url in urls { git.open(url.path) }
      return !urls.isEmpty
    }
    .explainerAnchor("git.start")
  }
}

/// The repository: banners, the three areas, the status strip (spec 3.2).
struct GitRepositoryView: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let repo = git.repo
    VStack(spacing: 0) {
      GitBanners()
      HSplitView {
        GitReferencesPanel()
          .frame(minWidth: 170, idealWidth: 230, maxWidth: 420)
          .background(SplitWidthsKeeper(widths: app.preferences.git.columnWidths["three"] ?? []) { widths in
            if app.preferences.git.columnWidths["three"] != widths { app.preferences.git.columnWidths["three"] = widths }
          })
        VStack(spacing: 0) {
          GitSearchField()
          GitHistoryTable()
            .explainerAnchor("git.history")
        }
        .frame(minWidth: 260, idealWidth: 430)
        GitDetailPane()
          .frame(minWidth: 340, idealWidth: 620)
      }
      GitStatusStrip()
    }
    .onAppear { git.restoreVisibility(); git.restoreView() }
    .onChange(of: repo.id) { git.restoreVisibility(); git.restoreView() }
  }

  static func summary(_ repo: GitRepo) -> String {
    if repo.changeCount == 0 { return "Clean" }
    var parts: [String] = []
    if repo.conflicted > 0 { parts.append("\(repo.conflicted) in conflict") }
    if repo.unstaged > 0 { parts.append("\(repo.unstaged) changed") }
    if repo.untracked > 0 { parts.append("\(repo.untracked) untracked") }
    if repo.staged > 0 { parts.append("\(repo.staged) staged") }
    return parts.joined(separator: ", ")
  }
}
