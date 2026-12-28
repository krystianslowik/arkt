import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing
@testable import ShellUI

/// The Clear browsing data sheet's words and choices (design/clear-browsing-data/README.md), and its model against
/// made-up data: a late count, a partial failure, a second try.
@MainActor
struct ClearBrowsingDataStateTests {
  private static let hour = ClearableDataEstimate(pages: 86, sites: 14, cacheBytes: 412_000_000, downloads: 3)
  private static let all = ClearableDataEstimate(pages: 12_486, includesImportedPages: true, sites: 318,
                                                 cacheBytes: 1_900_000_000, downloads: 40)

  private func state(_ range: ClearingRange = .lastHour, _ estimate: ClearableDataEstimate? = hour)
    -> ClearBrowsingDataState {
    var state = ClearBrowsingDataState()
    state.locale = Locale(identifier: "en_US")
    state.choose(range)
    state.estimate = estimate
    return state
  }

  // MARK: Words

  @Test func theDesignsLastHour() {
    let state = state()
    #expect(state.selection == [.history, .cache])
    #expect(state.cost(.history).text == "86 pages")
    #expect(state.cost(.cookies) == .init(text: "From 14 sites. Keeps you signed in elsewhere"))
    #expect(state.cost(.cache).text == "412 MB")
    #expect(state.cost(.downloads).text == "The files stay in your folder")
    #expect(state.summary == .init(text: "Removes 86 pages and 412 MB of cached files."))
    #expect(state.canClear && state.clearTitle == "Clear Data" && state.cancelTitle == "Cancel")
  }

  @Test func theDesignsAllTime() {
    let state = state(.allTime, Self.all)
    #expect(state.selection == [.history, .cookies, .cache])
    #expect(state.cost(.history).text == "12,486 pages, including imported history")
    #expect(state.cost(.cookies) == .init(text: "Signs you out of most sites", isWarning: true))
    #expect(state.summary.text == "Removes 12,486 pages, cookies from 318 sites and 1.9 GB of cached files.")
  }

  @Test func nothingChecked() {
    var state = state()
    for kind in ClearableData.allCases { state.set(kind, isOn: false) }
    #expect(state.summary.text == "Nothing selected.")
    #expect(!state.canClear)
  }

  @Test func nothingToRemove() {
    let none = ClearableDataEstimate(pages: 0, sites: 0, cacheBytes: 0, downloads: 0)
    var state = state(.lastHour, none)
    #expect(ClearableData.allCases.map { state.cost($0).text } == ["No pages", "No sites", "No files",
                                                                   "The list is empty"])
    #expect(state.summary.text == "Nothing to remove in this time range.")
    #expect(!state.canClear)
    state = self.state(.allTime, none)
    #expect(state.summary.text == "Nothing to remove.")
    #expect(!state.cost(.cookies).isWarning, "no site to be signed out of")
  }

  @Test func onlyWhatIsThereIsInTheSummary() {
    var state = state(.lastHour, ClearableDataEstimate(pages: 1, sites: 1, cacheBytes: 0, downloads: 2))
    state.set(.cookies, isOn: true)
    state.set(.downloads, isOn: true)
    #expect(state.cost(.history).text == "1 page")
    #expect(state.summary.text == "Removes 1 page, cookies from 1 site and the downloads list.")
  }

  /// The choices work before the count is there, and with an engine that cannot count.
  @Test func withoutCounts() {
    let counting = state(.lastHour, nil)
    #expect(counting.cost(.history).text == "Counting...")
    #expect(counting.summary.text == "Removes history and cached files.")
    #expect(counting.canClear)
    let unknown = state(.lastHour, ClearableDataEstimate())
    #expect(unknown.cost(.history).text == "The pages you visited")
    #expect(unknown.summary == counting.summary)
    #expect(unknown.canClear)
    #expect(state(.allTime, nil).cost(.cookies).isWarning, "the warning does not wait for the count")
  }

  // MARK: Choices

  @Test func cookiesFollowTheRangeUntilTheUserSetsThem() {
    var state = state()
    state.choose(.allTime)
    #expect(state.selection.contains(.cookies))
    state.choose(.sevenDays)
    #expect(!state.selection.contains(.cookies))
    state.set(.cookies, isOn: true)
    state.choose(.today)
    #expect(state.selection.contains(.cookies))
    state.set(.cookies, isOn: false)
    state.choose(.allTime)
    #expect(!state.selection.contains(.cookies))
  }

  @Test func rangesStartWhereTheySay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let now = Date(timeIntervalSince1970: 20_000 * 86_400 + 36_000)             // 10:00 UTC
    let hours = ClearingRange.allCases.map { range in
      range.start(now: now, calendar: calendar).map { now.timeIntervalSince($0) / 3_600 }
    }
    #expect(hours == [1, 10, 7 * 24, 28 * 24, nil])
  }

  // MARK: Failure

  @Test func whatFailedStaysCheckedAndCanBeTriedAgain() {
    var state = state(.allTime, Self.all)
    state.finish(failed: [.cookies])
    #expect(state.phase == .failed([.cookies], restRemoved: true))
    #expect(state.selection == [.cookies])
    #expect(state.summary == .init(text: "Could not remove cookies. The rest was removed.", isWarning: true))
    #expect(state.clearTitle == "Try Again" && state.cancelTitle == "Close" && state.canClear)
    state.set(.history, isOn: true)
    #expect(state.phase == .choosing)
    #expect(state.clearTitle == "Clear Data" && state.cancelTitle == "Close")
    state.finish(failed: state.selection)
    #expect(state.summary.text == "Could not remove history and cookies.", "this try removed nothing")
    #expect(state.cancelTitle == "Close", "an earlier one did")
  }

  @Test func aLongWaitCanBeClosed() {
    var state = state()
    state.phase = .clearing
    #expect(!state.canClose && state.progress == "Clearing...")
    state.isLongWait = true
    #expect(state.canClose && !state.canClear && state.cancelTitle == "Close")
    #expect(state.progress == "Still clearing. You can close this, but keep Arkt open.")
    state.finish(failed: [.history, .cache])
    #expect(!state.isLongWait && state.cancelTitle == "Cancel")
  }

  @Test func whenNothingCouldBeRemovedNothingSaysItWas() {
    var state = state()
    state.finish(failed: [.history, .cache])
    #expect(state.summary.text == "Could not remove history and cached files.")
    #expect(state.cancelTitle == "Cancel")
  }

  // MARK: Model

  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func model(_ data: InMemoryDataClearing, now: @escaping @MainActor () -> Date = { Self.now })
    -> ClearBrowsingDataModel {
    ClearBrowsingDataModel(clearer: BrowsingDataClearer(data, now: now), locale: Locale(identifier: "en_US"),
                           sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
  }

  private func settle(_ condition: () -> Bool) async {
    for _ in 0..<10_000 where !condition() { await Task.yield() }
    #expect(condition(), "still waiting after 10,000 turns")
  }

  @Test func aLateCountNeverShowsUnderAnotherRange() async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now),
                                     .init(.history, at: Self.now.addingTimeInterval(-90 * 86_400))])
    var held: CheckedContinuation<Void, Never>?
    data.beforeAnswer = { call in
      if call != .estimate(since: nil) { await withCheckedContinuation { held = $0 } }
    }
    let model = model(data)
    model.start()
    await settle { held != nil }
    model.choose(.allTime)
    await settle { model.state.estimate != nil }
    #expect(model.state.estimate?.pages == 2)
    held?.resume()
    for _ in 0..<100 { await Task.yield() }
    #expect(model.state.estimate?.pages == 2, "the last hour's one page came too late")
  }

  @Test func whatWasCountedIsWhatGoes() async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now), .init(.cookies, at: Self.now)])
    let model = model(data)
    var cleared: [Set<ClearableData>] = []
    model.clearer.onCleared = { removed, _ in cleared.append(removed) }
    model.start()
    await settle { model.state.estimate != nil }
    model.clear()
    #expect(model.state.isClearing)
    model.choose(.allTime)
    model.set(.cookies, isOn: true)
    #expect(model.state.range == .lastHour && !model.state.selection.contains(.cookies), "no choice while it clears")
    await settle { model.state.phase == .done }
    let hourAgo = Self.now.addingTimeInterval(-3_600)
    #expect(data.calls == [.estimate(since: hourAgo), .clear([.history, .cache], since: hourAgo)])
    #expect(cleared == [[.history, .cache]])
    #expect(data.entries.map(\.kind) == [.cookies])
  }

  /// "Last hour" of a sheet that waited two hours in the background is not three hours.
  @Test func anOldRangeIsCountedAgainWhenTheSheetComesBack() async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now)])
    var now = Self.now
    let model = model(data, now: { now })
    model.start()
    await settle { model.state.estimate != nil }
    now += 60
    model.cameToFront()
    #expect(data.calls.count == 1, "a minute is not old")
    now += 7_200
    model.cameToFront()
    await settle { model.state.estimate != nil }
    #expect(data.calls.last == .estimate(since: now.addingTimeInterval(-3_600)))
    #expect(model.state.estimate?.pages == 0)
  }

  // MARK: The app's clearing

  @Test func itEndsWithoutAnySheetAndTellsHow() async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now), .init(.cookies, at: Self.now)])
    data.failing = [.cookies]
    let clearer = BrowsingDataClearer(data, now: { Self.now })
    var seen: [BrowsingDataClearer.Status] = [], cleared: [Set<ClearableData>] = []
    clearer.observe(data) { [unowned clearer] in seen.append(clearer.status) }
    var model: ClearBrowsingDataModel? = ClearBrowsingDataModel(clearer: clearer)
    clearer.onCleared = { removed, _ in cleared.append(removed) }
    model?.set(.cookies, isOn: true)
    model?.clear()
    model = nil
    await settle { !clearer.isClearing }
    #expect(seen == [.clearing, .failed([.cookies])])
    #expect(cleared == [[.history, .cache]])
    data.failing = []
    clearer.clear(.init(kinds: [.cookies], range: .allTime)) { _ in }
    await settle { !clearer.isClearing }
    #expect(clearer.status == .cleared(at: Self.now))
  }

  /// What follows a clearing asks the engine what is left (#612), so it must not come before the engine is done.
  @Test(arguments: [ClearingRange.sevenDays, .allTime])
  func itTellsOnceAndOnlyAfterTheEngineIsDone(_ range: ClearingRange) async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now)])
    var held: CheckedContinuation<Void, Never>?
    data.beforeAnswer = { call in if case .clear = call { await withCheckedContinuation { held = $0 } } }
    let clearer = BrowsingDataClearer(data, now: { Self.now })
    let since = range.start(now: Self.now, calendar: .current)
    var told: [Date?] = [], left: [Int] = []
    clearer.onCleared = { removed, start in
      #expect(removed == [.history])
      told.append(start)
      left.append(data.entries.count)
    }
    clearer.clear(.init(kinds: [.history], range: range, since: since)) { _ in }
    let joined = ClearBrowsingDataModel(clearer: clearer)
    joined.start()
    await settle { held != nil }
    #expect(told.isEmpty)
    held?.resume()
    await settle { joined.state.phase == .done }
    #expect(told == [since])
    #expect(left == [0], "the pages were gone when it was told")
  }

  /// Quit in the middle: the engine never answers this run, and the next one gets the same kinds and start date.
  @Test(arguments: [ClearingRange.sevenDays, .allTime])
  func aClearingCutOffByAQuitIsFinishedAtTheNextLaunch(_ range: ClearingRange) async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now)]), note = RunningClearingNote.ephemeral()
    var held: CheckedContinuation<Void, Never>?
    data.beforeAnswer = { call in if case .clear = call { await withCheckedContinuation { held = $0 } } }
    let since = range.start(now: Self.now, calendar: .current)
    let engine = InMemoryEngine(), work = EngineProfileID("work")
    engine.dataClearingOfProfiles[work] = data
    let quit = BrowsingDataClearers(engine: engine, note: note)
    quit.clearer(of: work)?.clear(.init(kinds: [.history, .cache], range: range, since: since)) { _ in }
    await settle { held != nil }

    let next = InMemoryDataClearing(), nextEngine = InMemoryEngine()
    nextEngine.dataClearingOfProfiles[work] = next
    let launched = BrowsingDataClearers(engine: nextEngine, note: note)
    var told: [BrowsingDataClearers.Cleared] = []
    func finish(saved: Bool) {
      launched.finishCutOff { cleared in
        told.append(cleared)
        return saved
      }
    }
    let expected = BrowsingDataClearers.Cleared(profile: work, kinds: [.history, .cache], since: since)
    finish(saved: false)
    #expect(told == [expected])
    finish(saved: true)
    #expect(told == [expected, expected], "not saved the first time, so once more")
    finish(saved: true)
    #expect(told.count == 2, "only once when it is saved")
    #expect(launched.clearer(of: work)?.status == .idle && next.calls.isEmpty, "nothing is cleared again")
    held?.resume()
    await settle { quit.clearer(of: work)?.isClearing == false }
  }

  @Test(arguments: [Set<ClearableData>(), [.history]])
  func aFinishedClearingLeavesNoNote(_ failing: Set<ClearableData>) async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now)]), note = RunningClearingNote.ephemeral()
    data.failing = failing
    let clearer = BrowsingDataClearer(data, note: note, now: { Self.now })
    var stoodWhenTold = false
    clearer.onCleared = { [unowned clearer] _, _ in stoodWhenTold = note[clearer.profile] != nil }
    clearer.clear(.init(kinds: [.history], range: .allTime)) { _ in }
    #expect(note.all == [clearer.profile: .init(kinds: ["history"])])
    await settle { !clearer.isClearing }
    #expect(note.all.isEmpty)
    #expect(stoodWhenTold == failing.isEmpty)
    BrowsingDataClearers(engine: InMemoryEngine(), note: note).finishCutOff { _ in
      Issue.record("nothing was cut off")
      return true
    }
  }

  /// The note of a clearing outlives the app, in the user defaults, and goes with its end.
  @Test func theNoteIsReadAgainFromTheDefaults() throws {
    let name = "arkt-clear-note-\(UUID().uuidString)", work = EngineProfileID("work")
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let note = RunningClearingNote(defaults: defaults), hour = Self.now.addingTimeInterval(-3_600)
    note[.default] = .init(kinds: ["cache"])
    note[work] = .init(kinds: ["history"], since: hour)
    #expect(RunningClearingNote(defaults: defaults).all == note.all)
    note[.default] = nil
    #expect(RunningClearingNote(defaults: defaults).all == [work: .init(kinds: ["history"], since: hour)])
    note[work] = nil
    #expect(defaults.object(forKey: RunningClearingNote.defaultsKey) == nil)
  }

  /// Two profiles clear at the same time: neither shows, waits for or ends with the other's clearing.
  @Test func eachProfileClearsOnItsOwn() async throws {
    let engine = InMemoryEngine(), work = EngineProfileID("work"), note = RunningClearingNote.ephemeral()
    let own = InMemoryDataClearing([.init(.history, at: Self.now)])
    let other = InMemoryDataClearing([.init(.history, at: Self.now)])
    engine.dataClearing = own
    engine.dataClearingOfProfiles[work] = other
    var held: CheckedContinuation<Void, Never>?
    own.beforeAnswer = { _ in await withCheckedContinuation { held = $0 } }
    let clearers = BrowsingDataClearers(engine: engine, note: note)
    var told: [BrowsingDataClearers.Cleared] = []
    clearers.onCleared = { told.append($0) }
    let first = try #require(clearers.clearer()), second = try #require(clearers.clearer(of: work))
    #expect(clearers.clearer(of: work) === second, "the same each time")
    first.clear(.init(kinds: [.history], range: .allTime)) { _ in }
    await settle { held != nil }
    #expect(!second.isClearing)
    second.clear(.init(kinds: [.history], range: .allTime)) { _ in }
    #expect(note.all.count == 2)
    await settle { !second.isClearing }
    #expect(told == [.init(profile: work, kinds: [.history])])
    #expect(first.isClearing && own.entries.count == 1 && other.entries.isEmpty)
    #expect(Array(note.all.keys) == [.default])
    held?.resume()
    await settle { !first.isClearing }
    #expect(told.map(\.profile) == [work, .default])
    #expect(clearers.clearer(of: EngineProfileID("closed")) == nil)
  }

  /// Two sheets for one profile: the one that was slower waits, then removes what it says itself.
  @Test func aSecondClearingFollowsTheFirst() async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now), .init(.cookies, at: Self.now)])
    let clearer = BrowsingDataClearer(data, now: { Self.now })
    let second = ClearBrowsingDataModel(clearer: clearer)
    second.start()
    second.choose(.allTime)
    second.set(.cookies, isOn: false)
    await settle { second.state.estimate != nil }
    var historyWhenTheFirstEnded: Int?
    clearer.clear(.init(kinds: [.cookies], range: .sevenDays, since: Self.now)) { _ in
      historyWhenTheFirstEnded = data.entries.count { $0.kind == .history }
      #expect(second.state.isClearing, "not told by the other one's end")
    }
    second.clear()
    #expect(second.state.isClearing && second.state.selection == [.history, .cache])
    await settle { second.state.phase == .done }
    #expect(historyWhenTheFirstEnded == 1)
    #expect(data.calls.suffix(2) == [.clear([.cookies], since: Self.now), .clear([.history, .cache], since: nil)])
    #expect(data.entries.isEmpty)
  }

  /// It runs also when its sheet has closed by then, and does not cover what the one before could not remove.
  @Test func aClearingThatWaitedGoesOnWithoutItsSheetAndHidesNoFailure() async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now), .init(.cookies, at: Self.now)])
    data.failing = [.cookies]
    let clearer = BrowsingDataClearer(data, now: { Self.now })
    clearer.clear(.init(kinds: [.cookies], range: .allTime)) { _ in }
    var second: ClearBrowsingDataModel? = ClearBrowsingDataModel(clearer: clearer)
    second?.clear()
    second = nil
    await settle { !clearer.isClearing && data.calls.count == 2 }
    #expect(data.entries.map(\.kind) == [.cookies])
    #expect(clearer.status == .failed([.cookies]))
    data.failing = []
    clearer.clear(.init(kinds: [.cookies], range: .allTime)) { _ in }
    await settle { !clearer.isClearing }
    #expect(clearer.status == .cleared(at: Self.now), "the next try")
  }

  /// Settings must not go on about cookies that the clearing after the failed one did remove; nor hide the failure when
  /// that one started later and left the older ones.
  @Test(arguments: [(nil, true), (7, true), (1, false)] as [(Int?, Bool)])
  func aFailureEndsWhenTheNextClearingCoversIt(_ days: Int?, _ isCovered: Bool) async {
    let week = Self.now.addingTimeInterval(-7 * 86_400)
    let since = days.map { Self.now.addingTimeInterval(-Double($0) * 86_400) }
    let data = InMemoryDataClearing([.init(.cookies, at: Self.now)])
    data.failing = [.cookies]
    let clearer = BrowsingDataClearer(data, now: { Self.now })
    clearer.clear(.init(kinds: [.cookies], range: .sevenDays, since: week)) { _ in data.failing = [] }
    clearer.clear(.init(kinds: [.cookies], range: .allTime, since: since)) { _ in }
    await settle { !clearer.isClearing && data.calls.count == 2 }
    #expect(data.entries.isEmpty)
    #expect(clearer.status == (isCovered ? .cleared(at: Self.now) : .failed([.cookies])))
  }

  /// A joined sheet takes the running clearing's range, so the pop-up, the count and Try Again agree: neither more
  /// than it says goes, nor less while Settings says it is cleared.
  @Test(arguments: [ClearingRange.sevenDays, .allTime])
  func aJoinedSheetTriesAgainWithTheRunningRange(_ range: ClearingRange) async throws {
    let old = Self.now.addingTimeInterval(-90 * 86_400), day = Self.now.addingTimeInterval(-86_400)
    let data = InMemoryDataClearing([.init(.cookies, at: old), .init(.cookies, at: day), .init(.history, at: Self.now)])
    data.failing = [.cookies]
    let clearer = BrowsingDataClearer(data, now: { Self.now })
    let since = range.start(now: Self.now, calendar: .current)
    let second = ClearBrowsingDataModel(clearer: clearer)
    clearer.clear(.init(kinds: [.cookies], range: range, since: since)) { _ in }
    second.start()
    #expect(second.state.range == range && second.state.selection == [.cookies])
    await settle { second.state.phase == .failed([.cookies], restRemoved: false) && second.state.estimate != nil }
    #expect(second.state.range == range)
    #expect(second.state.estimate?.sites == (range == .allTime ? 2 : 1), "counted in the same range")
    second.set(.cookies, isOn: true)                                       // a click on a choice keeps it too
    data.failing = []
    second.clear()
    await settle { second.state.phase == .done }
    #expect(data.calls.last == .clear([.cookies], since: since))
    #expect(data.entries.map(\.date) == (range == .allTime ? [Self.now] : [old, Self.now]))
  }

  @Test func aCountStillOnItsWayDoesNotReachASheetThatWaits() async {
    let data = InMemoryDataClearing([.init(.cookies, at: Self.now)])
    var count: CheckedContinuation<Void, Never>?, clearing: CheckedContinuation<Void, Never>?
    data.beforeAnswer = { call in
      await withCheckedContinuation { if case .estimate = call { count = $0 } else { clearing = $0 } }
    }
    let clearer = BrowsingDataClearer(data, now: { Self.now })
    let second = ClearBrowsingDataModel(clearer: clearer)
    second.start()
    await settle { count != nil }
    clearer.clear(.init(kinds: [.cookies], range: .allTime)) { _ in }
    second.clear()
    await settle { clearing != nil }
    count?.resume()
    for _ in 0..<100 { await Task.yield() }
    #expect(second.state.isClearing && second.state.estimate == nil)
    data.beforeAnswer = nil
    clearing?.resume()
    await settle { second.state.phase == .done }
  }

  @Test func aJoinedSheetDoesNotSayItCounts() {
    var state = state(.lastHour, nil)
    state.follow(.init(kinds: [.history, .cache], range: .sevenDays, since: Self.now))
    #expect(!ClearableData.allCases.contains { state.cost($0).text == "Counting..." })
    #expect(state.range == .sevenDays && state.summary.text == "Removes history and cached files.")
  }

  @Test func noClearerWithoutAnEngineThatClears() {
    #expect(BrowsingDataClearer(engine: nil) == nil)
  }

  @Test func onlyWhatWentIsReportedAndTheRestIsTriedAgain() async {
    let data = InMemoryDataClearing([.init(.history, at: Self.now), .init(.cache, at: Self.now, bytes: 5_000)])
    data.failing = [.cache]
    let model = model(data)
    var cleared: [Set<ClearableData>] = []
    model.clearer.onCleared = { removed, _ in cleared.append(removed) }
    model.start()
    model.clear()
    await settle { model.state.phase == .failed([.cache], restRemoved: true) && model.state.estimate != nil }
    #expect(cleared == [[.history]])
    #expect(model.state.cost(.history).text == "No pages", "counted again")
    model.clear()
    await settle { !model.state.isClearing }
    #expect(cleared == [[.history]], "the second try removed nothing")
    data.failing = []
    model.clear()
    await settle { model.state.phase == .done }
    #expect(cleared == [[.history], [.cache]])
  }
}
