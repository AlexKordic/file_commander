import Foundation
import XCTest
import ExplainerKit
@testable import FileCommander

final class TutorialPresentationTests: XCTestCase {
  func testResumeRetakesStaleCapturesAfterAnInterruptedPresentationMigration() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let take = root.appendingPathComponent("capture/sample")
    try FileManager.default.createDirectory(at: take, withIntermediateDirectories: true)
    let script = try JSONDecoder().decode(ExplainerScript.self, from: Data(#"{"id":"sample","title":"Sample","steps":[]}"#.utf8))
    let geometry = TutorialFrameRecorder.Geometry(frame: .init(x: 0, y: 0, width: 901, height: 849), scale: 2)
    let options: [String: JSONValue] = ["sidebarShown": .bool(false), "freshConfig": .object(["theme": .string("builtin://light")])]
    let old = TutorialCaptureConfiguration(folder: take.path, session: take.path, lesson: ["id": "sample"], geometry: geometry,
                                           hostOptions: ["sidebarShown": .bool(false)])
    try JSONEncoder().encode(old).write(to: take.appendingPathComponent("config.json"))
    try JSONEncoder().encode(script).write(to: take.appendingPathComponent("lesson.json"))
    try Data(#"{"status":"complete"}"#.utf8).write(to: take.appendingPathComponent("manifest.json"))
    XCTAssertEqual(TutorialPresentation.retakes(root: root, scripts: [script], options: options, geometry: geometry,
                                               presentationChanged: false), ["sample"])
    var current = old; current.hostOptions = options
    try JSONEncoder().encode(current).write(to: take.appendingPathComponent("config.json"))
    XCTAssertEqual(TutorialPresentation.retakes(root: root, scripts: [script], options: options, geometry: geometry,
                                               presentationChanged: false), [])
  }

  func testFreshSnapshotPreservesLightThemeAndDisabledPluginsWithoutPrivateSettings() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: source.appendingPathComponent("themes"), withIntermediateDirectories: true)
    try Data(#"{"theme":"builtin://light","editor":{"line_numbers":false},"plugins":{"orchestrator":{"enabled":false,"settings":{"api_key":"PRIVATE_TEST_VALUE"}}},"env":{"TOKEN":"PRIVATE_TEST_VALUE"}}"#.utf8)
      .write(to: source.appendingPathComponent("config.json"))
    try Data(#"{"editor":{"relative_line_numbers":true}}"#.utf8).write(to: source.appendingPathComponent("config_macos.json"))
    try Data(##"{"name":"Custom","background":"#ffffff"}"##.utf8).write(to: source.appendingPathComponent("themes/custom.json"))
    let snapshot = try TutorialPresentation.freshSettings(folder: source)
    XCTAssertEqual(snapshot.configuration["theme"]?.string, "builtin://light")
    XCTAssertEqual(snapshot.configuration["editor"]?["line_numbers"]?.bool, false)
    XCTAssertEqual(snapshot.configuration["editor"]?["relative_line_numbers"]?.bool, true)
    XCTAssertEqual(snapshot.configuration["plugins"]?["orchestrator"]?["enabled"]?.bool, false)
    XCTAssertNil(snapshot.configuration["env"])
    XCTAssertNil(snapshot.configuration["plugins"]?["orchestrator"]?["settings"])
    let world = TutorialWorld(root: root.appendingPathComponent("world"))
    try world.writeFreshConfiguration(options: ["freshConfig": .object(snapshot.configuration), "freshThemes": .object(snapshot.themes)])
    let data = try Data(contentsOf: world.profile.appendingPathComponent(".config/fresh/config.json"))
    let written = try JSONDecoder().decode([String: JSONValue].self, from: data)
    XCTAssertEqual(written["theme"]?.string, "builtin://light")
    XCTAssertEqual(written["plugins"]?["orchestrator"]?["enabled"]?.bool, false)
    XCTAssertEqual(written["editor"]?["auto_indent"]?.bool, false)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE_TEST_VALUE"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: world.profile.appendingPathComponent(".config/fresh/themes/custom.json").path))
  }

  func testFreshSnapshotKeepsOnlyVisualEditorSettingsAndTheLocale() throws {
    let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: source) }
    try Data(#"{"theme":"mine","locale":"de","editor":{"rulers":[80],"tab_size":8,"auto_close":true,"auto_save_enabled":true},"lsp":{"rust":{"command":"ra"}}}"#.utf8)
      .write(to: source.appendingPathComponent("config.json"))
    let snapshot = try TutorialPresentation.freshSettings(folder: source)
    XCTAssertEqual(snapshot.configuration["locale"]?.string, "de")
    XCTAssertEqual(snapshot.configuration["editor"]?.object?.keys.sorted(), ["rulers"])
    XCTAssertNil(snapshot.configuration["lsp"])
  }

  func testGatheredPresentationCarriesTheLookAndNothingElse() throws {
    var preferences = AppPreferences()
    preferences.zoom = 1.25; preferences.scrollMargin = 6; preferences.sidebarShown = false
    preferences.keyOverrides = ["commander": ["copy": "F9"]]
    preferences.git.layout = .two; preferences.git.diffStyle = .sideBySide; preferences.git.wrap = .off
    preferences.git.ignoreUnimportant = true; preferences.git.unfoldMerges = true
    preferences.git.binary = "/opt/private/git"; preferences.git.env = ["TOKEN=PRIVATE_TEST_VALUE"]
    let options = try TutorialPresentation.gather(preferences: preferences, theme: .standard, freshFolder: nil)
    let text = String(decoding: try JSONEncoder().encode(options), as: UTF8.self)
    for absent in ["PRIVATE_TEST_VALUE", "/opt/private", "F9", "keyOverrides", "ignoreUnimportant", "unfoldMerges", "binary"] {
      XCTAssertFalse(text.contains(absent), absent)
    }
    let presentation = try TutorialPresentation.decode(TutorialAppPresentation.self, from: options["appPresentation"]!)
    XCTAssertEqual(presentation.scrollMargin, 6)
    XCTAssertEqual(Set(presentation.git?.keys ?? [:].keys), TutorialPresentation.gitKeys)
    XCTAssertEqual(options["sidebarShown"]?.bool, false)

    // The recording's own Git settings take the look and keep everything else, and keys outside the allowlist are ignored.
    var recording = GitPreferences()
    recording.binary = "/usr/bin/git"
    var git = presentation.git!
    git["binary"] = .string("/opt/private/git"); git["ignoreUnimportant"] = .bool(true)
    let applied = try TutorialPresentation.applying(git: git, to: recording)
    XCTAssertEqual(applied.layout, .two)
    XCTAssertEqual(applied.diffStyle, .sideBySide)
    XCTAssertEqual(applied.wrap, .off)
    XCTAssertEqual(applied.binary, "/usr/bin/git")
    XCTAssertFalse(applied.ignoreUnimportant)
    XCTAssertFalse(applied.unfoldMerges)
  }

  func testRecordingsMadeBeforeSchemaTwoStillDecode() throws {
    let old = try TutorialPresentation.value(["theme": try TutorialPresentation.value(Theme.standard), "zoom": .number(1),
                                              "paneSplit": .number(0.5), "optionAsAlt": .bool(false),
                                              "compose": try TutorialPresentation.value(ComposePreferences())] as [String: JSONValue])
    let presentation = try TutorialPresentation.decode(TutorialAppPresentation.self, from: old)
    XCTAssertNil(presentation.git)
    XCTAssertNil(presentation.scrollMargin)
  }
}
