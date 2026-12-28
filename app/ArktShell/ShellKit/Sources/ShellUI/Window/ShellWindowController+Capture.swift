import AppKit
import EngineAPI

// Capture (#646): a frame, the visible page or the full page of the tab the window's commands act on.
extension ShellWindowController {
  func makeCapture() -> CaptureController {
    CaptureController(engine: engine, toasts: toasts, host: CaptureController.Host(
      frontTab: { [weak self] in self?.onboarding == nil ? self?.findTarget : nil },
      page: { [weak self] tab in
        guard let view = self?.engine.contentView(for: tab), view.window != nil, view.window === self?.window,
              !view.isHiddenOrHasHiddenAncestor else { return nil }
        return view
      },
      topInset: { [weak self] tab in self?.infobarStrips.height(of: tab) ?? 0 },
      isBlocked: { [weak self] tab in
        self.map { $0.javaScriptDialogs.pending[tab] != nil || $0.pagePrompts.sheet(for: tab) != nil } ?? false
      },
      allowsFullPage: { [weak self] in self?.isPrivateWindow == false },
      focusPage: { [weak self] tab in self?.engine.focusPage(of: tab) },
      pasteboard: { [weak self] in self?.pasteboard ?? .general },
      willStart: { [weak self] in self?.boosts?.stopPicking(reopens: false) }))               // #645
  }

  /// File > Capture... (KB-061).
  @objc public func capturePage(_ sender: Any?) { capture.start() }
  /// File > Capture Full Page (KB-043, no key).
  @objc public func captureFullPage(_ sender: Any?) { capture.captureFullPage() }

  /// Nil for any other item.
  func validateCaptureMenuItem(_ item: NSMenuItem) -> Bool? {
    switch item.action {
    case #selector(capturePage(_:)): capture.canStart
    case #selector(captureFullPage(_:)): capture.canCaptureFullPage
    default: nil
    }
  }

  /// The page a held drag starts on: an open Peek's, else any that shows.
  func captureTab(at point: NSPoint) -> TabID? {
    guard onboarding == nil else { return nil }
    let pages = shownNodes.compactMap { engineTab(of: $0) } + [currentTab].compactMap { $0 }
    let shown = peek.tabInFront.map { [$0] } ?? pages
    return capture.tab(at: point, of: shown, in: window)
  }
}
