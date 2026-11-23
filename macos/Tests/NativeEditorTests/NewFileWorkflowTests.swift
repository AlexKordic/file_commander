import XCTest
import FCKit
@testable import FileCommander

@MainActor
private final class NewFileFixture {
  var submissions: [(String, String)] = []
  var opened: [String] = []
  var cancelled: [UInt64] = []
  var progress = NewFileWorkflow.Progress.running
  var submissionError: String?
  var editorError: String?
  var path = "/captured/new file.md"
  var finished = 0
  var polls = 0

  func workflow(directory: String = "/captured") -> NewFileWorkflow {
    NewFileWorkflow(directory: directory, services: .init(submit: { directory, name in
      self.submissions.append((directory, name))
      return .init(error: self.submissionError, job: self.submissionError == nil ? 42 : 0, path: self.path)
    }, progress: { _ in
      self.polls += 1
      return self.progress
    }, cancel: { self.cancelled.append($0) }, open: { path in
      self.opened.append(path)
      return self.editorError
    }), finished: { self.finished += 1 })
  }
}

final class NewFileWorkflowTests: XCTestCase {
  @MainActor
  private func eventually(_ predicate: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(5)
    while !predicate(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertTrue(predicate())
  }

  @MainActor
  func testDefaultShortcutAndMenuOwnership() throws {
    let commands = Engine.shared.commands
    let command = try XCTUnwrap(commands.first { $0.id == "new_file" })
    XCTAssertEqual(command.dialog, "NewFile")
    for preset in [AppPreferences.KeyPreset.commander, .mac] {
      let map = Keymap(preset: preset, overrides: [:], commands: commands)
      XCTAssertEqual(map.command(for: KeyChord("Shift+F4")!), "new_file")
    }
    XCTAssertTrue(MenuShortcuts.menuOwns(KeyChord("Shift+F4")!, command: "new_file"))
  }

  @MainActor
  func testSavedShortcutWinsOverANewDefault() {
    let map = Keymap(preset: .commander, overrides: ["rename": "Shift+F4"], commands: Engine.shared.commands)
    XCTAssertEqual(map.command(for: KeyChord("Shift+F4")!), "rename")
    XCTAssertNil(map.chord(for: "new_file"))
  }

  @MainActor
  func testRepeatedSubmissionCreatesOnceAndOpensTheReturnedPath() async throws {
    let fixture = NewFileFixture(), workflow = fixture.workflow()
    workflow.name = "new file.md"
    workflow.submit(); workflow.submit()
    XCTAssertEqual(fixture.submissions.count, 1)
    XCTAssertTrue(workflow.isWorking)
    XCTAssertTrue(fixture.opened.isEmpty)
    workflow.name = "changed after submission.md"
    fixture.progress = .completed
    try await eventually { fixture.finished == 1 }
    XCTAssertEqual(fixture.opened, ["/captured/new file.md"])
    XCTAssertEqual(workflow.createdPath, fixture.path)
    XCTAssertFalse(workflow.isWorking)
  }

  @MainActor
  func testCreationErrorKeepsTheNameAndDoesNotOpenEditor() async throws {
    let fixture = NewFileFixture(), workflow = fixture.workflow()
    workflow.name = "exists.md"
    fixture.progress = .failed("File already exists")
    workflow.submit()
    try await eventually { !workflow.isWorking }
    XCTAssertEqual(workflow.name, "exists.md")
    XCTAssertEqual(workflow.error, "File already exists")
    XCTAssertNil(workflow.createdPath)
    XCTAssertTrue(fixture.opened.isEmpty)
  }

  @MainActor
  func testEditorRetryDoesNotCreateTheFileAgain() async throws {
    let fixture = NewFileFixture(), workflow = fixture.workflow()
    fixture.editorError = "Backend unavailable"
    fixture.progress = .completed
    workflow.name = "new file.md"
    workflow.submit()
    try await eventually { workflow.createdPath != nil && !workflow.isWorking }
    XCTAssertTrue(workflow.error.contains("File created"))
    fixture.editorError = nil
    workflow.submit()
    XCTAssertEqual(fixture.submissions.count, 1)
    XCTAssertEqual(fixture.opened, [fixture.path, fixture.path])
    XCTAssertEqual(fixture.finished, 1)
  }

  @MainActor
  func testCancellationCannotOpenEditorOnALateCompletion() async throws {
    let fixture = NewFileFixture(), workflow = fixture.workflow()
    workflow.name = "cancelled.md"
    workflow.submit()
    workflow.cancel()
    fixture.progress = .completed
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(fixture.cancelled, [42])
    XCTAssertTrue(fixture.opened.isEmpty)
    XCTAssertEqual(fixture.finished, 0)
    XCTAssertFalse(workflow.isWorking)
  }

  @MainActor
  func testRejectedSubmissionStaysInTheDialog() {
    let fixture = NewFileFixture(), workflow = fixture.workflow()
    fixture.submissionError = "Enter a file name"
    workflow.submit()
    XCTAssertEqual(workflow.error, "Enter a file name")
    XCTAssertFalse(workflow.isWorking)
    XCTAssertTrue(fixture.opened.isEmpty)
    XCTAssertEqual(fixture.finished, 0)
  }

  @MainActor
  func testSSHPathAndSlowJobKeepTheirIdentityUntilCompletion() async throws {
    let fixture = NewFileFixture()
    fixture.path = "ssh://dev/tmp/a café.md"
    let workflow = fixture.workflow(directory: "ssh://dev/tmp")
    workflow.name = "a café.md"
    workflow.submit()
    try await eventually { fixture.polls >= 3 }
    XCTAssertTrue(workflow.isWorking)
    XCTAssertTrue(fixture.opened.isEmpty)
    XCTAssertEqual(fixture.submissions.first?.0, "ssh://dev/tmp")
    fixture.progress = .completed
    try await eventually { fixture.finished == 1 }
    XCTAssertEqual(fixture.opened, [fixture.path])
  }
}
