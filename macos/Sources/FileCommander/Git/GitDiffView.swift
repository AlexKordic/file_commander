import AppKit
import FCKit
import SwiftUI

/// A diff drawn natively: the fallback for the inline editor (spec 20.4), and what
/// the Git view shows until the Fresh pictures are in. Read-only; it draws only
/// the lines in view, so a long diff costs what is on screen.
final class GitDiffLinesView: NSView {
  var lines: [GitDiffLine] = [] { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
  var theme: ThemeStore?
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

  // Since macOS 14 a view isn't clipped to its frame unless it asks, and AppKit may hand draw(_:) more than the frame: a commit's page stacks diffs under its message, and an unclipped diff painted over them.
  override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true }
  required init?(coder: NSCoder) { super.init(coder: coder); clipsToBounds = true }

  /// The rows the stage and discard commands act on: the chosen lines, else the hunk under the cursor.
  func rows() -> [Int]? {
    guard let cursor = cursorLine, lines.indices.contains(cursor) else { return nil }
    if let anchor = anchorLine, anchor != cursor {
      return Array(min(anchor, cursor)...max(anchor, cursor)).filter { lines[$0].kind == .added || lines[$0].kind == .removed }
    }
    if lines[cursor].kind == .added || lines[cursor].kind == .removed, anchorLine == cursor { return [cursor] }
    // The hunk: its header row stands for it.
    let hunk = lines[cursor].hunk
    return lines.firstIndex(where: { $0.kind == .hunkHeader && $0.hunk == hunk }).map { [$0] }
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

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  var font: NSFont { theme?.nsFont("git.diff.text") ?? .monospacedSystemFont(ofSize: 12, weight: .regular) }
  var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + 3 }
  static func height(lines: Int, font: NSFont) -> CGFloat { CGFloat(lines) * (ceil(font.ascender - font.descender + font.leading) + 3) }

  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: CGFloat(lines.count) * lineHeight) }

  private var gutterDigits: Int {
    let maxLine = lines.reduce(0) { max($0, $1.oldLine, $1.newLine) }
    return max(3, String(maxLine).count)
  }

  override func draw(_ dirtyRect: NSRect) {
    let dirtyRect = dirtyRect.intersection(bounds)
    guard !dirtyRect.isEmpty else { return }
    let font = self.font
    let height = lineHeight
    let charWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
    let numberWidth = CGFloat(gutterDigits) * charWidth + 8
    let gutter = numberWidth * 2 + charWidth * 2
    (theme?.nsColor("editor.background") ?? .textBackgroundColor).setFill()
    dirtyRect.fill()
    let first = max(0, Int(dirtyRect.minY / height))
    let last = min(lines.count, Int(dirtyRect.maxY / height) + 1)
    guard first < last else { return }
    let textColor = theme?.nsColor("git.diff.text") ?? .labelColor
    let numberColor = theme?.nsColor("git.diff.line_number") ?? .tertiaryLabelColor
    let added = theme?.nsColor("git.diff.added.line") ?? NSColor.systemGreen.withAlphaComponent(0.12)
    let removed = theme?.nsColor("git.diff.removed.line") ?? NSColor.systemRed.withAlphaComponent(0.12)
    let hunk = theme?.nsColor("git.diff.hunk") ?? NSColor.systemBlue.withAlphaComponent(0.08)
    let gap = theme?.nsColor("git.diff.gap") ?? .secondaryLabelColor
    let numberAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: numberColor]
    let chosen: ClosedRange<Int>? = {
      guard let cursor = cursorLine, let anchor = anchorLine else { return nil }
      return min(anchor, cursor)...max(anchor, cursor)
    }()
    actionRects.removeAll { $0.row >= first && $0.row < last }
    let actionFont = NSFont.systemFont(ofSize: max(10, font.pointSize - 1), weight: .medium)
    for index in first..<last {
      let line = lines[index]
      let y = CGFloat(index) * height
      let rect = NSRect(x: 0, y: y, width: bounds.width, height: height)
      switch line.kind {
      case .added: added.setFill(); rect.fill()
      case .removed: removed.setFill(); rect.fill()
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
        (line.text as NSString).draw(at: NSPoint(x: 8, y: baseline), withAttributes: [.font: font, .foregroundColor: gap])
        // The hunk's buttons at the right end of its header line (spec 7.3).
        var right = bounds.width - 10
        for (actionIndex, title) in hunkActions.enumerated().reversed() {
          let label = chosen != nil && cursorLine.map({ lines[$0].hunk == line.hunk }) == true
            ? title.replacingOccurrences(of: "Hunk", with: "Lines") : title
          let size = (label as NSString).size(withAttributes: [.font: actionFont])
          let box = NSRect(x: right - size.width - 12, y: y + 1, width: size.width + 12, height: height - 2)
          NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
          NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
          (label as NSString).draw(at: NSPoint(x: box.minX + 6, y: box.minY + (box.height - size.height) / 2),
                                   withAttributes: [.font: actionFont, .foregroundColor: NSColor.controlAccentColor])
          actionRects.append((index, actionIndex, box))
          right = box.minX - 6
        }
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
      let text = GitDiffLinesView.visible(line.text)
      (text as NSString).draw(at: NSPoint(x: gutter, y: baseline),
                              withAttributes: [.font: font, .foregroundColor: line.kind == .noNewline ? gap : textColor])
    }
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

  private func lineIndex(at point: NSPoint) -> Int? {
    let index = Int(point.y / lineHeight)
    return lines.indices.contains(index) ? index : nil
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    let point = convert(event.locationInWindow, from: nil)
    if let hit = actionRects.first(where: { $0.rect.contains(point) }) {
      // Lines chosen in this hunk go instead of the whole hunk.
      if let rows = rows(), let cursor = cursorLine, lines[cursor].hunk == lines[hit.row].hunk, anchorLine != nil {
        onLinesAction?(rows, hit.action)
      } else {
        onHunkAction?(hit.row, hit.action)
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
      if let line = cursorLine { onCursor?(line); scrollToVisible(NSRect(x: 0, y: CGFloat(line) * lineHeight, width: 1, height: lineHeight)) }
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

/// The diff lines in SwiftUI, as tall as they are.
struct GitDiffLines: NSViewRepresentable {
  let lines: [GitDiffLine]
  let theme: ThemeStore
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
    if view.lines != lines {
      view.lines = lines
      if let cursor = view.cursorLine, cursor >= lines.count { view.cursorLine = lines.isEmpty ? nil : lines.count - 1 }
      view.anchorLine = nil
    }
    view.query = query
    view.controller = controller
    view.onCursor = { index in if lines.indices.contains(index) { onCursor?(lines[index]) } }
    view.onOpenInEditor = onOpenInEditor
    switch query.kind {
    case .unstaged, .untracked: view.hunkActions = ["Discard Hunk…", "Stage Hunk"]
    case .staged: view.hunkActions = ["Unstage Hunk"]
    case .commit: view.hunkActions = ["Revert Hunk", "Apply Hunk"]
    default: view.hunkActions = []
    }
    let q = query
    view.onHunkAction = { [weak controller] row, action in controller?.hunkAction(q, rows: [row], action: action) }
    view.onLinesAction = { [weak controller] rows, action in controller?.hunkAction(q, rows: rows, action: action) }
    if let focusKey, controller?.diffFocusRequest == focusKey {
      controller?.diffFocusRequest = nil
      DispatchQueue.main.async {
        view.window?.makeFirstResponder(view)
        if view.cursorLine == nil, let first = lines.firstIndex(where: { $0.kind == .added || $0.kind == .removed }) { view.cursorLine = first }
        if let cursor = view.cursorLine {
          view.scrollToVisible(NSRect(x: 0, y: CGFloat(cursor) * view.lineHeight, width: 1, height: view.lineHeight * 3))
        }
      }
    }
    view.needsDisplay = true
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: GitDiffLinesView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 400, height: GitDiffLinesView.height(lines: lines.count, font: nsView.font))
  }
}

// MARK: - Side by side (spec 8.1)

/// One row of a side-by-side diff: the old line on the left, the new on the right, either missing as filler; or a hunk header.
struct GitSideRow: Equatable {
  var left: GitDiffLine?
  var right: GitDiffLine?
  var header: String?

  /// Unified lines to rows: context on both sides, a run of removed lines beside the added lines after it.
  static func rows(_ lines: [GitDiffLine]) -> [GitSideRow] {
    var out: [GitSideRow] = []
    var removed: [GitDiffLine] = [], added: [GitDiffLine] = []
    func flush() {
      for i in 0..<max(removed.count, added.count) {
        out.append(GitSideRow(left: i < removed.count ? removed[i] : nil, right: i < added.count ? added[i] : nil))
      }
      removed = []
      added = []
    }
    for line in lines {
      switch line.kind {
      case .removed:
        if !added.isEmpty { flush() }
        removed.append(line)
      case .added: added.append(line)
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
final class GitSideBySideView: NSView {
  var theme: ThemeStore?
  var rows: [GitSideRow] = [] { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
  var onOpenInEditor: ((GitDiffLine) -> Void)?

  // Clipped to its frame, as GitDiffLinesView is.
  override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true }
  required init?(coder: NSCoder) { super.init(coder: coder); clipsToBounds = true }

  override var isFlipped: Bool { true }
  var font: NSFont { theme?.nsFont("git.diff.text") ?? .monospacedSystemFont(ofSize: 12, weight: .regular) }
  var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + 3 }
  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: CGFloat(rows.count) * lineHeight) }

  override func draw(_ dirtyRect: NSRect) {
    let dirtyRect = dirtyRect.intersection(bounds)
    guard !dirtyRect.isEmpty else { return }
    let font = self.font
    let height = lineHeight
    (theme?.nsColor("editor.background") ?? .textBackgroundColor).setFill()
    dirtyRect.fill()
    let first = max(0, Int(dirtyRect.minY / height)), last = min(rows.count, Int(dirtyRect.maxY / height) + 1)
    guard first < last else { return }
    let charWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
    let digits = max(3, String(rows.compactMap { max($0.left?.oldLine ?? 0, $0.right?.newLine ?? 0) }.max() ?? 0).count)
    let numberWidth = CGFloat(digits) * charWidth + 10
    let half = bounds.width / 2
    let textColor = theme?.nsColor("git.diff.text") ?? .labelColor
    let numberColor = theme?.nsColor("git.diff.line_number") ?? .tertiaryLabelColor
    let addedTint = theme?.nsColor("git.diff.added.line") ?? NSColor.systemGreen.withAlphaComponent(0.12)
    let removedTint = theme?.nsColor("git.diff.removed.line") ?? NSColor.systemRed.withAlphaComponent(0.12)
    let hunk = theme?.nsColor("git.diff.hunk") ?? NSColor.systemBlue.withAlphaComponent(0.08)
    let gap = theme?.nsColor("git.diff.gap") ?? .secondaryLabelColor
    let filler = NSColor.secondaryLabelColor.withAlphaComponent(0.06)
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byClipping
    for index in first..<last {
      let row = rows[index]
      let y = CGFloat(index) * height
      if let header = row.header {
        hunk.setFill()
        NSRect(x: 0, y: y, width: bounds.width, height: height).fill()
        (header as NSString).draw(at: NSPoint(x: 8, y: y + 1.5), withAttributes: [.font: font, .foregroundColor: gap])
        continue
      }
      for (side, line) in [(0, row.left), (1, row.right)] {
        let x = CGFloat(side) * half
        let cell = NSRect(x: x, y: y, width: half, height: height)
        guard let line else {
          filler.setFill()
          cell.fill()
          continue
        }
        if line.kind == .removed { removedTint.setFill(); cell.fill() }
        if line.kind == .added { addedTint.setFill(); cell.fill() }
        let number = side == 0 ? line.oldLine : line.newLine
        if number > 0 {
          let s = String(number) as NSString
          let w = s.size(withAttributes: [.font: font]).width
          s.draw(at: NSPoint(x: x + numberWidth - w - 4, y: y + 1.5), withAttributes: [.font: font, .foregroundColor: numberColor])
        }
        (line.text as NSString).draw(in: NSRect(x: x + numberWidth + 4, y: y + 1.5, width: half - numberWidth - 8, height: height),
                                     withAttributes: [.font: font, .foregroundColor: textColor, .paragraphStyle: style])
      }
      NSColor.separatorColor.setFill()
      NSRect(x: half - 0.5, y: y, width: 1, height: height).fill()
    }
  }

  override func mouseDown(with event: NSEvent) {
    guard event.clickCount == 2 else { return }
    let point = convert(event.locationInWindow, from: nil)
    let index = Int(point.y / lineHeight)
    guard rows.indices.contains(index) else { return }
    let row = rows[index]
    if let line = point.x >= bounds.width / 2 ? row.right ?? row.left : row.left ?? row.right { onOpenInEditor?(line) }
  }
}

struct GitSideBySideLines: NSViewRepresentable {
  let lines: [GitDiffLine]
  let theme: ThemeStore
  var onOpenInEditor: ((GitDiffLine) -> Void)?

  func makeNSView(context: Context) -> GitSideBySideView {
    let view = GitSideBySideView()
    view.theme = theme
    return view
  }

  func updateNSView(_ view: GitSideBySideView, context: Context) {
    view.theme = theme
    let rows = GitSideRow.rows(lines)
    if view.rows != rows { view.rows = rows }
    view.onOpenInEditor = onOpenInEditor
    view.needsDisplay = true
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: GitSideBySideView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 600, height: CGFloat(GitSideRow.rows(lines).count) * nsView.lineHeight)
  }
}
