@testable import FCKit
import XCTest
@testable import FileCommander

/// With Ignore Whitespace on, the diff isn't what Git would apply, so its hunk buttons say so and switch it off (spec 7.3).
@MainActor
final class GitHunkActionTests: XCTestCase {
  private func query(_ kind: GitDiffQuery.Kind, ignoringWhitespace: Bool) -> GitDiffQuery {
    var q = GitDiffQuery()
    q.kind = kind
    q.path = "a.txt"
    q.ignoreWhitespace = ignoringWhitespace
    return q
  }

  func testHunkButtonsSayWhitespaceIsIgnored() {
    XCTAssertEqual(GitController.hunkActions(query(.unstaged, ignoringWhitespace: false)), ["Discard Hunk…", "Stage Hunk"])
    XCTAssertEqual(GitController.hunkActions(query(.staged, ignoringWhitespace: false)), ["Unstage Hunk"])
    XCTAssertEqual(GitController.hunkActions(query(.commit, ignoringWhitespace: false)), ["Revert Hunk", "Apply Hunk"])
    XCTAssertEqual(GitController.hunkActions(query(.unstaged, ignoringWhitespace: true)), ["Stop Ignoring Whitespace to Stage or Discard"])
    XCTAssertEqual(GitController.hunkActions(query(.staged, ignoringWhitespace: true)), ["Stop Ignoring Whitespace to Unstage"])
    XCTAssertEqual(GitController.hunkActions(query(.commit, ignoringWhitespace: true)), ["Stop Ignoring Whitespace to Revert or Apply"])
    // An untracked file is read whole, so the switch doesn't change what is staged from it.
    XCTAssertEqual(GitController.hunkActions(query(.untracked, ignoringWhitespace: true)), ["Discard Hunk…", "Stage Hunk"])
    XCTAssertEqual(GitController.hunkActions(query(.compare, ignoringWhitespace: false)), [])
  }

  func testTheButtonSwitchesIgnoreWhitespaceOff() {
    let git = GitController()
    git.ignoreWhitespace = true
    git.hunkAction(query(.unstaged, ignoringWhitespace: true), rows: [0], action: 0)
    XCTAssertFalse(git.ignoreWhitespace)
  }
}
