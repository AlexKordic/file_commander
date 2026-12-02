import FreshKit
import XCTest
@testable import FileCommander

/// What the app does with a link Fresh hands back after a ⌘-click: only web and mail addresses leave the app, and only files on this Mac open in apps.
final class EditorLinksTests: XCTestCase {
  private func reply(_ kind: UInt32, url: String = "", path: String = "", message: String = "", host: String = "") -> WireComposeLinkReply {
    WireComposeLinkReply.with { $0.id = 1; $0.kind = kind; $0.url = url; $0.path = path; $0.message = message; $0.host = host }
  }

  func testRepliesBecomeWhatTheAppDoes() {
    XCTAssertEqual(LinkHandoff(reply(0)), .none)
    XCTAssertEqual(LinkHandoff(reply(1, url: "https://example.test/a?b#c")), .address(URL(string: "https://example.test/a?b#c")!))
    XCTAssertEqual(LinkHandoff(reply(1, url: "mailto:someone@example.test")), .address(URL(string: "mailto:someone@example.test")!))
    XCTAssertEqual(LinkHandoff(reply(2, path: "/Users/someone/docs")), .folder("/Users/someone/docs"))
    XCTAssertEqual(LinkHandoff(reply(3, path: "/Users/someone/docs/plan.pdf")), .file("/Users/someone/docs/plan.pdf"))
    XCTAssertEqual(LinkHandoff(reply(4, message: "No file missing.md next to README.md")), .notice("No file missing.md next to README.md"))
    XCTAssertEqual(LinkHandoff(reply(4)), .notice("The link can't be followed"))
  }

  func testOnlyWebAndMailAddressesLeaveTheApp() {
    for url in ["file:///etc/passwd", "javascript:alert(1)", "vscode://file/x", "x-apple.systempreferences:x", "not a url"] {
      guard case .notice = LinkHandoff(reply(1, url: url)) else { return XCTFail("\(url) would open") }
    }
  }

  func testFilesAndFoldersOnAnSSHHostStayThere() {
    guard case .notice(let folder) = LinkHandoff(reply(2, path: "/srv/site/docs", host: "deploy@web")) else { return XCTFail("a remote folder") }
    XCTAssertTrue(folder.contains("deploy@web"), folder)
    guard case .notice = LinkHandoff(reply(3, path: "/srv/site/logo.png", host: "deploy@web")) else { return XCTFail("a remote file") }
  }

  func testTheTooltipSaysWhatAClickDoes() {
    XCTAssertEqual(LinkHint.text(for: "docs/guide.md"), "⌘-click opens it")
    XCTAssertEqual(LinkHint.text(for: nil), "⌘-click opens it")
    XCTAssertTrue(LinkHint.text(for: "https://example.test").hasPrefix("⌘-click opens it in "))
  }
}
