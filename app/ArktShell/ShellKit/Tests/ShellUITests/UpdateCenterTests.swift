import AppKit
import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// The rules of the updates (#126), on a fake updater.
@MainActor
struct UpdateCenterTests {
  private static let next = UpdateOffer(version: "0.3", archiveBytes: 200_000_000)
  private static let day = Duration.seconds(24 * 60 * 60)

  private func row(_ bench: UpdateBench) -> [String?] {
    let row = bench.center.row
    return [row.label, row.caption, row.action?.title]
  }

  // MARK: Checks

  @Test func beforeTheFirstCheckNothingIsClaimed() {
    let bench = UpdateBench()
    #expect(row(bench) == ["Arkt 0.2", "Not checked yet.", "Check for Updates"])
    #expect(bench.center.notices.isEmpty)
  }

  @Test func aCheckThatFindsNothingSaysSoWithItsTime() {
    let bench = UpdateBench()
    bench.driver.endCheck()
    #expect(row(bench) == ["Arkt is up to date.", "Version 0.2. Last checked today at 09:41.", "Check for Updates"])
    #expect(bench.spoken.isEmpty, "nobody asked")
  }

  @Test func anOldAnswerOrOneForAnotherVersionIsNoLongerUpToDate() {
    let bench = UpdateBench()
    bench.driver.endCheck()
    bench.now += 3 * 24 * 60 * 60
    #expect(row(bench) == ["Arkt 0.2", "Last checked on 30 December 2026.", "Check for Updates"])
    bench.now -= 3 * 24 * 60 * 60
    bench.defaults.set("0.1", forKey: UpdateCenter.currentVersionKey)
    #expect(bench.center.row.label == "Arkt 0.2")
  }

  @Test func theUsersCheckAsksTheDriverAndSpeaksItsAnswerOnce() {
    let bench = UpdateBench()
    bench.center.check()
    #expect(bench.driver.checks == 1)
    #expect(bench.center.status == .checking, "at once: Sparkle first looks for a waiting installer")
    bench.driver.delegate?.checkBegan()
    #expect(row(bench) == ["Checking for updates...", "Version 0.2", "Check for Updates"])
    #expect(!bench.center.row.isEnabled)
    bench.driver.delegate?.foundNothingNewer()
    bench.driver.delegate?.checkEnded(nil)
    #expect(bench.spoken == ["Arkt is up to date. Version 0.2. Last checked today at 09:41."])
    bench.driver.endCheck()
    #expect(bench.spoken.count == 1)
  }

  @Test func onlyTheUsersCheckReportsWhatWentWrong() {
    for (failure, texts) in [
      (UpdateFailure.offline, ["Can\u{2019}t check for updates.", "Check your internet connection."]),
      (.checkFailed, ["Can\u{2019}t check for updates.", "Try again later."]),
      (.unverified, ["The update wasn\u{2019}t installed.", "Arkt couldn\u{2019}t verify where it came from."]),
      (.installFailed, ["The update wasn\u{2019}t installed.", "Try again later."]),
    ] {
      let bench = UpdateBench()
      bench.driver.endCheck(failure)
      #expect(bench.center.status == .idle)
      bench.center.check()
      bench.driver.endCheck(failure)
      #expect(bench.center.status == .failed(failure))
      #expect(row(bench) == texts + ["Check for Updates"])
      #expect(bench.spoken == [texts.joined(separator: " ")])
      bench.driver.endCheck(failure)
      #expect(bench.center.status == .idle, "a later check by itself takes the old answer away")
    }
  }

  @Test func theUsersCheckDuringADailyOneGetsThatAnswer() {
    let bench = UpdateBench()
    bench.driver.delegate?.checkBegan()
    bench.center.check()
    bench.driver.delegate?.checkEnded(.offline)
    #expect(bench.center.status == .failed(.offline))
  }

  // MARK: A click while Sparkle is busy with itself

  @Test func aClickWaitsUntilTheDriverIsFree() {
    let bench = UpdateBench()
    bench.driver.isBusy = true
    bench.center.check()
    #expect(row(bench) == ["Checking for updates...", "Version 0.2", "Check for Updates"])
    #expect(!bench.center.row.isEnabled)
    #expect(bench.driver.checks == 0)
    bench.driver.isBusy = false
    bench.driver.delegate?.driverIsFree()
    #expect(bench.driver.checks == 1)
    bench.driver.endCheck(.offline)
    #expect(bench.center.status == .failed(.offline))
    bench.driver.delegate?.driverIsFree()
    #expect(bench.driver.checks == 1)
    bench.driver.endCheck(.offline)
    #expect(bench.center.status == .idle && bench.spoken.count == 1, "the next daily failure is silent again")
  }

  @Test func theDailyCheckThatStartsFirstAnswersTheClick() {
    let bench = UpdateBench()
    bench.driver.isBusy = true
    bench.center.check()
    bench.driver.endCheck()
    bench.driver.isBusy = false
    bench.driver.delegate?.driverIsFree()
    #expect(bench.driver.checks == 0)
    #expect(bench.spoken == ["Arkt is up to date. Version 0.2. Last checked today at 09:41."])
  }

  @Test func theEndOfAnEarlierCheckIsNotTheAnswerToALaterClick() {
    let bench = UpdateBench()
    bench.isReplaceable = false
    bench.driver.delegate?.checkBegan()
    _ = bench.driver.delegate?.shouldDownload(Self.next)
    bench.driver.isBusy = true
    bench.center.check()
    bench.driver.delegate?.checkEnded(.checkFailed)
    #expect(bench.center.status == .checking && bench.spoken.isEmpty)
    bench.driver.isBusy = false
    bench.driver.delegate?.driverIsFree()
    #expect(bench.driver.checks == 1)
  }

  @Test(arguments: [true, false]) func aClickNeverHangs(isBusy: Bool) async throws {
    let bench = UpdateBench()
    bench.driver.isBusy = isBusy
    bench.center.check()
    try await bench.settle { bench.waits(UpdateCenter.beginLimit) == 1 }
    bench.pass(UpdateCenter.beginLimit)
    try await bench.settle { bench.center.status == .failed(.checkFailed) }
    #expect(bench.spoken.count == 1)
    let checks = bench.driver.checks
    bench.driver.delegate?.driverIsFree()
    #expect(bench.driver.checks == checks)
  }

  @Test func aCheckThatEndsWithoutAnAnswerIsNotUpToDate() {
    let bench = UpdateBench()
    bench.center.check()
    bench.driver.delegate?.checkBegan()
    bench.driver.delegate?.checkEnded(nil)
    #expect(bench.center.status == .failed(.checkFailed))
  }

  // MARK: What is found

  @Test func anUpdateDownloadsAndThenWaits() {
    let bench = UpdateBench()
    var changes = 0
    bench.center.onChange = { changes += 1 }
    bench.driver.delegate?.checkBegan()
    #expect(bench.driver.delegate?.shouldDownload(Self.next) == true)
    #expect(row(bench) == ["Downloading Arkt 0.3...", "You can keep browsing.", "Check for Updates"])
    #expect(bench.center.notices.isEmpty)
    bench.driver.delegate?.updateIsReady(Self.next, canRestart: true)
    #expect(row(bench) == ["Arkt 0.3 is ready.", "It installs when you restart or quit Arkt.", "Restart"])
    #expect(bench.center.notices == [.update(version: "0.3")])
    #expect(changes == 3)
    bench.center.check()
    #expect(bench.driver.checks == 0, "the answer is in the row already")
    #expect(bench.spoken == ["Arkt 0.3 is ready. It installs when you restart or quit Arkt."])
  }

  @Test func aSecurityUpdateSaysSo() {
    let bench = UpdateBench()
    bench.driver.deliver(UpdateOffer(version: "0.3.1", isCritical: true))
    #expect(row(bench) == ["Security update 0.3.1 is ready.", "It fixes a serious security problem. Restart Arkt soon.",
                           "Restart"])
    #expect(bench.center.notices == [.securityUpdate(version: "0.3.1")])
  }

  // MARK: A security update while another one waits

  @Test func aWaitingUpdateLooksForASecurityUpdateOnceADay() async throws {
    let bench = UpdateBench()
    #expect(bench.waits(Self.day) == 0)
    bench.driver.deliver(Self.next)
    try await bench.settle { bench.waits(Self.day) == 1 }
    #expect(bench.driver.looks == 0)
    bench.pass(Self.day)
    try await bench.settle { bench.waits(Self.day) == 2 }
    #expect(bench.driver.looks == 1)
    bench.center.checksAutomatically = false
    bench.pass(Self.day)
    try await bench.settle { bench.waits(Self.day) == 3 }
    #expect(bench.driver.looks == 1, "switched off, Arkt asks for nothing by itself")
    #expect(bench.driver.checks == 0)
  }

  @Test func aSecurityUpdateBehindAWaitingOneTurnsTheBannerAndIsFetchedAfterTheRestart() {
    let bench = UpdateBench()
    bench.driver.deliver(Self.next)
    bench.driver.delegate?.foundSecurityUpdate(UpdateOffer(version: "0.3.1", isCritical: true))
    #expect(row(bench) == ["A security update is available.", "Restart Arkt to get it. Arkt 0.3 installs first.", "Restart"])
    #expect(bench.center.notices == [.securityUpdate(version: "0.3")])
    #expect(bench.knownSecurityBuild == "0.3.1")

    let next = UpdateBench(version: "0.3") { $0.set("0.3.1", forKey: UpdateCenter.securityBuildKey) }
    #expect(next.driver.checks == 1)
    #expect(next.knownSecurityBuild == "0.3.1", "until it runs")
    next.driver.deliver(UpdateOffer(version: "0.3.1", isCritical: true))
    #expect(next.knownSecurityBuild == "0.3.1")
    let last = UpdateBench(version: "0.3.1") { $0.set(next.knownSecurityBuild, forKey: UpdateCenter.securityBuildKey) }
    #expect(last.knownSecurityBuild == nil && last.driver.checks == 0)
    #expect(UpdateBench(version: "0.3").driver.checks == 0)
  }

  private func benchAfterTheRestart() -> UpdateBench {
    UpdateBench(version: "0.3") { $0.set("0.3.1", forKey: UpdateCenter.securityBuildKey) }
  }

  @Test func offlineAfterTheRestartArktTriesAgainEveryHour() async throws {
    let bench = benchAfterTheRestart()
    bench.driver.endCheck(.offline)
    #expect(bench.knownSecurityBuild == "0.3.1", "the next start tries again too")
    #expect(bench.center.status == .idle && bench.spoken.isEmpty, "nobody asked")
    try await bench.settle { bench.waits(.seconds(60 * 60)) == 1 }
    bench.pass(.seconds(60 * 60))
    try await bench.settle { bench.driver.checks == 2 }
    bench.driver.deliver(UpdateOffer(version: "0.3.1", isCritical: true))
    #expect(bench.waits(.seconds(60 * 60)) == 1)
  }

  @Test(arguments: [true, false]) func theHourlyRetryFollowsTheSwitch(isOn: Bool) async throws {
    let bench = benchAfterTheRestart()
    bench.driver.endCheck(.offline)
    try await bench.settle { bench.waits(.seconds(60 * 60)) == 1 }
    bench.center.checksAutomatically = isOn
    bench.pass(.seconds(60 * 60))
    for _ in 0..<100 { await Task.yield() }
    #expect(bench.driver.checks == (isOn ? 2 : 1))
  }

  @Test(arguments: [true, false]) func anUpdateThatIsReadyEndsTheHourlyRetry(isCritical: Bool) async throws {
    let bench = benchAfterTheRestart()
    bench.driver.endCheck(.offline)
    try await bench.settle { bench.waits(.seconds(60 * 60)) == 1 }
    bench.driver.deliver(UpdateOffer(version: "0.3.1", isCritical: isCritical))
    bench.pass(.seconds(60 * 60))
    for _ in 0..<100 { await Task.yield() }
    #expect(bench.driver.checks == 1)
  }

  @Test func aDownloadThatFailedIsTriedAgainAtTheNextStartAndNotEveryHour() async {
    let bench = benchAfterTheRestart()
    bench.driver.delegate?.checkBegan()
    _ = bench.driver.delegate?.shouldDownload(UpdateOffer(version: "0.3.1", archiveBytes: 200_000_000, isCritical: true))
    bench.driver.delegate?.checkEnded(.offline)
    for _ in 0..<100 { await Task.yield() }
    #expect(bench.waits(.seconds(60 * 60)) == 0)
    #expect(bench.knownSecurityBuild == "0.3.1")
  }

  /// A genuine feed from last month knows nothing of the security update. It is not forgotten, and Arkt is not "up to date".
  @Test func anOldFeedDoesNotMakeArktForgetASecurityUpdate() async {
    let bench = benchAfterTheRestart()
    bench.driver.endCheck()
    #expect(bench.knownSecurityBuild == "0.3.1")
    #expect(bench.center.row.label == "Arkt 0.3")
    for _ in 0..<100 { await Task.yield() }
    #expect(bench.waits(.seconds(60 * 60)) == 0, "an answer: the next check is tomorrow's")
  }

  @Test(arguments: [("9", "10", false), ("10", "10", true), ("11", "10", true), ("100", "10", true), ("2", "3", false)])
  func aSecurityUpdateIsForgottenOnceArktIsAtLeastThatBuild(running: String, known: String, isForgotten: Bool) {
    let bench = UpdateBench(version: running) { $0.set(known, forKey: UpdateCenter.securityBuildKey) }
    #expect((bench.knownSecurityBuild == nil) == isForgotten)
    #expect(bench.driver.checks == (isForgotten ? 0 : 1))
  }

  /// Off means that Arkt never checks by itself, not even then. What it knows stays for when the switch is on again.
  @Test(arguments: [("0.3", "0.3.1"), ("0.3.1", nil)])
  func withTheSwitchOffNoStartChecks(running: String, stillKnown: String?) {
    let bench = UpdateBench(version: running, checksAutomatically: false) {
      $0.set("0.3.1", forKey: UpdateCenter.securityBuildKey)
    }
    #expect(bench.driver.checks == 0)
    #expect(bench.knownSecurityBuild == stillKnown)
    bench.center.check()
    #expect(bench.driver.checks == 1, "the user's own check still runs")
  }

  @Test func anOlderSecurityUpdateDoesNotReplaceTheKnownOne() {
    let bench = UpdateBench { $0.set("10", forKey: UpdateCenter.securityBuildKey) }
    bench.driver.deliver(Self.next)
    bench.driver.delegate?.foundSecurityUpdate(UpdateOffer(version: "0.2.5", build: "9", isCritical: true))
    #expect(bench.knownSecurityBuild == "10")
  }

  /// Any program can pose as the installer that waits, and would choose the text.
  @Test(arguments: [true, false]) func anUnverifiedUpdateIsNeverShownAsReady(canRestart: Bool) {
    let bench = UpdateBench()
    bench.center.check()
    bench.driver.delegate?.checkBegan()
    bench.driver.delegate?.updateIsReady(UpdateOffer(version: "Call 555", isTrusted: false), canRestart: canRestart)
    #expect(bench.center.status == .failed(.unverified))
    #expect(bench.center.notices.isEmpty && !bench.spoken.joined().contains("555"))
    bench.driver.delegate?.checkEnded(nil)
    #expect(bench.spoken.count == 1)
  }

  @Test func theOlderUpdateThatStillWaitsIsNoAnswer() {
    let bench = UpdateBench { $0.set("0.3.1", forKey: UpdateCenter.securityBuildKey) }   // Arkt crashed before the restart
    bench.driver.delegate?.checkBegan()
    bench.driver.delegate?.updateIsReady(Self.next, canRestart: false)
    #expect(bench.knownSecurityBuild == "0.3.1")
  }

  @Test func theWaitingVersionItselfAndAnUnsignedFeedChangeNothing() {
    let bench = UpdateBench()
    let found = UpdateOffer(version: "0.3.1", isCritical: true)
    bench.driver.delegate?.foundSecurityUpdate(found)
    #expect(bench.center.status == .idle, "nothing waits")
    bench.driver.deliver(Self.next)
    bench.driver.delegate?.foundSecurityUpdate(UpdateOffer(version: "0.3", isCritical: true))
    bench.driver.delegate?.foundSecurityUpdate(UpdateOffer(version: "0.3.1", isCritical: true, isTrusted: false))
    #expect(bench.center.status == .ready(version: "0.3", isCritical: false))
  }

  @Test func aSecurityUpdateBehindABrokenOneIsFetchedAtTheNextStart() {
    let bench = UpdateBench()
    bench.driver.deliver(Self.next)
    bench.driver.delegate?.foundSecurityUpdate(UpdateOffer(version: "0.3.1", isCritical: true))
    bench.driver.delegate?.checkEnded(.installFailed)
    #expect(bench.center.notices.isEmpty)
    #expect(bench.knownSecurityBuild == "0.3.1", "nothing has answered yet")
  }

  @Test func aWaitingUpdateThatBreaksIsWithdrawn() {
    let bench = UpdateBench()
    bench.driver.deliver(Self.next)
    bench.driver.delegate?.checkEnded(.installFailed)
    #expect(bench.center.status == .idle)
    #expect(bench.center.notices.isEmpty)
  }

  @Test func withoutTheRightToReplaceArktNothingIsDownloaded() {
    let bench = UpdateBench()
    bench.isReplaceable = false
    bench.driver.delegate?.checkBegan()
    #expect(bench.driver.delegate?.shouldDownload(Self.next) == false)
    bench.driver.delegate?.checkEnded(.checkFailed)
    let texts = ["Arkt 0.3 is available.", "This account can\u{2019}t replace Arkt. Install it from the download page.",
                 "Open Download Page"]
    #expect(row(bench) == texts)
    bench.driver.endCheck(.offline)
    #expect(row(bench) == texts, "still true when the next daily check cannot run")
    bench.driver.endCheck()
    #expect(bench.center.status == .idle)
  }

  @Test func anAdministratorsPasswordIsNeverAskedFor() {
    let bench = UpdateBench()
    bench.driver.delegate?.checkBegan()
    _ = bench.driver.delegate?.shouldDownload(Self.next)
    bench.driver.delegate?.checkEnded(.needsAdministrator)
    #expect(bench.center.status == .byHand(version: "0.3", isLocked: true))
  }

  @Test func aMajorVersionIsLeftToTheUser() {
    let bench = UpdateBench()
    bench.driver.deliver(UpdateOffer(version: "1.0", needsUser: true))
    #expect(row(bench) == ["Arkt 1.0 is available.", "Install it from the download page.", "Open Download Page"])
  }

  @Test func anUnsignedFeedOffersNothing() {
    let bench = UpdateBench()
    bench.center.check()
    bench.driver.deliver(UpdateOffer(version: "9.9", isTrusted: false))
    #expect(bench.center.status == .failed(.unverified))
    bench.driver.delegate?.updateNeedsUser(UpdateOffer(version: "9.9", isTrusted: false))
    #expect(bench.center.status == .idle, "nobody asked this time")
  }

  @Test func aFullDiskSaysHowMuchToFree() async throws {
    let bench = UpdateBench()
    bench.freeBytes = [90_000_000]
    bench.driver.delegate?.checkBegan()
    try await bench.settle { bench.center.freeBytes == [90_000_000] }
    #expect(bench.driver.delegate?.shouldDownload(Self.next) == false)
    bench.driver.delegate?.checkEnded(.checkFailed)
    #expect(row(bench) == ["Not enough space for Arkt 0.3.", "Free up 1.2 GB on this disk.", "Check for Updates"])
  }

  @Test func theAppCountsForTheSpaceToo() async throws {
    let bench = UpdateBench { _ in }
    bench.freeBytes = [2_000_000_000]
    bench.driver.delegate?.checkBegan()
    try await bench.settle { bench.center.freeBytes == [2_000_000_000] }
    #expect(bench.driver.delegate?.shouldDownload(Self.next) == true)
    let large = UpdateBench(appBytes: 1_000_000_000)
    large.freeBytes = [2_000_000_000]
    large.driver.delegate?.checkBegan()
    try await large.settle { large.center.freeBytes == [2_000_000_000] }
    #expect(large.driver.delegate?.shouldDownload(Self.next) == false)
    #expect(large.center.status == .needsSpace(version: "0.3", missing: 700_000_000))
  }

  /// Neither the start nor the driver's question waits for the disk, and an old answer does not count for a new check.
  @Test func aSlowDiskHoldsNothingUp() async throws {
    let bench = UpdateBench()
    bench.freeBytes = [0]
    bench.driver.delegate?.checkBegan()
    try await bench.settle { bench.center.freeBytes == [0] }
    bench.driver.deliver(Self.next)
    #expect(bench.center.status == .needsSpace(version: "0.3", missing: 1_200_000_000))
    bench.driver.delegate?.checkEnded(nil)
    bench.freeBytes = nil
    bench.driver.delegate?.checkBegan()
    try await bench.settle { bench.measurements == 2 }
    #expect(bench.driver.delegate?.shouldDownload(Self.next) == true)
    bench.freeBytes = []
  }

  @Test func aLateAnswerOfTheDiskIsNotTakenForTheNextCheck() async throws {
    let bench = UpdateBench()
    var late: CheckedContinuation<[Int64], Never>?
    bench.disk = { number in
      number == 1 ? await withCheckedContinuation { late = $0 } : [3_000_000_000]
    }
    bench.driver.delegate?.checkBegan()
    try await bench.settle { late != nil }
    bench.driver.delegate?.checkEnded(.offline)
    bench.driver.delegate?.checkBegan()
    try await bench.settle { bench.center.freeBytes == [3_000_000_000] }
    late?.resume(returning: [0])
    for _ in 0..<100 { await Task.yield() }
    #expect(bench.center.freeBytes == [3_000_000_000])
    #expect(bench.driver.delegate?.shouldDownload(Self.next) == true)
  }

  // MARK: Only for a newer macOS

  @Test func anUpdateForANewerMacOSIsNotUpToDate() {
    let bench = UpdateBench()
    bench.center.check()
    bench.driver.offerForNewerMacOS(Self.next)
    #expect(row(bench) == ["Arkt 0.3 needs a newer macOS.", "Update macOS to get it.", "Check for Updates"])
    #expect(bench.spoken == ["Arkt 0.3 needs a newer macOS. Update macOS to get it."])
    #expect(bench.center.notices.isEmpty)
    bench.driver.endCheck(.offline)
    #expect(bench.center.status == .needsNewerMacOS(version: "0.3"), "still true")
    bench.driver.endCheck()
    #expect(bench.center.row.label == "Arkt is up to date.", "the feed no longer has it")
  }

  @Test func aNewerMacOSWithoutAVersionAndFromAnUnsignedFeed() {
    let bench = UpdateBench()
    bench.driver.offerForNewerMacOS(nil)
    #expect(bench.center.row.label == "A newer Arkt needs a newer macOS.")
    bench.center.check()
    bench.driver.offerForNewerMacOS(UpdateOffer(version: "9.9", isTrusted: false))
    #expect(bench.center.status == .failed(.unverified))
  }

  @Test func afterTheNextStartItIsStillNotUpToDate() {
    let bench = UpdateBench { $0.set("0.3.1", forKey: UpdateCenter.securityBuildKey) }
    bench.driver.endCheck()
    bench.driver.offerForNewerMacOS(Self.next)
    #expect(bench.defaults.string(forKey: UpdateCenter.currentVersionKey) == nil)
    #expect(bench.knownSecurityBuild == "0.3.1")
  }

  @Test func onADiskImageNobodyIsAsked() {
    let bench = UpdateBench(isMisplaced: true)
    #expect(bench.driver.delegate == nil)
    bench.center.check()
    #expect(bench.driver.checks == 0)
    #expect(row(bench) == ["Move Arkt to Applications to get updates.", "Arkt can\u{2019}t update itself where it is now.",
                           nil])
  }

  // MARK: Restart

  /// A bench with an update that waits; `outcomes` receives what the quit reports to.
  private func readyBench() -> (UpdateBench, () -> [@MainActor (QuitRunner.Outcome) -> Void]) {
    let bench = UpdateBench()
    bench.driver.deliver(Self.next)
    final class Quits { var done: [@MainActor (QuitRunner.Outcome) -> Void] = [] }
    let quits = Quits()
    bench.center.quit = { quits.done.append($0) }
    return (bench, { quits.done })
  }

  private func finish(_ bench: UpdateBench) async {
    bench.driver.onInstall = { bench.quitRequests.last?() }
    await bench.center.finishQuit()
    bench.endWait.forEach { $0.resume() }
    bench.endWait = []
  }

  @Test func theInstallerHearsOfARestartOnlyWhenNothingCanStopTheQuit() async {
    let (bench, quits) = readyBench()
    bench.center.perform(.update(version: "0.3"))
    bench.center.perform(.update(version: "0.3"))
    #expect(quits().count == 1, "a second click does not quit again")
    bench.center.quitBegan()
    quits()[0](.terminated)
    #expect(bench.driver.installs == 0)
    await finish(bench)
    #expect(bench.driver.installs == 1)
    #expect(bench.quitRequests.count == 1, "the installer's request to quit goes nowhere else")
  }

  @Test func anOrdinaryQuitDoesNotOpenArktAgain() async {
    let (bench, _) = readyBench()
    bench.center.quitBegan()
    await finish(bench)
    #expect(bench.driver.installs == 0)
  }

  /// "Stay" on a page, a quit that never began, and one that was dropped: nothing may be left over for the next quit.
  @Test(arguments: ["stay", "never began", "dropped"])
  func aRestartThatDidNotHappenLeavesNothingBehind(_ how: String) async {
    let (bench, quits) = readyBench()
    bench.center.perform(.update(version: "0.3"))
    switch how {
    case "stay":
      bench.center.quitBegan()
      quits()[0](.terminated)
      bench.center.quitCancelled()
    case "never began": quits()[0](.terminated)
    default: quits()[0](.dropped)
    }
    bench.center.quitBegan()
    await finish(bench)
    #expect(bench.driver.installs == 0)
    bench.center.perform(.update(version: "0.3"))
    #expect(quits().count == 2, "Restart works again")
  }

  /// The installer waited before this start: its Restart would show a window of its own, so Arkt offers none.
  @Test func anUpdateFromAnEarlierRunOnlyInstallsAtQuit() async {
    let bench = UpdateBench()
    var quits = 0
    bench.center.quit = { _ in quits += 1 }
    bench.center.check()
    bench.driver.delegate?.checkBegan()
    bench.driver.delegate?.updateIsReady(Self.next, canRestart: false)
    #expect(row(bench) == ["Arkt 0.3 is ready.", "It installs when you quit Arkt.", nil])
    #expect(bench.spoken == ["Arkt 0.3 is ready. It installs when you quit Arkt."])
    #expect(bench.center.notices.isEmpty, "the banner has nothing but Restart")
    bench.center.perform(.update(version: "0.3"))
    #expect(quits == 0)
    bench.center.check()
    #expect(bench.driver.checks == 1 && bench.spoken.count == 2)
    bench.center.quitBegan()
    await finish(bench)
    #expect(bench.driver.installs == 0)
    bench.driver.delegate?.updateIsReady(UpdateOffer(version: "0.3.1", isCritical: true), canRestart: false)
    #expect(bench.center.row.label == "Security update 0.3.1 is ready.")
  }

  @Test func aSecurityUpdateBehindOneFromAnEarlierRunIsFetchedAtTheNextStart() async throws {
    let bench = UpdateBench()
    bench.driver.delegate?.checkBegan()
    bench.driver.delegate?.updateIsReady(Self.next, canRestart: false)
    try await bench.settle { bench.waits(Self.day) == 1 }
    bench.pass(Self.day)
    try await bench.settle { bench.driver.looks == 1 }
    bench.driver.delegate?.foundSecurityUpdate(UpdateOffer(version: "0.3.1", isCritical: true))
    #expect(bench.knownSecurityBuild == "0.3.1")
    #expect(bench.center.row.action == nil && bench.center.notices.isEmpty)
  }

  /// The user confirmed Restart, a page asks "Leave this page?", and the Mac logs out: Arkt must not open again.
  @Test(arguments: [true, false]) func aLogoutTakesTheRestartBack(quitHasBegun: Bool) async {
    let (bench, quits) = readyBench()
    bench.center.perform(.update(version: "0.3"))
    if quitHasBegun { bench.center.quitBegan() }
    bench.powerOff.post(name: NSWorkspace.willPowerOffNotification, object: nil)
    bench.center.quitBegan()
    await finish(bench)
    #expect(bench.driver.installs == 0)
    bench.center.quitCancelled()
    bench.center.perform(.update(version: "0.3"))
    #expect(quits().count == 2, "a logout that was cancelled leaves Restart as it was")
  }

  @Test func withoutAReceiptTheQuitGoesOnAfterTheLimit() async throws {
    let (bench, _) = readyBench()
    bench.center.perform(.update(version: "0.3"))
    bench.center.quitBegan()
    var hasEnded = false
    Task { await bench.center.finishQuit(); hasEnded = true }
    try await bench.settle { !bench.endWait.isEmpty }
    #expect(bench.driver.installs == 1)
    bench.endWait.removeFirst().resume()
    try await bench.settle { hasEnded }
    bench.quitRequests[0]()                          // too late: harmless
    #expect(QuitHandover.limit == .seconds(1))
  }
}

/// The plain rules: codes, disk, place, dates.
struct UpdateRulesTests {
  @Test func theInstallersCodes() {
    let expected: [(Int, Bool, UpdateFailure)] = [
      (3001, false, .unverified), (3002, false, .unverified), (4006, false, .unverified), (4009, false, .unverified),
      (4001, false, .needsAdministrator), (4008, false, .needsAdministrator), (4012, false, .needsAdministrator),
      (3000, false, .installFailed), (4005, false, .installFailed), (2001, true, .offline), (2001, false, .checkFailed),
      (1000, false, .checkFailed), (1002, true, .offline),
    ]
    for (code, isConnection, failure) in expected {
      #expect(UpdateFailure(installerCode: code, isConnection: isConnection) == failure, "\(code)")
    }
  }

  @Test func anErrorIsReadThroughItsCauses() {
    func sparkle(_ code: Int, _ cause: NSError? = nil) -> NSError {
      NSError(domain: "SUSparkleErrorDomain", code: code, userInfo: cause.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }
    func url(_ code: Int) -> NSError { NSError(domain: NSURLErrorDomain, code: code) }
    #expect(UpdateFailure(sparkle(2001, url(NSURLErrorNotConnectedToInternet))) == .offline)
    #expect(UpdateFailure(sparkle(2001, sparkle(2001, url(NSURLErrorTimedOut)))) == .offline)
    #expect(UpdateFailure(sparkle(2001, url(NSURLErrorFileDoesNotExist))) == .checkFailed)
    #expect(UpdateFailure(sparkle(3001)) == .unverified)
    // As Sparkle 2.11.1 nests them: a feed with a bad signature, an archive with one, an app that fails after unpacking.
    #expect(UpdateFailure(sparkle(1000, sparkle(3002))) == .unverified)
    #expect(UpdateFailure(sparkle(4005, sparkle(4005, sparkle(3002)))) == .unverified)
    #expect(UpdateFailure(sparkle(4005, sparkle(10, sparkle(3002, sparkle(3002))))) == .unverified)
    #expect(UpdateFailure(sparkle(1000, sparkle(1000))) == .checkFailed, "a feed for another app")
    #expect(UpdateFailure(sparkle(4005, sparkle(4005))) == .installFailed)
    #expect(UpdateFailure(sparkle(1000, NSError(domain: "Other", code: 3002))) == .checkFailed)
    #expect(UpdateFailure(NSError(domain: "Other", code: 3001)) == .checkFailed)
  }

  @Test func theDiskNeedsTheArchiveTheAppAndRoomToSpare() {
    let gb: Int64 = 1_000_000_000
    #expect(UpdateSite.missingSpace(archiveBytes: gb / 5, appBytes: gb, free: [3 * gb]) == 0)
    #expect(UpdateSite.missingSpace(archiveBytes: gb / 5, appBytes: gb, free: [27 * gb / 10]) == 0)
    #expect(UpdateSite.missingSpace(archiveBytes: gb / 5, appBytes: gb, free: [27 * gb / 10 - 1]) == 1)
    #expect(UpdateSite.missingSpace(archiveBytes: gb / 5, appBytes: gb, free: [9 * gb, gb]) == 17 * gb / 10)
    #expect(UpdateSite.missingSpace(archiveBytes: gb, appBytes: gb, free: []) == 0)
  }

  @Test func aReadOnlyOrHiddenPlaceIsMisplaced() {
    #expect(UpdateSite.isMisplaced(path: "/Volumes/Arkt/Arkt.app", isReadOnly: true))
    #expect(UpdateSite.isMisplaced(path: "/private/var/folders/x/AppTranslocation/1/d/Arkt.app", isReadOnly: false))
    #expect(!UpdateSite.isMisplaced(path: "/Applications/Arkt.app", isReadOnly: false))
  }

  @Test func aSiteIsMeasuredFromItsFiles() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "arkt-site-\(UUID().uuidString)")
    let app = folder.appending(path: "Arkt.app/Contents")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data(count: 3_000_000).write(to: app.appending(path: "file"))
    let site = UpdateSite(folder.appending(path: "Arkt.app"))
    #expect(!site.isMisplaced)
    #expect(site.isReplaceable)
    #expect(await site.appBytes() >= 3_000_000)
    let free = await site.freeBytes()
    #expect(free.count == 2 && free.allSatisfy { $0 >= 0 })
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    #expect(!site.isReplaceable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
  }

  @Test func datesAreEnglishInTheRegionsOrder() throws {
    let london = try #require(TimeZone(identifier: "Europe/London"))
    let now = Date(timeIntervalSince1970: 1_798_623_660)
    func text(_ days: Double, _ locale: String) -> String {
      UpdateDates(now: now, locale: Locale(identifier: locale), timeZone: london)
        .lastChecked(now.addingTimeInterval(-days * 24 * 60 * 60))
    }
    #expect(text(0, "pl_PL") == "Last checked today at 09:41.")
    #expect(text(1, "de_DE") == "Last checked yesterday at 09:41.")
    #expect(text(18, "de_DE") == "Last checked on 12 December.")
    #expect(text(18, "en_US") == "Last checked on December 12.")
    #expect(text(380, "en_GB") == "Last checked on 15 December 2025.")
    #expect(text(0, "en_US").hasPrefix("Last checked today at 9:41"))
    #expect(UpdateDates(locale: Locale(identifier: "de_DE")).gigabytes(1) == "0,1 GB")
    #expect(UpdateDates(locale: Locale(identifier: "en_GB")).gigabytes(1_100_000_001) == "1.2 GB")
  }
}

/// The one question before a restart (#722, #126): every kind of loss, alone and together.
struct RestartLossTests {
  private func text(_ loss: RestartLoss) -> [String] {
    let content = DialogContent.restart(losing: loss)
    #expect(content.defaultButton == .cancel && content.isDestructive && content.primaryTitle == "Restart")
    return [content.title] + content.paragraphs.map(\.text) + content.listItems
  }
  private static let installs = "Arkt restarts to install the update."

  @Test func windowsAlone() {
    #expect(text(.init(incognitoWindows: 2)) == ["Close 2 Incognito windows and restart?",
                                                 "\(Self.installs) Their tabs don't come back."])
    #expect(text(.init(blankWindows: 1)) == ["Close 1 Blank Window and restart?",
                                             "\(Self.installs) Its tabs don't come back."])
  }

  @Test func oneSite() {
    let expected: [(TabMediaUse, String, String)] = [
      ([.camera, .microphone], "Stop the camera", "is using your camera and microphone"),
      ([.microphone], "Stop the microphone", "is using your microphone"),
      ([.screen], "Stop sharing your screen", "is sharing your screen"),
      ([.camera, .microphone, .screen], "Stop the camera", "is using your camera and microphone and sharing your screen"),
    ]
    for (use, title, doing) in expected {
      #expect(text(.init(sites: [.init(host: "meet.example.com", use: use)]))
        == ["\(title) and restart?", "\(Self.installs) meet.example.com \(doing)."])
    }
    #expect(text(.init(sites: [.init(host: nil, use: .camera)])).last == "\(Self.installs) A page is using your camera.")
  }

  @Test func together() {
    let loss = RestartLoss(downloads: 3, incognitoWindows: 2, blankWindows: 1, sites: [
      .init(host: "meet.example.com", use: [.camera, .microphone]), .init(host: nil, use: .screen),
    ])
    let lines = ["3 downloads", "2 Incognito windows", "1 Blank Window", "Camera and microphone on meet.example.com",
                 "Screen sharing on a page"]
    #expect(text(loss) == ["Restart Arkt now?", "\(Self.installs) This will stop:"] + lines)
    let unsaved = DialogContent.restartUnsaved(losing: loss)
    #expect(unsaved.title == "Your latest changes aren't saved. Restart anyway?")
    #expect(unsaved.paragraphs.map(\.text) == ["This will also stop:"])
    #expect(unsaved.listItems == lines)
    #expect(DialogContent.restartUnsaved(losing: RestartLoss()).listItems.isEmpty)
    #expect(DialogContent.restartUnsaved(losing: RestartLoss()).paragraphs.isEmpty)
  }
}
