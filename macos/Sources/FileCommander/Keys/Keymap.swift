import FCKit
import Foundation

/// Which chord runs which command, for the active preset plus the user's overrides.
struct Keymap {
  var preset: AppPreferences.KeyPreset
  var overrides: [String: String]  // Command ID to chord string for this preset; "" unbinds.
  var commands: [CommandInfo]

  /// Keys the system or the app keeps for itself.
  static let reserved: Set<KeyChord> = [
    KeyChord("Cmd+Q")!, KeyChord("Cmd+H")!, KeyChord("Cmd+M")!, KeyChord("Cmd+,")!, KeyChord("Cmd+Tab")!,
    KeyChord("Cmd+Space")!, KeyChord("Cmd+`")!, KeyChord("Opt+Cmd+Esc")!,
  ]

  func defaultChord(_ command: CommandInfo) -> KeyChord? {
    KeyChord(preset == .commander ? command.commanderKey : command.macKey)
  }

  func chord(for id: String) -> KeyChord? {
    if let override = overrides[id] { return KeyChord(override) }
    guard let command = commands.first(where: { $0.id == id }) else { return nil }
    guard let chord = defaultChord(command) else { return nil }
    // A user's saved chord takes precedence when a later version adds the same default to another command.
    if overrides.contains(where: { other, value in
      other != id && KeyChord(value) == chord && commands.contains(where: { $0.id == other && !$0.hidden })
    }) { return nil }
    return chord
  }

  /// The scopes whose keys work in a mode: global commands everywhere, pane commands with the files, Git commands in Git.
  static func scopes(for mode: AppMode) -> Set<String> {
    mode == .git ? ["global", "git"] : ["global", "panel"]
  }

  /// The command a chord runs in a mode (the editor's app keys are global ones).
  func command(for chord: KeyChord, mode: AppMode = .files) -> String? {
    let scopes = Keymap.scopes(for: mode)
    for command in commands where !command.hidden && scopes.contains(command.scope) {
      if self.chord(for: command.id) == chord { return command.id }
    }
    return nil
  }

  /// Validates a rebinding; returns why it can't be used, or nil. A key may run one
  /// pane command and one Git command, never two commands that work at the same time.
  func conflict(binding chord: KeyChord, to id: String) -> String? {
    if Keymap.reserved.contains(chord) { return "\(chord.symbols) is reserved by macOS" }
    let scope = commands.first { $0.id == id }?.scope ?? "global"
    for command in commands where !command.hidden && command.id != id && self.chord(for: command.id) == chord {
      if scope == "global" || command.scope == "global" || command.scope == scope {
        return "\(chord.symbols) already runs “\(command.title)”"
      }
    }
    return nil
  }
}
