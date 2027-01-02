import AppKit
import EngineAPI

/// A close that waits in the window of the page and was asked for in another one.
struct CloseFromElsewhere {
  /// The window the user closed the row in. It has the close on its reopen stack until the page asks.
  weak var window: ShellWindowController?
  /// Copies of the pages, for this window's reopen stack once the page asks.
  var parked: [NodeID: TabID]
  /// The page asked, or was asking already: this window has the close on its own reopen stack.
  var hasAsked = false
}

/// The leave-site questions of closes from other windows, until the last one ends.
struct QuestionsFromElsewhere {
  /// The rows, the latest question last.
  var rows: [NodeID] = []
  /// What the window showed before the first question brought a page forward; nil when it showed that page already.
  var before: (space: SpaceID?, tab: NodeID?)?
}

/// Closing a Today row whose page is open in another window. Only that window can ask the page's leave-site question,
/// as the question lies over the page. It closes the row behind, and comes forward only when the question is there: a
/// page whose close is held for a moment, and does not ask, goes unseen.
extension ShellWindowController {
  /// The other window, and the tab of `row` there, whose page, or the Peek over it, would hold the close or holds it
  /// now. Nil when none does, and while a page of `row` here would: this window asks then.
  private func holderElsewhere(of row: NodeID) -> (window: ShellWindowController, tab: NodeID)? {
    let tabs = self.tabs(in: row)
    guard !tabs.contains(where: pageHoldsClose) else { return nil }
    for window in otherWindows?() ?? [] where !window.isPrivateWindow && !window.isClosed {
      // A Peek first: it goes with its page without a question, so its row must not close.
      if let tab = tabs.first(where: window.peekHoldsClose) ?? tabs.first(where: window.pageHoldsClose) {
        return (window, tab)
      }
    }
    return nil
  }

  /// Whether a close of `row` is left to another window (`closeElsewhere`).
  func closesElsewhere(_ row: NodeID) -> Bool { holderElsewhere(of: row) != nil }

  /// Leaves the close of `row` to the window whose page would hold it. The row goes once the page is gone, and both
  /// stay when the user stays. Where a Peek would ask, which closes without a question, that window comes forward with
  /// it and nothing closes. False when no other window holds the row. `isRest`: pages of the row closed already, and
  /// the close is on this window's reopen stack.
  func closeElsewhere(_ row: NodeID, isRest: Bool = false) -> Bool {
    guard let (holder, tab) = holderElsewhere(of: row) else { return false }
    if holder.peekHoldsClose(tab) {
      if isRest { forgetClose(of: row) }
      holder.comeForward(showing: tab)
    } else if let pending = holder.pendingArchives[row] {
      // The user closed it there before: that window has the close, and shows its question again.
      if pending.elsewhere == nil {
        holder.pendingArchives[row]?.elsewhere = CloseFromElsewhere(window: self, parked: [:], hasAsked: true)
      }
      if isRest { forgetClose(of: row) }
    } else {
      if !isRest { rememberClose(of: row, pages: tabs(in: row), archived: true) }
      holder.closeToday(row, askedBy: self)
    }
    // A page that asks already reports no second question.
    for tab in tabs(in: row) { holder.engineTab(of: tab).map(holder.showQuestionOfCloseElsewhere) }
    return true
  }

  /// Notes what this window shows before the question of `tab` brings its page forward, when the close came from
  /// another window. Before `showForLeaveSite`, which shows a page of another profile itself.
  func noteShownBeforeQuestion(of tab: TabID) {
    guard let node = nodeByTab[tab], let row = pendingArchives.first(where: {
      $0.value.elsewhere != nil && $0.value.tabs.contains(tab)
    })?.key else { return }
    if questionsFromElsewhere.rows.isEmpty, !visibleNodes.contains(node) {
      questionsFromElsewhere.before = (currentSpace, currentNode)
    }
    questionsFromElsewhere.rows.removeAll { $0 == row }
    questionsFromElsewhere.rows.append(row)
  }

  /// The leave-site question of `tab` is there. When the row's close came from another window, this one comes forward
  /// with the page, and the close goes from that window's reopen stack to this one's.
  func showQuestionOfCloseElsewhere(of tab: TabID) {
    guard javaScriptDialogs.pending[tab]?.kind == .beforeUnload, let node = nodeByTab[tab],
          let (row, pending) = pendingArchives.first(where: { $0.value.tabs.contains(tab) }),
          var close = pending.elsewhere else { return }
    noteShownBeforeQuestion(of: tab)
    if !close.hasAsked {
      close.hasAsked = true
      close.window?.forgetClose(of: row)
      rememberClose(of: row, parked: close.parked, archived: true)
      close.parked = [:]
      pendingArchives[row]?.elsewhere = close
    }
    comeForward(showing: node)
  }

  private func comeForward(showing tab: NodeID) {
    if let window {
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
    }
    activate(node: tab)
  }

  /// The close of `row` did not happen, or its pages here are gone: what was kept for its question goes.
  /// `isCancelled`: it did not happen, so nothing is there to reopen in the window it came from either.
  func endCloseFromElsewhere(_ pending: PendingArchive, of row: NodeID, isCancelled: Bool) {
    questionsFromElsewhere.rows.removeAll { $0 == row }
    if questionsFromElsewhere.rows.isEmpty { questionsFromElsewhere.before = nil }
    guard let close = pending.elsewhere, !close.hasAsked else { return }
    closeParked(Array(close.parked.values))
    if isCancelled { close.window?.forgetClose(of: row) }
  }

  /// The pages of `row` here are gone. Another window can still have one that would ask, as of a split shown in two
  /// windows: the close goes on there. Otherwise the row goes to the Archive. After a question from elsewhere this
  /// window shows the next one, or what it showed before the first.
  func finishClose(of row: NodeID, _ pending: PendingArchive) {
    let hasAsked = pending.elsewhere?.hasAsked == true
    let next = hasAsked ? tabAfterQuestion(of: row) : nil
    endCloseFromElsewhere(pending, of: row, isCancelled: false)
    guard sidebar.node(row) != nil else { return }                         // gone: nothing to archive
    let heldCurrent = !hasAsked && pending.heldCurrent && pending.space == currentSpace
    if closesElsewhere(row) {
      if heldCurrent, currentTab == nil, let successor = successor(of: row) { activate(node: successor) }
      let closer = pending.elsewhere.flatMap { $0.hasAsked ? nil : $0.window } ?? self
      if !closer.closeElsewhere(row, isRest: true) { archive(row, heldCurrent: false) }
    } else {
      archive(row, heldCurrent: heldCurrent)
    }
    guard let next, currentTab == nil else { return }
    if let space = next.space, space != currentSpace { sidebarController.showSpace(space) }
    if let tab = next.tab { activate(node: tab) }
  }

  /// What to show once the page of `row` that asked is gone: the next question, what was shown before the first one,
  /// or the row's neighbor when that tab is gone or another window shows it by now. Nil when the user chose something
  /// else meanwhile.
  private func tabAfterQuestion(of row: NodeID) -> (space: SpaceID?, tab: NodeID?)? {
    guard currentTab == nil, sidebar.spaceID(containing: row) == currentSpace else { return nil }
    for asking in questionsFromElsewhere.rows.reversed() where asking != row {
      let tab = tabs(in: asking).first { engineTab(of: $0).map { javaScriptDialogs.pending[$0] != nil } ?? false }
      if let tab { return (sidebar.spaceID(containing: asking), tab) }
    }
    if let before = questionsFromElsewhere.before {
      guard let tab = before.tab else { return before }
      if sidebar.node(tab) != nil, otherWindowsVisibleNodes?().contains(tab) != true { return before }
    }
    return successor(of: row).map { (currentSpace, $0) }
  }

  /// Whether the Peek over the page of `node`, open or hidden, would hold its close.
  private func peekHoldsClose(_ node: NodeID) -> Bool {
    if let session = peek.session, session.source == engineTab(of: node) { return pageHoldsClose(session.tab) }
    return hiddenPeekHoldsClose(node)
  }
}
