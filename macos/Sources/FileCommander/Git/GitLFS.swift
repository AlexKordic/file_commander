import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// Large files with Git LFS (spec 16.3): whether the repository uses it, whether git-lfs is there, the files it
/// stores, and its commands.
extension GitController {
  /// .gitattributes at the top of the working tree names filter=lfs.
  var usesLFS: Bool {
    guard repo.present, !repo.bare else { return false }
    let text = workingFile(".gitattributes").flatMap { $0 }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    return text.contains("filter=lfs")
  }

  /// nil while unknown; false when `git lfs` isn't installed.
  var hasLFSProgram: Bool? { preview(["lfs", "version"]).map(\.ok) }

  /// The files of HEAD stored with LFS.
  var lfsFiles: Set<String> {
    guard usesLFS, hasLFSProgram == true, let read = livePreview(["lfs", "ls-files", "-n"]) else { return [] }
    return Set(read.out.split(separator: "\n").map(String.init))
  }

  /// The patterns .gitattributes tracks, from `git lfs track`.
  var lfsPatterns: [String] {
    guard let read = livePreview(["lfs", "track"]) else { return [] }
    return read.out.split(separator: "\n").compactMap { line in
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty, !trimmed.hasPrefix("Listing") else { return nil }
      // "*.psd (.gitattributes)"
      return trimmed.components(separatedBy: " (").first
    }
  }

  func lfsLock(_ path: String, unlock: Bool, force: Bool = false) {
    if force {
      let alert = NSAlert()
      alert.messageText = "Force unlock \(path)?"
      alert.informativeText = "Someone else holds the lock; their unpushed work on the file may conflict with yours."
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Force Unlock")
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    run(unlock ? "Unlock" : "Lock", [GitStep(["lfs", unlock ? "unlock" : "lock"] + (force ? ["--force"] : []) + ["--", path], prompt: true)])
  }

  func lfsFetch() { run("Fetch LFS Files", [GitStep(["lfs", "pull"], prompt: true)]) }
}

/// Track with LFS… (spec 16.3): the file, its extension, or its folder, and the line .gitattributes gets.
struct GitLFSTrackSheet: View {
  let path: String
  @Environment(AppController.self) private var app
  @State private var choice = 1

  var body: some View {
    let ext = (path as NSString).pathExtension
    let folder = (path as NSString).deletingLastPathComponent
    let patterns = [path, ext.isEmpty ? path : "*." + ext, folder.isEmpty ? "**" : folder + "/**"]
    let pattern = patterns[min(choice, patterns.count - 1)]
    let steps = [GitStep(["lfs", "track", "--", pattern])]
    SheetFrame(title: "Track with LFS") {
      Picker("", selection: $choice) {
        Text("This file: \(path)").tag(0)
        if !ext.isEmpty { Text("Every .\(ext) file").tag(1) }
        Text("Everything in \(folder.isEmpty ? "the repository" : folder)").tag(2)
      }
      .pickerStyle(.radioGroup).labelsHidden()
      Text(".gitattributes gets: \(pattern) filter=lfs diff=lfs merge=lfs -text").font(.caption.monospaced()).foregroundStyle(.secondary)
      Text("Files already committed stay in Git's history; new versions go to LFS.").font(.caption).foregroundStyle(.secondary)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Track") {
        app.sheet = nil
        app.git.run("Track with LFS", steps)
      }
      .keyboardShortcut(.defaultAction)
    }
    .onAppear { if (path as NSString).pathExtension.isEmpty { choice = 0 } }
  }
}

/// LFS Patterns… (spec 16.3): the patterns tracked, each removable; a new one added.
struct GitLFSPatternsSheet: View {
  @Environment(AppController.self) private var app
  @State private var adding = ""

  var body: some View {
    let git = app.git
    let patterns = git.lfsPatterns
    SheetFrame(title: "LFS Patterns", subtitle: "Files matching these are stored with Git LFS") {
      if patterns.isEmpty { Text("No patterns yet").foregroundStyle(.secondary) }
      ForEach(patterns, id: \.self) { p in
        HStack {
          Text(p).font(.body.monospaced())
          Spacer()
          Button("Remove") { git.run("Stop Tracking with LFS", [GitStep(["lfs", "untrack", "--", p])]) }.controlSize(.small)
        }
      }
      HStack {
        TextField("New pattern, such as *.psd", text: $adding).textFieldStyle(.roundedBorder)
        Button("Add") {
          git.run("Track with LFS", [GitStep(["lfs", "track", "--", adding])])
          adding = ""
        }
        .disabled(adding.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    } buttons: {
      Button("Done") { app.sheet = nil }.keyboardShortcut(.defaultAction)
    }
  }
}
