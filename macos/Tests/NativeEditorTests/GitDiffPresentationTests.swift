import AppKit
@testable import FCKit
import XCTest
@testable import FileCommander

/// View › Ignore Unimportant Differences hides what the diff rules say doesn't matter; every shown row keeps the document row
/// it stands for, which staging acts on (spec 8.3).
@MainActor
final class GitDiffPresentationTests: XCTestCase {
  private func line(_ kind: GitDiffLine.Kind, _ old: Int, _ new: Int, _ text: String, pair: Int = -1, quiet: Bool = false, hunk: Int = 0) -> GitDiffLine {
    var l = GitDiffLine(kind: kind, oldLine: old, newLine: new, hunk: hunk, text: text, pair: pair)
    l.flags = quiet ? 1 : 0
    return l
  }

  /// One hunk: an unimportant pair, an important pair, an unimportant lone added line, an unimportant lone removed line.
  private var diff: GitDiff {
    var d = GitDiff()
    d.version = 7
    d.lines = [
      line(.hunkHeader, 0, 0, "@@ -1,6 +1,6 @@"),            // 0
      line(.context, 1, 1, "start"),                          // 1
      line(.removed, 2, 0, "  indented", pair: 5, quiet: true),  // 2
      line(.removed, 3, 0, "value = 1", pair: 6),             // 3
      line(.removed, 4, 0, "// gone", quiet: true),           // 4
      line(.added, 0, 2, "    indented", pair: 2, quiet: true),  // 5
      line(.added, 0, 3, "value = 2", pair: 3),               // 6
      line(.added, 0, 4, "", quiet: true),                    // 7
      line(.context, 5, 5, "end"),                            // 8
    ]
    return d
  }

  func testWithoutHidingEveryLineIsShown() {
    let p = GitDiffPresentation.make(diff, hiding: false)
    XCTAssertEqual(p.lines, diff.lines)
    XCTAssertEqual(p.rows, Array(0..<9))
    XCTAssertTrue(p.hidden.isEmpty)
  }

  func testHidingFoldsUnimportantChangesIntoContext() {
    let p = GitDiffPresentation.make(diff, hiding: true)
    // The quiet pair is one context row with both numbers and the new text; the lone added line a context row with its new
    // number; the lone removed line is left out.
    XCTAssertEqual(p.lines.map(\.text), ["@@ -1,6 +1,6 @@", "start", "    indented", "value = 1", "value = 2", "", "end"])
    XCTAssertEqual(p.lines.map(\.kind), [.hunkHeader, .context, .context, .removed, .added, .context, .context])
    XCTAssertEqual(p.lines[2].oldLine, 2)
    XCTAssertEqual(p.lines[2].newLine, 2)
    XCTAssertEqual(p.lines[5].oldLine, 0)
    XCTAssertEqual(p.lines[5].newLine, 4)
    XCTAssertEqual(p.rows, [0, 1, 5, 3, 6, 7, 8], "each shown row stands for its document row")
    XCTAssertEqual(p.hidden[0], 4, "the pair, the lone added and the lone removed line")
    XCTAssertEqual(p.lines[3].pair, 4, "pairs point at shown rows")
    XCTAssertEqual(p.lines[4].pair, 3)
  }

  func testAHunkWithOnlyUnimportantChangesKeepsItsHeader() {
    var d = GitDiff()
    d.lines = [line(.hunkHeader, 0, 0, "@@ -1 +1 @@"), line(.removed, 1, 0, "a ", pair: 2, quiet: true), line(.added, 0, 1, "a", pair: 1, quiet: true)]
    let p = GitDiffPresentation.make(d, hiding: true)
    XCTAssertEqual(p.lines.map(\.kind), [.hunkHeader, .context])
    XCTAssertEqual(p.rows, [0, 2])
  }

  func testStagingChosenRowsActsOnTheDocumentsRows() {
    let view = GitDiffLinesView()
    view.show(diff, query: GitDiffQuery(), hiding: true)
    // From the shown removed "value = 1" (row 3) to the shown added "value = 2" (row 4): the document's rows 3 and 6.
    view.cursorLine = 3
    view.anchorLine = 4
    XCTAssertEqual(view.rows(), [3, 6])
    // A context row that stands for a hidden pair is never chosen.
    view.cursorLine = 2
    view.anchorLine = 4
    XCTAssertEqual(view.rows(), [3, 6])
    // The hunk: its header's document row, and the button says the hidden lines go too.
    view.anchorLine = nil
    XCTAssertEqual(view.rows(), [0])
    XCTAssertEqual(view.hiddenByHunk[0], 4)
  }

  func testRuleSetsAreSavedAndReadBack() throws {
    var prefs = GitPreferences()
    var swift = GitDiffRuleSet(name: "Swift", masks: ["*.swift"])
    swift.comments = true
    swift.textPatterns = ["\\b[0-9a-f]{7,40}\\b"]
    prefs.diffRules.insert(swift, at: 0)
    prefs.ignoreUnimportant = true
    let data = try JSONEncoder().encode(prefs)
    let back = try JSONDecoder().decode(GitPreferences.self, from: data)
    XCTAssertEqual(back.diffRules, prefs.diffRules)
    XCTAssertTrue(back.ignoreUnimportant)
    // A file saved before the rules existed: All other files, ignoring nothing.
    let older = try JSONDecoder().decode(GitPreferences.self, from: Data(#"{"diffContext": 5}"#.utf8))
    XCTAssertEqual(older.diffRules.map(\.name), ["All other files"])
    XCTAssertFalse(older.diffRules[0].any)
    // A list whose last set has masks gets All other files after it.
    let partial = try JSONDecoder().decode(GitPreferences.self, from: Data(#"{"diffRules": [{"name": "C", "masks": ["*.c"], "comments": true}]}"#.utf8))
    XCTAssertEqual(partial.diffRules.map(\.name), ["C", "All other files"])
    XCTAssertTrue(partial.diffRules[0].comments)
  }

  /// Inside an important pair, a mark the rules call unimportant is drawn gray, the important one in the removed line's red.
  func testUnimportantMarksAreDrawnGray() throws {
    var d = GitDiff()
    d.version = 1
    var removed = line(.removed, 1, 0, "WWWWWW WWWWWW")
    removed.markCount = 2
    d.lines = [line(.hunkHeader, 0, 0, "@@ -1 +1 @@"), removed]
    d.runs = [GitDiffRun(start: 0, length: 6), GitDiffRun(start: 7, length: 6, flags: GitDiffRun.unimportant)]
    let view = GitDiffLinesView()
    view.show(d, query: GitDiffQuery())
    let width = 400, height = Int(view.height(forWidth: CGFloat(width)).rounded(.up))
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let cg = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
    cg.translateBy(x: 0, y: CGFloat(height))
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { view.draw(view.bounds) }
    NSGraphicsContext.restoreGraphicsState()
    let metrics = GitTextMetrics(view.font)
    let textX = (CGFloat(3) * metrics.charWidth + 8) * 2 + metrics.charWidth * 2
    let rows = Int(view.lineHeight) + 3..<Int(view.lineHeight * 2) - 3
    // The average redness (red over green) behind a stretch of columns.
    func redness(_ columns: Range<Int>) -> CGFloat {
      var sum: CGFloat = 0, count: CGFloat = 0
      for x in Int(textX + metrics.charWidth * CGFloat(columns.lowerBound)) + 1..<Int(textX + metrics.charWidth * CGFloat(columns.upperBound)) - 1 {
        for y in rows { if let c = rep.colorAt(x: x, y: y) { sum += c.redComponent - c.greenComponent; count += 1 } }
      }
      return sum / max(count, 1)
    }
    XCTAssertGreaterThan(redness(0..<6), redness(7..<13) + 0.05, "the unimportant mark is grayer than the important one")
  }

  /// An unimportant line is drawn with a fainter tint and its text quieter than an important one.
  func testUnimportantLinesAreDrawnQuieter() throws {
    var d = GitDiff()
    d.version = 1
    d.lines = [line(.hunkHeader, 0, 0, "@@ -1,2 +1,2 @@"), line(.removed, 1, 0, "MMMMMMMM"), line(.removed, 2, 0, "MMMMMMMM", quiet: true)]
    let view = GitDiffLinesView()
    view.show(d, query: GitDiffQuery())
    let width = 400, height = Int(view.height(forWidth: CGFloat(width)).rounded(.up))
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let cg = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
    cg.translateBy(x: 0, y: CGFloat(height))
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    view.draw(view.bounds)
    NSGraphicsContext.restoreGraphicsState()
    let h = Int(view.lineHeight)
    // The darkest pixel of each row's text, and its tint at the right end.
    func darkest(_ row: Int) -> CGFloat {
      var best: CGFloat = 1
      for x in 60..<200 { for y in row * h..<(row + 1) * h { if let c = rep.colorAt(x: x, y: y) { best = min(best, c.brightnessComponent) } } }
      return best
    }
    func tint(_ row: Int) -> CGFloat { rep.colorAt(x: width - 5, y: row * h + h / 2)?.saturationComponent ?? 0 }
    XCTAssertGreaterThan(darkest(2), darkest(1) + 0.1, "the quiet line's text is lighter")
    XCTAssertLessThan(tint(2), tint(1), "and its tint fainter")
  }
}
