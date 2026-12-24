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
