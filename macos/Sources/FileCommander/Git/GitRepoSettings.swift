import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// A link pattern (spec 6): a regular expression in commit messages and the address it opens ($0, $1… are the match).
struct GitLinkPattern: Codable, Hashable, Identifiable {
  var pattern = ""
  var url = ""
  var id: String { pattern + "\u{1f}" + url }
}

extension GitController {
  /// Git's configuration as `git config --show-scope --list` gives it: each key's value and the scope it comes from;
  /// the last scope wins, as in git.
  var configWithScopes: [String: (value: String, scope: String)] {
    guard let read = livePreview(["config", "--show-scope", "--list"]) else { return [:] }
    var out: [String: (String, String)] = [:]
    for line in read.out.split(separator: "\n") {
      let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
      guard parts.count == 2, let eq = parts[1].firstIndex(of: "=") else { continue }
      out[parts[1][..<eq].lowercased()] = (String(parts[1][parts[1].index(after: eq)...]), parts[0])
    }
    return out
  }

  func setConfig(_ key: String, _ value: String?, global: Bool) {
    if let value {
      engine.gitSetConfig(activeTab, key: key, value: value, global: global)
    } else {
      run("Unset \(key)", [GitStep(["config"] + (global ? ["--global"] : []) + ["--unset", key], allowFailure: true)])
    }
  }

  // MARK: Link patterns, kept in the profile per repository

  private var linksFile: URL { URL(fileURLWithPath: engine.profileDirectory).appendingPathComponent("git/links.json") }

  var linkPatterns: [GitLinkPattern] {
    guard let data = try? Data(contentsOf: linksFile), let all = try? JSONDecoder().decode([String: [GitLinkPattern]].self, from: data) else { return [] }
    return all[repo.path] ?? []
  }

  func saveLinkPatterns(_ patterns: [GitLinkPattern]) {
    var all: [String: [GitLinkPattern]] = [:]
    if let data = try? Data(contentsOf: linksFile), let saved = try? JSONDecoder().decode([String: [GitLinkPattern]].self, from: data) { all = saved }
    all[repo.path] = patterns.filter { !$0.pattern.isEmpty && !$0.url.isEmpty }
    try? FileManager.default.createDirectory(at: linksFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(all) { try? data.write(to: linksFile, options: .atomic) }
    tick &+= 1
  }

  /// A commit message with the link patterns' matches as links.
  func linkified(_ text: String) -> AttributedString {
    var out = AttributedString(text)
    for link in linkPatterns {
      guard let re = try? NSRegularExpression(pattern: link.pattern) else { continue }
      let ns = text as NSString
      for match in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        var address = link.url
        for group in stride(from: match.numberOfRanges - 1, through: 0, by: -1) {
          let r = match.range(at: group)
          address = address.replacingOccurrences(of: "$\(group)", with: r.location == NSNotFound ? "" : ns.substring(with: r))
        }
        guard let url = URL(string: address), let range = Range(match.range, in: text),
              let lower = AttributedString.Index(range.lowerBound, within: out), let upper = AttributedString.Index(range.upperBound, within: out)
        else { continue }
        out[lower..<upper].link = url
      }
    }
    return out
  }
}

/// Repository › Repository Settings… (spec 21): the common keys of git's configuration, where each value comes from,
/// and setting it for this repository or for you.
struct GitRepoSettingsSheet: View {
  @Environment(AppController.self) private var app
  @State private var edits: [String: String] = [:]
  @State private var global: [String: Bool] = [:]
  @State private var links: [GitLinkPattern] = []
  @State private var loaded = false

  enum Kind { case text, bool, choice([String]) }

  static let keys: [(key: String, title: String, kind: Kind)] = [
    ("user.name", "Name", .text), ("user.email", "Email", .text),
    ("commit.gpgSign", "Sign commits", .bool), ("user.signingKey", "Signing key", .text), ("gpg.format", "Signature format", .choice(["openpgp", "ssh", "x509"])),
    ("pull.rebase", "Pull rebases", .choice(["false", "true", "merges"])), ("pull.ff", "Pull fast-forwards", .choice(["true", "false", "only"])),
    ("fetch.prune", "Fetch prunes deleted branches", .bool), ("push.default", "Push", .choice(["simple", "current", "upstream", "matching", "nothing"])),
    ("push.autoSetupRemote", "Push sets the upstream", .bool), ("rebase.autoStash", "Rebase stashes changes", .bool),
    ("rebase.updateRefs", "Rebase moves other branches", .bool), ("merge.conflictStyle", "Conflict markers", .choice(["merge", "diff3", "zdiff3"])),
    ("diff.algorithm", "Diff algorithm", .choice(["myers", "minimal", "patience", "histogram"])), ("core.autocrlf", "Line endings", .choice(["false", "true", "input"])),
    ("blame.ignoreRevsFile", "Commits blame skips (file)", .text), ("init.defaultBranch", "First branch of new repositories", .text),
  ]

  var body: some View {
    let git = app.git
    let config = git.configWithScopes
    SheetFrame(title: "Repository Settings", subtitle: git.repo.path, width: 680) {
      ScrollView {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
          ForEach(GitRepoSettingsSheet.keys, id: \.key) { entry in
            let current = config[entry.key.lowercased()]
            GridRow {
              VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                Text(entry.key).font(.caption.monospaced()).foregroundStyle(.secondary)
              }
              field(entry.key, entry.kind, current: current?.value ?? "")
              Text(current.map { GitRepoSettingsSheet.scopeName($0.scope) } ?? "not set").font(.caption).foregroundStyle(.secondary)
              Picker("", selection: Binding(get: { global[entry.key] ?? (current?.scope == "global" || entry.key == "init.defaultBranch") },
                                            set: { global[entry.key] = $0 })) {
                Text("This repository").tag(false)
                Text("You").tag(true)
              }
              .labelsHidden().fixedSize().controlSize(.small)
              HStack(spacing: 4) {
                Button("Set") {
                  git.setConfig(entry.key, edits[entry.key] ?? current?.value ?? "", global: global[entry.key] ?? (current?.scope == "global"))
                  edits[entry.key] = nil
                }
                .disabled(edits[entry.key] == nil)
                Button("Unset") { git.setConfig(entry.key, nil, global: global[entry.key] ?? (current?.scope == "global")) }
                  .disabled(current == nil || current?.scope == "system")
              }
              .controlSize(.small)
            }
          }
        }
        Divider().padding(.vertical, 6)
        VStack(alignment: .leading, spacing: 6) {
          Text("Links in commit messages").font(.headline)
          Text("A regular expression, and the address it opens; $0 is the match, $1… its groups. Kept for this repository in your profile.")
            .font(.caption).foregroundStyle(.secondary)
          ForEach($links) { $link in
            HStack {
              TextField("#(\\d+)", text: $link.pattern).textFieldStyle(.roundedBorder).font(.body.monospaced())
              TextField("https://example.org/issues/$1", text: $link.url).textFieldStyle(.roundedBorder)
              Button { links.removeAll { $0.id == link.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
            }
          }
          Button("Add a Link Pattern") { links.append(GitLinkPattern(pattern: "", url: "")) }.controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(height: 460)
    } buttons: {
      Button("Done") {
        app.git.saveLinkPatterns(links)
        app.sheet = nil
      }
      .keyboardShortcut(.defaultAction)
      .explainerAnchor("git.sheet.done") {
        app.git.saveLinkPatterns(links)
        app.sheet = nil
      }
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      links = git.linkPatterns
    }
  }

  static func scopeName(_ scope: String) -> String {
    switch scope {
    case "local": return "this repository"
    case "global": return "you"
    case "system": return "this Mac"
    case "worktree": return "this worktree"
    case "command": return "the command line"
    default: return scope
    }
  }

  @ViewBuilder private func field(_ key: String, _ kind: Kind, current: String) -> some View {
    let binding = Binding(get: { edits[key] ?? current }, set: { edits[key] = $0 })
    switch kind {
    case .text:
      TextField("", text: binding).textFieldStyle(.roundedBorder).frame(width: 200)
    case .bool:
      Toggle("", isOn: Binding(get: { (edits[key] ?? current).lowercased() == "true" }, set: { edits[key] = $0 ? "true" : "false" }))
        .labelsHidden().toggleStyle(.switch).controlSize(.small)
    case .choice(let options):
      Picker("", selection: binding) {
        if !options.contains(current) && !current.isEmpty { Text(current).tag(current) }
        if current.isEmpty && edits[key] == nil { Text("—").tag("") }
        ForEach(options, id: \.self) { Text($0).tag($0) }
      }
      .labelsHidden().frame(width: 200)
    }
  }
}
