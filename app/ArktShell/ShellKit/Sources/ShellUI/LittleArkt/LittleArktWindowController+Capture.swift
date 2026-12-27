import AppKit
import EngineAPI

// Capture in a Little Arkt window (#646, BH-141): the main window's, on the one page. Open in is neutral meanwhile, so
// the window keeps one main button, and the toast sits on the card as in the main window.
extension LittleArktWindowController {
  func makeCapture() -> CaptureController {
    let toasts = ToastPresenter()
    let toastView = ToastView(frame: .zero)
    toastView.presenter = toasts
    toasts.view = toastView
    card.toastView = toastView
    return CaptureController(engine: engine, toasts: toasts, host: CaptureController.Host(
      frontTab: { [weak self] in self?.shownTab },
      page: { [weak self] tab in self?.pageAnchor(tab) },
      topInset: { [weak self] tab in self?.infobarStrips.height(of: tab) ?? 0 },
      isBlocked: { [weak self] tab in
        self.map { $0.javaScriptDialogs.pending[tab] != nil || $0.pagePrompts.sheet(for: tab) != nil } ?? false
      },
      allowsFullPage: { [weak self] in self?.isPrivate == false },
      focusPage: { [weak self] tab in self?.engine.focusPage(of: tab) },
      pasteboard: { [weak self] in self?.pasteboard ?? .general },
      changed: { [weak self, weak toastView] in
        guard let self else { return }
        toastView?.theme = ToastView.plainTheme(ThemeFlavor(appearance: self.rootView.effectiveAppearance))
        self.refreshTopBar()
      }))
  }

  /// File > Capture... and Capture Full Page.
  @objc public func capturePage(_ sender: Any?) { capture.start() }
  @objc public func captureFullPage(_ sender: Any?) { capture.captureFullPage() }

  func captureTab(at point: NSPoint) -> TabID? {
    capture.tab(at: point, of: [shownTab].compactMap { $0 }, in: window)
  }
}
