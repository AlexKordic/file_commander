import FCKit
import Foundation

/// Settings › Git (doc/dev/git_spec.md, section 21), saved in app_settings.json under "git".
/// Git's own configuration is never copied here; these are File Commander's choices only.
struct GitPreferences: Codable, Equatable {
  enum Layout: String, Codable, CaseIterable, Identifiable {
    case auto, three, two, one
    var id: String { rawValue }
    var title: String {
      switch self {
      case .auto: return "Automatic"
      case .three: return "Three Columns"
      case .two: return "Two Columns"
      case .one: return "One Column"
      }
    }
  }
  enum Unfold: String, Codable, CaseIterable, Identifiable {
    case never, small, always
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
  }
  enum HistoryRows: String, Codable, CaseIterable, Identifiable {
    case roomy, compact
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
  }
  enum HistoryOrder: String, Codable, CaseIterable, Identifiable {
    case commitDate = "commit_date", authorDate = "author_date", topological
    var id: String { rawValue }
    var title: String {
      switch self {
      case .commitDate: return "By Commit Date"
      case .authorDate: return "By Author Date"
      case .topological: return "Topological"
      }
    }
  }
  enum DiffStyle: String, Codable, CaseIterable, Identifiable {
    case auto, unified, sideBySide = "side_by_side"
    var id: String { rawValue }
    var title: String {
      switch self {
      case .auto: return "Automatic"
      case .unified: return "Unified"
      case .sideBySide: return "Side by Side"
      }
    }
  }
  enum DiffAlgorithm: String, Codable, CaseIterable, Identifiable {
    case git, myers, minimal, patience, histogram
    var id: String { rawValue }
    var title: String { self == .git ? "As Git Is Configured" : rawValue.capitalized }
  }
  enum Wrap: String, Codable, CaseIterable, Identifiable {
    case auto, on, off
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
  }
  enum Whitespace: String, Codable, CaseIterable, Identifiable {
    case never, selection, always
    var id: String { rawValue }
    var title: String { self == .selection ? "In the Selection" : rawValue.capitalized }
  }
  enum ImageDiff: String, Codable, CaseIterable, Identifiable {
    case sideBySide = "side_by_side", swipe, blend, difference
    var id: String { rawValue }
    var title: String {
      switch self {
      case .sideBySide: return "Side by Side"
      default: return rawValue.capitalized
      }
    }
  }
  enum SubmoduleUpdate: String, Codable, CaseIterable, Identifiable {
    case ask, always, never
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
  }
  enum SignatureProblems: String, Codable, CaseIterable, Identifiable {
    case none, bad, badOrUnknown = "bad_or_unknown", badUnknownOrUnsigned = "bad_unknown_or_unsigned"
    var id: String { rawValue }
    var title: String {
      switch self {
      case .none: return "None"
      case .bad: return "Bad Signatures"
      case .badOrUnknown: return "Bad or Unknown Key"
      case .badUnknownOrUnsigned: return "Bad, Unknown Key or Unsigned"
      }
    }
  }
  enum Confirm: String, Codable, CaseIterable, Identifiable {
    case destructive, always
    var id: String { rawValue }
    var title: String { self == .destructive ? "Destructive Commands" : "Every Changing Command" }
  }
  enum TimeFormat: String, Codable, CaseIterable, Identifiable {
    case system, twelve = "12", twentyFour = "24"
    var id: String { rawValue }
    var title: String {
      switch self {
      case .system: return "As the System"
      case .twelve: return "12 Hours"
      case .twentyFour: return "24 Hours"
      }
    }
  }

  var binary = ""
  /// Extra environment for every git process, as NAME=VALUE.
  var env: [String] = []
  var followPane = true
  var layout = Layout.auto
  var unfoldChanges = Unfold.never
  var unfoldCommitFiles = Unfold.small
  var historyRows = HistoryRows.roomy
  var historyColumns: [String] = ["author", "date"]
  var historyOrder = HistoryOrder.commitDate
  var historyLimit = 2_000_000
  var unfoldMerges = false
  var stashesInHistory = true
  var diffStyle = DiffStyle.auto
  var sideBySideMinColumns = 160
  var diffContext = 3
  var diffAlgorithm = DiffAlgorithm.git
  var ignoreWhitespace = false
  var wrap = Wrap.auto
  var showWhitespace = Whitespace.selection
  var imageDiff = ImageDiff.sideBySide
  var largeDiffLines = 20_000
  var largeFileMB = 5
  /// Diff text colored by the file's language, in the Editor's theme colors (spec 8.1).
  var syntaxColors = true
  /// Settings › Git › Diff Rules (spec 8.3): the first set whose masks match a file applies; the last, without masks, is
  /// "All other files". By default it ignores nothing.
  var diffRules: [GitDiffRuleSet] = [GitDiffRuleSet(name: "All other files")]
  /// View › Ignore Unimportant Differences, as last left.
  var ignoreUnimportant = false
  var messageRulers = [50, 72]
  var messageSpellcheck = true
  var messageHistory = 30
  var autoFetchMinutes = 0
  var updateSubmodules = SubmoduleUpdate.ask
  var signatureProblems = SignatureProblems.bad
  var confirmCommands = Confirm.destructive
  var snapshotMaxFileMB = 50
  var snapshotMaxTotalMB = 500
  var undoDays = 30
  var undoEntries = 200
  var timeFormat = TimeFormat.system
  var trimOnMergeSave = false
  /// Widths of the References panel and the History list, per layout ("three", "two").
  var columnWidths: [String: [Double]] = [:]
  /// View › Current Branch Only and First Parents Only, as last left.
  var currentBranchOnly = false
  var firstParentsOnly = false
  /// The blame page's switches, as last left.
  var blameIgnoreWhitespace = false
  var blameFollowMoves = false
  var blameSkipListed = true

  init() {}

  /// Every field is optional, so a file from an older version keeps its values.
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = GitPreferences()
    func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
    binary = value(.binary, d.binary)
    env = value(.env, d.env)
    followPane = value(.followPane, d.followPane)
    layout = value(.layout, d.layout)
    unfoldChanges = value(.unfoldChanges, d.unfoldChanges)
    unfoldCommitFiles = value(.unfoldCommitFiles, d.unfoldCommitFiles)
    historyRows = value(.historyRows, d.historyRows)
    historyColumns = value(.historyColumns, d.historyColumns)
    historyOrder = value(.historyOrder, d.historyOrder)
    historyLimit = max(1000, value(.historyLimit, d.historyLimit))
    unfoldMerges = value(.unfoldMerges, d.unfoldMerges)
    stashesInHistory = value(.stashesInHistory, d.stashesInHistory)
    diffStyle = value(.diffStyle, d.diffStyle)
    sideBySideMinColumns = value(.sideBySideMinColumns, d.sideBySideMinColumns)
    diffContext = min(100, max(0, value(.diffContext, d.diffContext)))
    diffAlgorithm = value(.diffAlgorithm, d.diffAlgorithm)
    ignoreWhitespace = value(.ignoreWhitespace, d.ignoreWhitespace)
    wrap = value(.wrap, d.wrap)
    showWhitespace = value(.showWhitespace, d.showWhitespace)
    imageDiff = value(.imageDiff, d.imageDiff)
    largeDiffLines = value(.largeDiffLines, d.largeDiffLines)
    largeFileMB = value(.largeFileMB, d.largeFileMB)
    syntaxColors = value(.syntaxColors, d.syntaxColors)
    diffRules = value(.diffRules, d.diffRules)
    if diffRules.last?.masks.isEmpty != true { diffRules.append(GitDiffRuleSet(name: "All other files")) }
    ignoreUnimportant = value(.ignoreUnimportant, d.ignoreUnimportant)
    messageRulers = value(.messageRulers, d.messageRulers)
    messageSpellcheck = value(.messageSpellcheck, d.messageSpellcheck)
    messageHistory = value(.messageHistory, d.messageHistory)
    autoFetchMinutes = max(0, value(.autoFetchMinutes, d.autoFetchMinutes))
    updateSubmodules = value(.updateSubmodules, d.updateSubmodules)
    signatureProblems = value(.signatureProblems, d.signatureProblems)
    confirmCommands = value(.confirmCommands, d.confirmCommands)
    snapshotMaxFileMB = value(.snapshotMaxFileMB, d.snapshotMaxFileMB)
    snapshotMaxTotalMB = value(.snapshotMaxTotalMB, d.snapshotMaxTotalMB)
    undoDays = value(.undoDays, d.undoDays)
    undoEntries = value(.undoEntries, d.undoEntries)
    timeFormat = value(.timeFormat, d.timeFormat)
    trimOnMergeSave = value(.trimOnMergeSave, d.trimOnMergeSave)
    columnWidths = value(.columnWidths, d.columnWidths)
    currentBranchOnly = value(.currentBranchOnly, d.currentBranchOnly)
    firstParentsOnly = value(.firstParentsOnly, d.firstParentsOnly)
    blameIgnoreWhitespace = value(.blameIgnoreWhitespace, d.blameIgnoreWhitespace)
    blameFollowMoves = value(.blameFollowMoves, d.blameFollowMoves)
    blameSkipListed = value(.blameSkipListed, d.blameSkipListed)
  }
}
