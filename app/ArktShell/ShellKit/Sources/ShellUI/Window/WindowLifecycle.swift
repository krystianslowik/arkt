import EngineAPI

/// A main window's close, and the engine window behind it, in one value (#883). What only exists while a close is
/// under way (the shown tabs still to stamp, a private window's noted pages, the row to show again) lives in its
/// phase and is dropped with it. One entry point, `send(_:)`; pairs it does not list are no-ops.
@MainActor
struct WindowLifecycle {
  enum Phase: Equatable { case open, closeRequested, engineClosing, closed }

  enum Event: Equatable {
    /// The close button or Close Window asks the engine. `note`: a private window's pages, while they are there.
    case closeRequested(note: ClosedPrivateWindow?)
    /// The user stayed at a leave-site prompt.
    case closeCancelled
    /// The first or a later page closed with the engine window. `note` as above.
    case pageClosedWithWindow(note: ClosedPrivateWindow?)
    /// That page was the current row's.
    case currentRowLeft(NodeID)
    /// A page this window opened or took over.
    case pageOpened
    /// The last page closed or moved to another window: the engine may close the emptied engine window.
    case lastPageLeft
    case engineWindowClosed(WindowCloseReason)
    /// The shell picked the successor of the engine's active tab; the engine's own pick is not followed.
    case reactivationExpected
    /// The expectation is over; nil: whichever is current, else only the one of that generation.
    case reactivationEnded(generation: Int?)
    case windowClosed
  }

  enum Effect: Equatable {
    case stampShownTabs
    case closeWindow
    case showAgain(NodeID)
  }

  /// The engine side of a window that is not closed.
  private struct EngineSide {
    /// The window let go of its last page (#300, #386): it stays open when the engine reports `.lastTabClosed` (#401).
    var keepsWindow = false
    /// The generation of the pending reactivation expectation.
    var reactivation: Int?
  }

  private enum State {
    case open(EngineSide)
    /// The engine was asked, and may hold the close behind prompts. `stamps`: no page has closed yet, so a cancelled
    /// close stamps nothing (decision 10).
    case closeRequested(EngineSide, stamps: Bool, note: ClosedPrivateWindow?)
    /// The engine closes, or has closed, its window without a request from here, or after the last answer.
    case engineClosing(EngineSide, reshow: NodeID?, note: ClosedPrivateWindow?)
    case closed
  }

  private var state = State.open(EngineSide())
  private(set) var reactivationGeneration = 0

  var phase: Phase {
    switch state {
    case .open: .open
    case .closeRequested: .closeRequested
    case .engineClosing: .engineClosing
    case .closed: .closed
    }
  }

  var keepsWindowWithoutEngine: Bool { side?.keepsWindow ?? false }
  var expectsEngineReactivation: Bool { side?.reactivation != nil }

  /// The current row whose page went with an engine window this window keeps going without (#386): a page opened in
  /// the closing window, such as the sibling a Cmd-W makes current. It is shown again once that window has closed.
  var nodeToReshow: NodeID? { if case .engineClosing(_, let reshow, _) = state { reshow } else { nil } }

  /// The pages of a closing private window, noted before they closed (#746).
  var closingPrivateWindow: ClosedPrivateWindow? {
    switch state {
    case .closeRequested(_, _, let note), .engineClosing(_, _, let note): note
    case .open, .closed: nil
    }
  }

  private var side: EngineSide? {
    get {
      switch state {
      case .open(let side), .closeRequested(let side, _, _), .engineClosing(let side, _, _): side
      case .closed: nil
      }
    }
    set {
      guard let newValue else { return }
      switch state {
      case .open: state = .open(newValue)
      case .closeRequested(_, let stamps, let note): state = .closeRequested(newValue, stamps: stamps, note: note)
      case .engineClosing(_, let reshow, let note): state = .engineClosing(newValue, reshow: reshow, note: note)
      case .closed: break
      }
    }
  }

  @discardableResult
  mutating func send(_ event: Event) -> Effect? {
    #if DEBUG
    let before = phase
    defer { record(from: before) }
    #endif
    switch (state, event) {
    case (.closed, _):
      return nil
    case (_, .windowClosed):
      state = .closed
    case (_, .closeRequested(let note)):
      // The engine shows each page it prompts: that is not the pick an earlier Cmd-W still waits for.
      state = .closeRequested(EngineSide(keepsWindow: keepsWindowWithoutEngine), stamps: true,
                              note: closingPrivateWindow ?? note)
    case (.closeRequested(let side, _, _), .closeCancelled), (.engineClosing(let side, _, _), .closeCancelled):
      state = .open(side)
    case (.closeRequested(let side, let stamps, let held), .pageClosedWithWindow(let note)):
      state = .closeRequested(side, stamps: false, note: held ?? note)
      return stamps ? .stampShownTabs : nil
    case (.open(let side), .pageClosedWithWindow(let note)):
      state = .engineClosing(side, reshow: nil, note: note)
    case (.engineClosing(let side, _, let note), .currentRowLeft(let node)) where side.keepsWindow:
      state = .engineClosing(side, reshow: node, note: note)
    case (_, .pageOpened):
      side?.keepsWindow = false
    case (_, .lastPageLeft):
      side?.keepsWindow = true
    case (_, .reactivationExpected):
      let generation = reactivationGeneration + 1
      reactivationGeneration = generation
      side?.reactivation = generation
    case (_, .reactivationEnded(let generation)) where generation == nil || generation == side?.reactivation:
      side?.reactivation = nil
    case (_, .engineWindowClosed(let reason)):
      return engineWindowClosed(reason)
    default:
      return nil
    }
    return nil
  }

  /// A window emptied by its last page stays open without an engine window; the next page it shows makes a new one.
  /// Every other close takes the window with it, and so does one the user asked for.
  private mutating func engineWindowClosed(_ reason: WindowCloseReason) -> Effect? {
    guard reason == .lastTabClosed, keepsWindowWithoutEngine, phase != .closeRequested else {
      state = .engineClosing(EngineSide(), reshow: nil, note: closingPrivateWindow)
      return .closeWindow
    }
    defer { state = .open(EngineSide()) }
    if case .engineClosing(_, let reshow?, _) = state { return .showAgain(reshow) }
    return nil
  }

  #if DEBUG
  /// The last 32 phase changes, for tests and debugging. Debug builds only; names of phases, never pages.
  private(set) var log: [String] = []

  private mutating func record(from before: Phase) {
    guard phase != before else { return }
    log.append("\(before) -> \(phase)")
    if log.count > 32 { log.removeFirst(log.count - 32) }
  }
  #endif
}

extension ShellWindowController {
  /// A close was requested for the whole window and is held behind a prompt: tabs the engine opens in it meanwhile get
  /// no row (they would outlive the window in the sidebar).
  var isWindowCloseRequested: Bool { lifecycle.phase == .closeRequested }
  /// The window closed. A closed controller is not shown again (its command bar and pager released their display
  /// links); the app builds a new window instead (#241: Dock reopen).
  public var isClosed: Bool { lifecycle.phase == .closed }
  /// This window let go of its last page: it moved to another window (#300), or it closed (#386; Chromium closes a
  /// `Browser` with its last tab).
  var keepsWindowWithoutEngine: Bool { lifecycle.keepsWindowWithoutEngine }
  /// The engine's active tab closed while the window still had tabs: the engine's own pick of the next active tab is
  /// not followed (the shell picks the successor), it is answered with the shell's current tab. In-process engines
  /// report their pick after the shell's own activation, Chromium one task later, and none when the pick is already
  /// the active tab, so the expectation also lapses after `reactivationGrace` (`expectEngineReactivation()`).
  var expectsEngineReactivation: Bool { lifecycle.expectsEngineReactivation }

  /// A page went with the engine window. The shown tabs are stamped before the first one leaves, not when the close
  /// was asked for: a close the user cancels at a leave-site prompt stamps nothing (decision 10; PR #274 review).
  func pageClosedWithWindow() {
    let note = lifecycle.closingPrivateWindow == nil ? closedPrivateWindowRecord : nil
    guard lifecycle.send(.pageClosedWithWindow(note: note)) == .stampShownTabs else { return }
    for shown in shownNodes { onTabHidden?(shown) }
  }
}
