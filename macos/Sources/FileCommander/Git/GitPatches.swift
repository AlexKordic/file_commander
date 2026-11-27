import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// Patches (spec 16.4): made from commits, a file of a commit, or the changes; applied from a file or the clipboard.
extension GitController {
  /// What a patch is made from.
  enum PatchSource {
    case commits([String])           // In mail format, so that authorship survives.
    case commitFile(String, String)  // One file of a commit.
    case staged, unstaged
    case files([String])             // Changed files against HEAD.
  }

  /// The commits oldest first.
  private func oldestFirst(_ oids: [String]) -> [String] {
    oids.sorted { (engine.gitHistoryIndex(activeTab, oid: $0) ?? 0) > (engine.gitHistoryIndex(activeTab, oid: $1) ?? 0) }
  }

  /// The git commands whose output, put together, is the patch.
  private func patchCommands(_ source: PatchSource) -> [[String]] {
    switch source {
    case .commits(let oids): return oldestFirst(oids).map { ["format-patch", "-1", "--stdout", "--binary", $0] }
    case .commitFile(let oid, let path): return [["format-patch", "-1", "--stdout", "--binary", oid, "--", path]]
    case .staged: return [["diff", "--cached", "--binary"]]
    case .unstaged: return [["diff", "--binary"]]
    case .files(let paths): return [["diff", "--binary", "HEAD", "--"] + paths]
    }
  }

  /// Reads the patch in the background and hands it over when every part has arrived.
  func withPatch(_ source: PatchSource, then: @escaping (String) -> Void, attempt: Int = 0) {
    let parts = patchCommands(source).map { engine.gitRead(activeTab, key: engine.gitRequestReadLive(activeTab, args: $0)) }
    if parts.allSatisfy(\.loaded) {
      if let failed = parts.first(where: { !$0.ok }) { app?.flash("Can't make the patch: " + failed.err.split(separator: "\n").first.map(String.init).orEmpty); return }
      then(parts.map(\.out).joined())
      return
    }
    guard attempt < 200 else { app?.flash("The patch takes too long to make"); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.withPatch(source, then: then, attempt: attempt + 1) }
  }

  func copyPatch(_ source: PatchSource) {
    withPatch(source) { [weak self] text in
      guard !text.isEmpty else { self?.app?.flash("Nothing to put in a patch"); return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      self?.app?.flash("The patch is on the clipboard")
    }
  }

  /// Create Patch…: a save sheet starting in the focused pane's folder.
  func createPatch(_ source: PatchSource) {
    var name = "changes.patch"
    if case .commits(let oids) = source, let first = oldestFirst(oids).first {
      let subject = commit(first)?.subject ?? String(first.prefix(7))
      name = (oids.count == 1 ? subject : "\(oids.count) commits from \(subject)")
        .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").prefix(60) + ".patch"
      if oids.count > 1 {
        let alert = NSAlert()
        alert.messageText = "Create patches for \(oids.count) commits"
        alert.addButton(withTitle: "One File for the Series")
        alert.addButton(withTitle: "One File per Commit")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: break
        case .alertSecondButtonReturn: createPatchFiles(oldestFirst(oids)); return
        default: return
        }
      }
    }
    if case .commitFile(_, let path) = source { name = (path as NSString).lastPathComponent + ".patch" }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name
    if engine.focusedPane.kind == .local { panel.directoryURL = URL(fileURLWithPath: engine.focusedPane.path) }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    withPatch(source) { [weak self] text in
      do {
        try text.write(to: url, atomically: true, encoding: .utf8)
        self?.app?.flash("Saved \(url.lastPathComponent)")
      } catch {
        self?.app?.flash("Can't write \(url.path)")
      }
    }
  }

  /// One file per commit, numbered, into a folder: git format-patch -o.
  private func createPatchFiles(_ oids: [String]) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = "Save Here"
    if engine.focusedPane.kind == .local { panel.directoryURL = URL(fileURLWithPath: engine.focusedPane.path) }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let steps = oids.enumerated().map { index, oid in
      GitStep(["format-patch", "--binary", "-o", url.path, "--start-number", String(index + 1), "-1", oid])
    }
    run("Create Patches", steps, refresh: 1)
  }
}

private extension Optional where Wrapped == String {
  var orEmpty: String { self ?? "" }
}

/// Apply Patch… (spec 16.4): what the patch touches and whether it applies, checked without changing anything.
struct GitApplyPatchSheet: View {
  var file: String?
  @Environment(AppController.self) private var app
  @State private var source = ""      // A file's path; empty for the clipboard.
  @State private var temp = ""        // The clipboard's text, written to a temporary file.
  @State private var how = 1          // 0 as commits, 1 to the working tree, 2 apply and stage
  @State private var threeWay = true
  @State private var loaded = false

  var body: some View {
    let git = app.git
    let path = source.isEmpty ? temp : source
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    let mail = text.hasPrefix("From ") && text.contains("\nSubject: ")
    let stat = path.isEmpty ? nil : git.livePreview(["apply", "--stat", "--", path])
    let check = path.isEmpty ? nil : git.livePreview(["apply", "--check"] + (how == 2 ? ["--index"] : []) + ["--", path])
    let steps = applySteps(path: path, mail: mail)
    return SheetFrame(title: "Apply Patch", width: 600) {
      HStack {
        Text(source.isEmpty ? "From the clipboard" : (source as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
        Spacer()
        Button("Choose File…") {
          let panel = NSOpenPanel()
          panel.allowedContentTypes = []
          if panel.runModal() == .OK, let url = panel.url { source = url.path }
        }
        Button("Use the Clipboard") { useClipboard() }
      }
      if path.isEmpty {
        Text("No patch: choose a file or copy one to the clipboard.").foregroundStyle(.secondary)
      } else {
        ScrollView {
          Text(stat?.out ?? "Reading…").font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        .frame(maxHeight: 140)
        if let check {
          Label(check.ok ? "It applies cleanly" : "It doesn't apply cleanly" + (threeWay ? "; a three-way merge will be tried" : ""),
                systemImage: check.ok ? "checkmark.circle" : "exclamationmark.triangle")
            .foregroundStyle(check.ok ? .green : .orange)
        }
        Picker("", selection: $how) {
          if mail { Text("Apply as commits").tag(0) }
          Text("Apply to the working tree").tag(1)
          Text("Apply and stage").tag(2)
        }
        .pickerStyle(.radioGroup).labelsHidden()
        Toggle("Use a three-way merge if it doesn't apply", isOn: $threeWay)
        GitCommandPreview(steps: steps)
      }
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Apply") { apply(steps) }
        .keyboardShortcut(.defaultAction)
        .disabled(path.isEmpty)
        .explainerAnchor("git.sheet.ok") { apply(steps) }
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      if let file { source = file } else { useClipboard() }
      let mailText = ((try? String(contentsOfFile: file ?? temp, encoding: .utf8)) ?? "")
      if mailText.hasPrefix("From ") && mailText.contains("\nSubject: ") { how = 0 }
    }
  }

  private func useClipboard() {
    guard let text = NSPasteboard.general.string(forType: .string), text.contains("diff --git") || text.contains("\n+++ ") else { return }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("File Commander clipboard \(UUID().uuidString.prefix(8)).patch")
    if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil {
      temp = url.path
      source = ""
    }
  }

  private func applySteps(path: String, mail: Bool) -> [GitStep] {
    guard !path.isEmpty else { return [] }
    if how == 0 && mail { return [GitStep(["am"] + (threeWay ? ["--3way"] : []) + ["--", path], prompt: true)] }
    if how == 2 { return [GitStep(["apply", "--index"] + (threeWay ? ["--3way"] : []) + ["--", path])] }
    // To the working tree: a three-way merge goes through the index; what it staged is unstaged again.
    var steps = [GitStep(["apply"] + (threeWay ? ["--3way"] : []) + ["--", path])]
    if threeWay {
      let files = app.git.livePreview(["apply", "--numstat", "--", path])?.out.split(separator: "\n").compactMap { line -> String? in
        let parts = line.split(separator: "\t")
        return parts.count == 3 ? String(parts[2]) : nil
      } ?? []
      if !files.isEmpty { steps.append(GitStep(["restore", "--staged", "--"] + files, allowFailure: true)) }
    }
    return steps
  }

  private func apply(_ steps: [GitStep]) {
    guard !steps.isEmpty else { return }
    app.sheet = nil
    app.git.run(how == 0 ? "Apply Patch as Commits" : "Apply Patch", steps)
  }
}
