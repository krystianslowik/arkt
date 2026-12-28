import ArcImport
@testable import CoreBridge
import EngineAPI
import Foundation
import ShellUI
import Testing

/// Answers the readings one after the other, each when the test says so.
@MainActor
final class ScriptedReading {
  private(set) var origins: [BrowserDataOrigin] = []
  private var waiting: [CheckedContinuation<BrowserDataFound, any Error>] = []

  var read: OtherBrowserImportModel.Reading {
    { [self] origin in try await self.next(origin) }
  }

  private func next(_ origin: BrowserDataOrigin) async throws -> BrowserDataFound {
    origins.append(origin)
    return try await withCheckedThrowingContinuation { waiting.append($0) }
  }

  func answer(_ result: Result<BrowserDataFound, any Error>) async {
    _ = await settle { !waiting.isEmpty }
    if !waiting.isEmpty { waiting.removeFirst().resume(with: result) }
  }
}

/// The import from one browser without Spaces, Safari's file and a page of bookmarks (#654). Invented data only.
@MainActor
struct OtherBrowserImportModelTests {
  static let profile = BrowserProfile(
    browser: .chrome, name: "Work", directory: URL(fileURLWithPath: "/nonexistent/browser/Profile 1"))

  static func bookmarks(_ count: Int) -> [BookmarkRecord] {
    (0..<count).map {
      BookmarkRecord(root: "bookmark_bar", folderPath: ["Travel"], title: "Page \($0)", url: "https://b\($0).example/",
                     guid: nil, dateAdded: nil)
    }
  }

  /// One visit each, the newest first, as the readers hand them over.
  static func history(
    _ batches: [Int], newest: Date = Date(timeIntervalSince1970: 1_704_067_200)
  ) -> [[ImportedHistoryEntry]] {
    var index = 0
    return batches.map { count in
      (0..<count).map { _ in
        defer { index += 1 }
        let time = newest.addingTimeInterval(Double(-60 * index))
        return ImportedHistoryEntry(url: "https://h\(index).example/", title: "", visitCount: 1, typedCount: 0,
                                    lastVisit: time, visits: [HistoryVisit(time: time, transition: .link)])
      }
    }
  }

  static func found(_ bookmarks: Int = 3, _ history: [Int] = [2, 1]) -> BrowserDataFound {
    BrowserDataFound(bookmarks: .init(Self.bookmarks(bookmarks)), history: .init(Self.history(history)),
                     visits: history.reduce(0, +), histories: 1)
  }

  @MainActor struct Rig {
    let engine = RecordingImportEngine()
    let reading = ScriptedReading()
    let model: OtherBrowserImportModel
    let outcomes = Box()
    @MainActor final class Box { var all: [BrowserDataImportOutcome] = [] }

    init(_ subject: OtherBrowserImportModel.Subject = .profile(OtherBrowserImportModelTests.profile),
         offersBookmarks: Bool = true) {
      model = OtherBrowserImportModel(
        engine: engine, subject: subject, offersBookmarks: offersBookmarks, bookmarksPerBatch: 2,
        locale: Locale(identifier: "en_US"), read: reading.read)
      let outcomes = outcomes
      model.onFinish = { outcomes.all.append($0) }
    }

    var state: BrowserDataImportState { model.state }

    func start(_ found: BrowserDataFound = OtherBrowserImportModelTests.found()) async {
      model.start()
      await reading.answer(.success(found))
      #expect(await settle { !model.state.isReading })
    }

    func untilResult() async { #expect(await settle { model.state.phase == .result }) }
  }

  // MARK: Reading

  @Test func theRowsShowAtOnceAndTheirCountsWhenTheReadingEnds() async {
    let rig = Rig()
    rig.model.start()
    #expect(rig.state.phase == .consent)
    #expect(rig.state.groups.map(\.heading) == ["What to import"])
    #expect(rig.state.groups[0].rows.map(\.title) == ["Bookmarks", "History, last 90 days"])
    #expect(rig.state.groups[0].rows.map(\.value) == ["Counting...", "Counting..."])
    #expect(rig.state.canImport)
    #expect(!rig.state.showsKeychainLine)
    await rig.reading.answer(.success(Self.found()))
    #expect(await settle { !rig.state.isReading })
    #expect(rig.state.groups[0].rows.map(\.value) == ["3", "3"])
    #expect(rig.reading.origins == [.profile(Self.profile)])
  }

  @Test func everythingIsWrittenInBatchesAndTheHistoryWithoutAWatermark() async {
    let rig = Rig()
    await rig.start()
    rig.model.beginImport()
    await rig.untilResult()
    #expect(rig.engine.bookmarkBatches.map(\.count) == [2, 1])
    #expect(rig.engine.historyCalls.map(\.visits) == [2, 1])
    #expect(rig.engine.historyCalls.allSatisfy { $0.watermark == nil })
    #expect(rig.engine.calls.allSatisfy { ["bookmarks", "history"].contains($0) })
    #expect(rig.state.rows == [.bookmarks: .imported(count: 3, failed: 0), .history: .imported(count: 3, failed: 0)])
    #expect(rig.state.subtitle == "Everything you chose came over.")
    rig.model.finish()
    #expect(rig.outcomes.all == [BrowserDataImportOutcome(importedAnything: true, importedSpaces: [])])
  }

  @Test func onlyWhatIsTickedIsWritten() async {
    let rig = Rig()
    await rig.start()
    rig.model.setSelected(.bookmarks, false)
    rig.model.beginImport()
    await rig.untilResult()
    #expect(rig.engine.calls == ["history", "history"])
    #expect(rig.state.rows[.bookmarks] == .skipped)
  }

  @Test func importDoesNotWaitForTheCounts() async {
    let rig = Rig()
    rig.model.start()
    rig.model.beginImport()
    #expect(rig.state.phase == .progress)
    #expect(rig.engine.calls.isEmpty)
    await rig.reading.answer(.success(Self.found()))
    await rig.untilResult()
    #expect(rig.engine.bookmarkCount == 3)
    #expect(rig.engine.visitCount == 3)
  }

  @Test func anEmptyBrowserHasNothingToImport() async {
    let rig = Rig()
    await rig.start(BrowserDataFound())
    #expect(rig.state.title == "Nothing to import")
    #expect(!rig.state.canImport)
  }

  // MARK: Without bookmarks

  /// As the app ships until the command bar finds bookmarks (#639): no word about them, and none is written.
  @Test func bookmarksThatAreNotOfferedAreNeitherShownNorWritten() async {
    #expect(!BrowserDataSources.offersBookmarks)
    let rig = Rig(offersBookmarks: false)
    var found = Self.found()
    found.bookmarks.problem = .keptChanging
    await rig.start(found)
    #expect(rig.state.groups.flatMap(\.rows).map(\.title) == ["History, last 90 days"])
    #expect(rig.state.notes.isEmpty)
    rig.model.beginImport()
    await rig.untilResult()
    #expect(rig.engine.calls == ["history", "history"])
    #expect(rig.state.subtitle == "Everything you chose came over.")
  }

  @Test func safarisStepDoesNotNameBookmarksThatAreNotOffered() async {
    let rig = Rig(.safari, offersBookmarks: false)
    rig.model.start()
    rig.model.chooseFile(Self.file)
    await rig.reading.answer(.failure(BrowserReadProblem.unknownFormat))
    #expect(await settle { !rig.state.isReading })
    #expect(rig.state.file?.steps[1] == "2. Choose History, and save the file.")
    #expect(rig.state.file?.problemText == "This isn't a file from Safari's export, or it has no history.")
  }

  // MARK: Problems

  @Test(arguments: [
    (BrowserReadProblem.keptChanging, "Couldn't be read. Quit Google Chrome and try again.", true),
    (.noPermission, "macOS didn't let Arkt read this.", false), (.couldNotCopy, "Couldn't be read.", true),
    (.damaged, "Couldn't be read.", true),
    (.encrypted, "Encrypted by the browser. Export them there, then pick Bookmarks file in the list.", false),
  ])
  func whatCannotBeReadSaysWhyAndTheRestStillComesOver(_ problem: BrowserReadProblem, _ text: String, _ again: Bool)
    async {
    let rig = Rig()
    var found = Self.found(0)
    found.bookmarks.problem = problem
    await rig.start(found)
    let row = rig.state.groups[0].rows[0]
    #expect(row.detail == text)
    #expect(row.value == "")
    #expect(row.action == (again ? "Try Again" : nil))
    #expect(rig.state.title == "Import browser data")
    rig.model.beginImport()
    await rig.untilResult()
    #expect(rig.engine.calls == ["history", "history"])
    #expect(rig.state.rows[.bookmarks] == .skipped)
  }

  @Test func tryAgainReadsOnceMore() async {
    let rig = Rig()
    var found = Self.found(0)
    found.bookmarks.problem = .keptChanging
    await rig.start(found)
    rig.model.readAgain()
    #expect(rig.state.groups[0].rows.map(\.value) == ["Counting...", "Counting..."])
    await rig.reading.answer(.success(Self.found()))
    #expect(await settle { !rig.state.isReading })
    #expect(rig.state.effectiveSelection == [.bookmarks, .history])
    #expect(rig.state.groups[0].rows[0].detail == nil)
  }

  @Test func whatIsReadInPartIsNeverCalledComplete() async {
    let rig = Rig()
    var found = Self.found()
    found.bookmarks.problem = .damaged
    await rig.start(found)
    #expect(rig.state.groups[0].rows[0].detail == "Some couldn't be read.")
    #expect(rig.state.groups[0].rows[0].value == "3")
    rig.model.beginImport()
    await rig.untilResult()
    #expect(rig.state.rows[.bookmarks] == .imported(count: 3, failed: 0))
    #expect(rig.state.subtitle == "Most of it came over.")
    #expect(rig.state.groups[0].rows[0].detail == "Some couldn't be read.")
    rig.model.finish()
    #expect(rig.outcomes.all.first?.isPartial == true)
  }

  @Test func importBeforeAProblemIsKnownFailsThatKindAndRetryReadsAgain() async {
    let rig = Rig()
    rig.model.start()
    rig.model.beginImport()
    var found = Self.found(0)
    found.bookmarks.problem = .keptChanging
    await rig.reading.answer(.success(found))
    await rig.untilResult()
    #expect(rig.state.rows == [.bookmarks: .notImported(.unreadable), .history: .imported(count: 3, failed: 0)])
    #expect(rig.state.result.canRetry)
    let written = rig.engine.visitCount
    rig.model.retry()
    await rig.reading.answer(.success(Self.found()))
    await rig.untilResult()
    #expect(rig.state.rows[.bookmarks] == .imported(count: 3, failed: 0))
    #expect(rig.engine.visitCount == written)
  }

  @Test func aProfileThatCannotBeCopiedFailsBothRows() async {
    let rig = Rig()
    rig.model.start()
    await rig.reading.answer(.failure(BrowserReadProblem.noPermission))
    #expect(await settle { !rig.state.isReading })
    #expect(rig.state.groups[0].rows.map(\.detail) == Array(repeating: "macOS didn't let Arkt read this.", count: 2))
    #expect(!rig.state.canImport)
  }

  // MARK: Cancel

  /// The history comes newest first: a kept watermark would hide the older rest from the next import.
  @Test func anImportAfterACancelledOneBringsTheOlderVisitsToo() async {
    let now = Date(timeIntervalSince1970: 1_704_067_200)
    let engine = StoringImportEngine(now: { now })
    let found = Self.found(0, [2, 2])
    func run(cancelAfter calls: Int?) async -> BrowserDataImportState {
      let reading = ScriptedReading()
      let model = OtherBrowserImportModel(engine: engine, subject: .profile(Self.profile), read: reading.read)
      let before = engine.historyWatermarks.count
      model.onChange = { [weak model] in
        guard let model, let calls, engine.historyWatermarks.count == before + calls else { return }
        model.cancel()
      }
      model.start()
      await reading.answer(.success(found))
      _ = await settle { !model.state.isReading }
      model.beginImport()
      _ = await settle { model.state.phase == .result }
      return model.state
    }
    let first = await run(cancelAfter: 1)
    #expect(first.rows[.history] == .imported(count: 2, failed: 0))
    #expect(first.title == "Import stopped")
    let second = await run(cancelAfter: nil)
    #expect(second.rows[.history] == .imported(count: 4, failed: 0))
    #expect(engine.recording.visits.count == 4)
  }

  @Test func aCancelWhileItReadsWritesNothing() async {
    let rig = Rig()
    rig.model.start()
    rig.model.beginImport()
    rig.model.cancel()
    #expect(rig.state.isStopping)
    await rig.reading.answer(.success(Self.found()))
    await rig.untilResult()
    #expect(rig.engine.calls.isEmpty)
    #expect(rig.state.subtitle == "Nothing came over.")
    rig.model.finish()
    #expect(rig.outcomes.all == [BrowserDataImportOutcome(importedAnything: false)])
  }

  @Test func aCancelWhileAskingClosesAndALateAnswerChangesNothing() async {
    let rig = Rig()
    rig.model.start()
    rig.model.cancel()
    #expect(rig.state.phase == .dismissed)
    let before = rig.state
    await rig.reading.answer(.success(Self.found()))
    for _ in 0..<50 { await Task.yield() }
    #expect(rig.state == before)
    #expect(rig.outcomes.all.count == 1)
  }

  @Test func anEngineThatCannotWriteFailsWithoutRetry() async {
    let reading = ScriptedReading()
    let model = OtherBrowserImportModel(
      engine: nil, subject: .profile(Self.profile), offersBookmarks: true, read: reading.read)
    model.start()
    model.beginImport()
    await reading.answer(.success(Self.found()))
    #expect(await settle { model.state.phase == .result })
    #expect(model.state.rows.values.allSatisfy { $0 == .notImported(.unreadable) })
    #expect(!model.state.result.canRetry)
  }

  // MARK: Files

  private static let file = URL(fileURLWithPath: "/nonexistent/export.zip")

  @Test func safariAsksForItsFileFirst() async {
    let rig = Rig(.safari)
    rig.model.start()
    #expect(rig.state.phase == .file)
    #expect(rig.state.title == "Import from Safari")
    #expect(rig.state.primaryButton?.action == .chooseFile)
    #expect(rig.reading.origins.isEmpty)
    rig.model.chooseFile(Self.file)
    #expect(rig.state.primaryButton?.isEnabled == false)
    var found = Self.found()
    found.histories = 2
    await rig.reading.answer(.success(found))
    #expect(await settle { rig.state.phase == .consent })
    #expect(rig.reading.origins == [.safariExport(Self.file)])
    #expect(rig.state.groups[0].rows.map(\.detail) == [nil, "From 2 profiles"])
    #expect(rig.state.footnote == "The file is not encrypted. Delete it when the import is done.")
  }

  @Test(arguments: [
    (BrowserReadProblem.unknownFormat,
     "This isn't a file from Safari's export, or it has no bookmarks and no history."),
    (.damaged, "The file is damaged."), (.couldNotCopy, "The file couldn't be opened."),
    (.couldNotRead, "The file couldn't be read."), (.noPermission, "macOS didn't let Arkt read the file."),
    (.tooLarge, "The file is too large."),
  ])
  func aFileThatIsNoUseSaysWhyAndAnotherCanBeChosen(_ problem: BrowserReadProblem, _ text: String) async {
    let rig = Rig(.safari)
    rig.model.start()
    rig.model.chooseFile(Self.file)
    await rig.reading.answer(.failure(problem))
    #expect(await settle { !rig.state.isReading })
    #expect(rig.state.phase == .file)
    #expect(rig.state.file?.problemText == text)
    rig.model.chooseFile(Self.file)
    #expect(rig.state.file?.problemText == nil)
    await rig.reading.answer(.success(Self.found()))
    #expect(await settle { rig.state.phase == .consent })
  }

  @Test func aPageOfBookmarksHasOneRow() async {
    let rig = Rig(.bookmarksFile)
    rig.model.start()
    rig.model.chooseFile(Self.file)
    await rig.reading.answer(.failure(BrowserReadProblem.damaged))
    #expect(await settle { rig.state.file?.problemText == "This isn't a bookmarks file." })
    rig.model.chooseFile(Self.file)
    await rig.reading.answer(.success(BrowserDataFound(bookmarks: .init(Self.bookmarks(2)))))
    #expect(await settle { rig.state.phase == .consent })
    #expect(rig.state.groups[0].rows.map(\.title) == ["Bookmarks"])
    #expect(rig.state.footnote == nil)
    rig.model.beginImport()
    await rig.untilResult()
    #expect(rig.engine.calls == ["bookmarks"])
  }

  /// The app's own reading, over an invented file.
  @Test func theAppsReadingReadsAnInventedPage() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("other-import-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let page = folder.appendingPathComponent("page.html")
    try Data("<DL><DT><A HREF='https://a.example/'>A</A></DL>".utf8).write(to: page)
    let found = try await OtherBrowserImportModel.reading(scratchParent: folder)(.bookmarksPage(page))
    #expect(found.bookmarks.value.map(\.url) == ["https://a.example/"])
  }
}
