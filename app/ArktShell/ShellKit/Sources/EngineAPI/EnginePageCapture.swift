import Foundation

// Capture (#646, design/capture). The image of the visible page is `EngineClient.pageImage(of:_:)`, which every engine
// has; this seam says that an engine's pages can be captured at all, and adds the page beyond the visible part. An
// engine that does not have it keeps the default nil, and the shell shows no way to start a capture.

/// How far a full-page capture is: `part` of `count`, from 1.
public struct FullPageProgress: Hashable, Sendable {
  public var part: Int
  public var count: Int

  public init(part: Int, count: Int) {
    self.part = part
    self.count = count
  }
}

@MainActor
public protocol EnginePageCapture: AnyObject {
  /// Whether `captureFullPage` works. False: only the visible page can be captured, and the shell offers no Full Page.
  var capturesFullPage: Bool { get }
  /// The whole page of `id`, top to bottom, as wide as it is shown (contract rule 29). The page is not scrolled and
  /// nothing about it changes. `progress` is called on the main actor, never with a smaller part than before. A page
  /// too long for one image at the screen's scale comes back at a smaller `scale`, never cut off.
  ///
  /// Nil for an unknown or closed tab, for one without a frame, when the tab went to another document meanwhile, and
  /// when it failed. An address that changes within the same document (a fragment, `replaceState`) does not end it.
  /// The shell stops a capture by cancelling its task: the engine then gives up soon, returns nil and reports no more
  /// progress.
  func captureFullPage(of id: TabID, progress: @escaping @MainActor (FullPageProgress) -> Void) async -> PageImage?
}

extension EngineClient {
  public var pageCapture: (any EnginePageCapture)? { nil }
}
