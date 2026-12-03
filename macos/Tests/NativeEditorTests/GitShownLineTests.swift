import AppKit
@testable import FCKit
import XCTest
@testable import FileCommander

/// Changes inside a line (spec 8.1): the engine's marks count bytes of a line; the view draws a text with tabs expanded and
/// invisible characters shown, so the builder maps each mark into that text.
@MainActor
final class GitShownLineTests: XCTestCase {
  private func build(_ text: String, _ marks: [(Int, Int)] = []) -> GitShownLine {
    var builder = GitLineBuilder()
    let runs = marks.map { GitDiffRun(start: UInt32($0.0), length: UInt32($0.1)) }
    return builder.build(text, marks: runs[...])
  }

  private func ranges(_ line: GitShownLine) -> [Range<Int32>] { line.marks.map { $0.start..<$0.end } }

  func testTheTextIsWhatVisibleGives() {
    let cases = ["", "plain", "\tlead", "x\tyz", "ab\t\tc", "a\u{200B}b", "\u{202E}evil", "ab\r", "a\u{01}b", "\u{1B}[0m", "\u{FEFF}bom",
                 "café", "日本語\tx", "😀x", "e\u{301}x", "\u{2066}isolate\u{2069}"]
    for text in cases { XCTAssertEqual(build(text).text, GitDiffLinesView.visible(text), "\(text.debugDescription)") }
    var generator = SystemRandomNumberGenerator()
    let pieces = ["a", "Z", " ", "\t", "\r", "\u{01}", "\u{1F}", "é", "日", "😀", "\u{200B}", "\u{202A}", "\u{FEFF}", "\u{301}", "-"]
    for _ in 0..<2000 {
      let text = (0..<Int.random(in: 0...12, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined()
      XCTAssertEqual(build(text).text, GitDiffLinesView.visible(text), "\(text.debugDescription)")
    }
  }

  func testMarksLandOnTheirCharacters() {
    // Plain ASCII keeps its offsets.
    XCTAssertEqual(ranges(build("hello world", [(6, 5)])), [6..<11])
    // After a tab, on a tab, and after a tab that starts past the first column.
    XCTAssertEqual(ranges(build("\tab", [(1, 2)])), [4..<6])
    XCTAssertEqual(ranges(build("x\tyz", [(2, 2)])), [4..<6])
    XCTAssertEqual(ranges(build("a\tb", [(1, 1)])), [1..<4])
    // An invisible character is shown as ⟨U+200B⟩: a mark after it, on it, and one that starts inside its bytes.
    XCTAssertEqual(ranges(build("a\u{200B}b", [(4, 1)])), [9..<10])
    XCTAssertEqual(ranges(build("a\u{200B}b", [(1, 3)])), [1..<9])
    XCTAssertEqual(ranges(build("a\u{200B}b", [(2, 3)])), [1..<10])
    // A mark wholly inside one character's bytes is dropped.
    XCTAssertEqual(ranges(build("a→b", [(2, 1)])), [])
    // A carriage return, control characters, a character of two UTF-16 units, a combining mark.
    XCTAssertEqual(ranges(build("ab\r", [(2, 1)])), [2..<3])
    XCTAssertEqual(ranges(build("a\u{01}b", [(2, 1)])), [4..<5])
    XCTAssertEqual(ranges(build("\u{1B}x", [(1, 1)])), [4..<5])
    XCTAssertEqual(ranges(build("😀x", [(4, 1)])), [2..<3])
    XCTAssertEqual(ranges(build("e\u{301}x", [(3, 1)])), [2..<3])
    // A mark past the end stops at the end; an empty line has none.
    XCTAssertEqual(ranges(build("ab", [(1, 10)])), [1..<2])
    XCTAssertEqual(ranges(build("", [(0, 3)])), [])
  }

  func testSideBySidePutsPairsOnOneRow() {
    let lines = [
      GitDiffLine(kind: .hunkHeader, hunk: 0, text: "@@ -1,3 +1,3 @@"),
      GitDiffLine(kind: .removed, oldLine: 1, hunk: 0, text: "let a = 1", pair: 4),
      GitDiffLine(kind: .removed, oldLine: 2, hunk: 0, text: "gone"),
      GitDiffLine(kind: .added, newLine: 1, hunk: 0, text: "inserted"),
      GitDiffLine(kind: .added, newLine: 2, hunk: 0, text: "let a = 2", pair: 1),
      GitDiffLine(kind: .context, oldLine: 3, newLine: 3, hunk: 0, text: "same"),
    ]
    let rows = GitSideRow.rows(lines)
    XCTAssertEqual(rows.map { [$0.header ?? $0.left?.text ?? "-", $0.header == nil ? $0.right?.text ?? "-" : ""] },
                   [["@@ -1,3 +1,3 @@", ""], ["-", "inserted"], ["let a = 1", "let a = 2"], ["gone", "-"], ["same", "same"]])
    // Without pairs, lines meet by position as before.
    let unpaired = lines.map { var line = $0; line.pair = -1; return line }
    XCTAssertEqual(GitSideRow.rows(unpaired).map { [$0.left?.text ?? "-", $0.right?.text ?? "-"] }.dropFirst(),
                   [["let a = 1", "inserted"], ["gone", "let a = 2"], ["same", "same"]])
  }

  /// A removed line drawn with a mark on its changed word: the word has the mark's color behind it, the rest of the line doesn't.
  func testMarksAreDrawnBehindTheChangedCharacters() throws {
    var diff = GitDiff()
    diff.version = 1
    var removed = GitDiffLine(kind: .removed, oldLine: 1, hunk: 0, text: "return window.frame", pair: 2)
    removed.markCount = 1
    var added = GitDiffLine(kind: .added, newLine: 1, hunk: 0, text: "return terminal.frame", pair: 1)
    added.runStart = 1
    added.markCount = 1
    diff.lines = [GitDiffLine(kind: .hunkHeader, hunk: 0, text: "@@ -1 +1 @@"), removed, added]
    diff.runs = [GitDiffRun(start: 7, length: 6), GitDiffRun(start: 7, length: 8)]
    let view = GitDiffLinesView()
    view.show(diff, query: GitDiffQuery())
    let width = 600, height = Int(view.height(forWidth: CGFloat(width)).rounded(.up))
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
    let cg = context.cgContext
    cg.translateBy(x: 0, y: CGFloat(height))
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    view.draw(view.bounds)
    NSGraphicsContext.restoreGraphicsState()
    // The removed line is the second row; "window" starts at column 7 of the text after the gutter.
    let metrics = GitTextMetrics(view.font)
    let row = Int(view.lineHeight * 1.5)
    let gutter = CGFloat(3) * metrics.charWidth + 8
    let textX = gutter * 2 + metrics.charWidth * 2
    func color(atColumn column: CGFloat) -> NSColor? { rep.colorAt(x: Int(textX + metrics.charWidth * column), y: row) }
    let inMark = try XCTUnwrap(color(atColumn: 9.5)), outside = try XCTUnwrap(color(atColumn: 2.5)), after = try XCTUnwrap(color(atColumn: 16.5))
    // Sampled between glyph strokes where possible; the mark's background is redder than the line's tint.
    XCTAssertGreaterThan(inMark.redComponent - inMark.greenComponent, outside.redComponent - outside.greenComponent + 0.05)
    XCTAssertGreaterThan(inMark.redComponent - inMark.greenComponent, after.redComponent - after.greenComponent + 0.05)
  }
}
