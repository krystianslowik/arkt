import Archive
import CoreBridge
import CoreTestSupport
import Foundation
import ShellUI
import Testing

/// Settings > Spaces and Profiles > Archive (#448): the two threshold rows read and write `ArchiveSettings` through
/// `ArchiveSettingsModel`, which tells the auto-archive timer at once and stores the change.
@MainActor
struct ArchiveSettingsModelTests {
  private static let date = Date(timeIntervalSinceReferenceDate: 900_000_000)

  // MARK: Titles

  @Test func everyPopUpTitleNamesOneThreshold() {
    let titles = SettingsWindowController.archiveAfterTitles
    #expect(titles == ["1 hour", "6 hours", "12 hours", "24 hours", "7 days", "30 days", "Never"])
    #expect(titles.compactMap(AutoArchiveThreshold.init(settingsTitle:)) == AutoArchiveThreshold.allCases)
    #expect(AutoArchiveThreshold.allCases.map(\.settingsTitle) == titles)
    #expect(AutoArchiveThreshold(settingsTitle: "2 hours") == nil)
  }

  // MARK: Model

  @Test func defaultsUntilLoadedThenTheStoredValues() async {
    let state = FakeArchiveState()
    var stored = ArchiveSettings()
    stored.setTabThreshold(
      .sevenDays, forProfile: ArchiveSettings.defaultProfile, scope: .thisProfile, knownProfiles: [])
    stored.littleArcThreshold = .oneHour
    await state.setSettings(stored)
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    #expect(model.tabThreshold == .tabsDefault)
    #expect(model.littleArktThreshold == .littleArcDefault)

    await model.load()

    #expect(model.settings == stored)
    #expect(model.tabThreshold == .sevenDays)
    #expect(model.littleArktThreshold == .oneHour)
  }

  @Test func changingTheTabThresholdTellsTheListenerAtOnceAndStoresIt() async {
    let state = FakeArchiveState()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    await model.load()
    var heard: [ArchiveSettings] = []
    model.onChange = { heard.append($0) }

    model.setTabThreshold(.thirtyDays)

    #expect(model.tabThreshold == .thirtyDays)
    #expect(heard.map { $0.tabThreshold(forProfile: ArchiveSettings.defaultProfile) } == [.thirtyDays])
    await model.flush()
    let stored = await state.storedSettings
    #expect(stored.tabThresholdsByProfile == [ArchiveSettings.defaultProfile: .thirtyDays])
    #expect(stored.littleArcThreshold == .littleArcDefault)
  }

  @Test func changingTheLittleArktThresholdKeepsTheTabThreshold() async {
    let state = FakeArchiveState()
    var stored = ArchiveSettings()
    stored.setTabThreshold(
      .twentyFourHours, forProfile: ArchiveSettings.defaultProfile, scope: .thisProfile, knownProfiles: [])
    await state.setSettings(stored)
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    await model.load()

    model.setLittleArktThreshold(.never)
    await model.flush()

    #expect(model.littleArktThreshold == .never)
    #expect(model.tabThreshold == .twentyFourHours)
    let saved = await state.storedSettings
    #expect(saved.littleArcThreshold == .never)
    #expect(saved.tabThreshold(forProfile: ArchiveSettings.defaultProfile) == .twentyFourHours)
  }

  @Test func settingTheSameValueAgainDoesNothing() async {
    let state = FakeArchiveState()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    await model.load()
    var heard = 0
    model.onChange = { _ in heard += 1 }

    model.setLittleArktThreshold(.littleArcDefault)
    await model.flush()

    #expect(heard == 0)
    #expect(await state.settingsUpdateCount == 0)
  }

  /// A change made before the stored values arrive wins over them, and the other stored field still arrives.
  @Test func aChangeBeforeTheLoadIsKeptAndTheOtherStoredFieldArrives() async {
    let state = FakeArchiveState()
    var stored = ArchiveSettings()
    stored.littleArcThreshold = .thirtyDays
    await state.setSettings(stored)
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })

    var heard: [ArchiveSettings] = []
    model.onChange = { heard.append($0) }
    await state.holdUpdates()

    model.setTabThreshold(.oneHour)                    // the write parks before it stores anything
    await eventually { await state.heldUpdateCount == 1 }
    await model.load()                                 // starts while the write is held: dropped

    #expect(model.tabThreshold == .oneHour)
    await state.releaseUpdates()
    await model.flush()
    #expect(model.tabThreshold == .oneHour)
    #expect(model.littleArktThreshold == .thirtyDays)
    #expect(heard.allSatisfy { $0.tabThreshold(forProfile: ArchiveSettings.defaultProfile) == .oneHour })
  }

  /// A load that starts while a write is held reads the row before the write; when the write finishes first and the
  /// load answers afterwards, the stale answer does not undo the change.
  @Test func aLoadStartedDuringAWriteDoesNotUndoIt() async {
    let state = FakeArchiveState()
    var stored = ArchiveSettings()
    stored.littleArcThreshold = .thirtyDays
    await state.setSettings(stored)
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    var heard: [ArchiveSettings] = []
    model.onChange = { heard.append($0) }
    await state.holdUpdates()
    await state.holdSettingsLoads()

    model.setTabThreshold(.oneHour)
    await eventually { await state.heldUpdateCount == 1 }          // the write has not stored yet
    var loaded = false
    let loading = Task {
      await model.load()
      loaded = true
    }
    await eventually {                                              // done, or read the old row and held
      let held = await state.heldSettingsLoadCount
      return loaded || held == 1
    }
    await state.releaseUpdates()
    await model.flush()                                             // the write finishes first
    await state.releaseSettingsLoads()
    await loading.value

    #expect(model.tabThreshold == .oneHour)
    #expect(model.littleArktThreshold == .thirtyDays)
    #expect(heard.allSatisfy { $0.tabThreshold(forProfile: ArchiveSettings.defaultProfile) == .oneHour })
  }

  /// A failed write keeps the change for this run and still brings the other stored field.
  @Test func aFailedWriteKeepsTheChangeOverTheStoredSettings() async {
    let state = FakeArchiveState()
    var stored = ArchiveSettings()
    stored.littleArcThreshold = .thirtyDays
    await state.setSettings(stored)
    await state.setFailsUpdates(true)
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    var heard: [ArchiveSettings] = []
    model.onChange = { heard.append($0) }

    model.setTabThreshold(.oneHour)                    // before any load: the Little Arkt value is the default
    await model.flush()

    #expect(model.tabThreshold == .oneHour)
    #expect(model.littleArktThreshold == .thirtyDays)
    #expect(heard.last == model.settings, "the timer hears the merged settings")
    #expect(await state.settingsUpdateCount == 0)
  }

  /// The write is tried again until it lands (#1069): one failure the retry fixes says nothing, repeated failure is
  /// reported once, and so is the recovery.
  @Test(arguments: [1, 3]) func aFailedWriteIsRetriedAndOnlyRepeatedFailureIsReported(failures: Int) async {
    let state = FakeArchiveState()
    let sleeper = ManualSleeper()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, retryDelays: [.seconds(1), .seconds(5)],
                                     sleep: sleeper.sleep,
                                     now: { Self.date })
    var reports: [Bool] = []
    model.onFailingChange = { reports.append($0) }
    await state.setFailsUpdates(true)

    model.setTabThreshold(.oneHour)
    for failure in 1...failures {
      await eventually { sleeper.parkedCount == 1 }
      #expect(sleeper.parkedDurations == [failure == 1 ? .seconds(1) : .seconds(5)])
      #expect(model.hasFailedSave)
      if failure == failures { await state.setFailsUpdates(false) }
      sleeper.resumeNext()
      await eventually { sleeper.parkedCount == 0 }
    }
    await eventually { !model.hasFailedSave }

    #expect(reports == (failures == 1 ? [] : [true, false]))
    #expect(await state.storedSettings.tabThreshold(forProfile: ArchiveSettings.defaultProfile) == .oneHour)
    #expect(await state.settingsUpdateCount == 1)
  }

  /// A quit does not wait for the next retry: `flush` tries at once, and gives up after one failure.
  @Test func flushTriesAtOnceAndAnswersAfterOneAttempt() async {
    let state = FakeArchiveState()
    let sleeper = ManualSleeper()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, sleep: sleeper.sleep, now: { Self.date })
    await state.setFailsUpdates(true)
    model.setTabThreshold(.oneHour)
    #expect(await model.flush() == false)
    #expect(await model.flush() == false)
    #expect(model.isFailing)

    await state.setFailsUpdates(false)
    #expect(await model.flush())
    #expect(!model.isFailing)
    #expect(await state.settingsUpdateCount == 1)
    #expect(await model.flush(), "nothing left")
  }

  /// A new change does not wait behind the retry of an older one, and both land.
  @Test func aNewChangeRetriesTheOlderOneAtOnce() async {
    let state = FakeArchiveState()
    let sleeper = ManualSleeper()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, sleep: sleeper.sleep, now: { Self.date })
    await state.setFailsUpdates(true)
    model.setTabThreshold(.oneHour)
    await eventually { sleeper.parkedCount == 1 }

    await state.setFailsUpdates(false)
    model.setLittleArktThreshold(.never)
    await eventually { !model.hasUnsavedChanges }

    let stored = await state.storedSettings
    #expect(stored.tabThreshold(forProfile: ArchiveSettings.defaultProfile) == .oneHour)
    #expect(stored.littleArcThreshold == .never)
    #expect(model.settings == stored)
  }

  @Test func flushStoresEveryQueuedChange() async {
    let state = FakeArchiveState()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    await state.holdUpdates()
    model.setTabThreshold(.oneHour)
    await eventually { await state.heldUpdateCount == 1 }
    model.setLittleArktThreshold(.never)               // waits for the write under way
    var stored: Bool?
    let flush = Task { stored = await model.flush() }
    #expect(stored == nil)
    await state.releaseUpdates()
    await flush.value
    #expect(stored == true)
    #expect(await state.settingsUpdateCount == 2)
    #expect(!model.hasUnsavedChanges)
  }

  /// A flush during an attempt answers with that attempt.
  @Test func flushDuringAnAttemptAnswersWithItsResult() async {
    let state = FakeArchiveState()
    let sleeper = ManualSleeper()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, sleep: sleeper.sleep, now: { Self.date })
    await state.setFailsUpdates(true)
    await state.holdUpdates()
    model.setTabThreshold(.oneHour)
    await eventually { await state.heldUpdateCount == 1 }
    var stored: Bool?
    let flush = Task { stored = await model.flush() }
    for _ in 0..<20 { await Task.yield() }
    #expect(stored == nil)
    await state.releaseUpdates()
    await flush.value
    #expect(stored == false)
    #expect(model.hasUnsavedChanges)
    await eventually { sleeper.parkedCount == 1 }      // the retries go on
  }

  /// SIGTERM: the main actor never runs again, so the changes are written while it waits.
  @Test func flushBlockingStoresEveryChangeWhileTheMainActorWaits() async {
    let state = FakeArchiveState()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    #expect(model.flushBlocking(atMost: .seconds(1)), "nothing to store")
    model.setTabThreshold(.oneHour)
    model.setLittleArktThreshold(.never)
    #expect(model.flushBlocking(atMost: .seconds(60)))
    let stored = await state.storedSettings
    #expect(stored.tabThreshold(forProfile: ArchiveSettings.defaultProfile) == .oneHour)
    #expect(stored.littleArcThreshold == .never)
    await model.flush()                                // a cancelled quit: written once more, same values
    #expect(await state.storedSettings == stored)
    #expect(!model.hasUnsavedChanges)
  }

  /// Changes of one row that wait together are stored in one write, so a write repeated after `flushBlocking` never
  /// puts the older value back.
  @Test func changesThatWaitTogetherAreStoredTogether() async {
    let state = FakeArchiveState()
    let sleeper = ManualSleeper()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, sleep: sleeper.sleep, now: { Self.date })
    await state.setFailsUpdates(true)
    model.setTabThreshold(.oneHour)
    model.setTabThreshold(.never)
    await eventually { sleeper.parkedCount == 1 }
    await state.setFailsUpdates(false)
    #expect(await model.flush())
    #expect(await state.settingsUpdateCount == 1)
    #expect(await state.storedSettings.tabThreshold(forProfile: ArchiveSettings.defaultProfile) == .never)
  }

  @Test func aFailedLoadKeepsTheDefaults() async {
    let state = FakeArchiveState()
    await state.setFailsLoads(true)
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    await model.load()
    #expect(model.settings == ArchiveSettings())
  }

  // MARK: Settings services

  @Test func theRowsReadAndWriteTitles() async {
    let state = FakeArchiveState()
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    await model.load()
    let rows = model.settingsRows

    #expect(rows.tabsAfter() == "12 hours")
    #expect(rows.littleArktAfter() == "6 hours")
    rows.setTabsAfter("7 days")
    rows.setLittleArktAfter("Never")
    rows.setTabsAfter("not a duration")

    #expect(model.tabThreshold == .sevenDays)
    #expect(model.littleArktThreshold == .never)
    #expect(rows.tabsAfter() == "7 days")
    #expect(rows.littleArktAfter() == "Never")
  }

  /// Settings changes Default only: another profile keeps the time it follows (#611), also after a reset.
  @Test func aChangeToDefaultLeavesTheOtherProfilesAlone() async {
    let state = FakeArchiveState()
    var stored = ArchiveSettings()
    stored.setTabThreshold(
      .sevenDays, forProfile: ArchiveSettings.defaultProfile, scope: .thisProfile, knownProfiles: [])
    await state.setSettings(stored)
    var ids = [ArchiveSettings.defaultProfile, "work"]
    let model = ArchiveSettingsModel(state: state, profiles: { ids }, now: { Self.date })
    await model.load()

    model.setTabThreshold(.oneHour)
    ids.append("home")                                 // made after the change: follows Default until the next one
    model.settingsRows.reset()
    await model.flush()

    let saved = await state.storedSettings
    #expect(saved.tabThresholdsByProfile
      == [ArchiveSettings.defaultProfile: .tabsDefault, "work": .sevenDays, "home": .oneHour])
    #expect(model.settings == saved)
  }

  /// Reset all settings (#617): the two rows Settings edits go back to 12 hours and 6 hours, in one change that is
  /// stored; another profile's own threshold is not a row here and stays.
  @Test func resetReturnsTheTwoRowsToTheirDefaultsAndKeepsOtherProfiles() async {
    let state = FakeArchiveState()
    var stored = ArchiveSettings()
    stored.setTabThreshold(.oneHour, forProfile: ArchiveSettings.defaultProfile, scope: .thisProfile, knownProfiles: [])
    stored.setTabThreshold(.thirtyDays, forProfile: "work", scope: .thisProfile, knownProfiles: [])
    stored.littleArcThreshold = .never
    await state.setSettings(stored)
    let model = ArchiveSettingsModel(state: state, profiles: { [] }, now: { Self.date })
    await model.load()
    var heard: [ArchiveSettings] = []
    model.onChange = { heard.append($0) }

    model.settingsRows.reset()

    #expect(model.tabThreshold == .tabsDefault)
    #expect(model.littleArktThreshold == .littleArcDefault)
    #expect(heard.count == 1, "one change for both rows")
    await model.flush()
    let saved = await state.storedSettings
    #expect(saved.tabThreshold(forProfile: ArchiveSettings.defaultProfile) == .tabsDefault)
    #expect(saved.littleArcThreshold == .littleArcDefault)
    #expect(saved.tabThreshold(forProfile: "work") == .thirtyDays)
  }
}

/// Yields until `condition` holds; records an issue if it never does.
@MainActor
private func eventually(
  _ condition: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
  for _ in 0..<20_000 {
    if await condition() { return }
    await Task.yield()
  }
  Issue.record("condition never became true", sourceLocation: sourceLocation)
}
