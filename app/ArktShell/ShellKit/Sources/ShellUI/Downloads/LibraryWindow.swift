import AppKit

/// The Library window: a full-size content view under a transparent, hidden title, so the title, the search field and
/// the filter button share the traffic lights' 52 pt bar. Cmd-F focuses the search field and Cmd-W closes the window.
@MainActor
final class LibraryWindow: NSWindow {
  var onFind: (@MainActor () -> Void)?

  /// Close, minimize and zoom at x 20, 40 and 60, centered in the 52 pt bar. Only the buttons' host is narrowed to the
  /// buttons, so it never takes clicks from the title, the search field or the filter button; the window's top rim
  /// spans the window.
  func layoutTrafficLights() {
    placeTrafficLights(barHeight: DownloadsMetrics.barHeightWindow, firstX: DownloadsMetrics.trafficLightX,
                       spacing: DownloadsMetrics.trafficLightSpacing)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if flags == .command, event.type == .keyDown {
      switch event.charactersIgnoringModifiers {
      case "f":
        onFind?()
        return true
      case "w":
        performClose(nil)
        return true
      default:
        break
      }
    }
    return super.performKeyEquivalent(with: event)
  }
}
