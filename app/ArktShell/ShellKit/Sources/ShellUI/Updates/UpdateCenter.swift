import AppKit

/// What finds, downloads and installs a new version (#126). The app's is Sparkle, in the Distribution build only; tests
/// have a fake. It never shows a window.
@MainActor
public protocol UpdateDriver: AnyObject {
  /// Once a day by itself. Off: only `check()`. The driver stores it.
  var checksAutomatically: Bool { get set }
  /// `check()` would do nothing now: a check runs, or the driver looks whether an installer waits, which it reports to
  /// nobody. `driverIsFree()` follows.
  var isBusy: Bool { get }
  func start(reportingTo delegate: any UpdateDriverDelegate)
  /// Checks now and downloads what it finds. Does nothing while a check runs; that one reports.
  func check()
  /// While an update waits, no check can run. This only reads the feed, downloads nothing, and reports a security
  /// update with `foundSecurityUpdate`; anything else, a failure too, is silent.
  func lookForSecurityUpdate()
  /// Tells the installer to go on, and to open Arkt again once it has ended.
  func installAndReopen()
}

@MainActor
public protocol UpdateDriverDelegate: AnyObject {
  func driverIsFree()
  func checkBegan()
  /// Before anything is downloaded; false: leave it.
  func shouldDownload(_ offer: UpdateOffer) -> Bool
  /// `canRestart`: false when the installer would open a window of its own.
  func updateIsReady(_ offer: UpdateOffer, canRestart: Bool)
  /// The installer will not go on without the user.
  func updateNeedsUser(_ offer: UpdateOffer)
  func foundNothingNewer()
  /// There is a newer version, but not for this macOS. nil: the driver does not know which.
  func foundOnlyForNewerMacOS(_ offer: UpdateOffer?)
  func foundSecurityUpdate(_ offer: UpdateOffer)
  /// The driver is done, with an update that waited too: that one does not install any more.
  func checkEnded(_ failure: UpdateFailure?)
}

/// The rules of the updates: what Settings says, what the banner offers, and the order of a restart. One per app, and
/// none in a build without an updater.
@MainActor
public final class UpdateCenter {
  /// Where a user without the right to replace Arkt gets it. Built in: an address from the feed is never opened.
  public static let downloadPage = URL(string: "https://github.com/krystianslowik/arkt/releases")!
  static let lastCheckedKey = "updatesLastChecked"
  static let currentVersionKey = "updatesCurrentVersion"
  /// The build of a security update that came out after the one that waited. With automatic checks on, Arkt checks at
  /// each start until it runs that build or a later one: a feed that does not name it can be an old one.
  static let securityBuildKey = "updatesKnownSecurityBuild"
  /// How long a click may wait for its check to begin. Sparkle's look for an installer takes 7 s at most, and two can
  /// come first.
  static let beginLimit = Duration.seconds(20)
  /// "Up to date" says so only while the answer is this fresh.
  static let freshness: TimeInterval = 2 * 24 * 60 * 60

  /// This copy's version.
  public let version: String
  private let build: String
  public private(set) var status: UpdateStatus = .idle {
    didSet {
      guard status != oldValue else { return }
      onChange?()
      onRowChange?()
    }
  }
  /// The banner's.
  public var onChange: (@MainActor () -> Void)?
  /// Settings shows the row again.
  var onRowChange: (@MainActor () -> Void)?
  /// Quits Arkt after everything was asked (`AppComposition.quitToRestart`).
  public var quit: @MainActor (@escaping @MainActor (QuitRunner.Outcome) -> Void) -> Void = { $0(.dropped) }

  private let driver: any UpdateDriver
  private let site: UpdateSiteRules
  private let defaults: UserDefaults
  private let dates: @MainActor () -> UpdateDates
  private let announce: AXAnnouncement.Poster
  private let handover: QuitHandover
  private let sleep: @MainActor (Duration) async throws -> Void
  /// The next look for a security update: once a day while an update waits, and hourly while one is known and the feed
  /// cannot be reached.
  private var securityLook: Task<Void, Never>?
  /// The user's click, until its check begins.
  private var click: Task<Void, Never>?
  /// The user asked for the check that runs: they hear how it ends.
  private var isAwaited = false
  /// What was true before the check that runs.
  private var earlier: UpdateStatus = .idle

  private enum Restart { case off, asked, quitting }
  private var restart: Restart = .off
  private var powerOffObserver: (any NSObjectProtocol)?
  private let powerOffCenter: NotificationCenter

  /// Measured off the main actor and before the question, so nothing waits for the disk. What is not known yet does not
  /// stop a download: a full disk then ends it.
  private var appBytes: Int64 = 0
  private(set) var freeBytes: [Int64] = []
  private var measurement: Task<Void, Never>?

  public convenience init(driver: any UpdateDriver, site: UpdateSite, version: String, build: String, defaults: UserDefaults) {
    self.init(driver: driver, site: UpdateSiteRules(site), version: version, build: build, defaults: defaults,
              dates: { UpdateDates() }, announce: AXAnnouncement.post, handover: .app,
              powerOff: NSWorkspace.shared.notificationCenter, sleep: { try await Task.sleep(for: $0) })
  }

  init(driver: any UpdateDriver, site: UpdateSiteRules, version: String, build: String, defaults: UserDefaults,
       dates: @escaping @MainActor () -> UpdateDates, announce: @escaping AXAnnouncement.Poster,
       handover: QuitHandover, powerOff: NotificationCenter,
       sleep: @escaping @MainActor (Duration) async throws -> Void) {
    self.driver = driver
    self.site = site
    self.version = version
    self.build = build
    self.defaults = defaults
    self.dates = dates
    self.announce = announce
    self.handover = handover
    self.sleep = sleep
    powerOffCenter = powerOff
    // The Mac logs out while a page holds the restart back: the update still installs, but nothing opens Arkt again.
    powerOffObserver = powerOff.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil,
                                            queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.restart = .off }
    }
  }

  isolated deinit {
    if let powerOffObserver { powerOffCenter.removeObserver(powerOffObserver) }
  }

  /// From here on the driver checks. A copy that cannot be replaced where it is asks nobody.
  public func start() {
    guard !site.isMisplaced else { return status = .misplaced }
    Task { [weak self, site] in
      let bytes = await site.appBytes()
      self?.appBytes = bytes
    }
    driver.start(reportingTo: self)
    if let known = knownSecurityBuild {
      if Self.isBuild(build, before: known) {
        if checksAutomatically { driver.check() }
      } else {
        defaults.removeObject(forKey: Self.securityBuildKey)
      }
    }
  }

  private var knownSecurityBuild: String? { defaults.string(forKey: Self.securityBuildKey) }

  private static func isBuild(_ build: String, before other: String) -> Bool {
    build.compare(other, options: .numeric) == .orderedAscending
  }

  // MARK: Settings

  public var checksAutomatically: Bool {
    get { driver.checksAutomatically }
    set { driver.checksAutomatically = newValue }
  }

  var row: UpdateRow {
    let dates = dates()
    let last = defaults.object(forKey: Self.lastCheckedKey) as? Date
    let age = last.map { dates.now.timeIntervalSince($0) } ?? .infinity
    let isCurrent = defaults.string(forKey: Self.currentVersionKey) == version && (0..<Self.freshness).contains(age)
    return UpdateRow(status, version: version, lastChecked: last, isCurrent: isCurrent, dates: dates)
  }

  /// Check for Updates, in the menu and in Settings.
  public func check() {
    switch status {
    case .ready, .readyBeforeSecurityUpdate, .readyAtQuit, .misplaced: announce(row.spokenText, .medium)      // nothing to ask: the row has the answer
    default:
      isAwaited = true
      guard !status.isBusy else { return }           // that check answers
      showChecking()
      click = Task { [weak self, sleep] in
        guard (try? await sleep(Self.beginLimit)) != nil, !Task.isCancelled, let self else { return }
        click = nil
        checkEnded(.checkFailed)
      }
      if !driver.isBusy { driver.check() }
    }
  }

  // MARK: Restart

  /// The user confirmed it. Arkt quits first, and only a quit that nothing can stop any more tells the installer: told
  /// earlier, it would open Arkt again after a later, ordinary quit when a page held this one back.
  private func beginRestart() {
    guard status.canRestart, restart == .off else { return }
    restart = .asked
    quit { [weak self] outcome in
      guard let self else { return }
      // After `.terminated` the quit has begun or will not come.
      if outcome == .dropped || (outcome == .terminated && restart == .asked) { restart = .off }
    }
  }

  /// Arkt began to quit; a page can still stop it.
  public func quitBegan() {
    if restart == .asked { restart = .quitting }
  }

  public func quitCancelled() { restart = .off }

  /// Nothing can stop the quit now. Ends once the installer has the message, or after `QuitHandover.limit`.
  public func finishQuit() async {
    guard restart == .quitting, status.canRestart else { return }
    restart = .off
    await handover.run { driver.installAndReopen() }
  }
}

extension UpdateCenter: SidebarNoticeSource {
  public var notices: [SidebarNotice] {
    switch status {
    case .ready(let version, isCritical: false): [.update(version: version)]
    case .ready(let version, isCritical: true), .readyBeforeSecurityUpdate(let version):
      [.securityUpdate(version: version)]
    default: []
    }
  }

  public func perform(_ notice: SidebarNotice) { beginRestart() }
}

extension UpdateCenter: UpdateDriverDelegate {
  public func driverIsFree() {
    if click != nil { driver.check() }
  }

  public func checkBegan() {
    click?.cancel()
    click = nil
    showChecking()
  }

  private func showChecking() {
    guard !status.isReady, !status.isBusy else { return }
    earlier = status
    status = .checking
    measurement?.cancel()
    freeBytes = []                                   // the user may have made room since
    measurement = Task { [weak self, site] in
      let bytes = await site.freeBytes()
      if !Task.isCancelled { self?.freeBytes = bytes }
    }
  }

  public func shouldDownload(_ offer: UpdateOffer) -> Bool {
    guard offer.isTrusted else {
      failed(.unverified)
      return false
    }
    remember(current: nil)
    let isLocked = !site.isReplaceable()
    guard !offer.needsUser, !isLocked else {
      status = .byHand(version: offer.version, isLocked: isLocked)
      return false
    }
    let missing = UpdateSite.missingSpace(archiveBytes: offer.archiveBytes, appBytes: appBytes, free: freeBytes)
    guard missing == 0 else {
      status = .needsSpace(version: offer.version, missing: missing)
      return false
    }
    status = .downloading(version: offer.version)
    return true
  }

  public func updateIsReady(_ offer: UpdateOffer, canRestart: Bool) {
    // The one that waited already comes from another process, and any program can pose as that.
    guard offer.isTrusted else { return failed(.unverified) }
    if canRestart {
      status = .ready(version: offer.version, isCritical: offer.isCritical)
    } else {
      status = .readyAtQuit(version: offer.version, isCritical: offer.isCritical)
    }
    answer()
    securityLook?.cancel()
    guard !offer.isCritical else { return }
    securityLook = Task { [weak self, sleep] in
      while (try? await sleep(.seconds(24 * 60 * 60))) != nil, !Task.isCancelled, let self {
        if checksAutomatically { driver.lookForSecurityUpdate() }
      }
    }
  }

  public func foundSecurityUpdate(_ offer: UpdateOffer) {
    guard offer.isTrusted else { return }
    switch status {
    case .ready(let version, isCritical: false) where version != offer.version:
      status = .readyBeforeSecurityUpdate(version: version)
    case .readyAtQuit(let version, isCritical: false) where version != offer.version: break
    default: return
    }
    securityLook?.cancel()
    if knownSecurityBuild.map({ Self.isBuild($0, before: offer.build) }) ?? true {
      defaults.set(offer.build, forKey: Self.securityBuildKey)
    }
  }

  public func updateNeedsUser(_ offer: UpdateOffer) {
    guard offer.isTrusted else { return failed(.unverified) }
    status = .byHand(version: offer.version, isLocked: !offer.needsUser)
  }

  public func foundNothingNewer() {
    guard status.isBusy else { return }
    remember(current: knownSecurityBuild == nil ? version : nil)
    status = .idle
  }

  public func foundOnlyForNewerMacOS(_ offer: UpdateOffer?) {
    guard status.isBusy else { return }
    guard offer?.isTrusted != false else { return failed(.unverified) }
    remember(current: nil)
    status = .needsNewerMacOS(version: offer?.version)
  }

  public func checkEnded(_ failure: UpdateFailure?) {
    guard click == nil else { return }               // an earlier check's end; the click's has not begun
    if status == .checking, knownSecurityBuild != nil { checkAgainInAnHour() }
    if status.isReady {
      securityLook?.cancel()
      restart = .off
      status = .idle
    } else if status.isBusy {
      failed(failure ?? .checkFailed)
    }
    // Else refused before the download, handed to the user or up to date: that is the answer, whatever ends the check.
    answer()
  }

  private func checkAgainInAnHour() {
    securityLook?.cancel()
    securityLook = Task { [weak self, sleep] in
      guard (try? await sleep(.seconds(60 * 60))) != nil, !Task.isCancelled, let self,
            knownSecurityBuild != nil, checksAutomatically, !status.isReady else { return }
      driver.check()
    }
  }

  /// Only the user's own check says what went wrong. After any other the next one tries again.
  private func failed(_ failure: UpdateFailure) {
    if failure == .needsAdministrator, case .downloading(let version) = status {
      return status = .byHand(version: version, isLocked: true)
    }
    status = isAwaited ? .failed(failure) : earlier.outlivesAFailedCheck ? earlier : .idle
  }

  private func remember(current: String?) {
    defaults.set(dates().now, forKey: Self.lastCheckedKey)
    defaults.set(current, forKey: Self.currentVersionKey)
  }

  private func answer() {
    guard isAwaited else { return }
    isAwaited = false
    announce(row.spokenText, .medium)
  }
}

/// `UpdateSite`'s answers, so tests need no disk.
@MainActor
struct UpdateSiteRules {
  var isMisplaced = false
  var isReplaceable: @MainActor () -> Bool = { true }
  var appBytes: @MainActor () async -> Int64 = { 0 }
  var freeBytes: @MainActor () async -> [Int64] = { [] }
}

extension UpdateSiteRules {
  init(_ site: UpdateSite) {
    self.init(isMisplaced: site.isMisplaced, isReplaceable: { site.isReplaceable },
              appBytes: { await site.appBytes() }, freeBytes: { await site.freeBytes() })
  }
}
