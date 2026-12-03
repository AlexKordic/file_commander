import ExplainerKit
import FCKit
import SwiftUI

/// Settings › Git (doc/dev/git_spec.md, section 21).
struct GitSettings: View {
  @Environment(AppController.self) private var app
  @State private var binary = ""
  @State private var environment = ""

  var body: some View {
    @Bindable var app = app
    Form {
      Section("Git") {
        LabeledContent("Program") {
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              TextField("Found automatically", text: $binary)
                .onSubmit { applyProgram() }
                .frame(width: 320)
              Button("Choose…") { chooseProgram() }
              Button("Apply") { applyProgram() }
            }
            let program = app.git.program
            Text(program.ready ? (program.usable ? "Git \(program.version) at \(program.path)" : program.error) : "Looking for git…")
              .font(.callout).foregroundStyle(program.usable ? Color.secondary : Color.red)
          }
        }
        LabeledContent("Environment") {
          VStack(alignment: .leading, spacing: 4) {
            TextField("NAME=VALUE, one per line", text: $environment, axis: .vertical)
              .lineLimit(2...5)
              .frame(width: 420)
              .onSubmit { applyEnvironment() }
            HStack {
              Text("Extra variables for every git process, such as GIT_SSH or a proxy.").font(.callout).foregroundStyle(.secondary)
              Button("Apply") { applyEnvironment() }
            }
          }
        }
        Toggle("Switching to Git opens the repository of the focused folder", isOn: $app.preferences.git.followPane)
      }
      Section("Layout") {
        Picker("Columns", selection: $app.preferences.git.layout) {
          ForEach(GitPreferences.Layout.allCases) { Text($0.title).tag($0) }
        }
        Picker("History rows", selection: $app.preferences.git.historyRows) {
          ForEach(GitPreferences.HistoryRows.allCases) { Text($0.title).tag($0) }
        }
        Picker("History order", selection: $app.preferences.git.historyOrder) {
          ForEach(GitPreferences.HistoryOrder.allCases) { Text($0.title).tag($0) }
        }
        Toggle("Unfold side branches of merges", isOn: $app.preferences.git.unfoldMerges)
        Toggle("Show stashes in the history", isOn: $app.preferences.git.stashesInHistory)
        Picker("Files of the Changes page start", selection: $app.preferences.git.unfoldChanges) {
          ForEach(GitPreferences.Unfold.allCases) { Text($0 == .never ? "Folded" : $0 == .always ? "Unfolded" : "Unfolded When Few").tag($0) }
        }
        .onChange(of: app.preferences.git.unfoldChanges) { app.git.changesRuleChanged() }
        Picker("Files of a commit start", selection: $app.preferences.git.unfoldCommitFiles) {
          ForEach(GitPreferences.Unfold.allCases) { Text($0 == .never ? "Folded" : $0 == .always ? "Unfolded" : "Unfolded When Few").tag($0) }
        }
        Picker("Times", selection: $app.preferences.git.timeFormat) {
          ForEach(GitPreferences.TimeFormat.allCases) { Text($0.title).tag($0) }
        }
      }
      Section("Diffs") {
        Picker("Style", selection: $app.preferences.git.diffStyle) {
          ForEach(GitPreferences.DiffStyle.allCases) { Text($0.title).tag($0) }
        }
        Stepper("Side by side from \(app.preferences.git.sideBySideMinColumns) columns", value: $app.preferences.git.sideBySideMinColumns, in: 80...400, step: 10)
        Stepper("Context: \(app.preferences.git.diffContext) lines", value: $app.preferences.git.diffContext, in: 0...100)
        Picker("Algorithm", selection: $app.preferences.git.diffAlgorithm) {
          ForEach(GitPreferences.DiffAlgorithm.allCases) { Text($0.title).tag($0) }
        }
        Picker("Wrapping", selection: $app.preferences.git.wrap) {
          ForEach(GitPreferences.Wrap.allCases) { Text($0.title).tag($0) }
        }
        Picker("Show whitespace", selection: $app.preferences.git.showWhitespace) {
          ForEach(GitPreferences.Whitespace.allCases) { Text($0.title).tag($0) }
        }
        Picker("Images", selection: $app.preferences.git.imageDiff) {
          ForEach(GitPreferences.ImageDiff.allCases) { Text($0.title).tag($0) }
        }
        Toggle("Syntax colors in diffs", isOn: $app.preferences.git.syntaxColors)
          .onChange(of: app.preferences.git.syntaxColors) { app.git.configureDiffs() }
        Stepper("Ask before diffs over \(app.preferences.git.largeDiffLines) changed lines", value: $app.preferences.git.largeDiffLines, in: 1000...1_000_000, step: 1000)
          .onChange(of: app.preferences.git.largeDiffLines) { app.git.configureDiffs() }
        Stepper("Ask before files over \(app.preferences.git.largeFileMB) MB", value: $app.preferences.git.largeFileMB, in: 1...1000)
          .onChange(of: app.preferences.git.largeFileMB) { app.git.configureDiffs() }
      }
      GitDiffRulesSettings()
      Section("Commit messages") {
        TextField("Guides at columns", text: Binding(get: { app.preferences.git.messageRulers.map(String.init).joined(separator: ", ") },
                                                    set: { app.preferences.git.messageRulers = $0.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) } }))
        Toggle("Check spelling", isOn: $app.preferences.git.messageSpellcheck)
        Stepper("Keep \(app.preferences.git.messageHistory) earlier messages", value: $app.preferences.git.messageHistory, in: 0...200)
      }
      Section("Remotes and safety") {
        Stepper(app.preferences.git.autoFetchMinutes == 0 ? "Automatic fetch: off" : "Fetch automatically every \(app.preferences.git.autoFetchMinutes) minutes",
                value: $app.preferences.git.autoFetchMinutes, in: 0...240)
        Picker("Update submodules after a checkout", selection: $app.preferences.git.updateSubmodules) {
          ForEach(GitPreferences.SubmoduleUpdate.allCases) { Text($0.title).tag($0) }
        }
        Picker("Signatures shown as problems", selection: $app.preferences.git.signatureProblems) {
          ForEach(GitPreferences.SignatureProblems.allCases) { Text($0.title).tag($0) }
        }
        Picker("Confirm", selection: $app.preferences.git.confirmCommands) {
          ForEach(GitPreferences.Confirm.allCases) { Text($0.title).tag($0) }
        }
        Stepper("Snapshots skip files over \(app.preferences.git.snapshotMaxFileMB) MB", value: $app.preferences.git.snapshotMaxFileMB, in: 1...1000)
        Stepper("Snapshots stop at \(app.preferences.git.snapshotMaxTotalMB) MB", value: $app.preferences.git.snapshotMaxTotalMB, in: 10...10000, step: 10)
        Stepper("Keep undo for \(app.preferences.git.undoDays) days", value: $app.preferences.git.undoDays, in: 1...365)
        Stepper("Keep \(app.preferences.git.undoEntries) undo entries", value: $app.preferences.git.undoEntries, in: 10...2000, step: 10)
        Toggle("Remove trailing spaces when the merge editor saves", isOn: $app.preferences.git.trimOnMergeSave)
      }
      Section("From a terminal") {
        Text("fc git [path], fc git log <file>, fc git blame <file>:<line> and fc git search <query> show the Git view; fc git mergetool makes the merge editor git's merge tool.")
          .font(.callout).foregroundStyle(.secondary)
        Button("Use File Commander as Git's Merge Tool") {
          // Writes merge.tool and mergetool.fc.cmd to your git configuration (spec 17.7).
          if let problem = app.git.installMergeTool() { app.flash(problem) } else { app.flash("git mergetool now opens File Commander's merge editor") }
        }
      }
    }
    .formStyle(.grouped)
    .onAppear {
      binary = app.preferences.git.binary
      environment = app.preferences.git.env.joined(separator: "\n")
    }
    .explainerAnchor("settings.git")
  }

  private func applyProgram() {
    app.preferences.git.binary = binary.trimmingCharacters(in: .whitespaces)
    app.git.configure()
  }

  private func applyEnvironment() {
    app.preferences.git.env = environment.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("=") }
    app.git.configure()
  }

  private func chooseProgram() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.message = "Choose the git program."
    guard panel.runModal() == .OK, let url = panel.url else { return }
    binary = url.path
    applyProgram()
  }
}
