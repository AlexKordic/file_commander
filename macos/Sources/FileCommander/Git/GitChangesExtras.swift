import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// The rarer ways of the Changes page: staging by pattern, Commit with Options…, Edit Staged Version (spec 7).
extension GitController {
  /// Stage by Pattern…, Unstage by Pattern…: a glob over the paths (`*` in a folder, `**` across folders).
  func stageByPattern(unstage: Bool) {
    let alert = NSAlert()
    alert.messageText = unstage ? "Unstage by Pattern" : "Stage by Pattern"
    alert.informativeText = "Files whose path matches, such as *.swift, docs/**, or **/Test*"
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    alert.accessoryView = field
    alert.addButton(withTitle: unstage ? "Unstage" : "Stage")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let pattern = field.stringValue.trimmingCharacters(in: .whitespaces)
    guard !pattern.isEmpty else { return }
    let candidates = changes.filter { unstage ? $0.group == .staged : ($0.group == .workingDirectory || $0.group == .untracked) }
    let matched = candidates.filter { GitController.glob(pattern, $0.path) }
    guard !matched.isEmpty else { app?.flash("No file matches \(pattern)"); return }
    if unstage { self.unstage(matched) } else { stage(matched) }
  }

  /// `*` stays inside a folder, `**` crosses folders, `?` is one character; a pattern without "/" matches the file name.
  static func glob(_ pattern: String, _ path: String) -> Bool {
    let target = pattern.contains("/") ? path : (path as NSString).lastPathComponent
    var regex = "^"
    var i = pattern.startIndex
    while i < pattern.endIndex {
      let c = pattern[i]
      if c == "*" {
        let next = pattern.index(after: i)
        if next < pattern.endIndex && pattern[next] == "*" {
          regex += ".*"
          i = pattern.index(after: next)
          if i < pattern.endIndex && pattern[i] == "/" { i = pattern.index(after: i); regex += "(?:.*/)?" ; regex = regex.replacingOccurrences(of: ".*(?:.*/)?", with: "(?:.*/)?") }
          continue
        }
        regex += "[^/]*"
      } else if c == "?" {
        regex += "[^/]"
      } else {
        regex += NSRegularExpression.escapedPattern(for: String(c))
      }
      i = pattern.index(after: i)
    }
    regex += "$"
    return target.range(of: regex, options: .regularExpression) != nil
  }

  func commitWith(_ options: GitCommitOptions, push: Bool) {
    var o = options
    if o.message.isEmpty && o.amend { o.message = engine.gitHeadMessage(activeTab) }
    guard !o.message.isEmpty || o.allowEmpty else { app?.flash("Write a message"); return }
    let id = engine.gitCommitChanges(activeTab, o)
    guard id != 0 else { return }
    followUps[id] = { [weak self] result in
      guard let self, result.ok else { return }
      self.message = ""
      if push { self.app?.run("git_push") }
    }
    track(id, o.amend ? "Amending…" : "Committing…")
  }

  // MARK: Edit Staged Version (spec 7.4)

  func editStaged(_ path: String) {
    stagedEditPath = path
    detailTab = .staged
  }

  func saveStaged(_ path: String, text: String) {
    track(engine.gitWriteStaged(activeTab, path: path, text: text), "Staging the edited text…")
  }
}

/// Commit with Options… (spec 7.6): signing, sign-off, another author or date, an empty commit, all tracked changes, push.
struct GitCommitOptionsSheet: View {
  @Environment(AppController.self) private var app
  @State private var options = GitCommitOptions()
  @State private var push = false
  @State private var loaded = false

  var body: some View {
    let git = app.git
    var args = ["commit", "-F", "-"]
    let _ = {
      if options.amend { args.append("--amend") }
      if options.noVerify { args.append("--no-verify") }
      if options.signoff { args.append("--signoff") }
      if options.allowEmpty { args.append("--allow-empty") }
      if options.all { args.append("--all") }
      if options.sign == 1 { args.append("-S") }
      if options.sign == 2 { args.append("--no-gpg-sign") }
      if !options.author.isEmpty { args.append("--author=" + options.author) }
      if !options.date.isEmpty { args.append("--date=" + options.date) }
    }()
    let steps = [GitStep(args)] + (push ? [GitStep(["push"], prompt: true)] : [])
    return SheetFrame(title: "Commit with Options", width: 560) {
      TextEditor(text: $options.message).font(app.theme.font("git.composer.text")).frame(height: 90)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
      Picker("Signature", selection: $options.sign) {
        Text("As configured").tag(0)
        Text("Sign this commit").tag(1)
        Text("Don't sign it").tag(2)
      }
      Toggle("Amend the last commit", isOn: $options.amend)
      Toggle("Add a Signed-off-by line", isOn: $options.signoff)
      Toggle("Allow an empty commit", isOn: $options.allowEmpty)
      Toggle("Stage all tracked changes first", isOn: $options.all)
      Toggle("Skip the hooks", isOn: $options.noVerify)
      TextField("Another author (Name <email>)", text: $options.author).textFieldStyle(.roundedBorder)
      TextField("Another date (2026-11-24 10:00)", text: $options.date).textFieldStyle(.roundedBorder)
      Toggle("Push afterwards", isOn: $push)
      GitCommandPreview(steps: steps)
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button(options.amend ? "Amend" : "Commit") {
        app.sheet = nil
        git.commitWith(options, push: push)
      }
      .keyboardShortcut(.defaultAction)
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      options.message = git.cleanMessage
    }
  }
}

/// Edit Staged Version: the staged text, editable, saved straight to the index (spec 7.4).
struct GitStagedEditor: View {
  let path: String
  @Environment(AppController.self) private var app
  @State private var text = ""
  @State private var original = ""
  @State private var loaded = false

  var body: some View {
    let git = app.git
    let read = git.livePreview(["show", ":" + path])
    VStack(spacing: 0) {
      HStack {
        Text(path).font(.headline).lineLimit(1).truncationMode(.head)
        Text("staged").font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1)
          .background(Color.orange.opacity(0.2), in: Capsule())
        Text("The working tree's file stays as it is").font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("Close") { close() }
        Button("Save to the Index") {
          git.saveStaged(path, text: text)
          original = text
        }
        .keyboardShortcut("s", modifiers: .command)
        .buttonStyle(.borderedProminent)
        .disabled(text == original)
      }
      .padding(10)
      Divider()
      if read == nil && !loaded {
        ProgressView("Reading the staged version…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        TextEditor(text: $text).font(app.theme.font("git.diff.text"))
      }
    }
    .onAppear { load(read) }
    .onChange(of: read?.out) { load(read) }
    .explainerAnchor("git.staged_editor")
  }

  private func load(_ read: GitRead?) {
    guard !loaded, let read else { return }
    loaded = true
    text = read.out
    original = read.out
  }

  private func close() {
    if text != original {
      let alert = NSAlert()
      alert.messageText = "Close without saving the staged text?"
      alert.addButton(withTitle: "Keep Editing")
      alert.addButton(withTitle: "Close")
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    app.git.stagedEditPath = nil
    app.git.detailTab = .selection
  }
}
