import AppKit
import EngineAPI

/// One window's page info panel (#582, `design/extensions` `surf-pageinfo`, laid out as the Site Control Center
/// direction A it grows into, #651): a 330 pt popover below the address pill, opened from the pill's site glyph
/// (or VoiceOver's Show Site Controls). Height follows the content up to 552 pt and the room below the pill; then the
/// list scrolls with a faded edge. Esc closes it and gives the keyboard back to the window; a mouse down in the browser
/// window outside the panel closes it, as do full screen, the sidebar hiding, another tab or another site, the window
/// no longer being the main window, and the app going to the background.
///
/// Every change goes to the engine (`EngineSiteSettings`) at once, from the panel's tab, and the panel shows what the
/// engine reads back (also on `.pageInfoChanged`, through `pageDidChange`). Opening tells the engine
/// (`pageInfoDidOpen(tab:)`), which counts the site's data only while a panel is open and announces the count when it
/// arrives. Closing tells it too (`pageInfoDidClose(tab:)`), which raises its reload infobar on the page if a change
/// needs one. In a private window the panel is read-only (#557).
@MainActor
public final class PageInfoPanelController: NSObject {
  private let siteSettings: @MainActor () -> (any EngineSiteSettings)?
  private(set) var shell: PopoverPanel?
  var panel: DialogWindow? { shell?.panel }
  private(set) var contentView: PageInfoPanelView?
  /// The tab and site the open panel shows.
  public private(set) var tab: TabID?
  private(set) var origin: String?
  private weak var anchor: URLBarView?
  private var monitor: Any?
  private var windowObservers: [NSObjectProtocol] = []
  /// Reduce Motion, read when the panel opens (tests set it).
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// Where focus goes back to after Esc: the window's page.
  var onReturnFocus: (@MainActor () -> Void)?
  /// Whether the window is private (Incognito, Blank): the panel is then read-only.
  var isReadOnly: @MainActor () -> Bool = { false }
  /// The permissions macOS keeps from every site, and why, read each time the panel shows a page and when
  /// `SystemPermissions.didChange` says the cached state changed (tests set them) (#786, #856).
  var deniedInMacOS: @MainActor () -> [SitePermissionKind: SystemPermissionBlock] = {
    SystemPermissions.blockedKinds()
  }

  public var isShown: Bool { panel?.isVisible == true }

  init(siteSettings: @escaping @MainActor () -> (any EngineSiteSettings)?) {
    self.siteSettings = siteSettings
    super.init()
  }

  isolated deinit {
    if let monitor { NSEvent.removeMonitor(monitor) }
    for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
  }

  private func model(for tab: TabID) -> PageInfoModel? {
    siteSettings()?.pageInfo(of: tab).flatMap {
      PageInfoModel($0, isReadOnly: isReadOnly(), deniedInMacOS: deniedInMacOS())
    }
  }

  // MARK: Opening

  /// Opens the panel for `tab` below `anchor`, or closes it when it is already up for that tab (the glyph toggles).
  /// Nothing opens for a page of the browser itself. Returns whether the panel is up afterwards.
  @discardableResult
  public func toggle(for tab: TabID, anchoredTo anchor: URLBarView) -> Bool {
    if isShown, self.tab == tab {
      hide(keyboard: false)
      return false
    }
    hide(keyboard: true)
    return show(for: tab, anchoredTo: anchor)
  }

  @discardableResult
  func show(for tab: TabID, anchoredTo anchor: URLBarView) -> Bool {
    guard !isShown, let parent = anchor.window, let model = model(for: tab) else { return false }
    let view = PageInfoPanelView(frame: .zero)
    wire(view)
    contentView = view
    self.tab = tab
    origin = model.origin
    self.anchor = anchor
    siteSettings()?.pageInfoDidOpen(tab: tab)          // the engine counts site data only while the panel is open
    let shell = PopoverPanel(content: view, label: model.accessibilityLabel, identifier: AXID.PageInfo.panel)
    let window = shell.panel
    window.becomesKeyOnlyIfNeeded = false
    window.autorecalculatesKeyViewLoop = true
    window.onEscape = { [weak self, weak view] in
      if view?.cancelReset() != true { self?.hide(keyboard: true) }        // the question first, then the panel
      return true
    }
    OpenPopover.willOpen(self, in: parent) { [weak self] in self?.hide(keyboard: false) }
    self.shell = shell
    view.onQuestion = { [weak shell] fade in shell?.body.dimTail(fade) }
    view.reload(model)
    place(shell, view: view, in: parent, anchoredTo: anchor)
    shell.show(over: parent, takesKey: true, reduceMotion: reduceMotion())
    OpenPopover.didOpen(self, view: shell.body)
    anchor.isOpen = true
    if let first = view.firstControl { window.makeFirstResponder(first) }   // focus starts on the first control
    installMonitor()
    observe(parent)
    return true
  }

  public func hide(keyboard: Bool) {
    guard let shell else { return }
    let window = shell.panel
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
    windowObservers = []
    let closedTab = tab
    self.shell = nil
    OpenPopover.didClose(self)
    anchor?.isOpen = false
    contentView = nil
    tab = nil
    origin = nil
    if let closedTab { siteSettings()?.pageInfoDidClose(tab: closedTab) }   // the reload infobar, if a change needs it
    // The panel took the keyboard when it opened; the browser window gets it back.
    if window.isKeyWindow, let parent = window.parent, parent.isVisible { parent.makeKey() }
    shell.leave(atOnce: keyboard)
    if keyboard { onReturnFocus?() }
  }

  // MARK: Following the page

  /// The window's current tab or its page changed: the panel closes for another tab, another site or a page with no
  /// page info, and shows the new values otherwise.
  public func pageDidChange(currentTab: TabID?) {
    guard isShown, let tab else { return }
    guard currentTab == tab, let model = model(for: tab), model.origin == origin else {
      hide(keyboard: false)
      return
    }
    show(model)
  }

  /// The sidebar was hidden, shown or resized: the pill moved or went, so the panel closes.
  public func sidebarDidChange() { hide(keyboard: false) }

  /// Another window became the main window, or the app went to the background: the panel belongs to this window's
  /// page in front, so it closes.
  func parentDidResignMain() { hide(keyboard: false) }
  func appDidResignActive() { hide(keyboard: false) }

  /// The window enters full screen: its frame and the sidebar move, so the panel closes.
  func windowWillEnterFullScreen() { hide(keyboard: false) }

  /// Reads the page info again after a change and shows it in place.
  private func reread() {
    guard let tab, let model = model(for: tab) else { hide(keyboard: false); return }
    show(model)
  }

  private func show(_ model: PageInfoModel) {
    guard let view = contentView, let shell, let anchor, let parent = anchor.window else { return }
    view.reload(model)
    shell.panel.setAccessibilityLabel(model.accessibilityLabel)
    place(shell, view: view, in: parent, anchoredTo: anchor)
  }

  private func wire(_ view: PageInfoPanelView) {
    view.onSetPermission = { [weak self] kind, setting in
      guard let self, let origin = self.origin, let tab = self.tab, !self.isReadOnly() else { return }
      self.siteSettings()?.setPermission(kind, to: setting, forOrigin: origin, from: tab)
      self.reread()
    }
    view.onSetAutoPictureInPicture = { [weak self] isOn in
      guard let self, let origin = self.origin, let tab = self.tab, !self.isReadOnly() else { return }
      self.siteSettings()?.setAutoPictureInPicture(isOn, forOrigin: origin, from: tab)
      self.reread()
    }
    view.onResetSite = { [weak self] in
      guard let self, let origin = self.origin, let tab = self.tab, !self.isReadOnly() else { return }
      self.siteSettings()?.resetPermissions(forOrigin: origin, from: tab)
      self.reread()
    }
    // Site Settings... and, until the data sheet is built (#651), Cookies and site data: the engine's settings for the
    // site.
    let openSettings: @MainActor () -> Void = { [weak self] in
      guard let self, let origin = self.origin, let tab = self.tab else { return }
      let settings = self.siteSettings()
      self.hide(keyboard: false)
      settings?.openSiteSettings(forOrigin: origin, from: tab)
    }
    view.onSiteSettings = openSettings
    view.onShowSiteData = openSettings
  }

  // MARK: Placement

  /// Sizes the panel to its content within the window and puts it below the pill, the tail at the site glyph. The
  /// sidebar's glyph is too near the window's edge for that: there the tail points at the pill, beside the glyph.
  private func place(_ shell: PopoverPanel, view: PageInfoPanelView, in parent: NSWindow,
                     anchoredTo anchor: URLBarView) {
    let bar = anchor.convert(anchor.bounds, to: nil)
    let glyph = anchor.siteGlyph.isHidden ? bar : anchor.convert(anchor.siteGlyph.frame, to: nil)
    let width = PageInfoModel.panelWidth(available: parent.frame.width - 2 * PopoverMetrics.windowMargin)
    let height = PageInfoModel.panelHeight(content: view.preferredHeight(width: width))
    shell.place(NSSize(width: width, height: height),
                at: NSRect(x: glyph.minX, y: bar.minY, width: glyph.width, height: bar.height), in: parent,
                sides: [.below, .above])
  }

  private func observe(_ parent: NSWindow) {
    let center = NotificationCenter.default
    windowObservers = [
      center.addObserver(forName: NSWindow.didResizeNotification, object: parent, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, let view = self.contentView, let shell = self.shell, let anchor = self.anchor,
                let parent = anchor.window else { return }
          self.place(shell, view: view, in: parent, anchoredTo: anchor)
        }
      },
      center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: parent,
                         queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.windowWillEnterFullScreen() }
      },
      center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.hide(keyboard: false) }
      },
      center.addObserver(forName: NSWindow.didResignMainNotification, object: parent, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.parentDidResignMain() }
      },
      center.addObserver(forName: SystemPermissions.didChange, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.reread() }
      },
      center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                         queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.appDidResignActive() }
      },
    ]
  }

  // MARK: Dismissal

  private func installMonitor() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
      MainActor.assumeIsolated { self?.handleMouseDown(in: event.window, at: event.locationInWindow) }
      return event
    }
  }

  /// A mouse down at `point` in `window`: closes the panel when it is in the browser window, off the pill's glyph (the
  /// glyph toggles it). A click in the panel, or in another window (a pop-up's menu), leaves it up.
  func handleMouseDown(in window: NSWindow?, at point: NSPoint) {
    guard isShown, let anchor, let window, window === anchor.window else { return }
    if anchor.siteGlyphHitRect.contains(anchor.convert(point, from: nil)) { return }
    hide(keyboard: false)
  }

  /// The entrance animations on the panel's layer, for tests.
  var entranceAnimations: [String: CABasicAnimation] { shell?.entranceAnimations ?? [:] }
}
