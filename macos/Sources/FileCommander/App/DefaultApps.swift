import AppKit
import ExplainerKit
import FCKit
import UniformTypeIdentifiers

/// What Settings › Apps keeps: the apps Enter may open files in, and file types sent elsewhere.
struct OpenPreferences: Codable, Equatable {
  /// What a file type may be sent to besides an app: File Commander's editor.
  static let editor = "editor"
  /// The user's choices by bundle id; an app without one follows `KnownApps`.
  var apps: [String: Bool] = [:]
  /// Extension (lowercased, without the dot) to `editor` or an app's bundle id.
  var types: [String: String] = [:]
  /// Apps Enter met or the user added, by bundle id, with where they were, so Settings lists them.
  var met: [String: String] = [:]

  init() {}

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    apps = try c.decodeIfPresent([String: Bool].self, forKey: .apps) ?? [:]
    types = try c.decodeIfPresent([String: String].self, forKey: .types) ?? [:]
    met = try c.decodeIfPresent([String: String].self, forKey: .met) ?? [:]
  }
}

/// An app as Enter and Settings › Apps name it.
struct AppRef: Hashable, Identifiable {
  /// The bundle id, or the path for a bundle without one.
  var id: String
  var url: URL
  var name: String

  init(id: String, url: URL, name: String) {
    self.id = id
    self.url = url
    self.name = name
  }

  init(url: URL) {
    let name = FileManager.default.displayName(atPath: url.path)
    self.init(id: Bundle(url: url)?.bundleIdentifier ?? url.path, url: url,
              name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
  }
}

/// Apps File Commander knows: those that show a file without changing anything start on; the
/// others start off, with the reason Settings › Apps shows. Every other app starts off.
enum KnownApps {
  enum Kind: Equatable { case on, runs, installs, library, extracts }

  static let table: [String: Kind] = [
    // Apple's viewers and editors.
    "com.apple.Preview": .on, "com.apple.QuickTimePlayerX": .on, "com.apple.Safari": .on, "com.apple.TextEdit": .on,
    "com.apple.FontBook": .on, "com.apple.mail": .on, "com.apple.Console": .on, "com.apple.DiskImageMounter": .on,
    "com.apple.iWork.Pages": .on, "com.apple.iWork.Numbers": .on, "com.apple.iWork.Keynote": .on, "com.apple.dt.Xcode": .on,
    // Well-known players, browsers, office suites and code editors.
    "org.videolan.vlc": .on, "com.colliderli.iina": .on, "com.google.Chrome": .on, "org.mozilla.firefox": .on,
    "com.microsoft.Word": .on, "com.microsoft.Excel": .on, "com.microsoft.Powerpoint": .on, "org.libreoffice.script": .on,
    "com.adobe.Reader": .on, "com.sublimetext.4": .on, "com.sublimetext.3": .on, "com.microsoft.VSCode": .on,
    "com.barebones.bbedit": .on,
    // They run what they open.
    "com.apple.Terminal": .runs, "com.googlecode.iterm2": .runs, "dev.warp.Warp-Stable": .runs,
    "com.apple.installer": .installs, "com.apple.IPAInstaller": .installs,
    "com.apple.Music": .library, "com.apple.Photos": .library, "com.apple.iBooksX": .library, "com.apple.TV": .library,
    "com.apple.AddressBook": .library, "com.apple.CalendarFileHandler": .library,
    "com.apple.archiveutility": .extracts, "com.macpaw.site.theunarchiver": .extracts,
  ]

  static func reason(_ id: String) -> String? {
    switch table[id] {
    case .runs: return "runs the files it opens"
    case .installs: return "installs software"
    case .library: return "adds files to its library"
    case .extracts: return "extracts next to the file; Enter browses archives itself"
    case .on, nil: return nil
    }
  }

  static func runsFiles(_ id: String) -> Bool { table[id] == .runs }

  /// The folders where a known app's id is believed: an app elsewhere (a download, a test
  /// browser in a cache folder) could carry any id.
  static func trusted(_ url: URL) -> Bool {
    let path = url.standardizedFileURL.path
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return ["/Applications/", home + "/Applications/", "/System/Applications/", "/System/Library/CoreServices/",
            "/System/Volumes/Preboot/Cryptexes/"].contains { path.hasPrefix($0) }
  }

  /// Whether Enter may use the app when the user hasn't chosen.
  static func onByDefault(_ app: AppRef) -> Bool { table[app.id] == .on && trusted(app.url) }
}

/// Files for one app, in the order they came.
struct AppFiles: Identifiable {
  var app: AppRef
  var files: [URL]
  var id: String { app.id }
}

/// What Enter does with a set of files.
struct OpenPlan: Identifiable {
  static let countLimit = 10
  let id = UUID()
  var side = 0
  /// Apps Enter may use, with their files.
  var groups: [AppFiles] = []
  /// Apps that are off, with their files: they open only after a question.
  var asks: [AppFiles] = []
  /// File types Settings › Apps sends to the editor.
  var toEditor: [URL] = []
  /// No app opens these.
  var noApp: [URL] = []

  var appFileCount: Int { (groups + asks).reduce(0) { $0 + $1.files.count } }
  var needsQuestion: Bool { !asks.isEmpty || appFileCount > OpenPlan.countLimit }
}

/// Decides where each file goes: a file type's choice in Settings › Apps first, then the file's
/// default app when it is on; an app that is off waits for a question.
struct OpenRules {
  var preferences: OpenPreferences
  var defaultApp: (URL) -> AppRef?
  var appWithID: (String) -> AppRef?

  func isOn(_ app: AppRef) -> Bool { preferences.apps[app.id] ?? KnownApps.onByDefault(app) }

  func plan(_ files: [URL], side: Int = 0) -> OpenPlan {
    var plan = OpenPlan(side: side)
    func add(_ file: URL, _ app: AppRef, to list: inout [AppFiles]) {
      if let at = list.firstIndex(where: { $0.app.id == app.id }) { list[at].files.append(file) } else { list.append(AppFiles(app: app, files: [file])) }
    }
    for file in files {
      let ext = file.pathExtension.lowercased()
      if !ext.isEmpty, let choice = preferences.types[ext] {
        if choice == OpenPreferences.editor { plan.toEditor.append(file); continue }
        // A chosen app is allowed by the choice itself.
        if let app = appWithID(choice) { add(file, app, to: &plan.groups); continue }
      }
      guard let app = defaultApp(file) else { plan.noApp.append(file); continue }
      if isOn(app) { add(file, app, to: &plan.groups) } else { add(file, app, to: &plan.asks) }
    }
    return plan
  }

  static func live(_ preferences: OpenPreferences) -> OpenRules {
    OpenRules(preferences: preferences,
              defaultApp: { NSWorkspace.shared.urlForApplication(toOpen: $0).map(AppRef.init(url:)) },
              appWithID: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0).map(AppRef.init(url:)) })
  }
}

/// The default apps of common file types on this Mac, for Settings › Apps.
enum DefaultAppsSurvey {
  static let extensions = """
  txt md markdown rtf pdf epub html htm xml json yaml yml csv tsv log ini conf plist
  c h cpp hpp m mm swift py rb js ts tsx go rs java kt sh zsh bash command tool lua sql css scss
  png jpg jpeg gif heic heif tiff tif bmp webp svg ico icns psd raw cr2 nef dng
  mp3 m4a aac wav aiff aif flac ogg opus mid midi
  mp4 m4v mov avi mkv webm mpg mpeg 3gp
  zip tar gz tgz bz2 xz 7z dmg pkg iso
  doc docx xls xlsx ppt pptx odt ods odp pages numbers key
  ttf otf woff woff2 ics vcf eml webloc url ipa sqlite db
  """.split(whereSeparator: \.isWhitespace).map(String.init)

  struct Row: Identifiable {
    var app: AppRef
    var extensions: [String]
    var id: String { app.id }
  }

  /// One row per app: those that are default for a surveyed type, then those the user met or chose.
  static func run(_ preferences: OpenPreferences) -> [Row] {
    var rows: [String: Row] = [:]
    for ext in extensions {
      guard let type = UTType(filenameExtension: ext), let url = NSWorkspace.shared.urlForApplication(toOpen: type) else { continue }
      let app = AppRef(url: url)
      rows[app.id, default: Row(app: app, extensions: [])].extensions.append(ext)
    }
    let others = Set(preferences.met.keys).union(preferences.apps.keys).union(preferences.types.values.filter { $0 != OpenPreferences.editor })
    for id in others where rows[id] == nil {
      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) ?? preferences.met[id].map { URL(fileURLWithPath: $0) }
      guard let url, FileManager.default.fileExists(atPath: url.path) else { continue }
      rows[id] = Row(app: AppRef(id: id, url: url, name: AppRef(url: url).name), extensions: [])
    }
    return rows.values.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
  }

  /// The apps that say they open files of this type, for a file type's choice.
  static func candidates(for ext: String) -> [AppRef] {
    guard let type = UTType(filenameExtension: ext) else { return [] }
    var seen = Set<String>()
    return NSWorkspace.shared.urlsForApplications(toOpen: type).map(AppRef.init(url:)).filter { seen.insert($0.id).inserted }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
}

// MARK: Opening

extension AppController {
  /// Explainers and the tutorial name the apps instead of starting them.
  var recordsOpens: Bool { tutorial.isRunning || CommandLine.arguments.contains("--run-explainer") }

  /// Enter on files: an "OpenDefault" request from the engine.
  func openInApps(_ request: DialogRequest) {
    let plan = OpenRules.live(preferences.open).plan(request.selected.map { URL(fileURLWithPath: $0) }, side: request.side)
    for group in plan.groups + plan.asks where preferences.open.met[group.app.id] == nil && !recordsOpens {
      preferences.open.met[group.app.id] = group.app.url.path
    }
    Trace.write("open \(plan.groups.map { "\($0.app.id)×\($0.files.count)" }) ask \(plan.asks.map(\.app.id)) editor \(plan.toEditor.count) none \(plan.noApp.count)")
    if plan.needsQuestion {
      sheet = .openFiles(plan)
    } else {
      carryOut(plan, asked: false)
    }
  }

  /// Opens the plan's files; `asked` includes the apps that were off, after the question.
  func carryOut(_ plan: OpenPlan, asked: Bool) {
    var notes: [String] = []
    for group in plan.groups + (asked ? plan.asks : []) {
      let names = group.files.map(\.lastPathComponent).joined(separator: ", ")
      if recordsOpens {
        notes.append("Opens \(names) in \(group.app.name)")
        continue
      }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = true
      let app = group.app
      NSWorkspace.shared.open(group.files, withApplicationAt: app.url, configuration: configuration) { _, error in
        guard let error else { return }
        let text = "Couldn't open \(names) in \(app.name): \(error.localizedDescription)"
        DispatchQueue.main.async { Engine.shared.reportError(text) }
      }
    }
    if !plan.toEditor.isEmpty, let error = engine.openFilesInEditor(plan.toEditor.map(\.path)) { engine.reportError(error) }
    if !plan.noApp.isEmpty {
      let names = plan.noApp.map(\.lastPathComponent)
      let shown = names.count > 2 ? "\(names[0]) and \(names.count - 1) more" : names.joined(separator: " and ")
      notes.append("No app opens \(shown); F4 opens \(names.count == 1 ? "it" : "them") in the editor")
    }
    if !notes.isEmpty { flash(notes.joined(separator: " · ")) }
  }
}
