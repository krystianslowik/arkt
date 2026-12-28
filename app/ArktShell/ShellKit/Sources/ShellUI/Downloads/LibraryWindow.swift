import AppKit

/// The Library window: a full-size content view under a transparent, hidden title, so the title, the search field and
/// the filter button share the traffic lights' 52 pt bar. Cmd-F focuses the search field and Cmd-W closes the window.
@MainActor
final class LibraryWindow: NSWindow {
  var onFind: (@MainActor () -> Void)?
  /// Escape that no view took: nothing has the focus on History, for one, and AppKit then only beeps.
  var onEscape: (@MainActor () -> Void)?

  /// Close, minimize and zoom at x 20, 40 and 60, centered in the 52 pt bar. Only the buttons' host is narrowed to the
  /// buttons, so it never takes clicks from the title, the search field or the filter button; the window's top rim
  /// spans the window.
  func layoutTrafficLights() {
    titlebarRelayout.placing(in: self) {
      placeTrafficLights(barHeight: DownloadsMetrics.barHeightWindow, firstX: DownloadsMetrics.trafficLightX,
                         spacing: DownloadsMetrics.trafficLightSpacing)
    }
  }

  /// A change between light and dark makes AppKit lay the titlebar out again.
  private lazy var titlebarRelayout = TitlebarRelayoutObserver { [weak self] in
    guard let self, !self.styleMask.contains(.fullScreen) else { return }
    self.contentView?.needsLayout = true   // LibraryWindowController.layoutContent() places them
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53, let onEscape { onEscape() } else { super.keyDown(with: event) }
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
