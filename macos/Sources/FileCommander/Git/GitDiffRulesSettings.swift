import FCKit
import SwiftUI

/// Settings › Git › Diff Rules (spec 8.3): per file type, which differences don't matter. The first set whose masks match a file
/// applies; the last, "All other files", matches every file. Unimportant changes are drawn quieter, and View › Ignore Unimportant
/// Differences hides them.
struct GitDiffRulesSettings: View {
  @Environment(AppController.self) private var app
  @State private var selected = 0
  @State private var name = ""
  @State private var masks = ""
  @State private var sample = ""

  private var sets: [GitDiffRuleSet] { app.preferences.git.diffRules }
  private var index: Int { min(selected, max(0, sets.count - 1)) }
  private var isLast: Bool { index == sets.count - 1 }

  var body: some View {
    Section {
      Text("Changes these rules call unimportant are drawn quieter; View › Ignore Unimportant Differences hides them. Staging always acts on the real change.")
        .font(.callout).foregroundStyle(.secondary)
      HStack {
        Picker("Rule set", selection: $selected) {
          ForEach(Array(sets.enumerated()), id: \.element.id) { i, set in
            Text(set.name.isEmpty ? "Untitled" : set.name).tag(i)
          }
        }
        Button { addSet() } label: { Image(systemName: "plus") }.help("Add a rule set before All other files")
        Button { removeSet() } label: { Image(systemName: "minus") }.disabled(isLast).help("Remove this rule set")
        Button { move(-1) } label: { Image(systemName: "chevron.up") }.disabled(isLast || index == 0).help("Try this set earlier")
        Button { move(1) } label: { Image(systemName: "chevron.down") }.disabled(isLast || index + 2 >= sets.count).help("Try this set later")
      }
      if isLast {
        LabeledContent("Files", value: "All other files")
      } else {
        TextField("Name", text: $name).onSubmit { apply { $0.name = name } }
        TextField("Files", text: $masks, prompt: Text("*.swift; *.c; src/*.h"))
          .onSubmit { apply { $0.masks = masks.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } }
      }
      toggle("Leading whitespace", \.leading)
      toggle("Trailing whitespace", \.trailing)
      toggle("The amount of whitespace between words", \.amount)
      toggle("All whitespace (also where one side has none)", \.allSpace)
      toggle("Blank lines", \.blankLines)
      toggle("Line ends (CR)", \.lineEnds)
      toggle("Comments (in the languages the diffs color)", \.comments).disabled(!commentsApply && !sets[index].comments)
      if !commentsApply {
        Text("None of these files is in a language the diffs color, so there are no comments to tell apart.").font(.callout).foregroundStyle(.secondary)
      }
      toggle("Letter case", \.letterCase)
      patterns("Text matching", \.textPatterns, line: false)
      patterns("Lines matching", \.linePatterns, line: true)
      LabeledContent("Try the patterns") {
        VStack(alignment: .leading, spacing: 4) {
          TextField("A line to try them on", text: $sample).frame(width: 420)
          ForEach(Array(trials.enumerated()), id: \.offset) { _, trial in
            Text(trial).font(.callout.monospaced()).foregroundStyle(.secondary)
          }
        }
      }
    } header: {
      Text("Diff rules")
    }
    .onAppear {
      load()
      app.git.refreshPatternStates()
    }
    .onChange(of: selected) { load() }
  }

  private func toggle(_ title: String, _ key: WritableKeyPath<GitDiffRuleSet, Bool>) -> some View {
    Toggle(title, isOn: Binding(get: { sets[index][keyPath: key] }, set: { value in apply { $0[keyPath: key] = value } }))
  }

  /// A pattern list: each pattern, with why it doesn't compile or that matching gave up on it.
  private func patterns(_ title: String, _ key: WritableKeyPath<GitDiffRuleSet, [String]>, line: Bool) -> some View {
    LabeledContent(title) {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(sets[index][keyPath: key].enumerated()), id: \.offset) { i, pattern in
          HStack {
            GitPatternField(pattern: pattern) { text in apply { $0[keyPath: key][i] = text } }
            Button { apply { $0[keyPath: key].remove(at: i) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
          }
          if let state = app.git.patternStates.first(where: { $0.set == index && $0.line == line && $0.index == i }) {
            if !state.ok {
              Text(state.position >= 0 ? "\(state.message) (at character \(state.position + 1))" : state.message).font(.callout).foregroundStyle(.red)
            } else if state.off {
              Text("Switched off: matching gave up on this pattern. Edit it to try again.").font(.callout).foregroundStyle(.orange)
            }
          }
        }
        Button(line ? "Add a Line Pattern" : "Add a Text Pattern") { apply { $0[keyPath: key].append("") } }
      }
    }
  }

  /// Whether the Comments rule can do anything for the set's files: some mask names a language the diffs color (a set without
  /// masks covers every file).
  private var commentsApply: Bool {
    let masks = sets[index].masks
    guard !masks.isEmpty else { return true }
    return masks.contains { mask in
      let name = (mask.split(separator: "/").last.map(String.init) ?? mask).replacingOccurrences(of: "*", with: "x").replacingOccurrences(of: "?", with: "x")
      return !app.engine.gitLanguage(for: name).isEmpty
    }
  }

  /// What each pattern of the set matches in the sample line.
  private var trials: [String] {
    guard !sample.isEmpty else { return [] }
    let set = sets[index]
    return (set.textPatterns.map { ($0, false) } + set.linePatterns.map { ($0, true) }).filter { !$0.0.isEmpty }.map { pattern, line in
      let check = app.engine.gitCheckDiffPattern(pattern, sample: sample)
      guard check.ok else { return "\(pattern): \(check.message)" }
      if check.matches.isEmpty { return "\(pattern): no match" }
      if line { return "\(pattern): the line is left out" }
      let bytes = Array(sample.utf8)
      let parts = check.matches.map { String(decoding: bytes[$0], as: UTF8.self) }
      return "\(pattern): takes out " + parts.map { "“\($0)”" }.joined(separator: ", ")
    }
  }

  private func load() {
    guard sets.indices.contains(index) else { return }
    name = sets[index].name
    masks = sets[index].masks.joined(separator: "; ")
  }

  /// Changes the selected set and hands the rules to the engine.
  private func apply(_ change: (inout GitDiffRuleSet) -> Void) {
    guard app.preferences.git.diffRules.indices.contains(index) else { return }
    change(&app.preferences.git.diffRules[index])
    app.git.configureDiffs()
  }

  private func addSet() {
    let at = max(0, sets.count - 1)
    app.preferences.git.diffRules.insert(GitDiffRuleSet(name: "New rules", masks: ["*.txt"]), at: at)
    selected = at
    load()
    app.git.configureDiffs()
  }

  private func removeSet() {
    guard !isLast else { return }
    app.preferences.git.diffRules.remove(at: index)
    selected = max(0, index - 1)
    load()
    app.git.configureDiffs()
  }

  private func move(_ by: Int) {
    let to = index + by
    guard !isLast, to >= 0, to < sets.count - 1 else { return }
    app.preferences.git.diffRules.swapAt(index, to)
    selected = to
    app.git.configureDiffs()
  }
}

/// One pattern, applied when Return is pressed or the field loses the keyboard.
private struct GitPatternField: View {
  let pattern: String
  let apply: (String) -> Void
  @State private var text = ""
  @FocusState private var focused: Bool

  var body: some View {
    TextField("A regular expression (Perl syntax)", text: $text)
      .font(.body.monospaced())
      .frame(width: 360)
      .focused($focused)
      .onAppear { text = pattern }
      .onChange(of: pattern) { text = pattern }
      .onSubmit { if text != pattern { apply(text) } }
      .onChange(of: focused) { if !focused && text != pattern { apply(text) } }
  }
}
