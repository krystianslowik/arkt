#if ARKT_CHROMIUM_ENGINE && !ARKT_TEST_SWITCHES
import Foundation
import OSLog
import ShellUI
import Sparkle

/// Sparkle as Arkt's updater (#126). It decides nothing: it passes on what Sparkle reports, and the rules are in
/// `UpdateCenter`, where tests reach them.
///
/// Every check takes Sparkle's silent path (`checkForUpdatesInBackground` with automatic downloads on): all others end
/// in a progress window that Sparkle's helper opens by itself.
@MainActor
final class SparkleUpdateDriver: NSObject, UpdateDriver {
  private static let log = Logger(subsystem: "dev.arkt.shell", category: "updates")

  private static let day: TimeInterval = 24 * 60 * 60

  private let userDriver = WindowlessUserDriver()
  private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: userDriver,
                                        delegate: self)
  private weak var delegate: (any UpdateDriverDelegate)?
  /// Lets the waiting installer go on. Called at most once.
  private var install: (() -> Void)?
  private var hasStarted = false
  private var session: NSKeyValueObservation?
  private lazy var feedReader = FeedReader { [weak self] in self?.delegate?.foundSecurityUpdate(UpdateOffer($0)) }

  var checksAutomatically: Bool {
    get { updater.automaticallyChecksForUpdates }
    set { updater.automaticallyChecksForUpdates = newValue }
  }

  func start(reportingTo delegate: any UpdateDriverDelegate) {
    self.delegate = delegate
    // Nothing about this Mac or its user goes out: no cookies, no version, and the same language for everyone.
    HTTPCookieStorage.shared.cookieAcceptPolicy = .never
    updater.keepPrivate()
    // A user default can override both. Without the first Sparkle asks its user driver, and nothing would install.
    if !updater.automaticallyDownloadsUpdates { updater.automaticallyDownloadsUpdates = true }
    if updater.updateCheckInterval != Self.day { updater.updateCheckInterval = Self.day }
    userDriver.onUpdateFound = { [weak self] item, stage, reply in self?.found(item, at: stage, reply) }
    do {
      try updater.start()
      hasStarted = true
      // A turn later: Sparkle may start its next session right after it ends one.
      session = updater.observe(\.sessionInProgress) { [weak self] _, _ in
        Task { @MainActor in
          if let self, !self.isBusy { self.delegate?.driverIsFree() }
        }
      }
    } catch {
      Self.log.error("updater did not start: \((error as NSError).code, privacy: .public)")
    }
  }

  var isBusy: Bool { hasStarted && updater.sessionInProgress }

  func check() {
    guard hasStarted else {
      delegate?.checkBegan()
      delegate?.checkEnded(.checkFailed)
      return
    }
    if !isBusy { updater.checkForUpdatesInBackground() }
  }

  func lookForSecurityUpdate() { feedReader?.read() }

  func installAndReopen() {
    install?()
    install = nil
  }

  /// Sparkle wants the user: an installer from an earlier run waits already, or it needs a password. Without a reply the
  /// waiting one still installs when Arkt ends. The reply would open Sparkle's progress window, so nobody can give it.
  private func found(_ item: SUAppcastItem, at stage: SPUUserUpdateStage,
                     _ reply: @escaping (SPUUserUpdateChoice) -> Void) {
    if stage == .installing {
      let offer = UpdateOffer(item)
      delegate?.updateIsReady(offer, canRestart: false)
      if !offer.isTrusted { reply(.dismiss) }      // else no check could run any more
    } else {
      delegate?.updateNeedsUser(UpdateOffer(item))
      reply(.dismiss)
    }
  }
}

extension SparkleUpdateDriver: SPUUpdaterDelegate {
  /// The update was refused before its download; `UpdateCenter` knows why.
  private struct Refused: Error {}

  func feedURLString(for updater: SPUUpdater) -> String? { Bundle.main.builtInFeed }

  func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws { delegate?.checkBegan() }

  func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
    guard delegate?.shouldDownload(UpdateOffer(item)) == true else { throw Refused() }
  }

  func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
               immediateInstallationBlock: @escaping () -> Void) -> Bool {
    install = immediateInstallationBlock
    delegate?.updateIsReady(UpdateOffer(item), canRestart: true)
    return true                                      // false would end the session, and the block with it
  }

  func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
    let info = (error as NSError).userInfo
    let reason = (info[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value
    guard reason == SPUNoUpdateFoundReason.systemIsTooOld.rawValue else { return delegate?.foundNothingNewer() ?? () }
    delegate?.foundOnlyForNewerMacOS((info[SPULatestAppcastItemFoundKey] as? SUAppcastItem).map { UpdateOffer($0) })
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
    install = nil
    let error = error as NSError?
    if let error { Self.log.info("check ended: \(error.domain, privacy: .public) \(error.code, privacy: .public)") }
    delegate?.checkEnded(error.map { UpdateFailure($0) })
  }

  func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
  func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }
}

/// A second updater that only reads the feed: the first one is busy until its waiting update installs. Sparkle keeps one
/// session per host bundle, so this one has its own, a bundle with nothing but the keys (project.yml).
@MainActor
private final class FeedReader: NSObject, SPUUpdaterDelegate {
  private let found: (SUAppcastItem) -> Void
  private var updater: SPUUpdater?

  init?(found: @escaping (SUAppcastItem) -> Void) {
    guard let url = Bundle.main.url(forResource: "UpdateFeed", withExtension: "bundle"),
          let host = Bundle(url: url) else { return nil }
    self.found = found
    super.init()
    let updater = SPUUpdater(hostBundle: host, applicationBundle: .main, userDriver: WindowlessUserDriver(),
                             delegate: self)
    updater.keepPrivate()
    guard (try? updater.start()) != nil else { return nil }
    self.updater = updater
  }

  func read() {
    if updater?.sessionInProgress == false { updater?.checkForUpdateInformation() }
  }

  func feedURLString(for updater: SPUUpdater) -> String? { updater.hostBundle.builtInFeed }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    if item.isCriticalUpdate { found(item) }
  }

  func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
}

extension Bundle {
  /// Sparkle alone would let a user default replace it, and another feed can hide a security update.
  fileprivate var builtInFeed: String? { object(forInfoDictionaryKey: "SUFeedURL") as? String }
}

extension SPUUpdater {
  /// Every copy of Arkt sends the same request.
  fileprivate func keepPrivate() {
    userAgentString = "Arkt"
    httpHeaders = ["Accept-Language": "en"]
    sendsSystemProfile = false
  }
}

extension UpdateOffer {
  fileprivate init(_ item: SUAppcastItem) {
    self.init(version: item.displayVersionString, build: item.versionString,
              archiveBytes: Int64(clamping: item.contentLength),
              isCritical: item.isCriticalUpdate, needsUser: item.isInformationOnlyUpdate || item.isMajorUpgrade,
              isTrusted: item.signingValidationStatus == .succeeded)
  }
}

/// Sparkle's questions and progress, without a window: Settings and the banner say it all. Every reply is given once.
@MainActor
private final class WindowlessUserDriver: NSObject, SPUUserDriver {
  var onUpdateFound: ((SUAppcastItem, SPUUserUpdateStage, @escaping (SPUUserUpdateChoice) -> Void) -> Void)?

  func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
    reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
  }

  func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                       reply: @escaping (SPUUserUpdateChoice) -> Void) {
    if let onUpdateFound { onUpdateFound(item, state.stage, reply) } else { reply(.dismiss) }
  }

  func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { reply(.dismiss) }
  func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
  func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
  func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }

  func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
  func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
  func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
  func showDownloadInitiated(cancellation: @escaping () -> Void) {}
  func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
  func showDownloadDidReceiveData(ofLength length: UInt64) {}
  func showDownloadDidStartExtractingUpdate() {}
  func showExtractionReceivedProgress(_ progress: Double) {}
  func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                            retryTerminatingApplication: @escaping () -> Void) {}
  func dismissUpdateInstallation() {}
}
#endif
