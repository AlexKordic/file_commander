import AppKit
import SwiftUI

/// The theme's Git group (doc/dev/git_spec.md, section 22). Added and removed are never
/// told apart by color alone: rows carry a letter, diff lines a + or −.
extension Theme {
  static let gitElements: [ThemeElement] = {
    var out: [ThemeElement] = []
    func c(_ id: String, _ title: String) { out.append(ThemeElement(key: id, title: title, group: "Git", kind: .color)) }
    func f(_ id: String, _ title: String) { out.append(ThemeElement(key: id, title: title, group: "Git", kind: .font)) }
    for lane in 1...8 { c("git.graph.lane\(lane)", "Graph lane \(lane)") }
    c("git.graph.node", "Commit dots")
    f("git.history.subject", "History: subjects"); f("git.history.author", "History: authors and dates"); f("git.history.hash", "History: hashes")
    c("git.history.subject", "History: subject text"); c("git.history.author", "History: author and date text")
    c("git.history.working_tree", "History: working tree row")
    c("git.ref.current", "Current branch"); c("git.ref.branch", "Branches"); c("git.ref.remote", "Remote branches"); c("git.ref.tag", "Tags")
    c("git.ref.head", "Detached HEAD"); c("git.ref.ahead", "Ahead count"); c("git.ref.behind", "Behind count"); c("git.ref.gone", "Upstream gone")
    for (key, title) in [("added", "Added"), ("modified", "Modified"), ("deleted", "Deleted"), ("renamed", "Renamed"), ("untracked", "Untracked"),
                         ("conflicted", "In conflict"), ("ignored", "Ignored")] {
      c("git.status.\(key)", "File status: \(title)")
    }
    f("git.section.header", "Section headers"); c("git.section.header", "Section header text")
    f("git.diff.text", "Diff text")
    c("git.diff.added.line", "Diff: added lines"); c("git.diff.removed.line", "Diff: removed lines")
    c("git.diff.added.text", "Diff: added text in a line"); c("git.diff.removed.text", "Diff: removed text in a line")
    c("git.diff.hunk", "Diff: hunk headers"); c("git.diff.gap", "Diff: unchanged gaps"); c("git.diff.line_number", "Diff: line numbers")
    c("git.diff.text", "Diff: text")
    c("git.diff.unimportant.text", "Diff: text of unimportant changes"); c("git.diff.unimportant.mark", "Diff: unimportant text in a line")
    c("git.signature.good", "Signature: good"); c("git.signature.unknown", "Signature: unknown key"); c("git.signature.bad", "Signature: bad")
    c("git.banner.info", "Banner: information"); c("git.banner.warning", "Banner: warning"); c("git.banner.danger", "Banner: danger")
    f("git.composer.text", "Commit message"); c("git.composer.ruler", "Commit message guides"); c("git.composer.over_limit", "Subject past the guide")
    f("git.status_strip", "Status strip"); c("git.status_strip", "Status strip text")
    c("git.search.match", "Search matches")
    for age in 1...8 { c("git.blame.age\(age)", age == 1 ? "Blame: the newest lines" : age == 8 ? "Blame: the oldest lines" : "Blame: age \(age)") }
    c("git.blame.uncommitted", "Blame: lines not committed")
    return out
  }()

  static let gitColors: [String: ThemeColor] = [
    "git.graph.lane1": ThemeColor("#2F80ED", "#5EA2FF"),
    "git.graph.lane2": ThemeColor("#E2512D", "#FF7A55"),
    "git.graph.lane3": ThemeColor("#2E9E5B", "#4FD584"),
    "git.graph.lane4": ThemeColor("#9B51E0", "#C08BFF"),
    "git.graph.lane5": ThemeColor("#D69E00", "#FFC93C"),
    "git.graph.lane6": ThemeColor("#0FA3B1", "#45D7E4"),
    "git.graph.lane7": ThemeColor("#C2185B", "#FF6FA3"),
    "git.graph.lane8": ThemeColor("#6D7A88", "#A8B3BF"),
    "git.graph.node": ThemeColor("system:windowBackground"),
    "git.history.subject": ThemeColor("system:label"),
    "git.history.author": ThemeColor("system:secondaryLabel"),
    "git.history.working_tree": ThemeColor("system:accent"),
    "git.ref.current": ThemeColor("system:accent"),
    "git.ref.branch": ThemeColor("#2F80ED", "#5EA2FF"),
    "git.ref.remote": ThemeColor("#6D7A88", "#A8B3BF"),
    "git.ref.tag": ThemeColor("#B7791F", "#F6C36B"),
    "git.ref.head": ThemeColor("system:orange"),
    "git.ref.ahead": ThemeColor("system:green"),
    "git.ref.behind": ThemeColor("system:orange"),
    "git.ref.gone": ThemeColor("system:tertiaryLabel"),
    "git.status.added": ThemeColor("system:green"),
    "git.status.modified": ThemeColor("system:orange"),
    "git.status.deleted": ThemeColor("system:red"),
    "git.status.renamed": ThemeColor("system:blue"),
    "git.status.untracked": ThemeColor("system:teal"),
    "git.status.conflicted": ThemeColor("system:red"),
    "git.status.ignored": ThemeColor("system:tertiaryLabel"),
    "git.section.header": ThemeColor("system:secondaryLabel"),
    "git.diff.added.line": ThemeColor("#E6FFEC", "#12261A"),
    "git.diff.removed.line": ThemeColor("#FFEBE9", "#2D1517"),
    "git.diff.added.text": ThemeColor("#ABF2BC", "#1F5A30"),
    "git.diff.removed.text": ThemeColor("#FFC1C0", "#6B2228"),
    "git.diff.hunk": ThemeColor("#EAF2FB", "#1B2635"),
    "git.diff.gap": ThemeColor("system:secondaryLabel"),
    "git.diff.line_number": ThemeColor("system:tertiaryLabel"),
    "git.diff.text": ThemeColor("system:label"),
    "git.diff.unimportant.text": ThemeColor("system:secondaryLabel"),
    "git.diff.unimportant.mark": ThemeColor("#DCDCDC", "#454545"),
    "git.signature.good": ThemeColor("system:green"),
    "git.signature.unknown": ThemeColor("system:orange"),
    "git.signature.bad": ThemeColor("system:red"),
    "git.banner.info": ThemeColor("system:accent"),
    "git.banner.warning": ThemeColor("system:orange"),
    "git.banner.danger": ThemeColor("system:red"),
    "git.composer.ruler": ThemeColor("system:separator"),
    "git.composer.over_limit": ThemeColor("#FFD8A8", "#5A3A10"),
    "git.status_strip": ThemeColor("system:secondaryLabel"),
    "git.search.match": ThemeColor("#FFE58F", "#7A5C00"),
    // Fresh to old: warm to cool, light to faint.
    "git.blame.age1": ThemeColor("#F2994A", "#F2A65A"),
    "git.blame.age2": ThemeColor("#F2B84A", "#D9A441"),
    "git.blame.age3": ThemeColor("#E2C94F", "#B8A845"),
    "git.blame.age4": ThemeColor("#A8C96A", "#8FAE5C"),
    "git.blame.age5": ThemeColor("#6FB7A8", "#5E9D90"),
    "git.blame.age6": ThemeColor("#7A9CC9", "#64819F"),
    "git.blame.age7": ThemeColor("#9C9DB8", "#6E6F88"),
    "git.blame.age8": ThemeColor("#C4C4CC", "#4A4A55"),
    "git.blame.uncommitted": ThemeColor("#D64545", "#FF6B6B"),
  ]

  static let gitFonts: [String: ThemeFont] = [
    "git.history.subject": ThemeFont(family: "system", size: 13),
    "git.history.author": ThemeFont(family: "system", size: 11, monospacedDigits: true),
    "git.history.hash": ThemeFont(family: "system-mono", size: 11),
    "git.section.header": ThemeFont(family: "system", size: 12, weight: "semibold"),
    "git.diff.text": ThemeFont(family: "system-mono", size: 12),
    "git.composer.text": ThemeFont(family: "system-mono", size: 13),
    "git.status_strip": ThemeFont(family: "system", size: 11, monospacedDigits: true),
  ]
}
