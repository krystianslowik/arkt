import AppKit
import CoreTestSupport
import EngineAPI
import EngineAPITestSupport
import FakeEngineKit
import XCTest
@testable import ShellUI

/// The Clear browsing data sheet on a real window (#637), against made-up data on FakeEngine: keys, clicks, progress,
/// a partial failure, Reduce Motion, what VoiceOver gets, and the row in Settings that is there only while the engine
/// can clear.
@MainActor
final class ClearBrowsingDataSheetTests: XCTestCase {
  private var windows: [NSWindow] = []
  private var suiteName = ""

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    suiteName = "dev.arkt.tests.clearBrowsingData.\(UUID().uuidString)"
  }

  override func tearDown() async throws {
    for window in windows {
      if let sheet = window.attachedSheet { window.endSheet(sheet) }
      window.close()
    }
    windows = []
    UserDefaults().removePersistentDomain(forName: suiteName)
  }

  private static func sample() -> InMemoryDataClearing {
    let now = Date()
    return InMemoryDataClearing((0..<86).map { _ in .init(.history, at: now) }
      + (0..<14).map { _ in .init(.cookies, at: now) } + [.init(.cache, at: now, bytes: 412_000_000)])
  }

  /// All of it makes the longest summary, which wraps.
  private static func longest() -> InMemoryDataClearing {
    let now = Date()
    return InMemoryDataClearing((0..<12_486).map { .init(.history, at: now, isImported: $0 == 0) }
      + (0..<3_180).map { _ in .init(.cookies, at: now) } + [.init(.cache, at: now, bytes: 999_900_000_000),
                                                             .init(.downloads, at: now)])
  }

  private func parent() -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 640), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    windows.append(window)
    return window
  }

  @MainActor private final class Spoken { var texts: [String] = [] }

  private func open(_ data: InMemoryDataClearing, on window: NSWindow? = nil, profile: String? = nil,
                    reduceMotion: Bool = false, longWait: ManualSleeper = ManualSleeper(),
                    clearer: BrowsingDataClearer? = nil)
    -> (ClearBrowsingDataSheet, Spoken) {
    let model = ClearBrowsingDataModel(clearer: clearer ?? BrowsingDataClearer(data),
                                       locale: Locale(identifier: "en_US"),
                                       sleep: longWait.sleep)
    let sheet = ClearBrowsingDataSheet(model: model, profileName: profile, reduceMotion: reduceMotion)
    let spoken = Spoken()
    sheet.announce = { text, _ in spoken.texts.append(text) }
    sheet.begin(on: window ?? parent())
    return (sheet, spoken)
  }

  private func counted(_ sheet: ClearBrowsingDataSheet) async {
    await browserDataImportUntil("the count") { sheet.model.state.estimate != nil }
  }

  private func row(_ kind: ClearableData, _ sheet: ClearBrowsingDataSheet) throws -> ClearBrowsingDataView.KindRow {
    try XCTUnwrap(sheet.content.rows.first { $0.kind == kind })
  }

  // MARK: - The sheet

  func testItOpensWithTheDesignsChoicesAndNoReturnKey() async throws {
    let (sheet, _) = open(Self.sample(), profile: "Work")
    await counted(sheet)
    let window = try XCTUnwrap(sheet.window), content = sheet.content
    XCTAssertEqual(window.contentRect(forFrameRect: window.frame).width, 440)
    XCTAssertEqual(content.summaryLabel.stringValue, "Removes 86 pages and 412 MB of cached files.")
    XCTAssertEqual(content.rows.map(\.checkbox.isOn), [true, false, true, false])
    XCTAssertEqual(content.profileLabel?.stringValue, "Profile: Work")
    XCTAssertEqual(content.clearButton.keyEquivalent, "")
    XCTAssertEqual(content.cancelButton.keyEquivalent, "")
    XCTAssertTrue(window.firstResponder === content.rangePopUp)
    XCTAssertTrue(content.progressLabel.isHidden)
  }

  func testNothingOverlapsOrLeavesTheSheetAtItsLongest() async throws {
    let (sheet, _) = open(Self.longest(), profile: String(repeating: "Long profile name ", count: 6))
    let content = sheet.content
    content.rangePopUp.select("All time")
    content.rows.last?.checkbox.onToggle?(true)
    await counted(sheet)
    content.layoutSubtreeIfNeeded()
    let summary = content.summaryLabel.stringValue
    XCTAssertTrue(summary.hasSuffix("and the downloads list."), summary)
    let stack: [NSView] = [content.titleLabel, content.rangePopUp] + content.rows.flatMap { [$0.title, $0.cost] }
      + [content.summaryLabel, content.keepLabel, content.clearButton]
    for (above, below) in zip(stack, stack.dropFirst()) {
      XCTAssertLessThanOrEqual(above.frame.maxY, below.frame.minY, "\(above) over \(below)")
    }
    for view in content.subviews where !view.isHidden {
      XCTAssertTrue(content.bounds.contains(view.frame), "\(view) \(view.frame) in \(content.bounds)")
    }
    let profile = try XCTUnwrap(content.profileLabel)
    XCTAssertGreaterThanOrEqual(profile.frame.minX, content.rangePopUp.frame.maxX)
    XCTAssertGreaterThan(content.summaryLabel.frame.height, 20, "it wraps")
    XCTAssertEqual(try XCTUnwrap(sheet.window?.contentView).bounds.height, content.clearButton.frame.maxY + 20)
  }

  /// The panel of every window sheet, not the system's white one, and it follows the sheet when a line wraps.
  func testItIsDrawnOnThePanelOfEveryWindowSheet() async throws {
    for (name, flavor) in [(NSAppearance.Name.aqua, ThemeFlavor.light), (.darkAqua, .dark)] {
      let (sheet, _) = open(Self.longest())
      let window = try XCTUnwrap(sheet.window), view = try XCTUnwrap(window.contentView)
      window.appearance = NSAppearance(named: name)
      await counted(sheet)
      let height = view.bounds.height
      sheet.content.rangePopUp.select("All time")
      sheet.content.rows.last?.checkbox.onToggle?(true)
      await counted(sheet)
      XCTAssertGreaterThan(view.bounds.height, height, "the summary wraps")
      XCTAssertEqual(sheet.content.bounds.size, view.bounds.size)
      // Beside an empty panel, drawn the same way: a screen's colors do not match the tokens to the digit.
      let panel = DialogFrameView(content: NSView(), size: view.bounds.size)
      let plain = DialogWindow(panel: panel)
      plain.isReleasedWhenClosed = false
      plain.appearance = window.appearance
      windows.append(plain)
      for y in [20, view.bounds.height / 2, view.bounds.height - 20] {
        let (drawn, expected) = try (color(of: view, atY: y), color(of: panel, atY: y))
        XCTAssertEqual(drawn, expected, "\(flavor) at \(y)")
        XCTAssertEqual(drawn.alphaComponent, 1)
        XCTAssertEqual(drawn.brightnessComponent > 0.5, flavor == .light)
      }
    }
  }

  private func color(of view: NSView, atY y: CGFloat) throws -> NSColor {
    view.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let scale = CGFloat(rep.pixelsWide) / view.bounds.width
    return try XCTUnwrap(rep.colorAt(x: Int(8 * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
  }

  func testAClickOnTheCostLineTogglesItsKind() async throws {
    let (sheet, _) = open(Self.sample())
    await counted(sheet)
    let cookies = try row(.cookies, sheet)
    let point = NSPoint(x: cookies.cost.frame.midX, y: cookies.cost.frame.midY)
    XCTAssertTrue(sheet.content.hitTest(sheet.content.convert(point, to: sheet.content.superview)) === cookies.checkbox)
    XCTAssertTrue(cookies.checkbox.accessibilityPerformPress())
    XCTAssertEqual(sheet.content.summaryLabel.stringValue,
                   "Removes 86 pages, cookies from 14 sites and 412 MB of cached files.")
  }

  func testNothingCheckedAndNothingThereDisableClearData() async throws {
    let (sheet, _) = open(InMemoryDataClearing())
    XCTAssertTrue(sheet.content.clearButton.isEnabled, "not known yet")
    await counted(sheet)
    XCTAssertEqual(sheet.content.summaryLabel.stringValue, "Nothing to remove in this time range.")
    XCTAssertFalse(sheet.content.clearButton.isEnabled)
    for kind in [ClearableData.history, .cache] { _ = try row(kind, sheet).checkbox.accessibilityPerformPress() }
    XCTAssertEqual(sheet.content.summaryLabel.stringValue, "Nothing selected.")
    XCTAssertFalse(sheet.content.clearButton.isEnabled)
  }

  func testEscapeCancelsAndRemovesNothing() async throws {
    let data = Self.sample(), window = parent()
    let (sheet, _) = open(data, on: window)
    await counted(sheet)
    sheet.window?.cancelOperation(nil)
    XCTAssertNil(window.attachedSheet)
    XCTAssertEqual(data.entries.count, 101)
  }

  func testAWindowWithASheetGetsNoSecond() async throws {
    let window = parent()
    let (first, _) = open(Self.sample(), on: window)
    let (second, _) = open(Self.sample(), on: window)
    XCTAssertTrue(window.attachedSheet === first.window)
    XCTAssertNil(second.window?.sheetParent)
  }

  func testASheetEndedByItsWindowIsLetGo() async throws {
    weak var gone: ClearBrowsingDataSheet?
    let window = parent()
    autoreleasepool {
      let (sheet, _) = open(Self.sample(), on: window)
      gone = sheet
    }
    XCTAssertNotNil(gone, "it keeps itself while it shows")
    window.endSheet(try XCTUnwrap(window.attachedSheet))
    await browserDataImportUntil("the sheet going away") { gone == nil }
  }

  // MARK: - Clearing

  /// Holds the answer to `clear` until the test lets it go.
  @MainActor private final class Hold {
    private var waiting: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { waiting != nil }

    init(_ data: InMemoryDataClearing) {
      data.beforeAnswer = { [weak self] call in
        if case .clear = call { await withCheckedContinuation { self?.waiting = $0 } }
      }
    }

    func release() {
      waiting?.resume()
      waiting = nil
    }
  }

  func testWhileItClearsEverythingIsOffAndEscapeDoesNothing() async throws {
    for reduceMotion in [false, true] {
      let data = Self.sample(), window = parent(), hold = Hold(data)
      let (sheet, spoken) = open(data, on: window, reduceMotion: reduceMotion)
      await counted(sheet)
      let content = sheet.content
      content.clearButton.performClick(nil)
      await browserDataImportUntil("the engine clearing") { hold.isWaiting }
      XCTAssertFalse(content.progressLabel.isHidden)
      XCTAssertEqual(content.progressLabel.stringValue, "Clearing...")
      XCTAssertEqual(content.spinner.isHidden, reduceMotion)
      XCTAssertEqual(content.spinner.isSpinning, !reduceMotion)
      XCTAssertFalse(content.rangePopUp.isEnabled || content.cancelButton.isEnabled || content.clearButton.isEnabled)
      XCTAssertFalse(content.rows.contains { $0.checkbox.isEnabled })
      XCTAssertEqual(content.summaryLabel.alphaValue, 0.5)
      sheet.window?.cancelOperation(nil)
      XCTAssertTrue(window.attachedSheet === sheet.window, "it cannot be taken back")
      hold.release()
      await browserDataImportUntil("the sheet closing") { window.attachedSheet == nil }
      XCTAssertEqual(Set(data.entries.map(\.kind)), [.cookies])
      XCTAssertEqual(spoken.texts, ["Removes 86 pages and 412 MB of cached files.", "Clearing...",
                                    "Browsing data cleared"])
    }
  }

  /// An engine that never answers locks nothing.
  func testAfterALongWaitTheSheetClosesAndTheClearingGoesOn() async throws {
    for reduceMotion in [false, true] {
      let data = Self.sample(), window = parent(), hold = Hold(data), longWait = ManualSleeper()
      let (sheet, spoken) = open(data, on: window, reduceMotion: reduceMotion, longWait: longWait)
      XCTAssertEqual(sheet.window?.preventsApplicationTerminationWhenModal, false, "Quit is never locked")
      await counted(sheet)
      let content = sheet.content
      let height = content.layoutContent(width: 440)
      content.clearButton.performClick(nil)
      await browserDataImportUntil("the long wait") { hold.isWaiting && longWait.parkedCount == 1 }
      longWait.resumeNext()
      await browserDataImportUntil("the long wait's line") { content.cancelButton.isEnabled }
      let line = "Still clearing. You can close this, but keep Arkt open."
      XCTAssertEqual(content.progressLabel.stringValue, line)
      XCTAssertEqual(spoken.texts.filter { $0 == line }.count, 1)
      XCTAssertEqual(content.cancelButton.title, "Close")
      XCTAssertTrue(sheet.window?.firstResponder === content.cancelButton)
      XCTAssertFalse(content.clearButton.isEnabled)
      XCTAssertLessThanOrEqual(content.progressLabel.frame.maxX, content.cancelButton.frame.minX)
      XCTAssertTrue(content.bounds.contains(content.progressLabel.frame))
      XCTAssertLessThanOrEqual(content.layoutContent(width: 440), height + 4)
      sheet.window?.cancelOperation(nil)
      XCTAssertNil(window.attachedSheet)
      XCTAssertEqual(data.entries.count, 101, "not done yet")
      hold.release()
      await browserDataImportUntil("the clearing's end") { data.entries.count == 14 }
    }
  }

  func testAPartialFailureKeepsTheSheetAndSaysWhat() async throws {
    let data = Self.sample(), window = parent()
    data.failing = [.cache]
    let (sheet, spoken) = open(data, on: window)
    await counted(sheet)
    let content = sheet.content
    content.clearButton.performClick(nil)
    await browserDataImportUntil("the failure") { sheet.model.state.phase == .failed([.cache], restRemoved: true) }
    XCTAssertTrue(window.attachedSheet === sheet.window)
    XCTAssertEqual(content.summaryLabel.stringValue, "Could not remove cached files. The rest was removed.")
    XCTAssertEqual(content.rows.map(\.checkbox.isOn), [false, false, true, false])
    XCTAssertEqual(content.clearButton.title, "Try Again")
    XCTAssertEqual(content.cancelButton.title, "Close")
    XCTAssertTrue(sheet.window?.firstResponder === content.cancelButton)
    XCTAssertEqual(spoken.texts.last, "Could not remove cached files. The rest was removed.")
    data.failing = []
    content.clearButton.performClick(nil)
    await browserDataImportUntil("the sheet closing") { window.attachedSheet == nil }
    XCTAssertEqual(Set(data.entries.map(\.kind)), [.cookies])
  }

  // MARK: - Motion and VoiceOver

  func testTheSummaryFadesUnlessReduceMotionIsOn() async throws {
    for reduceMotion in [false, true] {
      let (sheet, _) = open(Self.sample(), reduceMotion: reduceMotion)
      await counted(sheet)
      sheet.content.summaryLabel.layer?.removeAllAnimations()
      _ = try row(.cookies, sheet).checkbox.accessibilityPerformPress()
      XCTAssertEqual(sheet.content.summaryLabel.layer?.animation(forKey: kCATransition) != nil, !reduceMotion)
    }
  }

  func testWhatVoiceOverGets() async throws {
    let (sheet, spoken) = open(Self.sample())
    await counted(sheet)
    let content = sheet.content
    XCTAssertEqual(sheet.window?.accessibilityLabel(), "Clear browsing data")
    XCTAssertEqual(try row(.history, sheet).checkbox.accessibilityLabel(), "History, 86 pages")
    XCTAssertEqual(try row(.cookies, sheet).checkbox.accessibilityLabel(),
                   "Cookies and site data, From 14 sites. Keeps you signed in elsewhere")
    XCTAssertEqual(content.rangePopUp.cell?.accessibilityLabel(), "Time range")
    XCTAssertEqual(content.clearButton.cell?.accessibilityLabel(), "Clear Data")
    XCTAssertEqual(content.clearButton.cell?.accessibilityHelp(), "Removes the checked data. This cannot be undone.")
    for row in content.rows {
      XCTAssertEqual(row.title.cell?.isAccessibilityElement(), false, "the checkbox says it")
      XCTAssertEqual(row.cost.cell?.isAccessibilityElement(), false)
    }
    XCTAssertEqual(spoken.texts, ["Removes 86 pages and 412 MB of cached files."], "once, when the count is there")
    content.rangePopUp.select("All time")
    await browserDataImportUntil("the new count") { spoken.texts.count == 2 }
    XCTAssertEqual(spoken.texts.last, "Removes 86 pages, cookies from 14 sites and 412 MB of cached files.")
  }

  func testTabWalksTheChoicesThenTheButtons() async throws {
    let (sheet, _) = open(Self.sample())
    let views = sheet.content.keyViews
    XCTAssertEqual(views.count, 7)
    // Beginning a borderless sheet links the views around the controls in too; Tab passes over those.
    for (index, view) in views.enumerated() {
      var next = view.nextKeyView, steps = 0
      while let other = next, !views.contains(other), steps < 100 { (next, steps) = (other.nextKeyView, steps + 1) }
      XCTAssertTrue(next === views[(index + 1) % views.count], "after \(index)")
    }
  }

  // MARK: - Settings

  private func settings(_ engine: any EngineClient,
                        clearer: BrowsingDataClearer? = nil) throws -> SettingsWindowController {
    guard let clearer = clearer ?? BrowsingDataClearer(engine: engine.dataClearing) else { return try settings(nil) }
    return try settings { BrowsingDataTarget(clearer: clearer) }
  }

  private func settings(_ target: (@MainActor () -> BrowsingDataTarget)?) throws -> SettingsWindowController {
    var services = SettingsServices()
    services.browsingDataTarget = target
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
    controller.show(pane: .privacy)
    windows.append(try XCTUnwrap(controller.window))
    return controller
  }

  private func texts(in view: NSView) -> [String] {
    ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
  }

  private func clearButton(in view: NSView) -> ArchivePillButton? {
    if view.accessibilityIdentifier() == AXID.Settings.control("privacy", "clearBrowsingData") {
      return view as? ArchivePillButton
    }
    return view.subviews.lazy.compactMap { self.clearButton(in: $0) }.first
  }

  /// The app can run on FakeEngine: it must not offer what it cannot do.
  func testSettingsHasNoRowWhileTheEngineCannotClear() throws {
    let controller = try settings(FakeEngine())
    let root = try XCTUnwrap(controller.window?.contentView)
    XCTAssertNil(clearButton(in: root))
    XCTAssertFalse(texts(in: root).contains("Clear browsing data"))
    XCTAssertTrue(texts(in: root).contains { $0.hasSuffix("default site permissions and clearing browsing data.") })
  }

  func testTheSettingsRowOpensTheSheetAndSaysClearedJustNow() async throws {
    let engine = FakeEngine(), data = Self.sample()
    engine.dataClearing = data
    var now = Date()
    let controller = try settings(engine, clearer: BrowsingDataClearer(data, now: { now }))
    let window = try XCTUnwrap(controller.window), root = try XCTUnwrap(window.contentView)
    let captions = { self.captions(in: root) }
    XCTAssertEqual(captions(), ["History, cookies and cached files, for a time range."])
    XCTAssertTrue(texts(in: root).contains { $0.hasSuffix("Safe Browsing and default site permissions.") })
    let button = try XCTUnwrap(clearButton(in: root))
    XCTAssertEqual(button.cell?.accessibilityLabel(), "Clear browsing data")
    button.performClick(nil)
    let sheet = try XCTUnwrap(window.attachedSheet?.windowController as? ClearBrowsingDataSheet)
    await counted(sheet)
    XCTAssertNil(sheet.content.profileLabel, "one profile: nothing names it")
    sheet.content.clearButton.performClick(nil)
    await browserDataImportUntil("the sheet closing") { window.attachedSheet == nil }
    XCTAssertEqual(captions(), ["Cleared just now"])
    now += 61
    controller.refreshLiveRows()
    XCTAssertEqual(captions(), ["History, cookies and cached files, for a time range."])
  }

  @MainActor private final class Front {
    var id = EngineProfileID("work")
    var all = [HistoryProfile(id: .default, name: "Default"), HistoryProfile(id: EngineProfileID("work"), name: "Work"),
               HistoryProfile(id: EngineProfileID("shut"), name: "Shut")]
  }

  /// Settings clears the profile of the Space in front and says so; what the row says is about that profile alone.
  func testSettingsClearsTheProfileInFrontAndNamesIt() async throws {
    let engine = InMemoryEngine(), own = Self.sample(), work = Self.sample(), front = Front()
    engine.dataClearing = own
    engine.dataClearingOfProfiles[front.id] = work
    let clearers = BrowsingDataClearers(engine: engine)
    let profiles = HistoryProfiles(all: { front.all }, front: { front.id }, history: { _ in nil },
                                   observe: { _ in SidebarObservation {} })
    let controller = try settings(clearers.target(in: profiles))
    let window = try XCTUnwrap(controller.window), root = try XCTUnwrap(window.contentView)
    let button = try XCTUnwrap(clearButton(in: root)), count = own.entries.count
    func sheet() throws -> ClearBrowsingDataSheet {
      button.performClick(nil)
      return try XCTUnwrap(window.attachedSheet?.windowController as? ClearBrowsingDataSheet)
    }
    let first = try sheet()
    XCTAssertEqual(first.content.profileLabel?.stringValue, "Profile: Work")
    await counted(first)
    first.content.clearButton.performClick(nil)
    await browserDataImportUntil("the sheet closing") { window.attachedSheet == nil }
    XCTAssertEqual(work.entries.map(\.kind).filter { $0 != .cookies }.count, 0)
    XCTAssertEqual(own.entries.count, count, "Default is untouched")
    XCTAssertEqual(captions(in: root), ["Cleared just now"])

    front.id = .default                                             // another Space, and back to Settings
    controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
    XCTAssertEqual(captions(in: root), [SettingsWindowController.clearBrowsingDataCaption], "Default was not cleared")
    let second = try sheet()
    XCTAssertEqual(second.content.profileLabel?.stringValue, "Profile: Default")
    second.content.cancelButton.performClick(nil)
    await browserDataImportUntil("the sheet closing") { window.attachedSheet == nil }

    front.id = EngineProfileID("shut")
    controller.refreshLiveRows()
    XCTAssertFalse(button.isEnabled, "the engine cannot clear this one")
    front.id = EngineProfileID("work")
    controller.refreshLiveRows()
    XCTAssertEqual(captions(in: root), ["Cleared just now"])

    front.all = [front.all[0]]
    let only = try sheet()
    XCTAssertNil(only.content.profileLabel, "one profile: nothing names it")
    XCTAssertTrue(only.model.clearer === clearers.clearer())
  }

  private func captions(in view: NSView) -> [String] {
    texts(in: view).filter { text in
      ["History, cookies", "Cleared just now", "Clearing...", "Could not"].contains { text.hasPrefix($0) }
    }
  }

  func testTheSettingsRowFollowsTheClearingAndNeverHidesAFailure() async throws {
    let engine = FakeEngine(), data = Self.sample(), hold = Hold(data)
    engine.dataClearing = data
    data.failing = [.cookies]
    let clearer = try XCTUnwrap(BrowsingDataClearer(engine: data))
    let controller = try settings(engine, clearer: clearer)
    let root = try XCTUnwrap(controller.window?.contentView), button = try XCTUnwrap(clearButton(in: root))
    clearer.clear(.init(kinds: [.history, .cookies], range: .allTime)) { _ in }
    XCTAssertEqual(captions(in: root), ["Clearing..."])
    XCTAssertFalse(button.isEnabled)
    await browserDataImportUntil("the engine clearing") { hold.isWaiting }
    hold.release()
    await browserDataImportUntil("the end") { !clearer.isClearing }
    XCTAssertEqual(captions(in: root), ["Could not remove cookies."], "history went, but not everything did")
    XCTAssertTrue(button.isEnabled)
    controller.refreshLiveRows()
    XCTAssertEqual(captions(in: root), ["Could not remove cookies."], "until the next try")
  }

  // MARK: - Pictures

  /// The Settings window as on screen, without its shadow. A sheet over it is taken with it: macOS rounds the sheet and
  /// dims the window, and drawing the views would miss both.
  private func picture(of window: NSWindow) throws -> Data {
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))    // the sheet slides in
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("clear-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: file) }
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
    try capture.run()
    capture.waitUntilExit()
    XCTAssertEqual(capture.terminationStatus, 0)
    return try Data(contentsOf: file)
  }

  /// Writes `clear-browsing-data-<state>-<light|dark>.png` to the folder `ARKT_CLEAR_SHOTS_DIR` names; skipped without.
  func testPictures() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_CLEAR_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_CLEAR_SHOTS_DIR to write the sheet's pictures")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for dark in [false, true] {
      for name in ["default", "alltime", "clearing", "long", "nothing", "empty", "failed"] {
        let data = name == "empty" ? InMemoryDataClearing() : Self.sample()
        if name == "failed" { data.failing = [.cookies] }
        let hold = ["clearing", "long"].contains(name) ? Hold(data) : nil
        let longWait = ManualSleeper()
        let clearer = BrowsingDataClearer(data)
        let controller = try settings(FakeEngine(), clearer: clearer)     // the row follows while this lives
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let (sheet, _) = open(data, on: window, longWait: longWait, clearer: clearer)
        sheet.window?.appearance = window.appearance
        if ["alltime", "clearing", "long", "failed"].contains(name) { sheet.content.rangePopUp.select("All time") }
        await counted(sheet)
        if name == "nothing" {
          for kind in [ClearableData.history, .cache] { _ = try row(kind, sheet).checkbox.accessibilityPerformPress() }
        }
        if ["clearing", "long", "failed"].contains(name) {
          sheet.content.clearButton.performClick(nil)
          await browserDataImportUntil(name) {
            let state = sheet.model.state
            return hold?.isWaiting
              ?? (state.estimate != nil && state.phase == .failed([.cookies], restRemoved: true))
          }
        }
        if name == "long" {
          await browserDataImportUntil(name) { longWait.parkedCount == 1 }
          longWait.resumeNext()
          await browserDataImportUntil(name) { sheet.model.state.isLongWait }
        }
        let look = dark ? "dark" : "light"
        try picture(of: window).write(to: folder.appending(path: "clear-browsing-data-\(name)-\(look).png"))
        // What the row says when the sheet is closed.
        if let row = ["long": "clearing", "failed": "failed", "alltime": "cleared"][name] {
          if name == "alltime" {
            sheet.content.clearButton.performClick(nil)
            await browserDataImportUntil(name) { window.attachedSheet == nil }
          }
          if let open = window.attachedSheet { open.cancelOperation(nil) }
          XCTAssertNotEqual(captions(in: try XCTUnwrap(window.contentView)), [
            SettingsWindowController.clearBrowsingDataCaption], row)
          withExtendedLifetime(controller) {}
          try picture(of: window).write(to: folder.appending(path: "settings-row-\(row)-\(look).png"))
        }
        hold?.release()
      }
    }
  }
}
