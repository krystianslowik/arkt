import EngineAPI

/// A main window's close, and the engine windows behind it, in one value (#883, #101). What only exists while a close
/// is under way (the shown tabs still to stamp, a private window's noted pages, the row to show again) lives in its
/// phase and is dropped with it. One entry point, `send(_:in:)`; pairs it does not list are no-ops.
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
    /// The only engine window the window had.
    case engineWindowClosed(WindowCloseReason)
    /// One of several (#101): the window stays for the others.
    case oneEngineWindowClosed(WindowCloseReason)
    /// The shell picked the successor of the engine's active tab; the engine's own pick is not followed.
    case reactivationExpected
    /// The expectation is over; nil: whichever is current, else only the one of that generation.
    case reactivationEnded(generation: Int?)
    case windowClosed
  }

  enum Effect: Equatable {
    case stampShownTabs
    case closeWindow
    /// The close goes on with the next engine window (#101).
    case closeNextEngineWindow
    case showAgain(NodeID)
  }

  /// One engine window's side of a window that is not closed.
  struct EngineSide: Equatable {
    /// The window let go of its last page (#300, #386): it stays open when the engine reports `.lastTabClosed` (#401).
    var keepsWindow = false
    /// The generation of the pending reactivation expectation.
    var reactivation: Int?
  }

  private enum State {
    case open
    /// The engine was asked, and may hold the close behind prompts. `stamps`: no page has closed yet, so a cancelled
    /// close stamps nothing (decision 10).
    case closeRequested(stamps: Bool, note: ClosedPrivateWindow?)
    /// The engine closes, or has closed, its window without a request from here, or after the last answer.
    case engineClosing(reshow: NodeID?, note: ClosedPrivateWindow?)
    case closed
  }

  private var state = State.open
  /// By profile; a missing one is a fresh one.
  private var sides: [EngineProfileID: EngineSide] = [:]
  private(set) var reactivationGeneration = 0

  var phase: Phase {
    switch state {
    case .open: .open
    case .closeRequested: .closeRequested
    case .engineClosing: .engineClosing
    case .closed: .closed
    }
  }

  func side(of profile: EngineProfileID) -> EngineSide { sides[profile] ?? EngineSide() }
  /// Every engine window let go of its last page.
  var keepsWindowWithoutEngine: Bool { !sides.isEmpty && sides.values.allSatisfy(\.keepsWindow) }
  /// Any engine window's own pick of an active tab is still awaited.
  var expectsEngineReactivation: Bool { sides.values.contains { $0.reactivation != nil } }

  /// The current row whose page went with an engine window this window keeps going without (#386): a page opened in
  /// the closing window, such as the sibling a Cmd-W makes current. It is shown again once that window has closed.
  var nodeToReshow: NodeID? { if case .engineClosing(let reshow, _) = state { reshow } else { nil } }

  /// The pages of a closing private window, noted before they closed (#746).
  var closingPrivateWindow: ClosedPrivateWindow? {
    switch state {
    case .closeRequested(_, let note), .engineClosing(_, let note): note
    case .open, .closed: nil
    }
  }

  /// `profile`: whose engine window the event is about; the close of the whole window is about every one.
  @discardableResult
  mutating func send(_ event: Event, in profile: EngineProfileID = .default) -> Effect? {
    #if DEBUG
    let before = phase
    defer { record(from: before) }
    #endif
    switch (state, event) {
    case (.closed, _):
      return nil
    case (_, .windowClosed):
      state = .closed
      sides = [:]
    case (_, .closeRequested(let note)):
      // The engine shows each page it prompts: that is not the pick an earlier Cmd-W still waits for.
      for profile in sides.keys { sides[profile]?.reactivation = nil }
      state = .closeRequested(stamps: true, note: closingPrivateWindow ?? note)
    case (.closeRequested, .closeCancelled), (.engineClosing, .closeCancelled):
      state = .open
    case (.closeRequested(let stamps, let held), .pageClosedWithWindow(let note)):
      state = .closeRequested(stamps: false, note: held ?? note)
      return stamps ? .stampShownTabs : nil
    case (.open, .pageClosedWithWindow(let note)):
      state = .engineClosing(reshow: nil, note: note)
    case (.engineClosing(_, let note), .currentRowLeft(let node)) where side(of: profile).keepsWindow:
      state = .engineClosing(reshow: node, note: note)
    case (_, .pageOpened):
      sides[profile, default: EngineSide()].keepsWindow = false
    case (_, .lastPageLeft):
      sides[profile, default: EngineSide()].keepsWindow = true
    case (_, .reactivationExpected):
      let generation = reactivationGeneration + 1
      reactivationGeneration = generation
      sides[profile, default: EngineSide()].reactivation = generation
    case (_, .reactivationEnded(let generation))
      where generation == nil || generation == side(of: profile).reactivation:
      sides[profile]?.reactivation = nil
    case (_, .engineWindowClosed(let reason)):
      return engineWindowClosed(reason, in: profile)
    case (_, .oneEngineWindowClosed(let reason)):
      return oneEngineWindowClosed(reason, in: profile)
    default:
      return nil
    }
    return nil
  }

  /// A window emptied by its last page stays open without an engine window; the next page it shows makes a new one.
  /// Every other close takes the window with it, and so does one the user asked for.
  private mutating func engineWindowClosed(_ reason: WindowCloseReason, in profile: EngineProfileID) -> Effect? {
    let keepsWindow = side(of: profile).keepsWindow
    sides[profile] = nil
    guard reason == .lastTabClosed, keepsWindow, phase != .closeRequested else {
      state = .engineClosing(reshow: nil, note: closingPrivateWindow)
      return .closeWindow
    }
    defer { state = .open }
    if case .engineClosing(let reshow?, _) = state { return .showAgain(reshow) }
    return nil
  }

  /// The others still have the window. A close the user asked for goes on with them; any other is over.
  private mutating func oneEngineWindowClosed(_ reason: WindowCloseReason, in profile: EngineProfileID) -> Effect? {
    let keptWindow = side(of: profile).keepsWindow
    sides[profile] = nil
    if phase == .closeRequested { return .closeNextEngineWindow }
    defer { state = .open }
    if case .engineClosing(let reshow?, _) = state, reason == .lastTabClosed, keptWindow { return .showAgain(reshow) }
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
