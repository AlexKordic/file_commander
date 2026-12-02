import AppKit
import FCKit
import SwiftUI
import XCTest
@testable import FileCommander

/// What the Git view keeps across launches (spec 3.4): divider positions, each repository's selection and folds, and the View and blame switches.
@MainActor
final class GitViewMemoryTests: XCTestCase {
  private let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40), c = String(repeating: "c", count: 40)

  func testSavedViewKeepsTheWorkingTreeTheSelectionAndRecentCommits() {
    var state = GitController.TabState()
    state.selection = .commit(a)
    state.back = [.workingTree, .commit(b)]
    state.unfolded = ["changes:unstaged:main.swift", "commit-unfolded:\(a)", "commit:\(a):x.swift", "commit:\(b):y.swift",
                      "commit:\(c):z.swift", "tree:\(c):docs", "compare:\(a):\(b):x.swift", "compare:\(a):\(c):x.swift"]
    state.foldedGroups = ["changes:staged"]
    state.foldedFolders = ["section:tags", "feature"]
    let saved = GitSavedView(state)
    XCTAssertEqual(saved.selection, [a])
    // c was neither selected nor on the Back list: its pages unfold anew.
    XCTAssertEqual(saved.unfolded, ["changes:unstaged:main.swift", "commit-unfolded:\(a)", "commit:\(a):x.swift", "commit:\(b):y.swift", "compare:\(a):\(b):x.swift"])
    XCTAssertEqual(saved.foldedGroups, ["changes:staged"])
    XCTAssertEqual(saved.foldedFolders, ["feature", "section:tags"])

    let data = try! JSONEncoder().encode(saved)
    var restored = GitController.TabState()
    try! JSONDecoder().decode(GitSavedView.self, from: data).apply(to: &restored)
    XCTAssertEqual(restored.selection, .commit(a))
    XCTAssertEqual(restored.unfolded, Set(saved.unfolded))
    XCTAssertEqual(restored.foldedFolders, ["feature", "section:tags"])

    // A commit shown by a command before the restore stays shown.
    var shown = GitController.TabState()
    shown.selection = .commit(b)
    saved.apply(to: &shown)
    XCTAssertEqual(shown.selection, .commit(b))

    var several = GitController.TabState()
    var two = GitSavedView()
    two.selection = [a, b]
    two.apply(to: &several)
    XCTAssertEqual(several.selection, .commits([a, b]))
    XCTAssertEqual(try! JSONDecoder().decode(GitSavedView.self, from: Data("{}".utf8)), GitSavedView())
  }

  func testSwitchesFromAnOlderSettingsFileKeepTheirDefaults() throws {
    let older = try JSONDecoder().decode(GitPreferences.self, from: Data(#"{"layout": "three"}"#.utf8))
    XCTAssertFalse(older.currentBranchOnly || older.firstParentsOnly || older.blameIgnoreWhitespace || older.blameFollowMoves)
    XCTAssertTrue(older.blameSkipListed)
    var prefs = GitPreferences()
    prefs.currentBranchOnly = true
    prefs.columnWidths["three"] = [250, 480]
    let again = try JSONDecoder().decode(GitPreferences.self, from: JSONEncoder().encode(prefs))
    XCTAssertTrue(again.currentBranchOnly)
    XCTAssertEqual(again.columnWidths["three"], [250, 480])
  }

  /// The saved widths come back at launch, and a dragged divider saves new ones; a window resize doesn't.
  func testSplitViewWidthsComeBackAndDragsAreSaved() throws {
    var savedWidths: [[Double]] = []
    let root = HSplitView {
      Color.red.frame(minWidth: 170, idealWidth: 230, maxWidth: 420)
        .background(SplitWidthsKeeper(widths: [300, 500]) { savedWidths.append($0) })
      Color.green.frame(minWidth: 260, idealWidth: 430)
      Color.blue.frame(minWidth: 340, idealWidth: 620)
    }
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    let split = try XCTUnwrap(Self.split(in: host))
    XCTAssertEqual(split.arrangedSubviews.map { $0.frame.width.rounded() }.prefix(2), [300, 500])

    window.setContentSize(NSSize(width: 1500, height: 600))
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    XCTAssertTrue(savedWidths.isEmpty, "a window resize isn't a choice: \(savedWidths)")

    // A real drag: the split view's own tracking loop reads the posted events, as it reads the mouse.
    let start = split.arrangedSubviews[0].frame.maxX + split.dividerThickness / 2
    func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
      try XCTUnwrap(NSEvent.mouseEvent(with: type, location: split.convert(NSPoint(x: x, y: 300), to: nil), modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 1, pressure: 1))
    }
    NSApp.postEvent(try event(.leftMouseDragged, start - 30), atStart: false)
    NSApp.postEvent(try event(.leftMouseDragged, start - 60), atStart: false)
    NSApp.postEvent(try event(.leftMouseUp, start - 60), atStart: false)
    split.mouseDown(with: try event(.leftMouseDown, start))
    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    let dragged = try XCTUnwrap(savedWidths.last, "a dragged divider is saved")
    XCTAssertEqual(dragged.count, 2)
    XCTAssertEqual(dragged[0], split.arrangedSubviews[0].frame.width.rounded())
    XCTAssertLessThan(dragged[0], 300)
  }

  private static func split(in view: NSView) -> NSSplitView? { find(NSSplitView.self, in: view) }

  private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for sub in view.subviews { if let found = find(type, in: sub) { return found } }
    return nil
  }

  /// Settings › Git › Files of the Changes page start: rows new to the page start that way once, then stay as left (spec 7.1).
  func testChangesPageRowsStartAsTheSettingSays() throws {
    func change(_ path: String, _ group: GitChange.Group = .workingDirectory, lines: Int64 = 5) -> GitChange {
      var c = GitChange()
      c.path = path
      c.group = group
      c.added = lines
      return c
    }
    let a = change("a.swift"), b = change("b.swift")

    var never = GitController.TabState()
    XCTAssertTrue(GitController.meet([a, b], rule: .never, in: &never))
    XCTAssertTrue(never.unfolded.isEmpty)
    XCTAssertEqual(never.changesMet, [a.rowKey, b.rowKey])
    XCTAssertFalse(GitController.meet([a, b], rule: .never, in: &never), "a refresh with the same rows changes nothing")

    var always = GitController.TabState()
    XCTAssertTrue(GitController.meet([a], rule: .always, in: &always))
    XCTAssertEqual(always.unfolded, [a.rowKey])
    // Folded by hand: it stays folded while a new row arrives unfolded.
    always.unfolded.remove(a.rowKey)
    XCTAssertTrue(GitController.meet([a, b], rule: .always, in: &always))
    XCTAssertEqual(always.unfolded, [b.rowKey])
    // Staged: it left its group and arrives in the other one anew; coming back, it is new there too.
    let staged = change("b.swift", .staged)
    XCTAssertTrue(GitController.meet([a, staged], rule: .always, in: &always))
    XCTAssertEqual(always.unfolded, [staged.rowKey])
    XCTAssertTrue(GitController.meet([a, b], rule: .always, in: &always))
    XCTAssertEqual(always.unfolded, [b.rowKey])

    // A row unfolded by hand under Folded forgets that once it leaves.
    never.unfolded.insert(b.rowKey)
    never.unfolded.insert("commit:\(self.a):x.swift")
    XCTAssertTrue(GitController.meet([a], rule: .never, in: &never))
    XCTAssertEqual(never.unfolded, ["commit:\(self.a):x.swift"], "only the Changes page's rows are its to forget")
    XCTAssertTrue(GitController.meet([a, b], rule: .never, in: &never))
    XCTAssertEqual(never.unfolded, ["commit:\(self.a):x.swift"])

    // Unfolded When Few: at most 10 files and 1 000 changed lines.
    var few = GitController.TabState()
    XCTAssertTrue(GitController.meet([a, b], rule: .small, in: &few))
    XCTAssertEqual(few.unfolded, [a.rowKey, b.rowKey])
    var big = GitController.TabState()
    XCTAssertTrue(GitController.meet([a, change("huge.json", lines: 5000)], rule: .small, in: &big))
    XCTAssertTrue(big.unfolded.isEmpty)
    var many = GitController.TabState()
    XCTAssertTrue(GitController.meet((0..<11).map { change("f\($0).swift") }, rule: .small, in: &many))
    XCTAssertTrue(many.unfolded.isEmpty)

    // The rows met come back with the saved view, so a row folded by hand stays folded after a restart.
    let data = try JSONEncoder().encode(GitSavedView(always))
    var restored = GitController.TabState()
    try JSONDecoder().decode(GitSavedView.self, from: data).apply(to: &restored)
    XCTAssertFalse(GitController.meet([a, b], rule: .always, in: &restored))
    XCTAssertEqual(restored.unfolded, [b.rowKey])
  }

  /// A dragged repository tab carries its id; other dragged text is not taken for a tab.
  func testDraggedTabNamesItsTab() {
    XCTAssertEqual(GitTabButton.tab(in: GitTabButton.payload(42)), 42)
    XCTAssertNil(GitTabButton.tab(in: "42"))
    XCTAssertNil(GitTabButton.tab(in: "0:3"), "a pane's tab is not a repository tab")
    XCTAssertNil(GitTabButton.tab(in: "file-commander-git-tab:x"))
  }
}
