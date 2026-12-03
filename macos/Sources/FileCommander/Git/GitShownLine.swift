import FCKit
import Foundation

/// A run of a line as drawn: UTF-16 offsets of the shown text, half open.
struct GitShownRun: Hashable {
  var start: Int32
  var end: Int32
  var kind: UInt8
  var flags: UInt8
}

/// A diff line as drawn: its text with tabs expanded and invisible characters made visible (exactly what
/// `GitDiffLinesView.visible(_:)` gives), and its change marks and syntax runs mapped into that text.
struct GitShownLine: Hashable {
  var text: String
  var marks: [GitShownRun] = []
  var syntax: [GitShownRun] = []
}

/// Builds shown lines. One walk over a line's UTF-8 writes the shown text and, for a line that is not plain ASCII, a table
/// from each byte to the UTF-16 offset of its character in the shown text; the engine's runs, which count bytes, are mapped
/// through it. A boundary inside a character moves back to the character's start; one past the end stops at the end.
struct GitLineBuilder {
  private var map: [Int32] = []
  private var out: [UInt8] = []

  private static let carriageReturn = Array("␍".utf8)
  private static let open = Array("⟨".utf8), close = Array("⟩".utf8)
  private static let hexUpper = Array("0123456789ABCDEF".utf8), hexLower = Array("0123456789abcdef".utf8)

  mutating func build(_ text: String, marks: ArraySlice<GitDiffRun> = [], syntax: ArraySlice<GitDiffRun> = []) -> GitShownLine {
    var text = text
    text.makeContiguousUTF8()
    let built: GitShownLine? = text.utf8.withContiguousStorageIfAvailable { bytes -> GitShownLine? in
      let n = bytes.count
      // Printable ASCII is drawn as it is, and its byte offsets are its UTF-16 offsets.
      if !bytes.contains(where: { $0 < 0x20 || $0 >= 0x80 }) { return nil }
      map.removeAll(keepingCapacity: true)
      map.reserveCapacity(n + 1)
      out.removeAll(keepingCapacity: true)
      out.reserveCapacity(n + 16)
      var i = 0, column = 0
      var u: Int32 = 0
      while i < n {
        let b = bytes[i]
        if b < 0x80 {
          map.append(u)
          i += 1
          if b == 0x09 {
            let spaces = 4 - column % 4
            for _ in 0..<spaces { out.append(0x20) }
            u += Int32(spaces)
            column += spaces
            continue
          }
          if b == 0x0D {
            out.append(contentsOf: Self.carriageReturn)
            u += 1
          } else if b < 0x20 {
            // ⟨hex⟩ in lower case without padding, as visible(_:) writes it.
            out.append(contentsOf: Self.open)
            if b >= 0x10 {
              out.append(Self.hexLower[Int(b >> 4)])
              u += 1
            }
            out.append(Self.hexLower[Int(b & 0xF)])
            out.append(contentsOf: Self.close)
            u += 3
          } else {
            out.append(b)
            u += 1
          }
          column += 1
          continue
        }
        // A character of several bytes; a Swift string is valid UTF-8, so its first byte gives its length.
        let length = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : 2
        let end = min(n, i + length)
        var value = UInt32(b) & (length == 4 ? 0x07 : length == 3 ? 0x0F : 0x1F)
        for k in (i + 1)..<end { value = value << 6 | UInt32(bytes[k] & 0x3F) }
        for _ in i..<end { map.append(u) }
        switch value {
        case 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF:
          // ⟨U+XXXX⟩ in upper case; these all have four hex digits.
          out.append(contentsOf: Self.open)
          out.append(0x55)
          out.append(0x2B)
          for shift in stride(from: 12, through: 0, by: -4) { out.append(Self.hexUpper[Int(value >> UInt32(shift) & 0xF)]) }
          out.append(contentsOf: Self.close)
          u += 8
        default:
          for k in i..<end { out.append(bytes[k]) }
          u += length == 4 ? 2 : 1
        }
        column += 1
        i = end
      }
      map.append(u)
      return GitShownLine(text: String(decoding: out, as: UTF8.self), marks: mapped(marks, n), syntax: mapped(syntax, n))
    } ?? nil
    if let built { return built }
    let n = text.utf8.count
    return GitShownLine(text: text, marks: Self.identity(marks, n), syntax: Self.identity(syntax, n))
  }

  private func mapped(_ runs: ArraySlice<GitDiffRun>, _ n: Int) -> [GitShownRun] {
    guard !runs.isEmpty else { return [] }
    var result: [GitShownRun] = []
    result.reserveCapacity(runs.count)
    for run in runs {
      let s = min(Int(run.start), n), e = min(Int(run.start) + Int(run.length), n)
      let a = map[s], b = map[e]
      if b > a { result.append(GitShownRun(start: a, end: b, kind: run.kind, flags: run.flags)) }
    }
    return result
  }

  private static func identity(_ runs: ArraySlice<GitDiffRun>, _ n: Int) -> [GitShownRun] {
    guard !runs.isEmpty else { return [] }
    var result: [GitShownRun] = []
    result.reserveCapacity(runs.count)
    for run in runs {
      let s = min(Int(run.start), n), e = min(Int(run.start) + Int(run.length), n)
      if e > s { result.append(GitShownRun(start: Int32(s), end: Int32(e), kind: run.kind, flags: run.flags)) }
    }
    return result
  }
}
