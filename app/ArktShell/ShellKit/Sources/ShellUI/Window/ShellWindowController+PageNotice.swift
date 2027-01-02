import AppKit

// Pages without a page in the shell window (#1198, design/look-2027/README.md, group 6): the theme each one draws and
// the page of an empty Space or private window. What each card shows is derived from the window's state, so no place
// that empties the card has to say so.

extension ShellWindowController {
  func wireNotice(_ view: PageNoticeView) {
    view.isDefault = true
    view.keyboardIsElsewhere = { [weak self] in
      guard let self else { return true }
      return peek.isOpen || isShowingOnboarding
    }
    view.onAction = { [weak self, weak view] action in
      guard let self else { return }
      switch action {
      case .importData: onImportFromArc?()
      case .newSpace: onNewSpace?()
      case .newTab: commandBar.toggle(.newTab)
      case .moveHere: if let node = view?.node { activate(node: node) }
      case .tryAgain: if let node = profileWait?.node { activate(node: node) }
      case .reload, .closeTab: break                       // the crashed tab presenter's
      }
    }
    view.onStep = { [weak self] step in self?.firstPage?.press(step) }
  }

  // MARK: Nothing open

  /// The card is blank and stays so: no page, no split, no placeholder, and the window is not going away.
  private var emptyPageKind: PageNoticeView.Kind? {
    guard currentTab == nil, !isShowingEmptyState, rootView.card.contentView == nil, splitState.split == nil,
          lifecycle.nodeToReshow == nil, !isClosed, !isWindowCloseRequested else { return nil }
    if isPrivateWindow {
      let presentation = sidebarController.presentation
      return .privateWindow(presentation, profile: presentation == .incognito ? defaultProfileToName : nil)
    }
    if let profileWait { return profileWait.hasFailed ? profileFailure(of: profileWait) : nil }      // #101
    let space = currentSpace.flatMap { sidebar.space($0) }
    if let firstPage, !firstPage.state.rows.isEmpty {
      return space.map { .firstPage(space: $0.title, isFinished: firstPage.state.isFinished) }
    }
    return space.map { .emptySpace(name: $0.title) }
  }

  /// Shows the page of an empty Space or private window while the card is blank, and takes it away with the first
  /// page. Does nothing while a change of pages is under way: its end asks again.
  func refreshEmptyPage() {
    if firstPage != nil, hasOpenPage { firstPage = nil }              // #1050: gone for good
    guard pageChangeDepth == 0 else { return }
    let card = rootView.card
    let shown = (card.pageOverlayView as? PageNoticeView).flatMap { $0.tab == nil ? $0 : nil }
    guard let kind = emptyPageKind else {
      if shown != nil { card.setPageOverlay(nil) }
      return
    }
    let theme = noticeTheme(for: nil)
    if let shown {
      let wasFirstPage = shown.stepList != nil
      shown.kind = kind
      shown.show(theme: theme)
      showSteps(on: shown, animated: wasFirstPage)
    } else {
      let view = PageNoticeView(kind, theme: theme)
      emptyPagesMade += 1
      wireNotice(view)
      showSteps(on: view, animated: false)
      card.setPageOverlay(view)
    }
  }

  private func showSteps(on view: PageNoticeView, animated: Bool) {
    guard case .firstPage = view.kind, let firstPage else { return }
    view.showSteps(firstPage.state, canImport: firstPage.canImport, animated: animated)
  }

  // MARK: Theme

  /// The theme for a page about `node`: its Space's as the sidebar draws it, else the current Space's (a Favorite, a
  /// Peek). A private window has its backdrop.
  func noticeTheme(for node: NodeID?) -> SpaceThemeInfo {
    if let backdrop = sidebarController.privateBackdrop { return backdrop }
    let space = node.flatMap { sidebar.spaceID(containing: $0) } ?? currentSpace
    return space.flatMap { sidebarController.drawnSpace($0)?.theme } ?? defaultNoticeTheme
  }

  /// No Space yet.
  var defaultNoticeTheme: SpaceThemeInfo {
    let context = sidebarController.themeContext
    return ThemeContrast.drawn(SpaceThemeCatalog.defaultFamily.theme(context.appearance), in: context)
  }

  /// A Space's color, the window's appearance or Increase Contrast changed.
  func refreshNoticeThemes(crossfade: Bool = false) {
    madeEmptyState?.show(theme: defaultNoticeTheme, crossfade: crossfade)
    if let placeholder = handoffPlaceholder {
      placeholder.show(theme: noticeTheme(for: placeholder.node), crossfade: crossfade)
    }
    for view in pageCards.map(\.pageOverlayView) + [peekCard?.card.pageOverlayView] {
      guard let view = view as? PageNoticeView else { continue }
      view.show(theme: noticeTheme(for: view.tab.flatMap { nodeByTab[$0] }), crossfade: crossfade)
    }
  }
}
