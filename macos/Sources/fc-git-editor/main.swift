// GIT_EDITOR and GIT_SEQUENCE_EDITOR for File Commander's Git view (spec 12.3): git runs it
// with the file to edit; it puts in what the app prepared and exits, so no editor window or
// terminal is involved.
//
// FC_GIT_TODO names a prepared rebase to-do list, used for git-rebase-todo. FC_GIT_ACTIONS
// instead names changes to git's own list (with --rebase-merges, whose list git builds): lines
// of "<hash> <action> [break]" turn that commit's "pick" into the action, with a pause after it.
// FC_GIT_MESSAGES names a folder of messages, one file per commit, "<hash>.msg": when git asks
// for a message during a rebase, the step it is at (the last line of rebase-merge/done) says
// which commit it is for. Without a matching file the text stays as git wrote it.
import Foundation

let arguments = CommandLine.arguments
guard arguments.count > 1 else { exit(0) }
let target = URL(fileURLWithPath: arguments[arguments.count - 1])
let environment = ProcessInfo.processInfo.environment
let fileManager = FileManager.default

func matches(_ a: String, _ b: String) -> Bool { a.count >= 7 && b.count >= 7 && (a.hasPrefix(b) || b.hasPrefix(a)) }

if target.lastPathComponent == "git-rebase-todo" {
  if let todo = environment["FC_GIT_TODO"] {
    guard let data = fileManager.contents(atPath: todo) else { exit(1) }
    do { try data.write(to: target) } catch { exit(1) }
    exit(0)
  }
  if let path = environment["FC_GIT_ACTIONS"], let actions = try? String(contentsOfFile: path, encoding: .utf8),
     let list = try? String(contentsOf: target, encoding: .utf8) {
    let changes = actions.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }.filter { $0.count >= 2 }
    var out: [String] = []
    for line in list.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      let words = line.split(separator: " ", maxSplits: 2).map(String.init)
      if words.count >= 2, words[0] == "pick" || words[0] == "p", let change = changes.first(where: { matches($0[0], words[1]) }) {
        out.append(([change[1], words[1]] + words.dropFirst(2)).joined(separator: " "))
        if change.count > 2 && change[2] == "break" { out.append("break") }
      } else {
        out.append(line)
      }
    }
    do { try out.joined(separator: "\n").write(to: target, atomically: true, encoding: .utf8) } catch { exit(1) }
    exit(0)
  }
}

/// The commit the rebase is at: the hash on the last line of rebase-merge/done.
func currentCommit() -> String? {
  var folder = target.deletingLastPathComponent()
  for _ in 0..<3 {
    let done = folder.appendingPathComponent("rebase-merge/done")
    if let text = try? String(contentsOf: done, encoding: .utf8) {
      let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
      guard let last = lines.last else { return nil }
      // "reword 1a2b3c4 subject", "fixup -C 1a2b3c4 subject"
      return last.split(separator: " ").dropFirst().map(String.init).first { $0.count >= 7 && $0.allSatisfy(\.isHexDigit) }
    }
    folder = folder.deletingLastPathComponent()
  }
  return nil
}

if let folder = environment["FC_GIT_MESSAGES"], let commit = currentCommit()?.lowercased() {
  let names = ((try? fileManager.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".msg") }
  if let name = names.first(where: { let key = String($0.dropLast(4)).lowercased(); return key.hasPrefix(commit) || commit.hasPrefix(key) }) {
    let path = (folder as NSString).appendingPathComponent(name)
    if let data = fileManager.contents(atPath: path) {
      do { try data.write(to: target) } catch { exit(1) }
    }
    try? fileManager.removeItem(atPath: path)
  }
}
exit(0)
