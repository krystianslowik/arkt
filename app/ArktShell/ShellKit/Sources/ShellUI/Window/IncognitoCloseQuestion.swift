import AppKit
import EngineAPI

/// The question before the last Incognito window closes while downloads started in Incognito windows run (#557):
/// the engine ends their profile with that window, and the downloads with it. One sheet on the window, in the look of
/// the quit question (#928). A quit or a restart takes it away and asks its own question; a logout asks nothing.
/// Each profile has an Incognito profile of its own (#101), so windows and downloads count per profile.
@MainActor
public final class IncognitoCloseQuestion {
  /// The downloads the close of a profile's last Incognito window would stop. The window set connects it.
  var runningDownloads: @MainActor (EngineProfileID) -> Int = { _ in 0 }
  /// The open windows. The window set connects it.
  var windows: @MainActor () -> [ShellWindowController] = { [] }
  /// The update banner's restart question: only one of the two is open.
  weak var restart: (any RestartQuestion)?
  /// A quit is being decided: its question covers these downloads too, so the window waits for that one.
  public var isQuitAsking: @MainActor () -> Bool = { false }
  private(set) var sheet: DialogSheet?
  /// The close that was answered with Close, while it runs.
  private var isAnswered = false
  private var powerOffObserver: (any NSObjectProtocol)?
  private let powerOffCenter: NotificationCenter

  /// Tests pass their own center for `NSWorkspace.willPowerOffNotification`.
  init(powerOff center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
    powerOffCenter = center
    powerOffObserver = center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil,
                                          queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.withdraw() }
    }
  }

  isolated deinit {
    if let powerOffObserver { powerOffCenter.removeObserver(powerOffObserver) }
  }

  /// Whether `controller` may close now. False: the question is open, or another one has to be answered first.
  /// `page`: only this page of it closes. The window goes after it when its other pages are closing already, each
  /// perhaps still at its "Leave this page?".
  func allowsClose(of controller: ShellWindowController, page: TabID? = nil) -> Bool {
    guard !isAnswered, let window = controller.window, let profile = self.profile(of: controller),
          endsIncognito(of: profile, controller, page: page) else { return true }
    let count = runningDownloads(profile)
    guard count > 0 else { return true }
    guard !isQuitAsking(), restart?.bringForward(forQuit: false) != true, window.attachedSheet == nil else { return false }
    withdraw()                                        // the question of another profile's window: that one stays open
    let others = windows().contains { $0 !== controller && self.profile(of: $0).map { $0 != profile } ?? false }
    ask(controller, page: page, on: window,
        content: .closeIncognito(stoppingDownloads: count, ofOneProfile: others))
    return false
  }

  /// The profile an open Incognito window belongs to; nil for any other window. The engine is asked, as a window it
  /// opened itself keeps Default's slot.
  private func profile(of controller: ShellWindowController) -> EngineProfileID? {
    guard controller.sidebarController.presentation == .incognito,
          controller.lifecycle.phase == .open else { return nil }
    return controller.engineWindow.map { controller.engine.profile(of: $0) }
  }

  /// `controller` is the last Incognito window of `profile` that keeps a page after this close. A page that is closing
  /// already does not keep the Incognito session, nor does a window that is.
  private func endsIncognito(of profile: EngineProfileID, _ controller: ShellWindowController,
                             page: TabID?) -> Bool {
    func keepsPage(_ window: ShellWindowController) -> Bool {
      self.profile(of: window) == profile && window.privatePageOrder.pages.contains {
        $0 != page && window.engine.snapshot(of: $0)?.isClosing == false
      }
    }
    guard page == nil || !keepsPage(controller) else { return false }
    return !windows().contains { $0 !== controller && keepsPage($0) }
  }

  /// The text stays as asked when downloads finish meanwhile; Close then just closes.
  private func ask(_ controller: ShellWindowController, page: TabID?, on window: NSWindow,
                   content: DialogContent) {
    let sheet = DialogSheet(content: content)
    // Else AppKit refuses a quit while the sheet is up, before Arkt hears of it.
    sheet.window?.preventsApplicationTerminationWhenModal = false
    sheet.onAnswer = { [weak self, weak controller] answer in
      self?.sheet = nil
      if answer == .primary, let controller { self?.close(controller, page: page) }
    }
    self.sheet = sheet
    if window.isMiniaturized { window.deminiaturize(nil) }
    sheet.begin(on: window)
  }

  /// The close as the close button starts it: a page can still ask to stay. With `page` only that one closes, and the
  /// window with it when it is the last by now.
  private func close(_ controller: ShellWindowController, page: TabID?) {
    guard let window = controller.window else { return }
    isAnswered = true
    defer { isAnswered = false }
    if let page, !controller.privateTabs.contains(page) || controller.closePrivatePage(page) { return }
    if controller.windowShouldClose(window) { window.close() }
  }

  /// Takes the question away without an answer: the window stays open.
  public func withdraw() {
    sheet?.dismiss()
    sheet = nil
  }

  /// The engine closed the window under its question.
  func windowWillClose(_ window: NSWindow?) {
    if let window, sheet?.window?.sheetParent === window { withdraw() }
  }
}
