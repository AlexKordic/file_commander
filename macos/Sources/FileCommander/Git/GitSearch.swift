import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// Search (spec 14): the field above the History list, its completion, recent and saved queries, and the
/// menus that write queries for you.
extension GitController {
  // MARK: Running

  /// What the field holds; the engine runs it 150 ms after the last change.
  func setSearchText(_ text: String) {
    searchText = text
    searchDebounce?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.runSearch(text, remember: false) }
    searchDebounce = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
  }

  func runSearch(_ query: String, remember: Bool) {
    searchDebounce?.cancel()
    searchDebounce = nil
    searchText = query
    engine.gitSearch(activeTab, query: query)
    if remember { rememberQuery(query) }
  }

  /// A query written by a menu (File History, Search by This Author): runs at once and is remembered.
  func search(_ query: String) {
    runSearch(query, remember: true)
    searchFocusRequest &+= 1
  }

  /// Esc: the graph comes back with the selected commit still selected and in view.
  func clearSearch() {
    runSearch("", remember: false)
    revealSelection()
  }

  private func revealSelection() {
    if case .commit(let oid) = selection { reveal(oid: oid) }
  }

  /// Words to mark in subjects: bare values and those of subject: and message:.
  var searchWords: [String] {
    guard search.active else { return [] }
    var words: [String] = []
    for token in GitController.tokens(search.query) {
      var t = token
      if t.hasPrefix("-") { t.removeFirst() }
      if ["and", "or", "not"].contains(t.lowercased()) || t.hasPrefix("(") || t.hasSuffix(")") { continue }
      if let colon = t.firstIndex(of: ":") {
        let field = t[..<colon].lowercased()
        guard field == "subject" || field == "message" else { continue }
        t = String(t[t.index(after: colon)...])
      }
      if t.hasPrefix("/") { continue }
      t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
      if !t.isEmpty { words.append(t) }
    }
    return words
  }

  /// The query in words and quoted strings, as typed.
  static func tokens(_ text: String) -> [String] {
    var out: [String] = []
    var current = ""
    var quote: Character?
    for c in text {
      if let q = quote {
        current.append(c)
        if c == q { quote = nil }
      } else if c == "\"" || (c == "/" && (current.isEmpty || current.hasSuffix(":"))) {
        quote = c
        current.append(c)
      } else if c == " " {
        if !current.isEmpty { out.append(current) }
        current = ""
      } else {
        current.append(c)
      }
    }
    if !current.isEmpty { out.append(current) }
    return out
  }

  /// With path:, file:, text: or regex: a commit page shows only the files that matched, unless Show All Files.
  func searchPaths(_ oid: String) -> [String]? {
    guard search.active, search.fileTerms, !showAllFiles.contains(oid) else { return nil }
    return engine.gitSearchPaths(activeTab, oid: oid)
  }

  // MARK: Recent and saved queries (spec 14.2)

  private struct StoredSearches: Codable { var recent: [String] = []; var saved: [String: String] = [:] }

  private var searchesFile: URL { URL(fileURLWithPath: engine.profileDirectory).appendingPathComponent("git/searches.json") }

  private func loadSearches() -> [String: StoredSearches] {
    guard let data = try? Data(contentsOf: searchesFile) else { return [:] }
    return (try? JSONDecoder().decode([String: StoredSearches].self, from: data)) ?? [:]
  }

  private func storeSearches(_ change: (inout StoredSearches) -> Void) {
    var all = loadSearches()
    var mine = all[repo.path] ?? StoredSearches()
    change(&mine)
    all[repo.path] = mine
    try? FileManager.default.createDirectory(at: searchesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(all) { try? data.write(to: searchesFile, options: .atomic) }
  }

  var recentQueries: [String] { loadSearches()[repo.path]?.recent ?? [] }
  var savedQueries: [(name: String, query: String)] {
    (loadSearches()[repo.path]?.saved ?? [:]).map { ($0.key, $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  func rememberQuery(_ query: String) {
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty, search.error.isEmpty else { return }
    storeSearches { s in
      s.recent.removeAll { $0 == q }
      s.recent.insert(q, at: 0)
      if s.recent.count > 30 { s.recent.removeLast(s.recent.count - 30) }
    }
  }

  func saveQuery() {
    let q = searchText.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { app?.flash("Type a query first"); return }
    let alert = NSAlert()
    alert.messageText = "Save the query"
    alert.informativeText = q
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.placeholderString = "Name"
    alert.accessoryView = field
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let name = field.stringValue.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { return }
    storeSearches { $0.saved[name] = q }
    tick &+= 1
  }

  func forgetSavedQuery(_ name: String) {
    storeSearches { $0.saved[name] = nil }
    tick &+= 1
  }

  // MARK: Completion (spec 14.2)

  static let searchFields = ["message:", "subject:", "author:", "committer:", "hash:", "tree:", "on:", "range:", "path:", "file:", "lines:", "text:",
                             "regex:", "before:", "after:", "date:", "parents:", "is:"]
  static let isValues = ["merge", "root", "signed", "unsigned", "mine", "local", "pushed", "shown", "head", "stash"]

  /// Suggestions for the word being typed: field names, then values for the field.
  func completions(for text: String) -> [String] {
    guard !text.hasSuffix(" "), let last = GitController.tokens(text).last else { return [] }
    var word = last
    var negation = ""
    if word.hasPrefix("-") { negation = "-"; word.removeFirst() }
    guard let colon = word.firstIndex(of: ":") else {
      guard word.count >= 1 else { return [] }
      return GitController.searchFields.filter { $0.hasPrefix(word.lowercased()) && $0 != word }.map { negation + $0 }
    }
    let field = word[..<colon].lowercased()
    let value = String(word[word.index(after: colon)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    let prefix = negation + field + ":"
    func quoted(_ v: String) -> String { v.contains(" ") ? "\"\(v)\"" : v }
    var values: [String] = []
    switch field {
    case "author", "committer":
      values = (value.isEmpty || "me".hasPrefix(value.lowercased()) ? ["me"] : []) + engine.gitSearchPeople(activeTab, prefix: value, committers: field == "committer")
    case "on":
      values = refs.filter { value.isEmpty || $0.name.localizedCaseInsensitiveContains(value) }.map(\.name)
    case "is":
      values = GitController.isValues.filter { $0.hasPrefix(value.lowercased()) }
    case "path", "file":
      guard let listing = preview(["ls-tree", "-r", "--name-only", "HEAD"]) else { return [] }
      var all = listing.out.split(separator: "\n").map(String.init)
      if field == "path" {
        var folders = Set<String>()
        for p in all {
          var parts = p.split(separator: "/").dropLast()
          while !parts.isEmpty { folders.insert(parts.joined(separator: "/") + "/"); parts = parts.dropLast() }
        }
        all = folders.sorted() + all
      }
      values = all.filter { value.isEmpty || $0.localizedCaseInsensitiveContains(value) }
    default:
      return []
    }
    return values.prefix(12).filter { $0 != value }.map { prefix + quoted($0) }
  }

  /// Tab: the first suggestion replaces the word being typed.
  func acceptCompletion(_ completion: String) {
    var tokens = GitController.tokens(searchText)
    guard !tokens.isEmpty else { return }
    tokens[tokens.count - 1] = completion
    // A field name waits for its value; a value is followed by a space.
    setSearchText(tokens.joined(separator: " ") + (completion.hasSuffix(":") ? "" : " "))
  }

  // MARK: Queries written for you (spec 14.2, 15.1)

  static func quote(_ value: String) -> String { value.contains(" ") || value.contains("\"") ? "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\"" : value }

  func searchBranch(_ name: String) { search("on:" + GitController.quote(name)) }
  func searchAuthor(_ name: String) { search("author:" + GitController.quote(name)) }
  func fileHistory(_ path: String) { search("file:" + GitController.quote(path)) }
  func folderHistory(_ path: String) { search("path:" + GitController.quote(path.hasSuffix("/") ? path : path + "/")) }
  func linesHistory(_ path: String, from: Int, to: Int) {
    search("file:" + GitController.quote(path) + " lines:\(from)-\(max(from, to))")
  }
}

/// The search field above the History list, with the count, the error, and suggestions.
struct GitSearchField: View {
  @Environment(AppController.self) private var app
  @FocusState private var focused: Bool
  @State private var showRecent = false

  var body: some View {
    let git = app.git
    let search = git.search
    let suggestions = focused ? git.completions(for: git.searchText) : []
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Search commits: words, author:, path:, file:, text:, after:…", text: Binding(get: { git.searchText }, set: { git.setSearchText($0) }))
          .textFieldStyle(.plain)
          .focused($focused)
          .onSubmit { git.runSearch(git.searchText, remember: true) }
          .onKeyPress(.tab) {
            guard let first = suggestions.first else { return .ignored }
            git.acceptCompletion(first)
            return .handled
          }
          .onKeyPress(.downArrow) {
            guard git.searchText.isEmpty else { return .ignored }
            showRecent = true
            return .handled
          }
          .onExitCommand {
            if git.searchText.isEmpty {
              // Esc in an empty field: back to the History list.
              focused = false
              if let table = git.historyTable { table.window?.makeFirstResponder(table) }
            } else {
              git.clearSearch()
            }
          }
          .explainerAnchor("git.search") { focused = true }
        if search.running { ProgressView().controlSize(.mini) }
        if search.active {
          Text(search.count == 1 ? "1 commit" : "\(search.count) commits").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          Button { git.clearSearch() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary)
            .help("Clear the search (Esc)")
        }
        Menu {
          if !git.recentQueries.isEmpty {
            Section("Recent") {
              ForEach(git.recentQueries.prefix(15), id: \.self) { q in Button(q) { git.search(q) } }
            }
          }
          if !git.savedQueries.isEmpty {
            Section("Saved") {
              ForEach(git.savedQueries, id: \.name) { s in Button(s.name) { git.search(s.query) } }
            }
          }
          Divider()
          Button("Save Query…") { git.saveQuery() }.disabled(git.searchText.isEmpty)
        } label: {
          Image(systemName: "clock.arrow.circlepath")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Recent and saved queries")
      }
      .padding(.horizontal, 8).padding(.vertical, 6)
      if !search.error.isEmpty && !git.searchText.isEmpty {
        Text(search.error + (search.errorAt >= 0 ? " (at \(search.errorAt + 1))" : ""))
          .font(.caption).foregroundStyle(.red)
          .padding(.horizontal, 30).padding(.bottom, 4)
          .explainerAnchor("git.search.error")
      }
      if !suggestions.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(suggestions.enumerated()), id: \.offset) { index, s in
            Button { git.acceptCompletion(s) } label: {
              HStack {
                Text(s).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                Spacer()
                if index == 0 { Text("Tab").font(.caption2).foregroundStyle(.secondary) }
              }
              .padding(.horizontal, 30).padding(.vertical, 2)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.bottom, 4)
      }
      Divider()
    }
    .background(Color(nsColor: .controlBackgroundColor))
    .popover(isPresented: $showRecent, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: 2) {
        if git.recentQueries.isEmpty && git.savedQueries.isEmpty { Text("No queries yet").foregroundStyle(.secondary).padding(8) }
        ForEach(git.savedQueries, id: \.name) { s in
          Button { showRecent = false; git.search(s.query) } label: { Label(s.name, systemImage: "bookmark").frame(maxWidth: .infinity, alignment: .leading) }
            .buttonStyle(.plain).padding(.horizontal, 8).padding(.vertical, 3)
        }
        ForEach(git.recentQueries.prefix(15), id: \.self) { q in
          Button { showRecent = false; git.search(q) } label: { Text(q).font(.callout.monospaced()).frame(maxWidth: .infinity, alignment: .leading) }
            .buttonStyle(.plain).padding(.horizontal, 8).padding(.vertical, 3)
        }
      }
      .padding(6)
      .frame(minWidth: 320)
    }
    .onChange(of: git.searchFocusRequest) { focused = true }
  }
}
