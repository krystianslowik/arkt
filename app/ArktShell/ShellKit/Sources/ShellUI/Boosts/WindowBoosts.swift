import AppKit
import EngineAPI

/// One browser window's part of Boosts (#645): the panel below the address pill, the code pane in the card and picking
/// an element, one of them at a time, for the site of the current page. Each closes when the window shows another tab
/// or site. A window has this only while the app has a `BoostsCenter`.
@MainActor
final class WindowBoosts {
  let center: BoostsCenter
  private weak var owner: ShellWindowController?
  let panel: BoostPanelController
  private(set) var codePane: BoostCodePane?
  private(set) var picker: BoostPickerView?
  /// The tab the code pane or the picker belongs to, and its site.
  private var place: (tab: TabID, site: String)?
  /// What was hidden since picking began, for Undo.
  private var picked: [String] = []
  private(set) var deleteSheet: DialogSheet?
  private var observation: BoostsCenter.Observation?
  /// The Boosts before the last change, to tell which open pages still have another script.
  private var known: [String: SiteBoost] = [:]
  private(set) var tabsToReload: Set<TabID> = []
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion } {
    didSet { panel.reduceMotion = reduceMotion }
  }
  var announce: @MainActor (String) -> Void = { text in
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
      .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
    ])
  }

  init(center: BoostsCenter, owner: ShellWindowController) {
    self.center = center
    self.owner = owner
    panel = BoostPanelController(center: center)
    for boost in center.boosts { known[boost.site] = boost }
    observation = center.observe { [weak self] site in self?.boostChanged(site) }
    panel.needsReload = { [weak self] in
      guard let self, let tab = self.owner?.currentTab else { return false }
      return tabsToReload.contains(tab)
    }
    // With the code pane open, closing it may give the page room again.
    panel.canHideElement = { [weak self] in
      guard let self, codePane == nil, let card = self.owner?.pageControlsHost as? ContentCardView else { return true }
      return !card.toolsHidePage
    }
    panel.onReturnFocus = { [weak owner] in owner?.returnFocusToPage() }
    panel.onHideElement = { [weak self] in self?.startPicking() }
    panel.onCode = { [weak self] in self?.showCode() }
    panel.onReload = { [weak self] in self?.reloadPage() }
    panel.onDelete = { [weak self] in
      if let self, let site = panel.site { confirmDelete(site) }
    }
  }

  /// The site a Boost can be made for now: the current page's, as the engine names it. None in a private window, under
  /// a Peek, whose page is another one, and during the first run.
  var site: String? { site(of: owner?.currentTab) }

  func site(of tab: TabID?) -> String? {
    guard let owner, !owner.isPrivateWindow, owner.peek.addressOverride == nil, owner.onboarding == nil,
          let tab else { return nil }
    return center.engine.site(of: tab)
  }

  // MARK: Panel

  func togglePanel(anchoredTo anchor: URLBarView) {
    if panel.isShown { return panel.hide(keyboard: false) }
    guard let site else { return }
    stopPicking(reopens: false)
    panel.show(for: site, anchoredTo: anchor)
  }

  private func reopenPanel() {
    guard let anchor = owner?.boostAnchor, let site else { return }
    panel.show(for: site, anchoredTo: anchor)
  }

  // MARK: Following the window

  /// The current tab, its page or what covers it changed.
  func pageDidChange() {
    let site = site
    if panel.isShown, panel.site != site || !panel.isAnchorShown { panel.hide(keyboard: false) }
    guard let place else { return }
    // The page may have moved to another card, as when it joins a split.
    let card = (codePane ?? picker)?.owningCard
    if place.tab != owner?.currentTab || place.site != site || card !== owner?.pageControlsHost {
      closeCode(keyboard: false)
      stopPicking(reopens: false)
    } else {
      codePane?.scheme = center.engine.scheme(of: place.tab)
    }
  }

  func handle(_ event: EngineEvent) {
    switch event {
    case .pageReplaced(let tab):                      // not when a load starts: it may leave the page as it is
      if tabsToReload.remove(tab) != nil { panel.refresh() }
    case .tabClosed(let tab, _): tabsToReload.remove(tab)
    // What the page asks takes the keyboard, so Escape would no longer end picking.
    case .dialogRequested(let dialog) where dialog.tab == place?.tab: stopPicking(reopens: false)
    case .pagePromptRequested(let prompt) where prompt.isSheet && prompt.tab == place?.tab: stopPicking(reopens: false)
    default: break
    }
  }

  func closeAll() {
    panel.hide(keyboard: true)
    closeCode(keyboard: false)
    stopPicking(reopens: false)
    observation = nil
  }

  private func boostChanged(_ site: String) {
    let old = known[site], new = center.boost(of: site)
    if center.runsScripts, let owner {
      tabsToReload.formUnion(owner.tabsWithRows.filter { tab in
        guard center.engine.site(of: tab) == site, let scheme = center.engine.scheme(of: tab) else { return false }
        return old?.runningScript(on: scheme) ?? "" != new?.runningScript(on: scheme) ?? ""
      })
    }
    known[site] = new
    panel.refresh()
  }

  private func reloadPage() {
    if let owner, let tab = owner.currentTab { owner.engine.reload(tab) }
  }

  // MARK: Code

  func showCode() {
    guard let owner, let site, let tab = owner.currentTab, let card = owner.pageControlsHost as? ContentCardView else {
      return
    }
    panel.hide(keyboard: false)
    stopPicking(reopens: false)
    closeCode(keyboard: false)
    let pane = BoostCodePane(site: site, center: center)
    pane.scheme = center.engine.scheme(of: tab)
    pane.onDone = { [weak self] in self?.closeCode(keyboard: true) }
    pane.onRun = { [weak self] in self?.reloadPage() }
    codePane = pane
    place = (tab, site)
    card.sidePaneView = pane
    card.layoutSubtreeIfNeeded()
    pane.animateIn(reduceMotion: reduceMotion())
    owner.window?.makeFirstResponder(pane.editor)
  }

  func closeCode(keyboard: Bool) {
    guard let pane = codePane else { return }
    let hadFocus = (owner?.window?.firstResponder as? NSView)?.isDescendant(of: pane) == true
    codePane = nil
    place = nil
    pane.owningCard?.sidePaneView = nil
    panel.refresh()
    if keyboard || hadFocus { owner?.returnFocusToPage() }
  }

  // MARK: Picking

  /// The user pressed Hide an Element. Not while docked tools hide the page: there is nothing to pick.
  func startPicking() {
    guard let owner, let site, let tab = owner.currentTab, let card = owner.pageControlsHost as? ContentCardView
    else { return }
    closeCode(keyboard: false)                             // it may be what leaves the page no room
    card.layoutSubtreeIfNeeded()
    guard !card.toolsHidePage else { return panel.refresh() }
    panel.hide(keyboard: false)
    stopPicking(reopens: false)
    owner.capture.cancel()                                 // #646: one tool has the page
    guard center.engine.startPicking(in: tab, onEvent: { [weak self] in self?.handle($0) }) else { return }
    center.turnOnToHide(on: site)
    let view = BoostPickerView(frame: .zero)
    view.onHide = { [weak self] in self?.hide($0) }
    view.onUndo = { [weak self] in self?.undoHide() }
    view.onDone = { [weak self] in self?.stopPicking(reopens: true) }
    picker = view
    place = (tab, site)
    picked = []
    card.pageToolView = view
    card.onPageToolLosesPage = { [weak self] in self?.stopPicking(reopens: false) }
    card.layoutSubtreeIfNeeded()
    owner.window?.makeFirstResponder(view.doneButton)      // Escape and Return reach the bar, not the page
    announce("Picking. Click an element to hide it")
  }

  func stopPicking(reopens: Bool) {
    guard let view = picker else { return }
    let hadFocus = (owner?.window?.firstResponder as? NSView)?.isDescendant(of: view) == true
    picker = nil
    if let place { center.engine.stopPicking(in: place.tab) }
    place = nil
    if let card = view.owningCard {
      card.onPageToolLosesPage = nil
      card.pageToolView = nil
    }
    if reopens { reopenPanel() } else if hadFocus { owner?.returnFocusToPage() }
  }

  private func handle(_ event: BoostPickingEvent) {
    guard let picker else { return }
    switch event {
    case .hovered(let element):
      let before = picker.element
      picker.hover(element?.cleaned)
      if let now = picker.element, now.selector != before?.selector { announce(now.name) }
    case .picked(let element): if let element = element.cleaned { hide(element) }
    case .ended: stopPicking(reopens: false)
    }
  }

  private func hide(_ element: BoostElement) {
    // An event that comes late must not write to a site the tab has left.
    guard let picker, let place, center.engine.site(of: place.tab) == place.site else { return }
    let site = place.site
    let isNew = center.boost(of: site)?.hidden.contains { $0.selector == element.selector } != true
    guard center.hide(element, on: site) else {
      announce("\(element.name) cannot be hidden")
      return
    }
    if isNew { picked.append(element.selector) }
    picker.show(nil)
    picker.showCount(picked.count)
    owner?.window?.makeFirstResponder(picker.doneButton)
    announce("\(element.name) hidden")
  }

  private func undoHide() {
    guard let picker, let site = place?.site, let last = picked.popLast() else { return }
    let name = center.boost(of: site)?.hidden.first { $0.selector == last }?.name
    center.show(last, on: site)
    picker.showCount(picked.count)
    if picked.isEmpty { owner?.window?.makeFirstResponder(picker.doneButton) }     // Undo went off
    if let name { announce("\(name) shown") }
  }

  // MARK: Deleting

  static func deleteQuestion(_ boost: SiteBoost) -> DialogContent {
    let hasCode = !boost.css.isBlank || !boost.shownScript.isBlank
    return DialogContent(
      title: "Delete this Boost?",
      paragraphs: [.init("\(boost.shownSite) looks as its makers made it again."
        + (hasCode ? " The code you wrote for it is deleted too." : "") + " This cannot be undone.")],
      primaryTitle: "Delete Boost", cancelTitle: "Cancel", defaultButton: .none, isDestructive: true, width: 400)
  }

  private func confirmDelete(_ site: String) {
    guard deleteSheet == nil, let window = owner?.window, let boost = center.boost(of: site) else { return }
    panel.hide(keyboard: false)
    let sheet = DialogSheet(content: Self.deleteQuestion(boost))
    deleteSheet = sheet
    sheet.onAnswer = { [weak self] answer in
      self?.deleteSheet = nil
      if answer == .primary { self?.center.remove(site) }
    }
    sheet.begin(on: window)
  }
}

extension NSView {
  /// The card this view stands in.
  fileprivate var owningCard: ContentCardView? {
    var view = superview
    while let next = view, !(next is ContentCardView) { view = next.superview }
    return view as? ContentCardView
  }
}
