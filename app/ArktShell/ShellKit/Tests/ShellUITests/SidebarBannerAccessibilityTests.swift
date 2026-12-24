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
}
