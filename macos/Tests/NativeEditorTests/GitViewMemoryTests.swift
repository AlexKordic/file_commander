import AppKit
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
}
