import AppKit

/// The first run over this window (onboarding spec): presented by the app on the first window of a profile with no
/// Space (or resumed), and by Help > Welcome to Arkt on the key window. While it shows, the browser's views are hidden
/// from VoiceOver and the key loop, and the window's menu items are disabled.
extension ShellWindowController {
  /// The first run's window: at least 1000 x 680 pt, clamped to the screen's visible frame (decision 7).
  public static let onboardingMinimumSize = NSSize(width: 1000, height: 680)

  public var isShowingOnboarding: Bool { onboarding != nil }

  /// Covers the window with the flow and starts it. Only one window runs it; a second call returns the running one.
  @discardableResult
  public func presentOnboarding(services: any OnboardingServices, options: OnboardingController.Options,
                                stage: (any OnboardingStage)? = nil) -> OnboardingController {
    if let onboarding { return onboarding }
    fitWindowForOnboarding()                         // Help > Welcome to Arkt too: a small window cannot hold a step
    // The particle field when Metal runs it; the no-particle stage of section 7.4 otherwise.
    let stage = stage ?? MetalOnboardingStage.make() ?? CoreAnimationOnboardingStage()
    let controller = OnboardingController(window: self, services: services, options: options, stage: stage)
    onboarding = controller
    commandBar.hide()
    controller.start()
    return controller
  }

  /// Grows the window to at least `onboardingMinimumSize`, never past the screen's visible frame, keeping it centred
  /// where it was. A full-screen window has its size.
  func fitWindowForOnboarding() {
    guard let window, !window.styleMask.contains(.fullScreen) else { return }
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
    var frame = window.frame
    let width = min(max(frame.width, Self.onboardingMinimumSize.width), visible.width)
    let height = min(max(frame.height, Self.onboardingMinimumSize.height), visible.height)
    frame = NSRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
    frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - width)
    frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - height)
    window.setFrame(frame, display: false)
  }

  func onboardingDidFinish() {
    onboarding = nil
    firstPage?.changed()                             // #1050: the app starts imports again
  }

  public func windowDidChangeOcclusionState(_ notification: Notification) {
    // A change can arrive after `windowWillClose` stopped the stage, and nothing would stop it again (#1059).
    let visible = !isClosed && window?.occlusionState.contains(.visible) == true
    onboarding?.windowVisibilityChanged(visible && window?.isMiniaturized == false)
  }

  public func windowDidMiniaturize(_ notification: Notification) {
    settlePendingClear()                             // #413: no frames while minimized
    onboarding?.windowVisibilityChanged(false)
  }
}

extension ShellWindowController {
  /// A link another app opened with Arkt (FakeEngine; Chromium opens them itself): a new Today tab on top, shown.
  public func openFromOtherApp(_ url: URL) {
    hasOutsideTab = true
    open(url, inNewTab: true)
  }
}
