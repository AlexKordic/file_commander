import XCTest
@testable import FileCommander

/// The rules Enter follows to open files in apps (Settings › Apps).
final class DefaultAppsTests: XCTestCase {
  private let preview = AppRef(id: "com.apple.Preview", url: URL(fileURLWithPath: "/System/Applications/Preview.app"), name: "Preview")
  private let terminal = AppRef(id: "com.apple.Terminal", url: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), name: "Terminal")
  private let music = AppRef(id: "com.apple.Music", url: URL(fileURLWithPath: "/System/Applications/Music.app"), name: "Music")
  private let vlc = AppRef(id: "org.videolan.vlc", url: URL(fileURLWithPath: "/Applications/VLC.app"), name: "VLC")
  private let sublime = AppRef(id: "com.sublimetext.4", url: URL(fileURLWithPath: "/Applications/Sublime Text.app"), name: "Sublime Text")
  // Not known, and in a cache folder: this Mac's default for .svg and .ogg when the survey was made.
  private let testChrome = AppRef(id: "com.google.chrome.for.testing",
                                  url: URL(fileURLWithPath: "/Users/someone/Library/Caches/ms-playwright/chromium/Google Chrome for Testing.app"),
                                  name: "Google Chrome for Testing")

  private func rules(_ preferences: OpenPreferences = OpenPreferences()) -> OpenRules {
    let byExtension = ["jpg": preview, "png": preview, "pdf": preview, "command": terminal, "mp3": music, "ts": vlc, "mkv": vlc,
                       "ogg": testChrome, "go": sublime]
    let byID = Dictionary(uniqueKeysWithValues: [preview, terminal, music, vlc, sublime, testChrome].map { ($0.id, $0) })
    return OpenRules(preferences: preferences, defaultApp: { byExtension[$0.pathExtension.lowercased()] }, appWithID: { byID[$0] })
  }

  private func files(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/tmp/demo/\($0)") } }

  func testKnownAppsGroupTheirFilesInOrder() {
    let plan = rules().plan(files("b.jpg", "movie.mkv", "a.PNG", "doc.pdf", "main.go"))
    XCTAssertEqual(plan.groups.map(\.app.id), ["com.apple.Preview", "org.videolan.vlc", "com.sublimetext.4"])
    XCTAssertEqual(plan.groups[0].files.map(\.lastPathComponent), ["b.jpg", "a.PNG", "doc.pdf"])
    XCTAssertTrue(plan.asks.isEmpty && plan.toEditor.isEmpty && plan.noApp.isEmpty)
    XCTAssertFalse(plan.needsQuestion)
  }

  func testAppsThatAreOffAsk() {
    let plan = rules().plan(files("deploy.command", "song.mp3", "song.ogg", "a.jpg"))
    XCTAssertEqual(plan.groups.map(\.app.id), ["com.apple.Preview"])
    XCTAssertEqual(plan.asks.map(\.app.id), ["com.apple.Terminal", "com.apple.Music", "com.google.chrome.for.testing"])
    XCTAssertTrue(plan.needsQuestion)
    XCTAssertTrue(KnownApps.runsFiles("com.apple.Terminal"))
    XCTAssertFalse(KnownApps.runsFiles("com.apple.Music"))
  }

  func testNoDefaultAppIsNotSentToTheEditor() {
    let plan = rules().plan(files("notes.conf", "README"))
    XCTAssertEqual(plan.noApp.map(\.lastPathComponent), ["notes.conf", "README"])
    XCTAssertTrue(plan.toEditor.isEmpty && plan.groups.isEmpty && !plan.needsQuestion)
  }

  func testFileTypesGoWhereSettingsSay() {
    var preferences = OpenPreferences()
    preferences.types = ["ts": OpenPreferences.editor, "ogg": "org.videolan.vlc", "conf": OpenPreferences.editor, "mp3": "com.missing.app"]
    let plan = rules(preferences).plan(files("app.ts", "song.ogg", "notes.conf", "song.mp3"))
    XCTAssertEqual(plan.toEditor.map(\.lastPathComponent), ["app.ts", "notes.conf"])
    // A chosen app is allowed by the choice, even one that is off or unknown.
    XCTAssertEqual(plan.groups.map(\.app.id), ["org.videolan.vlc"])
    // A chosen app that isn't installed falls back to the default app, here Music, which is off.
    XCTAssertEqual(plan.asks.map(\.app.id), ["com.apple.Music"])
  }

  func testSavedChoicesOverrideTheTable() {
    var preferences = OpenPreferences()
    preferences.apps = ["com.apple.Preview": false, "com.apple.Music": true, "com.google.chrome.for.testing": true]
    let plan = rules(preferences).plan(files("a.jpg", "song.mp3", "song.ogg"))
    XCTAssertEqual(plan.groups.map(\.app.id), ["com.apple.Music", "com.google.chrome.for.testing"])
    XCTAssertEqual(plan.asks.map(\.app.id), ["com.apple.Preview"])
  }

  func testSwitchesArePerType() {
    let xcode = AppRef(id: "com.apple.dt.Xcode", url: URL(fileURLWithPath: "/Applications/Xcode.app"), name: "Xcode")
    var preferences = OpenPreferences()
    preferences.set(xcode, "md", on: false)
    preferences.set(music, "mp3", on: true)
    XCTAssertFalse(preferences.isOn(xcode, "md"))
    XCTAssertTrue(preferences.isOn(xcode, "swift"), "the other types of an app keep its default")
    XCTAssertTrue(preferences.isOn(music, "mp3"))
    XCTAssertFalse(preferences.isOn(music, "m4a"))
    // A switch back to the default isn't kept.
    preferences.set(xcode, "md", on: true)
    XCTAssertNil(preferences.appTypes["com.apple.dt.Xcode"])
    // A whole-app choice from before is the fallback; a type's switch wins over it.
    preferences.apps["com.apple.Music"] = true
    XCTAssertTrue(preferences.isOn(music, "m4a"))
    preferences.set(music, "m4a", on: false)
    XCTAssertFalse(preferences.isOn(music, "m4a"))

    var rulesPreferences = OpenPreferences()
    rulesPreferences.set(sublime, "go", on: false)
    let plan = rules(rulesPreferences).plan(files("main.go", "a.jpg"))
    XCTAssertEqual(plan.groups.map(\.app.id), ["com.apple.Preview"])
    XCTAssertEqual(plan.asks.map(\.app.id), ["com.sublimetext.4"])
  }

  func testSettingsGroupTypesByTheAppThatOpensThem() {
    var preferences = OpenPreferences()
    preferences.types = ["py": "com.sublimetext.4", "lua": OpenPreferences.editor]
    preferences.seenTypes = ["foo"]
    let defaults = ["py": vlc, "swift": vlc, "jpg": preview, "foo": preview, "lua": vlc]
    let groups = DefaultAppsSurvey.groups(preferences, defaults: defaults, chosen: { $0 == sublime.id ? self.sublime : nil })
    XCTAssertEqual(groups.map(\.id), [OpenPreferences.editor, "com.apple.Preview", "com.sublimetext.4", "org.videolan.vlc"])
    XCTAssertEqual(groups[0].types.map(\.ext), ["lua"])
    XCTAssertEqual(groups[1].types.map(\.ext), ["jpg", "foo"], "a type Enter met is listed after the surveyed ones")
    XCTAssertEqual(groups[2].types.map(\.ext), ["py"])
    XCTAssertTrue(groups[2].types[0].chosen)
    XCTAssertEqual(groups[3].types.map(\.ext), ["swift"], "a type chosen for another app leaves its default app's group")
  }

  func testKnownIdsCountOnlyFromAppFolders() {
    XCTAssertTrue(KnownApps.onByDefault(preview))
    XCTAssertTrue(KnownApps.onByDefault(vlc))
    XCTAssertFalse(KnownApps.onByDefault(music))
    XCTAssertFalse(KnownApps.onByDefault(testChrome))
    let stray = AppRef(id: "com.apple.Preview", url: URL(fileURLWithPath: "/Users/someone/Downloads/Preview.app"), name: "Preview")
    XCTAssertFalse(KnownApps.onByDefault(stray))
    let safari = AppRef(id: "com.apple.Safari", url: URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"), name: "Safari")
    XCTAssertTrue(KnownApps.onByDefault(safari))
    XCTAssertNotNil(KnownApps.reason("com.apple.archiveutility"))
    XCTAssertNil(KnownApps.reason("com.apple.Preview"))
  }

  func testManyFilesAsk() {
    let eleven = (1...11).map { URL(fileURLWithPath: "/tmp/demo/\($0).jpg") }
    XCTAssertTrue(rules().plan(eleven).needsQuestion)
    XCTAssertFalse(rules().plan(Array(eleven.prefix(10))).needsQuestion)
  }

  func testPreferencesFromAnOlderFileKeepTheirValues() throws {
    let older = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"zoom": 1.5}"#.utf8))
    XCTAssertEqual(older.zoom, 1.5)
    XCTAssertEqual(older.open, OpenPreferences())
    let partial = try JSONDecoder().decode(OpenPreferences.self, from: Data(#"{"types": {"md": "editor"}}"#.utf8))
    XCTAssertEqual(partial.types, ["md": "editor"])
    XCTAssertTrue(partial.apps.isEmpty && partial.appTypes.isEmpty && partial.seenTypes.isEmpty)
  }
}
