import AppKit

/// One window's Boost panel (#645): a popover below the address pill for the current page's site. It shows what the
/// center has and tells it every change. Escape and Done close it and give the keyboard back; a mouse down in the
/// window outside it closes it too, as do another site or tab, the sidebar moving, full screen, the window no longer
/// being the main one and the app going to the background.
@MainActor
final class BoostPanelController {
  private let center: BoostsCenter
  private(set) var shell: PopoverPanel?
  private(set) var view: BoostPanelView?
  private(set) var site: String?
  private weak var anchor: URLBarView?
  private var monitor: Any?
  private var observers: [any NSObjectProtocol] = []
  private var saidReload = false
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var needsReload: @MainActor () -> Bool = { false }
  var canHideElement: @MainActor () -> Bool = { true }
  /// Has VoiceOver say something; tests replace it.
  var announce: @MainActor (String) -> Void = { AXAnnouncement.post($0, priority: .medium) }
  var onReturnFocus: (@MainActor () -> Void)?
  var onHideElement: (@MainActor () -> Void)?
  var onCode: (@MainActor () -> Void)?
  var onReload: (@MainActor () -> Void)?
  var onDelete: (@MainActor () -> Void)?

  init(center: BoostsCenter) { self.center = center }

  isolated deinit { stopWatching() }

  var isShown: Bool { shell != nil }
  var isAnchorShown: Bool { anchor?.window != nil && anchor?.isHiddenOrHasHiddenAncestor == false }

  func show(for site: String, anchoredTo anchor: URLBarView) {
    guard !isShown, let parent = anchor.window else { return }
    let view = BoostPanelView(frame: NSRect(x: 0, y: 0, width: BoostMetrics.panelWidth, height: 300))
    wire(view)
    self.view = view
    self.site = site
    self.anchor = anchor
    view.reload(model(for: site))
    let shell = PopoverPanel(content: view, label: "Boost for \(SiteBoost.shown(site))", identifier: AXID.Boosts.panel)
    shell.panel.becomesKeyOnlyIfNeeded = false
    shell.panel.autorecalculatesKeyViewLoop = true
    shell.panel.onEscape = { [weak self] in self?.hide(keyboard: true); return true }
    OpenPopover.willOpen(self, in: parent) { [weak self] in self?.hide(keyboard: false) }
    self.shell = shell
    place()
    shell.follow(parent) { [weak self] in self?.refresh() }       // a narrower window can take the page away
    shell.show(over: parent, takesKey: true, reduceMotion: reduceMotion())
    OpenPopover.didOpen(self, view: shell.body)
    if let first = view.firstControl { shell.panel.makeFirstResponder(first) }
    watch(parent)
    sayReload()
  }

  /// Once for the line about the reload, whenever it appears.
  private func sayReload() {
    let isShown = view?.model?.needsReload == true
    if isShown, !saidReload, let view { announce(view.reloadLabel.stringValue) }
    saidReload = isShown
  }

  func hide(keyboard: Bool) {
    guard let shell else { return }
    stopWatching()
    self.shell = nil
    view = nil
    site = nil
    saidReload = false
    OpenPopover.didClose(self)
    let window = shell.panel
    if window.isKeyWindow, let parent = window.parent, parent.isVisible { parent.makeKey() }
    shell.leave(atOnce: keyboard)
    if keyboard { onReturnFocus?() }
  }

  /// The Boost changed, here or in the Library.
  func refresh() {
    guard let view, let site else { return }
    view.reload(model(for: site))
    place()
    sayReload()
  }

  private func model(for site: String) -> BoostPanelModel {
    BoostPanelModel(site: site, boost: center.boost(of: site), needsReload: needsReload(),
                    canHideElement: canHideElement())
  }

  private func wire(_ view: BoostPanelView) {
    let change: @MainActor (@escaping (inout SiteBoost) -> Void) -> Void = { [weak self] edit in
      if let self, let site = self.site { self.center.change(site, edit) }
    }
    view.onSwitched = { [weak self] on in
      if let self, let site = self.site { self.center.setOn(on, for: site) }
    }
    view.onColor = { color in change { $0.pageColor = color } }
    view.onFont = { font in change { $0.font = font } }
    view.onShow = { [weak self] selector in
      if let self, let site = self.site { self.center.show(selector, on: site) }
    }
    view.onHideElement = { [weak self] in self?.onHideElement?() }
    view.onCode = { [weak self] in self?.onCode?() }
    view.onReload = { [weak self] in self?.onReload?() }
    view.onDelete = { [weak self] in self?.onDelete?() }
    view.onDone = { [weak self] in self?.hide(keyboard: true) }
  }

  /// The tail at the site glyph, as the page info has it: the panel covers as little of the page as it can.
  private func place() {
    guard let shell, let view, let anchor, let parent = anchor.window else { return }
    let bar = anchor.convert(anchor.bounds, to: nil)
    let glyph = anchor.siteGlyph.isHidden ? bar : anchor.convert(anchor.siteGlyph.frame, to: nil)
    shell.place(NSSize(width: BoostMetrics.panelWidth, height: view.preferredHeight),
                at: NSRect(x: glyph.minX, y: bar.minY, width: glyph.width, height: bar.height), in: parent,
                sides: [.below, .above])
  }

  // MARK: Closing

  private func watch(_ parent: NSWindow) {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
      MainActor.assumeIsolated { self?.mouseDown(in: event.window) }
      return event
    }
    let sources: [(Notification.Name, AnyObject?)] = [
      (NSWindow.willEnterFullScreenNotification, parent), (NSWindow.willCloseNotification, parent),
      (NSWindow.didResignMainNotification, parent), (NSApplication.didResignActiveNotification, nil),
    ]
    observers = sources.map { name, object in
      NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.hide(keyboard: false) }
      }
    }
  }

  private func stopWatching() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
  }

  func mouseDown(in window: NSWindow?) {
    if isShown, let window, window === anchor?.window { hide(keyboard: false) }
  }
}
