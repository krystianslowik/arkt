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
  private var sheet: DialogSheet?
  /// Where moved pages were, until their rows are shown: a pinned row's own address may be another.
  private var addresses: [NodeID: URL] = [:]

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
    let sheet = DialogSheet(content: content)
    sheet.onAnswer = { [weak self] response in
      self?.sheet = nil
      answer(response == .primary)
    }
    self.sheet = sheet
    sheet.begin(on: window)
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
    let space = source.space(at: location).flatMap { source.space($0)?.title }
    let question = ProfileMoveQuestion(
      tabs: tabs.count, destination: space ?? ProfileMoveQuestion.favorites, profile: name,
      hasOpenPage: tabs.contains { tab in windows().contains { $0.engineTab(of: tab) != nil } })
    ask(question, window) { [weak self] confirmed in
      guard confirmed else { return }
      self?.open(EngineProfileID(profile), onFailure: { onError(Self.failure(of: name)) }) { [weak self] in
        // Another window or an automatic pass can have changed the sidebar meanwhile.
        guard let self else { return }
        guard source.profile(at: location) == profile, tabsChangingProfile(nodes, to: location) == tabs else {
          return onError(Self.changedMeanwhile)
        }
        if isWaitingToClose(tabs) { return onError(Self.waitsToClose) }
        exchange(tabs, write: write)                      // `write` says why it failed
      }
    }
    return true
  }

  /// The same for the page of a Little Arkt window, which has no row yet. `go` moves it, and answers false when the
  /// place changed meanwhile. Failures show on `window`.
  func movePage(to space: String, profile: String, on window: NSWindow?, go: @escaping @MainActor () -> Bool) {
    let name = source.shownProfileName(profile)
    ask(ProfileMoveQuestion(tabs: 1, destination: space, profile: name, hasOpenPage: true), window) { [weak self] in
      guard $0, let self else { return }
      open(EngineProfileID(profile), onFailure: { [weak self] in self?.tell(Self.failure(of: name), window) },
           then: { [weak self] in if !go() { self?.tell(Self.changedMeanwhile, window) } })
    }
  }

  static func failure(of profile: String) -> String { "The \(profile) profile didn't open, so nothing moved." }
  static let changedMeanwhile = "The sidebar changed meanwhile, so nothing moved."
  static let waitsToClose = "A page is waiting for your answer, so nothing moved."

  /// A close of one of `tabs` waits for the user's answer: that comes first.
  private func isWaitingToClose(_ tabs: [NodeID]) -> Bool {
    windows().contains { window in
      !window.isPrivateWindow && tabs.contains { node in
        window.engineTab(of: node).map { engine.snapshot(of: $0)?.isClosing ?? true } ?? false
      }
    }
  }

  func open(_ profile: EngineProfileID, onFailure: @escaping @MainActor () -> Void,
                    then body: @escaping @MainActor () -> Void) {
    if profile == .default || engine.isProfileOpen(profile) { return body() }
    Task { [engine] in
      if await engine.openProfile(profile) { body() } else { onFailure() }
    }
  }

  private struct Released {
    let window: ShellWindowController
    let node: NodeID
    let tab: TabID
    let url: URL?
    let dialog: JavaScriptDialog?
    let question: PermissionRequest?
  }

  /// The address to open `node` with after its page changed its profile; nil for its own.
  func takeAddress(of node: NodeID) -> URL? { addresses.removeValue(forKey: node) }

  /// `write` gives `tabs` another profile. The page of a row that has one now closes, any other goes back to its
  /// window; a window that showed one shows it again in its new place. Returns what `write` returned. Undo calls it
  /// without a question.
  @discardableResult
  func exchange(_ tabs: [NodeID], write: @MainActor () -> Bool) -> Bool {
    let windows = self.windows().filter { !$0.isPrivateWindow && !$0.isClosed }
    windows.forEach { $0.beginPageChange() }
    defer { windows.forEach { $0.endPageChange() } }
    let shown = windows.compactMap { window in
      window.currentNode.flatMap { tabs.contains($0) ? (window: window, node: $0) : nil }
    }
    var released: [Released] = []
    var isHeld = false
    for window in windows {
      for node in tabs where window.engineTab(of: node) != nil {
        let url = window.liveURL(of: node)
        switch window.releaseLiveTab(of: node) {
        case .released(let tab, let dialog, let question):
          released.append(Released(window: window, node: node, tab: tab, url: url, dialog: dialog,
                                   question: question))
        case .held: isHeld = true                    // its own close waits for an answer: that comes first
        case .notLive: break
        }
      }
    }
    let isDone = !isHeld && write()
    windows.forEach { $0.sidebarController.followProfileOfSpace() }       // the current Space can have another one now
    for page in released {
      page.window.splitState.closedPanes.remove(page.node)      // its page did not close for the user
      if source.profile(of: page.node) == page.window.engineProfile(ofTab: page.tab).rawValue {
        _ = page.window.adoptHandedOffTab(page.tab, for: page.node, dialog: page.dialog, question: page.question)
        continue
      }
      engine.closeTab(page.tab, mode: .skipUnloadHandlers)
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
    let old = info.profile, tabs = self.tabs(of: space), name = source.shownProfileName(profile)
    let change: @MainActor () -> Void = { [weak self] in
      guard let self, source.space(space)?.profile == old else { return done(.unchanged) }
      if isWaitingToClose(self.tabs(of: space)) {
        return done(.failed("A page is waiting for your answer, so \(info.title) keeps its profile."))
      }
      guard exchange(self.tabs(of: space), write: { self.source.setProfile(space, to: profile) }) else {
        return done(.unchanged)
      }
      if !hasSpace(old) { closeFavorites(of: old) }
      done(.done)
    }
    let closes = !hasSpace(old, besides: space) && !openFavorites(of: old).isEmpty
    guard !tabs.isEmpty || closes else { return change() }
    let question = SpaceProfileQuestion(
      space: info.title, profile: name, tabs: tabs.count,
      hasOpenPage: tabs.contains { tab in windows().contains { $0.engineTab(of: tab) != nil } },
      closesFavoritesOf: closes ? source.shownProfileName(old) : nil)
    askForSpace(question, window) { [weak self] confirmed in
      guard confirmed, let self else { return done(.unchanged) }
      open(EngineProfileID(profile), onFailure: {
        done(.failed("The \(name) profile didn't open, so \(info.title) keeps its profile."))
      }, then: change)
    }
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
