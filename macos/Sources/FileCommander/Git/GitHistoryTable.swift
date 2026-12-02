import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// The History list (spec 5): the working tree row, then the commits with their graph.
/// An NSTableView for speed and keyboard behavior; rows are fetched from the engine as they scroll into view.
struct GitHistoryTable: NSViewRepresentable {
  @Environment(AppController.self) private var app

  func makeCoordinator() -> Coordinator { Coordinator(app: app) }

  func makeNSView(context: Context) -> NSScrollView {
    let table = GitHistoryTableView()
    table.headerView = nil
    table.style = .plain
    table.rowSizeStyle = .custom
    table.intercellSpacing = .zero
    table.allowsMultipleSelection = true
    table.allowsEmptySelection = true
    table.usesAlternatingRowBackgroundColors = false
    table.backgroundColor = .controlBackgroundColor
    table.focusRingType = .none
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("commit"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    table.target = context.coordinator
    table.doubleAction = #selector(Coordinator.open(_:))
    table.menu = context.coordinator.contextMenu
    context.coordinator.table = table
    table.coordinator = context.coordinator
    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = true
    app.git.historyTable = table
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.update()
  }

  @MainActor
  final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let app: AppController
    weak var table: GitHistoryTableView?
    private var rows: [Int: GitHistoryRow] = [:]
    private var generation: UInt64 = .max
    private var searchRevision: UInt64 = .max
    private var labelsKey = ""
    private var searching = false
    private var tab: UInt64 = 0
    private var count = 0
    private var applyingSelection = false
    private var lastSelection: GitController.Selection?
    let contextMenu = NSMenu()

    init(app: AppController) {
      self.app = app
      super.init()
      contextMenu.delegate = self
    }

    var git: GitController { app.git }
    var hasWorkingTree: Bool { !git.repo.bare && !searching }
    var offset: Int { hasWorkingTree ? 1 : 0 }

    /// A commit's row in the list: in the results while searching, else in the History list.
    private func index(of oid: String) -> Int? {
      searching ? app.engine.gitSearchIndex(git.activeTab, oid: oid) : app.engine.gitHistoryIndex(git.activeTab, oid: oid)
    }

    func update() {
      guard let table else { return }
      _ = git.tick
      let history = git.history
      let search = git.search
      // Search results replace the graph with a flat list (spec 14.2).
      if search.active != searching || (search.active && search.revision != searchRevision) {
        searching = search.active
        searchRevision = search.revision
        rows.removeAll()
        count = (searching ? search.count : Int(history.count)) + offset
        table.reloadData()
        lastSelection = nil
        applySelection()
        return
      }
      let newCount = (searching ? search.count : Int(history.count)) + offset
      if git.activeTab != tab || history.generation != generation {
        tab = git.activeTab
        generation = history.generation
        rows.removeAll()
        count = newCount
        table.reloadData()
        lastSelection = nil
      } else if newCount != count {
        let old = count
        count = newCount
        if newCount > old {
          table.insertRows(at: IndexSet(integersIn: old..<newCount), withAnimation: [])
        } else {
          rows.removeAll()
          table.reloadData()
        }
      } else {
        // Labels (references, stashes) can change without the list changing: their rows are fetched again.
        let labels = git.refs.map { $0.full + "\u{1f}" + $0.target }.joined(separator: "\n") + "\u{1e}" + git.stashes.map(\.oid).joined(separator: "\n")
        if labels != labelsKey {
          labelsKey = labels
          rows.removeAll()
        }
        // The working tree row's summary can change too.
        let visible = table.rows(in: table.visibleRect)
        if visible.length > 0 { table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)), columnIndexes: [0]) }
      }
      table.rowHeight = app.preferences.git.historyRows == .compact ? 24 : 40
      applySelection()
    }

    /// Selects the rows of the controller's selection (after Back, Go to HEAD, a reference click).
    private func applySelection() {
      guard let table, git.selection != lastSelection else { return }
      lastSelection = git.selection
      var indexes = IndexSet()
      var missing = false
      switch git.selection {
      case .workingTree:
        if hasWorkingTree { indexes.insert(0) }
      case .commit(let oid):
        if let index = index(of: oid) { indexes.insert(index + offset) } else { missing = true }
      case .commits(let list):
        for oid in list { if let index = index(of: oid) { indexes.insert(index + offset) } else { missing = true } }
      }
      // A commit not loaded yet (a selection restored at launch, while the history still arrives): try again on the next update.
      if missing { lastSelection = nil }
      guard indexes != table.selectedRowIndexes || !missing else { return }
      applyingSelection = true
      table.selectRowIndexes(indexes, byExtendingSelection: false)
      applyingSelection = false
      if let first = indexes.first { table.scrollRowToVisible(first) }
    }

    func row(_ index: Int) -> GitHistoryRow? {
      let commitIndex = index - offset
      guard commitIndex >= 0 else { return nil }
      if let row = rows[commitIndex] { return row }
      let start = max(0, commitIndex - 50)
      let fetched = searching ? app.engine.gitSearchRows(git.activeTab, from: start, count: 200)
                              : app.engine.gitHistoryRows(git.activeTab, from: start, count: 200)
      for (i, row) in fetched.enumerated() { rows[start + i] = row }
      if rows.count > 20000 { rows = rows.filter { abs($0.key - commitIndex) < 2000 } }
      return rows[commitIndex]
    }

    func numberOfRows(in tableView: NSTableView) -> Int { count }

    /// Unfolds or folds a merge's side branch; false when the row isn't a merge that can.
    func foldMerge(at index: Int, unfold: Bool) -> Bool {
      guard index >= 0, let row = row(index), row.parents > 1, !app.preferences.git.unfoldMerges else { return false }
      let unfolded = git.unfoldedMerges.contains(row.oid)
      guard unfold != unfolded else { return false }
      git.setMergeUnfolded(row.oid, unfold)
      return true
    }

    /// The commits an operation in progress involves (spec 13.1): what is applied, the target, a merge's tips.
    private func operationMark(_ oid: String) -> String? {
      let repo = git.repo
      guard !repo.operation.isEmpty else { return nil }
      func same(_ other: String) -> Bool { !other.isEmpty && (oid.hasPrefix(other) || other.hasPrefix(oid)) }
      switch repo.operation {
      case "merge":
        if same(repo.operationIncoming) { return "merging in" }
        if same(repo.headOID) { return "merging into" }
      case "rebase":
        if same(repo.operationIncoming) { return "applying" }
        if same(repo.operationOnto) { return "onto" }
      case "cherry-pick": if same(repo.operationIncoming) { return "picking" }
      case "revert": if same(repo.operationIncoming) { return "reverting" }
      default: break
      }
      return nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
      let id = NSUserInterfaceItemIdentifier("history-cell")
      let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? GitHistoryCell) ?? {
        let c = GitHistoryCell()
        c.identifier = id
        return c
      }()
      cell.theme = app.theme
      cell.compact = app.preferences.git.historyRows == .compact
      if hasWorkingTree && index == 0 {
        cell.configureWorkingTree(summary: GitRepositoryView.summary(git.repo), operation: git.repo.operation)
      } else if let row = row(index) {
        cell.showStashes = app.preferences.git.stashesInHistory
        cell.foldable = !app.preferences.git.unfoldMerges && !searching
        cell.configure(row, timeFormat: app.preferences.git.timeFormat, marks: searching ? git.searchWords : [], operation: operationMark(row.oid))
      }
      return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { GitHistoryRowView() }

    func tableViewSelectionDidChange(_ notification: Notification) {
      guard !applyingSelection, let table else { return }
      let selected = table.selectedRowIndexes
      let oids = selected.compactMap { index -> String? in index < offset ? nil : row(index)?.oid }
      let selection: GitController.Selection
      if selected.contains(0) && hasWorkingTree && oids.isEmpty { selection = .workingTree }
      else if oids.count == 1 { selection = .commit(oids[0]) }
      else if oids.count > 1 { selection = .commits(oids) }
      else { return }
      lastSelection = selection
      git.select(selection)
    }

    @objc func open(_ sender: Any?) { git.focusDetail() }

    // Context menu of a commit (more commands arrive with M3 and M4).
    func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      guard let table, table.clickedRow >= 0 else { return }
      if hasWorkingTree && table.clickedRow == 0 { return }
      guard let row = row(table.clickedRow) else { return }
      let git = self.git, app = self.app
      menu.addItem(ClosureMenuItem(title: "Check Out This Commit") { git.checkoutCommit(row.oid) })
      menu.addItem(ClosureMenuItem(title: "New Branch Here…") { app.sheet = .git(.newBranch(start: row.oid, label: String(row.oid.prefix(7)), prefix: "")) })
      menu.addItem(ClosureMenuItem(title: "New Tag Here…") { app.sheet = .git(.newTag(commit: row.oid, label: String(row.oid.prefix(7)))) })
      if !git.repo.branch.isEmpty && !row.isHead {
        menu.addItem(ClosureMenuItem(title: "Merge into \(git.repo.branch)…") { app.sheet = .git(.merge(ref: row.oid, label: String(row.oid.prefix(7)))) })
        menu.addItem(ClosureMenuItem(title: "Rebase \(git.repo.branch) onto This…") { app.sheet = .git(.rebase(ref: row.oid, label: String(row.oid.prefix(7)))) })
        if row.oid != git.repo.headOID {
          menu.addItem(ClosureMenuItem(title: "Rebase Interactively from Here…") { app.sheet = .git(.planner(base: row.oid, label: String(row.oid.prefix(7)))) })
        }
      }
      menu.addItem(.separator())
      if row.parents > 1 && !app.preferences.git.unfoldMerges {
        let unfolded = git.unfoldedMerges.contains(row.oid)
        menu.addItem(ClosureMenuItem(title: unfolded ? "Fold the Merged Branch" : "Unfold the Merged Branch") { git.setMergeUnfolded(row.oid, !unfolded) })
      }
      menu.addItem(ClosureMenuItem(title: "Search by This Author") { git.searchAuthor(row.author) })
      for label in row.refs.prefix(3) {
        let parts = label.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, parts[0] != "tag" { menu.addItem(ClosureMenuItem(title: "Search Commits on \(parts[1])") { git.searchBranch(parts[1]) }) }
      }
      menu.addItem(.separator())
      let selected = git.selectedOIDs.contains(row.oid) ? git.selectedOIDs : [row.oid]
      if selected.count > 1 {
        menu.addItem(ClosureMenuItem(title: "Cherry-pick \(selected.count) Commits…") { app.sheet = .git(.cherryPick(selected)) })
        menu.addItem(ClosureMenuItem(title: "Revert \(selected.count) Commits…") { app.sheet = .git(.revert(selected)) })
        menu.addItem(ClosureMenuItem(title: "Squash \(selected.count) Commits…") { app.sheet = .git(.squashSelected(selected)) })
        menu.addItem(ClosureMenuItem(title: "Fix Up \(selected.count) Commits") { git.squashSelected(selected, fixup: true, message: "") })
        menu.addItem(ClosureMenuItem(title: "Drop \(selected.count) Commits…") { git.drop(selected) })
      } else {
        menu.addItem(ClosureMenuItem(title: "Cherry-pick…") { app.sheet = .git(.cherryPick([row.oid])) })
        menu.addItem(ClosureMenuItem(title: "Revert…") { app.sheet = .git(.revert([row.oid])) })
        menu.addItem(ClosureMenuItem(title: "Reset \(git.repo.branch.isEmpty ? "HEAD" : git.repo.branch) to This Commit…") { app.sheet = .git(.reset(row.oid)) })
        menu.addItem(.separator())
        let editable = git.rewriteProblem(row.oid) == nil
        for (title, action) in [("Edit Message…", { app.sheet = .git(.editMessage(row.oid)) }), ("Edit Contents", { git.editContents(row.oid) }),
                                ("Squash into Parent…", { app.sheet = .git(.squashParent(row.oid)) }), ("Move Up", { git.move(row.oid, up: true) }),
                                ("Move Down", { git.move(row.oid, up: false) }), ("Drop…", { git.drop([row.oid]) })] as [(String, () -> Void)] {
          let item = ClosureMenuItem(title: title, handler: action)
          item.isEnabled = editable || (title == "Edit Message…" && row.isHead)
          if !item.isEnabled { item.toolTip = git.rewriteProblem(row.oid) }
          menu.addItem(item)
        }
      }
      menu.addItem(.separator())
      menu.addItem(ClosureMenuItem(title: selected.count > 1 ? "Create Patches…" : "Create Patch…") { git.createPatch(.commits(selected)) })
      menu.addItem(ClosureMenuItem(title: "Copy as Patch") { git.copyPatch(.commits(selected)) })
      var context = GitCommandContext()
      context.commit = row.oid
      let custom = git.customMenuItems("commit", context)
      if !custom.isEmpty {
        menu.addItem(.separator())
        for item in custom { menu.addItem(item) }
      }
      menu.addItem(.separator())
      menu.addItem(ClosureMenuItem(title: "Copy Hash") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(row.oid, forType: .string) })
      menu.addItem(ClosureMenuItem(title: "Copy Short Hash") {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(row.oid.prefix(7)), forType: .string)
      })
      menu.addItem(ClosureMenuItem(title: "Copy Subject") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(row.subject, forType: .string) })
    }
  }
}

/// The table, with the keys that belong to the list itself.
final class GitHistoryTableView: NSTableView {
  weak var coordinator: GitHistoryTable.Coordinator?

  override func keyDown(with event: NSEvent) {
    // Return opens the selected commit: the keyboard goes to its page.
    if event.keyCode == 36 || event.keyCode == 76 {
      coordinator?.open(nil)
      return
    }
    // → and ← unfold and fold the merge under the cursor (spec 5.3).
    if (event.keyCode == 124 || event.keyCode == 123), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
       coordinator?.foldMerge(at: selectedRow, unfold: event.keyCode == 124) == true {
      return
    }
    super.keyDown(with: event)
  }

  override func drawBackground(inClipRect clipRect: NSRect) {
    NSColor.controlBackgroundColor.setFill()
    clipRect.fill()
  }
}

final class GitHistoryRowView: NSTableRowView {
  // The cell draws its text white only in a focused selection: redraw it when that changes.
  override var isSelected: Bool { didSet { subviews.forEach { $0.needsDisplay = true } } }
  override var isEmphasized: Bool { didSet { subviews.forEach { $0.needsDisplay = true } } }

  override func drawSelection(in dirtyRect: NSRect) {
    let color: NSColor = isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
    color.setFill()
    bounds.fill()
  }
}

/// One row: the graph, labels, subject, author and date, drawn directly.
final class GitHistoryCell: NSView {
  var theme: ThemeStore?
  var compact = false
  private var row: GitHistoryRow?
  private var workingTree: (summary: String, operation: String)?
  private var timeFormat = GitPreferences.TimeFormat.system
  static let laneWidth: CGFloat = 14

  override var isFlipped: Bool { true }

  /// Words of the search to mark in the subject.
  private var marks: [String] = []
  var showStashes = true
  /// Merges carry a triangle: folded or unfolded (spec 5.3).
  var foldable = false

  /// An operation in progress involves this commit: what it is doing with it.
  private var operation: String?

  func configure(_ row: GitHistoryRow, timeFormat: GitPreferences.TimeFormat, marks: [String] = [], operation: String? = nil) {
    self.row = row
    self.marks = marks
    self.operation = operation
    workingTree = nil
    self.timeFormat = timeFormat
    needsDisplay = true
    setAccessibilityLabel(row.subject)
  }

  func configureWorkingTree(summary: String, operation: String) {
    row = nil
    workingTree = (summary, operation)
    needsDisplay = true
    setAccessibilityLabel("Working tree: \(summary)")
  }

  /// The subject, with what the search matched marked (spec 14.2).
  private func subjectText(_ subject: String, font: NSFont, color: NSColor, style: NSParagraphStyle) -> NSAttributedString {
    let text = NSMutableAttributedString(string: subject, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    let mark = theme?.nsColor("git.search.match") ?? NSColor.systemYellow.withAlphaComponent(0.45)
    for word in marks {
      let options: NSString.CompareOptions = word.contains(where: \.isUppercase) ? [] : [.caseInsensitive]
      var range = (subject as NSString).range(of: word, options: options)
      while range.location != NSNotFound {
        text.addAttribute(.backgroundColor, value: mark, range: range)
        let next = range.location + max(range.length, 1)
        guard next < (subject as NSString).length else { break }
        range = (subject as NSString).range(of: word, options: options, range: NSRange(location: next, length: (subject as NSString).length - next))
      }
    }
    return text
  }

  /// Selected in a focused list: the row is the accent color and text turns white.
  private var selected: Bool {
    guard let row = superview as? NSTableRowView else { return false }
    return row.isSelected && row.isEmphasized
  }

  private func laneColor(_ index: Int) -> NSColor {
    theme?.nsColor("git.graph.lane\((index % 8) + 1)") ?? .systemBlue
  }

  override func draw(_ dirtyRect: NSRect) {
    let selected = self.selected
    let primary: NSColor = selected ? .alternateSelectedControlTextColor : (theme?.nsColor("git.history.subject") ?? .labelColor)
    let secondary: NSColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : (theme?.nsColor("git.history.author") ?? .secondaryLabelColor)
    let subjectFont = theme?.nsFont("git.history.subject") ?? .systemFont(ofSize: 13)
    let smallFont = theme?.nsFont("git.history.author") ?? .systemFont(ofSize: 11)
    if let workingTree {
      let x: CGFloat = 8 + GitHistoryCell.laneWidth
      let circle = NSRect(x: 8 + GitHistoryCell.laneWidth / 2 - 5, y: bounds.midY - 5, width: 10, height: 10)
      let path = NSBezierPath(ovalIn: circle)
      path.lineWidth = 2
      (theme?.nsColor("git.history.working_tree") ?? .controlAccentColor).setStroke()
      path.stroke()
      let title = workingTree.operation.isEmpty ? "Working tree" : "Working tree — \(workingTree.operation) in progress"
      let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: subjectFont.pointSize, weight: .semibold), .foregroundColor: primary]
      if compact {
        (title + "  " + workingTree.summary as NSString).draw(at: NSPoint(x: x + 6, y: bounds.midY - subjectFont.pointSize * 0.65), withAttributes: titleAttrs)
      } else {
        (title as NSString).draw(at: NSPoint(x: x + 6, y: 4), withAttributes: titleAttrs)
        (workingTree.summary as NSString).draw(at: NSPoint(x: x + 6, y: 22), withAttributes: [.font: smallFont, .foregroundColor: secondary])
      }
      return
    }
    guard let row else { return }
    let lane = GitHistoryCell.laneWidth
    let left: CGFloat = 8
    let mid = bounds.midY
    func x(_ index: Int) -> CGFloat { left + CGFloat(index) * lane + lane / 2 }
    // Lines first, then the dot over them.
    for segment in row.segments {
      let path = NSBezierPath()
      path.lineWidth = 2
      path.lineCapStyle = .round
      laneColor(segment.color).setStroke()
      switch segment.kind {
      case .through:
        path.move(to: NSPoint(x: x(segment.from), y: 0))
        path.line(to: NSPoint(x: x(segment.to), y: bounds.height))
      case .intoNode:
        let start = NSPoint(x: x(segment.from), y: 0), end = NSPoint(x: x(segment.to), y: mid)
        path.move(to: start)
        if segment.from == segment.to { path.line(to: end) } else {
          path.curve(to: end, controlPoint1: NSPoint(x: start.x, y: mid * 0.6), controlPoint2: NSPoint(x: end.x, y: mid * 0.5))
        }
      case .outOfNode:
        let start = NSPoint(x: x(segment.from), y: mid), end = NSPoint(x: x(segment.to), y: bounds.height)
        path.move(to: start)
        if segment.from == segment.to { path.line(to: end) } else {
          path.curve(to: end, controlPoint1: NSPoint(x: start.x, y: mid + (bounds.height - mid) * 0.5),
                     controlPoint2: NSPoint(x: end.x, y: mid + (bounds.height - mid) * 0.4))
        }
      }
      path.stroke()
    }
    let radius: CGFloat = row.isHead ? 5.5 : 4.5
    let dot = NSRect(x: x(row.lane) - radius, y: mid - radius, width: radius * 2, height: radius * 2)
    let node = NSBezierPath(ovalIn: dot)
    if row.parents > 1 {
      (theme?.nsColor("git.graph.node") ?? .windowBackgroundColor).setFill()
      node.fill()
      node.lineWidth = 2
      laneColor(row.color).setStroke()
      node.stroke()
    } else {
      laneColor(row.color).setFill()
      node.fill()
      if row.isHead {
        let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -2.5, dy: -2.5))
        ring.lineWidth = 1.5
        laneColor(row.color).setStroke()
        ring.stroke()
      }
    }
    var textX = left + CGFloat(max(row.width, row.lane + 1)) * lane + 8
    let firstLineY: CGFloat = compact ? mid - subjectFont.pointSize * 0.65 : 4
    // Reference labels, colored like their lane.
    // Stashes show as side labels unless View › Stashes in History is off (spec 5.1).
    let labels = showStashes ? row.refs : row.refs.filter { !$0.hasPrefix("stash:") }
    for label in labels.prefix(4) {
      let parts = label.split(separator: ":", maxSplits: 1).map(String.init)
      guard parts.count == 2 else { continue }
      let kind = parts[0], name = parts[1]
      let font = NSFont.systemFont(ofSize: smallFont.pointSize, weight: kind == "current" ? .bold : .medium)
      let color: NSColor = kind == "tag" ? (theme?.nsColor("git.ref.tag") ?? .systemOrange)
        : kind == "head" ? (theme?.nsColor("git.ref.head") ?? .systemOrange)
        : kind == "stash" ? .systemGray
        : kind == "remote" ? (theme?.nsColor("git.ref.remote") ?? .systemGray) : laneColor(row.color)
      let text = (kind == "tag" ? "◆ " : kind == "stash" ? "⧉ " : "") + (kind == "stash" && name.count > 24 ? String(name.prefix(23)) + "…" : name)
      let size = (text as NSString).size(withAttributes: [.font: font])
      let box = NSRect(x: textX, y: firstLineY + 1, width: size.width + 10, height: size.height + 2)
      let shape = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
      color.withAlphaComponent(selected ? 0.5 : 0.16).setFill()
      shape.fill()
      if kind == "current" {
        shape.lineWidth = 1
        color.setStroke()
        shape.stroke()
      }
      (text as NSString).draw(at: NSPoint(x: box.minX + 5, y: box.minY + 1),
                              withAttributes: [.font: font, .foregroundColor: selected ? NSColor.alternateSelectedControlTextColor : color])
      textX = box.maxX + 5
      if textX > bounds.width * 0.6 { break }
    }
    if labels.count > 4 {
      ("+\(labels.count - 4)" as NSString).draw(at: NSPoint(x: textX, y: firstLineY + 2), withAttributes: [.font: smallFont, .foregroundColor: secondary])
      textX += 22
    }
    if let operation {
      let font = NSFont.systemFont(ofSize: smallFont.pointSize, weight: .semibold)
      let color = theme?.nsColor("git.banner.warning") ?? .systemOrange
      let text = "▸ " + operation
      let size = (text as NSString).size(withAttributes: [.font: font])
      let box = NSRect(x: textX, y: firstLineY + 1, width: size.width + 10, height: size.height + 2)
      color.withAlphaComponent(selected ? 0.5 : 0.22).setFill()
      NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
      (text as NSString).draw(at: NSPoint(x: box.minX + 5, y: box.minY + 1),
                              withAttributes: [.font: font, .foregroundColor: selected ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor])
      textX = box.maxX + 5
    }
    if foldable && row.parents > 1 {
      // ▸ folded: the side branch is hidden; ▾ unfolded.
      let glyph = row.folded ? "▸" : "▾"
      (glyph as NSString).draw(at: NSPoint(x: textX, y: firstLineY + 1), withAttributes: [.font: smallFont, .foregroundColor: secondary])
      textX += 12
    }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let date = GitFormat.date(row.commitTime, format: timeFormat)
    if compact {
      let meta = "\(row.author)  \(date)"
      let metaAttrs: [NSAttributedString.Key: Any] = [.font: smallFont, .foregroundColor: secondary]
      let metaWidth = (meta as NSString).size(withAttributes: metaAttrs).width
      let metaRect = NSRect(x: bounds.width - metaWidth - 10, y: mid - smallFont.pointSize * 0.65, width: metaWidth, height: smallFont.pointSize + 4)
      (meta as NSString).draw(in: metaRect, withAttributes: metaAttrs)
      let subjectRect = NSRect(x: textX, y: firstLineY, width: max(0, metaRect.minX - textX - 10), height: subjectFont.pointSize + 5)
      subjectText(row.subject, font: subjectFont, color: primary, style: style).draw(in: subjectRect)
    } else {
      let subjectRect = NSRect(x: textX, y: firstLineY, width: max(0, bounds.width - textX - 8), height: subjectFont.pointSize + 5)
      subjectText(row.subject, font: subjectFont, color: primary, style: style).draw(in: subjectRect)
      let metaX = left + CGFloat(max(row.width, row.lane + 1)) * lane + 8
      let meta = "\(row.author) · \(date) · \(row.oid.prefix(7))"
      (meta as NSString).draw(in: NSRect(x: metaX, y: 22, width: max(0, bounds.width - metaX - 8), height: smallFont.pointSize + 4),
                              withAttributes: [.font: smallFont, .foregroundColor: secondary, .paragraphStyle: style])
    }
  }
}

/// Dates as the History list and the commit page show them (spec 5.1).
enum GitFormat {
  static func date(_ seconds: Int64, format: GitPreferences.TimeFormat = .system, relativeFor days: Double = 7) -> String {
    guard seconds > 0 else { return "" }
    let date = Date(timeIntervalSince1970: TimeInterval(seconds))
    let age = Date().timeIntervalSince(date)
    if age >= 0 && age < 60 { return "just now" }
    if age >= 0 && age < 3600 { return "\(Int(age / 60)) min ago" }
    if age >= 0 && age < 86400 { return "\(Int(age / 3600)) h ago" }
    let formatter = DateFormatter()
    formatter.locale = .current
    if age >= 0 && age < days * 86400 {
      formatter.setLocalizedDateFormatFromTemplate(format == .twelve ? "EEE h:mm a" : format == .twentyFour ? "EEE HH:mm" : "EEE j:mm")
    } else {
      formatter.dateStyle = .medium
      formatter.timeStyle = .none
    }
    return formatter.string(from: date)
  }

  static func full(_ seconds: Int64) -> String {
    guard seconds > 0 else { return "" }
    let formatter = DateFormatter()
    formatter.dateStyle = .full
    formatter.timeStyle = .medium
    return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
  }
}
