import AppKit

/// Drags the window from the top of a page (#114, BH-168). The press goes to the page as always, so a click there is
/// the page's; once the pointer moves with the button down, the window moves instead and the page's press ends far
/// above the page, with Control held (see `endPagePress`). Command, held when the button goes down, leaves the drag to
/// the page; so does any cursor but the arrow, which says that the page has text, a link or a handle there.
@MainActor
final class PageTopDrag {
  /// The part of the page that drags, from its top edge (1).
  nonisolated static let stripHeight: CGFloat = 24
  /// Kept free at the trailing edge: a page at its start has its scroller's knob there.
  nonisolated static let scrollerWidth: CGFloat = 16
  /// The pointer moves this far before the window does.
  nonisolated static let threshold: CGFloat = 4

  /// Whether a press at this event is on the top of a page and may drag the window.
  var isPageTop: @MainActor (NSEvent) -> Bool = { _ in false }
  /// The cursor the page set at the press.
  var cursor: @MainActor () -> NSCursor = { NSCursor.current }
  /// Sends the page the end of its press.
  var endPagePress: @MainActor (NSEvent) -> Void = { _ in }
  /// Moves the window with the pointer, from the press on.
  var performDrag: @MainActor (NSEvent) -> Void = { _ in }

  private enum State {
    case idle
    case pressed(NSEvent)
    /// The window moves. The system may keep the release for itself, so the next press ends this too.
    case moving
  }
  private var state = State.idle

  /// True when the page must not get `event`.
  func handle(_ event: NSEvent) -> Bool {
    switch (event.type, state) {
    case (.leftMouseDown, _):
      state = isPageTop(event) && cursor() == .arrow ? .pressed(event) : .idle
      return false
    case (.leftMouseDragged, .pressed(let press)):
      let from = press.locationInWindow, to = event.locationInWindow
      // The page holds the pointer (pointer lock): it stays in place and only its deltas move. That is the page's.
      if to == from, event.deltaX != 0 || event.deltaY != 0 { return false }
      guard hypot(to.x - from.x, to.y - from.y) >= Self.threshold else { return true }
      state = .idle                                   // the end of the press passes through here
      endPagePress(press)
      state = .moving
      performDrag(press)
      return true
    case (.leftMouseDragged, .moving):
      return true
    case (.leftMouseUp, .moving):
      state = .idle
      return true
    case (.leftMouseUp, _):
      state = .idle
      return false
    default:
      return false
    }
  }

  /// `point` is measured from the page's top left corner.
  nonisolated static func isInStrip(_ point: CGPoint, pageWidth: CGFloat) -> Bool {
    point.y >= 0 && point.y < stripHeight && point.x >= 0 && point.x < pageWidth - scrollerWidth
  }
}

extension ShellWindowController {
  func makePageTopDrag() -> PageTopDrag {
    let drag = PageTopDrag()
    drag.isPageTop = { [weak self] event in self?.isPageTop(event) ?? false }
    // A release outside the page is still a click there, on what holds both ends or on what captured the pointer.
    // Blink on the Mac sends none for a left release with Control; the page sees `ctrlKey` on it. The press's own x, so
    // a slider that reads the release stays where it is.
    drag.endPagePress = { [weak self] press in
      guard let window = self?.window, let up = NSEvent.mouseEvent(
        with: .leftMouseUp, location: NSPoint(x: press.locationInWindow.x, y: window.frame.height + 10_000),
        modifierFlags: press.modifierFlags.union(.control),
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        eventNumber: press.eventNumber, clickCount: 0, pressure: 0) else { return }
      window.sendEvent(up)
    }
    drag.performDrag = { [weak self] press in self?.window?.performDrag(with: press) }
    return drag
  }

  /// A single press on the page itself (not on anything Arkt shows over it), in the strip at its top, where the page is
  /// the topmost one of the window.
  private func isPageTop(_ event: NSEvent) -> Bool {
    guard dragsWindowFromPages(), event.clickCount == 1, onboarding == nil,
          event.modifierFlags.isDisjoint(with: [.command, .control]),
          let window, !window.styleMask.contains(.fullScreen),
          let hit = rootView.hitTest(rootView.superview?.convert(event.locationInWindow, from: nil)
            ?? event.locationInWindow) else { return false }
    let cards = rootView.showsSplit ? rootView.split.paneCards : [rootView.card]
    guard let card = cards.first(where: { card in card.contentView.map { hit.isDescendant(of: $0) } ?? false }),
          let page = card.contentView else { return false }
    let top = rootView.convert(card.bounds, from: card).minY
    guard abs(top - rootView.card.frame.minY) < 1 else { return false }          // a lower pane of a stacked split
    let area = rootView.convert(page.bounds, from: page)
    let point = rootView.convert(event.locationInWindow, from: nil)
    return PageTopDrag.isInStrip(CGPoint(x: point.x - area.minX, y: point.y - area.minY), pageWidth: area.width)
  }
}
