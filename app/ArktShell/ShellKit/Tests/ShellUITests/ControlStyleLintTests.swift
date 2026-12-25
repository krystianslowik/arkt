import Foundation
import Testing
@testable import ShellUI

/// Guards the one look of the controls (#1196, design/look-2027/README.md, "Every place"): ShellUI takes corners,
/// button heights and the order of buttons from `Theme/ControlStyle.swift` and `Theme/ButtonGroup.swift`. Built like
/// `CornerRadiusLintTests`, which keeps numbers out of the assignments themselves.
///
/// Each rule lists its exceptions by file with the number of lines they have, so a new line in a listed file fails too,
/// and a list shrinks when a file is converted.
struct ControlStyleLintTests {
  struct Rule: Sendable {
    let name: String
    let pattern: String
    /// Round shapes the design keeps, because the shape is the meaning; and shapes that are no control.
    var stays: [String: Int] = [:]
    /// Surfaces the next issues convert: B panels (#1197), C Settings, first run and command bar, D Library.
    var waits: [String: Int] = [:]
  }

  /// A corner drawn as a quarter circle; `ControlStyle.path(in:corner:)` draws the continuous one.
  static let circular = Rule(
    name: "circular corner", pattern: #"(NSBezierPath|CGPath)\(roundedRect|addRoundedRect|xRadius:"#,
    stays: ["Theme/ShadowPathLayer.swift": 1],                   // the shadow of a layer that is itself circular
    waits: ["Peek/PeekOverlayView.swift": 1, "Onboarding/OnboardingButtons.swift": 1,
            "Onboarding/OnboardingControls.swift": 2, "Onboarding/OnboardingStage.swift": 1])

  /// A stock button.
  static let bezel = Rule(
    name: "stock bezel",
    pattern: #"bezelStyle\s*=\s*\.(?!regularSquare|shadowlessSquare)|isBordered\s*=\s*true|isBezeled\s*=\s*true"#
      + #"|NSButton\(title: "[^"]"#)

  /// A corner with a value of its own.
  static let corner = Rule(
    name: "own corner",
    pattern: #"(let|var)\s+\w*([cC]orner|[rR]adius)\w*(:\s*CGFloat)?\s*=\s*[0-9]|corner:\s*[0-9]"#,
    stays: ["Sidebar/FavoriteSplitStack.swift": 1,                // the share of a small pictured card
            "LittleArkt/LittleArktTopBar.swift": 1,               // the color swatch of 10
            "Archive/ArchiveList.swift": 1,                       // the tint behind matching letters
            "Extensions/ExtensionsPanelModel.swift": 3,           // dot and insertion line; the panel waits for B
            "Window/SidebarRevealMotion.swift": 1,                // a shadow's blur
            "Peek/PeekLayout.swift": 1,                           // the grabber
            "Onboarding/Particles/ParticleFormationBuilder.swift": 1],
    waits: ["Sidebar/FolderPreviewView.swift": 1, "PageInfo/PageInfoModel.swift": 1,
            "ThemeCreator/ThemeCreatorControls.swift": 2, "SidebarBanner/SidebarBannerMotion.swift": 1,
            "CommandBar/CommandBarGeometry.swift": 2, "Import/ImportViewParts.swift": 1,
            "Downloads/DownloadsTokens.swift": 1])

  /// A button's height with a value of its own.
  static let height = Rule(
    name: "own button height",
    pattern: #"(let|var)\s+\w*([bB]utton|[pP]ill|[cC]hip|[kK]ey[cC]ap|[pP]opUp|[tT]ag|close|dismiss|audio|control)\w*"#
      + #"(?<![fF]ont)([hH]eight|[sS]ize)(:\s*(CGFloat|CGSize|NSSize))?\s*=\s*"#
      + #"(CGSize\(width: [0-9.]+, height: |NSSize\(width: [0-9.]+, height: )?[0-9]"#,
    stays: ["Peek/PeekLayout.swift": 1,                           // the three round Peek buttons
            "Sidebar/TabRowState.swift": 1,                       // the X on a Favorite tile, 16
            "SidebarBanner/SidebarBannerMotion.swift": 1,         // the X on the banner's corner, 18
            "Archive/ArchiveTokens.swift": 1])                    // the X in a chip, 16

  /// Half the height as the corner.
  static let capsule = Rule(
    name: "capsule",
    pattern: #"[cC]orner(Radius)?\s*[=:].*\w\s*/\s*2\b|ShellRadius\.pill\("#
      + #"|\bradius:.*\w\s*/\s*2\b|[rR]adius: CGFloat \{.*/ 2"#,
    stays: ["Sidebar/SidebarContainerView.swift": 1, "Sidebar/SidebarDropPreview.swift": 2,
            "Settings/SettingsControls.swift": 3, "PageLoading/LoadingEdgeView.swift": 1,
            "ThemeCreator/ThemeCreatorControls.swift": 7, "ThemeCreator/ThemePadView.swift": 2,
            "Import/ImportViewParts.swift": 2, "Downloads/DownloadProgressViews.swift": 3,
            "Downloads/LibraryButton.swift": 1, "Peek/PeekOverlayView.swift": 2,
            "TabSwitcher/TabSwitcherView.swift": 1, "Onboarding/OnboardingStage.swift": 2,
            "Onboarding/OnboardingStepView.swift": 1],
    waits: ["Onboarding/OnboardingButtons.swift": 2, "Onboarding/OnboardingControls.swift": 8])

  static let rules = [circular, bezel, corner, height, capsule]

  /// Files with two or more text buttons that are not one group.
  static let ungrouped: [String: String] = [
    "Settings/SettingsPanes.swift": "one button to a row",
    "Settings/SettingsPanes+Extensions.swift": "one button to a row",
    "Archive/ArchiveWindowController.swift": "footer, one at each end (D)",
    "Downloads/LibraryWindowController.swift": "footer, one at each end (D)",
    "Downloads/DownloadsPopoverView.swift": "popover footer, one at each end",
    "Extensions/ExtensionsPanelView.swift": "popover footer, and the empty state's one button",
    "Import/BrowserDataImportSheet.swift": "makes the buttons that ImportContentView groups",
  ]

  static func code(_ source: String) -> [String] {
    source.split(separator: "\n", omittingEmptySubsequences: false).map { line in
      let text = String(line)
      return text.range(of: "//").map { String(text[..<$0.lowerBound]) } ?? text
    }
  }

  static func matches(_ pattern: String, in source: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return ["bad pattern"] }
    return code(source).filter { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
      .map { $0.trimmingCharacters(in: .whitespaces) }
  }

  /// Every source file of ShellUI by its path, without the file that owns the values.
  static func sources() throws -> [String: String] {
    let prefix = CornerRadiusLintTests.root.path + "/"
    let walker = try #require(FileManager.default.enumerator(at: CornerRadiusLintTests.root,
                                                             includingPropertiesForKeys: nil))
    var result: [String: String] = [:]
    for case let url as URL in walker where url.pathExtension == "swift" {
      let path = url.standardizedFileURL.path.replacingOccurrences(of: prefix, with: "")
      if path != "Theme/ControlStyle.swift" { result[path] = try String(contentsOf: url, encoding: .utf8) }
    }
    return result
  }

  @Test(arguments: rules.indices) func viewsTakeTheirShapeFromControlStyle(_ index: Int) throws {
    let rule = Self.rules[index]
    let sources = try Self.sources()
    #expect(sources.count > 100)
    for (path, source) in sources {
      let found = Self.matches(rule.pattern, in: source)
      let allowed = (rule.stays[path] ?? 0) + (rule.waits[path] ?? 0)
      #expect(found.count == allowed, "\(rule.name) in \(path), \(allowed) allowed: \(found)")
    }
    for path in Array(rule.stays.keys) + Array(rule.waits.keys) { #expect(sources[path] != nil, "\(path) is gone") }
  }

  @Test func matchersSeeWhatTheyForbid() {
    #expect(Self.matches(Self.circular.pattern, in: "NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)").count == 1)
    #expect(Self.matches(Self.circular.pattern, in: "ControlStyle.bezier(in: r, corner: c)").isEmpty)
    #expect(Self.matches(Self.bezel.pattern, in: "button.bezelStyle = .push").count == 1)
    #expect(Self.matches(Self.bezel.pattern, in: "let b = NSButton(title: \"Import\", target: nil)").count == 1)
    #expect(Self.matches(Self.bezel.pattern, in: "bezelStyle = .regularSquare").isEmpty)
    #expect(Self.matches(Self.corner.pattern, in: "static let rowCorner: CGFloat = 9").count == 1)
    #expect(Self.matches(Self.corner.pattern, in: "static let rowCorner = ShellRadius.panelRow").isEmpty)
    #expect(Self.matches(Self.height.pattern, in: "static let buttonHeight: CGFloat = 26").count == 1)
    #expect(Self.matches(Self.height.pattern, in: "static let pillSize = CGSize(width: 30, height: 22)").count == 1)
    #expect(Self.matches(Self.height.pattern, in: "static let buttonHeight = ControlStyle.normal.height").isEmpty)
    for capsule in ["layer.cornerRadius = bounds.height / 2", "path(in: r, corner: Self.size / 2)",
                    "layer?.cornerRadius = Metrics.chipHeight / 2", "x.cornerRadius = ShellRadius.pill(height: h)"] {
      #expect(Self.matches(Self.capsule.pattern, in: capsule).count == 1, "\(capsule)")
    }
  }

  // MARK: The continuous curve

  /// The layers of `source` that get a corner but neither `cornerCurve` nor `ControlStyle.round`. A circle needs none.
  static func circularLayers(in source: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: #"(?:^|[\s{(])((?:[\w]+\??\.)*)cornerRadius = (.+)$"#) else {
      return ["bad pattern"]
    }
    let lines = code(source)
    let joined = lines.joined(separator: "\n")
    return lines.filter { line in
      guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
            let owner = Range(match.range(at: 1), in: line), let value = Range(match.range(at: 2), in: line) else {
        return false
      }
      let radius = line[value]
      if radius.contains("/ 2") || radius.contains("pill(") || radius.hasPrefix("0")
          || line.contains("let ") || line.contains("var ") {
        return false
      }
      return !joined.contains("\(line[owner])cornerCurve = .continuous")
    }.map { $0.trimmingCharacters(in: .whitespaces) }
  }

  /// Rings are no layers: `KeyboardFocusRingView` draws them with `ControlStyle.path`.
  static let curveExceptions: [String: Int] = [
    "Theme/KeyboardFocusRingView.swift": 3, "Archive/ArchiveControls.swift": 1, "Sidebar/FavoritesGridView.swift": 1,
    "Settings/SettingsGlyphs.swift": 2,                           // a dot and a line in a miniature
    "ThemeCreator/ThemeCreatorControls.swift": 1,                 // the ring around a round swatch
    "Extensions/ExtensionsPanelRow.swift": 1, "Extensions/ExtensionsPanelView.swift": 1,
    "Peek/PeekOverlayView.swift": 1,
    "Onboarding/OnboardingStage.swift": 7, "Onboarding/OnboardingThemeViews.swift": 6,
  ]

  @Test func layersUseTheContinuousCurve() throws {
    for (path, source) in try Self.sources() {
      let found = Self.circularLayers(in: source)
      #expect(found.count == Self.curveExceptions[path] ?? 0, "\(path): \(found)")
    }
    #expect(Self.circularLayers(in: "layer?.cornerRadius = ShellRadius.row").count == 1)
    #expect(Self.circularLayers(in: "layer?.cornerRadius = ShellRadius.row\nlayer?.cornerCurve = .continuous").isEmpty)
    #expect(Self.circularLayers(in: "dot.cornerRadius = size / 2").isEmpty)
  }

  // MARK: Order of buttons

  static func textButtons(in source: String) -> Int {
    matches(#"\b(ArchivePillButton|ArchiveLinkButton)\((style|frame)"#, in: source).count
  }

  static func isUngrouped(_ source: String) -> Bool {
    textButtons(in: source) >= 2 && !code(source).contains { $0.contains("ButtonGroup(") }
  }

  @Test func viewsWithTwoButtonsUseTheGroup() throws {
    let offending = Set(try Self.sources().filter { Self.isUngrouped($0.value) }.keys)
    #expect(offending == Set(Self.ungrouped.keys), "place them with ButtonGroup")
    let two = "ArchivePillButton(style: .neutral, title: a)\nArchivePillButton(style: .primary, title: b)"
    #expect(Self.isUngrouped(two))
    #expect(!Self.isUngrouped(two + "\nButtonGroup(cancel: a, action: b)"))
  }
}
