import Foundation
import Testing
import EngineAPI
@testable import EngineAPITestSupport

@MainActor
struct InMemoryEngineContractTests {
  let harness = EngineHarness.inMemory()

  @Test func createdTabIsListedAndAnnounced() async throws { try await EngineContract.createdTabIsListedAndAnnounced(harness) }
  @Test func navigateReportsURLLoadingAndTitle() async throws { try await EngineContract.navigateReportsURLLoadingAndTitle(harness) }
  @Test func titleChangedAfterLoadIsReported() async throws { try await EngineContract.titleChangedAfterLoadIsReported(harness) }
  @Test func contentViewIsStable() async throws { try await EngineContract.contentViewIsStable(harness) }
  @Test func closeIsTerminal() async throws { try await EngineContract.closeIsTerminal(harness) }
  @Test func closeInsideObserverKeepsOrder() async throws { try await EngineContract.closeInsideObserverKeepsOrder(harness) }
  @Test func cancelledObservationStopsDelivery() async throws { try await EngineContract.cancelledObservationStopsDelivery(harness) }
  @Test func droppedObservationStopsDelivery() async throws { try await EngineContract.droppedObservationStopsDelivery(harness) }
  @Test func tabIDsKeepCreationOrder() async throws { try await EngineContract.tabIDsKeepCreationOrder(harness) }
  @Test func hostChangeClearsFavicon() async throws { try await EngineContract.hostChangeClearsFavicon(harness) }
  @Test func historyMovesBackAndForward() async throws { try await EngineContract.historyMovesBackAndForward(harness) }
  @Test func historyAvailabilityIsReported() async throws { try await EngineContract.historyAvailabilityIsReported(harness) }
  @Test func aTabOpensWithItsSavedList() async throws { try await EngineContract.aTabOpensWithItsSavedList(harness) }
  @Test func aListWithoutACurrentEntryOpensNoTab() async throws {
    try await EngineContract.aListWithoutACurrentEntryOpensNoTab(harness)
  }
  @Test func historyEntriesAndOffsetNavigation() async throws { try await EngineContract.historyEntriesAndOffsetNavigation(harness) }
  @Test func duplicateTabCopiesURLTitleAndHistory() async throws { try await EngineContract.duplicateTabCopiesURLTitleAndHistory(harness) }
  // Rules 11-16
  @Test func windowIsListedAndAnnounced() async throws { try await EngineContract.windowIsListedAndAnnounced(harness) }
  @Test func closeWindowClosesItsTabsThenReportsWindowClosed() async throws {
    try await EngineContract.closeWindowClosesItsTabsThenReportsWindowClosed(harness)
  }
  @Test func hostCloseRequestClosesTheWindow() async throws { try await EngineContract.hostCloseRequestClosesTheWindow(harness) }
  @Test func emptiedWindowReportsLastTabClosed() async throws {
    try await EngineContract.emptiedWindowReportsLastTabClosed(harness)
  }
  @Test func extensionWindowCloseReportsExtension() async throws {
    try await EngineContract.extensionWindowCloseReportsExtension(harness)
  }
  @Test func activationIsOneTabPerWindow() async throws { try await EngineContract.activationIsOneTabPerWindow(harness) }
  @Test func engineCreatedTabIsAnnounced() async throws { try await EngineContract.engineCreatedTabIsAnnounced(harness) }
  @Test func engineCloseIsTerminal() async throws { try await EngineContract.engineCloseIsTerminal(harness) }
  @Test func windowlessCreateTabLandsInMostRecentlyActiveWindow() async throws {
    try await EngineContract.windowlessCreateTabLandsInMostRecentlyActiveWindow(harness)
  }
  @Test func heldCloseKeepsTheTabUntilAnswered() async throws { try await EngineContract.heldCloseKeepsTheTabUntilAnswered(harness) }
  @Test func skipUnloadHandlersNeverHolds() async throws { try await EngineContract.skipUnloadHandlersNeverHolds(harness) }
  @Test func aPageThatOnlyListensClosesWithoutAsking() async throws {
    try await EngineContract.aPageThatOnlyListensClosesWithoutAsking(harness)
  }
  @Test func cancelledWindowCloseKeepsTheWindow() async throws { try await EngineContract.cancelledWindowCloseKeepsTheWindow(harness) }
  // Rule 17
  @Test func muteIsReportedOnce() async throws { try await EngineContract.muteIsReportedOnce(harness) }
  @Test func audibleStateIsReported() async throws { try await EngineContract.audibleStateIsReported(harness) }
  // Rule 18
  @Test func pageImageFitsTheCaps() async throws { try await EngineContract.pageImageFitsTheCaps(harness) }
  @Test func pageImageOfAClosedTabIsNil() async throws { try await EngineContract.pageImageOfAClosedTabIsNil(harness) }
  // Rule 32
  @Test func cookieBlockingIsReadBackAndResetForgetsTheChoice() async throws {
    try await EngineContract.cookieBlockingIsReadBackAndResetForgetsTheChoice(harness)
  }
  @Test func safeBrowsingIsReadBackAndResetForgetsTheChoice() async throws {
    try await EngineContract.safeBrowsingIsReadBackAndResetForgetsTheChoice(harness)
  }
  @Test func defaultPermissionsAreReadBackAndRefuseAllow() async throws {
    try await EngineContract.defaultPermissionsAreReadBackAndRefuseAllow(harness)
  }
  // Rule 19
  @Test func dialogIsReportedAnsweredAndEndedOnce() async throws {
    try await EngineContract.dialogIsReportedAnsweredAndEndedOnce(harness)
  }
  @Test func pendingDialogEndsBeforeItsTabCloses() async throws {
    try await EngineContract.pendingDialogEndsBeforeItsTabCloses(harness)
  }
  @Test func hiddenTabEndsItsConfirmAndPrompt() async throws {
    try await EngineContract.hiddenTabEndsItsConfirmAndPrompt(harness)
  }
  // Rule 20
  @Test func permissionIsReportedAnsweredAndEndedOnce() async throws {
    try await EngineContract.permissionIsReportedAnsweredAndEndedOnce(harness)
  }
  @Test func pendingPermissionEndsBeforeItsTabCloses() async throws {
    try await EngineContract.pendingPermissionEndsBeforeItsTabCloses(harness)
  }
  @Test func navigationEndsItsPermission() async throws { try await EngineContract.navigationEndsItsPermission(harness) }
  @Test func hiddenTabEndsItsPermissionAndAsksAgain() async throws {
    try await EngineContract.hiddenTabEndsItsPermissionAndAsksAgain(harness)
  }
  // Rule 21
  @Test func infobarIsReportedActedOnAndRemoved() async throws {
    try await EngineContract.infobarIsReportedActedOnAndRemoved(harness)
  }
  @Test func infobarsStayWithTheirTabWhileHidden() async throws {
    try await EngineContract.infobarsStayWithTheirTabWhileHidden(harness)
  }
  @Test func pendingInfobarsEndBeforeTheirTabCloses() async throws {
    try await EngineContract.pendingInfobarsEndBeforeTheirTabCloses(harness)
  }
  // Rule 22
  @Test func findCountsMatchesAndMovesTheOrdinal() async throws {
    try await EngineContract.findCountsMatchesAndMovesTheOrdinal(harness)
  }
  @Test func stopFindingKeepsClearsOrActivatesTheMatch() async throws {
    try await EngineContract.stopFindingKeepsClearsOrActivatesTheMatch(harness)
  }
  // Rule 23
  @Test func hoveredLinkReportsItsTargetURL() async throws { try await EngineContract.hoveredLinkReportsItsTargetURL(harness) }
  // Rule 24
  @Test func downloadIsReportedProgressesAndCompletes() async throws {
    try await EngineContract.downloadIsReportedProgressesAndCompletes(harness)
  }
  @Test func cancelEndsAnActiveDownloadOnce() async throws { try await EngineContract.cancelEndsAnActiveDownloadOnce(harness) }
  @Test func removeForgetsADownloadAndKeepsItsFile() async throws {
    try await EngineContract.removeForgetsADownloadAndKeepsItsFile(harness)
  }
  @Test func pauseHoldsTheBytesUntilResume() async throws { try await EngineContract.pauseHoldsTheBytesUntilResume(harness) }
  @Test func interruptedDownloadRetriesAndReplacesItsRow() async throws {
    try await EngineContract.interruptedDownloadRetriesAndReplacesItsRow(harness)
  }
  @Test func dangerousDownloadIsHeldUntilDecided() async throws {
    try await EngineContract.dangerousDownloadIsHeldUntilDecided(harness)
  }
  @Test func savePreferenceDecidesTheFolder() async throws { try await EngineContract.savePreferenceDecidesTheFolder(harness) }
  // Rule 35 (#639)
  @Test func bookmarksAreFoundByWordStarts() async throws {
    try await EngineContract.bookmarksAreFoundByWordStarts(harness)
  }
  @Test func bookmarksNameTheirFoldersAndKeepTheLimit() async throws {
    try await EngineContract.bookmarksNameTheirFoldersAndKeepTheLimit(harness)
  }
  @Test func bookmarksStayInTheirProfile() async throws {
    try await EngineContract.bookmarksStayInTheirProfile(offering)
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.bookmarksStayInTheirProfile(harness)
    }
  }
  // Rule 27 (#721)
  @Test func uninstallRemovesTheExtensionFromEveryWindow() async throws {
    try await EngineContract.uninstallRemovesTheExtensionFromEveryWindow(harness)
  }
  // Rule 29 (#646)
  @Test func fullPageCaptureHoldsTheWholePage() async throws {
    try await EngineContract.fullPageCaptureHoldsTheWholePage(harness)
  }
  @Test func stoppedFullPageCaptureGivesNothing() async throws {
    try await EngineContract.stoppedFullPageCaptureGivesNothing(harness)
  }
  // Rule 31 (#122)
  @Test func pagePromptIsReportedAnsweredAndEndedOnce() async throws {
    try await EngineContract.pagePromptIsReportedAnsweredAndEndedOnce(harness)
  }
  @Test func pendingPagePromptEndsBeforeItsTabCloses() async throws {
    try await EngineContract.pendingPagePromptEndsBeforeItsTabCloses(harness)
  }
  @Test func navigationEndsItsPagePrompts() async throws {
    try await EngineContract.navigationEndsItsPagePrompts(harness)
  }
  // Rule 33 (#613, #626)
  @Test func fullScreenIsReportedAndLeftOnce() async throws {
    try await EngineContract.fullScreenIsReportedAndLeftOnce(harness)
  }

  /// An engine without full screen, as every engine is by itself, is not applicable; one that leaves inside the call fails.
  @Test func fullScreenNeedsAnEngineThatLeavesLater() async throws {
    func check(_ makeEngine: @escaping @MainActor () -> any EngineClient) async throws {
      let harness = harness
      try await EngineContract.fullScreenIsReportedAndLeftOnce(EngineHarness(
        makeEngine: makeEngine, pageURL: harness.pageURL, settle: harness.settle, retitle: harness.retitle,
        pagesOnTwoHosts: harness.pagesOnTwoHosts, enterFullScreen: harness.enterFullScreen))
    }
    await #expect(throws: ContractNotApplicable.self) { try await check { InMemoryEngine() } }
    await #expect(throws: ContractViolation.self) {
      try await check {
        let engine = InMemoryEngine()
        let seam = InMemoryFullScreen(of: engine)
        seam.leavesInsideTheCall = true
        engine.fullScreen = seam
        return engine
      }
    }
  }
  // Rule 38 (#627)
  @Test func notificationNamesItsSiteAndLeavesOnce() async throws {
    try await EngineContract.notificationNamesItsSiteAndLeavesOnce(harness)
  }
  @Test func notificationClickIsTheShellsFirst() async throws {
    try await EngineContract.notificationClickIsTheShellsFirst(harness)
  }
  @Test func notificationKeepsItsPrivateMark() async throws {
    try await EngineContract.notificationKeepsItsPrivateMark(harness)
  }
  /// The app runs all checks in one profile, and notifications outlive the engine object that showed them.
  @Test(arguments: [ContractCheck.notificationNamesItsSiteAndLeavesOnce, .notificationClickIsTheShellsFirst,
                    .notificationKeepsItsPrivateMark])
  func notificationsOfAnEarlierCheckDoNotCount(_ check: ContractCheck) async throws {
    let used = EngineHarness.inMemory { engine in
      let notifications = engine.webNotifications as? InMemoryWebNotifications
      for isPrivate in [false, true] {
        notifications?.show(url: URL(string: "arkt-test://alpha.test/Before")!, isPrivate: isPrivate)
      }
    }
    try await check.run(used)
  }
  // Rule 40 (#441)
  @Test func pageShortcutIsReportedOnce() async throws {
    try await EngineContract.pageShortcutIsReportedOnce(harness)
  }
  /// The Chromium engine today: its default says that it tells nothing.
  @Test func anEngineThatTellsNoShortcutsIsNotApplicable() async throws {
    let silent = EngineHarness(makeEngine: { InMemoryEngine() }, pageURL: harness.pageURL, settle: harness.settle,
                               retitle: harness.retitle, pagesOnTwoHosts: harness.pagesOnTwoHosts,
                               makeWindowHost: harness.makeWindowHost, pressPageKey: harness.pressPageKey)
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.pageShortcutIsReportedOnce(silent) }
  }
  // Rule 41 (#101, #611)
  @Test func profileIsDeletedOnceItsWindowsAreClosed() async throws {
    try await EngineContract.profileIsDeletedOnceItsWindowsAreClosed(offering)
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.profileIsDeletedOnceItsWindowsAreClosed(harness)
    }
  }
  @Test func downloadNamesTheProfileOfItsPage() async throws {
    try await EngineContract.downloadNamesTheProfileOfItsPage(offering)
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.downloadNamesTheProfileOfItsPage(harness)
    }
  }

  // Rule 42 (#101, #631)
  @Test func historyOfAProfileIsThereWhileItIsOpen() async throws {
    try await EngineContract.historyOfAProfileIsThereWhileItIsOpen(offering)
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.historyOfAProfileIsThereWhileItIsOpen(harness)
    }
  }
  @Test func visitIsListedOnlyInItsProfile() async throws {
    try await EngineContract.visitIsListedOnlyInItsProfile(offering)
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.visitIsListedOnlyInItsProfile(harness)
    }
  }

  @Test func extensionsAreThoseOfTheirProfile() async throws {
    try await EngineContract.extensionsAreThoseOfTheirProfile(offering)
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.extensionsAreThoseOfTheirProfile(harness)
    }
  }
  @Test func sitePermissionsAreThoseOfTheirProfile() async throws {
    try await EngineContract.sitePermissionsAreThoseOfTheirProfile(offering)
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.sitePermissionsAreThoseOfTheirProfile(harness)
    }
  }

  /// The same harness for an engine that offers profiles, and a history of each.
  private var offering: EngineHarness {
    EngineHarness(makeEngine: {
      let engine = InMemoryEngine()
      engine.offersProfiles = true
      engine.offersBrowsingHistory = true
      return engine
    }, pageURL: harness.pageURL, settle: harness.settle, retitle: harness.retitle,
                  pagesOnTwoHosts: harness.pagesOnTwoHosts, downloads: .inMemory(),
                  removableExtension: harness.removableExtension)
  }

  // Rule 34 (#568)
  @Test func selectionIsReported() async throws { try await EngineContract.selectionIsReported(harness) }

  // Rule 39 (#996)
  @Test func dockedToolsFollowTheirTab() async throws { try await EngineContract.dockedToolsFollowTheirTab(harness) }
  @Test func dockedToolsMoveAndCloseWithTheirTab() async throws {
    try await EngineContract.dockedToolsMoveAndCloseWithTheirTab(harness)
  }

  // Rule 44 (#630)
  @Test func clearTakesOneKindOfOneSite() async throws {
    try await EngineContract.clearTakesOneKindOfOneSite(harness)
  }
  @Test func clearKeepsPrivateAndNormalDataApart() async throws {
    try await EngineContract.clearKeepsPrivateAndNormalDataApart(harness)
  }
  @Test func clearKeepsProfilesApart() async throws {
    try await EngineContract.clearKeepsProfilesApart(harness)
  }
  @Test func clearDoesNotReloadATabThatMovedOn() async throws {
    try await EngineContract.clearDoesNotReloadATabThatMovedOn(harness)
  }
  @Test func clearRefusesAPageThatIsNoWebsite() async throws {
    try await EngineContract.clearRefusesAPageThatIsNoWebsite(harness)
  }
  @Test func networkInspectorOpensTheTabsTools() async throws {
    try await EngineContract.networkInspectorOpensTheTabsTools(harness)
  }
  @Test func networkInspectorFollowsRefusedDocking() async throws {
    try await EngineContract.networkInspectorFollowsRefusedDocking(harness)
  }

  /// A harness without engine drivers reports rules 13, 14, 16 and 17's audible check as not applicable, never as passed.
  @Test func missingDriversAreNotApplicable() async throws {
    let bare = EngineHarness(makeEngine: harness.makeEngine, pageURL: harness.pageURL, settle: harness.settle,
                             retitle: harness.retitle, pagesOnTwoHosts: harness.pagesOnTwoHosts)
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.engineCreatedTabIsAnnounced(bare) }
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.uninstallRemovesTheExtensionFromEveryWindow(bare)
    }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.fullScreenIsReportedAndLeftOnce(bare) }
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.notificationClickIsTheShellsFirst(bare)
    }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.engineCloseIsTerminal(bare) }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.selectionIsReported(bare) }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.heldCloseKeepsTheTabUntilAnswered(bare) }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.skipUnloadHandlersNeverHolds(bare) }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.cancelledWindowCloseKeepsTheWindow(bare) }
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.aPageThatOnlyListensClosesWithoutAsking(bare)
    }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.audibleStateIsReported(bare) }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.pageImageFitsTheCaps(bare) }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.fullPageCaptureHoldsTheWholePage(bare) }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.dialogIsReportedAnsweredAndEndedOnce(bare) }
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.permissionIsReportedAnsweredAndEndedOnce(bare)
    }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.infobarIsReportedActedOnAndRemoved(bare) }
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.pagePromptIsReportedAnsweredAndEndedOnce(bare)
    }
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.extensionWindowCloseReportsExtension(bare)
    }
    await #expect(throws: ContractNotApplicable.self) {
      try await EngineContract.downloadIsReportedProgressesAndCompletes(bare)
    }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.dangerousDownloadIsHeldUntilDecided(bare) }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.dockedToolsFollowTheirTab(bare) }
    await #expect(throws: ContractNotApplicable.self) { try await EngineContract.clearTakesOneKindOfOneSite(bare) }
  }
}

@MainActor
struct InMemoryEngineTests {
  /// Refused tools are open all the time, also for who asks at the event that says they left the card (#996).
  @Test func refusedToolsStayOpenWhileTheyMove() {
    let engine = InMemoryEngine()
    let id = engine.createTab(url: URL(string: "arkt-test://page/A")!)
    engine.dockTools(of: id, .right)
    var open: [Bool] = []
    let observation = engine.observe { event in
      if event == .dockedToolsChanged(id) { open.append(engine.hasOpenTools(id)) }
    }
    engine.setDockingAllowed(false, in: id)
    #expect(open == [true])
    withExtendedLifetime(observation) {}
  }

  /// Rule 39 takes a rectangle that a zoomed tools page rounded, and none that leaves the tools no side (#996).
  @Test func thePagesPlaceMayBeAPointOff() {
    let size = CGSize(width: 900, height: 600)
    func fits(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ side: DockedToolsSide) -> Bool {
      EngineContract.leavesTheToolsTheirSide(CGRect(x: x, y: y, width: width, height: height), of: size, at: side)
    }
    #expect(fits(1, 0, 600, 601, .right) && fits(300, 0, 599, 600, .left) && fits(0, 1, 901, 400, .bottom))
    #expect(!fits(0, 0, 900, 600, .right) && !fits(0, 0, 900, 600, .left) && !fits(0, 0, 900, 600, .bottom))
    #expect(!fits(2, 0, 600, 600, .right) && !fits(300, 0, 598, 600, .left) && !fits(0, 0, 903, 400, .bottom))
    #expect(!fits(0, 0, 0, 600, .right))
  }

  @Test func reloadEmitsOnlyWhenLoadingStarts() {
    let engine = InMemoryEngine()
    let id = engine.createTab(url: URL(string: "arkt-test://page/A")!)
    let recorder = EventRecorder(engine)
    engine.reload(id)
    #expect(recorder.events.isEmpty, "reload while loading must not emit")
    engine.finishLoad(id, title: "A")
    let mark = recorder.events.count
    engine.reload(id)
    #expect(Array(recorder.events.dropFirst(mark)) == [.loadingChanged(id, isLoading: true)])
  }

  @Test func newNavigationDropsForwardHistory() {
    let engine = InMemoryEngine()
    let (a, b, c) = (URL(string: "arkt-test://page/A")!, URL(string: "arkt-test://page/B")!,
                     URL(string: "arkt-test://page/C")!)
    let id = engine.createTab(url: a)
    engine.navigate(id, to: b)
    engine.goBack(id)
    #expect(engine.snapshot(of: id)?.url == a)
    engine.navigate(id, to: c)
    let recorder = EventRecorder(engine)
    engine.goForward(id)
    #expect(recorder.events.isEmpty, "forward after a new navigation must be a no-op")
    engine.goBack(id)
    #expect(engine.snapshot(of: id)?.url == a)
  }

  /// Like a reload: the history is left as it was, so Back finds no duplicate and Forward still works.
  @Test func navigatingToTheCurrentURLLeavesTheHistoryAlone() {
    let engine = InMemoryEngine()
    let (a, b) = (URL(string: "arkt-test://page/A")!, URL(string: "arkt-test://page/B")!)
    let id = engine.createTab(url: a)
    engine.navigate(id, to: b)
    engine.goBack(id)
    engine.navigate(id, to: a)
    #expect(engine.snapshot(of: id)?.url == a)
    let recorder = EventRecorder(engine)
    engine.goBack(id)
    #expect(recorder.events.isEmpty, "no back entry for the URL the tab already shows")
    engine.goForward(id)
    #expect(engine.snapshot(of: id)?.url == b, "the forward entry survives")
    engine.goBack(id)
    #expect(engine.snapshot(of: id)?.url == a)
  }

  /// `.historyChanged` only when availability changes: a third page or a same-URL navigation emits none.
  @Test func historyChangedOnlyWhenAvailabilityChanges() {
    let engine = InMemoryEngine()
    let (a, b, c) = (URL(string: "arkt-test://page/A")!, URL(string: "arkt-test://page/B")!,
                     URL(string: "arkt-test://page/C")!)
    let id = engine.createTab(url: a)
    let recorder = EventRecorder(engine)
    let history = { recorder.events(for: id).filter { if case .historyChanged = $0 { return true }; return false } }
    engine.navigate(id, to: b)
    #expect(history() == [.historyChanged(id, canGoBack: true, canGoForward: false)])
    engine.navigate(id, to: c)
    engine.navigate(id, to: c)
    #expect(history().count == 1, "Back was already available")
    engine.goBack(id)
    engine.goBack(id)
    #expect(history().last == .historyChanged(id, canGoBack: false, canGoForward: true))
    #expect(engine.snapshot(of: id)?.canGoBack == false && engine.snapshot(of: id)?.canGoForward == true)
  }

  @Test func sameHostNavigationKeepsFavicon() {
    let engine = InMemoryEngine()
    let id = engine.createTab(url: URL(string: "arkt-test://alpha.test/A")!)
    engine.finishLoad(id, title: "A", favicon: Data([1]))
    let recorder = EventRecorder(engine)
    engine.navigate(id, to: URL(string: "arkt-test://alpha.test/B")!)
    #expect(!recorder.events.contains(.faviconChanged(id, nil)))
    #expect(engine.snapshot(of: id)?.faviconData == Data([1]))
  }
}
