import EngineAPI
import Foundation

/// The saved back and forward lists of the sidebar's tabs (#612); `CoreBridge.TabHistoryKeeper` in the app. The regular
/// windows report to it. Incognito, Blank and Little Arkt windows never do.
@MainActor
public protocol TabHistoryKeeping: AnyObject {
  /// The list for `node`, whose page opens at `url`; nil when none is saved.
  func savedList(of node: NodeID, openingAt url: URL) -> TabHistoryList?
  /// The page of `node` moved, or got its list.
  func listChanged(_ list: TabHistoryList, of node: NodeID)
  /// The page of `node` was closed and not with its window: the row opens without a list next time.
  func pageClosed(of node: NodeID)
}

extension ShellWindowController {
  /// The page of `node` with its saved list, in `window`, the engine window of its profile (#101). Nil
  /// without a list, in a private window, and when the engine refuses it.
  func openSavedPage(of node: NodeID, at url: URL, in window: EngineWindowID) -> TabID? {
    guard !isPrivateWindow, let list = tabHistories?.savedList(of: node, openingAt: url) else { return nil }
    return engine.createTab(history: list, in: window)
  }

  func saveTabHistory(of node: NodeID) {
    guard let tabHistories, !isPrivateWindow, let tab = tabsByNode[node], hasPageOfItsProfile(node, tab),
          let list = engine.historyList(of: tab) else { return }          // #101: not a page its row has left behind
    tabHistories.listChanged(list, of: node)
  }

  /// The events after which the engine's list can be another one. A load's end is among them: until it commits, the
  /// page shown is not in the list yet.
  func saveTabHistory(after event: EngineEvent, of node: NodeID) {
    switch event {
    case .urlChanged, .historyChanged, .loadingChanged(_, isLoading: false): saveTabHistory(of: node)
    default: break
    }
  }
}
