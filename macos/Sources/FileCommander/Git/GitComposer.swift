import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// The commit message box, then the author and the Commit button (spec 7.5, 7.6).
struct GitComposer: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let identity = git.identity
    VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .topTrailing) {
        GitMessageEditor(text: Binding(get: { git.message }, set: { git.message = $0 }), theme: app.theme,
                         rulers: app.preferences.git.messageRulers, spellcheck: app.preferences.git.messageSpellcheck,
                         commentChar: identity.commentChar, focusRequest: git.messageFocusRequest)
          .frame(minHeight: 84, idealHeight: git.messageHeight, maxHeight: 220)
          .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
          .explainerAnchor("git.composer.message")
        Menu {
          let earlier = git.earlierMessages
          if earlier.isEmpty { Text("No earlier messages") }
          ForEach(earlier, id: \.self) { message in
            Button(String(message.split(separator: "\n").first ?? "")) { git.message = message }
          }
        } label: {
          Image(systemName: "clock.arrow.circlepath")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(6)
        .help("Earlier messages")
      }
      HStack(spacing: 8) {
        if identity.name.isEmpty && identity.email.isEmpty {
          Button("Set Author…") { git.setAuthorShown = true }.buttonStyle(.link)
        } else {
          GitInitials(name: identity.name)
          Text("\(identity.name) <\(identity.email)>").foregroundStyle(.secondary).lineLimit(1)
            .help(identity.origin.isEmpty ? "From git's configuration" : "From \(identity.origin)")
          if identity.signs { Image(systemName: "signature").foregroundStyle(.secondary).help("The commit will be signed") }
        }
        Spacer()
        GitCommitButton()
      }
      .explainerAnchor("git.composer.author")
    }
    .padding(12)
    .background(Color(nsColor: .windowBackgroundColor).opacity(0.5))
    .overlay(alignment: .bottom) { Divider() }
    .sheet(isPresented: Binding(get: { git.setAuthorShown }, set: { git.setAuthorShown = $0 })) { GitAuthorSheet() }
    .explainerAnchor("git.composer")
  }
}

/// The Commit button: its main part commits; the arrow offers Amend and the forms without hooks.
struct GitCommitButton: View {
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    let state = git.commitState
    HStack(spacing: 0) {
      Button {
        git.commit(.commit)
      } label: {
        Text(state.title).frame(minWidth: 120)
      }
      .keyboardShortcut(.return, modifiers: .command)
      .disabled(!state.enabled)
      .buttonStyle(.borderedProminent)
      .explainerAnchor("git.commit.button") { git.commit(.commit) }
      Menu {
        Button(state.files == 1 ? "Commit 1 File" : "Commit \(state.files) Files") { git.commit(.commit) }.disabled(!state.enabled)
        Button("Amend") { git.commit(.amend) }.disabled(!git.canAmend)
        Button("Commit Without Hooks") { git.commit(.commitWithoutHooks) }.disabled(!state.enabled)
        Button("Amend Without Hooks") { git.commit(.amendWithoutHooks) }.disabled(!git.canAmend)
      } label: {
        Image(systemName: "chevron.down")
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .padding(.horizontal, 6)
      .explainerAnchor("git.commit.menu")
    }
    .help(state.enabled ? "⌘↩" : state.title)
  }
}

/// The author for this repository or for all (spec 7.6).
struct GitAuthorSheet: View {
  @Environment(AppController.self) private var app
  @State private var name = ""
  @State private var email = ""
  @State private var everywhere = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Author").font(.headline)
      Text("Commits carry this name and email.").foregroundStyle(.secondary)
      TextField("Name", text: $name)
      TextField("Email", text: $email)
      Toggle("For all repositories", isOn: $everywhere)
      HStack {
        Spacer()
        Button("Cancel") { app.git.setAuthorShown = false }.keyboardShortcut(.cancelAction)
        Button("Save") {
          app.git.setAuthor(name: name, email: email, global: everywhere)
          app.git.setAuthorShown = false
        }
        .keyboardShortcut(.defaultAction)
        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || email.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
    .padding(20)
    .frame(width: 380)
    .onAppear {
      name = app.git.identity.name
      email = app.git.identity.email
    }
  }
}

/// The buttons of a group header (spec 7.1).
struct GitGroupButtons: View {
  let group: GitChange.Group
  let count: Int
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    HStack(spacing: 6) {
      switch group {
      case .workingDirectory:
        Button("Discard All…") { git.discard(git.changes.filter { $0.group == .workingDirectory }) }.disabled(count == 0)
        Button("Stage All") { git.stage(git.changes.filter { $0.group == .workingDirectory }) }.disabled(count == 0)
          .explainerAnchor("git.group.stage_all[name=Working Directory]") { git.stage(git.changes.filter { $0.group == .workingDirectory }) }
      case .untracked:
        Button("Delete All…") { git.discard(git.changes.filter { $0.group == .untracked }) }.disabled(count == 0)
        Button("Stage All") { git.stage(git.changes.filter { $0.group == .untracked }) }.disabled(count == 0)
      case .staged:
        Button("Unstage All") { git.unstage(git.changes.filter { $0.group == .staged }) }.disabled(count == 0)
          .explainerAnchor("git.group.unstage_all") { git.unstage(git.changes.filter { $0.group == .staged }) }
      case .conflicts:
        EmptyView()
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
  }
}

/// The buttons of a file row (spec 7.1).
struct GitChangeButtons: View {
  let change: GitChange
  @Environment(AppController.self) private var app

  var body: some View {
    let git = app.git
    HStack(spacing: 6) {
      switch change.group {
      case .workingDirectory:
        Button("Discard") { git.discard([change]) }
        Button("Stage") { git.stage([change]) }
          .explainerAnchor("git.file.stage[path=\(change.path)]") { git.stage([change]) }
      case .untracked:
        Button("Delete") { git.discard([change]) }
        Button("Stage") { git.stage([change]) }
          .explainerAnchor("git.file.stage[path=\(change.path)]") { git.stage([change]) }
      case .staged:
        if !change.binary && change.status != "D" {
          Button("Edit Staged Version") { git.editStaged(change.path) }
            .help("Edit what is staged of this file; the file on disk stays as it is")
        }
        if ["merge", "rebase", "cherry-pick", "revert"].contains(git.repo.operation) {
          Button("Mark as Unresolved") { git.markUnresolved(change) }
            .help("Puts the file back into conflict, with the markers")
        }
        Button("Unstage") { git.unstage([change]) }
          .explainerAnchor("git.file.unstage[path=\(change.path)]") { git.unstage([change]) }
      case .conflicts:
        let sides = git.sideNames
        if !change.conflict.contains("deleted") && !change.binary {
          Button {
            git.openMergeEditor(change.path)
          } label: {
            HStack(spacing: 3) {
              if git.hasMergeWork(change.path) { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
              Text(git.hasMergeWork(change.path) ? "Resume" : "Resolve")
            }
          }
          .explainerAnchor("git.file.resolve[path=\(change.path)]") { git.openMergeEditor(change.path) }
        }
        if change.conflict.contains("deleted") {
          Button("Keep the File") { git.takeSide(change, ours: true) }
          Button("Delete the File") { git.takeSide(change, ours: false) }
        } else {
          Button("Take \(sides.ours)'s Version") { git.takeSide(change, ours: true) }.help("Ours: git checkout --ours")
          Button("Take \(sides.theirs)'s Version") { git.takeSide(change, ours: false) }.help("Theirs: git checkout --theirs")
        }
        Button("Mark as Resolved") { git.markResolved(change) }
        Button("Open in Editor") { git.openInEditor(path: change.path, line: 0) }.help("Resolve in the file, with git's markers")
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
  }
}

/// The message box: a Mac text view with guides at the ruler columns, a tinted subject past the
/// first guide, dimmed comment lines and the system's spelling check (spec 7.5).
struct GitMessageEditor: NSViewRepresentable {
  @Binding var text: String
  let theme: ThemeStore
  let rulers: [Int]
  let spellcheck: Bool
  let commentChar: String
  let focusRequest: Int

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let view = GitMessageTextView()
    view.isRichText = false
    view.allowsUndo = true
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.textContainerInset = NSSize(width: 6, height: 6)
    view.delegate = context.coordinator
    view.isVerticallyResizable = true
    view.autoresizingMask = [.width]
    view.textContainer?.widthTracksTextView = true
    view.setAccessibilityLabel("Commit message")
    scroll.documentView = view
    context.coordinator.view = view
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? GitMessageTextView else { return }
    context.coordinator.text = $text
    let font = theme.nsFont("git.composer.text")
    if view.font != font { view.font = font }
    view.textColor = .textColor
    view.isContinuousSpellCheckingEnabled = spellcheck
    view.rulers = rulers
    view.rulerColor = theme.nsColor("git.composer.ruler")
    view.overLimitColor = theme.nsColor("git.composer.over_limit")
    view.commentChar = commentChar
    if view.string != text {
      view.string = text
      view.restyle()
    }
    if context.coordinator.lastFocus != focusRequest {
      context.coordinator.lastFocus = focusRequest
      DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var text: Binding<String>
    weak var view: GitMessageTextView?
    var lastFocus = 0
    init(text: Binding<String>) { self.text = text }
    func textDidChange(_ notification: Notification) {
      guard let view else { return }
      text.wrappedValue = view.string
      view.restyle()
    }
  }
}

final class GitMessageTextView: NSTextView {
  var rulers: [Int] = [50, 72] { didSet { needsDisplay = true } }
  var rulerColor: NSColor = .separatorColor
  var overLimitColor: NSColor = .systemOrange.withAlphaComponent(0.3)
  var commentChar = "#"

  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    guard let font else { return }
    let width = ("0" as NSString).size(withAttributes: [.font: font]).width
    rulerColor.setFill()
    for column in rulers {
      let x = textContainerInset.width + (textContainer?.lineFragmentPadding ?? 5) + CGFloat(column) * width
      NSRect(x: x, y: rect.minY, width: 1, height: rect.height).fill()
    }
  }

  /// The subject past the first guide is tinted; comment lines are dimmed.
  func restyle() {
    guard let storage = textStorage else { return }
    let whole = NSRange(location: 0, length: storage.length)
    storage.beginEditing()
    storage.removeAttribute(.backgroundColor, range: whole)
    storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: whole)
    let text = storage.string as NSString
    let firstLine = text.lineRange(for: NSRange(location: 0, length: 0))
    let subjectLength = firstLine.length - (text.length > 0 && firstLine.length > 0 && text.character(at: NSMaxRange(firstLine) - 1) == 10 ? 1 : 0)
    if let limit = rulers.first, subjectLength > limit {
      storage.addAttribute(.backgroundColor, value: overLimitColor, range: NSRange(location: limit, length: subjectLength - limit))
    }
    var location = 0
    while location < text.length {
      let line = text.lineRange(for: NSRange(location: location, length: 0))
      if !commentChar.isEmpty, text.substring(with: line).hasPrefix(commentChar) {
        storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: line)
      }
      location = NSMaxRange(line)
    }
    storage.endEditing()
  }

  /// Wrap Paragraph: the paragraph under the cursor, rewrapped at the last guide with real line breaks.
  func wrapParagraph() {
    let limit = rulers.last ?? 72
    let text = string as NSString
    var start = selectedRange().location, end = start
    func blank(_ range: NSRange) -> Bool { text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    while start > 0 {
      let previous = text.lineRange(for: NSRange(location: start - 1, length: 0))
      if blank(previous) { break }
      start = previous.location
    }
    while end < text.length {
      let line = text.lineRange(for: NSRange(location: end, length: 0))
      if blank(line) { break }
      end = NSMaxRange(line)
    }
    let paragraph = NSRange(location: start, length: end - start)
    let words = text.substring(with: paragraph).split(whereSeparator: \.isWhitespace)
    var lines: [String] = [], current = ""
    for word in words {
      if current.isEmpty { current = String(word) } else if current.count + 1 + word.count <= limit { current += " " + word } else {
        lines.append(current)
        current = String(word)
      }
    }
    if !current.isEmpty { lines.append(current) }
    let wrapped = lines.joined(separator: "\n") + (end < text.length || text.hasSuffix("\n") ? "\n" : "")
    if shouldChangeText(in: paragraph, replacementString: wrapped) {
      replaceCharacters(in: paragraph, with: wrapped)
      didChangeText()
    }
  }
}
