import Foundation

/// The Git explainers' repository: a small project with history, a branch, a tag
/// and a remote beside it, all with fixed names and dates (spec 25.5). Its git
/// configuration lives in the repository, so the user's settings take no part.
extension TutorialWorld {
  /// The demo repository and its remote.
  var gitProject: URL { home.appendingPathComponent("projects/field-guide") }
  var gitRemote: URL { root.appendingPathComponent("remotes/field-guide.git") }

  /// Builds the repository with `git` (the program the Git view found). Variants come later per explainer.
  func buildGitRepository(git: String) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: gitProject, withIntermediateDirectories: true)
    try fm.createDirectory(at: gitRemote.deletingLastPathComponent(), withIntermediateDirectories: true)
    var day = 1
    func run(_ arguments: [String], in folder: URL? = nil) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: git)
      process.arguments = ["-C", (folder ?? gitProject).path] + arguments
      var environment = ProcessInfo.processInfo.environment
      let date = String(format: "2026-10-%02dT10:00:00Z", day)
      environment["GIT_AUTHOR_DATE"] = date
      environment["GIT_COMMITTER_DATE"] = date
      environment["GIT_CONFIG_NOSYSTEM"] = "1"
      environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
      environment["GIT_TERMINAL_PROMPT"] = "0"
      process.environment = environment
      process.standardOutput = FileHandle.nullDevice
      let errors = Pipe()
      process.standardError = errors
      try process.run()
      process.waitUntilExit()
      if process.terminationStatus != 0 {
        let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        throw NSError(domain: "Tutorial", code: 2, userInfo: [NSLocalizedDescriptionKey: "git \(arguments.first ?? ""): \(message)"])
      }
    }
    func write(_ name: String, _ body: String) throws {
      let url = gitProject.appendingPathComponent(name)
      try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try body.write(to: url, atomically: true, encoding: .utf8)
    }
    func commit(_ message: String) throws {
      try run(["add", "-A"])
      try run(["commit", "-q", "-m", message])
      day += 1
    }
    try run(["init", "-q", "--initial-branch=main"])
    for (key, value) in [("user.name", "Ana Kovač"), ("user.email", "ana@example.org"), ("commit.gpgSign", "false"), ("core.autocrlf", "false")] {
      try run(["config", key, value])
    }
    try write("README.md", "# Field Guide\n\nNotes and maps for walks along the coast.\n")
    try write("guide/harbour.md", "# Harbour walk\n\nStart at the lighthouse and follow the quay.\n")
    try commit("Start the field guide")
    try write("guide/cliffs.md", "# Cliff path\n\nThe path climbs from the harbour to the old fort.\nTake water; there is no shade.\n")
    try commit("Add the cliff path walk")
    try write("site/index.html", "<!doctype html>\n<title>Field Guide</title>\n<h1>Field Guide</h1>\n<ul>\n  <li><a href=\"harbour.html\">Harbour walk</a></li>\n</ul>\n")
    try write("site/style.css", "body {\n  font-family: system-ui;\n  max-width: 40em;\n}\n")
    try commit("Publish the guide as a small site")
    try run(["tag", "-a", "v1.0", "-m", "First edition"])
    try run(["switch", "-q", "-c", "feature/maps"])
    try write("guide/maps.md", "# Maps\n\nThe harbour map is in the site folder.\n")
    try commit("Sketch the maps page")
    try run(["switch", "-q", "main"])
    try write("guide/harbour.md", "# Harbour walk\n\nStart at the lighthouse and follow the quay to the fish market.\n")
    try commit("Extend the harbour walk to the market")
    try run(["init", "-q", "--bare", gitRemote.path], in: root)
    try run(["remote", "add", "origin", gitRemote.path])
    try run(["push", "-q", "-u", "origin", "main", "feature/maps", "v1.0"])
    try write("guide/cliffs.md", "# Cliff path\n\nThe path climbs from the harbour to the old fort.\nTake water; there is no shade.\nThe last stretch is steep.\n")
    try commit("Warn about the steep stretch")
  }

  /// A merge that stopped on a conflict: main and feature/fort changed the same line of guide/cliffs.md.
  func addGitConflict(git: String) throws {
    func run(_ arguments: [String], allowFailure: Bool = false) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: git)
      process.arguments = ["-C", gitProject.path] + arguments
      var environment = ProcessInfo.processInfo.environment
      environment["GIT_AUTHOR_DATE"] = "2026-10-20T10:00:00Z"
      environment["GIT_COMMITTER_DATE"] = "2026-10-20T10:00:00Z"
      environment["GIT_CONFIG_NOSYSTEM"] = "1"
      environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
      environment["GIT_EDITOR"] = ":"
      process.environment = environment
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      if process.terminationStatus != 0 && !allowFailure {
        throw NSError(domain: "Tutorial", code: 3, userInfo: [NSLocalizedDescriptionKey: "git \(arguments.first ?? "") failed"])
      }
    }
    try run(["switch", "-q", "-c", "feature/fort", "HEAD~1"])
    // The title changes on this side only (it merges by itself); the line about water changes on both (a conflict).
    try "# The cliff path\n\nThe path climbs from the harbour to the old fort.\nTake water and a hat; there is no shade.\n"
      .write(to: gitProject.appendingPathComponent("guide/cliffs.md"), atomically: true, encoding: .utf8)
    try run(["commit", "-q", "-am", "Mention a hat"])
    try run(["switch", "-q", "main"])
    try run(["merge", "feature/fort"], allowFailure: true)
  }

  /// A stand-in ssh for the SSH explainer: it drops the options and the host and runs the command here, as sshd would.
  func addGitFakeSSH() throws -> String {
    let tools = root.appendingPathComponent("tools")
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    let script = tools.appendingPathComponent("ssh")
    try "#!/bin/sh\nwhile [ $# -gt 0 ]; do case \"$1\" in -o) shift 2;; -T) shift;; --) shift; break;; *) shift;; esac; done\nexec /bin/sh -c \"$*\"\n"
      .write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script.path
  }

  /// Three versions of a file for `fc git mergetool`, as git hands them to a merge tool.
  func addGitMergeToolFiles() throws {
    let folder = gitProject.appendingPathComponent(".merge")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, text) in [("base", "Opening hours\n\nThe fort opens at nine.\n"), ("local", "Opening hours\n\nThe fort opens at ten.\n"),
                         ("remote", "Opening hours\n\nThe fort opens at nine, and at eight in summer.\n"),
                         ("merged", "Opening hours\n\n<<<<<<< local\nThe fort opens at ten.\n=======\nThe fort opens at nine, and at eight in summer.\n>>>>>>> remote\n")] {
      try text.write(to: folder.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
    }
  }

  /// Two commits that are not pushed yet, for the history-editing explainer.
  func addGitLocalCommits(git: String) throws {
    for (index, (file, body, message)) in [("guide/tides.md", "# Tides\n\nHigh tide is around noon.\n", "Note the tide times"),
                                           ("guide/tides.md", "# Tides\n\nHigh tide is around noon in October.\n", "Say which month")].enumerated() {
      try body.write(to: gitProject.appendingPathComponent(file), atomically: true, encoding: .utf8)
      for arguments in [["add", "-A"], ["commit", "-q", "-m", message]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: git)
        process.arguments = ["-C", gitProject.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_AUTHOR_DATE"] = "2026-10-2\(index + 1)T10:00:00Z"
        environment["GIT_COMMITTER_DATE"] = "2026-10-2\(index + 1)T10:00:00Z"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
      }
    }
  }

  /// Uncommitted work for the commit explainers: two changed files and a new one.
  func addGitChanges() throws {
    try "# Harbour walk\n\nStart at the lighthouse and follow the quay to the fish market.\nStop at the market for lunch.\n"
      .write(to: gitProject.appendingPathComponent("guide/harbour.md"), atomically: true, encoding: .utf8)
    try "body {\n  font-family: system-ui;\n  max-width: 42em;\n  margin: auto;\n}\n"
      .write(to: gitProject.appendingPathComponent("site/style.css"), atomically: true, encoding: .utf8)
    try FileManager.default.createDirectory(at: gitProject.appendingPathComponent("notes"), withIntermediateDirectories: true)
    try "# Packing list\n\n- Water\n- Map\n".write(to: gitProject.appendingPathComponent("notes/packing.md"), atomically: true, encoding: .utf8)
  }
}
