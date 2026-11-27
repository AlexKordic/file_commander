import AppKit
import ExplainerKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Apps: which default apps Enter may open files in, and file types sent to the
/// editor or another app instead.
struct AppsSettings: View {
  @Environment(AppController.self) private var app
  @State private var rows: [DefaultAppsSurvey.Row] = []
  @State private var candidates: [String: [AppRef]] = [:]
  @State private var newType = ""
  @State private var newChoice = OpenPreferences.editor

  var body: some View {
    Form {
      Section {
        Text("Enter opens a file in its default app when that app is on here. A file whose app is off asks first. F4 always opens the editor.")
          .font(.callout).foregroundStyle(.secondary)
        ForEach(rows) { appRow($0) }
        HStack {
          Button("Add App…", action: addApp).explainerAnchor("settings.apps.add", action: addApp)
          Spacer()
          Button("Restore Defaults") {
            app.preferences.open.apps = [:]
            app.preferences.open.types = [:]
          }
        }
      } header: { Text("Default apps on this Mac") }
      .explainerAnchor("settings.apps.list")

      Section {
        Text("A file type can go to the editor, or to another app, instead of its default app.")
          .font(.callout).foregroundStyle(.secondary)
        ForEach(app.preferences.open.types.keys.sorted(), id: \.self) { typeRow($0) }
        HStack {
          TextField("Extension", text: $newType).frame(width: 110).onSubmit(addType)
          Picker("Opens in", selection: $newChoice) { choices(for: cleaned(newType)) }.frame(maxWidth: 300)
          Button("Add", action: addType).disabled(cleaned(newType).isEmpty)
        }
        .onChange(of: newType) { _, text in load(cleaned(text)) }
      } header: { Text("File types") }
      .explainerAnchor("settings.apps.types")
    }
    .formStyle(.grouped)
    .onAppear {
      rows = DefaultAppsSurvey.run(app.preferences.open)
      for ext in app.preferences.open.types.keys { load(ext) }
    }
  }

  private func appRow(_ row: DefaultAppsSurvey.Row) -> some View {
    let a = row.app
    return HStack(spacing: 10) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 28, height: 28)
      VStack(alignment: .leading, spacing: 2) {
        Text(a.name)
        if !row.extensions.isEmpty {
          Text(row.extensions.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        if let note = note(a) { Text(note).font(.caption).foregroundStyle(.orange) }
        if !KnownApps.trusted(a.url) {
          Text(a.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(a.url.path)
        }
      }
      Spacer()
      Toggle("Open with Enter", isOn: Binding(
        get: { app.preferences.open.apps[a.id] ?? KnownApps.onByDefault(a) },
        set: { on in app.preferences.open.apps[a.id] = on == KnownApps.onByDefault(a) ? nil : on }))
        .labelsHidden()
        .toggleStyle(.switch)
        .explainerAnchor("settings.apps.toggle[app=\(a.name)]")
    }
  }

  /// Why an app starts off.
  private func note(_ app: AppRef) -> String? {
    if let reason = KnownApps.reason(app.id) { return "Starts off: it \(reason)" }
    if KnownApps.table[app.id] == nil { return "Starts off: not an app File Commander knows" }
    if !KnownApps.trusted(app.url) { return "Starts off: not in an Applications or system folder" }
    return nil
  }

  private func typeRow(_ ext: String) -> some View {
    HStack {
      Text(".\(ext)").font(.body.monospaced()).frame(width: 110, alignment: .leading)
      Picker("Opens in", selection: Binding(
        get: { app.preferences.open.types[ext] ?? OpenPreferences.editor },
        set: { app.preferences.open.types[ext] = $0 })) { choices(for: ext) }
        .labelsHidden()
        .frame(maxWidth: 300)
      Spacer()
      Button { app.preferences.open.types[ext] = nil } label: { Image(systemName: "minus.circle") }
        .buttonStyle(.borderless)
        .help("Use the default app again")
    }
  }

  @ViewBuilder private func choices(for ext: String) -> some View {
    Text("File Commander's editor").tag(OpenPreferences.editor)
    let apps = candidates[ext] ?? []
    if let chosen = app.preferences.open.types[ext], chosen != OpenPreferences.editor, !apps.contains(where: { $0.id == chosen }) {
      Text(chosen).tag(chosen)
    }
    ForEach(apps) { Text($0.name).tag($0.id) }
  }

  private func load(_ ext: String) {
    guard !ext.isEmpty, candidates[ext] == nil else { return }
    candidates[ext] = DefaultAppsSurvey.candidates(for: ext)
  }

  /// "*.MD", ".md" and "md" are the same type.
  private func cleaned(_ text: String) -> String {
    var ext = text.trimmingCharacters(in: .whitespaces).lowercased()
    if ext.hasPrefix("*") { ext.removeFirst() }
    if ext.hasPrefix(".") { ext.removeFirst() }
    return ext.contains("/") || ext.contains(" ") ? "" : ext
  }

  private func addType() {
    let ext = cleaned(newType)
    guard !ext.isEmpty else { return }
    load(ext)
    app.preferences.open.types[ext] = newChoice
    newType = ""
    newChoice = OpenPreferences.editor
  }

  private func addApp() {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowedContentTypes = [.application]
    panel.allowsMultipleSelection = true
    panel.prompt = "Turn On"
    guard panel.runModal() == .OK else { return }
    for url in panel.urls {
      let a = AppRef(url: url)
      app.preferences.open.met[a.id] = url.path
      app.preferences.open.apps[a.id] = KnownApps.onByDefault(a) ? nil : true
    }
    rows = DefaultAppsSurvey.run(app.preferences.open)
  }
}
