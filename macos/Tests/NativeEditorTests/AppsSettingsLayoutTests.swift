import AppKit
import SwiftUI
import XCTest
@testable import FCKit
@testable import FileCommander

/// Settings › Apps drawn offscreen. FC_APPS_LAYOUT_ARTIFACT_DIR saves a picture of the tab.
@MainActor
final class AppsSettingsLayoutTests: XCTestCase {
  /// The whole tab drawn offscreen, for a look at it (FC_APPS_LAYOUT_ARTIFACT_DIR).
  func testTabDraws() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let app = AppController.shared
    let saved = app.preferences.open
    defer { app.preferences.open = saved }
    app.preferences.open = OpenPreferences()
    app.preferences.open.types = ["lua": OpenPreferences.editor, "conf": OpenPreferences.editor]
    let size = CGSize(width: 860, height: 4000)
    let host = NSHostingView(rootView: AnyView(AppsSettings().environment(app).frame(width: size.width, height: size.height)))
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: size.width, height: size.height), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = CGRect(origin: .zero, size: size)
    defer { window.contentView = nil; window.close() }
    // The survey and the apps' lists load as the tab appears.
    for _ in 0..<10 {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertGreaterThan(host.fittingSize.height, 0)
    if let path = ProcessInfo.processInfo.environment["FC_APPS_LAYOUT_ARTIFACT_DIR"] {
      let folder = URL(fileURLWithPath: path)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("apps-settings.png"))
    }
  }

  /// A File types row at the narrowest width Settings gives it: one line, with the choice and the
  /// button in their columns.
  func testFileTypeRowIsOneLine() {
    _ = NSApplication.shared
    for label in [AnyView(Text(".markdown").font(.body.monospaced())),
                  AnyView(TextField("Extension", text: .constant(""), prompt: Text("Extension, such as py")).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 200))] {
      let row = FileTypeRow(label: { label }, picker: {
        Picker("Opens in", selection: .constant("editor")) { Text("File Commander's editor").tag("editor") }
      }, trailing: { Button("Add") {} })
      let host = NSHostingView(rootView: row.frame(width: 640))
      host.layoutSubtreeIfNeeded()
      XCTAssertLessThan(host.fittingSize.height, 34, "the row must stay one line")
    }
  }

  /// Type switches wrap at their own sizes: a long type isn't cut.
  func testFlowLayoutWrapsWithoutCutting() {
    _ = NSApplication.shared
    let types = ["md", "markdown", "xml", "json", "yaml", "yml", "plist", "c", "h", "cpp", "hpp", "swift", "py"]
    let flow = FlowLayout(spacing: 6) {
      ForEach(types, id: \.self) { Text(".\($0)").font(.callout.monospaced()).fixedSize() }
    }
    let wide = NSHostingView(rootView: flow.frame(width: 2000))
    let narrow = NSHostingView(rootView: flow.frame(width: 200))
    XCTAssertGreaterThan(narrow.fittingSize.height, wide.fittingSize.height * 2, "a narrow width wraps into rows")
  }
}
