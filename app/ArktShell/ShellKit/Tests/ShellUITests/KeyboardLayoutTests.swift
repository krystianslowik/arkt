import Carbon.HIToolbox
import Foundation
import Testing
@testable import ShellUI

/// Which characters a layout types only with Shift (#1068), on the layouts macOS ships.
@MainActor
@Suite struct KeyboardLayoutTests {
  private func layout(_ name: String) throws -> TISInputSource {
    let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(name)"] as CFDictionary
    let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
    return try #require(list?.first)
  }

  @Test(arguments: [
    ("US", ["!", "+", "\"", "?"], ["1", "=", "/", "a", ""]),
    ("German", ["!", "\"", "/"], ["1", "+", "#", "a"]),
    ("French", ["1", "?", "+"], ["!", "&", "a"]),
  ])
  func aKeyNeedsShiftByTheLayout(name: String, needed: [String], not: [String]) throws {
    let source = try layout(name)
    for key in needed { #expect(KeyboardLayout.needsShift(key, in: source), "\(key)") }
    for key in not { #expect(!KeyboardLayout.needsShift(key, in: source), "\(key)") }
    #expect(!KeyboardLayout.needsShift("!", in: nil), "a layout that does not say")
  }
}
