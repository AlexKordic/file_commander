import AppKit
import ExplainerKit
import FCKit
import UniformTypeIdentifiers

/// What Settings › Apps keeps: which file types Enter opens in their default apps, and file types sent elsewhere.
struct OpenPreferences: Codable, Equatable {
  /// What a file type may be sent to besides an app: File Commander's editor.
  static let editor = "editor"
  /// The user's switches, by bundle id and then extension (lowercased, without the dot; "" for files without one).
  /// A type without a switch follows `apps`, then `KnownApps`.
  var appTypes: [String: [String: Bool]] = [:]
  /// Whole-app choices, from before the switches were per type; a type's switch wins.
  var apps: [String: Bool] = [:]
  /// Extension to `editor` or an app's bundle id: that type goes there instead of its default app.
  var types: [String: String] = [:]
  /// Extensions Enter met that the survey doesn't list, so Settings › Apps shows them too.
  var seenTypes: [String] = []

  init() {}

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    appTypes = try c.decodeIfPresent([String: [String: Bool]].self, forKey: .appTypes) ?? [:]
    apps = try c.decodeIfPresent([String: Bool].self, forKey: .apps) ?? [:]
    types = try c.decodeIfPresent([String: String].self, forKey: .types) ?? [:]
    seenTypes = try c.decodeIfPresent([String].self, forKey: .seenTypes) ?? []
  }

  /// Whether Enter opens files of this type in this app, their default app, without asking.
  func isOn(_ app: AppRef, _ ext: String) -> Bool { appTypes[app.id]?[ext] ?? wholeApp(app) }

  /// What a type's switch falls back to.
  func wholeApp(_ app: AppRef) -> Bool { apps[app.id] ?? KnownApps.onByDefault(app) }

  /// Sets a type's switch; one that matches the fallback is not kept.
  mutating func set(_ app: AppRef, _ ext: String, on: Bool) {
    var switches = appTypes[app.id] ?? [:]
    switches[ext] = on == wholeApp(app) ? nil : on
    appTypes[app.id] = switches.isEmpty ? nil : switches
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
      if preferences.isOn(app, ext) { add(file, app, to: &plan.groups) } else { add(file, app, to: &plan.asks) }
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

  /// The surveyed types, then those Enter met and those with a choice, each once.
  static func allTypes(_ preferences: OpenPreferences) -> [String] {
    var seen = Set<String>()
    return (extensions + preferences.seenTypes + preferences.types.keys.sorted()).filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  /// Each type's default app; types no app opens are left out.
  static func defaults(_ types: [String]) -> [String: AppRef] {
    var out: [String: AppRef] = [:]
    for ext in types {
      if let type = UTType(filenameExtension: ext), let url = NSWorkspace.shared.urlForApplication(toOpen: type) { out[ext] = AppRef(url: url) }
    }
    return out
  }

  /// The apps that say they open files of this type, for a file type's choice.
  static func candidates(for ext: String) -> [AppRef] {
    guard let type = UTType(filenameExtension: ext) else { return [] }
    var seen = Set<String>()
    return NSWorkspace.shared.urlsForApplications(toOpen: type).map(AppRef.init(url:)).filter { seen.insert($0.id).inserted }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  /// One group per app, with the types Enter opens there: types whose default app it is, and
  /// types chosen for it. `nil` is File Commander's editor.
  struct Group: Identifiable {
    var app: AppRef?
    var types: [(ext: String, chosen: Bool)]
    var id: String { app?.id ?? OpenPreferences.editor }
  }

  static func groups(_ preferences: OpenPreferences, defaults: [String: AppRef], chosen: (String) -> AppRef?) -> [Group] {
    var groups: [String: Group] = [:]
    for ext in allTypes(preferences) {
      if let choice = preferences.types[ext] {
        if choice == OpenPreferences.editor {
          groups[choice, default: Group(app: nil, types: [])].types.append((ext, true))
          continue
        }
        if let app = chosen(choice) {
          groups[app.id, default: Group(app: app, types: [])].types.append((ext, true))
          continue
        }
      }
      guard let app = defaults[ext] else { continue }
      groups[app.id, default: Group(app: app, types: [])].types.append((ext, false))
    }
    return groups.values.sorted { a, b in
      guard let left = a.app, let right = b.app else { return a.app == nil }
      return left.name.localizedStandardCompare(right.name) == .orderedAscending
    }
  }
}

// MARK: Opening

extension AppController {
  /// Explainers and the tutorial name the apps instead of starting them.
  var recordsOpens: Bool { tutorial.isRunning || CommandLine.arguments.contains("--run-explainer") }

  /// Enter on files: an "OpenDefault" request from the engine.
  func openInApps(_ request: DialogRequest) {
    openInApps(request.selected.map { URL(fileURLWithPath: $0) }, side: request.side)
  }

  /// Opens local files as Enter does: the apps Settings › Apps allows, the question for the rest.
  func openInApps(_ files: [URL], side: Int) {
    let plan = OpenRules.live(preferences.open).plan(files, side: side)
    // Types the survey doesn't list stay in Settings › Apps once Enter has met them.
    let listed = Set(DefaultAppsSurvey.allTypes(preferences.open))
    for ext in Set((plan.groups + plan.asks).flatMap { $0.files.map { $0.pathExtension.lowercased() } })
    where !ext.isEmpty && !listed.contains(ext) && !recordsOpens && preferences.open.seenTypes.count < 200 {
      preferences.open.seenTypes.append(ext)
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
    if !plan.toEditor.isEmpty, let error = engine.openFilesInEditor(plan.toEditor.map(\.path)) { AppController.shared.reportEditorError(error) }
    if !plan.noApp.isEmpty {
      let names = plan.noApp.map(\.lastPathComponent)
      let shown = names.count > 2 ? "\(names[0]) and \(names.count - 1) more" : names.joined(separator: " and ")
      notes.append("No app opens \(shown); F4 opens \(names.count == 1 ? "it" : "them") in the editor")
    }
    if !notes.isEmpty { flash(notes.joined(separator: " · ")) }
  }
}
