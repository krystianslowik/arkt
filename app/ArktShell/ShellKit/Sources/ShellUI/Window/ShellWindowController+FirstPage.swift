import AppKit

/// The first page after setup (#1050): this window's until any page opens in it, whatever Space it shows.
extension ShellWindowController {
  /// A page is open in this window, also in another Space, or the card stands for one that is open in another window.
  var hasOpenPage: Bool { currentTab != nil || !tabsByNode.isEmpty || rootView.card.contentView != nil }

  /// Setup ended with nothing open. `steps`: what was skipped; with none the empty Space's own page shows.
  func showFirstPage(steps: Set<FirstPageState.Step>, services: any OnboardingServices, webStoreURL: URL) {
    firstPage = FirstPageController(shell: self, steps: steps, services: services, webStoreURL: webStoreURL)
    refreshEmptyPage()
  }

  /// An import began or ended anywhere in the app: only one runs at a time.
  public func browserDataImportRuns(_ runs: Bool) { firstPage?.isImportRunning = runs }

  /// An import ended. `startedHere`: this window's first page asked for it, so the window goes to what it brought, as
  /// setup does. One from the menu or from Settings leaves the Space alone.
  public func browserDataImportEnded(_ outcome: BrowserDataImportOutcome, startedHere: Bool) {
    guard let firstPage, outcome.importedAnything else { return }
    firstPage.send(.importFinished)
    if startedHere, let first = outcome.importedSpaces.first, sidebar.space(first) != nil {
      sidebarController.showSpace(first)
    }
  }
}
