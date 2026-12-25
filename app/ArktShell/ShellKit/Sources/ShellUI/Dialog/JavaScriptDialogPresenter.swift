import AppKit
import EngineAPI

// A page's `alert()`, `confirm()` and `prompt()` in the shell's dialog system (#400, docs/design/alerts-sheets-toasts.md
// section 3.3): the engine reports the request with Chromium's own strings, and the shell draws it as a tab-modal
// panel hung from the top edge of the page that asked, with the page dimmed under it while it is up (#693,
// design/extensions, `surf-dialog`). A page's leave-site prompt (`beforeunload`, #584) is the same panel; Stay
// takes Return there.

extension DialogContent {
  /// The dialog for a page's request. The title, message and button titles are the engine's. OK is the Return default;
  /// Escape answers Cancel, which for an alert (OK only) is its one answer. The body scrolls past `bodyMaxHeight`,
  /// since Chromium allows 24 lines of 80 characters.
  public static func javaScriptDialog(_ dialog: JavaScriptDialog, width: CGFloat = 420) -> DialogContent {
    if dialog.kind == .beforeUnload { return leaveSite(dialog, width: width) }
    return DialogContent(title: dialog.title, paragraphs: dialog.message.isEmpty ? [] : [.init(dialog.message)],
                  primaryTitle: dialog.acceptTitle, cancelTitle: dialog.cancelTitle, defaultButton: .primary,
                  width: width,
                  input: dialog.defaultPromptText.map {
                    .init(text: $0, accessibilityLabel: fieldName(for: dialog))
                  },
                  bodyMaxHeight: 240)
  }

  /// The longest question that also names its prompt's field.
  static let fieldNameLimit = 120

  /// A prompt's field is named by its question. A long one, or one of several lines, stands in the text above the
  /// field; as a name VoiceOver would read all of it again on every focus, so the title stands in.
  private static func fieldName(for dialog: JavaScriptDialog) -> String {
    let question = dialog.message.trimmingCharacters(in: .whitespacesAndNewlines)
    let fits = !question.isEmpty && question.count <= fieldNameLimit && !question.contains(where: \.isNewline)
    return fits ? question : dialog.title
  }

  /// How long after a leave-site prompt appears that presses and Return are ignored, so a click that was already on
  /// its way (a second click on the close button, a click in the page right after Cmd-W) cannot hit Leave. Escape is
  /// not held: it stays, which is always safe.
  public static let leaveSiteInputProtection: TimeInterval = 0.3

  /// The leave-site prompt (#584): Leave is the action, red and without Return, because it loses what was typed
  /// (#1196); Stay is Cancel and takes Return. Escape stays too: closing the prompt must never close the page. The
  /// titles are the engine's; "Stay" stands in only for an engine that sends no decline title.
  private static func leaveSite(_ dialog: JavaScriptDialog, width: CGFloat) -> DialogContent {
    DialogContent(title: dialog.title, paragraphs: dialog.message.isEmpty ? [] : [.init(dialog.message)],
                  primaryTitle: dialog.acceptTitle, cancelTitle: dialog.cancelTitle ?? "Stay", defaultButton: .cancel,
                  isDestructive: true, escapeAnswersCancel: true, width: width, bodyMaxHeight: 240,
                  inputProtection: leaveSiteInputProtection)
  }
}

extension JavaScriptDialog {
  /// What the page's call returns for `answer`: an alert's one answer is OK (also Escape); a confirm's Cancel is false;
  /// a prompt's text goes with OK only.
  /// A leave-site prompt leaves only on Leave; Stay and Escape keep the page.
  func response(for answer: DialogContent.Answer, input: String?) -> (accepted: Bool, userInput: String?) {
    if kind == .beforeUnload { return (answer == .primary, nil) }
    let accepted = kind == .alert || answer != .cancel
    return (accepted, accepted && kind == .prompt ? input : nil)
  }

  /// Where the dialog's panel sits on the page: every kind hangs from the card's top edge (#584, #693).
  var panelAttachment: DialogPanel.Attachment { .topEdge }
}

/// Shows each pending JavaScript dialog of the tabs the window shows, one per tab, over its dimmed page, and answers
/// the engine. The dim belongs to the panel, so it fades out whenever the panel goes: an answer, the engine's end, the
/// tab leaving the screen, a release to another window, the window closing. A dialog
/// of a tab that is not on screen stays pending without a panel and appears when the tab is shown (`refresh()`), as
/// Chromium keeps a background tab's `alert()` pending. The engine ends a dialog on its own (a navigation, a later
/// dialog, the tab closing); that closes the panel without an answer, and an answer that races the end is dropped by
/// the engine.
@MainActor
public final class JavaScriptDialogPresenter {
  /// The page view a tab's dialog points at: the panel hangs from its top edge (below any infobar rows), 12 pt from
  /// its leading edge.
  public typealias Anchor = NSView

  private let engine: any EngineClient
  let host: AnchoredPanelHost
  /// The unanswered dialog of each tab.
  public private(set) var pending: [TabID: JavaScriptDialog] = [:]
  /// Reduce Motion, handed to each panel at its entrance. Tests set it.
  var reduceMotion: (@MainActor () -> Bool)?
  /// The clock of a leave-site prompt's input protection, handed to each panel. Tests set it.
  var clock: (@MainActor () -> TimeInterval)?
  /// How long a page's dim takes to leave, handed to each panel. Tests set 0 to end it at once.
  var dimExitDuration: CFTimeInterval?
  /// Whether a panel's window is really visible (not occluded), handed to each panel. Tests set it.
  var isOnScreen: (@MainActor () -> Bool)?

  /// `anchor` returns the view of a tab that is on screen in a window, nil for one that is not.
  public init(engine: any EngineClient, anchor: @escaping @MainActor (TabID) -> Anchor?,
              windowIsVisible: @escaping @MainActor (NSWindow) -> Bool = { $0.isVisible }) {
    self.engine = engine
    host = AnchoredPanelHost(anchor: anchor, windowIsVisible: windowIsVisible)
    host.refresh = { [weak self] in self?.refresh() }
    host.willDismiss = { [weak self] tab, panel in
      // A prompt's typed text stays as the dialog's text, so the panel that comes back (or the window that adopts the
      // dialog) shows it.
      if self?.pending[tab]?.kind == .prompt { self?.pending[tab]?.defaultPromptText = panel.inputText }
    }
  }

  /// The tab whose panel is up, for tests and accessibility.
  public func panel(for tab: TabID) -> DialogPanel? { host.panel(for: tab) }

  public func handle(_ event: EngineEvent) {
    switch event {
    case .dialogRequested(let dialog):
      adopt(dialog)
    case .dialogEnded(let tab, let id):
      guard pending[tab]?.id == id else { return }
      pending[tab] = nil
      host.dismiss(tab)
    default:
      break
    }
  }

  /// Takes `dialog` as this window's pending dialog of its tab and shows its panel if the tab is on screen. A dialog
  /// the engine just raised, or one that came with a tab moved here (`release(_:)` of the window it left).
  public func adopt(_ dialog: JavaScriptDialog) {
    if pending[dialog.tab] != nil { host.dismiss(dialog.tab) }
    pending[dialog.tab] = dialog
    present(dialog.tab)
  }

  /// Lets go of the tab's pending dialog because the tab moves to another window, which adopts it. The panel goes at
  /// once and nothing here can answer the dialog afterwards, so the answer reaches the page once, from the panel of
  /// the window that adopts it. A prompt's text typed so far becomes the dialog's initial text there. Nil when the tab
  /// has no pending dialog.
  public func release(_ tab: TabID) -> JavaScriptDialog? {
    guard var dialog = pending.removeValue(forKey: tab) else { return nil }
    if dialog.kind == .prompt, let typed = host.panel(for: tab)?.inputText { dialog.defaultPromptText = typed }
    host.dismiss(tab)
    return dialog
  }

  /// Shows the panels of tabs that came on screen, moves those whose page moved, and takes down those whose tab left.
  public func refresh() {
    host.beginRefresh()
    for tab in pending.keys { present(tab) }
  }

  /// The window finished a layout pass: a dialog that found no page view to point at tries again, since the view may
  /// have arrived with it. Nothing pending, or every dialog placed: nothing happens.
  public func layoutDidFinish() {
    host.layoutDidFinish()
  }

  /// Takes every panel down without answering, as the window goes away.
  public func closeAll() {
    host.dismissAll()
  }

  private func present(_ tab: TabID) {
    guard let dialog = pending[tab] else { return }
    host.place(tab, maxWidth: 420) { width in
      let panel = DialogPanel(content: .javaScriptDialog(dialog, width: width), attachment: dialog.panelAttachment)
      if let reduceMotion { panel.reduceMotion = reduceMotion }
      if let clock { panel.clock = clock }
      if let isOnScreen { panel.isOnScreen = isOnScreen }
      panel.onAnswer = { [weak self, weak panel] answer in
        self?.answered(tab, dialog, answer, input: panel?.inputText)
      }
      return panel
    } show: { [weak self] panel, window, page, frame in
      panel.dimmedPage = page
      if let dimExitDuration = self?.dimExitDuration { panel.dimExitDuration = dimExitDuration }
      panel.show(over: window, anchoredTo: frame, takesFocus: true)
    }
  }

  private func answered(_ tab: TabID, _ dialog: JavaScriptDialog, _ answer: DialogContent.Answer, input: String?) {
    guard pending[tab]?.id == dialog.id else { return }
    pending[tab] = nil
    host.forget(tab)
    let response = dialog.response(for: answer, input: input)
    engine.respond(to: dialog.id, accepted: response.accepted, userInput: response.userInput)
    engine.focusPage(of: tab)
  }
}
