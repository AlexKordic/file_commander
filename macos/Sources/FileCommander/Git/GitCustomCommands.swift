import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// A user's own git command (spec 17.6), from git_commands.json in the profile.
struct GitCustomCommand: Codable, Identifiable, Hashable {
  var id: String
  var title: String
  var `where`: [String] = ["palette"]
  var run: [String]
  var confirm: Bool? = false
}

/// What the selection offers to placeholders.
struct GitCommandContext {
  var commit = "", ref = "", remote = "", tag = "", stash = "", path = "", line = "", submodule = "", worktree = ""
}

extension GitController {
  /// What the History selection and the page cursor give placeholders (commit, path).
  var selectionContext: GitCommandContext {
    var c = GitCommandContext()
    c.commit = selectedOIDs.first ?? ""
    if let file = cursorFile { c.path = file.path }
    return c
  }

  /// Menu items for the custom commands offered at a place.
  func customMenuItems(_ place: String, _ c: GitCommandContext) -> [NSMenuItem] {
    customCommands(where: place, c).map { command in ClosureMenuItem(title: command.title) { [weak self] in self?.runCustom(command, c) } }
  }

  static let placeholderNames = ["repo", "git_dir", "head", "branch", "commit", "short", "ref", "remote", "tag", "stash", "path", "line", "message",
                                 "submodule", "worktree"]

  var customCommandsFile: URL { URL(fileURLWithPath: engine.profileDirectory).appendingPathComponent("git_commands.json") }

  var customCommands: [GitCustomCommand] {
    _ = tick
    guard let data = try? Data(contentsOf: customCommandsFile) else { return [] }
    return (try? JSONDecoder().decode([GitCustomCommand].self, from: data)) ?? []
  }

  func saveCustomCommands(_ commands: [GitCustomCommand]) -> String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
      try encoder.encode(commands).write(to: customCommandsFile, options: .atomic)
      tick &+= 1
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  /// The value of a selection placeholder, or nil when the selection can't fill it.
  private func value(_ name: String, _ c: GitCommandContext) -> String? {
    func nonEmpty(_ s: String) -> String? { s.isEmpty ? nil : s }
    switch name {
    case "repo": return nonEmpty(repo.path)
    case "git_dir": return nonEmpty(repo.gitDirectory)
    case "head": return nonEmpty(repo.headOID)
    case "branch": return nonEmpty(repo.branch)
    case "commit": return nonEmpty(c.commit)
    case "short": return c.commit.isEmpty ? nil : String(c.commit.prefix(7))
    case "ref": return nonEmpty(c.ref)
    case "remote": return nonEmpty(c.remote)
    case "tag": return nonEmpty(c.tag)
    case "stash": return nonEmpty(c.stash)
    case "path": return nonEmpty(c.path)
    case "line": return nonEmpty(c.line)
    case "message": return cleanMessage
    case "submodule": return nonEmpty(c.submodule)
    case "worktree": return nonEmpty(c.worktree)
    default: return nil
    }
  }

  /// The placeholders in an argument: {name}, {pick:kind}, {ask:Label}.
  static func placeholders(_ argument: String) -> [String] {
    var out: [String] = []
    var rest = Substring(argument)
    while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
      out.append(String(rest[rest.index(after: open)..<close]))
      rest = rest[rest.index(after: close)...]
    }
    return out
  }

  /// Offered only where every selection placeholder can be filled (spec 17.6).
  func customCommands(where place: String, _ c: GitCommandContext) -> [GitCustomCommand] {
    customCommands.filter { command in
      command.where.contains(place) && command.run.allSatisfy { argument in
        GitController.placeholders(argument).allSatisfy { $0.hasPrefix("pick:") || $0.hasPrefix("ask:") || value($0, c) != nil }
      }
    }
  }

  /// Fills the placeholders, asks the questions, confirms when asked to, and runs it like a built-in command.
  func runCustom(_ command: GitCustomCommand, _ c: GitCommandContext = GitCommandContext()) {
    var answers: [String: String] = [:]
    var args: [String] = []
    for argument in command.run {
      var filled = argument
      for name in GitController.placeholders(argument) {
        let text: String
        if let known = answers[name] {
          text = known
        } else if name.hasPrefix("pick:") {
          guard let picked = pick(String(name.dropFirst(5)), title: command.title) else { return }
          text = picked
        } else if name.hasPrefix("ask:") {
          guard let asked = ask(String(name.dropFirst(4)), title: command.title) else { return }
          text = asked
        } else if let v = value(name, c) {
          text = v
        } else {
          app?.flash("\(command.title) needs {\(name)}, which the selection doesn't give")
          return
        }
        answers[name] = text
        filled = filled.replacingOccurrences(of: "{\(name)}", with: text)
      }
      args.append(filled)
    }
    // An editor or a terminal can't be offered here (spec 17.6).
    if (args.first == "rebase" && (args.contains("-i") || args.contains("--interactive"))) || (args.first == "add" && (args.contains("-p") || args.contains("--patch"))) {
      app?.flash("\(command.title) needs an editor or a terminal, which the Git view doesn't have")
      return
    }
    if command.confirm == true {
      let alert = NSAlert()
      alert.messageText = command.title
      alert.informativeText = "git " + args.map(GitCommandPreview.quote).joined(separator: " ")
      alert.addButton(withTitle: "Run")
      alert.addButton(withTitle: "Cancel")
      guard alert.runModal() == .alertFirstButtonReturn else { return }
    }
    // Everything is read again afterwards (refresh 0).
    run(command.title, [GitStep(args, prompt: true)])
  }

  /// {pick:kind}: a list of the matching names.
  private func pick(_ kind: String, title: String) -> String? {
    var options: [String]
    switch kind {
    case "branch": options = refs.filter { $0.kind == .branch || $0.kind == .remote }.map(\.name)
    case "local_branch": options = refs.filter { $0.kind == .branch }.map(\.name)
    case "remote_branch": options = refs.filter { $0.kind == .remote }.map(\.name)
    case "tag": options = refs.filter { $0.kind == .tag }.map(\.name)
    case "ref": options = refs.map(\.name)
    case "remote": options = remoteNames
    case "stash": options = stashes.map(\.name)
    case "commit": options = engine.gitHistoryRows(activeTab, from: 0, count: 100).map { "\($0.oid.prefix(9)) \($0.subject)" }
    default: app?.flash("{pick:\(kind)} isn't a kind of choice"); return nil
    }
    guard !options.isEmpty else { app?.flash("Nothing to choose for {pick:\(kind)}"); return nil }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = "Choose the \(kind.replacingOccurrences(of: "_", with: " "))"
    let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
    popup.addItems(withTitles: options)
    alert.accessoryView = popup
    alert.addButton(withTitle: "Continue")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn, let chosen = popup.titleOfSelectedItem else { return nil }
    return kind == "commit" ? String(chosen.split(separator: " ").first ?? "") : chosen
  }

  /// {ask:Label}: free text.
  private func ask(_ label: String, title: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = label
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
    alert.accessoryView = field
    alert.addButton(withTitle: "Continue")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    return field.stringValue
  }
}

/// Repository › Custom Commands…: a form over git_commands.json.
struct GitCustomCommandsSheet: View {
  @Environment(AppController.self) private var app
  @State private var commands: [GitCustomCommand] = []
  @State private var selection: String?
  @State private var error = ""
  @State private var loaded = false

  static let places = ["palette", "branch", "remote_branch", "remote", "tag", "stash", "commit", "file", "changes", "submodule", "worktree"]

  var body: some View {
    SheetFrame(title: "Custom Commands", subtitle: "Git commands of your own, run without a shell. Placeholders: {commit}, {branch}, {path}, {pick:branch}, {ask:Label}…", width: 720) {
      HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading) {
          List(selection: $selection) {
            ForEach(commands) { c in Text(c.title.isEmpty ? c.id : c.title).tag(c.id) }
          }
          .frame(width: 200, height: 260)
          HStack {
            Button { add() } label: { Image(systemName: "plus") }
            Button { remove() } label: { Image(systemName: "minus") }.disabled(selection == nil)
          }
          .controlSize(.small)
        }
        if let index = commands.firstIndex(where: { $0.id == selection }) {
          editor($commands[index])
        } else {
          Text("Add a command with +").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout) }
    } buttons: {
      Button("Cancel") { app.sheet = nil }.keyboardShortcut(.cancelAction)
      Button("Save") {
        if let problem = validate() { error = problem; return }
        if let failure = app.git.saveCustomCommands(commands) { error = failure; return }
        app.sheet = nil
      }
      .keyboardShortcut(.defaultAction)
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      commands = app.git.customCommands
      selection = commands.first?.id
    }
  }

  private func editor(_ command: Binding<GitCustomCommand>) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Title", text: command.title).textFieldStyle(.roundedBorder)
      TextField("Id", text: command.id).textFieldStyle(.roundedBorder)
      Text("Arguments after git, one per line").font(.caption).foregroundStyle(.secondary)
      TextEditor(text: Binding(get: { command.wrappedValue.run.joined(separator: "\n") },
                               set: { command.wrappedValue.run = $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }))
        .font(.body.monospaced()).frame(height: 90)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))
      Text("Where it is offered").font(.caption).foregroundStyle(.secondary)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], alignment: .leading) {
        ForEach(GitCustomCommandsSheet.places, id: \.self) { place in
          Toggle(place.replacingOccurrences(of: "_", with: " "), isOn: Binding(
            get: { command.wrappedValue.where.contains(place) },
            set: { on in
              if on { command.wrappedValue.where.append(place) } else { command.wrappedValue.where.removeAll { $0 == place } }
            }))
          .toggleStyle(.checkbox)
        }
      }
      Toggle("Show the command and ask before running it", isOn: Binding(get: { command.wrappedValue.confirm == true }, set: { command.wrappedValue.confirm = $0 }))
        .toggleStyle(.checkbox)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func add() {
    var n = commands.count + 1
    while commands.contains(where: { $0.id == "command\(n)" }) { n += 1 }
    commands.append(GitCustomCommand(id: "command\(n)", title: "New Command", run: ["status"]))
    selection = commands.last?.id
  }

  private func remove() {
    commands.removeAll { $0.id == selection }
    selection = commands.first?.id
  }

  private func validate() -> String? {
    var ids = Set<String>()
    for c in commands {
      if c.id.isEmpty || c.title.isEmpty { return "Every command needs an id and a title" }
      if !ids.insert(c.id).inserted { return "Two commands share the id \(c.id)" }
      let args = c.run.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      if args.isEmpty { return "\(c.title) has no arguments" }
      for name in c.run.flatMap(GitController.placeholders) where !name.hasPrefix("pick:") && !name.hasPrefix("ask:") {
        if !GitController.placeholderNames.contains(name) { return "\(c.title): {\(name)} isn't a placeholder" }
      }
    }
    return nil
  }
}
