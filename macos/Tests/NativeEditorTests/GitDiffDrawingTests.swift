import AppKit
@testable import FCKit
import XCTest
@testable import FileCommander

/// A commit's page stacks a diff view under the message and under other diffs. Since macOS 14 a view isn't clipped to its frame unless it asks, so a diff that fills more than its frame paints over what's above it.
@MainActor
final class GitDiffDrawingTests: XCTestCase {
  private let lines = (1...4).map { GitDiffLine(kind: $0 % 2 == 0 ? .added : .context, oldLine: $0, newLine: $0, hunk: 0, text: "line \($0)") }

  /// The diff views draw inside their own frame even when asked to repaint more than it.
  func testDiffViewsPaintOnlyTheirFrame() throws {
    let unified = GitDiffLinesView()
    unified.lines = lines
    let sides = GitSideBySideView()
    sides.rows = GitSideRow.rows(lines)
    for view in [unified, sides] as [NSView] {
      XCTAssertTrue(view.clipsToBounds, "\(type(of: view)) must clip to its frame")
      // As tall as its lines, as SwiftUI sizes it, in the middle third of a picture; the repaint area covers the whole picture.
      let height = Int(view.intrinsicContentSize.height.rounded(.up))
      view.frame = NSRect(x: 0, y: 0, width: 200, height: height)
      let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: height * 3, bitsPerSample: 8, samplesPerPixel: 4,
                                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      // Flipped like the views, with their frame a third of the way down.
      let cg = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
      cg.translateBy(x: 0, y: CGFloat(height * 3))
      cg.scaleBy(x: 1, y: -1)
      cg.translateBy(x: 0, y: CGFloat(height))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
      view.draw(NSRect(x: 0, y: -height, width: 200, height: height * 3))
      NSGraphicsContext.restoreGraphicsState()
      // Pixel rows are counted from the top; the frame is rows height..<2·height.
      for y in [2, height - 2, height * 2 + 2, height * 3 - 2] {
        XCTAssertEqual(rep.colorAt(x: 100, y: y)?.alphaComponent ?? 0, 0, accuracy: 0.01, "\(type(of: view)) painted outside its frame at row \(y)")
      }
      XCTAssertGreaterThan(rep.colorAt(x: 100, y: height + height / 2)?.alphaComponent ?? 0, 0.9, "\(type(of: view)) didn't paint its frame")
    }
  }
}
