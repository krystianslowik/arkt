import EngineAPI

// Capture (#646): a full page is `fullPageParts` frames tall. With `holdsFullPageParts` each part waits for
// `finishFullPagePart()`, so a test can look at the progress and stop in the middle.
// Every address change here is a new document (`load`), so another address means the page went away (rule 29).
extension InMemoryEngine: EnginePageCapture {
  public var pageCapture: (any EnginePageCapture)? { offersPageCapture ? self : nil }

  public func captureFullPage(of id: TabID, progress: @escaping @MainActor (FullPageProgress) -> Void) async
    -> PageImage? {
    guard capturesFullPage, let url = snapshots[id]?.url, !framesUnavailable.contains(id) else { return nil }
    let parts = fullPageParts
    for part in 1...parts {
      guard !Task.isCancelled, snapshots[id]?.url == url else { return nil }
      progress(FullPageProgress(part: part, count: parts))
      if holdsFullPageParts { await waitForPart() }
    }
    guard !Task.isCancelled, snapshots[id]?.url == url, let frame = Self.syntheticFrame(for: url, pages: parts) else {
      return nil
    }
    return await PageImageEncoder.encode(frame, scale: 2, .fullFrame)
  }

  private func waitForPart() async {
    await withTaskCancellationHandler {
      await withCheckedContinuation { gate in
        if Task.isCancelled { gate.resume() } else { fullPageGate = gate }
      }
    } onCancel: {
      Task { @MainActor in self.finishFullPagePart() }
    }
  }

  /// Test driver: the part being copied is done.
  public func finishFullPagePart() {
    fullPageGate?.resume()
    fullPageGate = nil
  }
}
