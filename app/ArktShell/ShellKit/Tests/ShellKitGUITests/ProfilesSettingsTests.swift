import AppKit
import Archive
import CoreBridge
import CoreTestSupport
import EngineAPI
@testable import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Settings > Spaces and Profiles with profiles (#611, design/profiles) in the real Settings window, over the real
/// sidebar, archive and browser windows and an engine that offers profiles. Space Home uses Default, Office uses Work,
/// and no Space uses Old.
@MainActor
final class ProfilesSettingsTests: XCTestCase {
  private var fixtures: [Fixture] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for fixture in fixtures { fixture.close() }
    fixtures = []
  }

  @MainActor
  private final class Fixture {
    let engine = InMemoryEngine()
    let source: ModelSidebarSource
    let set: ShellWindowSet
    let archive: ArchiveCoordinator
    let archived = FakeArchiveStore()
    let times: ArchiveSettingsModel
    let model: ProfilesModel
    let settings: SettingsWindowController
    let home: SpaceID, office: SpaceID
    let work: String, old: String
    var questions: [SpaceProfileQuestion] = []
    /// What the question before a Space's change is answered with; nil: it stays open.
    var agrees: Bool? = true
    var openQuestion: (@MainActor (Bool) -> Void)?
    /// Puts the sheets back in place of the answers above.
    private(set) var showsSheets: @MainActor () -> Void = {}
    private let suite = "dev.arkt.tests.profiles.\(UUID().uuidString)"

    init(offers: Bool = true, onlyDefault: Bool = false, oneSpace: Bool = false) throws {
      var sidebar = SidebarModel.Sidebar()
      work = onlyDefault ? "" : try sidebar.addProfile(name: "Work")
      old = onlyDefault ? "" : try sidebar.addProfile(name: "Old")
      home = sidebar.addSpace(title: "Home")
      office = oneSpace ? home : sidebar.addSpace(title: "Office", profile: onlyDefault ? "default" : work)
      try sidebar.addTab(url: EngineWorld.url("h"), title: "H", in: .today(home))
      try sidebar.addTab(url: EngineWorld.url("w"), title: "W", in: .today(office))
      source = ModelSidebarSource(sidebar: sidebar, now: { EngineWorld.now })
      engine.offersProfiles = offers
      engine.openProfiles = [EngineProfileID(work), EngineProfileID(old)]
      set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
      archive = ArchiveCoordinator(source: source, store: archived, now: { EngineWorld.now })
      times = ArchiveSettingsModel(state: FakeArchiveState(),
                                   profiles: { [source] in source.sidebar.profiles.map(\.id) },
                                   now: { EngineWorld.now })
      model = ProfilesModel(source: source, archive: archive, times: times, engine: engine, windows: set)
      var services = SettingsServices()
      services.shortcutsMenu = { NSMenu() }
      services.isSystemShortcut = { _ in false }
      services.archiveRows = times.settingsRows
      services.spaces = { [source] in SettingsSpaceSummary.list(from: source) }
      services.profiles = model
      services.passwordPage = { EngineWorld.url("passwords") }
      services.openInBrowser = { _ in }
      services.dataProfiles = model.forSettings()
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      settings = SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
      let mover = set.profileMover, sheets = mover.askForSpace
      showsSheets = { mover.askForSpace = sheets }
      mover.askForSpace = { [unowned self] question, _, answer in
        questions.append(question)
        if let agrees { answer(agrees) } else { openQuestion = answer }
      }
      settings.show(pane: .spaces)
    }

    func close() {
      settings.profileSheet?.dismiss()
      settings.window?.close()
      for controller in set.controllers { controller.close() }
      set.closeAllForTesting()
      UserDefaults().removePersistentDomain(forName: suite)
    }

    // MARK: Reading and pressing

    private static func view(_ identifier: String, in root: NSView) -> NSView? {
      if root.accessibilityIdentifier() == identifier { return root }
      for child in root.subviews { if let hit = view(identifier, in: child) { return hit } }
      return nil
    }

    func control<T: NSView>(_ setting: String, as type: T.Type = NSButton.self, file: StaticString = #filePath,
                            line: UInt = #line) throws -> T {
      let root = try XCTUnwrap(settings.window?.contentView)
      let found = Self.view(AXID.Settings.control("spaces", setting), in: root)
      return try XCTUnwrap(found as? T, "no \(setting)", file: file, line: line)
    }

    func has(_ setting: String) -> Bool {
      settings.window?.contentView.flatMap { Self.view(AXID.Settings.control("spaces", setting), in: $0) } != nil
    }

    func press(_ setting: String) throws { try control(setting).performClick(nil) }

    func press(_ setting: String, pane: String) throws {
      let root = try XCTUnwrap(settings.window?.contentView)
      let view = SettingsWindowController.view(AXID.Settings.control(pane, setting), in: root)
      try XCTUnwrap(view as? NSButton).performClick(nil)
    }

    func picker(_ space: SpaceID) throws -> SettingsPopUpButton {
      try control("profileOf.\(space.uuidString)", as: SettingsPopUpButton.self)
    }

    func time(_ profile: String) throws -> SettingsPopUpButton {
      try control("archiveAfter.\(profile)", as: SettingsPopUpButton.self)
    }

    var texts: [String] { settings.visibleTexts() }
    var names: [String] { source.sidebar.profiles.map(\.name) }
    func threshold(_ profile: String) -> AutoArchiveThreshold { times.settings.tabThreshold(forProfile: profile) }

    func name() throws -> SettingsProfileNameField { try XCTUnwrap(settings.profileNameField) }

    /// Types `text` over the name, as the field editor reports it.
    func type(_ text: String) throws {
      let field = try name()
      settings.window?.makeFirstResponder(field.field)
      field.text = text
    }

    func key(_ selector: Selector) throws {
      let field = try name()
      let editor = try XCTUnwrap(field.field.currentEditor() as? NSTextView)
      _ = field.control(field.field, textView: editor, doCommandBy: selector)
    }

    func answer(_ button: KeyPath<DialogSheetView, ArchivePillButton?>) throws {
      try XCTUnwrap(try XCTUnwrap(settings.profileSheet).view[keyPath: button]).performClick(nil)
    }

    func confirm() throws { try XCTUnwrap(settings.profileSheet).view.primaryButton.performClick(nil) }

    var focused: String? { (settings.window?.firstResponder as? NSView)?.accessibilityIdentifier() }
  }

  private func make(offers: Bool = true, onlyDefault: Bool = false, oneSpace: Bool = false) throws -> Fixture {
    let fixture = try Fixture(offers: offers, onlyDefault: onlyDefault, oneSpace: oneSpace)
    fixtures.append(fixture)
    return fixture
  }

  private static let returnKey = #selector(NSResponder.insertNewline(_:))
  private static let escape = #selector(NSResponder.cancelOperation(_:))

  // MARK: What shows

  /// What the Library's History chooses from (#631): the profiles in the order here, each with its own history.
  func testTheHistoryGetsTheProfilesOfTheEngine() async throws {
    let f = try make()
    f.engine.offersBrowsingHistory = true
    let profiles = f.model.forHistory(), work = EngineProfileID(f.work)
    XCTAssertEqual(profiles.all().map(\.name), ["Default", "Work", "Old"])
    XCTAssertEqual(profiles.front(), .default, "no window")
    let window = f.set.openWindow(opensFirstTab: false)
    window.sidebarController.showSpace(f.office)
    XCTAssertEqual(profiles.front(), work)

    f.engine.openProfiles = [.default]
    let history = await profiles.history(work)
    XCTAssertTrue(f.engine.isProfileOpen(work), "opened for it")
    XCTAssertTrue(history === f.engine.browsingHistory(of: work))
    var changes = 0
    let observation = profiles.observe { changes += 1 }
    f.model.rename(f.work, to: "Client")
    XCTAssertEqual(changes, 1)
    XCTAssertEqual(profiles.all().map(\.name), ["Default", "Client", "Old"])
    let isDeleted = await f.model.delete(f.old).value
    XCTAssertTrue(isDeleted)
    XCTAssertEqual(changes, 2)
    XCTAssertEqual(profiles.all().map(\.name), ["Default", "Client"])
    observation.cancel()

    f.engine.offersProfiles = false
    XCTAssertTrue(profiles.all().isEmpty, "nothing about profiles while the engine has one")
  }

  func testNothingAboutProfilesWhileTheEngineHasOne() throws {
    let f = try make(offers: false)
    XCTAssertFalse(f.has("newProfile"))
    XCTAssertFalse(f.has("profile.default"))
    XCTAssertFalse(f.has("profileOf.\(f.home.uuidString)"))
    XCTAssertTrue(f.texts.contains("Archive Today tabs after"))
    XCTAssertFalse(f.texts.contains("Profiles"))
  }

  func testTheNotesSayWhatAProfileIsAndWhereASpaceIsNamed() throws {
    let header = "Change a Space\u{2019}s name, icon and theme from its header in the sidebar."
    let one = try make(onlyDefault: true)
    XCTAssertTrue(one.texts.contains("A Space is a set of tabs. Yours all use one profile. " + header))
    XCTAssertTrue(one.texts.contains("A profile is who you are to websites: sign-ins, history, extensions and "
      + "Favorites. One is enough, unless you have a second account."))
    let single = try make(onlyDefault: true, oneSpace: true)
    XCTAssertTrue(single.texts.contains("A Space is a set of tabs. Yours uses one profile. " + header))
    let several = try make()
    XCTAssertTrue(several.texts.contains("Spaces with the same profile share sign-ins. " + header))
    XCTAssertTrue(several.texts.contains(
      "A profile is who you are to websites: sign-ins, history, extensions and Favorites."))
    let note = "For a second account, such as work mail. It starts empty: no sign-ins, extensions or Favorites."
    XCTAssertFalse(several.texts.contains(note))
    try several.press("newProfile")
    XCTAssertTrue(several.texts.contains(note))
    let without = try make(offers: false)
    XCTAssertTrue(without.texts.contains("A Space is a set of tabs. All your Spaces share your sign-ins. " + header))
    XCTAssertFalse(without.texts.contains { $0.contains("profile share") || $0.contains("who you are") })
  }

  func testOneProfileHasNoPickersAndKeepsTheArchiveRow() throws {
    let f = try make(onlyDefault: true)
    XCTAssertFalse(f.has("profileOf.\(f.home.uuidString)"))
    XCTAssertTrue(f.has("newProfile"))
    XCTAssertTrue(f.texts.contains("Used by Home and Office"))
    try f.press("profile.default")
    XCTAssertFalse(f.has("archiveAfter.default"), "the Archive group has it")
    XCTAssertTrue(f.texts.contains("Archive Today tabs after"))
    XCTAssertTrue(f.texts.contains(SettingsWindowController.defaultProfileNote))
    XCTAssertFalse(f.has("deleteProfile.default"))
  }

  func testEachSpaceHasAPickerAndOneProfileIsOpenAtATime() throws {
    let f = try make()
    XCTAssertEqual(try f.picker(f.home).selectedTitle, "Default")
    XCTAssertEqual(try f.picker(f.office).selectedTitle, "Work")
    XCTAssertEqual(try f.picker(f.office).accessibilityLabel(), "Profile for Office")
    XCTAssertEqual(try f.control("profile.\(f.work)").accessibilityLabel(), "Work, profile, used by Office")
    try f.press("profile.\(f.work)")
    XCTAssertTrue(f.has("archiveAfter.\(f.work)"))
    XCTAssertFalse(try f.control("deleteProfile.\(f.work)").isEnabled)
    XCTAssertTrue(f.texts.contains("Used by Office. Give that Space another profile first."))
    try f.press("profile.\(f.old)")
    XCTAssertFalse(f.has("archiveAfter.\(f.work)"))
    XCTAssertTrue(try f.control("deleteProfile.\(f.old)").isEnabled)
    try f.press("profile.\(f.old)")
    XCTAssertFalse(f.has("profileName"))
  }

  /// An open profile names its Spaces in full while there is room for them.
  func testAShortSpaceNameIsNotCut() throws {
    let f = try make()
    try f.press("profile.\(f.work)")
    let content = try XCTUnwrap(f.settings.window?.contentView)
    content.layoutSubtreeIfNeeded()
    var views = [content], list: SettingsProfileSpacesView?
    while let view = views.popLast(), list == nil {
      list = view as? SettingsProfileSpacesView
      views += view.subviews
    }
    let labels = try XCTUnwrap(list).subviews.compactMap { $0 as? NSTextField }
    XCTAssertEqual(labels.map(\.stringValue), ["Office"])
    for label in labels {
      let cell = try XCTUnwrap(label.cell)
      XCTAssertEqual(cell.expansionFrame(withFrame: label.bounds, in: label), .zero, "\(label.stringValue) is cut")
    }
  }

  /// A change made elsewhere shows, and the text being typed stays.
  func testTypingSurvivesAChangeFromElsewhere() throws {
    let f = try make()
    try f.press("profile.\(f.old)")
    try f.type("Old cli")
    f.engine.beginDownload(url: EngineWorld.url("file"), filename: "file", totalBytes: 10)
    _ = try f.source.addSpace(title: "Trips")
    waitUntil("the new Space's picker") { f.texts.contains("Trips") }
    XCTAssertEqual(try f.name().text, "Old cli")
    XCTAssertTrue(try f.name().isEditing)
    XCTAssertEqual(f.names, ["Default", "Work", "Old"])
  }

  // MARK: Names

  func testReturnSavesANameAndATakenOneShowsAtOnce() throws {
    let f = try make()
    try f.press("profile.\(f.old)")
    try f.type("work")
    XCTAssertTrue(f.texts.contains("Another profile is called \u{201C}Work\u{201D}."))
    try f.key(Self.returnKey)
    XCTAssertEqual(f.names, ["Default", "Work", "Old"])
    try f.type("")
    XCTAssertFalse(f.texts.contains("A profile needs a name."), "the user may be retyping it")
    try f.key(Self.returnKey)
    XCTAssertTrue(f.texts.contains("A profile needs a name."))
    try f.type("  Client ")
    try f.key(Self.returnKey)
    XCTAssertEqual(f.names, ["Default", "Work", "Client"])
    XCTAssertEqual(try f.name().text, "Client")
    XCTAssertTrue(try f.name().isEditing)
  }

  func testLeavingSavesAGoodNameAndPutsTheOldOneBackForABadOne() throws {
    let f = try make()
    try f.press("profile.\(f.old)")
    try f.type("Work")
    f.settings.window?.makeFirstResponder(nil)
    XCTAssertEqual(try f.name().text, "Old")
    try f.type("Client")
    f.settings.window?.makeFirstResponder(nil)
    XCTAssertEqual(f.names.last, "Client")
    try f.type("Clients")
    f.settings.window?.close()
    XCTAssertEqual(f.names.last, "Clients")
    XCTAssertNil(f.settings.expandedProfileID)
  }

  /// The view under a click must outlast it: the pane is built again only after the click.
  func testLeavingTheNameKeepsTheViewsUntilTheClickIsOver() throws {
    let f = try make()
    try f.press("profile.\(f.old)")
    let delete = try f.control("deleteProfile.\(f.old)")
    try f.type("Client")
    f.settings.window?.makeFirstResponder(nil)
    XCTAssertTrue(try f.control("deleteProfile.\(f.old)") === delete)
    XCTAssertNotNil(delete.window)
    waitUntil("the row's new name") {
      (try? f.control("profile.\(f.old)").accessibilityLabel())?.hasPrefix("Client") == true
    }
  }

  func testEscapePutsTheNameBackThenClosesSettings() throws {
    let f = try make()
    try f.press("profile.\(f.old)")
    try f.type("Client")
    try f.key(Self.escape)
    XCTAssertEqual(try f.name().text, "Old")
    XCTAssertEqual(f.settings.window?.isVisible, true)
    try f.key(Self.escape)
    XCTAssertEqual(f.settings.window?.isVisible, false)
    XCTAssertEqual(f.names.last, "Old")
  }

  // MARK: A new profile

  func testANewProfileIsMadeByCreateAndTakesTheFocus() throws {
    let f = try make()
    try f.press("newProfile")
    XCTAssertEqual(try f.name().text, "New Profile")
    XCTAssertFalse(f.has("newProfile"))
    try f.type("Work")
    XCTAssertFalse(try f.control("createProfile").isEnabled)
    try f.type("Trips")
    try f.press("createProfile")
    XCTAssertEqual(f.names, ["Default", "Work", "Old", "Trips"])
    let made = try XCTUnwrap(f.source.sidebar.profiles.last)
    XCTAssertEqual(f.focused, AXID.Settings.control("spaces", "profile.\(made.id)"))
    XCTAssertFalse(f.has("profileName"), "the row stands closed")
    XCTAssertEqual(try f.picker(f.home).items, ["Default", "Work", "Old", "Trips"])
  }

  func testEscapeCancelsANewProfileAndASecondOneIsNumbered() throws {
    let f = try make()
    try f.press("newProfile")
    try f.key(Self.returnKey)
    try f.press("newProfile")
    XCTAssertEqual(try f.name().text, "New Profile 2")
    try f.key(Self.escape)
    XCTAssertEqual(f.focused, AXID.Settings.control("spaces", "newProfile"))
    XCTAssertEqual(f.names.last, "New Profile")
    try f.press("newProfile")
    f.settings.select(.general, animated: false)
    f.settings.select(.spaces, animated: false)
    XCTAssertTrue(f.has("newProfile"), "another pane drops it")
    XCTAssertEqual(f.names.count, 4)
  }

  // MARK: A Space's profile

  func testASpaceGetsAnotherProfileAfterTheQuestionAndStaysInItsWindow() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.sidebarController.showSpace(f.home)
    let row = try XCTUnwrap(f.source.children(of: .today(f.home)).first)
    window.activate(node: row)
    let page = try XCTUnwrap(window.engineTab(of: row))
    try f.picker(f.home).select("Work")
    XCTAssertEqual(f.questions, [SpaceProfileQuestion(space: "Home", profile: "Work", tabs: 1, hasOpenPage: true)])
    XCTAssertEqual(f.source.space(f.home)?.profile, f.work)
    XCTAssertEqual(try f.picker(f.home).selectedTitle, "Work")
    XCTAssertEqual(window.sidebarController.currentSpace, f.home)
    XCTAssertEqual(window.sidebarController.profile, f.work)
    XCTAssertEqual(f.source.children(of: .today(f.home)), [row])
    let now = try XCTUnwrap(window.engineTab(of: row))
    XCTAssertNotEqual(now, page, "a page cannot change its profile")
    XCTAssertEqual(f.engine.profile(of: try XCTUnwrap(f.engine.snapshot(of: now)?.window)), EngineProfileID(f.work))
  }

  func testCancelShowsTheOldProfileAgain() throws {
    let f = try make()
    f.agrees = nil
    try f.picker(f.home).select("Work")
    XCTAssertEqual(try f.picker(f.home).selectedTitle, "Work", "while the question is open")
    XCTAssertEqual(f.source.space(f.home)?.profile, "default")
    try XCTUnwrap(f.openQuestion)(false)
    XCTAssertEqual(try f.picker(f.home).selectedTitle, "Default")
  }

  /// Settings and a browser window ask at the same time: about two Spaces, then about one.
  func testSettingsAndAWindowEachHaveTheirQuestion() throws {
    let f = try make()
    f.showsSheets()
    let mover = f.set.profileMover, window = f.set.openWindow(opensFirstTab: false)
    try f.picker(f.home).select("Work")
    window.perform(.setProfile(f.old), on: f.office)
    let inSettings = try XCTUnwrap(mover.sheet(on: f.settings.window))
    try XCTUnwrap(mover.sheet(on: window.window)).view.primaryButton.performClick(nil)
    waitUntil("Office changes") { f.source.space(f.office)?.profile == f.old }
    XCTAssertTrue(f.settings.window?.attachedSheet === inSettings.window)
    XCTAssertEqual(try f.picker(f.home).selectedTitle, "Work", "its question is still open")
    inSettings.view.cancelButton?.performClick(nil)
    XCTAssertEqual(try f.picker(f.home).selectedTitle, "Default")

    try f.picker(f.home).select("Work")
    window.perform(.setProfile(f.old), on: f.home)
    try XCTUnwrap(mover.sheet(on: window.window)).view.primaryButton.performClick(nil)
    waitUntil("Home changes") { f.source.space(f.home)?.profile == f.old }
    XCTAssertNil(f.settings.window?.attachedSheet)
    XCTAssertEqual(try f.picker(f.home).selectedTitle, "Old", "the picker shows what the window chose")
  }

  func testAProfileThatDoesNotOpenChangesNothingAndSaysSo() throws {
    let f = try make()
    f.engine.openProfiles = []
    f.engine.failingProfiles = [EngineProfileID(f.work)]
    try f.picker(f.home).select("Work")
    waitUntil("the failure") { f.settings.profileSheet != nil }
    XCTAssertEqual(f.source.space(f.home)?.profile, "default")
    XCTAssertEqual(try f.picker(f.home).selectedTitle, "Default")
  }

  func testAnEmptySpaceChangesWithoutAQuestion() throws {
    let f = try make()
    let empty = try f.source.addSpace(title: "Empty")
    waitUntil("its picker") { f.has("profileOf.\(empty.uuidString)") }
    try f.picker(empty).select("Old")
    XCTAssertTrue(f.questions.isEmpty)
    XCTAssertEqual(f.source.space(empty)?.profile, f.old)
  }

  // MARK: Archive time (BH-083)

  func testOnlyThisProfileLeavesAFollowerOfDefaultAlone() throws {
    let f = try make()
    try f.press("profile.default")
    try f.time("default").select("24 hours")
    XCTAssertEqual(f.threshold("default"), .tabsDefault, "nothing changes before the answer")
    try f.confirm()
    XCTAssertEqual(f.threshold("default"), .twentyFourHours)
    XCTAssertEqual(f.threshold(f.work), .tabsDefault, "it never had a time of its own")
    XCTAssertEqual(try f.time("default").selectedTitle, "24 hours")
  }

  func testAllProfilesAndCancel() throws {
    let f = try make()
    try f.press("profile.\(f.work)")
    let before = try f.time(f.work).selectedTitle
    try f.time(f.work).select("Never")
    try f.answer(\.cancelButton)
    XCTAssertEqual(try f.time(f.work).selectedTitle, before)
    try f.time(f.work).select("Never")
    try f.answer(\.secondaryButton)
    XCTAssertEqual(["default", f.work, f.old].map(f.threshold), [.never, .never, .never])
    XCTAssertNil(f.settings.profileSheet)
  }

  func testNoQuestionWhenTheOthersHaveThatTime() throws {
    let f = try make()
    f.times.setTabThreshold(.sevenDays, of: "default", scope: .allProfiles)
    f.times.setTabThreshold(.oneHour, of: f.work, scope: .thisProfile)
    try f.press("profile.\(f.work)")
    try f.time(f.work).select("7 days")
    XCTAssertNil(f.settings.profileSheet)
    XCTAssertEqual(f.threshold(f.work), .sevenDays)
  }

  func testResetSetsEveryProfilesTimeOnceTheyShow() throws {
    let f = try make()
    f.times.setTabThreshold(.never, of: f.work, scope: .thisProfile)
    f.times.resetToDefaults()
    XCTAssertEqual(f.threshold(f.work), .tabsDefault)
    let hidden = try make(offers: false)
    hidden.times.setTabThreshold(.never, of: hidden.work, scope: .thisProfile)
    hidden.times.resetToDefaults()
    XCTAssertEqual(hidden.threshold(hidden.work), .never)
  }

  // MARK: Deleting

  func testDeletingTakesTheDataFirstThenArchivesTheFavorites() async throws {
    let f = try make()
    let favorite = try f.source.addTab(url: EngineWorld.url("f"), title: "F", in: .favorites(profile: f.old))
    f.times.setTabThreshold(.never, of: f.old, scope: .thisProfile)
    try f.press("profile.\(f.old)")
    try f.press("deleteProfile.\(f.old)")
    XCTAssertTrue(f.engine.deletedProfiles.isEmpty)
    try f.confirm()
    XCTAssertFalse(try f.picker(f.home).items.contains("Old"), "no Space can take it any more")
    await f.settings.pendingProfileDeletion?.value
    XCTAssertEqual(f.engine.deletedProfiles, [EngineProfileID(f.old)])
    XCTAssertEqual(f.names, ["Default", "Work"])
    XCTAssertNil(f.source.node(favorite))
    XCTAssertNil(f.times.settings.tabThresholdsByProfile[f.old])
    XCTAssertEqual(f.focused, AXID.Settings.control("spaces", "newProfile"))
    let isFlushed = await f.archive.flush()
    XCTAssertTrue(isFlushed)
  }

  func testAFailedDeletionKeepsEverythingAndSaysSo() async throws {
    let f = try make()
    f.engine.keepsProfiles = true
    let favorite = try f.source.addTab(url: EngineWorld.url("f"), title: "F", in: .favorites(profile: f.old))
    try f.press("profile.\(f.old)")
    try f.press("deleteProfile.\(f.old)")
    try f.confirm()
    await f.settings.pendingProfileDeletion?.value
    XCTAssertEqual(f.names, ["Default", "Work", "Old"])
    XCTAssertTrue(f.has("profile.\(f.old)"))
    XCTAssertNotNil(f.source.node(favorite))
    XCTAssertNotNil(f.settings.profileSheet)
  }

  /// Settings closed while the engine was at it: the user is told when it opens again.
  func testAFailedDeletionIsToldWhenSettingsOpensAgain() async throws {
    let f = try make()
    f.engine.keepsProfiles = true
    try f.press("profile.\(f.old)")
    try f.press("deleteProfile.\(f.old)")
    try f.confirm()
    let deletion = try XCTUnwrap(f.settings.pendingProfileDeletion)
    f.settings.window?.close()
    await deletion.value
    XCTAssertNil(f.settings.profileSheet)
    XCTAssertEqual(f.settings.undeletedProfiles, ["Old"])
    f.settings.show(pane: .general)
    XCTAssertNotNil(f.settings.profileSheet)
    XCTAssertEqual(f.settings.undeletedProfiles, [], "once")
  }

  func testAFailedDeletionIsToldOnceAnotherSheetIsGone() throws {
    let f = try make()
    let window = try XCTUnwrap(f.settings.window)
    let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                         backing: .buffered, defer: true)
    other.isReleasedWhenClosed = false
    window.beginSheet(other)
    f.settings.undeletedProfiles = ["Old"]
    f.settings.tellUndeletedProfiles()
    XCTAssertNil(f.settings.profileSheet, "one sheet at a time")
    XCTAssertEqual(f.settings.undeletedProfiles, ["Old"])
    window.endSheet(other)
    waitUntil("the user is told") { f.settings.profileSheet != nil }
    XCTAssertEqual(f.settings.undeletedProfiles, [])
  }

  /// A page of Work was open, and its last Space went to Default: nothing of Work is left to stop the deletion.
  func testAProfileThatHadAPageCanBeDeletedOnceItsSpaceLeft() async throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    let work = EngineProfileID(f.work)
    window.activate(node: try XCTUnwrap(f.source.children(of: .today(f.office)).first))
    XCTAssertEqual(f.engine.windowIDs.map(f.engine.profile(of:)), [work], "the case under test")
    let emptied = try XCTUnwrap(f.engine.windowIDs.first)
    try f.picker(f.office).select("Default")
    XCTAssertFalse(f.engine.tabIDs.contains { f.engine.snapshot(of: $0)?.window == emptied }, "its page is gone")
    f.engine.engineCloseWindow(emptied, reason: .lastTabClosed)      // as Chromium does with its last tab
    XCTAssertFalse(f.engine.windowIDs.contains { f.engine.profile(of: $0) == work })
    XCTAssertFalse(window.isClosed)
    let isGone = await f.model.delete(f.work).value
    XCTAssertTrue(isGone)
    XCTAssertEqual(f.engine.deletedProfiles, [work])
    XCTAssertEqual(f.names, ["Default", "Old"])
  }

  func testAProfileAChangeWaitsForIsNotDeleted() async throws {
    let f = try make()
    let old = EngineProfileID(f.old)
    f.engine.openProfiles = [.default]
    f.engine.heldProfiles = [old]
    try f.picker(f.home).select("Old")
    await suspendUntil("the profile is asked for") { f.engine.waitingOpens(of: old) == 1 }
    let isGone = await f.model.delete(f.old).value
    XCTAssertFalse(isGone)
    XCTAssertTrue(f.engine.deletedProfiles.isEmpty)
    f.engine.finishOpening(old)
    await suspendUntil("the Space has it") { f.source.space(f.home)?.profile == f.old }
  }

  func testNothingTakesAProfileThatIsBeingDeleted() async throws {
    let f = try make()
    let empty = try f.source.addSpace(title: "Empty")
    let deletion = f.model.delete(f.old)
    XCTAssertFalse(f.model.profiles.contains { $0.id == f.old })
    var failures: [String?] = []
    for space in [f.home, empty] { f.model.setProfile(of: space, to: f.old, on: nil) { failures.append($0) } }
    XCTAssertEqual(failures, ["The Old profile didn't open, so Home keeps its profile.",
                              "The Old profile didn't open, so Empty keeps its profile."])
    let isGone = await deletion.value
    XCTAssertTrue(isGone)
    XCTAssertEqual([f.home, empty].map { f.source.space($0)?.profile }, ["default", "default"])
    XCTAssertEqual(f.engine.profileRequests, [], "the engine was not asked to open it again")
  }

  /// The Library opens a profile to read its history: deleted meanwhile, it would come back empty.
  func testAProfileTheHistoryOpensIsNotDeleted() async throws {
    let f = try make()
    let old = EngineProfileID(f.old)
    f.engine.offersBrowsingHistory = true
    f.engine.openProfiles = [.default]
    f.engine.heldProfiles = [old]
    let profiles = f.model.forHistory()
    let reading = Task { await profiles.history(old) != nil }
    await suspendUntil("the profile is asked for") { f.engine.waitingOpens(of: old) == 1 }
    let isRefused = await f.model.delete(f.old).value
    XCTAssertFalse(isRefused)
    XCTAssertTrue(f.engine.deletedProfiles.isEmpty)
    f.engine.finishOpening(old)
    let isRead = await reading.value
    XCTAssertTrue(isRead)
    let isGone = await f.model.delete(f.old).value
    XCTAssertTrue(isGone, "nothing waits for it any more")
  }

  /// What the Library deletes in a profile leaves the saved lists of that profile only (#612).
  func testADeletionInTheHistoryOfAProfileLeavesItsSavedLists() async throws {
    let f = try make()
    f.engine.offersBrowsingHistory = true
    let work = EngineProfileID(f.work), page = EngineWorld.url("shared")
    let keeper = TabHistoryKeeper(lists: [:], saving: NoSaving(), sidebar: { [source = f.source] in source.sidebar })
    let list = TabHistoryList(entries: [HistoryEntry(url: page, title: "Shared"),
                                        HistoryEntry(url: EngineWorld.url("last"), title: "Last")], current: 1)
    for space in [f.home, f.office] {
      keeper.listChanged(list, of: try f.source.addTab(url: page, title: "Shared", in: .today(space)))
    }
    for profile in [.default, work] { f.engine.pageHistory(of: profile)?.record(page, title: "Shared") }
    let history = await f.model.forHistory(lists: keeper).history(work)
    try await XCTUnwrap(history).delete(matching: BrowsingHistoryQuery(), listedAt: nil)
    XCTAssertFalse(keeper.addresses(of: f.work).contains(page))
    XCTAssertTrue(keeper.addresses().contains(page))
  }

  /// The lists of a deleted profile leave the disk with it, and its Favorite starts again in Default's (#612, #610).
  func testADeletedProfilesSavedListsGo() async throws {
    let f = try make()
    let page = EngineWorld.url("client"), saving = RecordedSaving()
    let favorite = try f.source.addTab(url: page, title: "Client", in: .favorites(profile: f.old))
    let kept = try f.source.addTab(url: page, title: "Client", in: .today(f.home))
    let keeper = TabHistoryKeeper(lists: [:], saving: saving, sidebar: { [source = f.source] in source.sidebar })
    f.source.onDidChange = { [weak keeper] _ in keeper?.sidebarChanged() }
    let list = TabHistoryList(entries: [HistoryEntry(url: EngineWorld.url("first"), title: "First"),
                                        HistoryEntry(url: page, title: "Client")], current: 1)
    for node in [favorite, kept] { keeper.listChanged(list, of: node) }
    let isSaved = await keeper.flush(atMost: .seconds(30))
    XCTAssertTrue(isSaved)
    let isGone = await f.model.delete(f.old).value
    XCTAssertTrue(isGone)
    let isWritten = await keeper.flush(atMost: .seconds(30))
    XCTAssertTrue(isWritten)
    let stored = await saving.stored
    XCTAssertEqual(Set(stored.keys), [kept])
    XCTAssertEqual(keeper.addresses(of: f.old), [])

    let isArchived = await f.archive.flush()
    XCTAssertTrue(isArchived)
    let archived = await f.archived.stored[favorite]
    let entry = try XCTUnwrap(archived)
    XCTAssertNotNil(try f.archive.restore(entry, fallbackSpace: f.home))
    XCTAssertEqual(f.source.profile(of: favorite), "default")
    XCTAssertNil(keeper.savedList(of: favorite, openingAt: page))
  }

  private actor RecordedSaving: TabHistorySaving {
    private(set) var stored: [SidebarModel.NodeID: SavedTabHistory] = [:]
    func save(_ changes: [SidebarModel.NodeID: SavedTabHistory?]) async throws {
      for (node, list) in changes { stored[node] = list }
    }
  }

  // MARK: Little Arkt in the Archive (#610)

  private func closeLittleArkt(of profile: EngineProfileID, in f: Fixture) throws -> ArchivedItem {
    let little = try XCTUnwrap(f.set.openLittleArkt(url: EngineWorld.url("little"), profile: profile))
    little.closeTab(nil)
    little.finishMotion()
    return try XCTUnwrap(f.archive.pendingItems.last)
  }

  func testALittleArktPageComesBackInItsProfile() throws {
    let f = try make()
    f.set.archiveLittleArkt(in: f.archive)
    let page = try closeLittleArkt(of: EngineProfileID(f.work), in: f)
    XCTAssertEqual(page.profile, f.work)
    XCTAssertEqual(try f.archive.restore(page, fallbackSpace: f.home)?.space, f.office)
    let own = try closeLittleArkt(of: .default, in: f)
    XCTAssertNil(own.profile, "as the entries from before")
    XCTAssertEqual(try f.archive.restore(own, fallbackSpace: f.office)?.space, f.home)
  }

  /// Several at once, one of a profile that is deleted by then.
  func testLittleArktPagesComeBackTogether() async throws {
    let f = try make()
    f.set.archiveLittleArkt(in: f.archive)
    let pages = try [f.work, f.old, "default"].map { try closeLittleArkt(of: EngineProfileID($0), in: f) }
    let isGone = await f.model.delete(f.old).value
    XCTAssertTrue(isGone)
    XCTAssertEqual(f.archive.restore(pages, fallbackSpace: f.office).restored.map(\.space), [f.office, f.home, f.home])
  }

  /// With one profile in the engine, a page goes to the Space in front, whatever the sidebar calls its profile.
  func testWithoutProfilesALittleArktPageGoesToTheSpaceInFront() throws {
    let f = try make(offers: false)
    f.set.archiveLittleArkt(in: f.archive)
    let page = try closeLittleArkt(of: .default, in: f)
    XCTAssertEqual(try f.archive.restore(page, fallbackSpace: f.office)?.space, f.office)
  }

  /// A quit archives the open pages, each with its profile.
  func testAQuitKeepsTheProfileOfALittleArktPage() throws {
    let f = try make()
    f.set.archiveLittleArkt(in: f.archive)
    XCTAssertNotNil(f.set.openLittleArkt(url: EngineWorld.url("little"), profile: EngineProfileID(f.work)))
    f.set.archiveLittleArktsForTermination()
    XCTAssertEqual(f.archive.pendingItems.map(\.profile), [f.work])
  }

  // MARK: What the app gives Settings (#610)

  func testAPageFromSettingsOpensInASpaceOfItsProfile() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.sidebarController.showSpace(f.home)
    f.model.forSettings().openPage(EngineWorld.url("store"), EngineProfileID(f.work))
    XCTAssertEqual(window.currentSpace, f.office)
    XCTAssertEqual(window.currentNode.flatMap { f.source.profile(of: $0) }, f.work)
    let count = f.source.sidebar.nodes.count
    XCTAssertFalse(f.set.openInBrowserTab(EngineWorld.url("store"), of: EngineProfileID(f.old)))
    XCTAssertEqual(f.source.sidebar.nodes.count, count, "no Space has it, and no other profile gets the page")
  }

  func testAPageFromSettingsOpensInFrontWithoutAProfile() throws {
    let f = try make(offers: false)
    let window = f.set.openWindow(opensFirstTab: false)
    window.sidebarController.showSpace(f.office)
    XCTAssertTrue(f.set.openInBrowserTab(EngineWorld.url("store")))
    XCTAssertEqual(window.currentSpace, f.office)
  }

  /// A page kept for Reopen Closed Tab holds a window of its profile open, which the engine would not delete.
  func testADeletedProfileLeavesNoKeptPageAndNoKeysBehind() async throws {
    let f = try make(), work = EngineProfileID(f.work)
    let suite = "dev.arkt.tests.deleted.\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let editor = ShortcutEditorModel(catalog: [], defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    let checks = ExtensionShortcutChecks(windows: f.set, engine: f.engine, editor: editor)
    let window = f.set.openWindow(opensFirstTab: false)
    let tab = try XCTUnwrap(f.source.children(of: .today(f.office)).first)
    window.activate(node: tab)
    let copy = try XCTUnwrap(window.park(try XCTUnwrap(window.engineTab(of: tab))))
    window.activate(node: try XCTUnwrap(f.source.children(of: .today(f.home)).first))
    try f.source.mutate { $0.removeSpace(f.office) }
    let kept = try XCTUnwrap(f.engine.snapshot(of: copy)?.window)
    XCTAssertEqual(f.engine.tabIDs.filter { f.engine.snapshot(of: $0)?.window == kept }, [copy], "fixture: only the copy")
    XCTAssertTrue(checks.profiles.contains(work))

    let deletion = f.model.delete(f.work)
    XCTAssertNil(f.engine.snapshot(of: copy), "before the engine is asked")
    f.engine.engineCloseWindow(kept, reason: .lastTabClosed)         // as Chromium does with its last tab
    let isGone = await deletion.value
    XCTAssertTrue(isGone)
    XCTAssertEqual(f.engine.deletedProfiles, [work])
    XCTAssertEqual(window.parkedTabs, [])
    XCTAssertEqual(checks.profiles, [.default])
    XCTAssertFalse(f.set.openedProfiles.contains(work))
  }

  /// Arkt keeps its keys in every profile that is open, also one that opened later (#1033).
  func testArktKeepsItsKeysInEveryOpenProfile() async throws {
    let f = try make(), work = EngineProfileID(f.work)
    f.engine.openProfiles.remove(work)
    let menu = MainMenu.make(commands: AppCommands()).menu
    let suite = "dev.arkt.tests.keys.\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let editor = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu),
                                     defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    func take(_ profile: EngineProfileID) {
      f.engine.inProfile(profile) {
        f.engine.setExtensionCommands([ExtensionCommand(
          id: ExtensionCommandID(extensionID: "mail", name: "open"), extensionName: "Mail", description: "Open Mail",
          shortcut: ExtensionShortcut(key: .letter(.t), modifiers: [.command]))])
      }
    }
    func key(_ profile: EngineProfileID) -> ExtensionShortcut? {
      f.engine.extensions(of: profile)?.extensionCommands.first?.shortcut
    }
    let checks = ExtensionShortcutChecks(windows: f.set, engine: f.engine, editor: editor)
    take(.default)
    XCTAssertNil(key(.default))
    let isOpen = await f.set.openProfile(work)
    XCTAssertTrue(isOpen)
    take(work)
    XCTAssertNil(key(work), "a profile that opened later")
    withExtendedLifetime(checks) {}
  }

  /// The password page belongs to the Space in front of the window Settings was opened from.
  func testThePasswordPageOpensInTheProfileInFront() throws {
    let f = try make()
    let window = f.set.openWindow(opensFirstTab: false)
    window.sidebarController.showSpace(f.office)
    f.settings.window?.close()
    f.settings.show(pane: .privacy)
    XCTAssertTrue(f.settings.visibleTexts().contains(
      "Opens the Work profile\u{2019}s list in a tab. macOS asks before a password is shown."))
    try f.press("savedPasswords", pane: "privacy")
    let node = try XCTUnwrap(window.currentNode)
    XCTAssertEqual(f.source.profile(of: node), f.work)
    XCTAssertEqual(window.currentSpace, f.office)
  }

  private struct NoSaving: TabHistorySaving {
    func save(_ changes: [SidebarModel.NodeID: SavedTabHistory?]) async throws {}
  }

  func testTheHistoryDoesNotOpenAProfileThatIsBeingDeletedOrGone() async throws {
    let f = try make()
    let old = EngineProfileID(f.old)
    f.engine.offersBrowsingHistory = true
    f.engine.openProfiles = [.default]
    let profiles = f.model.forHistory()
    let deletion = f.model.delete(f.old)
    var history = await profiles.history(old)
    XCTAssertNil(history)
    let isGone = await deletion.value
    XCTAssertTrue(isGone)
    history = await profiles.history(old)
    XCTAssertNil(history)
    XCTAssertEqual(f.engine.profileRequests, [], "the engine would make it again")
  }

  /// A download that started while the question was open.
  func testTheAnswerIsCheckedAgain() throws {
    let f = try make()
    try f.press("profile.\(f.old)")
    try f.press("deleteProfile.\(f.old)")
    f.engine.addScriptedDownload(DownloadItem(id: DownloadID("d"), url: EngineWorld.url("d"), filename: "d",
                                              state: .inProgress, profile: EngineProfileID(f.old)))
    try f.confirm()
    XCTAssertNil(f.settings.pendingProfileDeletion)
    XCTAssertTrue(f.texts.contains("A download is still running. Wait for it or cancel it first."))
    XCTAssertFalse(try f.control("deleteProfile.\(f.old)").isEnabled)
    XCTAssertEqual(f.names.last, "Old")
  }
}
