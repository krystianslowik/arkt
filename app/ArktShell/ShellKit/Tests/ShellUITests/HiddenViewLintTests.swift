import Foundation
import Testing

/// The shell takes a view out of what VoiceOver reaches with `hideFromAccessibility()` (#1094). AppKit offers a control
/// through its cell, so `label.setAccessibilityElement(false)` leaves the label's text readable. Let through: a cell
/// switched off alone (a button that comes back), and a view that switches itself off without naming a receiver.
/// The helper is internal to ShellUI: make it public when another target needs it.
struct HiddenViewLintTests {
  /// app/ArktShell/ShellKit, derived from this file's location:
  /// app/ArktShell/ShellKit/Tests/ShellUITests/HiddenViewLintTests.swift
  static let shellKit = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  /// Every ShellKit target and the app.
  static let roots = [shellKit.appending(path: "Sources"), shellKit.deletingLastPathComponent().appending(path: "App")]

  static let pattern = #"(?<!\bcell)(?<!\bcell[?!])\.setAccessibilityElement\(\s*false\s*\)"#

  static func offendingLines(in source: String) -> [String] {
    source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { line in
      !line.hasPrefix("//") && line.range(of: pattern, options: .regularExpression) != nil
    }
  }

  @Test func matcherSeesOnlyAViewSwitchedOffFromOutside() {
    for line in ["label.setAccessibilityElement(false)", "darkLabel?.setAccessibilityElement(false)",
                 "for view in views { view.setAccessibilityElement(false) }", "self.setAccessibilityElement( false )"] {
      #expect(Self.offendingLines(in: line).count == 1, "\(line)")
    }
    for line in ["label.hideFromAccessibility()", "button.cell?.setAccessibilityElement(false)",
                 "button.cell!.setAccessibilityElement(false)", "cell.setAccessibilityElement(false)",
                 "setAccessibilityElement(false)", "label.setAccessibilityElement(true)",
                 "view.setAccessibilityElement(shown)", "// label.setAccessibilityElement(false)"] {
      #expect(Self.offendingLines(in: line).isEmpty, "\(line)")
    }
  }

  @Test(arguments: roots)
  func noViewIsSwitchedOffWithoutItsCell(root: URL) throws {
    let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    var files = 0
    var offending: [String: [String]] = [:]
    for case let url as URL in walker where url.pathExtension == "swift" {
      files += 1
      let lines = Self.offendingLines(in: try String(contentsOf: url, encoding: .utf8))
      if !lines.isEmpty { offending[url.lastPathComponent] = lines }
    }
    #expect(files > 10, "the sources are found")
    #expect(offending.isEmpty, "use hideFromAccessibility(): \(offending)")
  }
}
