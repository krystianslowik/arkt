import AppKit
import Testing
import simd
@testable import ShellUI

/// The tour's first two tips name the commands' current keys (#1021), in the text, for VoiceOver and in both drawings.
@MainActor
struct TourKeysTests {
  private static func key(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> ShortcutKeyText? {
    ShortcutKeyText(ShortcutBinding(key: key, modifiers: modifiers))
  }

  static let all: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
  static let defaults = TourKeys(newTab: key("t"), openCommandBar: key("l"), archiveTab: key("w"))
  /// Four modifiers and the key with the longest name on its cap.
  static let longest = TourKeys(newTab: key(String(UnicodeScalar(NSInsertFunctionKey)!), all),
                                openCommandBar: key(" ", all), archiveTab: key("w", all))

  // MARK: Texts

  @Test func theDefaultKeysReadAsBefore() {
    let tips = OnboardingCopy.tips(keys: Self.defaults)
    #expect(tips.count == OnboardingStep.tipCount)
    #expect(tips[0].lede
            == "Press Command-T to search or type an address. Command-L edits the address of the current tab.")
    #expect(tips[0].keys == ["Command-T", "Command-L"])
    #expect(tips[0].stageLabel == "Command T, Command L")
    #expect(tips[1].lede == "Command-W closes a tab and keeps it in the Archive, so you can find it again.")
    #expect(tips[1].keys == ["Command-W"])
    #expect(tips[1].stageLabel == "Command W")
  }

  @Test func reboundKeysAreNamedInTheTextAndForVoiceOver() {
    let keys = TourKeys(newTab: Self.key("y", [.command, .shift]), openCommandBar: Self.key(","),
                        archiveTab: Self.key("k", [.command, .option]))
    let tips = OnboardingCopy.tips(keys: keys)
    #expect(tips[0].lede == "Press Shift-Command-Y to search or type an address. "
            + "Command-Comma edits the address of the current tab.")
    #expect(tips[0].stageLabel == "Shift Command Y, Command Comma")
    #expect(tips[1].lede == "Option-Command-K closes a tab and keeps it in the Archive, so you can find it again.")
    #expect(tips[1].stageLabel == "Option Command K")
  }

  @Test func aMissingKeyIsNotAskedFor() {
    let noNewTab = OnboardingCopy.tips(keys: TourKeys(openCommandBar: Self.key("l")))[0]
    #expect(noNewTab.lede == "Click New Tab in the sidebar to search or type an address. "
            + "Command-L edits the address of the current tab.")
    #expect(noNewTab.keys == ["Command-L"])
    #expect(noNewTab.stageLabel == "Command L")

    let noCommandBar = OnboardingCopy.tips(keys: TourKeys(newTab: Self.key("t")))[0]
    #expect(noCommandBar.lede == "Press Command-T to search or type an address.")
    #expect(noCommandBar.stageLabel == "Command T")

    let none = OnboardingCopy.tips(keys: TourKeys())
    #expect(none[0].lede == "Click New Tab in the sidebar to search or type an address.")
    #expect(none[1].lede == "Closing a tab keeps it in the Archive, so you can find it again.")
    for tip in none {
      #expect(tip.keys.isEmpty)
      #expect(tip.stageLabel == nil)
    }
  }

  /// Each key is emphasized at its own place, also when one's name is part of the other's.
  @Test func theTextEmphasizesEachKeyWhereItStands() {
    let keys = TourKeys(newTab: Self.key("t", [.command, .shift]), openCommandBar: Self.key("t"))
    let tip = OnboardingCopy.tips(keys: keys)[0]
    let label = BrandLabel(text: tip.lede, role: .lede, color: .black)
    label.emphasis = tip.keys
    label.emphasisColor = .red
    let text = label.attributedText
    var emphasized: [String] = []
    text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { color, range, _ in
      if color as? NSColor == .red { emphasized.append((text.string as NSString).substring(with: range)) }
    }
    #expect(emphasized == ["Shift-Command-T", "Command-T"])
  }

  // MARK: Keycap layout

  @Test func theDefaultCapsKeepTheirPlacesAndSize() {
    let pairs = TourCapLayout.tip1(Self.defaults, gap: 8, groupGap: 76, stageWidth: 560)
    #expect(pairs.scale == 1)
    #expect(pairs.caps.map(\.glyph) == ["\u{2318}", "T", "\u{2318}", "L"])
    #expect(pairs.caps.map(\.centre) == [-154, -74, 74, 154])
    let archive = TourCapLayout.tip2(Self.defaults, gap: 8, trailing: -48, stageWidth: 560)
    #expect(archive.scale == 1)
    #expect(archive.caps.map(\.centre) == [-164, -84])
  }

  @Test func theLongestShortcutsFitTheStage() {
    let pairs = TourCapLayout.tip1(Self.longest, gap: 8, groupGap: 76, stageWidth: 560)
    #expect(pairs.caps.count == 10)
    #expect(pairs.scale < 1 && pairs.scale > 0.5)
    #expect(pairs.minX >= -280.001 && pairs.maxX <= 280.001)
    let archive = TourCapLayout.tip2(Self.longest, gap: 8, trailing: -48, stageWidth: 560)
    #expect(archive.caps.count == 5)
    #expect(archive.minX >= -280.001 && archive.maxX <= -47.999, "left of the stream")
    for layout in [pairs, archive] {
      for (left, right) in zip(layout.caps, layout.caps.dropFirst()) {
        #expect(right.centre - left.centre >= TourCapLayout.capSize * layout.scale, "caps do not overlap")
      }
    }
  }

  @Test func aCommandWithoutAKeyHasNoCaps() {
    let one = TourCapLayout.tip1(TourKeys(openCommandBar: Self.key("l")), gap: 8, groupGap: 76, stageWidth: 560)
    #expect(one.caps.map(\.glyph) == ["\u{2318}", "L"])
    #expect(one.caps.map(\.centre) == [-40, 40], "centred on its own")
    #expect(TourCapLayout.tip1(TourKeys(), gap: 8, groupGap: 76, stageWidth: 560).caps.isEmpty)
    #expect(TourCapLayout.tip2(TourKeys(), gap: 8, trailing: -48, stageWidth: 560).caps.isEmpty)
  }

  // MARK: Drawings

  /// The keycap layers of the Core Animation stage, in stage coordinates.
  private static func caps(tip: Int, keys: TourKeys) -> [CALayer] {
    let stage = CGRect(x: 280, y: 90, width: 560, height: 236)
    let root = TourDrawing.layer(tip: tip, in: stage, keys: keys, appearance: OnboardingAppearance(flavor: .light),
                                 scale: 2)
    return (root.sublayers ?? []).filter { $0.name == TourDrawing.keyCapName }
  }

  @Test func theDrawingHasACapPerKeyInsideTheStage() {
    for (tip, count) in [(1, 10), (2, 5)] {
      let caps = Self.caps(tip: tip, keys: Self.longest)
      #expect(caps.count == count)
      for cap in caps {
        #expect(cap.frame.minX >= -0.001 && cap.frame.maxX <= 560.001)
        // The name is centred and its position is the text's leading edge, so a positive one fits on both sides.
        for label in cap.sublayers ?? [] { #expect(label.position.x > 0, "the name fits its cap") }
      }
    }
    #expect(Self.caps(tip: 1, keys: Self.defaults).map(\.frame.width) == [72, 72, 72, 72])
    #expect(Self.caps(tip: 1, keys: TourKeys()).isEmpty)
    #expect(Self.caps(tip: 2, keys: TourKeys()).isEmpty)
  }

  /// The particle stage: the lanes that make the caps stay inside the stage for the longest shortcut, and follow keys.
  @Test func theParticlesFollowTheKeysInsideTheStage() {
    let stage = CGRect(x: 280, y: 90, width: 560, height: 236)
    func targets(_ tip: Int, _ keys: TourKeys) -> [ParticleTarget] {
      var input = ParticleFormationTests.input()
      input.tourKeys = keys
      return ParticleFormationBuilder(input: input).build(.tour(tip: tip, stage: stage))
    }
    for (tip, lanes) in [(1, 11), (2, 8)] {
      let long = targets(tip, Self.longest)
      for (index, target) in long.enumerated() where ParticleFormationBuilder.lane(index) < lanes {
        #expect(target.target.x >= Float(stage.minX) - 1 && target.target.x <= Float(stage.maxX) + 1)
      }
      let short = targets(tip, Self.defaults).map(\.target.x)
      #expect(long.map(\.target.x) != short)
      #expect(targets(tip, TourKeys()).map(\.target.x) != short)
    }
  }

  /// The default caps of the particle stage, where they were before they followed the keys: each cap's particles are
  /// centred on its place and no farther out than its outline.
  @Test func theDefaultParticleCapsKeepTheirPlaces() {
    let stage = CGRect(x: 280, y: 90, width: 560, height: 236)
    for (tip, lanes, centres) in [(1, 11, [-162, -78, 78, 162] as [Float]), (2, 8, [-212, -128])] {
      var input = ParticleFormationTests.input()
      input.tourKeys = Self.defaults
      let targets = ParticleFormationBuilder(input: input).build(.tour(tip: tip, stage: stage)).enumerated()
        .filter { ParticleFormationBuilder.lane($0.offset) < lanes }
        .map { SIMD2($0.element.target.x - Float(stage.midX), $0.element.target.y - Float(stage.midY)) }
      for centre in centres {
        let cap = targets.filter { abs($0.x - centre) <= 42 }
        let xs = cap.map(\.x), ys = cap.map(\.y)
        #expect(abs((xs.min() ?? 0) - (centre - 36)) < 3 && abs((xs.max() ?? 0) - (centre + 36)) < 3)
        #expect(abs((ys.min() ?? 0) + 36) < 3 && abs((ys.max() ?? 0) - 36) < 5, "the bottom edge is heavier")
      }
      #expect(targets.allSatisfy { target in centres.contains { abs(target.x - $0) <= 42 } }, "no cap elsewhere")
    }
  }
}
