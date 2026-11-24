// GIT_EDITOR and GIT_SEQUENCE_EDITOR for File Commander's Git view (spec 12.3): git runs it
// with the file to edit; it puts in what the app prepared and exits, so no editor window or
// terminal is involved.
//
// FC_GIT_TODO names a prepared rebase to-do list, used for git-rebase-todo. FC_GIT_MESSAGES
// names a folder of messages, one file per commit, "<hash>.msg": when git asks for a message
// during a rebase, the step it is at (the last line of rebase-merge/done) says which commit it
// is for. Without a matching file the text stays as git wrote it.
import Foundation

let arguments = CommandLine.arguments
guard arguments.count > 1 else { exit(0) }
let target = URL(fileURLWithPath: arguments[arguments.count - 1])
let environment = ProcessInfo.processInfo.environment
let fileManager = FileManager.default

if target.lastPathComponent == "git-rebase-todo", let todo = environment["FC_GIT_TODO"] {
  guard let data = fileManager.contents(atPath: todo) else { exit(1) }
  do { try data.write(to: target) } catch { exit(1) }
  exit(0)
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
