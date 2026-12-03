import AppKit
@testable import FCKit
import XCTest
@testable import FileCommander

/// Syntax colors come from the Editor's Fresh theme, read from Fresh's files the way Fresh resolves them (spec 8.1).
final class GitSyntaxPaletteTests: XCTestCase {
  private var root: URL!
  private var config: URL { root.appendingPathComponent("config") }
  private var builtins: URL { root.appendingPathComponent("builtins") }

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("palette-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: config.appendingPathComponent("themes/sub"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: builtins, withIntermediateDirectories: true)
    let complete = #""keyword": [1, 1, 1], "string": [2, 2, 2], "comment": [3, 3, 3], "function": [4, 4, 4], "type": [5, 5, 5], "variable": [6, 6, 6], "constant": [7, 7, 7], "operator": [8, 8, 8]"#
    try write(builtins.appendingPathComponent("light.json"), #"{"name": "light", "editor": {"bg": [255, 255, 255]}, "syntax": {\#(complete)}}"#)
    try write(builtins.appendingPathComponent("dark.json"),
              #"{"name": "dark", "editor": {"bg": [30, 30, 30]}, "syntax": {\#(complete.replacingOccurrences(of: "[1, 1, 1]", with: "[100, 100, 100]"))}}"#)
    try write(builtins.appendingPathComponent("high-contrast.json"),
              #"{"name": "high-contrast", "editor": {"bg": [0, 0, 0]}, "syntax": {\#(complete.replacingOccurrences(of: "[1, 1, 1]", with: "[0, 255, 255]"))}}"#)
  }

  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

  private func write(_ url: URL, _ text: String) throws { try text.write(to: url, atomically: true, encoding: .utf8) }

  private func configure(_ theme: String, macos: String? = nil) throws {
    try write(config.appendingPathComponent("config.json"), "{\n  // Fresh writes comments too\n  \"theme\": \"\(theme)\",\n}")
    if let macos { try write(config.appendingPathComponent("config_macos.json"), "{\"theme\": \"\(macos)\"}") }
  }

  private func load(dark: Bool) -> GitSyntaxPalette? { GitSyntaxPalette.load(configDirectory: config, builtinDirectory: builtins, dark: dark) }

  private func red(_ palette: GitSyntaxPalette?, _ category: UInt8) -> Int {
    guard let color = palette?.styles[category]?.color.usingColorSpace(.sRGB) else { return -1 }
    return Int((color.redComponent * 255).rounded())
  }

  func testBuiltInThemesByNameAndTheDefault() throws {
    XCTAssertEqual(load(dark: true)?.theme, "high-contrast", "without a configuration Fresh shows high-contrast")
    try configure("builtin://light")
    XCTAssertEqual(load(dark: false)?.theme, "light")
    XCTAssertEqual(red(load(dark: false), 4), 1, "keyword")
    XCTAssertEqual(red(load(dark: false), 3), 7, "a number takes the constant's color")
    XCTAssertEqual(red(load(dark: false), 8), 1, "a directive takes the keyword's color")
    try configure("Dark")
    XCTAssertEqual(load(dark: true)?.theme, "dark", "a bare name, in any case")
    try configure("light", macos: "dark")
    XCTAssertEqual(load(dark: true)?.theme, "dark", "config_macos.json lies over config.json")
  }

  func testUserThemesByFileAndByName() throws {
    try write(config.appendingPathComponent("themes/mine.json"),
              #"{"name": "My Theme", "extends": "builtin://dark", "syntax": {"keyword": [200, 0, 0], "comment": {"color": "Red", "modifier": ["italic"]}, "string": "Default"}}"#)
    try configure("mine.json")
    let palette = load(dark: true)
    XCTAssertEqual(palette?.theme, "My Theme")
    XCTAssertEqual(red(palette, 4), 200, "its own keyword")
    XCTAssertEqual(red(palette, 5), 5, "the rest from the theme it extends")
    XCTAssertEqual(red(palette, 1), 0xCD, "a named color as the Editor draws it")
    XCTAssertEqual(palette?.styles[1]?.italic, true)
    XCTAssertNil(palette?.styles[2], "Default is the text color")
    try configure("my_theme")
    XCTAssertEqual(load(dark: true)?.theme, "My Theme", "by its name, found under themes/")
    try configure("file://" + config.appendingPathComponent("themes/mine.json").path)
    XCTAssertEqual(load(dark: true)?.theme, "My Theme", "by file://")
  }

  func testPartialThemesTakeTheRestByTheirLightness() throws {
    try write(config.appendingPathComponent("themes/sub/pale.json"), #"{"name": "pale", "editor": {"bg": "White"}, "syntax": {"keyword": [9, 9, 9]}}"#)
    try configure("pale")
    var palette = load(dark: false)
    XCTAssertEqual(red(palette, 4), 9)
    XCTAssertEqual(red(palette, 5), 5, "a light partial theme over built-in light")
    try write(config.appendingPathComponent("themes/sub/pale.json"), #"{"name": "pale", "editor": {"bg": [10, 10, 10]}, "syntax": {"keyword": [9, 9, 9]}}"#)
    palette = load(dark: true)
    XCTAssertEqual(red(palette, 4), 9)
    XCTAssertEqual(red(palette, 5), 5)
  }

  func testRefusedAndMissingThemesShowHighContrast() throws {
    try write(config.appendingPathComponent("themes/broken.json"), #"{"syntax": {"keyword": [1, 2, 3]}}"#)
    try configure("broken.json")
    XCTAssertEqual(load(dark: true)?.theme, "high-contrast", "a theme without a name is refused")
    try configure("nowhere")
    XCTAssertEqual(load(dark: true)?.theme, "high-contrast")
    XCTAssertNil(GitSyntaxPalette.load(configDirectory: config, builtinDirectory: nil, dark: true), "no built-in themes, no colors")
  }

  func testAThemeOfTheOtherLightnessGivesWayToTheWindowsOwn() throws {
    try configure("builtin://dark")
    XCTAssertEqual(load(dark: false)?.theme, "light", "a dark theme in a light window: built-in light")
    try configure("light")
    XCTAssertEqual(load(dark: true)?.theme, "dark", "and the other way round")
  }

  /// On a mark its color doesn't read on, a syntax run's marked characters keep the plain text color; off the mark it keeps its own.
  @MainActor
  func testSyntaxColorsGiveWayOnAMarkTheyDontReadOn() throws {
    var diff = GitDiff()
    diff.version = 1
    var line = GitDiffLine(kind: .removed, oldLine: 1, hunk: 0, text: "MMMMMM MMMMMM")
    line.markCount = 1
    line.syntaxCount = 1
    diff.lines = [GitDiffLine(kind: .hunkHeader, hunk: 0, text: "@@ -1 +1 @@"), line]
    diff.runs = [GitDiffRun(start: 0, length: 6), GitDiffRun(start: 0, length: 13, kind: 1)]
    let view = GitDiffLinesView()
    // The comment color is the mark's own red: no contrast at all on it.
    view.palette = GitSyntaxPalette(theme: "t", styles: [1: .init(color: NSColor.systemRed)])
    view.show(diff, query: GitDiffQuery())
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
    let rows = Int(view.lineHeight)..<Int(view.lineHeight * 2)
    // The darkest pixel of a stretch of columns: the glyphs' strokes.
    func darkest(_ columns: Range<Int>) -> NSColor? {
      var best: NSColor?
      for x in Int(textX + metrics.charWidth * CGFloat(columns.lowerBound))..<Int(textX + metrics.charWidth * CGFloat(columns.upperBound)) {
        for y in rows {
          guard let c = rep.colorAt(x: x, y: y) else { continue }
          if best == nil || c.brightnessComponent < best!.brightnessComponent { best = c }
        }
      }
      return best
    }
    // The reddest pixel of a stretch: red strokes stand out from the pale red tint.
    func reddest(_ columns: Range<Int>) -> CGFloat {
      var best: CGFloat = 0
      for x in Int(textX + metrics.charWidth * CGFloat(columns.lowerBound))..<Int(textX + metrics.charWidth * CGFloat(columns.upperBound)) {
        for y in rows { if let c = rep.colorAt(x: x, y: y) { best = max(best, c.redComponent - c.greenComponent) } }
      }
      return best
    }
    let marked = try XCTUnwrap(darkest(0..<6))
    XCTAssertLessThan(marked.brightnessComponent, 0.3, "on the mark: the plain (dark) text color")
    XCTAssertGreaterThan(reddest(7..<13), 0.5, "off the mark: the comment's own red")
    XCTAssertLessThan(GitDiffLinesView.contrast(NSColor(srgbRed: 106 / 255, green: 153 / 255, blue: 85 / 255, alpha: 1),
                                                NSColor(srgbRed: 31 / 255, green: 90 / 255, blue: 48 / 255, alpha: 1)), 3,
                      "the dark theme's comment on the dark added mark is the case this is for")
  }

  /// A keyword drawn in the palette's color.
  @MainActor
  func testSyntaxRunsAreDrawnInTheirColors() throws {
    var diff = GitDiff()
    diff.version = 1
    var line = GitDiffLine(kind: .context, oldLine: 1, newLine: 1, hunk: 0, text: "return value")
    line.syntaxCount = 1
    diff.lines = [GitDiffLine(kind: .hunkHeader, hunk: 0, text: "@@ -1 +1 @@"), line]
    diff.runs = [GitDiffRun(start: 0, length: 6, kind: 4)]
    let view = GitDiffLinesView()
    view.palette = GitSyntaxPalette(theme: "t", styles: [4: .init(color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))])
    view.show(diff, query: GitDiffQuery())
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
    let metrics = GitTextMetrics(view.font)
    let textX = (CGFloat(3) * metrics.charWidth + 8) * 2 + metrics.charWidth * 2
    let rows = Int(view.lineHeight)..<Int(view.lineHeight * 2)
    func reddest(_ columns: Range<Int>) -> CGFloat {
      var best: CGFloat = 0
      for x in Int(textX + metrics.charWidth * CGFloat(columns.lowerBound))..<Int(textX + metrics.charWidth * CGFloat(columns.upperBound)) {
        for y in rows {
          guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
          best = max(best, c.redComponent - max(c.greenComponent, c.blueComponent))
        }
      }
      return best
    }
    XCTAssertGreaterThan(reddest(0..<6), 0.5, "the keyword is red")
    XCTAssertLessThan(reddest(7..<12), 0.2, "the rest is the text color")
  }
}
