import AppKit
import ExplainerKit
import FCKit
import Foundation

/// Only presentation settings enter an export. Sessions, history, credentials,
/// executable plugin settings and the user's files stay in their own profile.
struct TutorialAppPresentation: Codable {
  var theme: Theme
  var zoom: Double
  var paneSplit: Double
  var optionAsAlt: Bool
  var compose: ComposePreferences
  // Schema 2; absent from older recordings.
  var scrollMargin: Int?
  /// The Git view's look: the `TutorialPresentation.gitKeys` of GitPreferences.
  var git: [String: JSONValue]?
  // Not carried: the panes' sort order, columns and single-pane mode. Lessons set them on screen and wait for the result
  // ("Sort by size", "More columns"), and reach files with arrow keys in name order, so they start from the defaults.
}

enum TutorialPresentation {
  static func retakes(root: URL, scripts: [ExplainerScript], options: [String: JSONValue],
                      geometry: TutorialFrameRecorder.Geometry, presentationChanged: Bool) -> [String] {
    scripts.filter { script in
      if presentationChanged { return true }
      let take = root.appendingPathComponent("capture").appendingPathComponent(script.id)
      guard let data = try? Data(contentsOf: take.appendingPathComponent("manifest.json")),
            let manifest = try? JSONDecoder().decode([String: JSONValue].self, from: data),
            manifest["status"]?.string == "complete" else { return false }
      guard let previous = try? TutorialCaptureConfiguration.read(take.appendingPathComponent("config.json")),
            let data = try? Data(contentsOf: take.appendingPathComponent("lesson.json")),
            let lesson = try? JSONDecoder().decode(ExplainerScript.self, from: data) else { return true }
      return previous.hostOptions != options || previous.geometry != geometry || lesson != script
    }.map(\.id)
  }

  static func value<T: Encodable>(_ value: T) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
  }

  static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
    try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
  }

  /// The Git view's settings that change only how it looks. Left out: states a lesson toggles on screen (Ignore
  /// Unimportant Differences, Unfold All Merges, the history filters), what changes the history's content or order, and
  /// everything that names a program, a path or the environment.
  static let gitKeys: Set<String> = ["layout", "historyRows", "historyColumns", "columnWidths", "timeFormat", "diffStyle",
    "sideBySideMinColumns", "diffContext", "wrap", "showWhitespace", "imageDiff", "syntaxColors", "diffRules", "messageRulers",
    "unfoldChanges", "unfoldCommitFiles"]

  /// Fresh's editor settings that change only how text looks. Typing behavior (tab size, auto-indent, auto-close) stays
  /// as the recording sets it, so scripted typing gives the same text.
  static let freshEditorKeys: Set<String> = ["line_numbers", "relative_line_numbers", "highlight_current_line",
    "highlight_occurrences", "hide_current_line_on_selection", "highlight_current_column", "line_wrap", "wrap_indent",
    "wrap_column", "page_width", "syntax_highlighting", "show_menu_bar", "menu_bar_mnemonics", "show_tab_bar", "show_status_bar",
    "status_bar", "show_prompt_line", "show_vertical_scrollbar", "show_horizontal_scrollbar", "show_tilde", "nerd_font_icons",
    "cursor_style", "rulers", "indentation_guide", "indentation_guide_glyph", "rainbow_indentation", "whitespace_show",
    "whitespace_spaces_leading", "whitespace_spaces_inner", "whitespace_spaces_trailing", "whitespace_tabs_leading",
    "whitespace_tabs_inner", "whitespace_tabs_trailing", "whitespace_newlines", "whitespace_carriage_returns",
    "whitespace_in_selection", "highlight_matching_brackets", "rainbow_brackets", "scroll_offset"]

  @MainActor static func capture(app: AppController) throws -> [String: JSONValue] {
    try gather(preferences: app.preferences, theme: app.theme.active)
  }

  /// The host options a recording applies: the app's look, the Git view's and Fresh's.
  static func gather(preferences: AppPreferences, theme: Theme, freshFolder: URL? = freshFolder()) throws -> [String: JSONValue] {
    let presentation = TutorialAppPresentation(theme: theme, zoom: preferences.zoom, paneSplit: preferences.paneSplit,
      optionAsAlt: preferences.optionAsAlt, compose: preferences.compose, scrollMargin: preferences.scrollMargin,
      git: try gitPresentation(preferences.git))
    var options: [String: JSONValue] = [
      "sidebarShown": .bool(preferences.sidebarShown),
      "collapsedSidebarSections": .array(preferences.collapsedSidebarSections.map(JSONValue.string)),
      "appPresentation": try value(presentation),
    ]
    let fresh = try freshSettings(folder: freshFolder)
    options["freshConfig"] = .object(fresh.configuration)
    options["freshThemes"] = .object(fresh.themes)
    return options
  }

  static func gitPresentation(_ git: GitPreferences) throws -> [String: JSONValue] {
    try decode([String: JSONValue].self, from: value(git)).filter { gitKeys.contains($0.key) }
  }

  /// The user's Git view look over the recording's own Git settings; keys outside the allowlist are ignored.
  static func applying(git presentation: [String: JSONValue], to git: GitPreferences) throws -> GitPreferences {
    var settings = try decode([String: JSONValue].self, from: value(git))
    for (key, value) in presentation where gitKeys.contains(key) { settings[key] = value }
    return try decode(GitPreferences.self, from: .object(settings))
  }

  /// Fresh's own folder, found as Fresh finds it: XDG_CONFIG_HOME first (which --profile sets), then the defaults.
  static func freshFolder(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> URL? {
    var candidates = [home.appendingPathComponent(".config/fresh"), home.appendingPathComponent("Library/Application Support/fresh")]
    if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
      candidates.insert(URL(fileURLWithPath: xdg).appendingPathComponent("fresh"), at: 0)
    }
    return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("config.json").path) }
  }

  /// `FileCommander --export-presentation OUT.json [--profile DIR]`: writes the user's look for `tutorial_media publish`
  /// and exits, before the engine starts or a window opens. "System" appearance is resolved to what the Mac shows now, so
  /// a resumed recording keeps one look. Returns the exit status.
  @MainActor static func export(arguments: [String]) -> Int32 {
    func option(_ name: String) -> String? {
      arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
    }
    guard let out = option("--export-presentation") else {
      FileHandle.standardError.write(Data("usage: FileCommander --export-presentation OUT.json [--profile DIR]\n".utf8))
      return 2
    }
    if let profile = option("--profile") { setenv("XDG_CONFIG_HOME", profile, 1) }
    do {
      let profile = URL(fileURLWithPath: Engine.profileDirectory)
      let preferences = AppPreferences.load(from: profile.appendingPathComponent("app_settings.json"))
      let themes = ThemeStore()
      themes.load(profile: profile, activeName: preferences.theme)
      let defaults = UserDefaults.standard
      let dark = defaults.string(forKey: "AppleInterfaceStyle") == "Dark"
      let appearance = preferences.appearance == .system ? (dark ? "dark" : "light") : preferences.appearance.rawValue
      var system: [String: JSONValue] = [
        "appearancePreference": .string(preferences.appearance.rawValue),
        "interfaceStyle": .string(dark ? "dark" : "light"),
        "locale": .string(Locale.current.identifier),
        "macOS": .string(ProcessInfo.processInfo.operatingSystemVersionString),
        "reduceMotion": .bool(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion),
        "increaseContrast": .bool(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast),
      ]
      if let accent = defaults.object(forKey: "AppleAccentColor") as? Int { system["accentColor"] = .number(Double(accent)) }
      if let highlight = defaults.string(forKey: "AppleHighlightColor") { system["highlightColor"] = .string(highlight) }
      if let scrollBars = defaults.string(forKey: "AppleShowScrollBars") { system["scrollBars"] = .string(scrollBars) }
      let document: [String: JSONValue] = [
        "schema": .number(2), "source": .string("profile"), "appearance": .string(appearance),
        "host_options": .object(try gather(preferences: preferences, theme: themes.active)),
        // The recording inherits these because it runs as the user; they are kept to explain a difference, not applied.
        "system": .object(system),
      ]
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let url = URL(fileURLWithPath: out)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(document).write(to: url, options: .atomic)
      return 0
    } catch {
      FileHandle.standardError.write(Data("Cannot export the presentation: \(error)\n".utf8))
      return 1
    }
  }

  static func freshSettings(folder: URL?) throws -> (configuration: [String: JSONValue], themes: [String: JSONValue]) {
    guard let folder else { return ([:], [:]) }
    let decoder = JSONDecoder()
    decoder.allowsJSON5 = true
    var source = try decoder.decode([String: JSONValue].self, from: Data(contentsOf: folder.appendingPathComponent("config.json")))
    let platform = folder.appendingPathComponent("config_macos.json")
    if FileManager.default.fileExists(atPath: platform.path) {
      source = merge(source, try decoder.decode([String: JSONValue].self, from: Data(contentsOf: platform)))
    }
    var configuration: [String: JSONValue] = [:]
    for key in ["theme", "locale"] { configuration[key] = source[key] }
    if let editor = source["editor"]?.object {
      configuration["editor"] = .object(editor.filter { freshEditorKeys.contains($0.key) })
    }
    if let plugins = source["plugins"]?.object {
      configuration["plugins"] = .object(plugins.compactMapValues { settings in
        settings["enabled"]?.bool.map { .object(["enabled": .bool($0)]) }
      })
    }
    var themes: [String: JSONValue] = [:]
    let directory = folder.appendingPathComponent("themes")
    if FileManager.default.fileExists(atPath: directory.path) {
      for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        where file.pathExtension == "json" {
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
        themes[file.lastPathComponent] = try decoder.decode(JSONValue.self, from: Data(contentsOf: file))
      }
    }
    return (configuration, themes)
  }

  private static func merge(_ base: [String: JSONValue], _ overrides: [String: JSONValue]) -> [String: JSONValue] {
    var result = base
    for (key, value) in overrides {
      if let old = result[key]?.object, let new = value.object { result[key] = .object(merge(old, new)) }
      else { result[key] = value }
    }
    return result
  }
}
