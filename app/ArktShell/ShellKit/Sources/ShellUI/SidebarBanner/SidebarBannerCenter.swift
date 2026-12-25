import AppKit

/// The app's sidebar banner (#648): one model, and in every browser window a banner row above the bottom bar and an
/// announcement popover. The window set attaches each window it builds. The model holds the notice source, so the
/// updater (#126) replaces only the source.
@MainActor
public final class SidebarBannerCenter {
  public let model: SidebarBannerModel
  /// The downloads a restart would stop, over all windows (#722). The window set connects it to the app's Downloads.
  public var activeDownloadCount: @MainActor () -> Int = { 0 }
  /// The question before a restart that stops downloads; one for the whole app.
  private(set) var restartSheet: DialogSheet?
  private var restartObservation: SidebarBannerObservation?
  private var attachments: [SidebarBannerAttachment] = []

  public init(model: SidebarBannerModel) {
    self.model = model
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
      if let window = controller?.window, self?.restartSheet?.window?.sheetParent === window {
        self?.closeRestartSheet()
      }
      self?.attachments.removeAll { $0 === attachment || $0.controller == nil }
    }
    attachments.append(attachment)
    model.windowAttached()
  }

  /// Restart in `window`'s banner: at once, or after the question while downloads run. The question stays as asked when
  /// downloads finish meanwhile, and goes when its notice does.
  private func restart(from window: NSWindow) {
    if let asking = restartSheet?.window?.sheetParent {
      asking.makeKeyAndOrderFront(nil)
      return
    }
    let count = activeDownloadCount()
    guard count > 0, let notice = model.current else { return model.performAction() }
    guard window.attachedSheet == nil else { return }
    let sheet = DialogSheet(content: .restart(stoppingDownloads: count))
    sheet.onAnswer = { [weak self] answer in
      self?.restartSheet = nil
      self?.restartObservation = nil
      if answer == .primary { self?.model.performAction() }
    }
    restartSheet = sheet
    restartObservation = model.addObserver { [weak self] current in
      if current != notice { self?.closeRestartSheet() }
    }
    sheet.begin(on: window)
  }

  /// Takes the question away without an answer.
  func closeRestartSheet() {
    restartObservation = nil
    restartSheet?.dismiss()
    restartSheet = nil
  }

  /// The attachment of `controller` (tests).
  func attachment(of controller: ShellWindowController) -> SidebarBannerAttachment? {
    attachments.first { $0.controller === controller }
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
