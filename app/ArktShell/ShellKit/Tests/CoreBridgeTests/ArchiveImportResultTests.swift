import Foundation
import ShellUI
import Testing
@testable import CoreBridge

/// The Archive in the import's result (#1020): the Spaces and tabs row counts the sidebar only, and the archived
/// items have a row of their own with both of their counts.
@MainActor
struct ArchiveImportResultTests {
  private typealias Rig = BrowserDataImportModelTests.Rig

  private static func result(archived: Int?, archiveSkipped: Int = 0) -> SpacesAndTabsResult {
    SpacesAndTabsResult(items: 9, skipped: 1, failed: false, importedSpaces: [UUID()], archived: archived,
                        archiveSkipped: archiveSkipped)
  }

  private func finished(_ rig: Rig) async -> Bool {
    rig.importer.finish(BrowserDataImportModelTests.summary([:]))
    return await settle { rig.state.phase == .result }
  }

  /// The synthetic files: 9 tabs and Favorites with 1 refused, 7 archived items with 3 refused. A second import adds
  /// nothing and reports the refused ones again.
  @Test func theFixturesSkippedItemsAreCountedWhereTheyBelong() async throws {
    let arc = try ArcFixtureFolder()
    let harness = ArcImportCoordinatorTests.Harness()
    for (items, archived) in [(9, 7), (0, 0)] {
      let outcome = try await harness.coordinator.run(arc.files)
      let result = SpacesAndTabsResult(outcome.summary, importedSpaces: outcome.importedSpaces)
      #expect(result == SpacesAndTabsResult(items: items, skipped: 1, failed: false,
                                            importedSpaces: outcome.importedSpaces, archived: archived,
                                            archiveSkipped: 3))
    }
  }

  @Test func theArchiveHasItsOwnRowInTheResultOnly() async throws {
    let rig = Rig()
    rig.spaces.result = Self.result(archived: 7, archiveSkipped: 3)
    let answer = await rig.reachConsent()
    #expect(!rig.state.groups.flatMap(\.rows).contains { $0.kind == .archive }, "nothing to choose")
    #expect(!rig.state.selection.contains(.archive))
    rig.model.beginImport()
    _ = await answer.value
    #expect(!rig.state.groups.flatMap(\.rows).contains { $0.kind == .archive }, "it comes with the sidebar part")
    #expect(await finished(rig))
    #expect(rig.state.rows[.spacesAndTabs] == .imported(count: 9, failed: 1))
    #expect(rig.state.rows[.archive] == .imported(count: 7, failed: 3))
    #expect(rig.state.groups.first?.rows.prefix(2).map(\.accessibilityLabel) == [
      "Spaces and tabs, 9, imported, 1 couldn't be imported", "Archive, 7, imported, 3 couldn't be imported",
    ])
    rig.model.finish()
    #expect(rig.outcomes.finished.first?.skippedSidebarItems == 4, "the first run's note counts everything refused")
  }

  /// No archive file, or one with nothing new and nothing refused: no row that says 0.
  @Test(arguments: [nil, 0] as [Int?])
  func anArchiveWithNothingToSayHasNoRow(archived: Int?) async {
    let rig = Rig()
    rig.spaces.result = Self.result(archived: archived)
    _ = await rig.reachProgress()
    #expect(await finished(rig))
    #expect(!rig.state.groups.flatMap(\.rows).contains { $0.kind == .archive })
  }

  /// An archive that cannot be read is told in its row. Retry would not run it again, so nothing offers it.
  @Test func anUnreadableArchiveIsToldWithoutRetry() async throws {
    let arc = try ArcFixtureFolder(archive: Data("not an archive".utf8))
    let outcome = try await ArcImportCoordinatorTests.Harness().coordinator.run(arc.files)
    let rig = Rig()
    rig.spaces.result = SpacesAndTabsResult(outcome.summary, importedSpaces: outcome.importedSpaces)
    _ = await rig.reachProgress([.spacesAndTabs])
    #expect(await finished(rig))
    #expect(rig.state.rows[.spacesAndTabs] == .imported(count: 9, failed: 1))
    let missed = try #require(rig.state.groups.last)
    #expect(missed.heading == "Not imported")
    #expect(missed.rows.map(\.kind) == [.archive])
    #expect(missed.rows.first?.detail == "Couldn't be read or saved")
    #expect(missed.rows.first?.accessibilityLabel == "Archive, not imported, couldn't be read or saved")
    #expect(missed.notice == nil)
    #expect(rig.state.primaryButton?.action == .done)
    #expect(rig.state.subtitle == "Most of it came over.")
  }

  // MARK: The first run's note

  private static let most = "Most of it came over. Your other browser stays as it is."

  /// The title and note after the result, from what the finished flow reports.
  private func note(_ archive: SpacesAndTabsResult, _ outcomes: [ImportDataType: ImportTypeOutcome]) async throws -> String {
    let rig = Rig()
    rig.spaces.result = archive
    _ = await rig.reachProgress()
    rig.importer.finish(BrowserDataImportModelTests.summary(outcomes))
    #expect(await settle { rig.state.phase == .result })
    rig.model.finish()
    let outcome = try #require(rig.outcomes.finished.first)
    let phase = OnboardingImportPhase.imported(skipped: outcome.skippedSidebarItems, isPartial: outcome.isPartial)
    return OnboardingCopy.importTitle(phase) + " " + OnboardingCopy.importNote(phase, mode: .firstRun)
  }

  private static func sidebar(archiveFailed: Bool = false) -> SpacesAndTabsResult {
    SpacesAndTabsResult(items: 9, skipped: 0, failed: false, importedSpaces: [], archiveFailed: archiveFailed)
  }

  private static let everything = Dictionary(uniqueKeysWithValues: ImportDataType.allCases.map {
    ($0, ImportTypeOutcome.done(ImportItemCounts(written: 1)))
  })

  @Test func theNoteDoesNotSayAllWhenTheArchiveFailed() async throws {
    #expect(try await note(Self.sidebar(archiveFailed: true), Self.everything) == Self.most)
  }

  @Test(arguments: [
    .failed(reason: "read failed"), .skipped(reason: "cancelled"), .done(ImportItemCounts(written: 1, failed: 2)),
  ] as [ImportTypeOutcome])
  func theNoteDoesNotSayAllWhenHistoryIsMissingOrIncomplete(history: ImportTypeOutcome) async throws {
    var outcomes = Self.everything
    outcomes[.history] = history
    #expect(try await note(Self.sidebar(), outcomes) == Self.most)
  }

  @Test func theNoteSaysAllWhenEverythingCameOver() async throws {
    #expect(try await note(Self.sidebar(), Self.everything) == "Your setup is here. All of it came over. Your other browser stays as it is.")
  }

  /// One change of the state, so VoiceOver hears the row it can find: "Spaces and tabs imported".
  @Test func theArchiveIsNotAnnouncedWhileImporting() async {
    let rig = Rig()
    rig.spaces.result = Self.result(archived: 7)
    var last = rig.state
    var spoken: [String] = []
    rig.model.onChange = { [model = rig.model] in
      if let text = model.state.announcement(after: last) { spoken.append(text) }
      last = model.state
    }
    _ = await rig.reachProgress([.spacesAndTabs])
    #expect(spoken.contains("Spaces and tabs imported"))
    #expect(!spoken.contains { $0.contains("Archive") })
  }

  /// The sidebar part runs again and works, then the rest cannot start: the rest goes back to what it was, the
  /// Archive keeps what just came over.
  @Test func aRetryThatCannotStartKeepsTheArchiveThatCameOver() async {
    let rig = Rig()
    rig.spaces.result = SpacesAndTabsResult(items: 0, skipped: 0, failed: true, importedSpaces: [])
    _ = await rig.reachProgress()
    rig.importer.finish(BrowserDataImportModelTests.summary([.cookies: BrowserDataImportModelTests.denial]))
    #expect(await settle { rig.state.phase == .result })
    rig.spaces.result = Self.result(archived: 7, archiveSkipped: 3)
    rig.importer.throwOnRun = .alreadyRunning
    rig.model.retry()
    #expect(await settle { rig.state.phase == .result })
    #expect(rig.state.rows[.cookies] == .notImported(.keychainDenied))
    #expect(rig.state.rows[.archive] == .imported(count: 7, failed: 3))
  }
}
