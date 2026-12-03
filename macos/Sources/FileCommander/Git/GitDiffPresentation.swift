import FCKit
import Foundation

/// What a diff view shows of a document: every line, or with View › Ignore Unimportant Differences the unimportant changes
/// hidden (spec 8.3). Every shown row keeps the row of the document it stands for, which is what staging acts on.
struct GitDiffPresentation: Equatable {
  /// The rows as shown.
  var lines: [GitDiffLine] = []
  /// For each shown row, the document's row it stands for.
  var rows: [Int] = []
  /// Per hunk, how many changed lines are hidden in it.
  var hidden: [Int: Int] = [:]

  static let unimportant: UInt8 = 1

  static func make(_ diff: GitDiff, hiding: Bool) -> GitDiffPresentation {
    let lines = diff.lines
    guard hiding, lines.contains(where: { $0.flags & unimportant != 0 && ($0.kind == .added || $0.kind == .removed) }) else {
      return GitDiffPresentation(lines: lines, rows: Array(lines.indices))
    }
    var out = GitDiffPresentation()
    out.lines.reserveCapacity(lines.count)
    out.rows.reserveCapacity(lines.count)
    func quiet(_ row: Int) -> Bool { lines[row].flags & unimportant != 0 }
    func emit(_ line: GitDiffLine, _ row: Int) {
      out.lines.append(line)
      out.rows.append(row)
    }
    func hide(_ row: Int, count: Int = 1) { out.hidden[lines[row].hunk, default: 0] += count }
    // An unimportant added line, alone or standing for its pair: a context row, with the removed line's number for a pair.
    func asContext(_ added: Int, removed: Int?) {
      var line = lines[added]
      line.kind = .context
      line.oldLine = removed.map { lines[$0].oldLine } ?? 0
      line.pair = -1
      line.runStart += line.markCount
      line.markCount = 0
      emit(line, added)
    }
    var index = 0
    while index < lines.count {
      guard lines[index].kind == .removed || lines[index].kind == .added else {
        emit(lines[index], index)
        index += 1
        continue
      }
      // A block: its removed rows, then its added rows (a "no newline" marker stays where it is).
      var removed: [Int] = [], added: [Int] = [], markers: [Int] = []
      while index < lines.count, [.removed, .added, .noNewline].contains(lines[index].kind) {
        switch lines[index].kind {
        case .removed: removed.append(index)
        case .added: added.append(index)
        default: markers.append(index)
        }
        index += 1
      }
      // Pairs whose both lines are unimportant become one context row; the block is cut there, so line numbers stay in order.
      var r = 0, a = 0
      func flush(upTo endR: Int, _ endA: Int) {
        for row in removed[r..<endR] {
          if quiet(row) { hide(row) } else { emit(lines[row], row) }
        }
        for row in added[a..<endA] {
          if quiet(row) {
            hide(row)
            asContext(row, removed: nil)
          } else {
            emit(lines[row], row)
          }
        }
        r = endR
        a = endA
      }
      for (k, row) in removed.enumerated() where k >= r {
        let partner = lines[row].pair
        guard partner >= 0, quiet(row), quiet(partner), let at = added[a...].firstIndex(of: partner) else { continue }
        flush(upTo: k, at)
        hide(row, count: 2)
        asContext(partner, removed: row)
        r = k + 1
        a = at + 1
      }
      flush(upTo: removed.count, added.count)
      for row in markers { emit(lines[row], row) }
    }
    // Pairs point at shown rows.
    var shown = [Int](repeating: -1, count: lines.count)
    for (i, row) in out.rows.enumerated() { shown[row] = i }
    for i in out.lines.indices where out.lines[i].pair >= 0 {
      let partner = out.lines[i].pair
      out.lines[i].pair = partner < shown.count ? shown[partner] : -1
    }
    return out
  }
}
