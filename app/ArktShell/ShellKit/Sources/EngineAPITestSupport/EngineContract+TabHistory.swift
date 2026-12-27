import EngineAPI
import Foundation

// MARK: - Rule 37 (#612): a tab opens with a saved back and forward list

extension EngineContract {
  private static func requireRestoring(_ engine: any EngineClient) throws {
    guard engine.restoresTabHistory else { throw ContractNotApplicable(driver: "restoresTabHistory") }
  }

  public static func aTabOpensWithItsSavedList(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    try requireRestoring(engine)
    let names = ["SavedOne", "SavedTwo", "SavedThree", "SavedFour", "SavedFive"]
    let pages = try names.map { HistoryEntry(url: try h.pageURL($0), title: $0) }
    let window = engine.createWindow(host: h.makeWindowHost())
    let id = try requireValue(engine.createTab(history: TabHistoryList(entries: pages, current: 2), in: window),
                              "a tab for the list")
    try require(engine.tabIDs == [id] && engine.snapshot(of: id)?.window == window, "the tab is in its window")
    try require(engine.history(of: id) == TabHistory(back: [pages[1], pages[0]], forward: [pages[3], pages[4]]),
                "the list, nearest first: \(String(describing: engine.history(of: id)))")
    engine.activateTab(id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == pages[2].url }
    try await h.settle(engine, id)
    let list = try requireValue(engine.historyList(of: id), "the list of a loaded tab")
    try require(list.entries.map(\.url) == pages.map(\.url) && list.current == 2, "loading changes nothing: \(list)")

    engine.goBack(id)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == pages[1].url }
    try await h.settle(engine, id)
    engine.goToHistory(id, offset: 3)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.url == pages[4].url }
    try await h.settle(engine, id)
    let end = try requireValue(engine.historyList(of: id), "the list at its end")
    try require(end.entries.map(\.url) == pages.map(\.url) && end.current == 4, "moving keeps the entries: \(end)")
  }

  public static func aListWithoutACurrentEntryOpensNoTab(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    try requireRestoring(engine)
    let window = engine.createWindow(host: h.makeWindowHost())
    let page = HistoryEntry(url: try h.pageURL("SavedOne"))
    for list in [TabHistoryList(entries: [], current: 0), TabHistoryList(entries: [page], current: 1),
                 TabHistoryList(entries: [page], current: -1)] {
      try require(engine.createTab(history: list, in: window) == nil, "no tab for \(list)")
    }
    try require(engine.tabIDs.isEmpty, "a refused list leaves no tab: \(engine.tabIDs)")
  }
}
