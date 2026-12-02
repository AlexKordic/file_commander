import AppKit
import ExplainerKit
import SwiftUI

/// The question before Enter opens files in apps that are off in Settings › Apps, or many files at once.
struct OpenFilesSheet: View {
  let plan: OpenPlan
  @Environment(AppController.self) private var app
  @State private var allow: Set<String> = []

  private var runners: [AppFiles] { plan.asks.filter { KnownApps.runsFiles($0.app.id) } }
  private var everything: [AppFiles] { plan.groups + plan.asks }

  var body: some View {
    SheetFrame(title: title, subtitle: subtitle) {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(plan.groups) { row($0, note: nil) }
        ForEach(plan.asks) { group in
          let runs = KnownApps.runsFiles(group.app.id)
          VStack(alignment: .leading, spacing: 4) {
            row(group, note: runs ? "Runs the file" : "Off in Settings › Apps")
            if !runs {
              Toggle("Always open \(typeNames(group)) in \(group.app.name)", isOn: Binding(
                get: { allow.contains(group.app.id) },
                set: { on in if on { allow.insert(group.app.id) } else { allow.remove(group.app.id) } }))
                .padding(.leading, 34)
                .explainerAnchor("sheet.open-files.allow[app=\(group.app.name)]")
            }
          }
        }
        if !plan.toEditor.isEmpty {
          Label("In the editor: \(names(plan.toEditor))", systemImage: "chevron.left.forwardslash.chevron.right").foregroundStyle(.secondary)
        }
        if !plan.noApp.isEmpty {
          Label("No app opens \(names(plan.noApp)); F4 opens it in the editor", systemImage: "questionmark.square.dashed").foregroundStyle(.secondary)
        }
      }
      .explainerAnchor("sheet.open-files.apps")
    } buttons: {
      Button("Cancel", action: cancel)
        .keyboardShortcut(.cancelAction)
        .explainerAnchor("sheet.open-files.cancel", action: cancel)
      // Return doesn't run files: that takes a click.
      if runners.isEmpty {
        Button("Open", action: open).keyboardShortcut(.defaultAction).explainerAnchor("sheet.open-files.open", action: open)
      } else {
        Button(runners.count == everything.count ? "Run" : "Open and Run", action: open).explainerAnchor("sheet.open-files.open", action: open)
      }
    }
  }

  private var title: String {
    let count = plan.appFileCount
    let runOnly = !runners.isEmpty && runners.count == everything.count
    if count == 1, let only = everything.first, let file = only.files.first {
      return "\(runOnly ? "Run" : "Open") “\(file.lastPathComponent)” in \(only.app.name)?"
    }
    let apps = everything.count == 1 ? everything[0].app.name : "\(everything.count) apps"
    return "\(runOnly ? "Run" : "Open") \(count) files in \(apps)?"
  }

  private var subtitle: String {
    plan.asks.isEmpty ? "Enter asks before opening more than \(OpenPlan.countLimit) files." : ""
  }

  private func row(_ group: AppFiles, note: String?) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: group.app.url.path)).resizable().frame(width: 24, height: 24)
      VStack(alignment: .leading, spacing: 2) {
        Text(group.app.name).fontWeight(.medium)
        Text(names(group.files)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
      }
      Spacer()
      if let note { Text(note).font(.callout).foregroundStyle(.orange) }
    }
  }

  /// The group's file types, as the switches in Settings › Apps name them.
  private func types(_ group: AppFiles) -> [String] {
    var seen = Set<String>()
    return group.files.map { $0.pathExtension.lowercased() }.filter { seen.insert($0).inserted }
  }

  private func typeNames(_ group: AppFiles) -> String {
    let names = types(group).map { $0.isEmpty ? "files without an extension" : ".\($0)" }
    return names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names.last! : names.joined()
  }

  private func names(_ files: [URL]) -> String {
    let names = files.map(\.lastPathComponent)
    return names.count > 5 ? names.prefix(4).joined(separator: ", ") + " and \(names.count - 4) more" : names.joined(separator: ", ")
  }

  private func cancel() {
    app.sheet = nil
    app.focusPane(plan.side)
  }

  private func open() {
    for group in plan.asks where allow.contains(group.app.id) {
      for ext in types(group) { app.preferences.open.set(group.app, ext, on: true) }
    }
    app.sheet = nil
    app.focusPane(plan.side)
    app.carryOut(plan, asked: true)
  }
}
