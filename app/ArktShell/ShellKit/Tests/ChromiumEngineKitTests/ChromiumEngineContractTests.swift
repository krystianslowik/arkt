import Foundation
import EngineAPI
import EngineAPITestSupport
import Testing
@testable import ChromiumEngineKit

/// How the scripted facade orders a load's events.
enum FacadeScript: String, CaseIterable, Sendable {
  /// Chromium's usual order: title, favicon clear, load end.
  case chromiumOrder
  /// The title and the favicon clear recorded after the load end, in the same batch (Risk 2).
  case titleAfterLoadEnd
}

/// The shared contract against `ChromiumEngine` over the scripted facade, in plain `swift test` (no Chromium). Every
/// harness driver of a rule it runs is present, so no rule is reported as not applicable.
/// Rule 28 waits for #631, rule 29 for #646, rule 30 for #637, rule 31 for #122, rule 32 for #616, rule 33 for
/// #613, rule 34 for #568, rule 35 for #639, rule 36 for #645, rule 37 for #612, rule 38 for #627, rule 39 for
/// #996, rules 41 and 42 for #101, rule 43 for #629, rule 44 for #630, rule 45 for #117.
@MainActor
struct ChromiumEngineContractTests {
  @Test(arguments: ContractCheck.chromiumChecks, FacadeScript.allCases)
  func contract(_ check: ContractCheck, _ script: FacadeScript) async throws {
    let harness = ScriptedHarness.make { facade in facade.titleAfterLoadEnd = script == .titleAfterLoadEnd }
    try await check.run(harness)
  }

  /// The drivers are all present: a rule that needs one never throws `ContractNotApplicable`.
  @Test func everyDriverIsPresent() {
    let harness = ScriptedHarness.make()
    #expect(harness.engineCreateTab != nil && harness.engineCloseTab != nil && harness.engineActivate != nil)
    #expect(harness.holdClose != nil && harness.answerDialog != nil)
    #expect(harness.makeAudible != nil && harness.engineCloseWindow != nil && harness.showPage != nil)
    #expect(harness.findPage != nil && harness.selectedText != nil)
    #expect(harness.hoverLink != nil && harness.leaveLink != nil)
    #expect(harness.downloads != nil && harness.crashTab != nil && harness.removableExtension != nil)
  }

  /// The list names every public check of `EngineContract` (read from its sources), so a new rule cannot be left out.
  @Test func everyContractCheckIsListed() throws {
    let support = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appending(path: "../../Sources/EngineAPITestSupport").standardizedFileURL
    let files = try FileManager.default.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.hasPrefix("EngineContract") }
    var names: Set<String> = []
    for file in files {
      let source = try String(contentsOf: file, encoding: .utf8)
      for match in source.matches(of: #/public static func (\w+)\(_ h: EngineHarness\)/#) {
        names.insert(String(match.output.1))
      }
    }
    #expect(names.count == 109)
    #expect(names == Set(ContractCheck.allCases.map(\.rawValue)))
    #expect(Set(ContractCheck.allCases.map(\.rule)) == Set(1...45))
    #expect(Set(ContractCheck.chromiumChecks.map(\.rule)) == Set(1...27))
    // Rule 28: Chromium's browsing history is not in the engine yet (#631).
    // Rule 29: full page captures join with #646.
    // Rule 30: clearing browsing data joins with #637.
    // Rule 31: page prompts join with #122.
    // Rule 32: the engine's own preferences join with #616.
    // Rule 33: full screen joins with #613.
    // Rule 34: the page's selection joins with #568.
    // Rule 35: bookmarks by text join with #639.
    // Rule 36: Boosts join with #645.
    // Rule 37: it cannot open a tab with a saved list (#612).
    // Rule 38: web notifications join with #627.
    // Rule 39: docked Developer Tools join with #996.
    // Rule 40: what became of a page's shortcuts joins with #441.
    // Rules 41 and 42: other profiles join with #101.
    // Rule 43: a site's permissions without a tab join with the engine half of #629.
    // Rule 44: the developer commands on a site join with #630.
    // Rule 45: what a page uses and plays joins with #117.
    // Rule 16: whether a close may ask joins with the facade's answer; the rest of the rule runs.
    #expect(ContractCheck.chromiumDeferred.filter { $0.check.rule == 16 }.map(\.check)
      == [.aPageThatOnlyListensClosesWithoutAsking])
    #expect(Set(ContractCheck.chromiumDeferred.map(\.check.rule))
      == [16, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 557 }.map(\.check)
      == [.privatePagesNeverReachTheHistory, .clearKeepsPrivateAndNormalDataApart])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 122 }.allSatisfy { $0.check.rule == 31 })
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 568 }.map(\.check) == [.selectionIsReported])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 441 }.map(\.check) == [.pageShortcutIsReportedOnce])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 613 }.map(\.check)
      == [.fullScreenIsReportedAndLeftOnce])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 639 }.map(\.check)
      == [.bookmarksAreFoundByWordStarts, .bookmarksNameTheirFoldersAndKeepTheLimit,
          .bookmarksStayInTheirProfile])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 627 }.map(\.check)
      == [.notificationNamesItsSiteAndLeavesOnce, .notificationClickIsTheShellsFirst, .notificationKeepsItsPrivateMark])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 645 }.map(\.check)
      == [.boostsNameTheSiteOfAPage, .noBoostInAWindowAnExcludedOneOpens, .pickingEndsOnceWithItsPage])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 629 }.map(\.check)
      == [.siteChangesWithoutATab, .siteResetWithoutATabLeavesTheList, .anyChoiceEndsAPause,
          .autoPictureInPictureWithoutATab])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 616 }.map(\.check)
      == [.cookieBlockingIsReadBackAndResetForgetsTheChoice, .safeBrowsingIsReadBackAndResetForgetsTheChoice,
          .defaultPermissionsAreReadBackAndRefuseAllow])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 996 }.map(\.check)
      == [.dockedToolsFollowTheirTab, .dockedToolsMoveAndCloseWithTheirTab])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 101 }.map(\.check)
      == [.profileIsDeletedOnceItsWindowsAreClosed, .downloadNamesTheProfileOfItsPage,
          .historyOfAProfileIsThereWhileItIsOpen, .visitIsListedOnlyInItsProfile,
          .extensionsAreThoseOfTheirProfile, .sitePermissionsAreThoseOfTheirProfile])
    #expect(ContractCheck.chromiumDeferred.filter { $0.issue == 637 }.map(\.check)
      == [.clearingRemovesOnlyTheKindsAsked])
  }
}
