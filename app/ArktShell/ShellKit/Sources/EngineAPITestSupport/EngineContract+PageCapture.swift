import EngineAPI

// MARK: - Rule 29 (#646)

extension EngineContract {
  private static func fullPage(_ engine: any EngineClient) throws -> any EnginePageCapture {
    guard let capture = engine.pageCapture, capture.capturesFullPage else {
      throw ContractNotApplicable(driver: "pageCapture")
    }
    return capture
  }

  /// A capture its own progress can stop.
  @MainActor
  private final class Running {
    var task: Task<PageImage?, Never>?
  }

  /// The image holds the whole page: as wide as the visible part and at least as tall. The progress grows to the end.
  public static func fullPageCaptureHoldsTheWholePage(_ h: EngineHarness) async throws {
    let showPage = try driver(h.showPage, "showPage")
    let engine = h.makeEngine()
    let capture = try fullPage(engine)
    let id = engine.createTab(url: try h.pageURL("FullPage"))
    try await h.settle(engine, id)
    try await showPage(engine, id)
    var progress: [FullPageProgress] = []
    let image = try requireValue(await capture.captureFullPage(of: id) { progress.append($0) }, "a full page")
    let decoded = try requireValue(decode(image.data), "a decodable full page")
    try require(decoded.width == image.pixelWidth && decoded.height == image.pixelHeight,
                "decodes to \(decoded.width)x\(decoded.height), reports \(image)")
    let visible = try requireValue(await engine.pageImage(of: id, .fullFrame), "the visible page")
    let (whole, part) = (Double(image.pixelHeight) / image.scale, Double(visible.pixelHeight) / visible.scale)
    try require(whole >= part - 1, "\(whole) pt tall, the visible part is \(part)")
    try require(zip(progress, progress.dropFirst()).allSatisfy { $0.part <= $1.part }, "goes back: \(progress)")
    let last = try requireValue(progress.last, "progress")
    try require(last.part == last.count, "ends at \(last)")
    engine.closeTab(id, mode: .skipUnloadHandlers)
    try await waitUntil(timeout: .seconds(5)) { engine.snapshot(of: id) == nil }
    try require(await capture.captureFullPage(of: id) { _ in } == nil, "a closed tab must give nil")
  }

  /// A capture that is stopped gives nil, before it began and in the middle.
  public static func stoppedFullPageCaptureGivesNothing(_ h: EngineHarness) async throws {
    let showPage = try driver(h.showPage, "showPage")
    let engine = h.makeEngine()
    let capture = try fullPage(engine)
    let id = engine.createTab(url: try h.pageURL("Stopped"))
    try await h.settle(engine, id)
    try await showPage(engine, id)
    let task = Task { await capture.captureFullPage(of: id) { _ in } }
    task.cancel()
    try require(await task.value == nil, "a stopped capture must give nil")
    let running = Running()
    running.task = Task { await capture.captureFullPage(of: id) { _ in running.task?.cancel() } }
    try require(await running.task?.value == nil, "a capture stopped after its first part must give nil")
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }
}
