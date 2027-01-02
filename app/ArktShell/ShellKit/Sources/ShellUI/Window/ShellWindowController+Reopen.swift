import AppKit
import EngineAPI

/// Reopen the most recently closed tab or Peek (#346, #110: BH-074, BH-150, KB-010, KB-011, KB-079). One stack per
/// window (`reopenStack`) holds both, most recent on top; Cmd-Shift-T (File > Reopen Closed Tab) and Cmd-Z when no
/// text is being edited (`ReopenUndoRouter`) take the top one back, and repeating walks back further.
///
/// Each closed page is parked first: `duplicateTab` makes a copy with its back and forward history that is never
/// shown, so it never loads, plays or runs, and the page itself closes as before. Reopening maps the copy to the row
/// again (a Today row comes back from the archive record, at the place it had), or puts it back in the Peek. Without
/// a copy (the engine refused, or it closed with its window) the row reopens its stored URL, as a restore from the
/// Archive does.
extension ShellWindowController {
  /// Something can be reopened: a close on the stack, or a Peek still on its way out.
  public var canReopenClosed: Bool { peek.isClosing || !reopenStack.isEmpty }

  /// File > Reopen Closed Tab (Cmd-Shift-T, KB-010). With nothing of this window's to reopen, the last closed Little
  /// Arkt window comes back (#355), except in a blank or incognito window (#726): it reopens only its own closes and
  /// never a page of normal browsing or its Archive entry; with none left, the last closed private window (#746).
  @objc public func reopenClosedTab(_ sender: Any?) {
    guard !reopenClosed() else { return }
    if reopensLittleArkt { reopenLittleArkt?() } else { reopenPrivateWindow?() }
  }

  /// Whether Reopen Closed Tab is on: a close of this window's, or the closed window it falls through to.
  var canReopenClosedTab: Bool {
    canReopenClosed || (reopensLittleArkt ? canReopenLittleArkt() : canReopenPrivateWindow())
  }

  /// The closed rows this window can still take back from the Archive (#1072).
  public var archivedRowsToReopen: Set<NodeID> { reopenStack.archivedNodes }

  /// Whether Reopen Closed Tab falls through to the last closed Little Arkt: never in a blank or incognito window.
  private var reopensLittleArkt: Bool { !isPrivateWindow }

  /// Takes the most recent close back. A Peek still closing turns around where it is; otherwise the top of the stack
  /// reopens, skipping items whose row is gone for good. True when something came back, or when it said that a Clear
  /// stays in the Archive: nothing older goes with the same press.
  @discardableResult
  public func reopenClosed() -> Bool {
    defer { toasts.dismiss(PeekController.closedToast) }
    if peek.reverseClose() { return true }
    settlePendingClear()                             // #413: Cmd-Z mid-exit undoes that Clear, on the return spring
    while let item = reopenStack.pop() {
      if case .batch(let batch) = item { dismissUndoToast(of: batch.id) }
      if withTodayReturnMotion({ reopen(item) }) { return true }
      if case .batch(let batch) = item, tellLeftInArchive(batch) { return true }
    }
    return false
  }

  // MARK: Undo toast (alerts design, decision 3)

  /// Shows `toast` (an undo kind) for batch `id`: its Undo brings back exactly that batch, wherever it is on the stack;
  /// Cmd-Z takes the top of the stack, which is the same batch until something else closes.
  func showUndoToast(_ toast: Toast, batch id: UUID) {
    undoToastBatch = id
    toasts.show(toast) { [weak self] in self?.undo(batch: id, tellsFailure: true) }
  }

  /// The undo toast's action. True when something came back. The Library's board says itself when nothing did.
  @discardableResult
  func undo(batch id: UUID, tellsFailure: Bool = false) -> Bool {
    guard let batch = reopenStack.remove(batch: id) else { return false }
    dismissUndoToast(of: id)
    let isBack = withTodayReturnMotion { reopen(.batch(batch)) }
    if !isBack, tellsFailure { tellLeftInArchive(batch) }
    return isBack
  }

  /// An Undo that brought nothing back, with rows still in the Archive. True when it said so.
  @discardableResult
  private func tellLeftInArchive(_ batch: ClosedBatch) -> Bool {
    guard batch.nodes.contains(where: { $0.isArchived && sidebar.node($0.node) == nil }) else { return false }
    toasts.show(Toast(text: Self.restoreFailedText, kind: .error))
    return true
  }

  private func dismissUndoToast(of id: UUID) {
    guard undoToastBatch == id else { return }
    undoToastBatch = nil
    toasts.dismiss { $0.kind == .undo }
  }

  /// Rows an auto-archive pass took (BH-085): one batch on the stack, so Cmd-Z and the toast's Undo restore them from
  /// the Archive at the top of Today. Shows `toast` when given (two or more tabs, decision 3).
  public func rememberAutoArchived(_ nodes: [NodeID], toast: Toast?) {
    guard !nodes.isEmpty else { return }
    let mark = reopenStack.beginBatch()
    for node in nodes {
      remember(.node(ClosedNode(node: node, isArchived: true, location: nil, order: [], parked: [:])))
    }
    let id = UUID()
    reopenStack.collapse(since: mark, into: id)
    closeParked(reopenStack.endBatch())
    if let toast { showUndoToast(toast, batch: id) }
  }

  // MARK: Closing

  /// A user close of `node` (Cmd-W, the row's X, a bulk archive) is about to close `pages`: parks a copy of each and
  /// puts the close on the stack. A Today row goes to the Archive; a pinned tab or Favorite keeps its row.
  func rememberClose(of node: NodeID, pages: [NodeID], archived: Bool) {
    rememberClose(of: node, parked: parkedCopies(of: pages), archived: archived)
  }

  /// A parked copy of each of `pages` that is open here.
  func parkedCopies(of pages: [NodeID]) -> [NodeID: TabID] {
    var parked: [NodeID: TabID] = [:]
    for page in pages {
      guard let tab = tabsByNode[page], let copy = park(tab) else { continue }
      parked[page] = copy
    }
    return parked
  }

  /// The same with the copies made already.
  func rememberClose(of node: NodeID, parked: [NodeID: TabID], archived: Bool) {
    let location = sidebar.parent(of: node)
    let order = location.map { reopenStack.order(closing: node, at: $0, rows: sidebar.children(of: $0)) } ?? []
    remember(.node(ClosedNode(node: node, isArchived: archived, location: location, order: order,
                              splitShare: splitShare(of: node, at: location), parked: parked)))
  }

  /// A pane's share of its split, so a reopen gives it back (#403); nil for any other row.
  private func splitShare(of node: NodeID, at location: SidebarLocation?) -> Double? {
    guard case .split(let split)? = location, case .split(_, let layout)? = sidebar.node(split) else { return nil }
    let panes = sidebar.children(of: .split(split))
    guard let index = panes.firstIndex(of: node) else { return nil }
    let shares = SplitLayout.normalized(layout.widthFactors, count: panes.count)
    return shares.indices.contains(index) ? shares[index] : nil
  }

  /// The close of `node` was cancelled at a leave-site prompt (Decision 11): it never happened. A pane's close is
  /// remembered on its split.
  func forgetClose(of node: NodeID) {
    var closed = reopenStack.remove(node: node)
    if closed.isEmpty, case .split(let split)? = sidebar.parent(of: node) { closed = reopenStack.remove(node: split) }
    closeParked(closed)
  }

  /// A closed Peek. `withSource`: its source tab's close closed it, so it rides on that close when it is on the
  /// stack and both come back together.
  func rememberClosedPeek(_ closed: ClosedPeek, withSource: Bool) {
    if withSource, let source = closed.sourceNode, reopenStack.attach(closed, to: source) { return }
    remember(.peek(closed))
  }

  /// An unloaded copy of `tab`, with its history, that takes no part in the window: no row, no activation.
  func park(_ tab: TabID) -> TabID? {
    guard let copy = engine.duplicateTab(tab) else { return nil }
    parkedTabs.insert(copy)
    return copy
  }

  private func remember(_ item: ClosedItem) {
    closeParked(reopenStack.push(item))
  }

  func closeParked(_ tabs: [TabID]) {
    for tab in tabs {
      parkedTabs.remove(tab)
      engine.closeTab(tab, mode: .skipUnloadHandlers)
    }
  }

  /// Engine events of tabs without a row that concern parked copies. True when `event` was about one.
  func handleParkedTabEvent(_ event: EngineEvent, in slot: EngineWindowSlot) -> Bool {
    guard parkedTabs.contains(event.tabID) else { return false }
    switch event {
    case .tabClosed(let tab, _):
      // Its window closed, or the stack let it go: an item still holding it reopens without history.
      parkedTabs.remove(tab)
      reopenStack.forget(parked: tab)
    case .activeTabChanged(let tab):
      // A parked copy is outside the window's tab strip until it is shown (#380), so it is not activated on its own;
      // this guards an engine that does make it active (Chromium did before #380): what the shell last asked for
      // stays active, else the current tab.
      guard let window = slot.window, engine.latestActiveTab(in: window) == tab,
            let mine = [slot.activeTab, slot === frontSlot ? currentTab : nil].compactMap({ $0 })
              .first(where: { !parkedTabs.contains($0) })
      else { break }
      activateEngineTab(mine)
    default:
      break
    }
    return true
  }

  // MARK: Reopening

  private func reopen(_ item: ClosedItem) -> Bool {
    beginPageChange()
    defer { endPageChange() }                         // #1046: a row and its Peek come back as one change
    switch item {
    case .peek(let closed):
      return reopen(closed)
    case .node(let closed):
      return reopen(closed)
    case .privatePage(let closed):
      return reopen(closed)
    case .batch(let batch):
      // Newest close first, as single undos would run. Nothing is activated on the way: only the row that held the
      // current tab is shown again, and only when the batch closed it and its page was parked. A Clear and an
      // auto-archive pass leave the current tab, so the user stays where they are and no page loads.
      var reopened = false
      var shown: (node: NodeID, peek: ClosedPeek?)?
      // A row whose page still asks did not close yet: it keeps an entry of its own, as after a single close.
      let waiting = batch.nodes.filter { pendingArchives[$0.node] != nil }
      waiting.forEach { remember(.node($0)) }
      let rows = Array(batch.nodes.reversed()).filter { !waiting.contains($0) }
      for (closed, node) in zip(rows, restoredNodes(for: rows)) {
        guard let node = mapPages(of: closed, to: node) else { continue }
        reopened = true
        if shown == nil, closed.node == batch.current, !closed.parked.isEmpty {
          shown = (node, closed.peek)
        } else if let parked = closed.peek?.parked {
          closeParked([parked])                       // a Peek comes back only over the row that is shown
        }
      }
      if let shown {
        activate(node: shown.node)
        if let peek = shown.peek { reopen(peek) }
      }
      return reopened
    }
  }

  private func reopen(_ closed: ClosedNode) -> Bool {
    guard let node = mapPages(of: closed, to: restoredNodes(for: [closed])[0]) else { return false }
    activate(node: node)
    if let peekClosed = closed.peek { reopen(peekClosed) }
    return true
  }

  /// Maps the parked pages of `closed` to `node`, the row it came back as; closes them when it is gone. Returns `node`.
  private func mapPages(of closed: ClosedNode, to node: NodeID?) -> NodeID? {
    guard let node else {
      closeParked(ClosedItem.node(closed).parkedTabs)
      return nil
    }
    for (page, copy) in closed.parked {
      parkedTabs.remove(copy)
      if node == closed.node, case .tab? = sidebar.node(page), tabsByNode[page] == nil,
         engine.snapshot(of: copy) != nil, slot(ofTab: copy) === slot(of: engineProfile(of: page)) {
        adoptPage(copy, as: page)
      } else {
        engine.closeTab(copy, mode: .skipUnloadHandlers)
      }
    }
    return node
  }

  /// The rows the closes took, in the order of `closed`: back from the Archive at their old places, or still in the
  /// sidebar (a pinned tab or a Favorite, or a Today row the user already restored from the Archive). Nil for one that
  /// is gone. Rows come back in one sidebar change (#1105), but a pane on its own: it goes into its split first, so
  /// the rows after it find the sidebar as if each came back alone.
  private func restoredNodes(for closed: [ClosedNode]) -> [NodeID?] {
    var nodes: [NodeID?] = []
    var run: [ClosedNode] = []
    func endRun() {
      nodes += restoredRun(run)
      run = []
    }
    for row in closed {
      guard case .split(let split)? = row.location else {
        run.append(row)
        continue
      }
      endRun()
      let isBack = sidebar.node(row.node) == nil
      let node = restoredRun([row])[0]
      if isBack, let node {
        putBack(node, into: split, index: row.order.firstIndex(of: row.node), share: row.splitShare)
      }
      nodes.append(node)
    }
    endRun()
    return nodes
  }

  func restoredNode(for closed: ClosedNode) -> NodeID? { restoredNodes(for: [closed])[0] }

  /// `restoredNodes` without the way back into a split: a pane lands on top of Today.
  private func restoredRun(_ closed: [ClosedNode]) -> [NodeID?] {
    let missing = closed.filter { $0.isArchived && sidebar.node($0.node) == nil }
      .map { ReturningRow(node: $0.node, location: $0.location, order: $0.order) }
    let restored = missing.isEmpty ? [:] : onReopenArchived?(missing) ?? [:]
    return closed.map { row in
      let node = restored[row.node] ?? row.node
      return sidebar.node(node) == nil ? nil : node
    }
  }

  /// A pane goes back into its split, at its old index with its old share (#403), when that split still exists and
  /// has room; otherwise it stays where the restore put it, a Today tab. The panes on screen reflow when the split
  /// is the one shown.
  private func putBack(_ node: NodeID, into split: NodeID, index: Int?, share: Double?) {
    guard case .split(_, let layout)? = sidebar.node(split), case .tab? = sidebar.node(node),
          sidebar.parent(of: node) != .split(split) else { return }
    let before = sidebar.children(of: .split(split))
    let factors = SplitLayout.normalized(layout.widthFactors, count: before.count)
    let at = min(max(index ?? before.count, 0), before.count)
    do {
      try sidebar.addToSplit(.existing(node), target: split, at: at, orientation: layout.orientation)
    } catch {
      return                                                    // full, or refused: a Today tab, as before #403
    }
    if splitState.split == split { splitState.reflowAfterReopen = (split, node) }
    // A refused factor write leaves the equal shares `addToSplit` gave; the pane is back either way.
    try? sidebar.setSplitWidthFactors(split, SplitLayout.inserting(share: share, at: at, into: factors))
  }

  /// `tab`, a page of this window without a row, becomes the page of `node`.
  func adoptPage(_ tab: TabID, as node: NodeID) {
    tabsByNode[node] = tab
    nodeByTab[tab] = node
    sidebarController.markLoaded(node: node)
    if let snapshot = engine.snapshot(of: tab) { replay(snapshot, into: node) }
  }

  /// A closed Peek over its source: the source row is shown first (the Peek closed with it, or Tab Handoff moved it),
  /// else the Peek comes back over the current tab. False when there is no tab to put it over.
  @discardableResult
  private func reopen(_ closed: ClosedPeek) -> Bool {
    if let source = closed.sourceNode, sidebar.node(source) != nil, currentNode != source,
       !visibleNodes.contains(source) {
      activate(node: source)
    }
    let sourceTab = closed.sourceNode.flatMap { tabsByNode[$0] } ?? currentTab
    if let copy = closed.parked { parkedTabs.remove(copy) }
    guard let sourceTab else {
      if let copy = closed.parked { engine.closeTab(copy, mode: .skipUnloadHandlers) }
      return false
    }
    peek.reopen(closed, over: sourceTab)
    return true
  }
}
