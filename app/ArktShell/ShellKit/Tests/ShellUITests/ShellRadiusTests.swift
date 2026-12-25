import CoreGraphics
import Foundation
import Testing
@testable import ShellUI

/// The chrome's corner radius scale (#620, values of design/look-2027/README.md since #1196). A change here is a
/// visible change and needs screenshots.
@MainActor
struct ShellRadiusTests {
  @Test func scaleValuesArePinned() {
    #expect(ShellRadius.small == 6)
    #expect(ShellRadius.control == 8)
    #expect(ShellRadius.panelRow == 10)
    #expect(ShellRadius.row == 11)
    #expect(ShellRadius.field == 12)
    #expect(ShellRadius.tile == 12)
    #expect(ShellRadius.bar == 12)
    #expect(ShellRadius.card == 10)
    #expect(ShellRadius.popover == 16)
    #expect(ShellRadius.sheet == 14)
    #expect(ShellRadius.pill(height: 24) == 12)
  }

  @Test func rowShapedFillsFollowTheirHeight() {
    #expect(SidebarMetrics.rowCornerRadius == ShellRadius.row)
    #expect(SidebarMetrics.urlBarCornerRadius == ShellRadius.row)
    #expect(SidebarDropCanvas.slotCornerRadius == ControlStyle.corner(height: 30))
    #expect(SettingsMetrics.rowRadius == ShellRadius.panelRow)
    #expect(SettingsMetrics.paneItemRadius == ControlStyle.groupCorner)
    #expect(FolderPreviewView.rowCornerRadius == ShellRadius.panelRow)
    #expect(TabSwitcherView.rowCornerRadius == ShellRadius.panelRow)
    #expect(DownloadsMetrics.rowCorner == ShellRadius.panelRow)
    #expect(ExtensionsPanelMetrics.rowCorner == ShellRadius.panelRow)
    #expect(FavoritesLayout.tileCornerRadius == ShellRadius.bar)
  }

  @Test func controlsAndFieldsFollowTheirHeight() {
    #expect(DialogMetrics.inputRadius == ShellRadius.control)
    #expect(EditPinMetrics.fieldRadius == ShellRadius.control)
    #expect(LittleArktSegmentButton.cornerRadius == ShellRadius.control)
    #expect(ThemeCreatorMetrics.buttonRadius == ShellRadius.small)
    #expect(PageInfoMetrics.badgeCorner == ControlStyle.corner(height: PageInfoMetrics.badge))
    #expect(StatusPillGeometry.cornerRadius == ControlStyle.corner(height: StatusPillGeometry.height))
  }

  @Test func chipsTagsAndMarksTakeTheSmallCorner() {
    #expect(ArchiveMetrics.chipRadius == ShellRadius.small)
    #expect(SettingsMetrics.tagRadius == ShellRadius.small)
    #expect(SettingsMetrics.swatchRadius == ShellRadius.small)
    #expect(TodayClearButton.cornerRadius == ShellRadius.small)
    #expect(LittleArktLookupTagView.cornerRadius == ShellRadius.small)
  }

  @Test func recessedFieldsFollowTheFieldToken() {
    #expect(SettingsMetrics.groupRadius == ShellRadius.field)
    #expect(ArchiveMetrics.listRadius == ShellRadius.field)
    #expect(ArchiveMetrics.bannerRadius == ShellRadius.field)
  }

  @Test func cardsPanelsAndSheetsFollowTheirTokens() {
    #expect(ShellMetrics.standard.cardCornerRadius == ShellRadius.card)
    #expect(TabSwitcherView.cornerRadius == ShellRadius.popover)
    #expect(EditPinMetrics.cornerRadius == ShellRadius.popover)
    #expect(DialogMetrics.panelCornerRadius == ShellRadius.popover)
    #expect(DialogMetrics.sheetCornerRadius == ShellRadius.sheet)
    #expect(DialogMetrics.alertCornerRadius == ShellRadius.sheet)
  }

  /// The 36 bars, toasts of any height and Little Arkt's window.
  @Test func barsShareOneCorner() {
    #expect(ZoomPillLayout.cornerRadius == ShellRadius.bar)
    #expect(FindBarLayout.cornerRadius == ShellRadius.bar)
    #expect(ToastView.cornerRadius == ShellRadius.bar)
    #expect(LittleArktGeometry.cornerRadius == ShellRadius.bar)
    #expect(LittleArktLayout.cornerRadius == ShellRadius.bar)
  }

  /// The segment's plate is one gap smaller than its track, so the two curves run parallel.
  @Test func segmentPlateRunsParallelToItsTrack() {
    #expect(SettingsMetrics.segmentedRadius - SettingsMetrics.segmentedPlateRadius == SettingsMetrics.segmentedInset)
  }

  /// Radii that fit no role keep their own names; their values are the literals they replaced (#620).
  @Test func surfaceRadiiArePinned() {
    #expect(PeekLayout.grabberRadius == 3)
    #expect(CommandBarGeometry.rowRadius == 8)
    #expect(CommandBarGeometry.cornerRadius == 14)
    #expect(ExtensionsPanelMetrics.dotRadius == 4)
    #expect(ExtensionsPanelMetrics.insertionLineRadius == 1)
    #expect(ImportCheckbox.cornerRadius == 4.5)
  }
}

/// A regression guard (#620): ShellUI sets a corner radius from a named constant (the `ShellRadius` scale or a
/// surface's metric enum), never from a number written at the assignment. `cornerRadius = 0` (square) is let through.
struct CornerRadiusLintTests {
  /// app/ArktShell/ShellKit/Sources/ShellUI, derived from this file's location:
  /// app/ArktShell/ShellKit/Tests/ShellUITests/ShellRadiusTests.swift
  static let root = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Sources/ShellUI")

  static let pattern = #"cornerRadius\s*=\s*(?!0(?![0-9.]))[0-9.]"#
  /// Onboarding artwork: fixed-scale miniatures whose every frame and radius is part of the drawing, not chrome.
  static let exempt = ["Onboarding/OnboardingStage.swift", "Onboarding/OnboardingThemeViews.swift"]

  static func literalAssignments(in source: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    return source.split(separator: "\n", omittingEmptySubsequences: false).compactMap { line in
      let text = String(line)
      let range = NSRange(text.startIndex..., in: text)
      return regex.firstMatch(in: text, range: range) != nil ? text.trimmingCharacters(in: .whitespaces) : nil
    }
  }

  static func offendingLines() throws -> [String: [String]] {
    var result: [String: [String]] = [:]
    let prefix = root.path + "/"
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [:] }
    for case let url as URL in walker where url.pathExtension == "swift" {
      let path = url.standardizedFileURL.path.replacingOccurrences(of: prefix, with: "")
      guard !exempt.contains(path) else { continue }
      let lines = literalAssignments(in: try String(contentsOf: url, encoding: .utf8))
      guard !lines.isEmpty else { continue }
      result[path] = lines
    }
    return result
  }

  @Test func matcherSeesLiteralAssignments() {
    #expect(Self.literalAssignments(in: "layer?.cornerRadius = 12").count == 1)
    #expect(Self.literalAssignments(in: "tile.cornerRadius=4.5").count == 1)
    #expect(Self.literalAssignments(in: "gradient.cornerRadius = 14 * s").count == 1)
    #expect(Self.literalAssignments(in: "dot.cornerRadius = 0").isEmpty)
    #expect(Self.literalAssignments(in: "dot.cornerRadius = 0.5").count == 1)
    #expect(Self.literalAssignments(in: "layer?.cornerRadius = ShellRadius.row").isEmpty)
    #expect(Self.literalAssignments(in: "static let cornerRadius: CGFloat = 12").isEmpty)
    #expect(Self.literalAssignments(in: "mask.cornerRadius = cornerRadius").isEmpty)
  }

  @Test func sourcesAreFound() {
    #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: "Theme/ShellTokens.swift").path))
    for path in Self.exempt {
      #expect(FileManager.default.fileExists(atPath: Self.root.appending(path: path).path), "\(path)")
    }
  }

  @Test func noCornerRadiusIsALiteral() throws {
    let offending = try Self.offendingLines()
    #expect(offending.isEmpty, "use ShellRadius or a metric enum constant: \(offending)")
  }
}
