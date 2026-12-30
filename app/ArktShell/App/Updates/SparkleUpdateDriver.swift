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

  private let userDriver = WindowlessUserDriver()
  private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: userDriver,
                                        delegate: self)
  private weak var delegate: (any UpdateDriverDelegate)?
  /// Lets the waiting installer go on. Called at most once.
  private var install: (() -> Void)?
  private var hasStarted = false

  var checksAutomatically: Bool {
    get { updater.automaticallyChecksForUpdates }
    set { updater.automaticallyChecksForUpdates = newValue }
  }

  func start(reportingTo delegate: any UpdateDriverDelegate) {
    self.delegate = delegate
    // Nothing about this Mac or its user goes out: no cookies, no version, and the same language for everyone.
    HTTPCookieStorage.shared.cookieAcceptPolicy = .never
    updater.userAgentString = "Arkt"
    updater.httpHeaders = ["Accept-Language": "en"]
    updater.sendsSystemProfile = false
    userDriver.onUpdateFound = { [weak self] item, stage, reply in self?.found(item, at: stage, reply) }
    do {
      try updater.start()
      hasStarted = true
    } catch {
      Self.log.error("updater did not start: \((error as NSError).code, privacy: .public)")
    }
  }

  func check() {
    guard hasStarted else {
      delegate?.checkBegan()
      delegate?.checkEnded(.checkFailed)
      return
    }
    // Else a check runs already, and reports.
    if !updater.sessionInProgress { updater.checkForUpdatesInBackground() }
  }

  func installAndReopen() {
    install?()
    install = nil
  }

  /// Sparkle wants the user: an installer from an earlier run waits already, or it needs a password.
  private func found(_ item: SUAppcastItem, at stage: SPUUserUpdateStage,
                     _ reply: @escaping (SPUUserUpdateChoice) -> Void) {
    if stage == .installing {
      install = { reply(.install) }                // unanswered, it still installs when Arkt ends
      delegate?.updateIsReady(UpdateOffer(item))
    } else {
      delegate?.updateNeedsUser(UpdateOffer(item))
      reply(.dismiss)
    }
  }
}

extension SparkleUpdateDriver: SPUUpdaterDelegate {
  /// The update was refused before its download; `UpdateCenter` knows why.
  private struct Refused: Error {}

  func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws { delegate?.checkBegan() }

  func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
    guard delegate?.shouldDownload(UpdateOffer(item)) == true else { throw Refused() }
  }

  func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
               immediateInstallationBlock: @escaping () -> Void) -> Bool {
    install = immediateInstallationBlock
    delegate?.updateIsReady(UpdateOffer(item))
    return true                                      // false would end the session, and the block with it
  }

  func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) { delegate?.foundNothingNewer() }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
    install = nil
    let error = error as NSError?
    if let error { Self.log.info("check ended: \(error.domain, privacy: .public) \(error.code, privacy: .public)") }
    delegate?.checkEnded(error.map { UpdateFailure($0) })
  }

  func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
  func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }
}

extension UpdateOffer {
  fileprivate init(_ item: SUAppcastItem) {
    self.init(version: item.displayVersionString, archiveBytes: Int64(clamping: item.contentLength),
              isCritical: item.isCriticalUpdate, needsUser: item.isInformationOnlyUpdate || item.isMajorUpgrade,
              isTrusted: item.signingValidationStatus != .failed)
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
