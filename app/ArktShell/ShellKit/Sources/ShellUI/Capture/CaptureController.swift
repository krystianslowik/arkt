import AppKit
import EngineAPI

/// Captures the page a window shows (#646, design/capture): a frame to adjust, a held drag, or the full page. The
/// picture is copied and saved, and a toast says so. One for each browser window and Little Arkt window; it does
/// nothing for an engine without `pageCapture`.
@MainActor
final class CaptureController {
  /// What a window tells it.
  struct Host {
    /// The tab a command acts on.
    var frontTab: @MainActor () -> TabID?
    /// The tab's page view while it is on screen in this window.
    var page: @MainActor (TabID) -> NSView?
    /// The height of the rows at the page's top that are not the page.
    var topInset: @MainActor (TabID) -> CGFloat = { _ in 0 }
    /// Something else has the page: a dialog of it is up.
    var isBlocked: @MainActor (TabID) -> Bool = { _ in false }
    /// False in blank and incognito windows: the engine has no full page there, only the visible one.
    var allowsFullPage: @MainActor () -> Bool = { true }
    var focusPage: @MainActor (TabID) -> Void
    var pasteboard: @MainActor () -> NSPasteboard
    /// A capture is about to take the page: another tool on it goes first.
    var willStart: @MainActor () -> Void = {}
    /// It started or ended.
    var changed: @MainActor () -> Void = {}
  }

  enum State: Equatable {
    case idle
    case selecting(TabID)
    /// Command and Shift are held and the frame follows the pointer.
    case dragging(TabID, from: CGPoint)
    /// The picture of the visible page is on its way.
    case taking(TabID)
    case fullPage(TabID)

    var tab: TabID? {
      switch self {
      case .idle: nil
      case .selecting(let tab), .dragging(let tab, _), .taking(let tab), .fullPage(let tab): tab
      }
    }
  }

  static let startAnnouncement = "Capture. Drag to select, or press Return for the visible page"

  private let engine: any EngineClient
  private let host: Host
  private let toasts: ToastPresenter
  /// Where pictures are saved.
  var folder = CaptureFolder(url: FileManager.default.temporaryDirectory.appending(path: "Captures"))
  /// Shows a saved picture; tests replace it.
  var reveal: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
  var now: @MainActor () -> Date = { Date() }
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  var announce: @MainActor (String) -> Void = { AXAnnouncement.post($0, priority: .high) }

  private(set) var state = State.idle {
    didSet { if (state == .idle) != (oldValue == .idle) { host.changed() } }
  }
  private(set) var overlay: CaptureOverlayView?
  /// The picture being taken, copied and saved.
  private(set) var work: Task<Void, Never>?
  private var focusWatch: NSKeyValueObservation?

  init(engine: any EngineClient, toasts: ToastPresenter, host: Host) {
    self.engine = engine
    self.toasts = toasts
    self.host = host
  }

  isolated deinit { work?.cancel() }

  var isCapturing: Bool { state != .idle }

  /// The page view of `tab` while it is on screen.
  func page(of tab: TabID) -> NSView? { host.page(tab) }

  private func canCapture(_ tab: TabID) -> Bool {
    engine.pageCapture != nil && host.page(tab) != nil && !host.isBlocked(tab)
  }

  /// What copies a full page: nil when the engine does not, and in a window that never offers it. The menu, the dock
  /// and the capture itself all ask here.
  private var fullPageCapture: (any EnginePageCapture)? {
    guard host.allowsFullPage(), let capture = engine.pageCapture, capture.capturesFullPage else { return nil }
    return capture
  }

  /// Whether the menu's Capture and Capture Full Page have a page to work on.
  var canStart: Bool { host.frontTab().map(canCapture) ?? false }
  var canCaptureFullPage: Bool { canStart && fullPageCapture != nil }

  // MARK: Start

  /// Capture: the page dims and waits for a frame.
  func start() {
    guard !isCapturing, let tab = host.frontTab(), canCapture(tab) else { return }
    guard let overlay = present(tab, .select) else { return }
    state = .selecting(tab)
    watchFocus(of: overlay)
    announce(Self.startAnnouncement)
  }

  /// The page is copied from top to bottom, beyond what shows.
  func captureFullPage() {
    let chosen: TabID? = if case .selecting(let tab) = state { tab } else { isCapturing ? nil : host.frontTab() }
    guard let tab = chosen, canCapture(tab), let capture = fullPageCapture else { return }
    removeOverlay()
    guard present(tab, .fullPage) != nil else { return end() }
    state = .fullPage(tab)
    announce("Capturing the full page")
    take(area: nil, pageSize: .zero) { [weak self] in
      await capture.captureFullPage(of: tab) { progress in
        guard let self, self.state == .fullPage(tab) else { return }
        self.overlay?.panel?.show(progress)
      }
    }
  }

  /// A drag with Command and Shift held started at `point` of the window, on the page of `tab`.
  func beginDrag(on tab: TabID, at point: NSPoint) -> Bool {
    guard !isCapturing, canCapture(tab), let overlay = present(tab, .drag) else { return false }
    state = .dragging(tab, from: overlay.convert(point, from: nil))
    return true
  }

  func drag(to point: NSPoint) {
    guard case .dragging(_, let start) = state, let overlay else { return }
    let frame = CaptureGeometry.frame(from: start, to: overlay.convert(point, from: nil), in: overlay.bounds)
    overlay.show(CaptureGeometry.isUsable(frame) ? frame : nil)
  }

  /// The button is up: the frame is captured at once. A frame too small to see is none.
  func endDrag() {
    guard case .dragging(let tab, _) = state else { return }
    guard overlay?.area != nil else { return cancel() }
    takeVisiblePage(tab)
  }

  /// Ends a held drag and nothing else.
  func cancelDrag() {
    if case .dragging = state { cancel() }
  }

  // MARK: Capture

  /// Return, or the dock's Capture: the frame, or without one the visible page.
  func capture() {
    guard case .selecting(let tab) = state else { return }
    takeVisiblePage(tab)
  }

  private func takeVisiblePage(_ tab: TabID) {
    guard let overlay, let page = host.page(tab) else { return cancel() }
    state = .taking(tab)
    // Before the dock's button that had the keyboard goes off, so Esc still arrives.
    overlay.window?.makeFirstResponder(overlay.areaView)
    overlay.isAdjustable = false
    let engine = engine
    take(area: overlay.areaOnPage, pageSize: page.bounds.size) { await engine.pageImage(of: tab, .fullFrame) }
  }

  private func take(area: CGRect?, pageSize: CGSize, _ image: @escaping @MainActor () async -> PageImage?) {
    work?.cancel()
    work = Task { [weak self] in
      let page = await image()
      guard !Task.isCancelled else { return }
      var picture: CaptureImage?
      if let page { picture = await CaptureImage.make(from: page, frame: area, pageSize: pageSize) }
      guard let self, !Task.isCancelled else { return }
      self.end()
      guard let picture else {
        return self.toasts.show(Toast(text: "Could not capture this page.", kind: .error))
      }
      let pasteboard = self.host.pasteboard()
      pasteboard.clearContents()
      pasteboard.setData(picture.png, forType: .png)
      // From here on nothing cancels it: a new capture must not lose this file.
      let (folder, date) = (self.folder, self.now())
      let saved = await Task { try? await folder.save(picture.png, at: date) }.value
      self.report(picture, saved: saved)
    }
  }

  private func report(_ picture: CaptureImage, saved: URL?) {
    let thumbnail = picture.thumbnail.map(ToastPicture.init)
    guard let saved else {
      return toasts.show(Toast(text: "Copied. It could not be saved to Captures.", kind: .error))
    }
    toasts.show(Toast(text: "Copied, and saved to Captures", picture: thumbnail, actionTitle: "Show",
                      hasQuietAction: true, isPolite: true)) { [weak self] in self?.reveal(saved) }
  }

  // MARK: End

  /// Esc, Cancel or Stop: nothing is copied. Also when the page goes away. `returnsFocus` false: the window closes.
  func cancel(returnsFocus: Bool = true) {
    guard isCapturing else { return }
    work?.cancel()
    work = nil
    end(returnsFocus: returnsFocus)
  }

  /// The pages on screen changed: a capture whose page left ends.
  func refresh() {
    guard let tab = state.tab else { return }
    if canCapture(tab) { layoutDidFinish() } else { cancel() }
  }

  func layoutDidFinish() {
    guard let tab = state.tab, let overlay else { return }
    overlay.place(topInset: host.topInset(tab))
  }

  /// A page that closes, crashes or asks something ends its capture.
  func handle(_ event: EngineEvent) {
    guard let tab = state.tab, event.tabID == tab else { return }
    switch event {
    case .tabClosed, .tabCrashed, .dialogRequested: cancel()
    case .pagePromptRequested(let prompt) where prompt.isSheet: cancel()            // #122: a card waits beside it
    default: break
    }
  }

  private func present(_ tab: TabID, _ mode: CaptureOverlayView.Mode) -> CaptureOverlayView? {
    host.willStart()
    guard let page = host.page(tab), let window = page.window else { return nil }
    let overlay = CaptureOverlayView(page: page, mode: mode, offersFullPage: fullPageCapture != nil)
    overlay.onCapture = { [weak self] in self?.capture() }
    overlay.onCancel = { [weak self] in self?.cancel() }
    overlay.onFullPage = { [weak self] in self?.captureFullPage() }
    overlay.announce = { [weak self] in self?.announce($0) }
    self.overlay = overlay
    overlay.place(topInset: host.topInset(tab))
    overlay.appear(reduceMotion: reduceMotion())
    window.makeFirstResponder(overlay.initialResponder)
    return overlay
  }

  /// The user went on with something else in the window (the address field, another pane): the frame goes, and the
  /// keyboard stays where they put it.
  private func watchFocus(of overlay: CaptureOverlayView) {
    focusWatch = overlay.window?.observe(\.firstResponder) { [weak self, weak overlay] window, _ in
      MainActor.assumeIsolated {
        guard let self, let overlay, case .selecting = self.state else { return }
        guard let view = window.firstResponder as? NSView, view !== overlay, !view.isDescendant(of: overlay) else {
          return
        }
        self.cancel()
      }
    }
  }

  private func end(returnsFocus: Bool = true) {
    let tab = state.tab
    let hadFocus = removeOverlay()
    state = .idle
    if hadFocus, returnsFocus, let tab, host.page(tab) != nil { host.focusPage(tab) }
  }

  /// True when the keyboard was in it.
  @discardableResult
  private func removeOverlay() -> Bool {
    focusWatch = nil
    guard let overlay else { return false }
    let responder = overlay.window?.firstResponder
    // The window itself has it once the button that had it is off.
    let hadFocus = (responder as? NSView)?.isDescendant(of: overlay) ?? (responder === overlay.window)
    self.overlay = nil
    overlay.removeFromSuperview()
    return hadFocus
  }
}
