import AppKit
import EngineAPI

/// Moves rows to a Space with another profile (#101, #610). A live page keeps its profile, so it closes and its address
/// opens again in the new one, once its row is shown. In this order, so that a failure loses nothing:
///
/// 1. Ask. Nothing has changed yet.
/// 2. Open the profile. When it does not open, the pages and the rows stay as they are.
/// 3. The windows let go of the pages, and the rows move. When the sidebar refuses, the windows take the pages back.
/// 4. The old pages close without a leave-site question, which was answered with the first one.
///
/// Rows that keep their profile are none of its business: `move` returns nil for them.
@MainActor
public final class ProfileMover {
  private let source: any SidebarSource
  private let engine: any EngineClient
  private let windows: @MainActor () -> [ShellWindowController]
  /// Asks on a window; tests replace it.
  var ask: @MainActor (ProfileMoveQuestion, NSWindow?, @escaping @MainActor (Bool) -> Void) -> Void = { _, _, answer in
    answer(false)
  }
  var askForSpace: @MainActor (SpaceProfileQuestion, NSWindow?, @escaping @MainActor (Bool) -> Void) -> Void = {
    _, _, answer in answer(false)
  }
  /// After a profile opened, whoever asked for it, and for one that was open already: the engine can open one itself.
  var didOpen: @MainActor (EngineProfileID) -> Void = { _ in }
  /// The sheet on each window, held until its own answer or until the window closes.
  private var sheets: [ObjectIdentifier: OpenSheet] = [:]
  /// The questions without an answer, oldest first.
  private var waiting: [Waiting] = []
  /// Where moved pages were, until their rows are shown: a pinned row's own address may be another.
  private var addresses: [NodeID: URL] = [:]
  /// How many changes wait for a profile to open: it is not deleted meanwhile.
  private var opening: [EngineProfileID: Int] = [:]
  /// Being deleted by the engine: nothing opens them, and no Space takes them.
  private(set) var leaving: Set<EngineProfileID> = []
  /// The page whose leave-site question an Undo waits for.
  private var leaveObservation: EngineObservation?
  /// The rows whose pages the user let go for the Undo under way, in that order, with the window that showed each:
  /// weak, as every window holds this object, and a row that is archived meanwhile stays in the list.
  private var left: [LeftPage] = []

  private struct OpenSheet {
    let sheet: DialogSheet
    let answer: @MainActor (Bool) -> Void
    let closing: any NSObjectProtocol
  }

  private struct Waiting {
    let id = UUID()
    weak var window: NSWindow?
    /// Whether it still asks about what is there.
    let isCurrent: @MainActor () -> Bool
    /// Runs in place of the answer once it does not.
    let onDrop: @MainActor () -> Void
  }

  private struct LeftPage {
    weak var window: ShellWindowController?
    let node: NodeID
  }

  /// `windows`: every window that can have a page of a row.
  init(source: any SidebarSource, engine: any EngineClient,
       windows: @escaping @MainActor () -> [ShellWindowController]) {
    self.source = source
    self.engine = engine
    self.windows = windows
    ask = { [weak self] question, window, answer in self?.present(question.content, on: window, answer: answer) }
    askForSpace = { [weak self] question, window, answer in
      self?.present(question.content, on: window, answer: answer)
    }
  }

  /// Shows a failure on `window`; tests replace it.
  lazy var tell: @MainActor (String, NSWindow?) -> Void = { [weak self] text, window in
    self?.present(DialogContent(title: text, primaryTitle: "OK"), on: window) { _ in }
  }

  private func present(_ content: DialogContent, on window: NSWindow?, answer: @escaping @MainActor (Bool) -> Void) {
    guard let window, window.attachedSheet == nil else { return answer(false) }
    let key = ObjectIdentifier(window), sheet = DialogSheet(content: content)
    let closing = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: window, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.takeSheet(key)?(false) }
    }
    sheets[key] = OpenSheet(sheet: sheet, answer: answer, closing: closing)
    sheet.onAnswer = { [weak self] response in self?.takeSheet(key)?(response == .primary) }
    sheet.begin(on: window)
  }

  func sheet(on window: NSWindow?) -> DialogSheet? { window.flatMap { sheets[ObjectIdentifier($0)]?.sheet } }

  /// Ends the sheet of that window and returns what waits for its answer.
  private func takeSheet(_ key: ObjectIdentifier) -> (@MainActor (Bool) -> Void)? {
    guard let open = sheets.removeValue(forKey: key) else { return nil }
    NotificationCenter.default.removeObserver(open.closing)
    open.sheet.dismiss()
    return open.answer
  }

  /// A question that `dropOldQuestions` can take back. The result is false for an answer that comes after that.
  private func wait(on window: NSWindow?, isCurrent: @escaping @MainActor () -> Bool,
                    onDrop: @escaping @MainActor () -> Void) -> @MainActor () -> Bool {
    let question = Waiting(window: window, isCurrent: isCurrent, onDrop: onDrop)
    waiting.append(question)
    return { [weak self] in
      guard let self, let index = waiting.firstIndex(where: { $0.id == question.id }) else { return false }
      waiting.remove(at: index)
      return true
    }
  }

  /// After a change: a question in another window that no longer fits the sidebar closes, and that window is told.
  private func dropOldQuestions() {
    let old = waiting.filter { !$0.isCurrent() }
    waiting.removeAll { question in old.contains { $0.id == question.id } }
    for question in old {
      if let window = question.window { _ = takeSheet(ObjectIdentifier(window)) }
      question.onDrop()
    }
  }

  /// The tabs of `nodes` that would change their profile at `location`.
  func tabsChangingProfile(_ nodes: [NodeID], to location: SidebarLocation) -> [NodeID] {
    guard let profile = source.profile(at: location) else { return [] }
    return SidebarShare.tabs(in: nodes, of: source).filter { source.profile(of: $0) != profile }
  }

  /// Runs `write`, which moves `nodes` to `location`, after the question when a tab changes its profile. Nil when none
  /// does: nothing was asked or done. False when it was refused at once; true: it is done or waits for the answer.
  /// `onError` gets the text of a failure.
  func move(_ nodes: [NodeID], to location: SidebarLocation, on window: NSWindow?,
            onError: @escaping @MainActor (String) -> Void, write: @escaping @MainActor () -> Bool) -> Bool? {
    let tabs = tabsChangingProfile(nodes, to: location)
    guard !tabs.isEmpty, let profile = source.profile(at: location) else { return nil }
    let name = source.shownProfileName(profile)
    let question = self.question(for: tabs, to: location, profile: profile)
    // Another window or an automatic pass can have changed the sidebar meanwhile, or a page was opened: then the user
    // agreed to something else.
    let isUnchanged: @MainActor (ProfileMover) -> Bool = { mover in
      mover.source.profile(at: location) == profile && mover.tabsChangingProfile(nodes, to: location) == tabs
        && mover.question(for: tabs, to: location, profile: profile) == question
    }
    let isAnswer = wait(on: window, isCurrent: { [weak self] in self.map(isUnchanged) ?? false },
                        onDrop: { onError(Self.changedMeanwhile) })
    ask(question, window) { [weak self] confirmed in
      guard isAnswer(), confirmed, let self else { return }
      guard isUnchanged(self) else { return onError(Self.changedMeanwhile) }
      open(EngineProfileID(profile), onFailure: { onError(Self.failure(of: name)) }) { [weak self] in
        guard let self else { return }
        guard isUnchanged(self) else { return onError(Self.changedMeanwhile) }
        if isWaitingToClose(tabs) { return onError(Self.waitsToClose) }
        exchange(tabs, write: write)                      // `write` says why it failed
      }
    }
    return true
  }

  private func question(for tabs: [NodeID], to location: SidebarLocation, profile: String) -> ProfileMoveQuestion {
    let space = source.space(at: location).flatMap { source.space($0)?.title }
    return ProfileMoveQuestion(tabs: tabs.count, destination: space ?? ProfileMoveQuestion.favorites,
                               profile: source.shownProfileName(profile), hasOpenPage: hasOpenPage(tabs))
  }

  private func hasOpenPage(_ tabs: [NodeID]) -> Bool {
    tabs.contains { tab in windows().contains { $0.engineTab(of: tab) != nil } }
  }

  /// The same for the page of a Little Arkt window, which has no row yet. `go` moves it. Failures show on `window`.
  func movePage(to space: SidebarSpaceInfo, on window: NSWindow?, go: @escaping @MainActor () -> Void) {
    let name = source.shownProfileName(space.profile)
    let isUnchanged: @MainActor () -> Bool = { [source] in source.space(space.id)?.profile == space.profile }
    let question = ProfileMoveQuestion(tabs: 1, destination: space.title, profile: name, hasOpenPage: true)
    let isAnswer = wait(on: window, isCurrent: isUnchanged, onDrop: { [weak self, weak window] in
      self?.tell(Self.changedMeanwhile, window)
    })
    ask(question, window) { [weak self] confirmed in
      guard isAnswer(), confirmed, let self else { return }
      guard isUnchanged() else { return tell(Self.changedMeanwhile, window) }
      open(EngineProfileID(space.profile), onFailure: { [weak self] in self?.tell(Self.failure(of: name), window) },
           then: { [weak self] in if isUnchanged() { go() } else { self?.tell(Self.changedMeanwhile, window) } })
    }
  }

  static func failure(of profile: String) -> String { "The \(profile) profile didn't open, so nothing moved." }
  static let changedMeanwhile = "The sidebar changed meanwhile, so nothing moved."
  static let waitsToClose = "A page is waiting for your answer, so nothing moved."
  static let staysOpen = "The page stays open, so nothing moved."

  /// A close of one of `tabs` waits for the user's answer: that comes first.
  func isWaitingToClose(_ tabs: [NodeID]) -> Bool {
    windows().contains { window in
      !window.isPrivateWindow && tabs.contains { node in
        window.engineTab(of: node).map { engine.snapshot(of: $0)?.isClosing ?? true } ?? false
      }
    }
  }

  /// An Undo has no question of its own, but a page of `tabs` that asks before it closes is asked as always: it is
  /// shown and closes the usual way. `answered` runs later, with false when the user stays, and not at all when its
  /// window goes. False, and nothing happens, when no page would ask.
  func askBeforeClosing(_ tabs: [NodeID], answered: @escaping @MainActor (Bool) -> Void) -> Bool {
    for window in windows() where !window.isPrivateWindow && !window.isClosed {
      for node in tabs {
        guard let tab = window.engineTab(of: node), engine.snapshot(of: tab)?.mayAskBeforeClosing == true else { continue }
        let url = window.liveURL(of: node)
        window.activate(node: node)
        window.window?.makeKeyAndOrderFront(nil)
        leaveObservation = engine.observe { [weak self, weak window] event in
          switch event {
          case .closeCancelled(tab): self?.pageAnswered(false, answered)
          case .tabClosed(tab, let reason):
            guard let self else { return }
            guard reason == .client else { return endWithoutAnswer() }
            left.append(LeftPage(window: window, node: node))
            if let url, case .tab(_, let stored, _)? = source.node(node), stored != url { addresses[node] = url }
            pageAnswered(true, answered)
          default: break
          }
        }
        engine.closeTab(tab, mode: .honourUnloadHandlers)
        window.markHeldCloses([tab])
        return true
      }
    }
    return false
  }

  /// A turn later, once the window has let go of the page.
  private func pageAnswered(_ leaves: Bool, _ answered: @escaping @MainActor (Bool) -> Void) {
    leaveObservation?.cancel()
    leaveObservation = nil
    Task { answered(leaves) }
  }

  /// The page went another way, as with its window or by an extension: that ends the Undo. A turn later, once the
  /// window has let go of the page, the ones let go before it are shown again.
  private func endWithoutAnswer() {
    leaveObservation?.cancel()
    leaveObservation = nil
    Task { showLeftPagesUnlessAsking() }
  }

  /// The rows let go so far, or those of `tabs`, no longer marked as panes the user closed. Any other waits on.
  private func takeLeftPages(of tabs: [NodeID]? = nil) -> [(window: ShellWindowController, node: NodeID)] {
    let taken = left.filter { tabs?.contains($0.node) ?? true }.compactMap { page in
      page.window.map { (window: $0, node: page.node) }
    }
    left.removeAll { tabs?.contains($0.node) ?? true }
    for page in taken { page.window.splitState.closedPanes.remove(page.node) }
    return taken
  }

  /// `showLeftPages`, but not while an Undo waits for an answer: it goes on or shows them itself.
  private func showLeftPagesUnlessAsking() {
    if leaveObservation == nil { showLeftPages() }
  }

  /// The Undo did not go on: a window without a page shows the last one let go again, and a split on screen all its
  /// panes. Not one that is closing: the page would open in a new engine window, which then has to close too.
  func showLeftPages() {
    let rows = takeLeftPages().filter {
      !$0.window.isClosed && !$0.window.isWindowCloseRequested && source.node($0.node) != nil
    }
    for (window, node) in rows.reversed() {
      if window.currentTab == nil {
        window.activate(node: node)
      } else if let current = window.currentNode, current != node, let split = split(of: node),
                split == self.split(of: current) {
        window.activate(node: current)
      }
    }
  }

  private func split(of node: NodeID) -> NodeID? {
    if case .split(let split)? = source.parent(of: node) { split } else { nil }
  }

  /// Whether `profile` is still there to open: Default, or one the sidebar knows that is not being deleted.
  func exists(_ profile: EngineProfileID) -> Bool {
    profile == .default || source.profileName(profile.rawValue) != nil && !leaving.contains(profile)
  }

  /// Opens `profile`, then runs `body`; `onFailure` when it does not open or is being deleted.
  func open(_ profile: EngineProfileID, onFailure: @escaping @MainActor () -> Void,
            then body: @escaping @MainActor () -> Void) {
    if leaving.contains(profile) { return onFailure() }
    if profile == .default { return body() }
    if engine.isProfileOpen(profile) {
      didOpen(profile)
      return body()
    }
    opening[profile, default: 0] += 1
    Task {
      let isOpen = await engine.openProfile(profile)
      if isOpen { didOpen(profile) }
      if isOpen { body() } else { onFailure() }
      openingDidEnd(of: profile)
    }
  }

  /// The same for a reader without a row or a Space. False when it does not open, is being deleted or is gone: the
  /// engine would make it again, empty.
  func open(_ profile: EngineProfileID) async -> Bool {
    guard exists(profile) else { return false }
    if profile == .default { return true }
    if engine.isProfileOpen(profile) {
      didOpen(profile)
      return true
    }
    opening[profile, default: 0] += 1
    defer { openingDidEnd(of: profile) }
    let isOpen = await engine.openProfile(profile)
    if isOpen { didOpen(profile) }
    return isOpen
  }

  private func openingDidEnd(of profile: EngineProfileID) {
    let others = opening[profile, default: 1] - 1
    opening[profile] = others > 0 ? others : nil
  }

  /// False while a change, or a row of a window, waits for `profile` to open: it would come back empty.
  func beginDeleting(_ profile: EngineProfileID) -> Bool {
    let isAwaited = opening[profile] != nil || windows().contains { $0.openingProfiles.contains(profile) }
    guard !isAwaited, leaving.insert(profile).inserted else { return false }
    dropOldQuestions()
    return true
  }

  func endDeleting(_ profile: EngineProfileID) { leaving.remove(profile) }

  private struct Released {
    let window: ShellWindowController
    let node: NodeID
    let tab: TabID
    let profile: String?
    let url: URL?
    let dialog: JavaScriptDialog?
    let question: PermissionRequest?
    let prompts: [PagePrompt]
  }

  /// The address to open `node` with after its page changed its profile; nil for its own.
  func takeAddress(of node: NodeID) -> URL? { addresses.removeValue(forKey: node) }

  /// `write` gives `tabs` another profile. The page of a row that has one now closes, any other goes back to its
  /// window; a window that showed one shows it again in its new place. Returns what `write` returned. Undo calls it
  /// without a question.
  @discardableResult
  func exchange(_ tabs: [NodeID], write: @MainActor () -> Bool) -> Bool {
    defer { dropOldQuestions() }
    return exchangePages(of: tabs, write: write)
  }

  private func exchangePages(of tabs: [NodeID], write: @MainActor () -> Bool) -> Bool {
    let windows = self.windows().filter { !$0.isPrivateWindow && !$0.isClosed }
    windows.forEach { $0.beginPageChange() }
    defer {
      windows.forEach { $0.endPageChange() }
      showLeftPagesUnlessAsking()                             // of an Undo whose rows are not all in `tabs` any more
    }
    let gone = takeLeftPages(of: tabs)                        // another change can run while an Undo waits
    let shown = windows.compactMap { window in
      let node = gone.last { $0.window === window }?.node ?? window.currentNode.flatMap { tabs.contains($0) ? $0 : nil }
      return node.map { (window: window, node: $0) }
    }
    var released: [Released] = []
    var isHeld = false
    for window in windows {
      for node in tabs where window.engineTab(of: node) != nil {
        let url = window.liveURL(of: node), old = source.profile(of: node)
        switch window.releaseLiveTab(of: node) {
        case .released(let tab, let dialog, let question, let prompts):
          // A page the engine names no window for has the profile its row had.
          let profile = window.engineProfile(ofTab: tab)?.rawValue ?? old
          released.append(Released(window: window, node: node, tab: tab, profile: profile, url: url, dialog: dialog,
                                   question: question, prompts: prompts))
        case .held: isHeld = true                    // its own close waits for an answer: that comes first
        case .notLive: break
        }
      }
    }
    let isDone = !isHeld && write()
    windows.forEach { $0.sidebarController.followProfileOfSpace() }       // the current Space can have another one now
    for page in released {
      page.window.splitState.closedPanes.remove(page.node)      // its page did not close for the user
      if source.profile(of: page.node) == page.profile {
        _ = page.window.adoptHandedOffTab(page.tab, for: page.node, dialog: page.dialog, question: page.question,
                                          prompts: page.prompts)
        continue
      }
      page.window.closeWithoutAsking(page.tab)                  // a page that only listens finishes what it saves
      guard let url = page.url, case .tab(_, let stored, _)? = source.node(page.node), stored != url else { continue }
      addresses[page.node] = url
      // A tab in Today is saved with the address of its page; the usual way reads it from the page.
      if case .today? = source.section(containing: page.node) { source.updateTab(page.node, url: url, title: nil) }
    }
    for (window, node) in shown where source.node(node) != nil {
      // A window the row was dragged into shows it already; this one keeps its placeholder (Tab Handoff).
      if windows.contains(where: { $0 !== window && $0.engineTab(of: node) != nil }) { continue }
      window.activate(node: node)
    }
    return isDone
  }

  // MARK: A Space with another profile

  enum SpaceChange: Equatable {
    case done
    /// The user said no, or the sidebar changed meanwhile.
    case unchanged
    /// The profile did not open: a text for the user.
    case failed(String)
  }

  /// Gives `space` another profile (#611). Asks when it has a tab, and when it is its profile's last Space and a page
  /// of that profile's Favorites is open; an empty Space changes at once. `done` is called once.
  func changeProfile(of space: SpaceID, to profile: String, on window: NSWindow?,
                     done: @escaping @MainActor (SpaceChange) -> Void) {
    guard let info = source.space(space), info.profile != profile else { return done(.unchanged) }
    let old = info.profile, name = source.shownProfileName(profile)
    let failure = "The \(name) profile didn't open, so \(info.title) keeps its profile."
    let question = self.question(for: space, to: profile)
    // Why the change does not fit the sidebar any more; nil while it does.
    let obstacle: @MainActor () -> SpaceChange? = { [weak self] in
      guard let self, source.space(space)?.profile == old else { return .unchanged }
      if leaving.contains(EngineProfileID(profile)) { return .failed(failure) }         // an empty Space does not ask
      if self.question(for: space, to: profile) == question { return nil }
      return .failed("The sidebar changed meanwhile, so \(info.title) keeps its profile.")
    }
    let change: @MainActor () -> Void = { [weak self] in
      guard let self else { return done(.unchanged) }
      if let obstacle = obstacle() { return done(obstacle) }
      if isWaitingToClose(self.tabs(of: space)) {
        return done(.failed("A page is waiting for your answer, so \(info.title) keeps its profile."))
      }
      guard exchange(self.tabs(of: space), write: { self.source.setProfile(space, to: profile) }) else {
        return done(.unchanged)
      }
      if !hasSpace(old) { closeFavorites(of: old) }
      done(.done)
    }
    guard let question else { return change() }
    let isAnswer = wait(on: window, isCurrent: { obstacle() == nil }, onDrop: { done(obstacle() ?? .unchanged) })
    askForSpace(question, window) { [weak self] confirmed in
      guard isAnswer() else { return }
      guard confirmed, let self else { return done(.unchanged) }
      open(EngineProfileID(profile), onFailure: { done(.failed(failure)) }, then: change)
    }
  }

  /// What there is to ask before `space` gets `profile`; nil for nothing.
  func question(for space: SpaceID, to profile: String) -> SpaceProfileQuestion? {
    guard let info = source.space(space) else { return nil }
    let tabs = self.tabs(of: space)
    let closes = !hasSpace(info.profile, besides: space) && !openFavorites(of: info.profile).isEmpty
    guard !tabs.isEmpty || closes else { return nil }
    return SpaceProfileQuestion(space: info.title, profile: source.shownProfileName(profile), tabs: tabs.count,
                                hasOpenPage: hasOpenPage(tabs),
                                closesFavoritesOf: closes ? source.shownProfileName(info.profile) : nil)
  }

  private func tabs(of space: SpaceID) -> [NodeID] {
    SidebarShare.tabs(in: source.children(of: .pinned(space)) + source.children(of: .today(space)), of: source)
  }

  private func hasSpace(_ profile: String, besides space: SpaceID? = nil) -> Bool {
    source.spaceOrder.contains { $0 != space && source.space($0)?.profile == profile }
  }

  // MARK: Favorites no Space shows

  /// The profile that no Space has once `space` is gone, while others stay; nil when another Space has it, and for the
  /// only Space.
  func profileLosingItsLastSpace(_ space: SpaceID) -> String? {
    guard let profile = source.space(space)?.profile else { return nil }
    let others = source.spaceOrder.filter { $0 != space }
    return others.isEmpty || others.contains { source.space($0)?.profile == profile } ? nil : profile
  }

  /// The profiles for the menu of `space`; none while there is nothing to choose, or the engine has only Default.
  func choices(for space: SpaceID) -> [SpaceMenuProfile] {
    guard engine.offersProfiles, source.hasSeveralProfiles, let current = source.space(space)?.profile else { return [] }
    return source.profileIDs.map {
      SpaceMenuProfile(id: $0, name: source.shownProfileName($0), isCurrent: $0 == current)
    }
  }

  /// A choice in that menu: `changeProfile`, with a failure told on `window`.
  func chooseProfile(_ profile: String, for space: SpaceID, on window: NSWindow?) {
    guard engine.offersProfiles else { return }
    changeProfile(of: space, to: profile, on: window) { [weak self] change in
      if case .failed(let text) = change { self?.tell(text, window) }
    }
  }

  /// The open pages of `profile`'s Favorites, in every window.
  func openFavorites(of profile: String) -> [TabID] {
    let tabs = SidebarShare.tabs(in: source.children(of: .favorites(profile: profile)), of: source)
    return windows().flatMap { window in tabs.compactMap { window.engineTab(of: $0) } }
  }

  /// Without a Space nothing shows them, so they would go on playing unseen. The Favorites stay.
  func closeFavorites(of profile: String) {
    for tab in openFavorites(of: profile) { engine.closeTab(tab, mode: .skipUnloadHandlers) }
  }
}

extension SidebarSource {
  /// The Space `location` is in; nil for Favorites.
  func space(at location: SidebarLocation) -> SpaceID? {
    switch location {
    case .pinned(let space), .today(let space): space
    case .folder(let node), .split(let node): spaceID(containing: node)
    case .favorites: nil
    }
  }

  /// The profile of the rows at `location` (#101); nil when the place is gone.
  func profile(at location: SidebarLocation) -> String? {
    switch location {
    case .favorites(let profile): profile
    case .pinned(let id), .today(let id): space(id)?.profile
    case .folder(let node), .split(let node): profile(of: node)
    }
  }
}
