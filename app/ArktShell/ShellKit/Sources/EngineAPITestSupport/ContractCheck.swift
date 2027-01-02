import EngineAPI

/// Every check of the shared engine contract (rules 1-45), so the XCTest and Swift Testing suites
/// and the in-app runner (W3-9) run the same list. `ChromiumEngineContractTests.everyContractCheckIsListed` keeps it
/// complete.
public enum ContractCheck: String, CaseIterable, Sendable {
  // Rules 1-10
  case createdTabIsListedAndAnnounced, navigateReportsURLLoadingAndTitle, titleChangedAfterLoadIsReported
  case contentViewIsStable, closeIsTerminal, closeInsideObserverKeepsOrder, cancelledObservationStopsDelivery
  case droppedObservationStopsDelivery, tabIDsKeepCreationOrder, hostChangeClearsFavicon, historyMovesBackAndForward
  case historyAvailabilityIsReported, historyEntriesAndOffsetNavigation, duplicateTabCopiesURLTitleAndHistory
  // Rules 11-16
  case windowIsListedAndAnnounced, closeWindowClosesItsTabsThenReportsWindowClosed, hostCloseRequestClosesTheWindow
  case emptiedWindowReportsLastTabClosed, extensionWindowCloseReportsExtension
  case activationIsOneTabPerWindow, engineCreatedTabIsAnnounced, engineCloseIsTerminal
  case windowlessCreateTabLandsInMostRecentlyActiveWindow, heldCloseKeepsTheTabUntilAnswered
  case skipUnloadHandlersNeverHolds, cancelledWindowCloseKeepsTheWindow, aPageThatOnlyListensClosesWithoutAsking
  // Rule 17
  case muteIsReportedOnce, audibleStateIsReported
  // Rule 18
  case pageImageFitsTheCaps, pageImageOfAClosedTabIsNil
  // Rule 19
  case dialogIsReportedAnsweredAndEndedOnce, pendingDialogEndsBeforeItsTabCloses, hiddenTabEndsItsConfirmAndPrompt
  // Rule 20
  case permissionIsReportedAnsweredAndEndedOnce, pendingPermissionEndsBeforeItsTabCloses, navigationEndsItsPermission
  case hiddenTabEndsItsPermissionAndAsksAgain
  // Rule 21
  case infobarIsReportedActedOnAndRemoved, infobarsStayWithTheirTabWhileHidden, pendingInfobarsEndBeforeTheirTabCloses
  // Rule 22
  case findCountsMatchesAndMovesTheOrdinal, stopFindingKeepsClearsOrActivatesTheMatch
  // Rule 23
  case hoveredLinkReportsItsTargetURL
  // Rule 24
  case downloadIsReportedProgressesAndCompletes, cancelEndsAnActiveDownloadOnce
  case removeForgetsADownloadAndKeepsItsFile, pauseHoldsTheBytesUntilResume
  case interruptedDownloadRetriesAndReplacesItsRow, dangerousDownloadIsHeldUntilDecided
  case savePreferenceDecidesTheFolder
  // Rule 25 (#576)
  case zoomStepIsReportedOnceAndNothingAtTheEnds, crashedTabStaysListed, reloadRecoversACrashedTabOnce
  // Rule 26 (#582)
  case pageInfoNamesTheSiteItShows, permissionChangeIsReadBackAndResetRestoresTheDefault
  case permissionChangeRaisesTheReloadInfobarOnce
  // Rule 27 (#721)
  case uninstallRemovesTheExtensionFromEveryWindow
  // Rule 28 (#631)
  case loadedPagesAreListedNewestFirst, privatePagesNeverReachTheHistory, deletingTakesOnlyWhatWasNamed
  case deletingLeavesWhatCameAfterTheList, titlesAreFoundByPlainLetters
  case aRedirectIsNeitherListedNorNamed
  // Rule 29 (#646)
  case fullPageCaptureHoldsTheWholePage, stoppedFullPageCaptureGivesNothing
  // Rule 30 (#637)
  case clearingRemovesOnlyTheKindsAsked
  // Rule 31 (#122)
  case pagePromptIsReportedAnsweredAndEndedOnce, pendingPagePromptEndsBeforeItsTabCloses
  case navigationEndsItsPagePrompts
  // Rule 32 (#616, #629)
  case cookieBlockingIsReadBackAndResetForgetsTheChoice, safeBrowsingIsReadBackAndResetForgetsTheChoice
  case defaultPermissionsAreReadBackAndRefuseAllow
  // Rule 33 (#613, #626)
  case fullScreenIsReportedAndLeftOnce
  // Rule 34 (#568)
  case selectionIsReported
  // Rule 35 (#639)
  case bookmarksAreFoundByWordStarts, bookmarksNameTheirFoldersAndKeepTheLimit, bookmarksStayInTheirProfile
  // Rule 36 (#645)
  case boostsNameTheSiteOfAPage, noBoostInAWindowAnExcludedOneOpens, pickingEndsOnceWithItsPage
  // Rule 37 (#612)
  case aTabOpensWithItsSavedList, aListWithoutACurrentEntryOpensNoTab
  // Rule 38 (#627)
  case notificationNamesItsSiteAndLeavesOnce, notificationClickIsTheShellsFirst, notificationKeepsItsPrivateMark
  // Rule 39 (#996)
  case dockedToolsFollowTheirTab, dockedToolsMoveAndCloseWithTheirTab
  // Rule 40 (#441)
  case pageShortcutIsReportedOnce
  // Rule 41 (#101, #611)
  case profileIsDeletedOnceItsWindowsAreClosed, downloadNamesTheProfileOfItsPage
  // Rule 42 (#101, #631)
  case historyOfAProfileIsThereWhileItIsOpen, visitIsListedOnlyInItsProfile
  case extensionsAreThoseOfTheirProfile, sitePermissionsAreThoseOfTheirProfile
  // Rule 43 (#629)
  case siteChangesWithoutATab, siteResetWithoutATabLeavesTheList, anyChoiceEndsAPause, autoPictureInPictureWithoutATab
  // Rule 44 (#630)
  case clearTakesOneKindOfOneSite, clearKeepsPrivateAndNormalDataApart, clearKeepsProfilesApart
  case clearDoesNotReloadATabThatMovedOn, clearRefusesAPageThatIsNoWebsite
  case networkInspectorOpensTheTabsTools, networkInspectorFollowsRefusedDocking
  // Rule 45 (#117)
  case mediaUseIsReportedOnce, aNewDocumentUsesAndPlaysNothing, playerFollowsItsCommands

  /// The rules the Chromium engine does not run yet, each with the issue that adds it here.
  public static let chromiumDeferredRules: [Int: Int] = [
    28: 631, 29: 646, 30: 637, 31: 122, 32: 616, 33: 613, 34: 568, 35: 639, 36: 645, 37: 612, 38: 627, 39: 996, 40: 441,
    41: 101, 42: 101, 43: 629, 44: 630, 45: 117,
  ]
  /// Single checks it does not run yet, whatever their rule. The private page: until Incognito windows have a profile
  /// of their own (#557) and the pages of Blank windows, which stay on the normal one, are kept out of its history.
  /// Clearing a private window's data waits for that profile too. The facade cannot tell yet whether a close may ask.
  static let chromiumDeferredChecks: [ContractCheck: Int] = [.privatePagesNeverReachTheHistory: 557,
                                                             .clearKeepsPrivateAndNormalDataApart: 557,
                                                             .aPageThatOnlyListensClosesWithoutAsking: 1322]

  private var chromiumIssue: Int? { Self.chromiumDeferredChecks[self] ?? Self.chromiumDeferredRules[rule] }

  /// The checks the Chromium engine runs: all that are not deferred.
  public static var chromiumChecks: [ContractCheck] { allCases.filter { $0.chromiumIssue == nil } }

  /// The checks the Chromium engine does not run yet, and the issue each waits for.
  public static var chromiumDeferred: [(check: ContractCheck, issue: Int)] {
    allCases.compactMap { check in check.chromiumIssue.map { (check, $0) } }
  }

  /// The contract rule (1-45) the check belongs to, as numbered in `EngineContract`'s documentation.
  public var rule: Int {
    switch self {
    case .createdTabIsListedAndAnnounced, .tabIDsKeepCreationOrder: 1
    case .navigateReportsURLLoadingAndTitle, .titleChangedAfterLoadIsReported: 2
    case .contentViewIsStable: 3
    case .closeIsTerminal, .closeInsideObserverKeepsOrder: 4
    case .cancelledObservationStopsDelivery, .droppedObservationStopsDelivery: 5
    case .hostChangeClearsFavicon: 6
    case .historyMovesBackAndForward: 7
    case .historyAvailabilityIsReported: 8
    case .historyEntriesAndOffsetNavigation: 9
    case .duplicateTabCopiesURLTitleAndHistory: 10
    case .windowIsListedAndAnnounced, .closeWindowClosesItsTabsThenReportsWindowClosed,
         .hostCloseRequestClosesTheWindow, .emptiedWindowReportsLastTabClosed,
         .extensionWindowCloseReportsExtension: 11
    case .activationIsOneTabPerWindow: 12
    case .engineCreatedTabIsAnnounced: 13
    case .engineCloseIsTerminal: 14
    case .windowlessCreateTabLandsInMostRecentlyActiveWindow: 15
    case .heldCloseKeepsTheTabUntilAnswered, .skipUnloadHandlersNeverHolds, .cancelledWindowCloseKeepsTheWindow,
         .aPageThatOnlyListensClosesWithoutAsking: 16
    case .muteIsReportedOnce, .audibleStateIsReported: 17
    case .pageImageFitsTheCaps, .pageImageOfAClosedTabIsNil: 18
    case .dialogIsReportedAnsweredAndEndedOnce, .pendingDialogEndsBeforeItsTabCloses,
         .hiddenTabEndsItsConfirmAndPrompt: 19
    case .permissionIsReportedAnsweredAndEndedOnce, .pendingPermissionEndsBeforeItsTabCloses,
         .navigationEndsItsPermission, .hiddenTabEndsItsPermissionAndAsksAgain: 20
    case .infobarIsReportedActedOnAndRemoved, .infobarsStayWithTheirTabWhileHidden,
         .pendingInfobarsEndBeforeTheirTabCloses: 21
    case .findCountsMatchesAndMovesTheOrdinal, .stopFindingKeepsClearsOrActivatesTheMatch: 22
    case .hoveredLinkReportsItsTargetURL: 23
    case .downloadIsReportedProgressesAndCompletes, .cancelEndsAnActiveDownloadOnce,
         .removeForgetsADownloadAndKeepsItsFile, .pauseHoldsTheBytesUntilResume,
         .interruptedDownloadRetriesAndReplacesItsRow, .dangerousDownloadIsHeldUntilDecided,
         .savePreferenceDecidesTheFolder: 24
    case .zoomStepIsReportedOnceAndNothingAtTheEnds, .crashedTabStaysListed, .reloadRecoversACrashedTabOnce: 25
    case .pageInfoNamesTheSiteItShows, .permissionChangeIsReadBackAndResetRestoresTheDefault,
         .permissionChangeRaisesTheReloadInfobarOnce: 26
    case .uninstallRemovesTheExtensionFromEveryWindow: 27
    case .loadedPagesAreListedNewestFirst, .privatePagesNeverReachTheHistory, .deletingTakesOnlyWhatWasNamed,
         .deletingLeavesWhatCameAfterTheList, .titlesAreFoundByPlainLetters,
         .aRedirectIsNeitherListedNorNamed: 28
    case .fullPageCaptureHoldsTheWholePage, .stoppedFullPageCaptureGivesNothing: 29
    case .clearingRemovesOnlyTheKindsAsked: 30
    case .pagePromptIsReportedAnsweredAndEndedOnce, .pendingPagePromptEndsBeforeItsTabCloses,
         .navigationEndsItsPagePrompts: 31
    case .cookieBlockingIsReadBackAndResetForgetsTheChoice, .safeBrowsingIsReadBackAndResetForgetsTheChoice,
         .defaultPermissionsAreReadBackAndRefuseAllow: 32
    case .fullScreenIsReportedAndLeftOnce: 33
    case .selectionIsReported: 34
    case .bookmarksAreFoundByWordStarts, .bookmarksNameTheirFoldersAndKeepTheLimit,
         .bookmarksStayInTheirProfile: 35
    case .boostsNameTheSiteOfAPage, .noBoostInAWindowAnExcludedOneOpens, .pickingEndsOnceWithItsPage: 36
    case .aTabOpensWithItsSavedList, .aListWithoutACurrentEntryOpensNoTab: 37
    case .notificationNamesItsSiteAndLeavesOnce, .notificationClickIsTheShellsFirst,
         .notificationKeepsItsPrivateMark: 38
    case .dockedToolsFollowTheirTab, .dockedToolsMoveAndCloseWithTheirTab: 39
    case .pageShortcutIsReportedOnce: 40
    case .profileIsDeletedOnceItsWindowsAreClosed, .downloadNamesTheProfileOfItsPage: 41
    case .historyOfAProfileIsThereWhileItIsOpen, .visitIsListedOnlyInItsProfile, .extensionsAreThoseOfTheirProfile,
         .sitePermissionsAreThoseOfTheirProfile: 42
    case .siteChangesWithoutATab, .siteResetWithoutATabLeavesTheList, .anyChoiceEndsAPause,
         .autoPictureInPictureWithoutATab: 43
    case .clearTakesOneKindOfOneSite, .clearKeepsPrivateAndNormalDataApart, .clearKeepsProfilesApart,
         .clearDoesNotReloadATabThatMovedOn, .clearRefusesAPageThatIsNoWebsite, .networkInspectorOpensTheTabsTools,
         .networkInspectorFollowsRefusedDocking: 44
    case .mediaUseIsReportedOnce, .aNewDocumentUsesAndPlaysNothing, .playerFollowsItsCommands: 45
    }
  }

  @MainActor
  public func run(_ h: EngineHarness) async throws {
    switch self {
    case .createdTabIsListedAndAnnounced: try await EngineContract.createdTabIsListedAndAnnounced(h)
    case .navigateReportsURLLoadingAndTitle: try await EngineContract.navigateReportsURLLoadingAndTitle(h)
    case .titleChangedAfterLoadIsReported: try await EngineContract.titleChangedAfterLoadIsReported(h)
    case .contentViewIsStable: try await EngineContract.contentViewIsStable(h)
    case .closeIsTerminal: try await EngineContract.closeIsTerminal(h)
    case .closeInsideObserverKeepsOrder: try await EngineContract.closeInsideObserverKeepsOrder(h)
    case .cancelledObservationStopsDelivery: try await EngineContract.cancelledObservationStopsDelivery(h)
    case .droppedObservationStopsDelivery: try await EngineContract.droppedObservationStopsDelivery(h)
    case .tabIDsKeepCreationOrder: try await EngineContract.tabIDsKeepCreationOrder(h)
    case .hostChangeClearsFavicon: try await EngineContract.hostChangeClearsFavicon(h)
    case .historyMovesBackAndForward: try await EngineContract.historyMovesBackAndForward(h)
    case .historyAvailabilityIsReported: try await EngineContract.historyAvailabilityIsReported(h)
    case .historyEntriesAndOffsetNavigation: try await EngineContract.historyEntriesAndOffsetNavigation(h)
    case .duplicateTabCopiesURLTitleAndHistory: try await EngineContract.duplicateTabCopiesURLTitleAndHistory(h)
    case .windowIsListedAndAnnounced: try await EngineContract.windowIsListedAndAnnounced(h)
    case .closeWindowClosesItsTabsThenReportsWindowClosed:
      try await EngineContract.closeWindowClosesItsTabsThenReportsWindowClosed(h)
    case .hostCloseRequestClosesTheWindow: try await EngineContract.hostCloseRequestClosesTheWindow(h)
    case .emptiedWindowReportsLastTabClosed: try await EngineContract.emptiedWindowReportsLastTabClosed(h)
    case .extensionWindowCloseReportsExtension: try await EngineContract.extensionWindowCloseReportsExtension(h)
    case .activationIsOneTabPerWindow: try await EngineContract.activationIsOneTabPerWindow(h)
    case .engineCreatedTabIsAnnounced: try await EngineContract.engineCreatedTabIsAnnounced(h)
    case .engineCloseIsTerminal: try await EngineContract.engineCloseIsTerminal(h)
    case .windowlessCreateTabLandsInMostRecentlyActiveWindow:
      try await EngineContract.windowlessCreateTabLandsInMostRecentlyActiveWindow(h)
    case .heldCloseKeepsTheTabUntilAnswered: try await EngineContract.heldCloseKeepsTheTabUntilAnswered(h)
    case .skipUnloadHandlersNeverHolds: try await EngineContract.skipUnloadHandlersNeverHolds(h)
    case .cancelledWindowCloseKeepsTheWindow: try await EngineContract.cancelledWindowCloseKeepsTheWindow(h)
    case .aPageThatOnlyListensClosesWithoutAsking: try await EngineContract.aPageThatOnlyListensClosesWithoutAsking(h)
    case .muteIsReportedOnce: try await EngineContract.muteIsReportedOnce(h)
    case .audibleStateIsReported: try await EngineContract.audibleStateIsReported(h)
    case .pageImageFitsTheCaps: try await EngineContract.pageImageFitsTheCaps(h)
    case .pageImageOfAClosedTabIsNil: try await EngineContract.pageImageOfAClosedTabIsNil(h)
    case .dialogIsReportedAnsweredAndEndedOnce: try await EngineContract.dialogIsReportedAnsweredAndEndedOnce(h)
    case .pendingDialogEndsBeforeItsTabCloses: try await EngineContract.pendingDialogEndsBeforeItsTabCloses(h)
    case .hiddenTabEndsItsConfirmAndPrompt: try await EngineContract.hiddenTabEndsItsConfirmAndPrompt(h)
    case .permissionIsReportedAnsweredAndEndedOnce:
      try await EngineContract.permissionIsReportedAnsweredAndEndedOnce(h)
    case .pendingPermissionEndsBeforeItsTabCloses: try await EngineContract.pendingPermissionEndsBeforeItsTabCloses(h)
    case .navigationEndsItsPermission: try await EngineContract.navigationEndsItsPermission(h)
    case .hiddenTabEndsItsPermissionAndAsksAgain: try await EngineContract.hiddenTabEndsItsPermissionAndAsksAgain(h)
    case .infobarIsReportedActedOnAndRemoved: try await EngineContract.infobarIsReportedActedOnAndRemoved(h)
    case .infobarsStayWithTheirTabWhileHidden: try await EngineContract.infobarsStayWithTheirTabWhileHidden(h)
    case .pendingInfobarsEndBeforeTheirTabCloses: try await EngineContract.pendingInfobarsEndBeforeTheirTabCloses(h)
    case .findCountsMatchesAndMovesTheOrdinal: try await EngineContract.findCountsMatchesAndMovesTheOrdinal(h)
    case .stopFindingKeepsClearsOrActivatesTheMatch:
      try await EngineContract.stopFindingKeepsClearsOrActivatesTheMatch(h)
    case .hoveredLinkReportsItsTargetURL: try await EngineContract.hoveredLinkReportsItsTargetURL(h)
    case .downloadIsReportedProgressesAndCompletes:
      try await EngineContract.downloadIsReportedProgressesAndCompletes(h)
    case .cancelEndsAnActiveDownloadOnce: try await EngineContract.cancelEndsAnActiveDownloadOnce(h)
    case .removeForgetsADownloadAndKeepsItsFile: try await EngineContract.removeForgetsADownloadAndKeepsItsFile(h)
    case .pauseHoldsTheBytesUntilResume: try await EngineContract.pauseHoldsTheBytesUntilResume(h)
    case .interruptedDownloadRetriesAndReplacesItsRow:
      try await EngineContract.interruptedDownloadRetriesAndReplacesItsRow(h)
    case .dangerousDownloadIsHeldUntilDecided: try await EngineContract.dangerousDownloadIsHeldUntilDecided(h)
    case .savePreferenceDecidesTheFolder: try await EngineContract.savePreferenceDecidesTheFolder(h)
    case .zoomStepIsReportedOnceAndNothingAtTheEnds:
      try await EngineContract.zoomStepIsReportedOnceAndNothingAtTheEnds(h)
    case .crashedTabStaysListed: try await EngineContract.crashedTabStaysListed(h)
    case .reloadRecoversACrashedTabOnce: try await EngineContract.reloadRecoversACrashedTabOnce(h)
    case .pageInfoNamesTheSiteItShows: try await EngineContract.pageInfoNamesTheSiteItShows(h)
    case .permissionChangeIsReadBackAndResetRestoresTheDefault:
      try await EngineContract.permissionChangeIsReadBackAndResetRestoresTheDefault(h)
    case .permissionChangeRaisesTheReloadInfobarOnce:
      try await EngineContract.permissionChangeRaisesTheReloadInfobarOnce(h)
    case .uninstallRemovesTheExtensionFromEveryWindow:
      try await EngineContract.uninstallRemovesTheExtensionFromEveryWindow(h)
    case .loadedPagesAreListedNewestFirst: try await EngineContract.loadedPagesAreListedNewestFirst(h)
    case .privatePagesNeverReachTheHistory: try await EngineContract.privatePagesNeverReachTheHistory(h)
    case .deletingTakesOnlyWhatWasNamed: try await EngineContract.deletingTakesOnlyWhatWasNamed(h)
    case .deletingLeavesWhatCameAfterTheList: try await EngineContract.deletingLeavesWhatCameAfterTheList(h)
    case .titlesAreFoundByPlainLetters: try await EngineContract.titlesAreFoundByPlainLetters(h)
    case .aRedirectIsNeitherListedNorNamed: try await EngineContract.aRedirectIsNeitherListedNorNamed(h)
    case .fullPageCaptureHoldsTheWholePage: try await EngineContract.fullPageCaptureHoldsTheWholePage(h)
    case .stoppedFullPageCaptureGivesNothing: try await EngineContract.stoppedFullPageCaptureGivesNothing(h)
    case .clearingRemovesOnlyTheKindsAsked: try await EngineContract.clearingRemovesOnlyTheKindsAsked(h)
    case .pagePromptIsReportedAnsweredAndEndedOnce:
      try await EngineContract.pagePromptIsReportedAnsweredAndEndedOnce(h)
    case .pendingPagePromptEndsBeforeItsTabCloses:
      try await EngineContract.pendingPagePromptEndsBeforeItsTabCloses(h)
    case .navigationEndsItsPagePrompts: try await EngineContract.navigationEndsItsPagePrompts(h)
    case .cookieBlockingIsReadBackAndResetForgetsTheChoice:
      try await EngineContract.cookieBlockingIsReadBackAndResetForgetsTheChoice(h)
    case .safeBrowsingIsReadBackAndResetForgetsTheChoice:
      try await EngineContract.safeBrowsingIsReadBackAndResetForgetsTheChoice(h)
    case .defaultPermissionsAreReadBackAndRefuseAllow:
      try await EngineContract.defaultPermissionsAreReadBackAndRefuseAllow(h)
    case .fullScreenIsReportedAndLeftOnce: try await EngineContract.fullScreenIsReportedAndLeftOnce(h)
    case .selectionIsReported: try await EngineContract.selectionIsReported(h)
    case .bookmarksAreFoundByWordStarts: try await EngineContract.bookmarksAreFoundByWordStarts(h)
    case .bookmarksNameTheirFoldersAndKeepTheLimit:
      try await EngineContract.bookmarksNameTheirFoldersAndKeepTheLimit(h)
    case .bookmarksStayInTheirProfile: try await EngineContract.bookmarksStayInTheirProfile(h)
    case .boostsNameTheSiteOfAPage: try await EngineContract.boostsNameTheSiteOfAPage(h)
    case .noBoostInAWindowAnExcludedOneOpens: try await EngineContract.noBoostInAWindowAnExcludedOneOpens(h)
    case .pickingEndsOnceWithItsPage: try await EngineContract.pickingEndsOnceWithItsPage(h)
    case .aTabOpensWithItsSavedList: try await EngineContract.aTabOpensWithItsSavedList(h)
    case .aListWithoutACurrentEntryOpensNoTab: try await EngineContract.aListWithoutACurrentEntryOpensNoTab(h)
    case .notificationNamesItsSiteAndLeavesOnce:
      try await EngineContract.notificationNamesItsSiteAndLeavesOnce(h)
    case .notificationClickIsTheShellsFirst: try await EngineContract.notificationClickIsTheShellsFirst(h)
    case .notificationKeepsItsPrivateMark: try await EngineContract.notificationKeepsItsPrivateMark(h)
    case .dockedToolsFollowTheirTab: try await EngineContract.dockedToolsFollowTheirTab(h)
    case .dockedToolsMoveAndCloseWithTheirTab: try await EngineContract.dockedToolsMoveAndCloseWithTheirTab(h)
    case .pageShortcutIsReportedOnce: try await EngineContract.pageShortcutIsReportedOnce(h)
    case .profileIsDeletedOnceItsWindowsAreClosed:
      try await EngineContract.profileIsDeletedOnceItsWindowsAreClosed(h)
    case .downloadNamesTheProfileOfItsPage: try await EngineContract.downloadNamesTheProfileOfItsPage(h)
    case .historyOfAProfileIsThereWhileItIsOpen:
      try await EngineContract.historyOfAProfileIsThereWhileItIsOpen(h)
    case .visitIsListedOnlyInItsProfile: try await EngineContract.visitIsListedOnlyInItsProfile(h)
    case .extensionsAreThoseOfTheirProfile: try await EngineContract.extensionsAreThoseOfTheirProfile(h)
    case .sitePermissionsAreThoseOfTheirProfile: try await EngineContract.sitePermissionsAreThoseOfTheirProfile(h)
    case .siteChangesWithoutATab: try await EngineContract.siteChangesWithoutATab(h)
    case .siteResetWithoutATabLeavesTheList: try await EngineContract.siteResetWithoutATabLeavesTheList(h)
    case .anyChoiceEndsAPause: try await EngineContract.anyChoiceEndsAPause(h)
    case .autoPictureInPictureWithoutATab: try await EngineContract.autoPictureInPictureWithoutATab(h)
    case .clearTakesOneKindOfOneSite: try await EngineContract.clearTakesOneKindOfOneSite(h)
    case .clearKeepsPrivateAndNormalDataApart: try await EngineContract.clearKeepsPrivateAndNormalDataApart(h)
    case .clearKeepsProfilesApart: try await EngineContract.clearKeepsProfilesApart(h)
    case .clearDoesNotReloadATabThatMovedOn: try await EngineContract.clearDoesNotReloadATabThatMovedOn(h)
    case .clearRefusesAPageThatIsNoWebsite: try await EngineContract.clearRefusesAPageThatIsNoWebsite(h)
    case .networkInspectorOpensTheTabsTools: try await EngineContract.networkInspectorOpensTheTabsTools(h)
    case .networkInspectorFollowsRefusedDocking: try await EngineContract.networkInspectorFollowsRefusedDocking(h)
    case .mediaUseIsReportedOnce: try await EngineContract.mediaUseIsReportedOnce(h)
    case .aNewDocumentUsesAndPlaysNothing: try await EngineContract.aNewDocumentUsesAndPlaysNothing(h)
    case .playerFollowsItsCommands: try await EngineContract.playerFollowsItsCommands(h)
    }
  }
}
