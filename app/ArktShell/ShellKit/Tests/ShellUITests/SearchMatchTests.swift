import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing

@testable import ShellUI

/// `SearchMatch` takes plain letters without folding each alone. What it marks is what folding letter by letter marks.
struct SearchMatchTests {
  /// The rule, written plainly: every letter folded by itself.
  private struct LetterByLetter {
    let text: String
    var folded: [UInt8] = []
    var letters: [String.Index] = []

    init(in text: String) {
      self.text = text
      for index in text.indices {
        for byte in SearchText.fold(String(text[index])).utf8 {
          folded.append(byte)
          letters.append(index)
        }
      }
    }

    private func found(_ needle: String) -> [Int] {
      let needle = Array(SearchText.fold(needle).utf8)
      guard !needle.isEmpty, needle.count <= folded.count else { return [] }
      return (0...(folded.count - needle.count)).filter { Array(folded[$0..<($0 + needle.count)]) == needle }
    }

    private func range(_ at: Int, _ needle: String) -> Range<String.Index> {
      letters[at]..<text.index(after: letters[at + SearchText.fold(needle).utf8.count - 1])
    }

    func ranges(of needle: String) -> [Range<String.Index>] {
      var ranges: [Range<String.Index>] = []
      for at in found(needle) where letters[at] >= ranges.last?.upperBound ?? text.startIndex {
        ranges.append(range(at, needle))
      }
      return ranges
    }

    func first(_ needle: String) -> Range<String.Index>? {
      found(needle).first { $0 == 0 || letters[$0 - 1] != letters[$0] }.map { range($0, needle) }
    }
  }

  /// Plain letters, the letters of `SearchText`, marks (alone, after a plain letter and after CR LF), signs that join
  /// with a plain letter before or after them, emoji made of several, and other scripts.
  private static let pieces = [
    "a", "B", "z", "Z", "e", "s", "ss", "l", "7", "#", "*", " ", "-", ".", "@", "[", "`", "{", "\u{0}", "\u{7F}", "\t",
    "\r", "\n", "\r\n", "\u{142}", "\u{141}", "\u{DF}", "\u{1E9E}", "\u{E6}", "\u{F8}", "\u{131}", "\u{130}", "\u{E9}",
    "\u{301}", "\u{308}\u{323}", "e\u{301}", "\u{20E3}", "\u{FE0F}", "\u{200D}", "\u{200B}", "\u{600}", "\u{FB01}",
    "\u{FF21}", "\u{1F600}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\u{1F44D}\u{1F3FD}", "\u{1F1F5}\u{1F1F1}",
    "1\u{FE0F}\u{20E3}", "\u{4F1A}\u{8BAE}", "\u{30AB}\u{3099}", "\u{1100}\u{1161}", "\u{D55C}", "\u{416}",
    "\u{645}\u{644}", "\u{5D0}", "\u{3A3}", "\u{3C2}", "\u{915}\u{94D}\u{937}", "\u{E17}\u{E35}\u{E48}",
  ]

  private func check(_ title: String, _ needles: [String]) {
    let match = SearchMatch(in: title), rule = LetterByLetter(in: title)
    for needle in needles {
      let what: Comment = "\(needle.debugDescription) in \(title.debugDescription)"
      #expect(match.ranges(of: needle) == rule.ranges(of: needle), what)
      #expect(match.first(needle) { _ in true } == rule.first(needle), what)
    }
  }

  @Test func everyPairAndTripleIsMarkedAsLetterByLetter() {
    for first in Self.pieces {
      for second in Self.pieces {
        check(first + second, [first, second, first + second, "a", "s", "e", "\n", "\r"])
        check("a" + first + second + "b", [first, second, first + second, "a", "b", "s"])
      }
    }
  }

  @Test func longMixedTitlesAreMarkedAsLetterByLetter() {
    var seed: UInt64 = 7
    func random(_ count: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int(seed >> 33) % count
    }
    for _ in 0..<3_000 {
      let parts = (0..<(1 + random(16))).map { _ in Self.pieces[random(Self.pieces.count)] }
      let start = random(parts.count), end = start + 1 + random(parts.count - start)
      let needles = [parts[start..<end].joined(), Self.pieces[random(Self.pieces.count)]]
      check(parts.joined(), needles)
      // A title that came from AppKit or the engine as an `NSString`, stored as UTF-16.
      check(NSMutableString(string: parts.joined()) as String, needles)
    }
  }

  /// The command bar marks each row's title on every keystroke. Counted in instructions, so no clock decides.
  @Test(.enabled(if: ThreadInstructions.now() > 0, "this machine does not count instructions"))
  func aPlainTitleCostsAFractionOfFoldingEachLetter() {
    let title = String(repeating: "Quarterly planning and a very long tail of words ", count: 4)
    func cost(_ body: () -> Void) -> UInt64 {
      body()                                                      // the first call also loads what it needs
      let start = ThreadInstructions.now()
      for _ in 0..<20 { body() }
      return ThreadInstructions.now() - start
    }
    let match = cost { _ = SearchMatch(in: title) }, rule = cost { _ = LetterByLetter(in: title) }
    print("searchmatch.cost instructions=\(match / 20) letterByLetter=\(rule / 20)")
    #expect(match * 2 < rule)
  }
}
