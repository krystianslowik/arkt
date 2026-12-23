import Foundation
import Testing
@testable import ShellUI

/// BH-196 (#404): after repeated manual link copies, Copy URL's shortcut is suggested once, and never to someone who
/// already uses it.
@MainActor
struct CopyLinkEducationTests {
  private func suite() -> UserDefaults {
    let name = "CopyLinkEducationTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test func theTipComesOnTheThirdManualCopyOnly() {
    let education = CopyLinkEducation.ephemeral()
    #expect(!education.recordManualCopy(hasKey: true))
    #expect(!education.recordManualCopy(hasKey: true))
    #expect(education.recordManualCopy(hasKey: true))
    #expect(!education.recordManualCopy(hasKey: true))
    #expect(!education.recordManualCopy(hasKey: true))
  }

  @Test func usingTheShortcutMeansTheTipNeverComes() {
    let education = CopyLinkEducation.ephemeral()
    education.recordShortcutUse()
    for _ in 0..<5 { #expect(!education.recordManualCopy(hasKey: true)) }
  }

  @Test func theTipIsRememberedAcrossLaunches() {
    let defaults = suite()
    let first = CopyLinkEducation(defaults: defaults, now: { Date(timeIntervalSince1970: 100) })
    _ = first.recordManualCopy(hasKey: true)
    _ = first.recordManualCopy(hasKey: true)
    #expect(first.recordManualCopy(hasKey: true))
    #expect(defaults.object(forKey: CopyLinkEducation.lastSeenDefaultsKey) as? Date == Date(timeIntervalSince1970: 100))

    let second = CopyLinkEducation(defaults: defaults)
    for _ in 0..<5 { #expect(!second.recordManualCopy(hasKey: true)) }
  }

  @Test func theCountSurvivesARelaunch() {
    let defaults = suite()
    let first = CopyLinkEducation(defaults: defaults)
    _ = first.recordManualCopy(hasKey: true)
    _ = first.recordManualCopy(hasKey: true)
    #expect(CopyLinkEducation(defaults: defaults).recordManualCopy(hasKey: true))
  }

  /// #1021: without a key there is nothing to suggest. The tip is not used up, so it can still come once there is one.
  @Test func withoutAKeyTheTipWaits() {
    let defaults = suite()
    let education = CopyLinkEducation(defaults: defaults)
    for _ in 0..<5 { #expect(!education.recordManualCopy(hasKey: false)) }
    #expect(defaults.object(forKey: CopyLinkEducation.lastSeenDefaultsKey) == nil)
    #expect(education.recordManualCopy(hasKey: true))
    #expect(!education.recordManualCopy(hasKey: true))
  }

  @Test func theTipNamesAReboundKey() throws {
    let key = try #require(ShortcutKeyText(ShortcutBinding(key: "y", modifiers: [.command, .option])))
    let toast = CopyLinkEducation.toast(for: key)
    #expect(toast.text == "Copy links faster by pressing \u{2325}\u{2318}Y")
    #expect(toast.spokenText == "Copy links faster by pressing Option-Command-Y")
  }

  @Test func theTipNamesTheShortcutAndSpellsItOut() throws {
    let key = try #require(ShortcutKeyText(ShortcutBinding(key: "c", modifiers: [.command, .shift])))
    let toast = CopyLinkEducation.toast(for: key)
    #expect(toast.text == "Copy links faster by pressing \u{21E7}\u{2318}C")
    #expect(toast.spokenText == "Copy links faster by pressing Shift-Command-C")
    #expect(toast.isPolite)
  }
}
