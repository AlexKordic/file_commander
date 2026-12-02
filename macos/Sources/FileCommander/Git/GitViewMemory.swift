import Foundation

/// A repository tab's view, kept across launches in the profile's git/<id>/view.json (spec 3.4 and 21): the selection, the folded groups, the unfolded files and the References panel's folders.
struct GitSavedView: Codable, Equatable {
  /// No commits: the working tree; one: that commit; more: those commits.
  var selection: [String] = []
  var unfolded: [String] = []
  var foldedGroups: [String] = []
  var foldedFolders: [String] = []
  /// The Changes page's rows met, so that one folded by hand stays folded when its rows start unfolded.
  var changesMet: [String] = []

  /// Every small commit visited unfolds its files, so only the files of the working tree, the selection and the last commits on the Back list are kept; an older commit's page unfolds anew.
  static let backCommits = 50
  static let maxUnfolded = 2000

  init() {}

  init(_ state: GitController.TabState) {
    selection = Self.oids(state.selection)
    var recent = Set(selection)
    for previous in state.back.suffix(Self.backCommits) { recent.formUnion(Self.oids(previous)) }
    unfolded = Array(state.unfolded.filter { Self.commits(in: $0).allSatisfy(recent.contains) }.sorted().prefix(Self.maxUnfolded))
    foldedGroups = state.foldedGroups.sorted()
    foldedFolders = state.foldedFolders.sorted()
    // A page of thousands of files is met anew instead.
    changesMet = state.changesMet.count <= Self.maxUnfolded ? state.changesMet.sorted() : []
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    selection = (try? c.decodeIfPresent([String].self, forKey: .selection)) ?? []
    unfolded = (try? c.decodeIfPresent([String].self, forKey: .unfolded)) ?? []
    foldedGroups = (try? c.decodeIfPresent([String].self, forKey: .foldedGroups)) ?? []
    foldedFolders = (try? c.decodeIfPresent([String].self, forKey: .foldedFolders)) ?? []
    changesMet = (try? c.decodeIfPresent([String].self, forKey: .changesMet)) ?? []
  }

  /// Puts the saved view into a tab's state. A commit chosen before the restore, by a command that shows one, stays chosen.
  func apply(to state: inout GitController.TabState) {
    if state.selection == .workingTree {
      state.selection = selection.isEmpty ? .workingTree : selection.count == 1 ? .commit(selection[0]) : .commits(selection)
    }
    state.unfolded.formUnion(unfolded)
    state.foldedGroups.formUnion(foldedGroups)
    state.foldedFolders.formUnion(foldedFolders)
    state.changesMet.formUnion(changesMet)
  }

  static func oids(_ selection: GitController.Selection) -> [String] {
    switch selection {
    case .workingTree: return []
    case .commit(let oid): return [oid]
    case .commits(let list): return list
    }
  }

  /// The commits a fold key belongs to: "commit:<oid>:<path>", "commit-unfolded:<oid>", "tree:<oid>:<path>", "compare:<base>:<target>:<path>". A working tree key ("changes:…") has none.
  static func commits(in key: String) -> [String] {
    let parts = key.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
    switch parts.first {
    case "commit", "commit-unfolded", "tree": return parts.count > 1 ? [parts[1]] : []
    case "compare": return parts.count > 2 ? [parts[1], parts[2]] : []
    default: return []
    }
  }
}
