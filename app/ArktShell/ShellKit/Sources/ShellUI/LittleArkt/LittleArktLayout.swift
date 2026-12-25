import AppKit
import CoreGraphics
import EngineAPI
import Foundation

/// Little Arkt geometry (docs/design/little-arkt.md, Layout; decided 2026-10-25 until RT-23 is measured). Screen
/// frames are AppKit's (points, origin bottom-left); view frames are in the window's content view (not flipped).
public enum LittleArktLayout {
  /// PARITY(NEEDS-RUNTIME-CHECK RT-23, BH-143).
  public static let defaultSize = CGSize(width: 480, height: 620)
  public static let minimumSize = CGSize(width: 360, height: 400)
  /// The first window's distance from the right edge and from the menu bar.
  public static let rightInset: CGFloat = 24
  public static let topInset: CGFloat = 20
  /// Each further window, left and down from the frontmost one.
  public static let cascadeStep: CGFloat = 28
  /// The frame around the card on the left, right and bottom.
  public static let frameInset: CGFloat = 6
  public static let topBarHeight: CGFloat = 40
  public static let cornerRadius = ShellRadius.popover

  /// A new window of `size` (the last size the user set, BH-142): at the top-right of `visible`, or 28 pt left and
  /// down from the frontmost Little Arkt window; back at the first position when that would leave `visible`.
  public static func placement(size: CGSize, frontmost: CGRect?, in visible: CGRect) -> CGRect {
    let size = fitted(size, in: visible)
    let first = CGRect(x: visible.maxX - rightInset - size.width, y: visible.maxY - topInset - size.height,
                       width: size.width, height: size.height)
    guard let frontmost else { return first }
    let next = CGRect(x: frontmost.minX - cascadeStep, y: frontmost.maxY - cascadeStep - size.height,
                      width: size.width, height: size.height)
    return visible.contains(next) ? next : first
  }

  /// The window around a page frame a popup asked for: the top bar above it and the frame on the other three
  /// sides, at least the minimum size, moved fully into `visible`.
  public static func frame(forRequestedPage page: CGRect, in visible: CGRect) -> CGRect {
    let outset = CGRect(x: page.minX - frameInset, y: page.minY - frameInset,
                        width: page.width + frameInset * 2, height: page.height + frameInset + topBarHeight)
    let size = fitted(outset.size, in: visible)
    let x = min(max(outset.minX, visible.minX), visible.maxX - size.width)
    let top = min(max(outset.maxY, visible.minY + size.height), visible.maxY)
    return CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
  }

  /// A closed window's last frame for Reopen Closed Tab (#355): as it was when it is fully on a screen's visible
  /// frame; otherwise (a display was removed or rearranged) moved fully onto the screen it overlaps most, else the
  /// main screen, shrunk to fit but never below the minimum size (`WindowFramePlacement.restoredFrame`). As it was
  /// when no screen is known.
  public static func frame(reopening frame: CGRect, on screens: [ScreenGeometry]) -> CGRect {
    WindowFramePlacement.restoredFrame(saved: frame, savedScreen: nil, screens: screens, minSize: minimumSize) ?? frame
  }

  /// The page card in the window's content view.
  public static func cardFrame(in bounds: CGRect) -> CGRect {
    CGRect(x: bounds.minX + frameInset, y: bounds.minY + frameInset,
           width: max(0, bounds.width - frameInset * 2), height: max(0, bounds.height - frameInset - topBarHeight))
  }

  /// The top bar in the window's content view.
  public static func topBarFrame(in bounds: CGRect) -> CGRect {
    CGRect(x: bounds.minX, y: bounds.maxY - topBarHeight, width: bounds.width, height: topBarHeight)
  }

  private static func fitted(_ size: CGSize, in visible: CGRect) -> CGSize {
    CGSize(width: min(max(size.width, minimumSize.width), max(visible.width - rightInset, minimumSize.width)),
           height: min(max(size.height, minimumSize.height), max(visible.height - topInset, minimumSize.height)))
  }
}

/// Which engine window requests open in Little Arkt (#123, decided 2026-10-25): a page's `window.open` with window
/// features and an extension's popup window. A link from another app joins them while the setting is on (#353,
/// `ShellWindowSet.opensInLittleArkt(link:)`); routes (#113) will decide before the setting.
public enum LittleArktRouting {
  public static func opensInLittleArkt(_ request: EngineWindowRequest) -> Bool {
    request.kind == .page || request.isPopup
  }

  /// The web link another app asked the engine to open (BH-129): nil for any other request. A `.startupURL` request
  /// without a URL is the first Dock reopen of a session on Chromium's startup path (`ChromiumEngine+NewTabPage`).
  static func linkFromOtherApp(_ request: EngineWindowRequest) -> URL? {
    guard request.kind == .startupURL, request.openerWindow == nil, !request.isPopup,
          let url = request.initialURL, isWebLink(url) else { return nil }
    return url
  }

  /// Files another app opens are not links: they stay in the main window.
  static func isWebLink(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

  /// The same address, whatever the case of its scheme and host and with or without the slash of an empty path: the
  /// engine reports `https://example.com/` for a link to `HTTPS://Example.com`.
  static func isSameLink(_ one: URL, _ other: URL) -> Bool { one == other || canonical(one) == canonical(other) }

  private static func canonical(_ url: URL) -> URL? {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
    parts.scheme = parts.scheme?.lowercased()
    parts.encodedHost = parts.encodedHost?.lowercased()
    if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
    return parts.url
  }

  /// A link activated with exactly Option and Command held opens in a new Little Arkt window while Settings > Links
  /// "Open Little Arkt when clicking on links with ⌥⌘ held" is on (#356, BH-132, GS-028).
  public static func opensInLittleArkt(_ activation: EngineLinkActivation, enabled: Bool) -> Bool {
    enabled && activation.modifiers == [.command, .option]
  }

  /// A sidebar click that moves the tab into a Little Arkt window (BH-132): exactly Option and Command.
  public static func isLittleArktClick(_ flags: NSEvent.ModifierFlags) -> Bool {
    flags.intersection([.command, .option, .shift, .control]) == [.command, .option]
  }
}

/// Little Arkt's copy (docs/design/little-arkt.md, Copy).
public enum LittleArktCopy {
  public static let windowDescription = "Little Arkt"
  public static let copyLink = "Copy Link"
  /// The lock's name for VoiceOver.
  static let secure = "Secure"
  public static let chooseSpace = "Choose a Space"
  public static let chooserHeading = "Open in"
  public static let openInNewWindow = "Open in New Window"
  /// The Dock menu (BH-139, GS-041) and the Window menu's heading (#356).
  public static let hideAll = "Hide All Little Arkt Windows"
  public static let showAll = "Show All Little Arkt Windows"
  public static let closeAll = "Close Little Arkt Windows"
  public static let windowMenuHeading = "Little Arkt"
  /// Settings > Links (BH-129, BH-156, #353), on by default.
  public static let linksSetting = "Links from other apps open in Little Arkt"
  /// Settings > Links (BH-132), on by default (docs/design/little-arkt.md, Parity notes).
  public static let optionCommandClickSetting = "Open Little Arkt when clicking on links with \u{2325}\u{2318} held"

  /// The primary button: "Open in <Space>", "Open as Tab" for a popup (the quiet style), "Open in New Window" while
  /// no main window has a Space to name.
  public static func openLabel(isPopup: Bool, spaceName: String?) -> String {
    if isPopup { return "Open as Tab" }
    guard let spaceName, !spaceName.isEmpty else { return openInNewWindow }
    return "Open in \(spaceName)"
  }

  public static func openHelp(isPopup: Bool, spaceName: String?) -> String {
    guard !isPopup, let spaceName, !spaceName.isEmpty else { return "Command-O. Moves this page to a tab." }
    return "Command-O. Moves this page to the \(spaceName) Space."
  }

  /// "Opened in Personal", announced after Open in.
  public static func announcement(spaceName: String?) -> String {
    guard let spaceName, !spaceName.isEmpty else { return "Opened as a tab" }
    return "Opened in \(spaceName)"
  }

  /// A Dock or Window menu row: the page title, else the host, else "Little Arkt"; at most 60 characters, a longer
  /// title ends in an ellipsis.
  public static func menuTitle(pageTitle: String, host: String) -> String {
    let trimmed = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = !trimmed.isEmpty ? trimmed : !host.isEmpty ? host : windowDescription
    guard title.count > menuTitleLimit else { return title }
    return String(title.prefix(menuTitleLimit - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
  }

  static let menuTitleLimit = 60

  /// The top bar's host: the URL's host as the address bar writes it (`HostDisplay`, #732), else the whole URL
  /// (about:blank, data:), else nothing.
  public static func host(of url: URL?) -> String {
    url.map(HostDisplay.hostOrAddress) ?? ""
  }

  /// The top bar's tooltip and VoiceOver help: the whole address, its host written by `HostDisplay`.
  public static func fullAddress(of url: URL?) -> String { url.map(HostDisplay.address) ?? "" }
}
