import AppKit

/// The app's sidebar banner (#648): one model, and in every browser window a banner row above the bottom bar and an
/// announcement popover. The window set attaches each window it builds. The model holds the notice source, so the
/// updater (#126) replaces only the source.
@MainActor
public final class SidebarBannerCenter {
  public let model: SidebarBannerModel
  /// The downloads a restart would stop, over all windows (#722). The window set connects it to the app's Downloads.
  public var runningDownloadCount: @MainActor () -> Int = { 0 }
  /// Whether a change is not on disk yet; then Restart runs `saveBeforeRestart` first, which hears whether it failed
  /// (#928). The app connects both.
  public var hasUnsavedChanges: @MainActor () -> Bool = { false }
  public var saveBeforeRestart: @MainActor (@escaping @MainActor (Bool) -> Void) -> Void = { $0(false) }
  /// Nothing restarts after all; what the save prepared for the quit can go.
  public var onRestartDeclined: @MainActor () -> Void = {}
  /// A quit is being decided: its question is the one open question, so Restart asks nothing.
  public var isQuitAsking: @MainActor () -> Bool = { false }
  /// Restart asks its own question, so the one about the last Incognito window goes (#557).
  var withdrawCloseQuestion: @MainActor () -> Void = {}
  /// Brings Arkt to the front with the question. Tests replace it.
  var activate: @MainActor () -> Void = { NSApp.comeForward() }
  /// The question before a restart; one for the whole app.
  private(set) var restartSheet: DialogSheet?
  /// The save before the question, by the window that asked for it, and whether a quit waits for the question.
  private var saving: (id: UUID, window: ObjectIdentifier, isQuitWaiting: Bool)?
  private var powerOffObserver: (any NSObjectProtocol)?
  private let powerOffCenter: NotificationCenter
  private var attachments: [SidebarBannerAttachment] = []

  public convenience init(model: SidebarBannerModel) {
    self.init(model: model, powerOff: NSWorkspace.shared.notificationCenter)
  }

  /// Tests pass their own center for `NSWorkspace.willPowerOffNotification`.
  init(model: SidebarBannerModel, powerOff center: NotificationCenter) {
    self.model = model
    powerOffCenter = center
    // A logout never waits for the question, and is no Restart: Arkt does not start again.
    powerOffObserver = center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil,
                                          queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.withdraw() }
    }
  }

  isolated deinit {
    if let powerOffObserver { powerOffCenter.removeObserver(powerOffObserver) }
  }

  /// Gives `controller`'s sidebar the banner, showing the current notice without motion. The window's attachment
  /// goes when the window closes.
  public func attach(to controller: ShellWindowController) {
    attachments.removeAll { $0.controller == nil || $0.controller?.isClosed == true }
    let attachment = SidebarBannerAttachment(model: model, controller: controller)
    attachment.onRestart = { [weak self, weak controller] in
      guard let window = controller?.window else { return }
      self?.restart(from: window)
    }
    attachment.onWindowClose = { [weak self, weak attachment, weak controller] in
      if let window = controller?.window { self?.windowWillClose(window) }
      self?.attachments.removeAll { $0 === attachment || $0.controller == nil }
    }
    attachments.append(attachment)
    model.windowAttached()
  }

  private func windowWillClose(_ window: NSWindow) {
    if restartSheet?.window?.sheetParent === window || saving?.window == ObjectIdentifier(window) { withdraw() }
  }

  /// Restart in `window`'s banner: at once, or after one question when changes cannot be saved or downloads run.
  private func restart(from window: NSWindow) {
    guard !bringForward(forQuit: false), !isQuitAsking(), let notice = model.current else { return }
    withdrawCloseQuestion()
    guard hasUnsavedChanges() else { return decide(notice, isUnsaved: false, on: window) }
    let id = UUID()
    saving = (id, ObjectIdentifier(window), false)
    saveBeforeRestart { [weak self, weak window] isUnsaved in
      guard let self else { return }
      guard let saving = self.saving, saving.id == id else {
        // Withdrawn, perhaps before the save began: take back what it prepared, unless a later question needs it.
        if self.saving == nil, self.restartSheet == nil, !self.isQuitAsking() { self.onRestartDeclined() }
        return
      }
      self.saving = nil
      guard let window, self.model.isOffered(notice) else { return self.onRestartDeclined() }
      self.decide(notice, isUnsaved: isUnsaved, on: window)
      if saving.isQuitWaiting { _ = self.bringForward(forQuit: true) }
    }
  }

  /// The question stays as asked when downloads finish meanwhile, and goes when its notice does.
  private func decide(_ notice: SidebarNotice, isUnsaved: Bool, on window: NSWindow) {
    let count = runningDownloadCount()
    guard isUnsaved || count > 0 else { return model.perform(notice) }
    guard window.attachedSheet == nil else { return onRestartDeclined() }
    let sheet = DialogSheet(content: isUnsaved ? .restartUnsaved(stoppingDownloads: count)
                              : .restart(stoppingDownloads: count))
    // Else AppKit refuses a quit while the sheet is up, before Arkt hears of it.
    sheet.window?.preventsApplicationTerminationWhenModal = false
    sheet.onAnswer = { [weak self] answer in
      self?.restartSheet = nil
      self?.model.onRefresh = nil
      if answer == .primary { self?.model.perform(notice) } else { self?.onRestartDeclined() }
    }
    restartSheet = sheet
    model.onRefresh = { [weak self] in
      guard let self else { return }
      // The failed save puts its own notice in front; that is what this question is about.
      if !(isUnsaved ? model.isOffered(notice) : model.current == notice) { withdraw() }
    }
    sheet.begin(on: window)
  }

  /// The attachment of `controller` (tests).
  func attachment(of controller: ShellWindowController) -> SidebarBannerAttachment? {
    attachments.first { $0.controller === controller }
  }
}

extension SidebarBannerCenter: RestartQuestion {
  /// True also while the save before the question runs: a quit then waits for what Restart asks, and the question
  /// comes forward once it opens.
  public func bringForward(forQuit: Bool) -> Bool {
    if let asking = restartSheet?.window?.sheetParent {
      if forQuit { activate() }
      if asking.isMiniaturized { asking.deminiaturize(nil) }
      asking.makeKeyAndOrderFront(nil)
      return true
    }
    if forQuit { saving?.isQuitWaiting = true }
    return saving != nil
  }

  /// Takes the question away without an answer, and the save's result with it.
  public func withdraw() {
    guard restartSheet != nil || saving != nil else { return }
    saving = nil
    model.onRefresh = nil
    restartSheet?.dismiss()
    restartSheet = nil
    onRestartDeclined()
  }
}

/// One window's banner: follows the model, and routes the row's Restart, close and click (the popover).
@MainActor
final class SidebarBannerAttachment {
  weak var controller: ShellWindowController?
  let popover = SidebarBannerPopover()
  /// Restart was pressed in this window's banner.
  var onRestart: (@MainActor () -> Void)?
  /// The window is closing: the center lets go of this attachment.
  var onWindowClose: (@MainActor () -> Void)?
  private let model: SidebarBannerModel
  private var observation: SidebarBannerObservation?
  private var closeObserver: (any NSObjectProtocol)?

  init(model: SidebarBannerModel, controller: ShellWindowController) {
    self.model = model
    self.controller = controller
    let container = controller.sidebarController.view
    let banner = container.banner
    banner.onAction = { [weak self] in self?.onRestart?() }
    banner.onDismiss = { [weak model] in model?.dismiss() }
    banner.onOpen = { [weak self] in self?.togglePopover() }
    popover.reduceMotion = model.reduceMotion
    popover.onAction = { [weak model] in model?.performAction() }
    popover.onDismiss = { [weak model] in model?.dismiss() }
    container.setBanner(model.current, animated: false, reduceMotion: model.reduceMotion())
    observation = model.addObserver { [weak self] notice in self?.show(notice) }
    closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: controller.window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.windowWillClose() }
    }
  }

  isolated deinit {
    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
  }

  /// Stops following the model (a closed window never updates its banner again) and tells the center.
  private func windowWillClose() {
    observation?.cancel()
    observation = nil
    popover.hide()
    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    closeObserver = nil
    onWindowClose?()
  }

  private func show(_ notice: SidebarNotice?) {
    guard let controller, !controller.isClosed else { return }
    let container = controller.sidebarController.view
    if popover.notice != notice { popover.hide() }
    container.setBanner(notice, animated: true, reduceMotion: model.reduceMotion())
  }

  func togglePopover() {
    guard let container = controller?.sidebarController.view, let notice = container.banner.notice,
          !notice.isUpdate else { return }
    if popover.isShown {
      popover.hide()
    } else {
      popover.show(notice, beside: container.banner.row, flavor: container.flavor)
    }
  }
}
