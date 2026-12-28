import EngineAPI
import Foundation

// MARK: - Rule 30 (#637): clearing browsing data

extension EngineContract {
  /// Two engines, so history goes with the downloads still there and the other way round.
  public static func clearingRemovesOnlyTheKindsAsked(_ h: EngineHarness) async throws {
    for kind in [ClearableData.history, .downloads] { try await clearing(kind, h) }
  }

  private static func clearing(_ kind: ClearableData, _ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    guard let clearing = engine.dataClearing else { throw ContractNotApplicable(driver: "dataClearing") }
    let window = engine.createWindow(host: h.makeWindowHost())
    let tab = engine.createTab(url: try h.pageURL("Visited"), in: window)
    try await h.settle(engine, tab)

    let before = await clearing.estimateClearableData(since: nil)
    try require(before.pages != 0, "the page that loaded is counted")
    try require(await clearing.clear([], since: nil).isEmpty, "clearing nothing fails nothing")
    let tomorrow = Date().addingTimeInterval(86_400)
    let none = await clearing.estimateClearableData(since: tomorrow)
    try require(none.pages ?? 0 == 0, "no page was visited after tomorrow")
    _ = await clearing.clear([.history, .downloads], since: tomorrow)
    let untouched = await clearing.estimateClearableData(since: nil)
    try require(untouched.pages == before.pages && untouched.downloads == before.downloads,
                "what is older than the start date stays")

    try require(await clearing.clear([kind], since: nil).isEmpty, "\(kind) is cleared")
    let after = await clearing.estimateClearableData(since: nil)
    if kind == .history {
      try require(after.pages ?? 0 == 0, "no page is left")
      try require(after.downloads == before.downloads, "the downloads list stays when only history is cleared")
    } else {
      try require(after.downloads ?? 0 == 0, "no download is left in the list")
      try require(after.pages == before.pages, "history stays when only the downloads list is cleared")
    }
    try require(engine.tabIDs.contains(tab), "an open tab stays")
  }
}
