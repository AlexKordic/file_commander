import AppKit
import CoreText
import FCKit
import SwiftUI

// MARK: - Wrapping and sideways scrolling (spec 8.3)

/// Measures diff text in one font: where long lines break when they wrap, and how wide they are when they don't.
struct GitTextMetrics {
  let font: NSFont
  let charWidth: CGFloat
  private let fixedPitch: Bool

  init(_ font: NSFont) {
    self.font = font
    charWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
    fixedPitch = font.isFixedPitch
  }

  /// Plain ASCII in a fixed-pitch font is measured by counting; everything else by Core Text.
  private func counts(_ text: String) -> Bool { fixedPitch && text.utf8.allSatisfy { $0 < 0x80 } }

  /// The UTF-16 offsets where the continuation rows of `text` start, so that each row fits in `width`:
  /// after a space where the row has one past its indentation, else where the row is full.
  func breaks(_ text: String, width: CGFloat) -> [Int] {
    guard width >= charWidth else { return [] }
    if counts(text) {
      let units = Array(text.utf16)
      let columns = max(1, Int((width + 0.01) / charWidth))
      var out: [Int] = []
      var start = 0
      while units.count - start > columns {
        let limit = start + columns
        var next = limit
        if units[limit] == 0x20 {
          // The row is full exactly at a word's end: the space after it hangs off the row.
          next = limit + 1
        } else {
          var firstText = start
          while firstText < limit && units[firstText] == 0x20 { firstText += 1 }
          var b = limit
          while b > firstText + 1 {
            if units[b - 1] == 0x20 { next = b; break }
            b -= 1
          }
        }
        if next < units.count { out.append(next) }
        start = next
      }
      return out
    }
    let attributed = NSAttributedString(string: text, attributes: [.font: font])
    let length = attributed.length
    let typesetter = CTTypesetterCreateWithAttributedString(attributed)
    var out: [Int] = []
    var start = 0
    while start < length {
      var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
      if count <= 0 { count = max(1, CTTypesetterSuggestClusterBreak(typesetter, start, Double(width))) }
      start += count
      if start < length { out.append(start) }
    }
    return out
  }

  /// How wide `text` is on one row.
  func width(_ text: String) -> CGFloat {
    if counts(text) { return CGFloat(text.utf16.count) * charWidth }
    return (text as NSString).size(withAttributes: [.font: font]).width
  }
}

/// Where a column of text starts in a diff view, and how wide it may be.
struct GitTextColumn: Equatable {
  var x: CGFloat
  var width: CGFloat
}

/// What both diff views share. An item (a diff line, or a side-by-side row) takes one row, or more when its text wraps.
/// Without wrapping, the text scrolls sideways under a gutter that stays, with a bar at the bottom of what is visible.
class GitDiffCanvas: NSView {
  var theme: ThemeStore?
  /// Long lines wrap onto more rows; else they run on and the text scrolls sideways.
  var wraps = false {
    didSet {
      guard wraps != oldValue else { return }
      scrollX = 0
      contentChanged()
    }
  }

  // Since macOS 14 a view isn't clipped to its frame unless it asks, and AppKit may hand draw(_:) more than the frame: a commit's page stacks diffs under its message, and an unclipped diff painted over them.
  override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true }
  required init?(coder: NSCoder) { super.init(coder: coder); clipsToBounds = true }

  override var isFlipped: Bool { true }

  var font: NSFont { theme?.nsFont("git.diff.text") ?? .monospacedSystemFont(ofSize: 12, weight: .regular) }
  var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + 3 }

  // MARK: What a view says about its content

  /// How many items there are.
  var itemCount: Int { 0 }
  /// The text of an item in each text column (nil where a column has none); empty for items that never wrap, such as hunk headers.
  func columnTexts(_ item: Int) -> [String?] { [] }
  /// The text columns at this view width.
  func textColumns(width: CGFloat, metrics: GitTextMetrics) -> [GitTextColumn] { [] }

  /// Called by a view when its items change.
  func contentChanged() {
    generation &+= 1
    layouts.removeAll()
    widest = nil
    scrollX = min(scrollX, maxScrollX)
    invalidateIntrinsicContentSize()
    needsDisplay = true
  }

  // MARK: Rows

  struct Layout {
    /// The first row of each item, then the number of rows: item i takes rows rowStart[i]..<rowStart[i + 1].
    var rowStart: [Int]
    /// For items that wrap, the break offsets of each text column.
    var breaks: [Int: [[Int]]]
    var rows: Int { rowStart.last ?? 0 }
  }

  private struct LayoutKey: Equatable {
    var width: CGFloat, font: String, size: CGFloat, wraps: Bool, generation: Int
  }

  private var generation = 0
  // A few widths are kept, since SwiftUI asks for more than one while it lays out a page.
  private var layouts: [(key: LayoutKey, layout: Layout)] = []

  func layout(width: CGFloat) -> Layout {
    let font = self.font
    let key = LayoutKey(width: width, font: font.fontName, size: font.pointSize, wraps: wraps, generation: generation)
    if let hit = layouts.first(where: { $0.key == key }) { return hit.layout }
    let metrics = GitTextMetrics(font)
    let columns = textColumns(width: width, metrics: metrics)
    let wrapping = wraps && !columns.isEmpty && columns.allSatisfy { $0.width >= metrics.charWidth * 4 }
    var rowStart: [Int] = []
    rowStart.reserveCapacity(itemCount + 1)
    var breaks: [Int: [[Int]]] = [:]
    var row = 0
    for item in 0..<itemCount {
      rowStart.append(row)
      var rows = 1
      if wrapping {
        let texts = columnTexts(item)
        let found = texts.indices.map { i in i < columns.count ? texts[i].map { metrics.breaks($0, width: columns[i].width) } ?? [] : [] }
        let most = found.map(\.count).max() ?? 0
        if most > 0 {
          breaks[item] = found
          rows += most
        }
      }
      row += rows
    }
    rowStart.append(row)
    let layout = Layout(rowStart: rowStart, breaks: breaks)
    layouts.insert((key, layout), at: 0)
    if layouts.count > 3 { layouts.removeLast() }
    return layout
  }

  var currentLayout: Layout { layout(width: bounds.width) }

  func height(forWidth width: CGFloat) -> CGFloat { CGFloat(layout(width: width).rows) * lineHeight }

  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width)) }

  /// The item drawn at this height, if any.
  func item(atY y: CGFloat) -> Int? {
    guard y >= 0, itemCount > 0 else { return nil }
    let starts = currentLayout.rowStart
    let row = Int(y / lineHeight)
    guard row < starts[starts.count - 1] else { return nil }
    var lo = 0, hi = starts.count - 1
    while lo + 1 < hi {
      let mid = (lo + hi) / 2
      if starts[mid] <= row { lo = mid } else { hi = mid }
    }
    return lo
  }

  /// Where an item is drawn, across the whole width.
  func rect(of item: Int) -> NSRect {
    let starts = currentLayout.rowStart
    guard item >= 0, item + 1 < starts.count else { return .zero }
    return NSRect(x: 0, y: CGFloat(starts[item]) * lineHeight, width: bounds.width, height: CGFloat(starts[item + 1] - starts[item]) * lineHeight)
  }

  /// The items that touch a rectangle.
  func items(in rect: NSRect) -> Range<Int> {
    guard let first = item(atY: max(0, rect.minY)) else { return 0..<0 }
    let last = item(atY: rect.maxY - 0.5) ?? itemCount - 1
    return first..<max(first, last) + 1
  }

  /// Scrolls the page so an item, and `extraRows` rows below it, are visible.
  func reveal(_ item: Int, extraRows: Int = 0) {
    guard item >= 0, item < itemCount else { return }
    let r = rect(of: item)
    scrollToVisible(NSRect(x: 0, y: r.minY, width: 1, height: r.height + CGFloat(extraRows) * lineHeight))
  }

  /// Draws `text` from `x`, broken at `breaks`, one piece per row from `y`, clipped to `clip`. Syntax runs take their colors
  /// from `palette`; change marks get `markColor` behind them; both are sorted UTF-16 ranges of the text. Rows outside what is
  /// being drawn are skipped.
  func drawText(_ text: String, marks: [GitShownRun] = [], markColor: NSColor? = nil, quietMarkColor: NSColor? = nil, syntax: [GitShownRun] = [],
                palette: GitSyntaxPalette? = nil, breaks: [Int], x: CGFloat, y: CGFloat, clip: NSRect, attributes: [NSAttributedString.Key: Any]) {
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath.clip(clip)
    let visible = NSGraphicsContext.current?.cgContext.boundingBoxOfClipPath ?? clip
    let string = text as NSString
    let starts = [0] + breaks
    let marking = markColor != nil && !marks.isEmpty, coloring = palette != nil && !syntax.isEmpty
    var firstMark = 0, firstRun = 0
    // Within a row, each run in turn: the ranges of those that cross it.
    func crossing(_ runs: [GitShownRun], from first: inout Int, _ start: Int, _ end: Int, _ body: (GitShownRun, NSRange) -> Void) {
      while first < runs.count && Int(runs[first].end) <= start { first += 1 }
      var k = first
      while k < runs.count && Int(runs[k].start) < end {
        let from = max(Int(runs[k].start), start) - start, to = min(Int(runs[k].end), end) - start
        if to > from { body(runs[k], NSRange(location: from, length: to - from)) }
        k += 1
      }
    }
    for row in Self.rowsToDraw(count: starts.count, y: y, lineHeight: lineHeight, visible: visible) {
      let start = starts[row]
      let rowY = y + CGFloat(row) * lineHeight
      let end = row + 1 < starts.count ? starts[row + 1] : string.length
      let piece = breaks.isEmpty ? text : string.substring(with: NSRange(location: start, length: end - start))
      guard marking || coloring else {
        (piece as NSString).draw(at: NSPoint(x: x, y: rowY), withAttributes: attributes)
        continue
      }
      let attributed = NSMutableAttributedString(string: piece, attributes: attributes)
      if coloring, let palette {
        crossing(syntax, from: &firstRun, start, end) { run, range in
          guard let style = palette.styles[run.kind] else { return }
          attributed.addAttribute(.foregroundColor, value: style.color, range: range)
          if style.bold || style.italic, let font = attributes[.font] as? NSFont {
            attributed.addAttribute(.font, value: styled(font, bold: style.bold, italic: style.italic), range: range)
          }
          // On a mark the syntax color doesn't read on (a dark theme's comment green on the added mark), the marked characters keep
          // the plain text color.
          guard marking, let markColor, let plain = attributes[.foregroundColor] as? NSColor else { return }
          for mark in marks where mark.start < run.end && mark.end > run.start {
            let behind = mark.flags & GitDiffRun.unimportant != 0 ? quietMarkColor ?? markColor : markColor
            guard Self.contrast(style.color, behind) < Self.minimumContrast else { continue }
            let from = max(Int(mark.start), Int(run.start), start) - start, to = min(Int(mark.end), Int(run.end), end) - start
            if to > from { attributed.addAttribute(.foregroundColor, value: plain, range: NSRange(location: from, length: to - from)) }
          }
        }
      }
      if marking, let markColor {
        // A mark the rules call unimportant is drawn quieter (spec 8.3).
        crossing(marks, from: &firstMark, start, end) { run, range in
          let color = run.flags & GitDiffRun.unimportant != 0 ? quietMarkColor ?? markColor : markColor
          attributed.addAttribute(.backgroundColor, value: color, range: range)
        }
      }
      attributed.draw(at: NSPoint(x: x, y: rowY))
    }
    NSGraphicsContext.restoreGraphicsState()
  }

  /// The rows of a line starting at `y` that touch what is being drawn; the others are skipped, so a long wrapped line costs what
  /// is on screen.
  static func rowsToDraw(count: Int, y: CGFloat, lineHeight: CGFloat, visible: NSRect) -> Range<Int> {
    guard count > 0, lineHeight > 0 else { return 0..<0 }
    let first = max(0, Int(((visible.minY - y) / lineHeight).rounded(.down)))
    let last = min(count, Int(((visible.maxY - y) / lineHeight).rounded(.up)))
    return first < last ? first..<last : 0..<0
  }

  /// The least contrast a syntax color must have on a mark to be drawn on it (WCAG's minimum for large text).
  static let minimumContrast: CGFloat = 3

  /// The WCAG contrast ratio of two colors, as drawn in the current appearance (alpha left aside).
  static func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
    func luminance(_ color: NSColor) -> CGFloat? {
      guard let c = color.usingColorSpace(.sRGB) else { return nil }
      func linear(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
      return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }
    guard let la = luminance(a), let lb = luminance(b) else { return 21 }
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
  }

  private var styledFonts: [String: NSFont] = [:]
  /// The diff's font in bold or italic, for a theme that asks for them.
  private func styled(_ font: NSFont, bold: Bool, italic: Bool) -> NSFont {
    let key = "\(font.fontName) \(font.pointSize) \(bold) \(italic)"
    if let found = styledFonts[key] { return found }
    var traits: NSFontTraitMask = []
    if bold { traits.insert(.boldFontMask) }
    if italic { traits.insert(.italicFontMask) }
    let made = NSFontManager.shared.convert(font, toHaveTrait: traits)
    styledFonts[key] = made
    return made
  }

  /// The syntax colors; nil draws the text in one color.
  var palette: GitSyntaxPalette? {
    didSet { if palette != oldValue { needsDisplay = true } }
  }

  /// The colors behind the changed characters of an added and of a removed line (spec 8.1), and behind those the rules say
  /// don't matter (spec 8.3).
  func markColors() -> (added: NSColor, removed: NSColor, quiet: NSColor) {
    (theme?.nsColor("git.diff.added.text") ?? NSColor.systemGreen.withAlphaComponent(0.3),
     theme?.nsColor("git.diff.removed.text") ?? NSColor.systemRed.withAlphaComponent(0.3),
     theme?.nsColor("git.diff.unimportant.mark") ?? NSColor.secondaryLabelColor.withAlphaComponent(0.18))
  }

  /// The text color of a line the rules say doesn't matter.
  func quietTextColor() -> NSColor { theme?.nsColor("git.diff.unimportant.text") ?? .secondaryLabelColor }

  /// What an unimportant line's tint is multiplied by.
  static let quietTint: CGFloat = 0.45

  // MARK: Sideways

  /// How far the text is scrolled sideways.
  private(set) var scrollX: CGFloat = 0
  private var widest: (key: String, width: CGFloat)?

  /// How far the text can scroll sideways: the widest text past its column, when lines don't wrap.
  var maxScrollX: CGFloat {
    guard !wraps, itemCount > 0 else { return 0 }
    let metrics = GitTextMetrics(font)
    guard let column = textColumns(width: bounds.width, metrics: metrics).map(\.width).min(), column > 0 else { return 0 }
    return max(0, widestText(metrics) + metrics.charWidth - column)
  }

  private func widestText(_ metrics: GitTextMetrics) -> CGFloat {
    let key = "\(generation) \(metrics.font.fontName) \(metrics.font.pointSize)"
    if let widest, widest.key == key { return widest.width }
    var most: CGFloat = 0
    for item in 0..<itemCount {
      for case let text? in columnTexts(item) { most = max(most, metrics.width(text)) }
    }
    widest = (key, most)
    return most
  }

  func scrollSideways(to x: CGFloat) {
    let clamped = min(max(0, x), maxScrollX)
    guard clamped != scrollX else { return }
    scrollX = clamped
    needsDisplay = true
  }

  override func setFrameSize(_ newSize: NSSize) {
    let resized = newSize != frame.size
    super.setFrameSize(newSize)
    // The layer keeps its old picture when only the frame changes: a diff that got shorter (Ignore Whitespace, fewer context lines) showed its rows a row too low with the last one cut off.
    if resized { needsDisplay = true }
    if scrollX > 0 { scrollSideways(to: scrollX) }
  }

  private enum Axis { case sideways, vertical }
  private var axis: Axis?

  /// A swipe or wheel turn that is mostly sideways scrolls the text; the rest goes on to the page.
  override func scrollWheel(with event: NSEvent) {
    if event.phase == .began || event.phase == .mayBegin || (event.phase.isEmpty && event.momentumPhase.isEmpty) { axis = nil }
    if axis == nil, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
      axis = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && maxScrollX > 0 ? .sideways : .vertical
    }
    guard axis == .sideways else { super.scrollWheel(with: event); return }
    let step = event.hasPreciseScrollingDeltas ? 1 : GitTextMetrics(font).charWidth * 3
    scrollSideways(to: scrollX - event.scrollingDeltaX * step)
    showBar()
  }

  // MARK: The sideways bar

  private var barUntil = Date.distantPast
  private var barGrab: CGFloat?
  private var barDrawn: NSRect?
  private var pointerInside = false
  private var hoverArea: NSTrackingArea?
  private var barHides = 0

  private var barVisible: Bool {
    guard maxScrollX > 0 else { return false }
    return barGrab != nil || Date() < barUntil || (pointerInside && NSScroller.preferredScrollerStyle == .legacy)
  }

  /// The bar's track, along the bottom of the visible part of the view, under the text columns.
  private func barTrack() -> NSRect? {
    guard !wraps else { return nil }
    let visible = visibleRect
    guard !visible.isEmpty, let first = textColumns(width: bounds.width, metrics: GitTextMetrics(font)).first else { return nil }
    return NSRect(x: first.x, y: visible.maxY - 10, width: max(0, bounds.width - first.x - 6), height: 8)
  }

  private func barKnob(in track: NSRect) -> NSRect {
    let most = maxScrollX
    let column = textColumns(width: bounds.width, metrics: GitTextMetrics(font)).first?.width ?? track.width
    let width = min(track.width, max(30, track.width * column / (column + most)))
    let x = track.minX + (track.width - width) * (most > 0 ? scrollX / most : 0)
    return NSRect(x: x, y: track.minY + 1, width: width, height: track.height - 2)
  }

  /// Draws the bar last, over the text, when it is shown.
  func drawBar() {
    guard barVisible, let track = barTrack() else { barDrawn = nil; return }
    if NSScroller.preferredScrollerStyle == .legacy {
      NSColor.secondaryLabelColor.withAlphaComponent(0.1).setFill()
      NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
    }
    let knob = barKnob(in: track)
    NSColor.secondaryLabelColor.withAlphaComponent(barGrab != nil ? 0.75 : 0.5).setFill()
    NSBezierPath(roundedRect: knob, xRadius: knob.height / 2, yRadius: knob.height / 2).fill()
    barDrawn = track
  }

  private func redrawBar() {
    if let barDrawn { setNeedsDisplay(barDrawn.insetBy(dx: -2, dy: -2)) }
    if let track = barTrack() { setNeedsDisplay(track.insetBy(dx: -2, dy: -2)) }
  }

  /// Shows the bar for a moment, as overlay scroll bars do.
  func showBar() {
    guard maxScrollX > 0 else { return }
    barUntil = Date().addingTimeInterval(1.2)
    redrawBar()
    barHides &+= 1
    let token = barHides
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) { [weak self] in
      guard let self, self.barHides == token else { return }
      self.redrawBar()
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
    addTrackingArea(area)
    hoverArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    pointerInside = true
    showBar()
  }

  override func mouseMoved(with event: NSEvent) {
    // Near the bottom of what is visible, the bar shows so it can be grabbed.
    let point = convert(event.locationInWindow, from: nil)
    if point.y > visibleRect.maxY - 28 { showBar() }
  }

  override func mouseExited(with event: NSEvent) {
    pointerInside = false
    redrawBar()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
    if let clip = enclosingScrollView?.contentView {
      NotificationCenter.default.addObserver(self, selector: #selector(pageScrolled), name: NSView.boundsDidChangeNotification, object: clip)
    }
  }

  /// The page scrolled: the bar moves with the bottom of what is visible.
  @objc private func pageScrolled() {
    if barDrawn != nil || barVisible { redrawBar() }
  }

  /// A press on the bar: drags the knob, or moves it to the press. True when the bar took it.
  func barMouseDown(_ event: NSEvent) -> Bool {
    guard barVisible, let track = barTrack() else { return false }
    let point = convert(event.locationInWindow, from: nil)
    guard track.insetBy(dx: 0, dy: -3).contains(point) else { return false }
    let knob = barKnob(in: track)
    if point.x >= knob.minX && point.x <= knob.maxX {
      barGrab = point.x - knob.minX
    } else {
      barGrab = knob.width / 2
      moveKnob(to: point.x, track: track)
    }
    redrawBar()
    return true
  }

  /// A drag that started on the bar. True when it did.
  func barMouseDragged(_ event: NSEvent) -> Bool {
    guard barGrab != nil, let track = barTrack() else { return false }
    moveKnob(to: convert(event.locationInWindow, from: nil).x, track: track)
    return true
  }

  private func moveKnob(to x: CGFloat, track: NSRect) {
    guard let grab = barGrab else { return }
    let knob = barKnob(in: track)
    let room = track.width - knob.width
    guard room > 0 else { return }
    scrollSideways(to: (x - grab - track.minX) / room * maxScrollX)
    showBar()
  }

  override func mouseUp(with event: NSEvent) {
    if barGrab != nil {
      barGrab = nil
      showBar()
    } else {
      super.mouseUp(with: event)
    }
  }
}

// MARK: - Unified

/// A diff drawn natively, line by line: what the Git view shows for every diff, by the user's choice of 2026-12-02 over Fresh
/// pictures (spec 20.4). Read-only; it draws only the lines in view, so a long diff costs what is on screen.
final class GitDiffLinesView: GitDiffCanvas {
  /// The document's runs, which the lines' `runStart` and counts point into; set before `lines`.
  var runs: [GitDiffRun] = []
  /// The document shown, so a SwiftUI update reloads only when it changed.
  var shownDocument: (query: GitDiffQuery, version: UInt64)?
  var lines: [GitDiffLine] = [] {
    didSet {
      var builder = GitLineBuilder()
      let runs = runs
      shown = lines.map { line in
        guard line.kind != .hunkHeader else { return GitShownLine(text: line.text) }
        return builder.build(line.text, marks: Self.slice(runs, line.runStart, line.markCount),
                             syntax: Self.slice(runs, line.runStart + line.markCount, line.syntaxCount))
      }
      gutterDigits = max(3, String(lines.reduce(0) { max($0, $1.oldLine, $1.newLine) }).count)
      if let cursor = cursorLine, cursor >= lines.count { cursorLine = lines.isEmpty ? nil : lines.count - 1 }
      // The same rows read again (new colors, new rules): the lines chosen stay chosen.
      let same = oldValue.count == lines.count
        && zip(oldValue, lines).allSatisfy { $0.kind == $1.kind && $0.oldLine == $1.oldLine && $0.newLine == $1.newLine && $0.text == $1.text }
      if !same { anchorLine = nil }
      contentChanged()
    }
  }
  /// The line under the cursor, for Open in Editor (F4) and the hunk commands.
  var cursorLine: Int? { didSet { needsDisplay = true } }
  var onCursor: ((Int) -> Void)?
  var onOpenInEditor: ((GitDiffLine) -> Void)?
  var menuItems: ((GitDiffLine) -> [NSMenuItem])?
  /// The query this document answers, so actions know which diff they act on.
  var query = GitDiffQuery()
  /// Buttons on each hunk header row ("Stage Hunk", "Discard Hunk…"), and what pressing one does.
  var hunkActions: [String] = []
  var onHunkAction: ((Int, Int) -> Void)?
  /// Lines chosen for staging: from the anchor to the cursor.
  var anchorLine: Int? { didSet { needsDisplay = true } }
  weak var controller: GitController?
  private var actionRects: [(row: Int, action: Int, rect: NSRect)] = []
  /// Each line as drawn: tabs expanded, hidden characters made visible, its marks in that text.
  private var shown: [GitShownLine] = []
  private var gutterDigits = 3

  /// A line's runs of one kind in the document's run list; empty when they don't fit in it.
  static func slice(_ runs: [GitDiffRun], _ start: Int, _ count: Int) -> ArraySlice<GitDiffRun> {
    count > 0 && start >= 0 && start + count <= runs.count ? runs[start..<start + count] : []
  }

  /// For each shown row, the document's row it stands for (spec 8.3: rows hide under Ignore Unimportant Differences).
  private(set) var documentRows: [Int] = []
  /// Per hunk, how many changed lines are hidden in it.
  private(set) var hiddenByHunk: [Int: Int] = [:]
  private var shownHiding = false

  /// Shows a document, unless it is the one shown; with `hiding`, its unimportant changes are hidden.
  func show(_ diff: GitDiff, query: GitDiffQuery, hiding: Bool = false) {
    if let shownDocument, shownDocument.query == query, shownDocument.version == diff.version, shownHiding == hiding, documentRows.count == lines.count,
       !lines.isEmpty || diff.lines.isEmpty { return }
    shownDocument = (query, diff.version)
    shownHiding = hiding
    let presentation = GitDiffPresentation.make(diff, hiding: hiding)
    documentRows = presentation.rows
    hiddenByHunk = presentation.hidden
    runs = diff.runs
    lines = presentation.lines
  }

  /// The document's row of a shown row.
  func documentRow(_ row: Int) -> Int { documentRows.indices.contains(row) && documentRows.count == lines.count ? documentRows[row] : row }

  /// The rows the stage and discard commands act on: the chosen lines, else the hunk under the cursor.
  /// As rows of the document, which staging acts on; a hidden or context row is never chosen.
  func rows() -> [Int]? {
    guard let cursor = cursorLine, lines.indices.contains(cursor) else { return nil }
    if let anchor = anchorLine, anchor != cursor {
      return Array(min(anchor, cursor)...max(anchor, cursor)).filter { lines[$0].kind == .added || lines[$0].kind == .removed }.map(documentRow)
    }
    if lines[cursor].kind == .added || lines[cursor].kind == .removed, anchorLine == cursor { return [documentRow(cursor)] }
    // The hunk: its header row stands for it.
    let hunk = lines[cursor].hunk
    return lines.firstIndex(where: { $0.kind == .hunkHeader && $0.hunk == hunk }).map { [documentRow($0)] }
  }

  override func becomeFirstResponder() -> Bool {
    controller?.activeDiff = self
    needsDisplay = true
    return true
  }

  override func resignFirstResponder() -> Bool {
    if controller?.activeDiff === self { controller?.activeDiff = nil }
    needsDisplay = true
    return true
  }

  override var acceptsFirstResponder: Bool { true }

  override var itemCount: Int { lines.count }
  override func columnTexts(_ item: Int) -> [String?] { lines[item].kind == .hunkHeader ? [] : [shown[item].text] }

  private func numberWidth(_ metrics: GitTextMetrics) -> CGFloat { CGFloat(gutterDigits) * metrics.charWidth + 8 }
  private func gutter(_ metrics: GitTextMetrics) -> CGFloat { numberWidth(metrics) * 2 + metrics.charWidth * 2 }

  override func textColumns(width: CGFloat, metrics: GitTextMetrics) -> [GitTextColumn] {
    let x = gutter(metrics)
    return [GitTextColumn(x: x, width: max(0, width - x - 8))]
  }

  override func draw(_ dirtyRect: NSRect) {
    let dirtyRect = dirtyRect.intersection(bounds)
    guard !dirtyRect.isEmpty else { return }
    let metrics = GitTextMetrics(font)
    let font = metrics.font
    let height = lineHeight
    let numberWidth = numberWidth(metrics)
    let gutter = gutter(metrics)
    (theme?.nsColor("editor.background") ?? .textBackgroundColor).setFill()
    dirtyRect.fill()
    let layout = currentLayout
    let range = items(in: dirtyRect)
    let textColor = theme?.nsColor("git.diff.text") ?? .labelColor
    let numberColor = theme?.nsColor("git.diff.line_number") ?? .tertiaryLabelColor
    let added = theme?.nsColor("git.diff.added.line") ?? NSColor.systemGreen.withAlphaComponent(0.12)
    let removed = theme?.nsColor("git.diff.removed.line") ?? NSColor.systemRed.withAlphaComponent(0.12)
    let hunk = theme?.nsColor("git.diff.hunk") ?? NSColor.systemBlue.withAlphaComponent(0.08)
    let gap = theme?.nsColor("git.diff.gap") ?? .secondaryLabelColor
    let marks = markColors()
    let quietText = quietTextColor()
    let numberAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: numberColor]
    let chosen: ClosedRange<Int>? = {
      guard let cursor = cursorLine, let anchor = anchorLine else { return nil }
      return min(anchor, cursor)...max(anchor, cursor)
    }()
    actionRects.removeAll { range.contains($0.row) }
    let actionFont = NSFont.systemFont(ofSize: max(10, font.pointSize - 1), weight: .medium)
    for index in range {
      let line = lines[index]
      let rect = NSRect(x: 0, y: CGFloat(layout.rowStart[index]) * height, width: bounds.width,
                        height: CGFloat(layout.rowStart[index + 1] - layout.rowStart[index]) * height)
      let y = rect.minY
      // A line the rules say doesn't matter: its tint fainter, its text quiet and without syntax colors (spec 8.3).
      let quiet = line.flags & GitDiffPresentation.unimportant != 0 && (line.kind == .added || line.kind == .removed)
      switch line.kind {
      case .added: (quiet ? added.withAlphaComponent(added.alphaComponent * Self.quietTint) : added).setFill(); rect.fill()
      case .removed: (quiet ? removed.withAlphaComponent(removed.alphaComponent * Self.quietTint) : removed).setFill(); rect.fill()
      case .hunkHeader: hunk.setFill(); rect.fill()
      default: break
      }
      if let chosen, chosen.contains(index), line.kind != .hunkHeader {
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        rect.fill()
      } else if index == cursorLine {
        NSColor.controlAccentColor.withAlphaComponent(window?.firstResponder === self ? 0.18 : 0.08).setFill()
        rect.fill()
      }
      let baseline = y + 1.5
      if line.kind == .hunkHeader {
        // The hunk's buttons at the right end of its header line (spec 7.3); the header's text stops before them.
        var right = bounds.width - 10
        for (actionIndex, title) in hunkActions.enumerated().reversed() {
          let lines = chosen != nil && cursorLine.map({ self.lines[$0].hunk == line.hunk }) == true
          var label = lines ? title.replacingOccurrences(of: "Hunk", with: "Lines") : title
          // A hunk with hidden lines stages them too, and says so (spec 8.3).
          if !lines, title.contains("Hunk"), let hidden = hiddenByHunk[line.hunk], hidden > 0 {
            label += hidden == 1 ? " (1 hidden line)" : " (\(hidden) hidden lines)"
          }
          let size = (label as NSString).size(withAttributes: [.font: actionFont])
          let box = NSRect(x: right - size.width - 12, y: y + 1, width: size.width + 12, height: height - 2)
          NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
          NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
          (label as NSString).draw(at: NSPoint(x: box.minX + 6, y: box.minY + (box.height - size.height) / 2),
                                   withAttributes: [.font: actionFont, .foregroundColor: NSColor.controlAccentColor])
          actionRects.append((index, actionIndex, box))
          right = box.minX - 6
        }
        drawText(line.text, breaks: [], x: 8, y: baseline, clip: NSRect(x: 0, y: y, width: max(0, right - 4), height: height),
                 attributes: [.font: font, .foregroundColor: gap])
        continue
      }
      if line.oldLine > 0 {
        let s = String(line.oldLine) as NSString
        let w = s.size(withAttributes: numberAttrs).width
        s.draw(at: NSPoint(x: numberWidth - w - 4, y: baseline), withAttributes: numberAttrs)
      }
      if line.newLine > 0 {
        let s = String(line.newLine) as NSString
        let w = s.size(withAttributes: numberAttrs).width
        s.draw(at: NSPoint(x: numberWidth * 2 - w - 4, y: baseline), withAttributes: numberAttrs)
      }
      let marker: String
      switch line.kind {
      case .added: marker = "+"
      case .removed: marker = "−"
      case .noNewline: marker = "\\"
      default: marker = " "
      }
      (marker as NSString).draw(at: NSPoint(x: numberWidth * 2 + 2, y: baseline), withAttributes: [.font: font, .foregroundColor: numberColor])
      // Invisible and direction-changing characters are shown, never hidden (spec 8.3).
      drawText(shown[index].text, marks: shown[index].marks, markColor: line.kind == .added ? marks.added : line.kind == .removed ? marks.removed : nil,
               quietMarkColor: marks.quiet, syntax: shown[index].syntax, palette: quiet ? nil : palette, breaks: layout.breaks[index]?.first ?? [],
               x: gutter - scrollX, y: baseline,
               clip: NSRect(x: gutter, y: y, width: max(0, bounds.width - gutter), height: rect.height),
               attributes: [.font: font, .foregroundColor: line.kind == .noNewline ? gap : quiet ? quietText : textColor])
    }
    drawBar()
  }

  /// Tabs expanded, and characters that would hide text drawn as marks.
  static func visible(_ text: String) -> String {
    var out = ""
    out.reserveCapacity(text.count)
    var column = 0
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x09:
        let spaces = 4 - column % 4
        out += String(repeating: " ", count: spaces)
        column += spaces
        continue
      case 0x0D: out += "␍"
      case 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF: out += "⟨U+\(String(scalar.value, radix: 16, uppercase: true))⟩"
      default:
        if scalar.value < 0x20 { out += "⟨\(String(scalar.value, radix: 16))⟩" } else { out.unicodeScalars.append(scalar) }
      }
      column += 1
    }
    return out
  }

  private func lineIndex(at point: NSPoint) -> Int? { item(atY: point.y) }

  override func mouseDown(with event: NSEvent) {
    if barMouseDown(event) { return }
    window?.makeFirstResponder(self)
    let point = convert(event.locationInWindow, from: nil)
    if let hit = actionRects.first(where: { $0.rect.contains(point) }) {
      // Lines chosen in this hunk go instead of the whole hunk.
      if let rows = rows(), let cursor = cursorLine, lines[cursor].hunk == lines[hit.row].hunk, anchorLine != nil {
        onLinesAction?(rows, hit.action)
      } else {
        onHunkAction?(documentRow(hit.row), hit.action)
      }
      return
    }
    guard let index = lineIndex(at: point) else { return }
    if event.modifierFlags.contains(.shift), cursorLine != nil {
      if anchorLine == nil { anchorLine = cursorLine }
    } else {
      anchorLine = lines[index].kind == .added || lines[index].kind == .removed ? index : nil
    }
    cursorLine = index
    onCursor?(index)
    if event.clickCount == 2 { onOpenInEditor?(lines[index]) }
  }

  override func mouseDragged(with event: NSEvent) {
    if barMouseDragged(event) { return }
    guard let index = lineIndex(at: convert(event.locationInWindow, from: nil)), index != cursorLine else { return }
    if anchorLine == nil { anchorLine = cursorLine }
    cursorLine = index
    autoscroll(with: event)
  }

  /// What pressing a hunk button does with chosen lines instead of the whole hunk.
  var onLinesAction: (([Int], Int) -> Void)?

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let index = lineIndex(at: convert(event.locationInWindow, from: nil)) else { return nil }
    let line = lines[index]
    let menu = NSMenu()
    menu.addItem(ClosureMenuItem(title: "Open in Editor at This Line") { [weak self] in self?.onOpenInEditor?(line) })
    menu.addItem(ClosureMenuItem(title: "Copy Line") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(line.text, forType: .string)
    })
    for item in menuItems?(line) ?? [] { menu.addItem(item) }
    // History of the lines under the selection, or of the file (spec 15.1).
    if let controller, !query.path.isEmpty {
      let lo = min(anchorLine ?? index, cursorLine ?? index), hi = max(anchorLine ?? index, cursorLine ?? index)
      let range = (anchorLine != nil && (lo...hi).contains(index)) ? Array(lo...hi) : [index]
      let numbers = range.compactMap { i -> Int? in
        guard lines.indices.contains(i) else { return nil }
        return lines[i].newLine > 0 ? lines[i].newLine : lines[i].oldLine > 0 ? lines[i].oldLine : nil
      }
      let path = query.path
      menu.addItem(.separator())
      if let first = numbers.min(), let last = numbers.max() {
        menu.addItem(ClosureMenuItem(title: first == last ? "History of This Line" : "History of These Lines") { controller.linesHistory(path, from: first, to: last) })
      }
      menu.addItem(ClosureMenuItem(title: "File History") { controller.fileHistory(path) })
      // Blame at this line: the commit's version for a commit's diff, else the working tree.
      let rev = query.kind == .commit ? query.commit : ""
      let at = max(0, (numbers.first ?? 1) - 1)
      menu.addItem(ClosureMenuItem(title: "Blame") { controller.openBlame(path, rev: rev, line: at) })
    }
    return menu
  }

  override func keyDown(with event: NSEvent) {
    let extend = event.modifierFlags.contains(.shift)
    let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    switch event.keyCode {
    case 125, 126:  // Down, Up
      if extend { if anchorLine == nil { anchorLine = cursorLine } } else { anchorLine = nil }
      let next = event.keyCode == 125 ? (cursorLine ?? -1) + 1 : (cursorLine ?? 1) - 1
      if next >= lines.count || next < 0 {
        // Past the end or the start: the next or previous file's row.
        controller?.leaveDiff(down: next >= lines.count)
        return
      }
      cursorLine = next
      if let line = cursorLine { onCursor?(line); reveal(line) }
    case 123 where plain && maxScrollX > 0, 124 where plain && maxScrollX > 0:  // Left, Right: the text sideways, when lines don't wrap
      scrollSideways(to: scrollX + (event.keyCode == 124 ? 8 : -8) * GitTextMetrics(font).charWidth)
      showBar()
    case 53:  // Esc: back to the file's row
      anchorLine = nil
      controller?.leaveDiff(down: nil)
    default:
      super.keyDown(with: event)
    }
  }

  @objc func copy(_ sender: Any?) {
    guard let line = cursorLine, lines.indices.contains(line) else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(lines[line].text, forType: .string)
  }
}

/// The diff lines in SwiftUI, as tall as they are at the width they get.
struct GitDiffLines: NSViewRepresentable {
  let diff: GitDiff
  let theme: ThemeStore
  var palette: GitSyntaxPalette?
  /// View › Ignore Unimportant Differences.
  var hiding = false
  var wraps = false
  var query = GitDiffQuery()
  var controller: GitController?
  var focusKey: String?
  var onCursor: ((GitDiffLine) -> Void)?
  var onOpenInEditor: ((GitDiffLine) -> Void)?

  func makeNSView(context: Context) -> GitDiffLinesView {
    let view = GitDiffLinesView()
    view.theme = theme
    return view
  }

  func updateNSView(_ view: GitDiffLinesView, context: Context) {
    view.theme = theme
    view.palette = palette
    view.show(diff, query: query, hiding: hiding)
    if view.wraps != wraps { view.wraps = wraps }
    let lines = view.lines
    view.query = query
    view.controller = controller
    view.onCursor = { [weak view] index in if let view, view.lines.indices.contains(index) { onCursor?(view.lines[index]) } }
    view.onOpenInEditor = onOpenInEditor
    view.hunkActions = GitController.hunkActions(query)
    let q = query
    view.onHunkAction = { [weak controller] row, action in controller?.hunkAction(q, rows: [row], action: action) }
    view.onLinesAction = { [weak controller] rows, action in controller?.hunkAction(q, rows: rows, action: action) }
    if let focusKey, controller?.diffFocusRequest == focusKey {
      controller?.diffFocusRequest = nil
      DispatchQueue.main.async {
        view.window?.makeFirstResponder(view)
        if view.cursorLine == nil, let first = lines.firstIndex(where: { $0.kind == .added || $0.kind == .removed }) { view.cursorLine = first }
        if let cursor = view.cursorLine { view.reveal(cursor, extraRows: 2) }
      }
    }
    view.needsDisplay = true
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: GitDiffLinesView, context: Context) -> CGSize? {
    // The height depends on the width once lines wrap, so it is measured with this diff's lines and wrapping.
    nsView.show(diff, query: query, hiding: hiding)
    if nsView.wraps != wraps { nsView.wraps = wraps }
    let width = proposal.width ?? 400
    return CGSize(width: width, height: nsView.height(forWidth: width))
  }
}

// MARK: - Side by side (spec 8.1)

/// One row of a side-by-side diff: the old line on the left, the new on the right, either missing as filler; or a hunk header.
struct GitSideRow: Equatable {
  var left: GitDiffLine?
  var right: GitDiffLine?
  var header: String?

  /// Unified lines to rows: context on both sides, and a run of removed lines beside the added lines after it. A removed line
  /// and the added line the engine paired it with share a row; between two pairs the lines left over fill rows by position.
  static func rows(_ lines: [GitDiffLine]) -> [GitSideRow] {
    var out: [GitSideRow] = []
    var removed: [Int] = [], added: [Int] = []
    func fill(_ left: ArraySlice<Int>, _ right: ArraySlice<Int>) {
      for i in 0..<max(left.count, right.count) {
        out.append(GitSideRow(left: i < left.count ? lines[left[left.startIndex + i]] : nil,
                              right: i < right.count ? lines[right[right.startIndex + i]] : nil))
      }
    }
    func flush() {
      var r = 0, a = 0
      for (k, index) in removed.enumerated() {
        let partner = lines[index].pair
        guard partner >= 0, let at = added[a...].firstIndex(of: partner) else { continue }
        fill(removed[r..<k], added[a..<at])
        out.append(GitSideRow(left: lines[index], right: lines[partner]))
        r = k + 1
        a = at + 1
      }
      fill(removed[r...], added[a...])
      removed = []
      added = []
    }
    for (index, line) in lines.enumerated() {
      switch line.kind {
      case .removed:
        if !added.isEmpty { flush() }
        removed.append(index)
      case .added: added.append(index)
      case .hunkHeader: flush(); out.append(GitSideRow(header: line.text))
      case .noNewline: break
      default: flush(); out.append(GitSideRow(left: line, right: line))
      }
    }
    flush()
    return out
  }
}

/// Old on the left, new on the right, aligned line for line with filler where one side has more (spec 8.1).
/// A row that wraps is as tall as its taller side; without wrapping both sides scroll sideways together.
final class GitSideBySideView: GitDiffCanvas {
  /// The document's runs, which the rows' lines point into; set before `rows`.
  var runs: [GitDiffRun] = []
  var rows: [GitSideRow] = [] {
    didSet {
      var builder = GitLineBuilder()
      let runs = runs
      func build(_ line: GitDiffLine) -> GitShownLine {
        builder.build(line.text, marks: GitDiffLinesView.slice(runs, line.runStart, line.markCount),
                      syntax: GitDiffLinesView.slice(runs, line.runStart + line.markCount, line.syntaxCount))
      }
      shown = rows.map { [$0.left.map(build), $0.right.map(build)] }
      digits = max(3, String(rows.compactMap { max($0.left?.oldLine ?? 0, $0.right?.newLine ?? 0) }.max() ?? 0).count)
      contentChanged()
    }
  }
  /// The document shown, so a SwiftUI update reloads only when it changed.
  private var shownDocument: (query: GitDiffQuery, version: UInt64, count: Int, hiding: Bool)?
  var onOpenInEditor: ((GitDiffLine) -> Void)?
  private var shown: [[GitShownLine?]] = []
  private var digits = 3

  /// Shows a document, unless it is the one shown; with `hiding`, its unimportant changes are hidden (spec 8.3).
  func show(_ diff: GitDiff, query: GitDiffQuery, hiding: Bool = false) {
    if let shownDocument, shownDocument.query == query, shownDocument.version == diff.version, shownDocument.count == diff.lines.count,
       shownDocument.hiding == hiding { return }
    shownDocument = (query, diff.version, diff.lines.count, hiding)
    runs = diff.runs
    rows = GitSideRow.rows(GitDiffPresentation.make(diff, hiding: hiding).lines)
  }

  override var itemCount: Int { rows.count }
  override func columnTexts(_ item: Int) -> [String?] { rows[item].header != nil ? [] : shown[item].map { $0?.text } }

  private func numberWidth(_ metrics: GitTextMetrics) -> CGFloat { CGFloat(digits) * metrics.charWidth + 10 }

  override func textColumns(width: CGFloat, metrics: GitTextMetrics) -> [GitTextColumn] {
    let half = width / 2, number = numberWidth(metrics)
    return (0..<2).map { GitTextColumn(x: CGFloat($0) * half + number + 4, width: max(0, half - number - 8)) }
  }

  override func draw(_ dirtyRect: NSRect) {
    let dirtyRect = dirtyRect.intersection(bounds)
    guard !dirtyRect.isEmpty else { return }
    let metrics = GitTextMetrics(font)
    let font = metrics.font
    let height = lineHeight
    (theme?.nsColor("editor.background") ?? .textBackgroundColor).setFill()
    dirtyRect.fill()
    let layout = currentLayout
    let numberWidth = numberWidth(metrics)
    let columns = textColumns(width: bounds.width, metrics: metrics)
    let half = bounds.width / 2
    let textColor = theme?.nsColor("git.diff.text") ?? .labelColor
    let numberColor = theme?.nsColor("git.diff.line_number") ?? .tertiaryLabelColor
    let addedTint = theme?.nsColor("git.diff.added.line") ?? NSColor.systemGreen.withAlphaComponent(0.12)
    let removedTint = theme?.nsColor("git.diff.removed.line") ?? NSColor.systemRed.withAlphaComponent(0.12)
    let hunk = theme?.nsColor("git.diff.hunk") ?? NSColor.systemBlue.withAlphaComponent(0.08)
    let gap = theme?.nsColor("git.diff.gap") ?? .secondaryLabelColor
    let filler = NSColor.secondaryLabelColor.withAlphaComponent(0.06)
    let marks = markColors()
    let quietText = quietTextColor()
    for index in items(in: dirtyRect) {
      let row = rows[index]
      let y = CGFloat(layout.rowStart[index]) * height
      let rowHeight = CGFloat(layout.rowStart[index + 1] - layout.rowStart[index]) * height
      if let header = row.header {
        hunk.setFill()
        NSRect(x: 0, y: y, width: bounds.width, height: rowHeight).fill()
        drawText(header, breaks: [], x: 8, y: y + 1.5, clip: NSRect(x: 0, y: y, width: bounds.width, height: rowHeight),
                 attributes: [.font: font, .foregroundColor: gap])
        continue
      }
      for (side, line) in [(0, row.left), (1, row.right)] {
        let x = CGFloat(side) * half
        let cell = NSRect(x: x, y: y, width: half, height: rowHeight)
        guard let line, let text = shown[index][side] else {
          filler.setFill()
          cell.fill()
          continue
        }
        let quiet = line.flags & GitDiffPresentation.unimportant != 0 && (line.kind == .added || line.kind == .removed)
        let factor = quiet ? Self.quietTint : 1
        if line.kind == .removed { removedTint.withAlphaComponent(removedTint.alphaComponent * factor).setFill(); cell.fill() }
        if line.kind == .added { addedTint.withAlphaComponent(addedTint.alphaComponent * factor).setFill(); cell.fill() }
        let number = side == 0 ? line.oldLine : line.newLine
        if number > 0 {
          let s = String(number) as NSString
          let w = s.size(withAttributes: [.font: font]).width
          s.draw(at: NSPoint(x: x + numberWidth - w - 4, y: y + 1.5), withAttributes: [.font: font, .foregroundColor: numberColor])
        }
        let column = columns[side]
        let breaks = layout.breaks[index].flatMap { side < $0.count ? $0[side] : nil } ?? []
        drawText(text.text, marks: text.marks, markColor: line.kind == .added ? marks.added : line.kind == .removed ? marks.removed : nil,
                 quietMarkColor: marks.quiet, syntax: text.syntax, palette: quiet ? nil : palette, breaks: breaks, x: column.x - scrollX, y: y + 1.5,
                 clip: NSRect(x: column.x, y: y, width: column.width, height: rowHeight),
                 attributes: [.font: font, .foregroundColor: quiet ? quietText : textColor])
      }
      NSColor.separatorColor.setFill()
      NSRect(x: half - 0.5, y: y, width: 1, height: rowHeight).fill()
    }
    drawBar()
  }

  override func mouseDown(with event: NSEvent) {
    if barMouseDown(event) { return }
    guard event.clickCount == 2 else { return }
    let point = convert(event.locationInWindow, from: nil)
    guard let index = item(atY: point.y) else { return }
    let row = rows[index]
    if let line = point.x >= bounds.width / 2 ? row.right ?? row.left : row.left ?? row.right { onOpenInEditor?(line) }
  }

  override func mouseDragged(with event: NSEvent) {
    if barMouseDragged(event) { return }
    super.mouseDragged(with: event)
  }
}

struct GitSideBySideLines: NSViewRepresentable {
  let diff: GitDiff
  var query = GitDiffQuery()
  let theme: ThemeStore
  var palette: GitSyntaxPalette?
  var hiding = false
  var wraps = false
  var onOpenInEditor: ((GitDiffLine) -> Void)?

  func makeNSView(context: Context) -> GitSideBySideView {
    let view = GitSideBySideView()
    view.theme = theme
    return view
  }

  private func load(_ view: GitSideBySideView) {
    view.show(diff, query: query, hiding: hiding)
    if view.wraps != wraps { view.wraps = wraps }
  }

  func updateNSView(_ view: GitSideBySideView, context: Context) {
    view.theme = theme
    view.palette = palette
    load(view)
    view.onOpenInEditor = onOpenInEditor
    view.needsDisplay = true
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: GitSideBySideView, context: Context) -> CGSize? {
    load(nsView)
    let width = proposal.width ?? 600
    return CGSize(width: width, height: nsView.height(forWidth: width))
  }
}
