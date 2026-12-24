import CoreGraphics
import Foundation
import Testing
@testable import ShellUI

/// The last Little Arkt size across launches (BH-142, #353).
@MainActor
struct LittleArktSizeStoreTests {
  private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let name = "arkt.little-size.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
  }

  @Test func theSizeIsReadBack() throws {
    try withDefaults { defaults in
      #expect(LittleArktSizeStore(defaults: defaults).load() == nil, "never resized")
      LittleArktSizeStore(defaults: defaults).save(CGSize(width: 612.5, height: 700))
      #expect(LittleArktSizeStore(defaults: defaults).load() == CGSize(width: 612.5, height: 700))
    }
  }

  @Test func aStoredSizeIsNeverBelowTheMinimumAndGarbageIsIgnored() throws {
    try withDefaults { defaults in
      let store = LittleArktSizeStore(defaults: defaults)
      store.save(CGSize(width: 20, height: 900))
      #expect(store.load() == CGSize(width: 360, height: 900))
      store.save(CGSize(width: -1, height: 900))
      #expect(store.load() == nil)
      store.save(CGSize(width: 500, height: Double.infinity))
      #expect(store.load() == nil)
      defaults.set("wide", forKey: LittleArktSizeStore.widthDefaultsKey)
      #expect(store.load() == nil)
    }
  }

  @Test func theEphemeralStoreKeepsNothing() {
    let store = LittleArktSizeStore.ephemeral()
    store.save(CGSize(width: 500, height: 500))
    #expect(store.load() == nil)
  }

  /// Window state, not a preference: Reset all settings leaves it.
  @Test func resetAllSettingsKeepsTheSize() throws {
    try withDefaults { defaults in
      LittleArktSizeStore(defaults: defaults).save(CGSize(width: 500, height: 500))
      AppSettings(defaults: defaults).resetToDefaults()
      #expect(LittleArktSizeStore(defaults: defaults).load() == CGSize(width: 500, height: 500))
    }
  }
}
