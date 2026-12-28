import EngineAPI
import Foundation

/// What the windows keep for each open profile (#610): the profiles open at launch, each has its install messages, and
/// a deleted one leaves nothing behind.
extension ShellWindowSet {
  /// Opens the profile of every Space in the background, so that its extensions run and its first page is quick. The
  /// launch goes on meanwhile. One that does not open is named in a toast, unless a window says it already.
  public func openProfilesOfSpaces() {
    guard engine.offersProfiles else { return }
    let profiles = Set(sidebar.spaceOrder.compactMap { sidebar.space($0)?.profile }).map { EngineProfileID($0) }
    for profile in profiles {
      Task { [weak self] in
        guard let self, await !profileMover.open(profile), profileMover.exists(profile),
              !controllers.contains(where: { $0.saysThatProfileFailed(profile) }) else { return }
        tellThatProfileFailed(profile)
      }
    }
  }

  /// In the window used last, never a private one; nowhere without one.
  func tellThatProfileFailed(_ profile: EngineProfileID) {
    primaryRegular?.toasts.show(failureToast(of: profile))
  }

  /// The engine asked for a window of a profile that is not open. Several at once are told once: not again, and
  /// false, while a window still says it.
  @discardableResult
  func tellThatWindowWasRefused(_ profile: EngineProfileID) -> Bool {
    let text = failureToast(of: profile).text
    guard !controllers.contains(where: { $0.toasts.current?.text == text }) else { return false }
    tellThatProfileFailed(profile)
    return true
  }

  private func failureToast(of profile: EngineProfileID) -> Toast {
    Toast(text: "The \(sidebar.toastProfileName(profile.rawValue)) profile didn't open", kind: .error)
  }

  // MARK: Following a profile

  /// The profiles that were opened so far and are not deleted.
  public var openedProfiles: [EngineProfileID] { Array(extensionInstallToasts.keys) }

  func profileOpened(_ profile: EngineProfileID) {
    followExtensions(of: profile)
    for controller in controllers { controller.followShownExtensions() }
    onProfileOpened?(profile)
  }

  /// The engine can open a window of a profile nobody asked for here.
  func followExtensions(ofWindow window: EngineWindowID) {
    let profile = engine.profile(of: window)
    guard engine.offersProfiles, profile != .default, extensionInstallToasts[profile] == nil else { return }
    profileOpened(profile)
  }

  /// The install messages of `profile` (#594), from now on.
  func followExtensions(of profile: EngineProfileID) {
    guard extensionInstallToasts[profile] == nil, let extensions = engine.extensions(of: profile) else { return }
    extensionInstallToasts[profile] = ExtensionInstallToasts(following: extensions) { [weak self] in
      self?.installToastPlace(for: profile)
    }
  }

  /// The window used last that shows `profile`. With none, the window used last, and the message names the profile.
  private func installToastPlace(for profile: EngineProfileID) -> ExtensionInstallToasts.Place? {
    guard engine.offersProfiles else { return primary.map { .init(presenter: $0.toasts) } }
    if let window = mostRecent(of: controllers.filter { $0.profileOfExtensions == profile }) {
      return .init(presenter: window.toasts)
    }
    return primary.map { .init(presenter: $0.toasts, profile: sidebar.shownProfileName(profile.rawValue)) }
  }

  // MARK: Pages from Settings

  /// The links of Settings (#600) and About (#71) into a browser window: a new tab of the most recent regular window
  /// (never a blank or incognito one), or of a new window (no blank first tab) when none is open.
  /// `profile`: in a Space of it (#610); false, and nothing opens, when there is none.
  @discardableResult
  public func openInBrowserTab(_ url: URL, of profile: EngineProfileID? = nil) -> Bool {
    if let profile, engine.offersProfiles,
       !sidebar.spaceOrder.contains(where: { sidebar.space($0)?.profile == profile.rawValue }) { return false }
    let window = primaryRegular ?? openWindow(opensFirstTab: false)
    window.showWindow(nil)
    if let profile {
      window.openFromHistory(url, title: "", of: profile, inBackground: false)
    } else {
      window.openInNewTab(url)
    }
    return true
  }

  /// Brings a Space of `profile` to the front, in the window that shows one or the window used last, and gives the
  /// engine window there, made now for a Space without a page: the engine opens an extension's page only in a window of
  /// the profile. Nil, and nothing happens, when no Space has the profile; nil too while it is not open.
  @discardableResult
  public func showSpace(of profile: EngineProfileID) -> EngineWindowID? {
    guard sidebar.spaceOrder.contains(where: { sidebar.space($0)?.profile == profile.rawValue }) else { return nil }
    let showing = controllers.filter { !$0.isPrivateWindow && $0.profileOfExtensions == profile }
    let window = mostRecent(of: showing) ?? primaryRegular ?? openWindow(opensFirstTab: false)
    window.showWindow(nil)
    if let space = window.sidebarController.space(for: profile.rawValue), space != window.currentSpace {
      window.sidebarController.showSpace(space)
    }
    guard window.frontProfile == profile else { return nil }
    return window.ensureEngineWindow(in: window.frontSlot)
  }

  // MARK: Deleting

  /// The engine deleted `profile`: its closed Little Arkt windows cannot come back, and nothing listens to it.
  public func profileDeleted(_ profile: String) {
    let id = EngineProfileID(profile)
    closedLittleArkts.removeAll { $0.profile == id }
    extensionInstallToasts[id] = nil
    onProfileDeleted?(id)
  }
}

extension ShellWindowController {
  /// The card stands for a row of `profile` and says that it did not open, or will when the answer comes.
  func saysThatProfileFailed(_ profile: EngineProfileID) -> Bool {
    profileWait.map { engineProfile(of: $0.node) == profile } ?? false
  }
}
