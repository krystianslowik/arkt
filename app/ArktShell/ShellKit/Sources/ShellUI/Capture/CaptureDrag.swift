import AppKit
import Carbon.HIToolbox
import EngineAPI

/// Holding Command and Shift and dragging on a page captures the frame on release (#646, BH-210, GS-037). Off by
/// default, and nothing listens until it is on.
///
/// A press with both keys may also be a click on a link, so it waits until the pointer has moved: a click then goes to
/// the page as it was, press and release.
@MainActor
final class CaptureDrag {
  /// How far the pointer moves before a press is a drag.
  static let threshold: CGFloat = 4

  private enum State {
    case idle
    case pressed(NSEvent, CaptureController, TabID)
    /// Until the button is up, also when the capture ended before that.
    case dragging(CaptureController)
  }

  /// The event monitor exists only while it is on.
  var isOn = false {
    didSet {
      guard isOn != oldValue else { return }
      isOn ? startListening() : stopListening()
    }
  }

  /// The page under a press, and what captures it.
  private let target: @MainActor (NSEvent) -> (CaptureController, TabID)?
  private var state = State.idle
  /// When the press that `putBack` returned to the app was made. It comes by here again and is left alone.
  private var returned: TimeInterval?
  /// Puts events in front of the app's next ones, in this order; tests replace it. The press goes through the app and
  /// not straight to its window, so the panes' and Peek's own monitors see it too.
  var putBack: @MainActor ([NSEvent]) -> Void = { events in
    for event in events.reversed() { NSApp.postEvent(event, atStart: true) }
  }
  private var monitor: Any?

  init(target: @escaping @MainActor (NSEvent) -> (CaptureController, TabID)?) { self.target = target }

  var isListening: Bool { monitor != nil }

  isolated deinit { stopListening() }

  private func startListening() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [
      .leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown,
    ]) { [weak self] event in
      guard let self else { return event }
      return handle(event)
    }
  }

  private func stopListening() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if case .dragging(let capture) = state { capture.cancelDrag() }
    state = .idle
    returned = nil
  }

  /// Returns what the app gets instead of `event`, nil for nothing.
  func handle(_ event: NSEvent) -> NSEvent? {
    switch (state, event.type) {
    case (_, .leftMouseDown):
      if case .dragging(let capture) = state { capture.cancelDrag() }     // a release this app never saw
      state = .idle
      let isReturned = returned.map { abs($0 - event.timestamp) < 0.001 } ?? false
      returned = nil
      guard !isReturned, event.clickCount <= 1,
            event.modifierFlags.intersection([.command, .shift, .option, .control]) == [.command, .shift],
            let (capture, tab) = target(event) else { return event }
      state = .pressed(event, capture, tab)
      return nil
    case (.pressed(let press, let capture, let tab), .leftMouseDragged):
      let (from, to) = (press.locationInWindow, event.locationInWindow)
      guard hypot(to.x - from.x, to.y - from.y) >= Self.threshold else { return nil }
      guard capture.beginDrag(on: tab, at: from) else {
        giveBack(press, before: event)
        return nil
      }
      state = .dragging(capture)
      capture.drag(to: to)
      return nil
    case (.pressed(let press, _, _), .leftMouseUp):
      giveBack(press, before: event)
      return nil
    case (.dragging(let capture), .leftMouseDragged):
      capture.drag(to: event.locationInWindow)
      return nil
    case (.dragging(let capture), .leftMouseUp):
      state = .idle
      capture.endDrag()
      return nil
    case (.dragging(let capture), .keyDown):
      if event.keyCode == UInt16(kVK_Escape) { capture.cancelDrag() }
      return nil
    default:
      return event
    }
  }

  /// It was no drag: the page gets the press it did not get.
  private func giveBack(_ press: NSEvent, before event: NSEvent) {
    state = .idle
    returned = press.timestamp
    putBack([press, event])
  }
}

extension CaptureController {
  /// The one of `tabs` whose page is what a click at `point` of `window` hits.
  func tab(at point: NSPoint, of tabs: [TabID], in window: NSWindow?) -> TabID? {
    guard let content = window?.contentView else { return nil }
    let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
    return tabs.first { tab in
      guard let page = page(of: tab) else { return false }
      return hit?.isDescendant(of: page) ?? false
    }
  }
}
