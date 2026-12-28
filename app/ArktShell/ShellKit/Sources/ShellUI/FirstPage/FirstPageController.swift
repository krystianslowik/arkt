import AppKit

/// The first page after setup in one window (#1050, design/first-page/README.md): which steps are left, what their
/// buttons do, and what happens to them elsewhere. The window holds it until a page opens; the views only show it.
@MainActor
final class FirstPageController {
  private(set) var state: FirstPageState
  /// Another browser's data was there at the last look.
  var isDataAvailable = true { didSet { if isDataAvailable != oldValue { changed() } } }
  /// An import runs somewhere in the app.
  var isImportRunning = false { didSet { if isImportRunning != oldValue { changed() } } }
  private var hasSheet: Bool { didSet { if hasSheet != oldValue { changed() } } }
  /// What VoiceOver was told, in order, for tests.
  private(set) var announcements: [String] = []

  private weak var shell: ShellWindowController?
  private let services: any OnboardingServices
  private let webStoreURL: URL
  private var observers: [any NSObjectProtocol] = []
  /// The look for browser data under way.
  private var dataCheck: Task<Void, Never>?
  var isCheckingData: Bool { dataCheck != nil }

  init(shell: ShellWindowController, steps: Set<FirstPageState.Step>, services: any OnboardingServices,
       webStoreURL: URL) {
    self.shell = shell
    self.services = services
    self.webStoreURL = webStoreURL
    state = FirstPageState(steps: steps)
    hasSheet = shell.window?.attachedSheet != nil
    observe(NSApplication.didBecomeActiveNotification, of: nil) { $0.checkAgain() }
    observe(NSWindow.willBeginSheetNotification, of: shell.window) { $0.hasSheet = true }
    observe(NSWindow.didEndSheetNotification, of: shell.window) { $0.hasSheet = false }
    observe(NSWindow.didBecomeKeyNotification, of: shell.window) { $0.changed() }    // Help > Welcome elsewhere
  }

  isolated deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    dataCheck?.cancel()
  }

  private func observe(_ name: Notification.Name, of object: NSWindow?,
                       _ handle: @escaping @MainActor (FirstPageController) -> Void) {
    observers.append(NotificationCenter.default.addObserver(
      forName: name, object: object, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { if let self { handle(self) } }
    })
  }

  /// Import... can start one now. While setup covers any window the app starts none.
  var canImport: Bool {
    isDataAvailable && !isImportRunning && !hasSheet && shell?.isShowingOnboarding == false
      && shell?.isSetupShowingAnywhere?() != true
  }

  // MARK: Buttons

  func press(_ step: FirstPageState.Step) {
    guard let shell else { return }
    shell.commandBar.hide()                           // the click took its window's focus already, or the keyboard did
    switch step {
    case .importData:
      if canImport { shell.onImportFromFirstPage?() }
    case .defaultBrowser:
      guard send(.promptOpened) else { return }
      Task { [weak self, services] in
        await services.makeDefaultBrowser()
        self?.send(.promptClosed(isDefault: services.isDefaultBrowser()))
      }
    case .extensions: shell.openInNewTab(webStoreURL)
    }
  }

  // MARK: What happens

  @discardableResult
  func send(_ event: FirstPageState.Event) -> Bool {
    let before = state
    guard state.send(event) else { return false }
    for row in state.rows where row.phase != before.phase(of: row.step) {
      switch row.phase {
      case .asking: announce(FirstPageCopy.asking)
      case .done: announce(FirstPageCopy.doneAnnouncement(row.step))
      case .offered: break
      }
    }
    changed()
    return true
  }

  /// Arkt is active again, perhaps after a visit to System Settings.
  private func checkAgain() {
    if state.phase(of: .defaultBrowser) != nil { send(.defaultChecked(isDefault: services.isDefaultBrowser())) }
    guard state.phase(of: .importData) == .offered, dataCheck == nil else { return }
    dataCheck = Task { [weak self, services] in
      let found = await services.hasBrowserData()
      guard let self, !Task.isCancelled else { return }
      dataCheck = nil
      isDataAvailable = found
    }
  }

  /// The rows or what they allow changed: the page draws them again.
  func changed() { shell?.refreshEmptyPage() }

  private func announce(_ text: String) {
    announcements.append(text)
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }
}
