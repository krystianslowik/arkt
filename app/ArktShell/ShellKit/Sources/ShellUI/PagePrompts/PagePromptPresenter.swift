import AppKit
import EngineAPI

/// Shows what each page asks for (#122, design/page-prompts) and answers the engine. A prompt belongs to its tab: it
/// waits while the tab is not on screen, moves with it to another window, and ends without an answer from here when the
/// engine ends it. One sheet is up per page; the next waits behind it, and all of them behind a dialog of the page's
/// own scripts and while the page is in HTML fullscreen, where the address is out of sight. What the page goes on
/// without is a card among the page's messages (`showCards`).
@MainActor
final class PagePromptPresenter {
  private let engine: any EngineClient
  private let anchor: @MainActor (TabID) -> NSView?
  let host: AnchoredPanelHost
  private(set) var queues: [TabID: PagePromptQueue] = [:]
  /// What the user did in sheets that went away without an answer, until the prompt is over.
  private var setAside: [PagePromptID: PagePromptDraft] = [:]

  /// The window's pages are private.
  var isPrivate: @MainActor () -> Bool = { false }
  /// A dialog of the page itself is up.
  var dialogIsUp: @MainActor (TabID) -> Bool = { _ in false }
  /// The page is in front in this window, and nobody types elsewhere in it.
  var mayTakeKeyboard: @MainActor (TabID) -> Bool = { _ in true }
  /// The name of another tab that a reload takes along; nil for one of any private window.
  var tabTitle: @MainActor (TabID) -> String? = { _ in nil }
  /// Opens a page in a new tab in front, private from a private window.
  var openLink: @MainActor (URL) -> Void = { _ in }
  /// Hands over the page's cards, all of them; `MessagePresenter` shows them in its queue.
  var showCards: @MainActor (TabID, [PagePrompt]) -> Void = { _, _ in }
  /// The sites that were told this Mac is almost full since Arkt started, in any normal window. A private window keeps
  /// its own and forgets them with itself, so no other window shows by its silence what this one opened.
  var fullDisk = FullDiskNotices.shared
  private let ownFullDisk = FullDiskNotices()
  private var fullDiskNotices: FullDiskNotices { isPrivate() ? ownFullDisk : fullDisk }
  /// Seconds since a key was last pressed. Tests set it.
  var secondsSinceKey: @MainActor () -> TimeInterval = {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
  }
  /// A page may ask, or go on to one that asks, while one types in it: only this long after the last key does its sheet
  /// take the keyboard. Not so where the user just went to the page that asks.
  static let typingPause: TimeInterval = 1

  /// Handed to each sheet. Tests set them.
  var reduceMotion: (@MainActor () -> Bool)?
  var clock: (@MainActor () -> TimeInterval)?
  var isOnScreen: (@MainActor () -> Bool)?
  var dimExitDuration: CFTimeInterval?

  init(engine: any EngineClient, anchor: @escaping @MainActor (TabID) -> NSView?,
       windowIsVisible: @escaping @MainActor (NSWindow) -> Bool = { $0.isVisible }) {
    self.engine = engine
    self.anchor = anchor
    host = AnchoredPanelHost(anchor: anchor, windowIsVisible: windowIsVisible)
    host.refresh = { [weak self] in self?.refresh() }
  }

  func sheet(for tab: TabID) -> PagePromptSheet? { host.anyPanel(for: tab) as? PagePromptSheet }

  func handle(_ event: EngineEvent) {
    switch event {
    case .pagePromptRequested(let prompt):
      guard prompt.isShown(inPrivateWindow: isPrivate()), !fullDiskNotices.wasTold(prompt) else {
        engine.pagePrompts?.respond(toPagePrompt: prompt.id, .dismiss)
        return
      }
      queues[prompt.tab, default: PagePromptQueue()].add(prompt)
      present(prompt.tab)
    case .pagePromptChanged(let prompt):
      queues[prompt.tab]?.change(prompt)
      present(prompt.tab)
    case .pagePromptEnded(let tab, let id):
      guard queues[tab]?[id] != nil else { return }
      forget(id, of: tab)
      present(tab)
    case .dialogRequested(let dialog):
      present(dialog.tab)
    case .dialogEnded(let tab, _), .tabFullscreenChanged(let tab, _):
      present(tab)
    default:
      break
    }
  }

  /// A dialog of the page is about to come up: the sheet goes first, so that the dialog takes the dim over and not the
  /// other way around.
  func makeRoom(for dialog: EngineEvent) {
    if case .dialogRequested(let dialog) = dialog { host.dismiss(dialog.tab) }
  }

  private func forget(_ id: PagePromptID, of tab: TabID) {
    queues[tab]?.remove(id)
    if queues[tab]?.isEmpty == true { queues[tab] = nil }
    // The sheet goes first: what it sets aside belongs to a prompt that is over.
    if sheet(for: tab)?.prompt.id == id { host.dismiss(tab, keyboard: false) }
    setAside[id] = nil
  }

  // MARK: Moving to another window

  /// Takes the prompts of a page that moves here, before it moves.
  func adopt(_ prompts: [PagePrompt]) {
    for prompt in prompts {
      if prompt.isShown(inPrivateWindow: isPrivate()) {
        queues[prompt.tab, default: PagePromptQueue()].add(prompt)
      } else {
        engine.pagePrompts?.respond(toPagePrompt: prompt.id, .dismiss)
      }
    }
    for tab in Set(prompts.map(\.tab)) { present(tab) }
  }

  /// Lets go of the prompts of a page that moves to another window, which adopts them. Nothing here answers them, and
  /// what was typed stays behind.
  @discardableResult
  func release(_ tab: TabID) -> [PagePrompt] {
    let prompts = queues.removeValue(forKey: tab)?.prompts ?? []
    host.dismiss(tab)
    showCards(tab, [])
    for prompt in prompts { setAside[prompt.id] = nil }
    return prompts
  }

  func pending(_ tab: TabID) -> [PagePrompt] { queues[tab]?.prompts ?? [] }

  // MARK: Placing

  func refresh() {
    host.beginRefresh()
    for tab in queues.keys { present(tab) }
  }

  func layoutDidFinish() { host.layoutDidFinish() }

  /// Takes every sheet down without answering, as the window goes away. Nothing shows here again.
  func closeAll() {
    queues = [:]
    host.dismissAll()
    setAside = [:]
  }

  /// F6 goes into the sheet of the page; false when none is up.
  func focusSheet(of tab: TabID) -> Bool {
    guard let sheet = sheet(for: tab), !sheet.panel.isKeyWindow else { return false }
    sheet.focus()
    return true
  }

  private func isFullscreen(_ tab: TabID) -> Bool { engine.snapshot(of: tab)?.isTabFullscreen == true }

  private func content(of prompt: PagePrompt) -> PagePromptContent { PagePromptContent(prompt, tabTitle: tabTitle) }

  /// `hadKeyboard`: the sheet before this one had it, so this one takes it over.
  private func present(_ tab: TabID, hadKeyboard: Bool = false) {
    showCards(tab, queues[tab]?.cards ?? [])
    guard let prompt = queues[tab]?.sheet, !dialogIsUp(tab), !isFullscreen(tab) else { return host.dismiss(tab) }
    if let sheet = sheet(for: tab) {
      if sheet.prompt.id == prompt.id { sheet.update(prompt, content: content(of: prompt)) } else { host.dismiss(tab) }
    }
    host.place(tab, maxWidth: PagePromptSheet.maxWidth) { width in
      let sheet = PagePromptSheet(draft: PagePromptDraft(prompt, after: setAside[prompt.id]),
                                  content: content(of: prompt), width: width)
      if let reduceMotion { sheet.reduceMotion = reduceMotion }
      if let clock { sheet.clock = clock }
      if let isOnScreen { sheet.isOnScreen = isOnScreen }
      if let dimExitDuration { sheet.dimExitDuration = dimExitDuration }
      sheet.onAnswer = { [weak self] answer, hadKeyboard in
        self?.answered(tab, prompt.id, answer, hadKeyboard: hadKeyboard)
      }
      sheet.onAction = { [weak self] action in self?.perform(action, for: prompt.id) }
      sheet.onSetAside = { [weak self] draft in self?.setAside[prompt.id] = draft }
      return sheet
    } show: { sheet, window, page, frame in
      sheet.show(over: window, page: page, anchoredTo: frame, takesKeyboard: hadKeyboard || takesKeyboard(prompt))
    }
  }

  private func takesKeyboard(_ prompt: PagePrompt) -> Bool {
    // Someone may still type in a page that hangs, and there is nothing to fill in.
    if case .unresponsive = prompt.request { return false }
    guard mayTakeKeyboard(prompt.tab) else { return false }
    if case .signIn(let signIn) = prompt.request, signIn.isForPage, signIn.startedByUser { return true }
    return secondsSinceKey() >= Self.typingPause
  }

  private func answered(_ tab: TabID, _ id: PagePromptID, _ answer: PagePromptAnswer, hadKeyboard: Bool) {
    guard queues[tab]?[id] != nil else { return }
    host.forget(tab)
    forget(id, of: tab)
    engine.pagePrompts?.respond(toPagePrompt: id, answer)
    present(tab, hadKeyboard: hadKeyboard)
    if hadKeyboard, sheet(for: tab) == nil { engine.focusPage(of: tab) }
  }

  /// The card of `prompt` is the one on screen now.
  func cardIsUp(_ prompt: PagePrompt) { fullDiskNotices.tell(prompt) }

  /// The answer from a card.
  func answerCard(_ id: PagePromptID, of tab: TabID, _ answer: PagePromptAnswer) {
    guard queues[tab]?[id] != nil else { return }
    forget(id, of: tab)
    engine.pagePrompts?.respond(toPagePrompt: id, answer)
    present(tab)
  }

  func perform(_ action: PagePromptView.Action, for id: PagePromptID) {
    switch action {
    case .showCertificate(let certificate): engine.pagePrompts?.showCertificate(certificate, of: id)
    case .searchAgain: engine.pagePrompts?.searchDevicesAgain(id)
    case .openBluetoothSettings: engine.pagePrompts?.openBluetoothSettings()
    case .openBluetoothPrivacySettings: engine.pagePrompts?.openBluetoothPrivacySettings()
    case .openLink(let url): openLink(url)
    case .openSystemSettings: break                              // only the card about what macOS blocks has it
    }
  }
}
