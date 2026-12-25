import EngineAPI
import Foundation

// MARK: - Rule 28 (#637): clearing browsing data

extension EngineContract {
  public static func clearingRemovesOnlyTheKindsAsked(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    guard let clearing = engine.dataClearing else { throw ContractNotApplicable(driver: "dataClearing") }
    let window = engine.createWindow(host: h.makeWindowHost())
    let tab = engine.createTab(url: try h.pageURL("Visited"), in: window)
    try await h.settle(engine, tab)

    let before = await clearing.estimateClearableData(since: nil)
    try require(await clearing.clear([], since: nil).isEmpty, "clearing nothing fails nothing")
    let tomorrow = Date().addingTimeInterval(86_400)
    let none = await clearing.estimateClearableData(since: tomorrow)
    try require(none.pages ?? 0 == 0, "no page was visited after tomorrow")
    _ = await clearing.clear([.history, .downloads], since: tomorrow)
    let untouched = await clearing.estimateClearableData(since: nil)
    try require(untouched.pages == before.pages && untouched.downloads == before.downloads,
                "what is older than the start date stays")

    try require(await clearing.clear([.downloads], since: nil).isEmpty, "the downloads list is cleared")
    let kept = await clearing.estimateClearableData(since: nil)
    try require(kept.isEmpty(.downloads) || kept.downloads == nil, "no download is left in the list")
    try require(kept.pages == before.pages, "history stays when only the downloads list is cleared")

    try require(await clearing.clear([.history], since: nil).isEmpty, "history is cleared")
    let after = await clearing.estimateClearableData(since: nil)
    try require(after.isEmpty(.history) || after.pages == nil, "no page is left")
    try require(engine.tabIDs.contains(tab), "an open tab stays")
  }
}
