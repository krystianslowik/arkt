import AppKit

/// The question before the last Incognito window closes while downloads started in Incognito windows run (#557):
/// the engine ends their profile with that window, and the downloads with it. One sheet on the window, in the look of
/// the quit question (#928). A quit or a restart takes it away and asks its own question; a logout asks nothing.
@MainActor
public final class IncognitoCloseQuestion {
  /// The downloads the close would stop, over all windows. The window set connects it.
  var runningDownloads: @MainActor () -> Int = { 0 }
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
  func allowsClose(of controller: ShellWindowController) -> Bool {
    guard !isAnswered, let window = controller.window, endsIncognito(controller) else { return true }
    let count = runningDownloads()
    guard count > 0 else { return true }
    guard !isQuitAsking(), restart?.bringForward() != true, window.attachedSheet == nil else { return false }
    ask(controller, on: window, stopping: count)
    return false
  }

  /// `controller` is the last Incognito window with a page. One without a page does not keep the profile, and one
  /// that is closing already will not either.
  private func endsIncognito(_ controller: ShellWindowController) -> Bool {
    func keepsProfile(_ other: ShellWindowController) -> Bool {
      other.sidebarController.presentation == .incognito && other.engineWindow != nil && other.lifecycle.phase == .open
    }
    return keepsProfile(controller) && !windows().contains { $0 !== controller && keepsProfile($0) }
  }

  /// The text stays as asked when downloads finish meanwhile; Close then just closes.
  private func ask(_ controller: ShellWindowController, on window: NSWindow, stopping count: Int) {
    let sheet = DialogSheet(content: .closeIncognito(stoppingDownloads: count))
    // Else AppKit refuses a quit while the sheet is up, before Arkt hears of it.
    sheet.window?.preventsApplicationTerminationWhenModal = false
    sheet.onAnswer = { [weak self, weak controller] answer in
      self?.sheet = nil
      if answer == .primary, let controller { self?.close(controller) }
    }
    self.sheet = sheet
    if window.isMiniaturized { window.deminiaturize(nil) }
    sheet.begin(on: window)
  }

  /// The close as the close button starts it: a page can still ask to stay.
  private func close(_ controller: ShellWindowController) {
    guard let window = controller.window else { return }
    isAnswered = true
    defer { isAnswered = false }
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
