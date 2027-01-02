import AppKit
import EngineAPI

/// A page this window has let go of while its handlers still run.
struct FinishingPage {
  /// The row it had, which comes back with it if it asks after all. Nil for a page that leaves either way: a Peek, and
  /// what a move to another profile leaves behind.
  let row: NodeID?
  let wasMuted: Bool
  /// It asked and was told to stay.
  var stays = false
}

// MARK: - Closes without a question

/// A page nobody can be asked about: its row is gone, or it is a Peek on its way out. For this window it is closed at
/// once. One that only listens for its end closes in the normal way, out of sight and without sound, so that what it
/// saves then is saved.
///
/// The engine said before that such a page will not ask. If it does (someone typed in between), it stays, no question
/// shows, and its row comes back with it. Not while the window closes or the app quits, which that would hold up: then
/// it leaves. Nothing tells that a page will not ask, so waiting for that would mean keeping every row until its page
/// has closed.
extension ShellWindowController {
  func closeWithoutAsking(_ tab: TabID) {
    guard finishingPages[tab] == nil else { return }
    guard let page = engine.snapshot(of: tab), page.wouldHoldClose, !page.mayAskBeforeClosing,
          !hasOpenTools(tab) else {
      engine.closeTab(tab, mode: .skipUnloadHandlers)
      return
    }
    let slot = slot(ofTab: tab), row = nodeByTab[tab]
    // The same way out as for a page that has closed: the next tab, its card, its split and its Peek.
    let closed = EngineEvent.tabClosed(tab, reason: .client)
    handle(closed, in: slot)
    peek.handle(closed)
    finishingPages[tab] = FinishingPage(row: row, wasMuted: page.isMuted)
    engine.setMuted(tab, muted: true)
    engine.closeTab(tab, mode: .honourUnloadHandlers)
  }

  /// Takes the events of pages that are finishing: nothing else here knows them any more. True when `event` was of one.
  func handleFinishing(_ event: EngineEvent, in slot: EngineWindowSlot) -> Bool {
    let tab = event.tabID
    guard let page = finishingPages[tab] else { return false }
    switch event {
    case .tabClosed:
      finishingPages[tab] = nil
      // Nothing took its place, so the engine picks a tab only now.
      if slot.activeTab == nil, hasPages(in: slot) { expectEngineReactivation(in: slot) }
    case .dialogRequested(let dialog):
      let stays = dialog.kind == .beforeUnload && page.row != nil && !isWindowCloseRequested && !isAppQuitting
      if stays { finishingPages[tab]?.stays = true }
      engine.respond(to: dialog.id, accepted: dialog.kind == .beforeUnload && !stays, userInput: nil)
    case .closeCancelled:
      lifecycle.send(.closeCancelled)
      onRecoveryEligibilityChanged?()
      guard page.stays else {
        engine.closeTab(tab, mode: .skipUnloadHandlers)
        break
      }
      // A turn later: this can run while the sidebar reports the change that removed the row.
      DispatchQueue.main.async { [weak self, weak slot] in
        if let slot { self?.bringBack(tab, in: slot) }
      }
    // What it still showed when it was let go (an alert, a sheet) goes from the lists that hold it.
    case .dialogEnded, .pagePromptEnded, .permissionEnded, .infobarsChanged: return false
    default: break
    }
    return true
  }

  /// The page asked after all: its row comes back from the Archive, and no Undo brings it a second time. Without one to
  /// have (it was not archived, or an Undo gave it another page) the page gets a Today row of its own, in a Space of
  /// its profile. With that profile gone it closes.
  private func bringBack(_ tab: TabID, in slot: EngineWindowSlot) {
    guard let page = finishingPages.removeValue(forKey: tab), let row = page.row, !isClosed,
          engine.snapshot(of: tab) != nil else { return }
    if !page.wasMuted { engine.setMuted(tab, muted: false) }
    lifecycle.send(.pageOpened, in: slot.profile)
    let windows = [self] + (otherWindows?() ?? [])
    let closed = windows.lazy.compactMap { $0.reopenStack.closedNode(row) }.first
      ?? ClosedNode(node: row, isArchived: true, location: nil, order: [], parked: [:])
    let back = restoredNode(for: closed)
    windows.forEach { $0.forgetClose(of: row) }
    if let back, windows.allSatisfy({ $0.tabsByNode[back] == nil }), self.slot(of: engineProfile(of: back)) === slot {
      adoptPage(tab, as: back)
    } else if let snapshot = engine.snapshot(of: tab) {
      addTodayRow(for: tab, snapshot: snapshot, in: slot)
    }
  }

  /// A close nobody asked for in front of the page (the limit of loaded Favorites, Close Oldest): if the page asks
  /// after all, it stays without a question.
  func closeUnlessItAsks(_ tabs: [TabID], close: () -> Void) {
    quietCloses.formUnion(tabs.filter { engine.snapshot(of: $0)?.isClosing == false })
    close()
  }

  /// True when `event` was the question of such a page.
  func handleQuietClose(_ event: EngineEvent) -> Bool {
    guard quietCloses.contains(event.tabID) else { return false }
    switch event {
    case .tabClosed(let tab, _), .closeCancelled(let tab):
      quietCloses.remove(tab)
    case .dialogRequested(let dialog) where dialog.kind == .beforeUnload:
      engine.respond(to: dialog.id, accepted: false, userInput: nil)
      return true
    default: break
    }
    return false
  }
}

extension ShellWindowSet {
  /// The app began to quit, or the quit was cancelled.
  public func appQuits(_ quits: Bool) {
    for window in controllers { window.isAppQuitting = quits }
  }
}
