import AppKit
import EngineAPI

/// A close that waits in the window of the page and was asked for in another one.
struct CloseFromElsewhere {
  /// The window the user closed the row in. It has the close on its reopen stack until the page asks.
  weak var window: ShellWindowController?
  /// Copies of the pages, for this window's reopen stack once the page asks.
  var parked: [NodeID: TabID]
  var hasAsked = false
  /// What this window showed before the question brought its page forward; nil when it showed the page already.
  var shownBefore: (space: SpaceID?, tab: NodeID?)?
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

  /// Whether a close of `row` closes nothing, for a Peek in another window.
  func staysForPeekElsewhere(_ row: NodeID) -> Bool {
    holderElsewhere(of: row).map { $0.window.peekHoldsClose($0.tab) } ?? false
  }

  /// Leaves the close of `row` to the window whose page would hold it. The row goes once the page is gone, and both
  /// stay when the user stays. Where a Peek would ask, which closes without a question, that window comes forward with
  /// it and nothing closes. False when no other window holds the row.
  func closeElsewhere(_ row: NodeID) -> Bool {
    guard let (holder, tab) = holderElsewhere(of: row) else { return false }
    if holder.peekHoldsClose(tab) {
      holder.comeForward(showing: tab)
    } else if holder.pendingArchives[row] == nil {
      rememberClose(of: row, pages: tabs(in: row), archived: true)
      holder.closeToday(row, askedBy: self)
    }
    // A page that asks already reports no second question.
    for tab in tabs(in: row) { holder.engineTab(of: tab).map(holder.showQuestionOfCloseElsewhere) }
    return true
  }

  /// The leave-site question of `tab` is there. When the row's close came from another window, this one comes forward
  /// with the page, and the close goes from that window's reopen stack to this one's.
  func showQuestionOfCloseElsewhere(of tab: TabID) {
    guard javaScriptDialogs.pending[tab]?.kind == .beforeUnload, let node = nodeByTab[tab],
          let (row, pending) = pendingArchives.first(where: { $0.value.tabs.contains(tab) }),
          var close = pending.elsewhere else { return }
    if !close.hasAsked {
      close.hasAsked = true
      if !visibleNodes.contains(node) { close.shownBefore = (currentSpace, currentNode) }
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

  /// The close did not happen, or ended without a question: what was kept for the question goes. `isCancelled`: it did
  /// not happen, so nothing is there to reopen in the window it came from either.
  func endCloseFromElsewhere(_ pending: PendingArchive, of row: NodeID, isCancelled: Bool) {
    guard let close = pending.elsewhere, !close.hasAsked else { return }
    closeParked(Array(close.parked.values))
    if isCancelled { close.window?.forgetClose(of: row) }
  }

  /// Archives a row whose page asked for another window, then goes back to what this window showed before the question.
  /// A tab that is gone, or that another window shows by now, leaves the place to the row's neighbor. False when there
  /// is nothing to go back to.
  func archiveAndGoBack(_ row: NodeID, _ pending: PendingArchive) -> Bool {
    guard let before = pending.elsewhere?.shownBefore else { return false }
    let isFree = before.tab.map { sidebar.node($0) != nil && !(otherWindowsVisibleNodes?() ?? []).contains($0) } ?? true
    archive(row, heldCurrent: !isFree)
    guard isFree, currentTab == nil else { return true }         // the user chose another tab meanwhile
    if let space = before.space, space != currentSpace { sidebarController.showSpace(space) }
    if let tab = before.tab { activate(node: tab) }
    return true
  }

  /// Whether the Peek over the page of `node`, open or hidden, would hold its close.
  private func peekHoldsClose(_ node: NodeID) -> Bool {
    if let session = peek.session, session.source == engineTab(of: node) { return pageHoldsClose(session.tab) }
    return hiddenPeekHoldsClose(node)
  }
}
