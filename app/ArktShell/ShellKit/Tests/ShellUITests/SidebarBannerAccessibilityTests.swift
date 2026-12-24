import AppKit
import Testing
@testable import ShellUI

/// What VoiceOver finds in the sidebar banner. It draws its text in two labels, one per look (#1038), and says it once.
@MainActor
struct SidebarBannerAccessibilityTests {
  /// Everything a client reaches from `root`, following each element's own list.
  private func listed(under root: any NSAccessibilityProtocol) -> [any NSAccessibilityProtocol] {
    (root.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
      .flatMap { [$0] + listed(under: $0) }
  }

  @Test(arguments: [SidebarNotice.update(version: "1.4.2"), .announcement(id: "a", title: "News", body: "Text")],
        [ThemeFlavor.light, .dark])
  func theTextIsSaidOnceByTheBannerItself(notice: SidebarNotice, flavor: ThemeFlavor) {
    _ = NSApplication.shared
    let banner = SidebarBannerView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
    banner.setNotice(notice)
    banner.isHidden = false
    banner.flavor = flavor
    banner.layoutSubtreeIfNeeded()
    let found = listed(under: banner)
    #expect(found.contains { $0.accessibilityIdentifier() == AXID.SidebarBanner.dismiss }, "the walk finds the buttons")
    #expect(found.filter { $0.accessibilityRole() == .staticText }.isEmpty)
    #expect(banner.accessibilityLabel() == notice.title)
  }

  /// A failed save (#1069) shows its whole title at every sidebar width: on two lines, in the smallest window without
  /// the chevron. A notice that takes its place is one line again.
  @Test(arguments: [ShellMetrics.standard.sidebarMinWidth, 180, 240, ShellMetrics.standard.sidebarMaxWidth])
  func aFailedSaveIsNeverCut(sidebarWidth: CGFloat) {
    _ = NSApplication.shared
    let row = NSRect(x: 0, y: 0, width: sidebarWidth - 2 * SidebarMetrics.horizontalPadding,
                     height: SidebarBannerMetrics.rowHeight)
    let banner = SidebarBannerView(frame: SidebarBannerView.frame(forRow: row))
    banner.setNotice(.saveFailure)
    banner.layoutSubtreeIfNeeded()
    for label in [banner.label, banner.darkLabel] {
      #expect(label.frame.height <= SidebarBannerMetrics.rowHeight, "it stays inside the row")
      #expect(label.cell?.expansionFrame(withFrame: label.bounds, in: label) == .zero, "nothing is cut")
      label.maximumNumberOfLines = 0
    }
    #expect(banner.wrappedHeight(width: banner.label.frame.width) == banner.label.frame.height, "two lines are enough")
    #expect((banner.rowLayout?.chevron == nil) == (sidebarWidth == ShellMetrics.standard.sidebarMinWidth))

    banner.setNotice(.announcement(id: "a", title: "A long title about something new in this version", body: "Text"))
    banner.layoutSubtreeIfNeeded()
    #expect(banner.label.maximumNumberOfLines == 1)
    #expect(banner.label.frame.height < 20)
    #expect(banner.rowLayout?.chevron != nil)
  }

  /// A failed save (#1069) offers its row, not a close button, also when it takes the place of another notice.
  @Test func aFailedSaveHasNoCloseButton() {
    _ = NSApplication.shared
    let banner = SidebarBannerView(frame: NSRect(x: 0, y: 0, width: 240, height: 40))
    banner.isHidden = false
    banner.reduceMotion = { true }
    banner.setNotice(.update(version: "1.4.2"))
    banner.setHovered(true)
    #expect(banner.closeButton.isShown)
    banner.setNotice(.saveFailure)
    banner.layoutSubtreeIfNeeded()
    let found = listed(under: banner).map { $0.accessibilityIdentifier() }
    #expect(!found.contains(AXID.SidebarBanner.dismiss))
    #expect(found.contains(AXID.SidebarBanner.open))
    #expect(!banner.closeButton.isShown)
    #expect(banner.accessibilityLabel() == "Arkt can't save your changes.")
    #expect(NSImage(systemSymbolName: SidebarBannerView.saveFailureSymbol, accessibilityDescription: nil) != nil)
    banner.setNotice(.update(version: "1.4.2"))
    #expect(!banner.closeButton.isHidden)
    #expect(banner.closeButton.isShown, "the pointer is still over the banner")
  }
}
