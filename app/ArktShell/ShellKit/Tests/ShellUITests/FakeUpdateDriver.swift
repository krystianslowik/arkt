import AppKit
import MemoryDefaults
@testable import ShellUI

/// The updater of the tests: what it is told is recorded, and what it finds is said by hand. No network, no disk.
@MainActor
final class FakeUpdateDriver: UpdateDriver {
  var checksAutomatically = true
  /// Sparkle looks for a waiting installer, or checks.
  var isBusy = false
  private(set) weak var delegate: (any UpdateDriverDelegate)?
  private(set) var checks = 0
  private(set) var looks = 0
  private(set) var installs = 0
  var onInstall: @MainActor () -> Void = {}

  func start(reportingTo delegate: any UpdateDriverDelegate) { self.delegate = delegate }
  func check() { checks += 1 }
  func lookForSecurityUpdate() { looks += 1 }
  func installAndReopen() {
    installs += 1
    onInstall()
  }

  /// A whole check that finds `offer`, up to the point where it waits for the restart.
  func deliver(_ offer: UpdateOffer) {
    delegate?.checkBegan()
    guard delegate?.shouldDownload(offer) == true else { return delegate?.checkEnded(nil) ?? () }
    delegate?.updateIsReady(offer, canRestart: true)
  }

  /// A whole check that finds only a version this macOS is too old for.
  func offerForNewerMacOS(_ offer: UpdateOffer?) {
    delegate?.checkBegan()
    delegate?.foundOnlyForNewerMacOS(offer)
    delegate?.checkEnded(.checkFailed)
  }

  /// A whole check that finds nothing, or fails.
  func endCheck(_ failure: UpdateFailure? = nil) {
    delegate?.checkBegan()
    if failure == nil { delegate?.foundNothingNewer() }
    delegate?.checkEnded(failure)
  }
}

/// An update center on the fake, with a fixed clock: Wednesday 30 December 2026, 09:41 in London.
@MainActor
final class UpdateBench {
  let driver = FakeUpdateDriver()
  let defaults = MemoryDefaults()
  var now = Date(timeIntervalSince1970: 1_798_623_660)
  var locale = Locale(identifier: "en_GB")
  var isReplaceable = true
  var appBytes: Int64 = 0
  /// What the disk says; nil: it has not answered yet.
  var freeBytes: [Int64]? = []
  /// Answers in place of `freeBytes`, with the number of the measurement.
  var disk: (@MainActor (Int) async -> [Int64])?
  private(set) var measurements = 0
  let powerOff = NotificationCenter()
  var spoken: [String] = []
  var quitRequests: [@MainActor () -> Void] = []
  /// Ends the wait for the installer's receipt.
  var endWait: [CheckedContinuation<Void, Never>] = []
  /// The center's waits, each ended by the test.
  private var waits: [(length: Duration, end: AsyncStream<Void>.Continuation)] = []
  private(set) var center: UpdateCenter!

  init(version: String = "0.2", isMisplaced: Bool = false, appBytes: Int64 = 0, checksAutomatically: Bool = true,
       prepare: (UserDefaults) -> Void = { _ in }) {
    self.appBytes = appBytes
    driver.checksAutomatically = checksAutomatically
    center = UpdateCenter(
      driver: driver,
      site: UpdateSiteRules(isMisplaced: isMisplaced, isReplaceable: { [unowned self] in isReplaceable },
                            appBytes: { [weak self] in self?.appBytes ?? 0 },
                            freeBytes: { [weak self] in
                              self?.measurements += 1
                              if let self, let disk { return await disk(measurements) }
                              while let self, freeBytes == nil { await Task.yield() }
                              return self?.freeBytes ?? []
                            }),
      version: version, build: version, defaults: defaults,
      dates: { [unowned self] in UpdateDates(now: now, locale: locale, timeZone: TimeZone(identifier: "Europe/London")!) },
      announce: { [unowned self] text, _ in spoken.append(text) },
      handover: QuitHandover(takeQuitRequests: { [unowned self] in quitRequests.append($0) },
                             sleep: { [weak self] _ in     // begins after the receipt, when the test may be over
                               guard let self else { return }
                               await withCheckedContinuation { self.endWait.append($0) }
                             }),
      powerOff: powerOff,
      sleep: { [weak self] length in
        let (stream, end) = AsyncStream.makeStream(of: Void.self)
        self?.waits.append((length, end))
        for await _ in stream { return }
        throw CancellationError()
      })
    prepare(defaults)
    center.start()
  }

  var knownSecurityBuild: String? { defaults.string(forKey: UpdateCenter.securityBuildKey) }

  func waits(_ length: Duration) -> Int { waits.count { $0.length == length } }

  /// The last wait of that length is over.
  func pass(_ length: Duration) { waits.last { $0.length == length }?.end.yield() }

  struct NotSettled: Error {}

  /// Waits by main-actor turns, not by the clock, and fails when `condition` never holds.
  func settle(_ condition: () -> Bool) async throws {
    for _ in 0..<10_000 where !condition() { await Task.yield() }
    guard condition() else { throw NotSettled() }
  }
}
