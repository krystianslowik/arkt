import AppKit

/// Closing a Today row whose page is open in another window. Only that window can ask the page's leave-site question,
/// as the question lies over the page.
extension ShellWindowController {
  /// The other window, and the tab of `row` there, whose page, or the Peek over it, would ask before it closes or is
  /// asking now. Nil when no such question waits elsewhere, and while a page of `row` here would ask: this window asks
  /// then.
  private func questionElsewhere(for row: NodeID) -> (window: ShellWindowController, tab: NodeID)? {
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
  func closesElsewhere(_ row: NodeID) -> Bool { questionElsewhere(for: row) != nil }

  /// Leaves the close of `row` to the window whose page would ask: it comes forward, shows the page and closes the row
  /// itself, so the row goes once the user leaves the page and both stay otherwise. Where a Peek would ask, which
  /// closes without a question, that window only shows it. False when no other window has to ask.
  func closeElsewhere(_ row: NodeID) -> Bool {
    guard let (holder, tab) = questionElsewhere(for: row) else { return false }
    let keepsPeek = holder.peekHoldsClose(tab)
    if let window = holder.window {
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
    }
    holder.activate(node: tab)
    if !keepsPeek { holder.close(node: row) }
    return true
  }

  /// Whether the Peek over the page of `node`, open or hidden, would ask before it closes.
  private func peekHoldsClose(_ node: NodeID) -> Bool {
    if let session = peek.session, session.source == engineTab(of: node) { return pageHoldsClose(session.tab) }
    return hiddenPeekHoldsClose(node)
  }
}
