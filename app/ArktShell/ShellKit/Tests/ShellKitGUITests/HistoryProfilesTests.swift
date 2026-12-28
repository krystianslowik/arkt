import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The profile picker of the Library's History (#101, design/library-history, Profiles).
@MainActor
final class HistoryProfilesTests: XCTestCase {
  private let work = EngineProfileID("work")
  private let settings = AppSettings.ephemeral()
  private var histories: [EngineProfileID: GatedHistory] = [:]
  private var listed: [HistoryProfile] = []
  private var front = EngineProfileID.default
  private var changed: (@MainActor () -> Void)?
  private var opensNothing: Set<EngineProfileID> = []
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var holdsOpening = false
  private var spoken: [String] = []
  private var library: LibraryWindowController!
  private var section: HistorySectionController!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    listed = [HistoryProfile(id: .default, name: "Default"), HistoryProfile(id: work, name: "Work")]
    visit("home", in: .default, hoursAgo: 1)
    visit("shared", in: .default, hoursAgo: 2)
    visit("report", in: work, hoursAgo: 1)
    visit("shared", in: work, hoursAgo: 2)
    visit("plan", in: work, hoursAgo: 3)
  }

  override func tearDown() async throws {
    for opening in waiting { opening.resume() }
    waiting = []
    for history in histories.values { history.release() }
    if let window = library?.window {
      for sheet in window.sheets { window.endSheet(sheet) }
      window.close()
    }
    (library, section, changed) = (nil, nil, nil)
  }

  private func visit(_ name: String, in profile: EngineProfileID, hoursAgo: Double) {
    if histories[profile] == nil {
      let memory = MemoryBrowsingHistory()
      memory.calendar = .sample
      memory.now = { ArchiveRow.sampleNow }
      histories[profile] = GatedHistory(memory)
    }
    histories[profile]?.memory.record(URL(string: "https://\(name).example/")!, title: name,
                                      at: ArchiveRow.sampleNow.addingTimeInterval(-hoursAgo * 3_600))
  }

  private func open() async throws {
    settings.libraryLastSection = .history
    section = HistorySectionController(history: try XCTUnwrap(histories[.default]))
    section.now = { ArchiveRow.sampleNow }
    section.calendar = { .sample }
    section.searchDebounce = .zero
    section.reduceMotion = { true }
    section.removalMotion = {
      var motion = HistoryMotion.removal(reduceMotion: $0)
      motion.duration = 0
      return motion
    }
    section.announce = { [unowned self] text, _ in spoken.append(text) }
    section.profiles = HistoryProfiles(
      all: { [unowned self] in listed }, front: { [unowned self] in front },
      history: { [unowned self] profile in
        if holdsOpening { await withCheckedContinuation { waiting.append($0) } }
        return opensNothing.contains(profile) ? nil : histories[profile]
      },
      observe: { [unowned self] handler in
        changed = handler
        return SidebarObservation {}
      })
    library = LibraryWindowController(model: DownloadsModel(engine: InMemoryEngine(), settings: settings),
                                      settings: settings, history: section)
    library.show(section: .history)
    if !holdsOpening { await section.pendingLoad?.value }
    layOut()
  }

  private func layOut() { library.window?.contentView?.layoutSubtreeIfNeeded() }

  /// Picks a profile in the pop-up, as a click on its item does.
  private func pick(_ index: Int) async {
    section.profilePopUp.selectItem(at: index)
    section.profilePopUp.sendAction(section.profilePopUp.action, to: section.profilePopUp.target)
    if !holdsOpening { await section.pendingLoad?.value }
    layOut()
  }

  private var pages: [String] { section.visits.map(\.title) }

  // MARK: The picker

  func testOneProfileHasNoPicker() async throws {
    listed = [listed[0]]
    front = work                                     // no such profile to choose
    try await open()
    XCTAssertTrue(section.profilePopUp.isHidden)
    XCTAssertNil(section.shownProfile)
    XCTAssertEqual(pages, ["home", "shared"])
  }

  func testThePickerStandsLeftOfTheSearchField() async throws {
    listed.append(HistoryProfile(id: EngineProfileID("long"), name: "The old client with a very long name indeed"))
    front = work
    try await open()
    let picker = section.profilePopUp
    XCTAssertFalse(picker.isHidden)
    XCTAssertEqual(picker.itemTitles, listed.map(\.name))
    XCTAssertEqual(picker.toolTip, "Profile: Work")
    XCTAssertEqual(picker.accessibilityLabel(), "Profile: Work")
    XCTAssertEqual(picker.frame.maxX, section.searchField.frame.minX - 8)
    XCTAssertEqual(picker.frame.midY, section.searchField.frame.midY)
    XCTAssertEqual(picker.frame.height, 28)
    XCTAssertLessThan(picker.frame.width, 208)

    await pick(2)
    XCTAssertEqual(picker.frame.width, 208)
    XCTAssertEqual(picker.frame.maxX, section.searchField.frame.minX - 8)
    XCTAssertEqual(picker.toolTip, "Profile: The old client with a very long name indeed")

    library.select(.downloads)
    XCTAssertTrue(picker.isHidden)
    library.select(.history)
    XCTAssertFalse(picker.isHidden)
  }

  func testTheChoiceLastsUntilTheLibraryCloses() async throws {
    front = work
    try await open()
    XCTAssertEqual(section.shownProfile, listed[1])
    XCTAssertEqual(pages, ["report", "shared", "plan"])
    await pick(0)
    XCTAssertEqual(pages, ["home", "shared"])

    library.select(.downloads)
    library.select(.history)
    await section.pendingLoad?.value
    XCTAssertEqual(section.shownProfile?.id, .default, "another section in between changes nothing")
    library.show(section: .history)
    await section.pendingLoad?.value
    XCTAssertEqual(section.shownProfile?.id, .default)

    library.window?.close()
    library.show(section: .history)
    await section.pendingLoad?.value
    XCTAssertEqual(section.shownProfile?.id, work, "the Space in front again")
    XCTAssertEqual(pages, ["report", "shared", "plan"])
  }

  func testARenamedAndADeletedProfile() async throws {
    front = work
    try await open()
    listed[1].name = "Office"
    changed?()
    XCTAssertEqual(section.shownProfile?.name, "Office")
    XCTAssertEqual(section.profilePopUp.titleOfSelectedItem, "Office")
    XCTAssertEqual(pages, ["report", "shared", "plan"], "a name reads nothing again")

    library.window?.makeFirstResponder(section.profilePopUp)
    listed.removeLast()
    changed?()
    XCTAssertTrue(pages.isEmpty, "nothing of the deleted profile stays")
    await section.pendingLoad?.value
    XCTAssertEqual(pages, ["home", "shared"])
    XCTAssertNil(section.shownProfile)
    XCTAssertTrue(section.profilePopUp.isHidden)
    XCTAssertTrue(library.window?.firstResponder === section.tableView)
  }

  // MARK: One profile at a time

  func testSearchDeleteAndCountKeepToTheShownProfile() async throws {
    try await open()
    section.setSearchText("shared")
    await section.pendingLoad?.value
    section.tableView.selectRowIndexes([1], byExtendingSelection: false)
    await pick(1)
    XCTAssertEqual(section.searchField.stringValue, "shared", "the search stays")
    XCTAssertEqual(pages, ["shared"])
    XCTAssertEqual(section.resultsLabel.stringValue, HistoryText.results(1))
    XCTAssertEqual(section.footerLabel.stringValue, HistoryText.visits(3))
    XCTAssertEqual(section.tableView.numberOfSelectedRows, 0)

    section.tableView.selectRowIndexes([1], byExtendingSelection: false)
    section.deleteSelected()
    for deletion in section.pendingDeletions.values { await deletion.value }
    await section.pendingLoad?.value
    let left = try await XCTUnwrap(histories[work]).count(matching: .init())
    let kept = try await XCTUnwrap(histories[.default]).count(matching: .init())
    XCTAssertEqual([left, kept], [2, 2])
    await pick(0)
    XCTAssertEqual(pages, ["shared"], "still in the other profile")

    visit("shared-too", in: work, hoursAgo: 0)       // a change of the profile that is not shown
    XCTAssertEqual(pages, ["shared"])
  }

  /// What is being deleted in one profile hides nothing in the next, and its failure brings nothing back there.
  func testADeletionOnItsWayStaysWithItsProfile() async throws {
    front = work
    try await open()
    let history = try XCTUnwrap(histories[work])
    (history.holdsDeletions, history.failsDeletions) = (true, true)
    section.tableView.selectRowIndexes([2], byExtendingSelection: false)
    section.deleteSelected()
    let deletions = Array(section.pendingDeletions.values)
    await suspendUntil("the engine deletes") { !history.held.isEmpty }
    await pick(0)
    XCTAssertEqual(pages, ["home", "shared"])
    history.release()
    for deletion in deletions { await deletion.value }
    await section.pendingLoad?.value
    XCTAssertEqual(pages, ["home", "shared"])
    XCTAssertEqual(section.toasts.current?.text, "History in Work could not be deleted.")
  }

  /// The end of a deletion names its profile when another one shows, and says nothing about one that is gone.
  func testTheEndOfADeletionNamesTheProfileThatIsNotShown() async throws {
    front = work
    try await open()
    let history = try XCTUnwrap(histories[work])
    func deleteTheFirst() async -> [Task<Void, Never>] {
      section.tableView.selectRowIndexes([1], byExtendingSelection: false)
      section.deleteSelected()
      let deletions = Array(section.pendingDeletions.values)
      await suspendUntil("the engine deletes") { !history.held.isEmpty }
      return deletions
    }
    history.holdsDeletions = true
    var deletions = await deleteTheFirst()
    history.release()
    for deletion in deletions { await deletion.value }
    await section.pendingLoad?.value
    XCTAssertEqual(spoken, ["1 page deleted"])

    deletions = await deleteTheFirst()
    await pick(0)
    history.release()
    for deletion in deletions { await deletion.value }
    await section.pendingLoad?.value
    XCTAssertEqual(spoken, ["1 page deleted", "1 page deleted in Work"])

    await pick(1)
    deletions = await deleteTheFirst()
    listed.removeLast()
    changed?()
    history.release()
    for deletion in deletions { await deletion.value }
    await section.pendingLoad?.value
    XCTAssertEqual(spoken.count, 2, "nothing about a profile that is gone")
  }

  func testTheDeleteDayQuestionOfADeletedProfileDeletesNothing() async throws {
    front = work
    try await open()
    guard case .day(let day)? = section.entries.first else { return XCTFail("no day") }
    section.askToDelete(day)
    await section.pendingCount?.value
    let sheet = try XCTUnwrap(section.deleteDaySheet)
    listed.removeLast()
    changed?()
    XCTAssertNil(section.deleteDaySheet, "the question goes with its profile")
    XCTAssertNil(library.window?.attachedSheet)
    await section.pendingLoad?.value
    sheet.onFinish?(true)
    XCTAssertTrue(section.pendingDeletions.isEmpty)
    XCTAssertEqual(pages, ["home", "shared"])
  }

  // MARK: A minimized Library

  /// Ordered out here, which is as little visible as in the Dock, without the system's animation.
  func testAMinimizedLibraryLetsGoOfADeletedProfileAndReadsWhenItIsBack() async throws {
    front = work
    try await open()
    let window = try XCTUnwrap(library.window)
    window.orderOut(nil)
    listed.removeLast()
    changed?()
    XCTAssertTrue(pages.isEmpty, "nothing of the deleted profile stays")
    XCTAssertNil(section.shownProfile)
    XCTAssertTrue(section.profilePopUp.isHidden)

    NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: NSWindow())
    XCTAssertEqual(section.load.phase, .firstPage(changed: false), "another window came back: nothing is read")
    XCTAssertTrue(pages.isEmpty)
    window.orderFront(nil)
    NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: window)
    await section.pendingLoad?.value
    XCTAssertEqual(pages, ["home", "shared"])
  }

  func testALateListDoesNotComeBackInAMinimizedLibrary() async throws {
    front = work
    try await open()
    let history = try XCTUnwrap(histories[work])
    history.holdsReads = true
    section.setSearchText("shared")
    await suspendUntil("the search reads") { !history.held.isEmpty }
    let late = section.pendingLoad
    library.window?.orderOut(nil)
    listed.removeLast()
    changed?()
    history.holdsReads = false
    history.release()
    await late?.value
    XCTAssertTrue(pages.isEmpty)
    XCTAssertTrue(section.emptyState.isHidden, "and no word about a failure")
  }

  /// The same after the app was hidden.
  func testAMinimizedOrHiddenLibraryReadsWhatChangedMeanwhile() async throws {
    try await open()
    let window = try XCTUnwrap(library.window)
    var expected = ["home", "shared"]
    for (index, back) in [NSWindow.didDeminiaturizeNotification, NSApplication.didUnhideNotification].enumerated() {
      window.orderOut(nil)
      visit("new\(index)", in: .default, hoursAgo: 0.5 - Double(index) / 10)
      await section.pendingLoad?.value
      XCTAssertEqual(pages, expected)
      window.orderFront(nil)
      NotificationCenter.default.post(name: back, object: nil)
      await section.pendingLoad?.value
      expected.insert("new\(index)", at: 0)
      XCTAssertEqual(pages, expected)
    }
  }

  /// Another profile's list was read at another time (#631): its Delete Day must not go by the old one.
  func testTheTimeOfTheReadGoesWithTheProfile() async throws {
    try await open()
    XCTAssertNotNil(section.listRead)
    holdsOpening = true
    await pick(1)
    XCTAssertNil(section.listRead)
  }

  /// A read of the old profile that comes back late.
  func testALateListOfTheOldProfileIsDropped() async throws {
    try await open()
    let history = try XCTUnwrap(histories[.default])
    history.holdsReads = true
    section.setSearchText("shared")
    await suspendUntil("the search reads") { !history.held.isEmpty }
    let late = section.pendingLoad
    await pick(1)
    history.holdsReads = false
    history.release()
    await late?.value
    XCTAssertEqual(pages, ["shared"])
    XCTAssertEqual(section.footerLabel.stringValue, HistoryText.visits(3))
    XCTAssertEqual(section.shownProfile?.id, work)
  }

  // MARK: A profile that is not open yet

  func testAProfileThatDoesNotOpenSaysSoAndCanBeTriedAgain() async throws {
    try await open()
    opensNothing = [work]
    await pick(1)
    XCTAssertTrue(pages.isEmpty)
    XCTAssertFalse(section.emptyState.isHidden)
    XCTAssertFalse(section.tryAgainPill.isHidden)
    opensNothing = []
    section.tryAgain(nil)
    await section.pendingLoad?.value
    XCTAssertEqual(pages, ["report", "shared", "plan"])
    XCTAssertTrue(section.tryAgainPill.isHidden)
  }

  func testAProfileThatOpensLateDoesNotReplaceTheNextChoice() async throws {
    try await open()
    holdsOpening = true
    await pick(1)
    await suspendUntil("the profile opens") { self.waiting.count == 1 }
    XCTAssertTrue(pages.isEmpty, "no rows of the old profile under the new name")
    XCTAssertTrue(section.emptyState.isHidden, "and no word before the answer")
    let late = section.pendingLoad
    await pick(0)
    await suspendUntil("Default is asked for") { self.waiting.count == 2 }
    guard waiting.count == 2 else { return }
    waiting.removeFirst().resume()                   // Work, which nobody waits for any more
    await late?.value
    XCTAssertTrue(pages.isEmpty)
    let next = section.pendingLoad
    waiting.removeFirst().resume()
    await next?.value
    XCTAssertEqual(pages, ["home", "shared"])
    XCTAssertEqual(section.shownProfile?.id, .default)
  }

  // MARK: Clear browsing data (#637)

  func testTheLinkIsHiddenForAProfileThatCannotBeCleared() async throws {
    let engine = InMemoryEngine()
    engine.dataClearing = InMemoryDataClearing()
    front = work
    try await open()
    section.clearBrowsingData(with: BrowsingDataClearers(engine: engine))
    XCTAssertTrue(section.clearLink.isHidden)
    await pick(0)
    XCTAssertFalse(section.clearLink.isHidden)
    await pick(1)
    XCTAssertTrue(section.clearLink.isHidden)
  }

  /// The link clears the profile whose history shows, and the sheet names it.
  func testTheLinkClearsTheProfileShown() async throws {
    let engine = InMemoryEngine()
    let data = [EngineProfileID.default, work].map { _ in InMemoryDataClearing([.init(.history, at: .now)]) }
    engine.dataClearing = data[0]
    engine.dataClearingOfProfiles[work] = data[1]
    front = work
    try await open()
    section.clearBrowsingData(with: BrowsingDataClearers(engine: engine))
    let window = try XCTUnwrap(library.window)
    for (index, name) in [(1, "Work"), (0, "Default")] {
      if index == 0 { await pick(0) }
      section.clearLink.performClick(nil)
      let sheet = try XCTUnwrap(window.attachedSheet?.windowController as? ClearBrowsingDataSheet)
      XCTAssertEqual(sheet.content.profileLabel?.stringValue, "Profile: \(name)")
      await browserDataImportUntil("the count") { sheet.model.state.estimate != nil }
      XCTAssertEqual(data[0].entries.count, 1, "not cleared by the other profile's sheet")
      sheet.content.clearButton.performClick(nil)
      await browserDataImportUntil("the sheet closing") { window.attachedSheet == nil }
      XCTAssertTrue(data[index].entries.isEmpty)
    }
  }
}
