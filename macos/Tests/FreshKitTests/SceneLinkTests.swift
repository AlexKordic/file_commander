import FreshKit
import XCTest

/// ⌘-click on a composed link: the app names the link by its source range (type 33), Fresh says in a frame what became of it.
final class SceneLinkTests: XCTestCase {
  func testTheRequestCarriesOnlyTheScopeAndTheSourceRange() throws {
    let input = SceneInput.composeOpenLink(WireComposeOpenLink.with {
      $0.id = 7
      $0.scope = WireComposeScope.with { $0.windowID = 1; $0.leaf = 2; $0.buffer = 3; $0.bufferRevision = 4 }
      $0.start = 120
      $0.end = 141
    })
    XCTAssertEqual(input.kind, .composeOpenLink)
    XCTAssertEqual(SceneWire.Kind.composeOpenLink.rawValue, 33)
    let decoded = try WireComposeOpenLink(serializedBytes: input.payload())
    XCTAssertEqual(decoded.id, 7)
    XCTAssertEqual(decoded.scope.buffer, 3)
    XCTAssertEqual(decoded.scope.bufferRevision, 4)
    XCTAssertEqual(decoded.start..<decoded.end, 120..<141)
    XCTAssertEqual(input.telemetryName.type, "composeOpenLink")
  }

  func testTheHelloSaysWhetherFreshFollowsLinksAndFramesCarryTheReply() throws {
    let hello: [UInt8] = try WireServerHello.with { $0.version = 1; $0.composeLinkOpen = true }.serializedBytes()
    XCTAssertTrue(try XCTUnwrap(SceneMessage(kind: SceneWire.Kind.serverHello.rawValue, payload: hello[...])).composeLinkOpen)
    let older: [UInt8] = try WireServerHello.with { $0.version = 1 }.serializedBytes()
    XCTAssertFalse(try XCTUnwrap(SceneMessage(kind: SceneWire.Kind.serverHello.rawValue, payload: older[...])).composeLinkOpen)

    let frame: [UInt8] = try WireFrame.with {
      $0.seq = 3
      $0.linkReply = WireComposeLinkReply.with { $0.id = 7; $0.kind = 1; $0.url = "https://example.test/a" }
    }.serializedBytes()
    let message = try XCTUnwrap(SceneMessage(kind: SceneWire.Kind.frame.rawValue, payload: frame[...]))
    XCTAssertTrue(message.frame.hasLinkReply)
    XCTAssertEqual(message.frame.linkReply.url, "https://example.test/a")
    XCTAssertFalse(message.composeLinkOpen, "only a hello advertises")
  }
}
