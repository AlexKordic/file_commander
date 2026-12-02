import AppKit
import ExplainerKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Apps: for each app, the file types Enter opens in it, each with its own switch;
/// and file types sent to the editor or another app instead of their default app.
struct AppsSettings: View {
  @Environment(AppController.self) private var app
  /// Each listed type's default app.
  @State private var defaults: [String: AppRef] = [:]
  /// Apps chosen for a type, by bundle id.
  @State private var chosenApps: [String: AppRef] = [:]
  /// The apps that open each type, for the choices.
  @State private var candidates: [String: [AppRef]] = [:]
  @State private var newType = ""
  @State private var newChoice = OpenPreferences.editor

  var body: some View {
    Form {
      Section {
        Text("Enter opens a file in its default app when its type is on here; a type that is off asks first. Right-click a type to send it to another app or to the editor. F4 always opens the editor.")
          .font(.callout).foregroundStyle(.secondary)
        ForEach(DefaultAppsSurvey.groups(app.preferences.open, defaults: defaults, chosen: { chosenApps[$0] })) { groupRow($0) }
        HStack {
          Spacer()
          Button("Restore Defaults") {
            app.preferences.open.appTypes = [:]
            app.preferences.open.apps = [:]
            app.preferences.open.types = [:]
          }
        }
      } header: { Text("Default apps on this Mac") }
      .explainerAnchor("settings.apps.list")

      Section {
        ForEach(app.preferences.open.types.keys.sorted(), id: \.self) { typeRow($0) }
        FileTypeRow(label: {
          TextField("Extension", text: $newType, prompt: Text("Extension, such as py"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 200)
            .onSubmit(addType)
        }, picker: {
          Picker("Opens in", selection: $newChoice) { choices(for: cleaned(newType)) }
        }, trailing: {
          Button("Add", action: addType).disabled(cleaned(newType).isEmpty)
        })
        .onChange(of: newType) { _, text in load(cleaned(text)) }
      } header: {
        Text("File types")
      } footer: {
        Text("A file type here goes to the editor or to the chosen app instead of its default app.")
          .font(.callout).foregroundStyle(.secondary)
      }
      .explainerAnchor("settings.apps.types")
    }
    .formStyle(.grouped)
    .onAppear(perform: reload)
    .onChange(of: app.preferences.open.types) { _, _ in reload() }
    .task { await loadCandidates() }
  }

  // MARK: Apps and their types

  private func groupRow(_ group: DefaultAppsSurvey.Group) -> some View {
    let name = group.app?.name ?? "File Commander's editor"
    let on = group.types.filter { isOn(group, $0.ext, chosen: $0.chosen) }.count
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Image(nsImage: icon(group)).resizable().frame(width: 28, height: 28)
        VStack(alignment: .leading, spacing: 2) {
          Text(name)
          if let a = group.app, let note = note(a) { Text(note).font(.caption).foregroundStyle(.orange) }
          if let a = group.app, !KnownApps.trusted(a.url) {
            Text(a.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(a.url.path)
          }
        }
        Spacer()
        Text("\(on) of \(group.types.count) on").font(.caption).foregroundStyle(.secondary).monospacedDigit()
      }
      FlowLayout(spacing: 6) {
        ForEach(group.types, id: \.ext) { type in chip(group, type.ext, chosen: type.chosen) }
      }
      .padding(.leading, 38)
    }
    .padding(.vertical, 2)
    .explainerAnchor("settings.apps.app[name=\(name)]")
  }

  private func icon(_ group: DefaultAppsSurvey.Group) -> NSImage {
    guard let a = group.app else { return NSImage(named: NSImage.applicationIconName) ?? NSImage() }
    return NSWorkspace.shared.icon(forFile: a.url.path)
  }

  private func isOn(_ group: DefaultAppsSurvey.Group, _ ext: String, chosen: Bool) -> Bool {
    guard !chosen, let a = group.app else { return true }
    return app.preferences.open.isOn(a, ext)
  }

  /// One type's switch. A chosen type is on; turning it off sends the type back to its default app.
  private func chip(_ group: DefaultAppsSurvey.Group, _ ext: String, chosen: Bool) -> some View {
    let name = group.app?.name ?? "the editor"
    return Toggle(isOn: Binding(
      get: { isOn(group, ext, chosen: chosen) },
      set: { on in
        if chosen {
          if !on { app.preferences.open.types[ext] = nil }
        } else if let a = group.app {
          app.preferences.open.set(a, ext, on: on)
        }
      })) {
      HStack(spacing: 3) {
        Text(".\(ext)").font(.callout.monospaced()).lineLimit(1)
        if chosen { Image(systemName: "pin.fill").imageScale(.small) }
      }
    }
    .toggleStyle(TypeChipStyle())
    .help(chosen ? "Chosen for .\(ext): Enter opens it in \(name). Turn it off to use the default app again."
                 : isOn(group, ext, chosen: false) ? "Enter opens .\(ext) in \(name)." : "Enter asks before opening .\(ext) in \(name).")
    .contextMenu { menu(group, ext, chosen: chosen) }
    .explainerAnchor("settings.apps.type[ext=\(ext)]")
  }

  @ViewBuilder private func menu(_ group: DefaultAppsSurvey.Group, _ ext: String, chosen: Bool) -> some View {
    let current = group.app?.id ?? OpenPreferences.editor
    ForEach((candidates[ext] ?? []).filter { $0.id != current }) { other in
      Button("Open .\(ext) in \(other.name)") { choose(ext, other) }
    }
    if current != OpenPreferences.editor {
      Button("Open .\(ext) in File Commander's editor") { app.preferences.open.types[ext] = OpenPreferences.editor }
    }
    if chosen, let usual = defaults[ext] {
      Divider()
      Button("Use the default app, \(usual.name)") { app.preferences.open.types[ext] = nil }
    }
  }

  /// Sends a type to another app; its own default app needs no choice, only its switch on.
  private func choose(_ ext: String, _ other: AppRef) {
    if defaults[ext]?.id == other.id {
      app.preferences.open.types[ext] = nil
      app.preferences.open.set(other, ext, on: true)
    } else {
      chosenApps[other.id] = other
      app.preferences.open.types[ext] = other.id
    }
  }

  /// Why an app's types start off.
  private func note(_ a: AppRef) -> String? {
    if let reason = KnownApps.reason(a.id) { return "Starts off: it \(reason)" }
    if KnownApps.table[a.id] == nil { return "Starts off: not an app File Commander knows" }
    if !KnownApps.trusted(a.url) { return "Starts off: not in an Applications or system folder" }
    return nil
  }

  // MARK: File types

  private func typeRow(_ ext: String) -> some View {
    FileTypeRow(label: { Text(".\(ext)").font(.body.monospaced()) }, picker: {
      Picker("Opens in", selection: Binding(
        get: { app.preferences.open.types[ext] ?? OpenPreferences.editor },
        set: { choice in
          if let other = candidates[ext]?.first(where: { $0.id == choice }) { choose(ext, other) } else { app.preferences.open.types[ext] = choice }
        })) { choices(for: ext) }
    }, trailing: {
      Button { app.preferences.open.types[ext] = nil } label: { Image(systemName: "minus.circle") }
        .buttonStyle(.borderless)
        .help("Use the default app again")
    })
  }

  @ViewBuilder private func choices(for ext: String) -> some View {
    Text("File Commander's editor").tag(OpenPreferences.editor)
    let apps = candidates[ext] ?? []
    if !apps.isEmpty { Divider() }
    if let chosen = app.preferences.open.types[ext], chosen != OpenPreferences.editor, !apps.contains(where: { $0.id == chosen }) {
      Text(chosenApps[chosen]?.name ?? chosen).tag(chosen)
    }
    ForEach(apps) { Text($0.name).tag($0.id) }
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
    if let other = candidates[ext]?.first(where: { $0.id == newChoice }) { choose(ext, other) } else { app.preferences.open.types[ext] = newChoice }
    newType = ""
    newChoice = OpenPreferences.editor
  }

  // MARK: Loading

  private func reload() {
    defaults = DefaultAppsSurvey.defaults(DefaultAppsSurvey.allTypes(app.preferences.open))
    for id in Set(app.preferences.open.types.values) where id != OpenPreferences.editor && chosenApps[id] == nil {
      if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { chosenApps[id] = AppRef(url: url) }
    }
  }

  private func load(_ ext: String) {
    guard !ext.isEmpty, candidates[ext] == nil else { return }
    candidates[ext] = DefaultAppsSurvey.candidates(for: ext)
  }

  /// Every listed type's apps, off the main thread: some hundred LaunchServices lookups.
  private func loadCandidates() async {
    let types = DefaultAppsSurvey.allTypes(app.preferences.open)
    let found = await Task.detached(priority: .userInitiated) {
      Dictionary(uniqueKeysWithValues: types.map { ($0, DefaultAppsSurvey.candidates(for: $0)) })
    }.value
    candidates.merge(found) { mine, _ in mine }
  }
}

/// A row of Settings › Apps' File types: the type on the left, then the choice and a button in
/// columns of fixed width on the right, so every row lines up and nothing wraps.
struct FileTypeRow<Label: View, Choice: View, Trailing: View>: View {
  static var pickerWidth: CGFloat { 300 }
  static var trailingWidth: CGFloat { 56 }
  @ViewBuilder var label: Label
  @ViewBuilder var picker: Choice
  @ViewBuilder var trailing: Trailing

  var body: some View {
    HStack(spacing: 10) {
      label
      Spacer(minLength: 12)
      picker.labelsHidden().frame(width: Self.pickerWidth)
      trailing.frame(width: Self.trailingWidth, alignment: .trailing)
    }
  }
}

/// A file type's switch: filled when Enter opens the type, outlined when it asks first. It looks
/// the same whether or not the window is active.
struct TypeChipStyle: ToggleStyle {
  private static let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

  func makeBody(configuration: Configuration) -> some View {
    Button { configuration.isOn.toggle() } label: {
      configuration.label
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(configuration.isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        .background(Self.shape.fill(configuration.isOn ? Color.accentColor : Color.clear))
        .overlay(Self.shape.strokeBorder(configuration.isOn ? Color.clear : Color.secondary.opacity(0.45), lineWidth: 1))
        .contentShape(Self.shape)
    }
    .buttonStyle(.plain)
    .accessibilityValue(configuration.isOn ? "on" : "off")
  }
}

/// Places its views in rows, each at its own size, wrapping to the next row when one is full.
struct FlowLayout: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(subviews, width: proposal.width ?? .infinity)
    let width = rows.flatMap { $0 }.map { $0.frame.maxX }.max() ?? 0
    return CGSize(width: proposal.width ?? width, height: rows.last.flatMap { $0.map(\.frame.maxY).max() } ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for item in arrange(subviews, width: bounds.width).flatMap({ $0 }) {
      subviews[item.index].place(at: CGPoint(x: bounds.minX + item.frame.minX, y: bounds.minY + item.frame.minY),
                                 proposal: ProposedViewSize(item.frame.size))
    }
  }

  private func arrange(_ subviews: Subviews, width: CGFloat) -> [[(index: Int, frame: CGRect)]] {
    var rows: [[(index: Int, frame: CGRect)]] = [[]]
    var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
    for (index, view) in subviews.enumerated() {
      let size = view.sizeThatFits(.unspecified)
      if x > 0, x + size.width > width {
        rows.append([])
        x = 0
        y += height + spacing
        height = 0
      }
      rows[rows.count - 1].append((index, CGRect(origin: CGPoint(x: x, y: y), size: size)))
      x += size.width + spacing
      height = max(height, size.height)
    }
    return rows
  }
}
