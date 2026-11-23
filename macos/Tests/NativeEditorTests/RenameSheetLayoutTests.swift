import AppKit
import SwiftUI
import XCTest
@testable import FCKit
@testable import FileCommander

@MainActor
final class RenameSheetLayoutTests: XCTestCase {
  private func descendants<T: NSView>(_ root: NSView, of type: T.Type) -> [T] {
    let matches = (root as? T).map { [$0] } ?? []
    return matches + root.subviews.flatMap { descendants($0, of: type) }
  }

  private func withSheet(_ paths: [String], zoom: Double = 1, snapshot: String,
                         check: (NSHostingView<AnyView>, CGSize) throws -> Void) async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let app = AppController.shared
    let originalTheme = app.theme.active, originalZoom = app.theme.zoom
    app.theme.zoom = zoom
    var request = DialogRequest()
    request.name = "Rename"; request.selected = paths; request.origin = "/tmp/rename-layout"
    let host = NSHostingView(rootView: AnyView(SheetHost(kind: .rename(request)).environment(app)))
    let firstSize = host.fittingSize
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 480, height: max(1, firstSize.height)),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = CGRect(origin: .zero, size: CGSize(width: 480, height: max(1, firstSize.height)))
    defer {
      window.makeFirstResponder(nil); window.contentView = nil; window.close()
      app.theme.zoom = originalZoom; app.theme.preview(originalTheme)
    }
    for _ in 0..<40 {
      host.layoutSubtreeIfNeeded()
      if descendants(host, of: NSTextField.self).filter(\.isEditable).count == paths.count { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    host.layoutSubtreeIfNeeded()
    try check(host, firstSize)
    if let path = ProcessInfo.processInfo.environment["FC_RENAME_LAYOUT_ARTIFACT_DIR"] {
      let folder = URL(fileURLWithPath: path)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        .write(to: folder.appendingPathComponent(snapshot + ".png"))
    }
  }

  private func assertVisible(_ field: NSTextField, in host: NSView, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertGreaterThan(field.bounds.width, 100, file: file, line: line)
    XCTAssertGreaterThan(field.bounds.height, 15, file: file, line: line)
    XCTAssertFalse(field.isHiddenOrHasHiddenAncestor, file: file, line: line)
    let rect = field.convert(field.bounds, to: host)
    XCTAssertTrue(host.bounds.insetBy(dx: -1, dy: -1).contains(rect), "Rename field must fit inside the sheet", file: file, line: line)
    let visible = field.visibleRect.intersection(field.bounds)
    XCTAssertGreaterThan(visible.height, 15, "Rename field is clipped by its content viewport", file: file, line: line)
    XCTAssertEqual(visible.height, field.bounds.height, accuracy: 1, "The whole input must remain visible", file: file, line: line)
  }

  func testSingleFileHasVisiblePopulatedFieldOnFirstFittingPass() async throws {
    try await withSheet(["/tmp/rename-layout/report.md"], snapshot: "single") { host, firstSize in
      XCTAssertGreaterThan(firstSize.height, 140, "Initial sheet fitting must include its name field")
      let fields = descendants(host, of: NSTextField.self).filter(\.isEditable)
      XCTAssertEqual(fields.count, 1)
      let field = try XCTUnwrap(fields.first)
      XCTAssertEqual(field.stringValue, "report.md")
      assertVisible(field, in: host)
      XCTAssertTrue(descendants(host, of: NSScrollView.self).isEmpty, "One rename field does not need a scroll viewport")
    }
  }

  func testMultipleFilesGetVisiblePopulatedFields() async throws {
    try await withSheet(["/tmp/rename-layout/first.md", "/tmp/rename-layout/second.txt"], snapshot: "multiple") { host, firstSize in
      XCTAssertGreaterThan(firstSize.height, 180)
      let fields = descendants(host, of: NSTextField.self).filter(\.isEditable)
      XCTAssertEqual(fields.map(\.stringValue), ["first.md", "second.txt"])
      for field in fields { assertVisible(field, in: host) }
      XCTAssertEqual(descendants(host, of: NSScrollView.self).count, 1)
    }
  }

  func testLargeThemeZoomKeepsSingleFieldVisible() async throws {
    try await withSheet(["/tmp/rename-layout/a long café 東京 report.md"], zoom: 2, snapshot: "single-zoom") { host, firstSize in
      XCTAssertGreaterThan(firstSize.height, 160)
      let field = try XCTUnwrap(descendants(host, of: NSTextField.self).first { $0.isEditable })
      XCTAssertEqual(field.stringValue, "a long café 東京 report.md")
      assertVisible(field, in: host)
      XCTAssertGreaterThan(field.font?.pointSize ?? 0, 20)
    }
  }

  func testLargeSelectionHasBoundedScrollableViewport() async throws {
    let paths = (1...20).map { "/tmp/rename-layout/file-\($0).md" }
    try await withSheet(paths, snapshot: "many") { host, firstSize in
      XCTAssertGreaterThan(firstSize.height, 300)
      XCTAssertLessThan(firstSize.height, 430)
      let scroll = try XCTUnwrap(descendants(host, of: NSScrollView.self).first)
      XCTAssertGreaterThan(scroll.bounds.height, 100)
      XCTAssertLessThanOrEqual(scroll.bounds.height, 261)
      let field = try XCTUnwrap(descendants(host, of: NSTextField.self).first { $0.isEditable })
      XCTAssertEqual(field.stringValue, "file-1.md")
      assertVisible(field, in: host)
      let last = try XCTUnwrap(descendants(host, of: NSTextField.self).last { $0.isEditable })
      XCTAssertTrue(last.scrollToVisible(last.bounds), "Batch rename must let the last input scroll into view")
      scroll.reflectScrolledClipView(scroll.contentView)
      host.layoutSubtreeIfNeeded()
      assertVisible(last, in: host)
    }
  }
}
