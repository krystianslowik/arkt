import EngineAPI
import Foundation

/// Where a typed text occurs in a name, to mark it. The name is folded letter by letter, because a folded one can be
/// longer ("\u{E6}" is "ae"): a match in a part of a letter marks the whole letter.
struct SearchMatch {
  private let text: String
  private var folded: [UInt8] = []
  /// For each byte of `folded`, the letter it came from.
  private var letters: [String.Index] = []

  init(in text: String) {
    self.text = text
    let bytes = text.utf8
    var index = text.startIndex
    while index < text.endIndex {
      let byte = bytes[index], next = bytes.index(after: index)
      // An ASCII byte before another one, or at the end, is a letter of its own and only its case is folded. CR LF is
      // one letter, and what follows in another script can be a mark on this one.
      let following = next < text.endIndex ? bytes[next] : 0
      if byte < 0x80, following < 0x80, !(byte == 0x0D && following == 0x0A) {
        folded.append((0x41...0x5A).contains(byte) ? byte | 0x20 : byte)
        letters.append(index)
        index = next
      } else {
        for byte in SearchText.fold(String(text[index])).utf8 {
          folded.append(byte)
          letters.append(index)
        }
        index = text.index(after: index)
      }
    }
  }

  /// The occurrences of `needle` from the start on, none over another.
  func ranges(of needle: String) -> [Range<String.Index>] {
    let needle = Array(SearchText.fold(needle).utf8)
    var found: [Range<String.Index>] = []
    var from = 0
    while let at = next(needle, from: from) {
      let range = range(at, needle.count)
      found.append(range)
      from = at + needle.count
      while from < letters.count, letters[from] < range.upperBound { from += 1 }
    }
    return found
  }

  /// The first occurrence of `needle` that begins with a letter for which `isStart` is true.
  func first(_ needle: String, where isStart: (String.Index) -> Bool) -> Range<String.Index>? {
    let needle = Array(SearchText.fold(needle).utf8)
    var from = 0
    while let at = next(needle, from: from) {
      if at == 0 || letters[at - 1] != letters[at], isStart(letters[at]) { return range(at, needle.count) }
      from = at + 1
    }
    return nil
  }

  private func next(_ needle: [UInt8], from: Int) -> Int? {
    guard !needle.isEmpty, from + needle.count <= folded.count else { return nil }
    return (from...(folded.count - needle.count)).first { folded[$0..<($0 + needle.count)].elementsEqual(needle) }
  }

  private func range(_ at: Int, _ count: Int) -> Range<String.Index> {
    letters[at]..<text.index(after: letters[at + count - 1])
  }
}
