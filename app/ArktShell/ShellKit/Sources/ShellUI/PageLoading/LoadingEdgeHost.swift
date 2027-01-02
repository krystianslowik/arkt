import AppKit

/// A card that shows a page, with the loading line on its top edge (#649, #1173): the content card (the main window's,
/// a split pane's and a Little Arkt window's) and the Peek's card. The card says where the line goes; how it looks,
/// moves and is spoken is the same on all of them.
@MainActor
protocol LoadingEdgeHost: NSView {
  /// The line; made on first use.
  var loadingEdge: LoadingEdgeView? { get set }
  /// The view with the card's rounded corners, which clip the line.
  var loadingEdgeClip: NSView { get }
  /// The card in `loadingEdgeClip`: the line lies on its top edge.
  var loadingEdgeArea: CGRect { get }
  /// The tone of the card under the line.
  var loadingEdgeFlavor: ThemeFlavor { get }
  var increaseContrast: @MainActor () -> Bool { get }
  /// The card is out of VoiceOver's reach: its line is not announced.
  var isAccessibilitySuppressed: Bool { get }
}

extension LoadingEdgeHost {
  /// Shows the line on the top edge, inside the card's corners, above the page and the Toolbar.
  func showLoadingEdge(reduceMotion: Bool) {
    let edge = loadingEdge ?? LoadingEdgeView()
    if loadingEdge == nil {
      loadingEdgeClip.addSubview(edge, positioned: .above, relativeTo: nil)
      loadingEdge = edge
      applyLoadingEdgeColor()
    }
    layoutLoadingEdge()
    edge.show(reduceMotion: reduceMotion)
  }

  /// Takes the line off at once.
  func removeLoadingEdge() { loadingEdge?.takeDown() }

  func layoutLoadingEdge() { loadingEdge?.place(in: loadingEdgeArea) }

  func applyLoadingEdgeColor() {
    guard let loadingEdge else { return }
    let token = increaseContrast() ? ShellTokens.loadingEdgeIncreasedContrast : ShellTokens.loadingEdge
    loadingEdge.setColor(token.resolve(loadingEdgeFlavor).cgColor)
  }

  /// The card's accessibility value while the line shows.
  var loadingEdgeValue: String? { loadingEdge?.isShown == true ? LoadingEdgeView.spoken : nil }
}
