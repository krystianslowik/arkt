import Foundation
import Testing

/// A control's label, value and help are set on its cell too, with the `...WithCell` calls (#1114): VoiceOver gets the
/// cell, and a text set later on the control alone is lost, or an old one on the cell stays. The lint knows no types,
/// so a call on something else is let through by the receiver's name in `views`; a name that is not listed fails, and
/// belongs there only if it is no control. A call without a receiver is checked by the class around it.
///
/// Not seen: a class whose opening brace is on a later line, and a control that overrides `accessibilityValue()`
/// itself (`SettingsSwitch`) and can differ from its cell. `ControlNameTests` compares the two where it walks.
struct ControlTextLintTests {
  /// app/ArktShell/ShellKit/Sources/ShellUI, derived from this file's location:
  /// app/ArktShell/ShellKit/Tests/ShellUITests/ControlTextLintTests.swift
  static let shellUI = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Sources/ShellUI")

  /// The one place that makes the plain calls.
  static let helperFile = "NSControl+AXID.swift"

  /// Receivers that are no controls: windows, plain views, rows and elements. `editor` is a text view, `cell` is the
  /// cell itself, `header` the command bar's group header, a text field that is listed as itself, and `super` its
  /// override. `menu` is always an `NSMenu`, which has no cell: never give a pop-up button that name.
  static let views: Set<String> = [
    "panel",
    "window", "element", "stageElement", "row", "rowView", "tile", "bar", "list", "card", "details", "hintView",
    "editor", "emptyView", "checkbox", "header", "cell", "super", "menu", "progressBar",
  ]

  static let appKitControls: Set<String> = [
    "NSControl", "NSButton", "NSPopUpButton", "NSTextField", "NSSecureTextField", "NSSearchField", "NSImageView",
    "NSSlider", "NSSwitch", "NSSegmentedControl",
  ]

  /// Every class in `sources` with its superclass.
  static func superclasses(in sources: [String]) -> [String: String] {
    var found: [String: String] = [:]
    for source in sources {
      for match in source.matches(of: #/\bclass (\w+)(?:<[^>]*>)?\s*:\s*(\w+)/#) {
        found[String(match.1)] = String(match.2)
      }
    }
    return found
  }

  static func isControl(_ type: String, _ superclasses: [String: String]) -> Bool {
    var type = type, steps = 0
    while !appKitControls.contains(type) {
      guard let next = superclasses[type], steps < 20 else { return false }
      type = next
      steps += 1
    }
    return true
  }

  static func offendingLines(in source: String, superclasses: [String: String]) -> [String] {
    // Simple boundaries: by the default ones "button.set" is a single word.
    let plainCall = #/(?:(\w+)[?!]?(\.))?\bsetAccessibility(?:Label|Help|Value)\(/#.wordBoundaryKind(.simple)
    var offending: [String] = []
    var types: [(indent: Int, name: String)] = []
    for line in source.split(separator: "\n") {
      let indent = line.prefix { $0 == " " }.count
      let text = line.dropFirst(indent)
      if text.isEmpty || text.hasPrefix("//") { continue }
      types.removeAll { $0.indent >= indent && text != "{" }
      if let type = text.firstMatch(of: #/\b(?:class|struct|enum|actor|extension) (\w+)[^(]*\{\s*$/#) {
        types.append((indent, String(type.1)))
      }
      for call in text.matches(of: plainCall) {
        if call.range.lowerBound > text.startIndex, call.2 == nil,
           text[text.index(before: call.range.lowerBound)] == "." {
          offending.append(String(text))   // a receiver without a name: `views[0].`, `button(for: x).`
        } else if text[..<call.range.lowerBound].hasSuffix("func ") {
          continue
        } else if let receiver = call.1, receiver != "self" {
          if !views.contains(String(receiver)) { offending.append(String(text)) }
        } else if let type = types.last, isControl(type.name, superclasses) {
          offending.append(String(text))
        }
      }
    }
    return offending
  }

  @Test func matcherSeesAPlainCallOnAControl() {
    let superclasses = Self.superclasses(in: [
      "final class LinkButton: TitleButton {", "class TitleButton: NSButton {", "class Panel: NSView, Shown {",
    ])
    func lines(_ source: String) -> Int { Self.offendingLines(in: source, superclasses: superclasses).count }
    for line in ["closeButton.setAccessibilityLabel(\"Close\")", "overlay.splitButton.setAccessibilityHelp(help)",
                 "linkButton?.setAccessibilityValue(1)", "for b in buttons { b.setAccessibilityHelp(nil) }",
                 "buttons[0].setAccessibilityLabel(name)"] {
      #expect(lines(line) == 1, "\(line)")
    }
    for line in ["closeButton.setAccessibilityLabelWithCell(\"Close\")", "cell?.setAccessibilityLabel(name)",
                 "button.cell?.setAccessibilityHelp(help)", "window?.setAccessibilityLabel(title)",
                 "overlay.card.setAccessibilityLabel(title)", "// closeButton.setAccessibilityLabel(name)"] {
      #expect(lines(line) == 0, "\(line)")
    }
    for call in ["setAccessibilityLabel(title)", "self.setAccessibilityLabel(title)"] {
      let body = " {\n  init() {\n    \(call)\n  }\n}"
      #expect(lines("final class LinkButton: TitleButton" + body) == 1, "in a control: \(call)")
      #expect(lines("extension LinkButton" + body) == 1, "in a control's extension: \(call)")
      #expect(lines("final class Panel: NSView, Shown" + body) == 0, "in a view: \(call)")
      #expect(lines("final class LinkButton: TitleButton {\n}\nfinal class Panel: NSView" + body) == 0, "\(call)")
    }
  }

  @Test func everyControlsTextsReachItsCell() throws {
    let walker = try #require(FileManager.default.enumerator(at: Self.shellUI, includingPropertiesForKeys: nil))
    var sources: [String: String] = [:]
    for case let url as URL in walker where url.pathExtension == "swift" {
      sources[url.lastPathComponent] = try String(contentsOf: url, encoding: .utf8)
    }
    #expect(sources.count > 100, "the sources are found")
    let superclasses = Self.superclasses(in: Array(sources.values))
    #expect(Self.isControl("ArchiveLinkButton", superclasses), "the classes are found")
    var offending: [String: [String]] = [:]
    for (name, source) in sources where name != Self.helperFile {
      let lines = Self.offendingLines(in: source, superclasses: superclasses)
      if !lines.isEmpty { offending[name] = lines }
    }
    #expect(offending.isEmpty, "use the calls ending in WithCell: \(offending)")
  }
}
