import AppKit
import Foundation

/// The syntax colors of the diffs: the `syntax.*` colors of the Editor's Fresh theme, read from Fresh's files the way Fresh
/// resolves them, without Fresh's code (spec 8.1). When the theme is dark and the window light, or the other way round, Fresh's
/// built-in theme of the window's lightness is used instead, since the diffs keep the app's background.
struct GitSyntaxPalette: Equatable {
  struct Style: Equatable {
    var color: NSColor
    var bold = false
    var italic = false
  }

  /// The theme the colors came from (its `name`), and its file.
  var theme = ""
  var source: URL?
  /// Per syntax category (fcsyntax::Category: 1 comment … 9 variable); a missing one keeps the text color.
  var styles: [UInt8: Style] = [:]

  /// Category to theme key, as Fresh maps its own highlight categories: numbers and constants share a color, and directives
  /// take the keyword's (Fresh has no key for either).
  static let keys: [UInt8: String] = [1: "comment", 2: "string", 3: "constant", 4: "keyword", 5: "type", 6: "function", 7: "constant", 8: "keyword",
                                      9: "variable"]
  /// The keys every complete theme names; a theme without them takes the rest from built-in light or dark.
  static let required = ["keyword", "string", "comment", "function", "type", "variable", "constant", "operator"]

  /// What the Editor draws for Fresh's 16 named colors (Fresh's web UI table, `webui/mod.rs`).
  static let named: [String: (Int, Int, Int)] = [
    "Black": (0, 0, 0), "Red": (0xCD, 0x31, 0x31), "Green": (0x0D, 0xBC, 0x79), "Yellow": (0xE5, 0xE5, 0x10), "Blue": (0x24, 0x72, 0xC8),
    "Magenta": (0xBC, 0x3F, 0xBC), "Cyan": (0x11, 0xA8, 0xCD), "Gray": (0xE5, 0xE5, 0xE5), "DarkGray": (0x66, 0x66, 0x66),
    "LightRed": (0xF1, 0x4C, 0x4C), "LightGreen": (0x23, 0xD1, 0x8B), "LightYellow": (0xF5, 0xF5, 0x43), "LightBlue": (0x3B, 0x8E, 0xEA),
    "LightMagenta": (0xD6, 0x70, 0xD6), "LightCyan": (0x29, 0xB8, 0xDB), "White": (0xFF, 0xFF, 0xFF),
  ]
  /// The table Fresh uses only to tell whether a theme with a named background is light (`color_to_rgb`).
  static let namedForLightness: [String: (Int, Int, Int)] = [
    "Black": (0, 0, 0), "Red": (205, 0, 0), "Green": (0, 205, 0), "Yellow": (205, 205, 0), "Blue": (0, 0, 238), "Magenta": (205, 0, 205),
    "Cyan": (0, 205, 205), "Gray": (229, 229, 229), "DarkGray": (127, 127, 127), "LightRed": (255, 0, 0), "LightGreen": (0, 255, 0),
    "LightYellow": (255, 255, 0), "LightBlue": (92, 92, 255), "LightMagenta": (255, 0, 255), "LightCyan": (0, 255, 255), "White": (255, 255, 255),
  ]

  /// Where Fresh keeps its settings on macOS (it ignores the XDG variables there).
  static var configDirectory: URL {
    let home = ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
    return home.appendingPathComponent(".config/fresh")
  }

  /// Fresh's built-in themes, copied into the app at build time; nil when they are missing (then there are no syntax colors).
  static var builtinDirectory: URL? {
    guard let url = Bundle.main.resourceURL?.appendingPathComponent("FreshThemes"), FileManager.default.fileExists(atPath: url.path) else { return nil }
    return url
  }

  /// The configured theme's colors for a light or dark window; nil without the built-in themes.
  static func load(configDirectory: URL = configDirectory, builtinDirectory: URL? = builtinDirectory, dark: Bool) -> GitSyntaxPalette? {
    guard let builtinDirectory else { return nil }
    let reader = Reader(config: configDirectory, builtins: builtinDirectory)
    var theme = reader.theme(named: reader.configuredTheme()) ?? reader.builtin("high-contrast")
    if let current = theme, current.isLight == dark { theme = reader.builtin(dark ? "dark" : "light") }
    guard let theme else { return nil }
    return GitSyntaxPalette(theme: theme.name, source: theme.file, styles: keys.compactMapValues { theme.syntax[$0] })
  }

  /// The files the palette depends on, with their modification dates, so a cache knows when to read it again.
  static func stamp(configDirectory: URL = configDirectory, source: URL? = nil) -> [Date?] {
    let files = ["config.json", "config_macos.json", "themes"].map { configDirectory.appendingPathComponent($0) } + (source.map { [$0] } ?? [])
    return files.map { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
  }

  // MARK: Reading Fresh's themes

  /// A theme as far as the diffs need it: its name, whether it is light, and its syntax styles.
  struct Theme {
    var name: String
    var isLight: Bool
    var syntax: [String: Style]
    var file: URL?
  }

  struct Reader {
    let config: URL
    let builtins: URL

    /// `theme` from config.json, with config_macos.json over it (both JSON with comments); Fresh's default without one.
    func configuredTheme() -> String {
      var value = "high-contrast"
      for file in ["config.json", "config_macos.json"] {
        guard let data = FileManager.default.contents(atPath: config.appendingPathComponent(file).path),
              let object = (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any],
              let theme = object["theme"] as? String else { continue }
        value = theme
      }
      return value
    }

    static func normalize(_ name: String) -> String {
      name.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
    }

    private func object(at url: URL) -> [String: Any]? {
      guard let data = FileManager.default.contents(atPath: url.path) else { return nil }
      return (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any]
    }

    func builtin(_ name: String) -> Theme? {
      let wanted = Self.normalize(name)
      let files = (try? FileManager.default.contentsOfDirectory(atPath: builtins.path)) ?? []
      guard let file = files.first(where: { $0.hasSuffix(".json") && Self.normalize(String($0.dropLast(5))) == wanted }),
            let raw = object(at: builtins.appendingPathComponent(file)) else { return nil }
      return theme(raw)
    }

    /// A configured value: `builtin://NAME` or a built-in's name, a file under themes/ for a value ending in .json, `file://PATH`,
    /// or the name of a user theme; nil when none is found or the theme is refused (Fresh then shows high-contrast).
    func theme(named value: String) -> Theme? {
      if value.hasPrefix("builtin://") { return builtin(String(value.dropFirst(10))) }
      if value.hasPrefix("file://") { return user(URL(fileURLWithPath: Self.expand(String(value.dropFirst(7))))) }
      if value.hasSuffix(".json") {
        let path = Self.expand(value)
        return user(path.hasPrefix("/") ? URL(fileURLWithPath: path) : config.appendingPathComponent("themes").appendingPathComponent(path))
      }
      if let found = builtin(value) { return found }
      // A user theme whose name matches, under themes/ (theme packages aside).
      let wanted = Self.normalize(value)
      let root = config.appendingPathComponent("themes")
      guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return nil }
      for case let url as URL in walker {
        if url.lastPathComponent == "packages" { walker.skipDescendants(); continue }
        guard url.pathExtension == "json", let raw = object(at: url), let name = raw["name"] as? String, Self.normalize(name) == wanted else { continue }
        return theme(raw).map { var found = $0; found.file = url; return found }
      }
      return nil
    }

    private func user(_ url: URL) -> Theme? { object(at: url).flatMap { theme($0) }.map { var found = $0; found.file = url; return found } }

    /// Theme::from_json for the syntax section: a theme that extends a built-in is laid over it; one without the required keys is
    /// laid over built-in light or dark, by the lightness of its background.
    func theme(_ raw: [String: Any]) -> Theme? {
      guard let name = raw["name"] as? String else { return nil }
      let section = raw["syntax"] as? [String: Any] ?? [:]
      let editor = raw["editor"] as? [String: Any] ?? [:]
      var isLight = Self.isLight(editor["bg"])
      var styles: [String: Style] = [:]
      if let extends = raw["extends"] as? String {
        guard let base = builtin(extends.hasPrefix("builtin://") ? String(extends.dropFirst(10)) : extends) else { return nil }
        styles = base.syntax
        if editor["bg"] == nil { isLight = base.isLight }
      } else if !GitSyntaxPalette.required.allSatisfy({ section[$0] != nil }), let base = builtin(isLight ? "light" : "dark") {
        styles = base.syntax
      }
      for (key, value) in section {
        if let style = Self.style(value) { styles[key] = style } else if Self.isDefault(value) { styles[key] = nil }
      }
      return Theme(name: name, isLight: isLight, syntax: styles)
    }

    /// Theme::is_light: the luminance of `editor.bg` over 0.5; a theme without a color for it is dark.
    static func isLight(_ value: Any?) -> Bool {
      let rgb: (Int, Int, Int)?
      if let list = value as? [Any], list.count == 3, let r = list[0] as? Int, let g = list[1] as? Int, let b = list[2] as? Int {
        rgb = (r, g, b)
      } else if let name = value as? String {
        rgb = GitSyntaxPalette.namedForLightness[name]
      } else {
        rgb = nil
      }
      guard let (r, g, b) = rgb else { return false }
      return 0.2126 * Double(r) / 255 + 0.7152 * Double(g) / 255 + 0.0722 * Double(b) / 255 > 0.5
    }

    static func isDefault(_ value: Any) -> Bool { (value as? String).map { $0 == "Default" || $0 == "Reset" } ?? false }

    /// `[r, g, b]`, one of the 16 names (an unknown name is White, as in Fresh), or `{"color": …, "modifier": [...]}`; nil for
    /// Default, which is the text color.
    static func style(_ value: Any) -> Style? {
      if let object = value as? [String: Any] {
        guard let color = object["color"], var style = Self.style(color) else { return nil }
        let modifiers = object["modifier"] as? [String] ?? []
        style.bold = modifiers.contains("bold")
        style.italic = modifiers.contains("italic")
        return style
      }
      if let list = value as? [Any] {
        guard list.count == 3, let r = list[0] as? Int, let g = list[1] as? Int, let b = list[2] as? Int,
              [r, g, b].allSatisfy({ (0...255).contains($0) }) else { return nil }
        return Style(color: NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
      }
      if let name = value as? String, !isDefault(name) {
        let (r, g, b) = GitSyntaxPalette.named[name] ?? (255, 255, 255)
        return Style(color: NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
      }
      return nil
    }

    /// `~`, `$VAR` and `${VAR}` in a path, as Fresh expands them.
    static func expand(_ input: String) -> String {
      let environment = ProcessInfo.processInfo.environment
      var text = input
      if text.hasPrefix("~"), let home = environment["HOME"] { text = home + text.dropFirst() }
      var out = ""
      var i = text.startIndex
      while i < text.endIndex {
        guard text[i] == "$", text.index(after: i) < text.endIndex else {
          out.append(text[i])
          i = text.index(after: i)
          continue
        }
        let next = text.index(after: i)
        if text[next] == "{", let close = text[next...].firstIndex(of: "}") {
          let name = String(text[text.index(after: next)..<close])
          out += environment[name] ?? String(text[i...close])
          i = text.index(after: close)
          continue
        }
        var end = next
        while end < text.endIndex, text[end].isASCII, text[end].isLetter || text[end].isNumber || text[end] == "_" { end = text.index(after: end) }
        if end == next {
          out.append("$")
          i = next
          continue
        }
        let name = String(text[next..<end])
        out += environment[name] ?? String(text[i..<end])
        i = end
      }
      return out
    }
  }
}
