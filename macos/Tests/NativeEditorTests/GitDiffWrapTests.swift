import AppKit
@testable import FCKit
import XCTest
@testable import FileCommander

/// Long diff lines wrap onto more rows, or run on and scroll sideways under a gutter that stays (spec 8.3).
@MainActor
final class GitDiffWrapTests: XCTestCase {
  private let metrics = GitTextMetrics(.monospacedSystemFont(ofSize: 12, weight: .regular))
  private let long = String(repeating: "word ", count: 40) + "end"

  func testPlainTextBreaksAfterSpacesAndInsideLongWords() {
    let width = metrics.charWidth * 10
    XCTAssertEqual(metrics.breaks("short", width: width), [])
    // A row full at a word's end: the space after it hangs off the row.
    XCTAssertEqual(metrics.breaks("alpha beta gamma", width: width), [11])
    XCTAssertEqual(metrics.breaks("alphabet soup is", width: width), [9])
    XCTAssertEqual(metrics.breaks("abcdefghijklmnopqrstuvwxy", width: width), [10, 20])
    // Not after the indentation alone: a long word under it breaks where the row is full.
    XCTAssertEqual(metrics.breaks("    abcdefghij", width: metrics.charWidth * 8), [8])
    XCTAssertEqual(metrics.breaks("    foo barbazqux", width: width), [8])
  }

  func testOtherScriptsBreakWhereCoreTextFitsThem() {
    let text = "日本語のテキストを折り返して、幅に収まるかどうかを確かめます。もう少し長くします。"
    let width: CGFloat = 120
    let breaks = metrics.breaks(text, width: width)
    XCTAssertFalse(breaks.isEmpty)
    let string = text as NSString
    for (index, start) in ([0] + breaks).enumerated() {
      let end = index < breaks.count ? breaks[index] : string.length
      XCTAssertLessThanOrEqual(metrics.width(string.substring(with: NSRange(location: start, length: end - start))), width + 0.5)
    }
  }

  func testWrappedLinesTakeMoreRowsAndPointsFindTheirLine() {
    let view = GitDiffLinesView()
    view.lines = [GitDiffLine(kind: .context, oldLine: 1, newLine: 1, hunk: 0, text: long),
                  GitDiffLine(kind: .added, oldLine: 0, newLine: 2, hunk: 0, text: "short")]
    let width: CGFloat = 400
    XCTAssertEqual(view.height(forWidth: width), 2 * view.lineHeight)
    view.wraps = true
    let height = view.height(forWidth: width)
    let rows = Int((height / view.lineHeight).rounded())
    XCTAssertGreaterThan(rows, 3)
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    XCTAssertEqual(view.item(atY: 1), 0)
    XCTAssertEqual(view.item(atY: view.lineHeight * CGFloat(rows - 2) + 1), 0, "a continuation row belongs to its line")
    XCTAssertEqual(view.item(atY: height - 1), 1)
    XCTAssertNil(view.item(atY: height + 1))
    XCTAssertEqual(view.rect(of: 1).minY, height - view.lineHeight, accuracy: 0.01)
    XCTAssertEqual(view.maxScrollX, 0, "wrapped text doesn't scroll sideways")
    // Wider, fewer rows.
    XCTAssertLessThan(view.height(forWidth: 900), height)
  }

  func testUnwrappedTextScrollsSidewaysAndVerticalTurnsGoToThePage() throws {
    let page = ScrollRecorder(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    let view = GitDiffLinesView()
    view.lines = [GitDiffLine(kind: .context, oldLine: 1, newLine: 1, hunk: 0, text: long)]
    view.frame = NSRect(x: 0, y: 0, width: 300, height: view.height(forWidth: 300))
    page.addSubview(view)
    XCTAssertGreaterThan(view.maxScrollX, 0)
    view.scrollSideways(to: 50)
    XCTAssertEqual(view.scrollX, 50)
    view.scrollSideways(to: 1_000_000)
    XCTAssertEqual(view.scrollX, view.maxScrollX)
    view.scrollSideways(to: 0)

    view.scrollWheel(with: try wheel(x: -30, y: 0))
    XCTAssertGreaterThan(view.scrollX, 0, "a sideways turn scrolls the text")
    XCTAssertEqual(page.turns, 0)
    let x = view.scrollX
    view.scrollWheel(with: try wheel(x: 0, y: -30))
    XCTAssertEqual(view.scrollX, x)
    XCTAssertEqual(page.turns, 1, "a vertical turn scrolls the page")

    view.wraps = true
    XCTAssertEqual(view.scrollX, 0)
    view.scrollWheel(with: try wheel(x: -30, y: 0))
    XCTAssertEqual(view.scrollX, 0)
    XCTAssertEqual(page.turns, 2, "with nothing to scroll sideways, the page gets it")
  }

  func testSideBySideRowIsAsTallAsItsTallerSide() {
    let view = GitSideBySideView()
    view.rows = GitSideRow.rows([GitDiffLine(kind: .removed, oldLine: 1, newLine: 0, hunk: 0, text: long),
                                 GitDiffLine(kind: .added, oldLine: 0, newLine: 1, hunk: 0, text: "short"),
                                 GitDiffLine(kind: .context, oldLine: 2, newLine: 2, hunk: 0, text: "same")])
    XCTAssertEqual(view.rows.count, 2)
    XCTAssertEqual(view.height(forWidth: 600), 2 * view.lineHeight)
    view.wraps = true
    view.frame = NSRect(x: 0, y: 0, width: 600, height: view.height(forWidth: 600))
    XCTAssertGreaterThan(view.rect(of: 0).height, view.lineHeight)
    XCTAssertEqual(view.rect(of: 1).height, view.lineHeight)
  }

  private func wheel(x: Int32, y: Int32) throws -> NSEvent {
    let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
    return try XCTUnwrap(NSEvent(cgEvent: event))
  }
}

/// Stands for the page's scroll view: counts the scroll events that reach it.
private final class ScrollRecorder: NSView {
  var turns = 0
  override func scrollWheel(with event: NSEvent) { turns += 1 }
}
