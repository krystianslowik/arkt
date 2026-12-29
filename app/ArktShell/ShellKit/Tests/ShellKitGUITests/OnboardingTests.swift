import AppKit
import ArcImport
@testable import CoreBridge
import EngineAPITestSupport
import SidebarModel
import XCTest
@testable import ShellUI

/// Services the tests drive by hand: the Arc check, the count stream and the import answer when the test says so.
@MainActor
final class FakeOnboardingServices: OnboardingServices {
  var arcFound: Bool
  var isDefault = false
  var countsToSend: [OnboardingCounts] = [OnboardingCounts(spaces: 2, pinnedTabs: 37, favorites: 12, folders: 9)]
  var countFails = false
  var saved: [OnboardingFlow.Snapshot] = []
  var completed = 0
  var makeDefaultCalls = 0
  /// Keeps the system's default-browser prompt up until `answerDefaultPrompt()`; false answers at once.
  var holdsDefaultPrompt = false
  private var defaultPromptContinuation: CheckedContinuation<Void, Never>?
  /// Spaces the fake import adds, with their themes.
  var importSpaces: [(String, SpaceThemeInfo)] = [
    ("Personal", SpaceThemeInfo(baseColors: [.srgb(hex: 0xF4E4EC), .srgb(hex: 0xEFA8C4)], isDark: false)),
  ]
  var importFails = false
  /// Items the fake import reports as not imported.
  var importSkipped = 0
  private var importContinuation: CheckedContinuation<Void, Never>?
  private(set) var importStarted = false
  /// The browser data import the Import step hands off to; nil keeps the step's own import.
  var makeImportSource: (@MainActor () -> any BrowserDataImportSource)?
  let sidebar: StubSidebar

  init(sidebar: StubSidebar, arcFound: Bool) {
    self.sidebar = sidebar
    self.arcFound = arcFound
  }

  /// Keeps the Arc check going until `answerArcCheck()` (#1050); false answers at once.
  var holdsArcCheck = false
  private(set) var arcChecks = 0
  private var arcCheckContinuation: CheckedContinuation<Void, Never>?

  func checkArc() async -> Bool {
    arcChecks += 1
    if holdsArcCheck { await withCheckedContinuation { arcCheckContinuation = $0 } }
    return arcFound
  }

  func answerArcCheck() {
    holdsArcCheck = false
    arcCheckContinuation?.resume()
    arcCheckContinuation = nil
  }


  /// The existence check of the first page.
  private(set) var browserChecks = 0
  func hasBrowserData() async -> Bool {
    browserChecks += 1
    return arcFound
  }

  private(set) var importStepLefts = 0
  func importStepLeft() { importStepLefts += 1 }

  func countArcData() -> AsyncThrowingStream<OnboardingCounts, any Error> {
    let updates = countsToSend, fails = countFails
    return AsyncThrowingStream { continuation in
      for update in updates { continuation.yield(update) }
      if fails { continuation.finish(throwing: CocoaError(.fileReadCorruptFile)) } else { continuation.finish() }
    }
  }

  func makeBrowserDataImport() -> (any BrowserDataImportSource)? { makeImportSource?() }

  func importArcData() async -> OnboardingImportResult {
    importStarted = true
    await withCheckedContinuation { importContinuation = $0 }
    if importFails { return .failed }
    let added = importSpaces.map { sidebar.addSpace(title: $0.0, theme: $0.1) }
    return .imported(skipped: importSkipped, importedSpaces: added)
  }

  /// Lets the running import finish.
  func finishImport() {
    importContinuation?.resume()
    importContinuation = nil
  }

  func isDefaultBrowser() -> Bool { isDefault }
  func makeDefaultBrowser() async {
    makeDefaultCalls += 1
    guard holdsDefaultPrompt else { return }
    await withCheckedContinuation { defaultPromptContinuation = $0 }
  }

  /// The held system prompt closes.
  func answerDefaultPrompt() {
    defaultPromptContinuation?.resume()
    defaultPromptContinuation = nil
  }
  func saveProgress(_ snapshot: OnboardingFlow.Snapshot) { saved.append(snapshot) }
  func markCompleted() { completed += 1 }
}

/// A stage whose fold ends when the test says so, like the particle field's, which outlasts the browser's reveal.
@MainActor
final class LateFoldStage: OnboardingStage {
  let view = NSView()
  var drawsCounts: Bool { false }
  private var completion: (@MainActor () -> Void)?

  func show(_ formation: OnboardingFormation, appearance: OnboardingAppearance, animated: Bool) {}
  func finish(onto card: CGRect, appearance: OnboardingAppearance, completion: @escaping @MainActor () -> Void) {
    self.completion = completion
  }
  func setVisible(_ visible: Bool) {}

  func endFold() {
    let completion = completion
    self.completion = nil
    completion?()
  }
}

/// A stage that keeps the shapes it was asked for.
@MainActor
final class RecordingStage: OnboardingStage {
  let view = NSView()
  var drawsCounts: Bool { true }
  private(set) var shown: [OnboardingFormation] = []

  func show(_ formation: OnboardingFormation, appearance: OnboardingAppearance, animated: Bool) {
    shown.append(formation)
  }
  func finish(onto card: CGRect, appearance: OnboardingAppearance, completion: @escaping @MainActor () -> Void) {
    completion()
  }
  func setVisible(_ visible: Bool) {}
}

/// A stage that reports what the footer looked like the moment the fold began.
@MainActor
final class FoldWatchStage: OnboardingStage {
  let view = NSView()
  var drawsCounts: Bool { false }
  var onFoldStart: (@MainActor () -> Void)?

  func show(_ formation: OnboardingFormation, appearance: OnboardingAppearance, animated: Bool) {}
  func finish(onto card: CGRect, appearance: OnboardingAppearance, completion: @escaping @MainActor () -> Void) {
    onFoldStart?()
    completion()
  }
  func setVisible(_ visible: Bool) {}
}

/// Holds the onboarding's delayed work until the test runs it, so nothing waits on wall time.
@MainActor
final class ManualOnboardingSchedule {
  private(set) var delays: [TimeInterval] = []
  private var pending: [@MainActor () -> Void] = []
  /// The overlay of the flow it was installed on; it outlives the controller until the fold ends.
  private weak var view: OnboardingView?

  /// Whether that flow runs under Reduce Motion: the system's setting, so a runner can have it on.
  var reducesMotion: Bool { view?.appearanceModel.reduceMotion ?? false }

  func install(on onboarding: OnboardingController) {
    view = onboarding.view
    onboarding.schedule = { [weak self] delay, work in
      self?.delays.append(delay)
      self?.pending.append(work)
    }
  }

  /// Runs everything scheduled so far, as if every delay had passed, and clears `delays` with it, so each batch of
  /// delays reads on its own.
  func runAll() {
    let work = pending
    pending = []
    delays = []
    for item in work { item() }
  }
}

/// The first run over a real shell window (onboarding spec sections 2, 6, 10 to 13): both branches to the browser,
/// Skip setup, the Name field's Escape, the arrow rules, resume, and no "Arc" in anything VoiceOver reads.
@MainActor
final class OnboardingTests: XCTestCase {
  /// The finish's reveal and browser handoff of every flow `present` opens: tests run them with `handOff()`, so no
  /// test waits on the real 0.9 s delay.
  private let handoff = ManualOnboardingSchedule()
  /// Every window `makeWindow` made, closed in tearDown whatever the test did.
  private var windows: [ShellWindowController] = []
  /// The services of every flow `present` opened; tearDown answers a prompt a failed test left held.
  private var presentedServices: [FakeOnboardingServices] = []
  /// A Skip setup question a test holds open; tearDown answers No if a failed test left it up.
  private var heldSkipAnswer: (@MainActor (Bool) -> Void)?

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for services in presentedServices { services.answerDefaultPrompt() }
    heldSkipAnswer?(false)
    heldSkipAnswer = nil
    presentedServices = []
    for window in windows { window.close() }
    windows = []
  }

  private func makeWindow(_ sidebar: any SidebarSource = StubSidebar(),
                          height: CGFloat = 720) -> ShellWindowController {
    let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
    windows.append(controller)
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1120, height: height), display: false)
    controller.rootView.layoutSubtreeIfNeeded()
    return controller
  }

  private func makeWindowWithProfiles(height: CGFloat = 720, width: CGFloat = 1120) -> ShellWindowController {
    let engine = InMemoryEngine()
    engine.offersProfiles = true
    let controller = ShellWindowController(engine: engine, sidebar: StubSidebar())
    windows.append(controller)
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: width, height: height), display: false)
    controller.rootView.layoutSubtreeIfNeeded()
    return controller
  }

  private func present(_ window: ShellWindowController, _ services: FakeOnboardingServices,
                       mode: OnboardingMode = .firstRun, resume: OnboardingFlow.Snapshot? = nil,
                       extensions: Bool = false, stage: (any OnboardingStage)? = nil) -> OnboardingController {
    presentedServices.append(services)
    let onboarding = window.presentOnboarding(
      services: services, options: .init(mode: mode, includesExtensions: extensions, resume: resume), stage: stage)
    onboarding.view.layoutSubtreeIfNeeded()
    handoff.install(on: onboarding)
    spin(until: { onboarding.flow.conditions.arc != .checking })
    return onboarding
  }

  /// The finish scheduled its reveal and browser handoff: runs both as if their delays had passed, and checks the
  /// window hands back to the browser. The overlay waits for them, never for wall time. Under Reduce Motion (the
  /// system's, or a test's) the reveal is at once and the handoff after 50 ms.
  private func handOff(_ window: ShellWindowController, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(handoff.delays, handoff.reducesMotion ? [0, 0.05] : [0.65, 0.9],
                   "the finish scheduled the reveal and the handoff", file: file, line: line)
    XCTAssertTrue(window.isShowingOnboarding, "the browser waits for its delay", file: file, line: line)
    handoff.runAll()
    XCTAssertFalse(window.isShowingOnboarding, "the browser shows", file: file, line: line)
  }

  /// Runs the main run loop until `condition` holds (tasks on the main actor run meanwhile).
  @discardableResult
  private func spin(timeout: TimeInterval = 3, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return condition()
  }

  /// Presses the primary button and waits for the step to change (Make default answers after the system prompt).
  private func pressPrimaryAndWait(_ onboarding: OnboardingController) {
    let before = onboarding.flow.step
    onboarding.performPrimary()
    spin { onboarding.flow.step != before || onboarding.isFinished }
  }

  private func stepView(_ onboarding: OnboardingController) throws -> OnboardingStepView {
    try XCTUnwrap(onboarding.view.stepView)
  }

  /// Every label, value and title VoiceOver can read under `element`.
  private func accessibilityStrings(_ element: Any) -> [String] {
    var strings: [String] = []
    // Not only views: a button is listed as its cell (#799).
    if let element = element as? any NSAccessibilityProtocol {
      strings += [element.accessibilityLabel(), element.accessibilityValue() as? String, element.accessibilityTitle()]
        .compactMap { $0 }
      for child in element.accessibilityChildren() ?? [] { strings += accessibilityStrings(child) }
    }
    return strings
  }

  // MARK: - Spaces and profiles

  /// `resized`: the size the user gave the window after the flow opened it.
  private func atProfilesStep(_ window: ShellWindowController, mode: OnboardingMode = .firstRun,
                              resized: NSSize? = nil) -> OnboardingController {
    let services = FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false)
    let onboarding = present(window, services, mode: mode, stage: CoreAnimationOnboardingStage())
    if let resized {
      window.window?.setFrame(NSRect(origin: .zero, size: resized), display: false)
      window.rootView.layoutSubtreeIfNeeded()
      onboarding.view.layoutSubtreeIfNeeded()
    }
    onboarding.performPrimary()                                                  // Welcome
    onboarding.performPrimary()                                                  // Make it yours
    onboarding.view.layoutSubtreeIfNeeded()
    return onboarding
  }

  /// Both heights of section 4: the headline is one sentence a line, and nothing meets the footer.
  func testTheProfilesStepFitsTheWindow() throws {
    for (width, height) in [(1120.0, 720.0), (1000.0, 680.0), (1000.0, 620.0), (1440.0, 900.0)] {
      let window = makeWindowWithProfiles(height: height, width: width)
      let onboarding = atProfilesStep(window, resized: NSSize(width: width, height: height))
      XCTAssertEqual(onboarding.view.bounds.height, height, accuracy: 1)
      XCTAssertEqual(onboarding.flow.step, .spaceProfiles)
      let step = try stepView(onboarding)
      step.layoutSubtreeIfNeeded()
      let style = BrandType.Role.pairTitle.style(compact: step.compact)
      XCTAssertEqual(step.title.textSize.height, ceil(2 * (style.lineHeight ?? 0)), "two lines at \(width)")
      // A "p" above an "f": the lines are further apart than a descender and an ascender reach.
      let font = BrandType.font(for: style)
      XCTAssertGreaterThan(style.lineHeight ?? 0, font.ascender - font.descender - (font.ascender - font.capHeight))
      let picture = try XCTUnwrap(step.picture)
      let button = try XCTUnwrap(step.primaryButton)
      XCTAssertNil(step.secondaryButton)
      XCTAssertGreaterThan(picture.frame.height, 180, "\(width) x \(height)")
      XCTAssertGreaterThanOrEqual(step.title.frame.minY - picture.frame.maxY, 22, "air under the labels")
      XCTAssertLessThanOrEqual(step.title.frame.maxY, step.ledeLabel.frame.minY)
      XCTAssertLessThanOrEqual(step.ledeLabel.frame.maxY, button.frame.minY)
      XCTAssertLessThanOrEqual(button.frame.maxY, onboarding.view.skipButton.frame.minY, "\(width) x \(height)")
    }
  }

  /// VoiceOver hears the picture as one sentence, then the headline and the text; Tab goes Continue, Back, Skip setup.
  func testTheProfilesStepReadsAndTabs() throws {
    let onboarding = atProfilesStep(makeWindowWithProfiles())
    let step = try stepView(onboarding)
    let spoken = accessibilityStrings(step)
    XCTAssertEqual(spoken.filter { $0 == OnboardingCopy.profilesPicture }.count, 1)
    XCTAssertTrue(spoken.contains("Spaces hold tabs. Profiles hold accounts."))
    XCTAssertFalse(spoken.contains("Weekend recipes"), "the drawing's words are not read")
    XCTAssertTrue(step.voiceOverStart === step.stageElement, "moving forward from there meets the headline")
    let button = try XCTUnwrap(step.primaryButton)
    XCTAssertEqual(step.keyViews, [button])
    XCTAssertTrue(button.nextKeyView === onboarding.view.backButton)
  }

  func testTheProfilesStepKeepsOneSpaceOnBackAndIgnoresEscape() throws {
    let window = makeWindowWithProfiles()
    let onboarding = atProfilesStep(window)
    let spaces = window.sidebar.spaceOrder.count
    onboarding.performEscape()
    XCTAssertEqual(onboarding.flow.step, .spaceProfiles)
    onboarding.performBack()
    XCTAssertEqual(onboarding.flow.step, .theme)
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .spaceProfiles)
    XCTAssertEqual(window.sidebar.spaceOrder.count, spaces)
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
  }

  /// The first Space's step says what a Space is, on one line; with profiles the step after it says it, and this one
  /// does not say it twice.
  func testTheFirstSpaceStepSaysWhatASpaceIs() throws {
    for offers in [true, false] {
      let window = offers ? makeWindowWithProfiles(height: 680, width: 1000) : makeWindow(height: 680)
      let services = FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false)
      let onboarding = present(window, services, stage: CoreAnimationOnboardingStage())
      onboarding.performPrimary()
      let step = try stepView(onboarding)
      step.layoutSubtreeIfNeeded()
      XCTAssertEqual(step.content.lede, offers ? "Keep one for each topic. You can add more later."
        : "A Space is a set of tabs. You can make more, for other topics.")
      let line = BrandType.Role.note.style(compact: step.compact)
      XCTAssertLessThan(step.ledeLabel.frame.height, 2 * (line.lineHeight ?? 0))
      XCTAssertLessThanOrEqual(try XCTUnwrap(step.primaryButton).frame.maxY, onboarding.view.skipButton.frame.minY)
    }
  }

  /// Under Reduce Motion the picture only fades in.
  func testTheProfilesPictureDoesNotMoveUnderReduceMotion() throws {
    let onboarding = atProfilesStep(makeWindowWithProfiles())
    let step = try stepView(onboarding)
    let layer = try XCTUnwrap(step.picture?.layer)
    for reduceMotion in [false, true] {
      layer.removeAllAnimations()
      step.reveal(reduceMotion: reduceMotion, firstReveal: false)
      XCTAssertNotNil(layer.animation(forKey: "opacity"))
      XCTAssertEqual(layer.animation(forKey: "transform") == nil, reduceMotion)
    }
  }

  func testWelcomeToArktShowsTheProfilesStep() {
    let window = makeWindowWithProfiles()
    let services = FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false)
    let onboarding = present(window, services, mode: .reentry)
    XCTAssertTrue(onboarding.flow.kinds.contains(.spaceProfiles))
  }

  /// Help > Welcome to Arkt over a window at its smallest: it grows as on the first run, so every step's buttons show.
  func testWelcomeToArktGrowsASmallWindow() throws {
    let window = makeWindowWithProfiles(height: 420, width: 640)
    let onboarding = atProfilesStep(window, mode: .reentry)
    let frame = try XCTUnwrap(window.window?.frame)
    let visible = try XCTUnwrap((window.window?.screen ?? NSScreen.main)?.visibleFrame)
    XCTAssertGreaterThanOrEqual(frame.width, min(ShellWindowController.onboardingMinimumSize.width, visible.width))
    XCTAssertGreaterThanOrEqual(frame.height, min(ShellWindowController.onboardingMinimumSize.height, visible.height))
    let step = try stepView(onboarding)
    step.layoutSubtreeIfNeeded()
    let button = try XCTUnwrap(step.primaryButton)
    XCTAssertLessThanOrEqual(button.frame.maxY, onboarding.view.skipButton.frame.minY)
    XCTAssertTrue(onboarding.view.bounds.contains(onboarding.view.backButton.frame))
    XCTAssertTrue(onboarding.view.bounds.contains(onboarding.view.skipButton.frame))
  }

  func testWelcomeToArktLeavesABigWindowAlone() throws {
    let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
    let frames = [NSRect(x: visible.maxX - 200, y: visible.minY - 100, width: 1120, height: 720),     // partly off screen
                  NSRect(x: visible.minX - 50, y: visible.minY, width: visible.width + 300, height: 720)]   // too wide
    for frame in frames {
      let window = makeWindowWithProfiles()
      window.window?.setFrame(frame, display: false)
      let before = try XCTUnwrap(window.window?.frame)
      _ = atProfilesStep(window, mode: .reentry)
      XCTAssertEqual(window.window?.frame, before)
    }
  }

  func testTheWindowGrownForTheWelcomeGoesBackUnlessTheUserMovedIt() throws {
    for userMovesIt in [false, true] {
      let window = makeWindowWithProfiles(height: 420, width: 640)
      let before = try XCTUnwrap(window.window?.frame)
      _ = atProfilesStep(window, mode: .reentry)
      var grown = try XCTUnwrap(window.window?.frame)
      XCTAssertNotEqual(grown, before)
      if userMovesIt {
        grown.origin.x += 40
        window.window?.setFrame(grown, display: false)
      }
      window.onboardingDidFinish()
      XCTAssertEqual(window.window?.frame, userMovesIt ? grown : before, "moved: \(userMovesIt)")
    }
  }

  /// The session is saved on losing focus and before the tabs close, both while the welcome still has the window.
  func testLosingFocusOrClosingInTheMiddleOfTheWelcomeSavesTheUsersFrame() throws {
    let suite = "OnboardingTests.\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let store = WindowSessionStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    let set = ShellWindowSet(engine: InMemoryEngine(), sidebar: StubSidebar.sample(), sessionStore: store)
    let window = set.openWindow()
    windows.append(window)
    let real = try XCTUnwrap(window.window)
    let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
    real.setFrame(NSRect(x: visible.minX + 40, y: visible.minY + 40, width: 640, height: 440), display: false)
    let before = real.frame
    _ = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false),
                mode: .reentry, stage: CoreAnimationOnboardingStage())
    XCTAssertNotEqual(real.frame, before, "grown")

    window.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    XCTAssertEqual(store.load()?.frame, before, "losing focus")
    store.save(WindowSessionState(frame: .init(x: 0, y: 0, width: 700, height: 500), screenFrame: nil, space: nil,
                                  currentTab: nil, selectedTabs: [:]))
    _ = window.windowShouldClose(real)
    window.close()
    XCTAssertEqual(store.load()?.frame, before, "closing")
  }

  func testAGrownWindowDoesNotGoBackOffEveryScreen() throws {
    let window = makeWindowWithProfiles(height: 420, width: 640)
    window.window?.setFrame(NSRect(x: 9000, y: 9000, width: 640, height: 420), display: false)
    let before = try XCTUnwrap(window.window?.frame)
    _ = atProfilesStep(window, mode: .reentry)
    let grown = try XCTUnwrap(window.window?.frame)
    XCTAssertNotEqual(grown, before)
    window.onboardingDidFinish()
    XCTAssertEqual(window.window?.frame, grown)
  }

  // MARK: - The tour's keys (#1021)

  /// The tip on screen names the keys the commands have when it shows, in its text and for VoiceOver.
  func testTheTourNamesTheCurrentKeys() throws {
    let suite = "dev.arkt.tests.tourKeys.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let saved = NSApp.mainMenu
    let menu = MainMenu.make(commands: AppCommands()).menu
    NSApp.mainMenu = menu
    defer {
      ShortcutCatalog.unbind(from: menu)
      NSApp.mainMenu = saved
      UserDefaults().removePersistentDomain(forName: suite)
    }
    let model = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
    ShortcutCatalog.bind(model: model, to: menu)
    model.setBinding(ShortcutBinding(key: "y", modifiers: [.command, .shift]), for: ShortcutCommands.newTab)
    model.setBinding(nil, for: ShortcutCommands.closeTab)
    let window = makeWindow()
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false),
                             resume: .init(step: "tour-1", imported: false, importSkipped: 0),
                             stage: CoreAnimationOnboardingStage())
    XCTAssertEqual(onboarding.flow.step, .tour(tip: 1))
    let first = try stepView(onboarding).content
    XCTAssertEqual(first.lede, "Press Shift-Command-Y to search or type an address. "
                   + "Command-L edits the address of the current tab.")
    XCTAssertEqual(first.ledeEmphasis, ["Shift-Command-Y", "Command-L"])
    XCTAssertEqual(first.stageLabel, "Shift Command Y, Command L")
    pressPrimaryAndWait(onboarding)
    XCTAssertEqual(onboarding.flow.step, .tour(tip: 2))
    let second = try stepView(onboarding).content
    XCTAssertEqual(second.lede, "Closing a tab keeps it in the Archive, so you can find it again.")
    XCTAssertNil(second.stageLabel)
  }

  /// A key changed while its tip is on screen: after a resize or a new appearance, text and drawing name the same one.
  func testATipOnScreenRedrawsItsTextAndKeycapsTogether() throws {
    let suite = "dev.arkt.tests.tourKeys.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let saved = NSApp.mainMenu
    let menu = MainMenu.make(commands: AppCommands()).menu
    NSApp.mainMenu = menu
    defer {
      ShortcutCatalog.unbind(from: menu)
      NSApp.mainMenu = saved
      UserDefaults().removePersistentDomain(forName: suite)
    }
    let model = ShortcutEditorModel(catalog: ShortcutCatalog.definitions(from: menu), defaults: defaults)
    ShortcutCatalog.bind(model: model, to: menu)
    let window = makeWindow()
    let stage = CoreAnimationOnboardingStage()
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false),
                             resume: .init(step: "tour-1", imported: false, importSkipped: 0), stage: stage)
    func caps() -> Int {
      (stage.view.layer?.sublayers?.last?.sublayers ?? []).filter { $0.name == TourDrawing.keyCapName }.count
    }
    XCTAssertEqual(caps(), 4)

    model.setBinding(ShortcutBinding(key: "y", modifiers: [.command, .shift]), for: ShortcutCommands.newTab)
    let content = try XCTUnwrap(window.window)
    XCTAssertTrue(content.makeFirstResponder(try stepView(onboarding).primaryButton))
    let old = try stepView(onboarding)
    content.setContentSize(NSSize(width: content.frame.width + 40, height: content.frame.height))
    content.layoutIfNeeded()
    XCTAssertTrue(try stepView(onboarding) === old, "the step is not replaced while its parent is laid out")
    XCTAssertEqual(caps(), 4, "the drawing waits for the text")
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    XCTAssertEqual(caps(), 5)
    XCTAssertEqual(try stepView(onboarding).content.stageLabel, "Shift Command Y, Command L")
    XCTAssertTrue(content.firstResponder === (try stepView(onboarding).primaryButton), "the focus stays on Next (#1056)")

    model.setBinding(nil, for: ShortcutCommands.newTab)
    let flavor: ThemeFlavor = onboarding.view.appearanceModel.flavor == .dark ? .light : .dark
    onboarding.appearanceChanged(OnboardingAppearance(flavor: flavor))
    XCTAssertEqual(caps(), 2)
    XCTAssertEqual(try stepView(onboarding).content.stageLabel, "Command L")
  }

  // MARK: - Covering the window

  func testCoversTheWindowAndDisablesWindowMenus() throws {
    let window = makeWindow()
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false))
    XCTAssertTrue(window.isShowingOnboarding)
    XCTAssertTrue(onboarding.view.superview === window.window?.contentView)
    XCTAssertEqual(onboarding.view.frame, window.window?.contentView?.bounds)
    XCTAssertEqual(onboarding.view.accessibilityIdentifier(), AXID.Onboarding.root)
    XCTAssertEqual(onboarding.view.accessibilityLabel(), "Welcome to Arkt")
    XCTAssertTrue(window.rootView.card.isHidden && window.rootView.sidebarContainer.isHidden)
    let item = NSMenuItem(title: "New Tab", action: #selector(ShellWindowController.newTab(_:)), keyEquivalent: "t")
    XCTAssertFalse(window.validateMenuItem(item))
    XCTAssertEqual(try stepView(onboarding).accessibilityIdentifier(), AXID.Onboarding.step("welcome"))
    XCTAssertEqual(try stepView(onboarding).primaryButton?.keyEquivalent, "\r")
    window.close()
  }

  func testWindowIsAtLeast1000By680() throws {
    let window = makeWindow(height: 500)
    window.window?.setFrame(NSRect(x: 0, y: 0, width: 800, height: 500), display: false)
    _ = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false))
    let frame = try XCTUnwrap(window.window?.frame)
    let visible = try XCTUnwrap(window.window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame)
    XCTAssertEqual(frame.width, min(1000, visible.width), accuracy: 1)
    XCTAssertGreaterThanOrEqual(frame.height, min(680, visible.height) - 1)
    window.close()
  }

  // MARK: - Arc found: import, Imported swatch, to the browser

  func testArcBranchImportsAndLandsOnTheFirstImportedSpace() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    let stage = LateFoldStage()
    let onboarding = present(window, services, stage: stage)
    onboarding.performPrimary()                                           // Get started
    XCTAssertEqual(onboarding.flow.step, .importData)
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    XCTAssertEqual(onboarding.counts.pinnedTabs, 37)
    var step = try stepView(onboarding)
    XCTAssertTrue(step.primaryButton?.isEnabled == true)
    XCTAssertEqual(step.primaryButton?.accessibilityIdentifier(), AXID.Onboarding.importData)
    XCTAssertEqual(onboarding.view.progressLabel.text, "1 of 5")
    XCTAssertFalse(onboarding.view.backButton.isEnabled, "no Back on the first step")

    onboarding.performPrimary()                                           // Import
    XCTAssertTrue(spin { services.importStarted })
    XCTAssertEqual(onboarding.flow.importPhase, .importing)
    XCTAssertFalse(onboarding.view.backButton.isEnabled, "Back is hidden while importing")
    onboarding.performEscape()
    XCTAssertEqual(onboarding.flow.importPhase, .importing, "Escape is ignored while importing")
    step = try stepView(onboarding)
    XCTAssertEqual(step.primaryButton?.isEnabled, false)
    services.finishImport()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .imported(skipped: 0) })
    step = try stepView(onboarding)
    XCTAssertNil(step.secondaryButton, "Imported has Continue only")
    XCTAssertEqual(step.primaryButton?.accessibilityIdentifier(), AXID.Onboarding.continueButton)
    XCTAssertEqual(stub.spaceOrder.count, 1)

    onboarding.performPrimary()                                           // Continue
    XCTAssertEqual(onboarding.flow.step, .theme)
    let theme = try XCTUnwrap(onboarding.theme)
    XCTAssertEqual(theme.selectedTitle, "Imported")
    XCTAssertEqual(theme.placeholder, "Personal")
    step = try stepView(onboarding)
    XCTAssertEqual(step.segment?.isEnabled, false, "Appearance is disabled while Imported is selected")
    XCTAssertEqual(step.swatches?.swatchViews.count, 7)
    step.swatches?.onSelect?(3)                                           // Paper
    XCTAssertEqual(onboarding.theme?.selectedTitle, "Paper")
    onboarding.performEscape()                                            // Skip restores
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    let imported = try XCTUnwrap(stub.spaceOrder.first)
    XCTAssertEqual(stub.space(imported)?.theme, services.importSpaces[0].1, "Skip keeps the imported look")
    XCTAssertEqual(stub.space(imported)?.title, "Personal")

    onboarding.performEscape()                                            // Not now
    XCTAssertEqual(onboarding.flow.step, .tour(tip: 1))
    for _ in 1...5 { onboarding.performPrimary() }
    XCTAssertEqual(onboarding.flow.step, .done)
    XCTAssertTrue(onboarding.view.skipButton.isEnabled == false, "Done shows an empty footer")
    onboarding.performPrimary()                                           // Start browsing
    handOff(window)
    XCTAssertNotNil(onboarding.view.superview, "the field is still folding")
    stage.endFold()
    XCTAssertNil(onboarding.view.superview, "the overlay leaves once the field faded")
    XCTAssertEqual(services.completed, 1)
    XCTAssertEqual(stub.spaceOrder, [imported], "no Space is added after an import")
    XCTAssertEqual(window.currentSpace, imported)
    XCTAssertEqual(stub.children(of: .today(imported)), [], "no tab is added (#1050)")
    XCTAssertEqual(window.firstPage?.state.rows.map(\.step), [.defaultBrowser], "the step that was skipped")
    XCTAssertTrue(window.commandBar.isVisible, "the command bar opens")
    XCTAssertFalse(window.rootView.card.isHidden)
    window.commandBar.hide()
    window.close()
  }

  /// A browser without Spaces (#654): bookmarks in the large number, visits under them, and no line about Spaces.
  func testABrowserWithoutSpacesCountsBookmarksAndPages() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    services.countsToSend = [OnboardingCounts(bookmarks: 0, visits: 0), OnboardingCounts(bookmarks: 248, visits: 1)]
    let onboarding = present(window, services)
    onboarding.performPrimary()                                           // Get started
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    let counts = try XCTUnwrap(try stepView(onboarding).countsView)
    XCTAssertEqual(counts.numberFrames().map(\.text), ["248", "1"])
    XCTAssertGreaterThan(counts.numberFrames()[0].size, counts.numberFrames()[1].size)
    XCTAssertEqual(counts.accessibilityOrder.map { $0.accessibilityLabel() },
                   ["248 bookmarks", "1 page from the last 90 days"])
    let shown = counts.subviews.compactMap { $0 as? BrandLabel }.filter { !$0.isHidden }.map(\.text)
    XCTAssertEqual(Set(shown), ["248", "bookmarks", "1", "page from the last 90 days"])

    // Without bookmarks (#639) the pages are the large number, and nothing else is there.
    let large = counts.numberFrames()[0].size
    counts.update(OnboardingCounts(bookmarks: nil, visits: 7), state: .ready, hidesNumbers: false)
    XCTAssertEqual(counts.numberFrames().map(\.text), ["7"])
    XCTAssertEqual(counts.numberFrames()[0].size, large)
    let step = try stepView(onboarding)
    step.layoutSubtreeIfNeeded()
    XCTAssertEqual(counts.frame.height, counts.blockHeight, accuracy: 1, "no gap where the second row was")
    XCTAssertEqual(counts.accessibilityOrder.map { $0.accessibilityLabel() }, ["7 pages from the last 90 days"])
    XCTAssertEqual(OnboardingCopy.foundAnnouncement(OnboardingCounts(bookmarks: nil, visits: 7)),
                   "Found 7 pages from the last 90 days.")
    window.close()
  }

  /// Nothing of it is read before Import: the step names the browser instead of showing numbers.
  func testABrowserThatWasNotReadIsNamedWithoutNumbers() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    services.countsToSend = [OnboardingCounts(browser: "Google Chrome")]
    let stage = RecordingStage()
    let onboarding = present(window, services, stage: stage)
    onboarding.performPrimary()                                           // Get started
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    let step = try stepView(onboarding), counts = try XCTUnwrap(step.countsView)
    step.layoutSubtreeIfNeeded()
    XCTAssertEqual(step.content.lede, "From Google Chrome. It stays as it is.")
    XCTAssertTrue(step.primaryButton?.isEnabled == true)
    XCTAssertTrue(counts.numberFrames().isEmpty && counts.accessibilityOrder.isEmpty)
    XCTAssertEqual(counts.subviews.filter { !$0.isHidden }.count, 0)
    XCTAssertEqual(counts.frame.height, 0)
    // The mark stands where the numbers would, so the text is not stuck at the top.
    XCTAssertEqual(step.stageRect.height, step.stageSize.height)
    XCTAssertEqual(step.title.frame.minY, step.stageRect.maxY + 16, accuracy: 1)
    let mark = try XCTUnwrap(stage.shown.last.flatMap { if case .welcome(let rect) = $0 { rect } else { nil } })
    XCTAssertEqual(mark.midY, step.convert(step.stageRect, to: onboarding.view).midY, accuracy: 1)
    XCTAssertEqual(step.readingOrder.first { $0 is StageAccessibilityView }?.accessibilityLabel(),
                   OnboardingCopy.markLabel)
    XCTAssertEqual(OnboardingCopy.foundAnnouncement(onboarding.counts), "Found Google Chrome.")
    XCTAssertEqual(OnboardingCopy.importNote(.ready, mode: .reentry, browser: "Google Chrome"),
                   "From Google Chrome. Arkt adds what's new.")
    let left = services.importStepLefts
    step.secondaryButton?.onPress?()                                      // Start fresh
    XCTAssertTrue(spin { onboarding.flow.step == .theme })
    XCTAssertEqual(services.importStepLefts, left + 1, "what was read for the numbers is let go")
    window.close()
  }

  /// Before the first answer there is nothing to show: no "0 pinned tabs" that turns into a browser's name.
  func testNoZeroShowsBeforeTheBrowsersNameArrives() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    services.holdsArcCheck = true
    services.countsToSend = [OnboardingCounts(browser: "Google Chrome")]
    presentedServices.append(services)
    let stage = RecordingStage()
    let onboarding = window.presentOnboarding(
      services: services, options: .init(mode: .firstRun, includesExtensions: false), stage: stage)
    handoff.install(on: onboarding)
    XCTAssertTrue(spin { services.arcChecks == 1 })
    onboarding.performPrimary()                                           // Get started, before the check answers
    XCTAssertEqual(onboarding.flow.importPhase, .counting)
    XCTAssertEqual(try stepView(onboarding).countsView?.isHidden, true)
    services.answerArcCheck()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    XCTAssertFalse(stage.shown.contains { if case .counts(let counts) = $0 { !counts.numbers.isEmpty } else { false } })
    XCTAssertEqual(try stepView(onboarding).content.lede, "From Google Chrome. It stays as it is.")
    window.close()
  }

  // MARK: - Import hands off to the browser data import (#514)

  /// Import now opens the consent in place of the step, in the Hero style; Not now returns to the step untouched; a
  /// second Import runs to a result, and Continue returns to the step's Imported state. The footer stays.
  func testImportHandsOffToTheHeroConsentAndReturnsToImported() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    let importer = ScriptedProfileImporter()
    services.makeImportSource = {
      BrowserDataImportModel(coordinator: importer, root: URL(fileURLWithPath: "/nonexistent"), spaces: nil,
                             locale: Locale(identifier: "en_US"))
    }
    let onboarding = present(window, services)
    onboarding.performPrimary()                                           // Get started
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    let step = try stepView(onboarding)
    onboarding.performPrimary()                                           // Import now
    let hero = try XCTUnwrap(onboarding.view.importHero, "the consent replaces the step in place")
    XCTAssertTrue(step.isHidden)
    XCTAssertFalse(services.importStarted, "the step no longer imports at once")
    XCTAssertEqual(onboarding.flow.importPhase, .importing)
    XCTAssertFalse(onboarding.view.backButton.isEnabled, "no Back while the import shows")
    XCTAssertTrue(onboarding.view.skipButton.isEnabled, "Skip setup stays")
    XCTAssertEqual(onboarding.view.progressLabel.text, "1 of 5", "the footer stays")
    XCTAssertTrue(onboarding.view.subviews.contains(onboarding.stage.view), "the particle field stays")

    XCTAssertTrue(spin { importer.consent != nil })
    let counts = ProfileDataCounts(historyURLs: 100, historyVisits: 48_210, bookmarks: 0, cookies: 3_904, logins: 312, extensions: 14)
    let answer = Task { @MainActor in await importer.consent?(counts) ?? nil }
    XCTAssertTrue(spin { hero.source.state.phase == .consent })
    XCTAssertEqual(hero.content.title.text, "Choose what comes over.")
    XCTAssertEqual(hero.content.eyebrow.text, "Your browser data")
    XCTAssertEqual(hero.content.groupViews.map { $0.heading.text }, ["Ready to import", "Needs your Mac password"])
    XCTAssertEqual(hero.primaryButton.title, "Import")
    XCTAssertEqual(hero.secondaryButton.title, "Not now")
    XCTAssertEqual(hero.primaryButton.frame.height, 40)
    // 52 pt rows, 44 pt in a window under 700 pt (the runner's screen decides): the layout's own constant.
    XCTAssertEqual(hero.content.rowViews[.history]?.preferredHeight(width: 600), hero.content.style.rowHeight)
    XCTAssertTrue([44, 52].contains(hero.content.style.rowHeight))
    XCTAssertEqual(hero.content.rowViews[.history]?.valueText.text, "48,210")
    XCTAssertNotNil(hero.content.groupViews[1].noticeView, "the Keychain line, inside the second group")
    XCTAssertEqual(hero.primaryButton.accessibilityIdentifier(), AXID.BrowserDataImport.primary)
    XCTAssertTrue(onboarding.view.accessibilityChildren()?.contains { ($0 as? NSView) === hero.content } == true)

    onboarding.performEscape()                                            // Not now
    XCTAssertTrue(spin { onboarding.view.importHero == nil })
    XCTAssertEqual(onboarding.flow.importPhase, .ready, "Not now returns to the step as it was")
    XCTAssertEqual(onboarding.announcements.filter { $0 == "Bring your stuff over." }.count, 1, "once, after declining too")
    XCTAssertFalse(try stepView(onboarding).isHidden)
    XCTAssertEqual(try stepView(onboarding).primaryButton?.isEnabled, true)
    _ = Task { _ = await answer.value }
    XCTAssertNotNil(hero.superview, "the hero stays for its fade")
    XCTAssertEqual(handoff.delays, [0.22], "the hero leaves after its 200 ms fade")
    handoff.runAll()
    XCTAssertNil(hero.superview, "the hero leaves after its fade")

    onboarding.performPrimary()                                           // Import now, again
    let second = try XCTUnwrap(onboarding.view.importHero)
    XCTAssertTrue(spin { importer.consent != nil })
    let secondAnswer = Task { @MainActor in await importer.consent?(counts) ?? nil }
    XCTAssertTrue(spin { second.source.state.phase == .consent })
    second.primaryButton.performClick(nil)                                // Import
    XCTAssertTrue(spin { second.content.title.text == "Bringing it over." })
    XCTAssertTrue(second.content.primaryButton.isHidden, "Cancel is the only button while importing")
    importer.send(.progress(.history, .writing(done: 100, total: 48_210)))
    XCTAssertTrue(spin { second.content.rowViews[.history]?.valueText.text == "100 of 48,210" })
    var summary = ProfileImportSummary()
    summary.outcomes = [.history: .done(ImportItemCounts(written: 48_210)), .extensions: .done(ImportItemCounts(written: 14)),
                        .cookies: .done(ImportItemCounts(written: 3_904)), .passwords: .done(ImportItemCounts(written: 312))]
    importer.finish(summary)
    XCTAssertTrue(spin { second.content.title.text == "Your setup is here." })
    XCTAssertEqual(second.primaryButton.title, "Continue")
    XCTAssertEqual(onboarding.flow.importPhase, .importing, "the step is not Imported until Continue")
    second.primaryButton.performClick(nil)
    XCTAssertTrue(spin { onboarding.flow.importPhase == .imported(skipped: 0) })
    XCTAssertNil(onboarding.view.importHero)
    XCTAssertEqual(try stepView(onboarding).primaryButton?.accessibilityIdentifier(), AXID.Onboarding.continueButton)
    XCTAssertEqual(services.saved.last?.imported, true)
    _ = secondAnswer
    window.close()
  }

  /// Cancel before anything came over, then the result's button (#938): the step is back at its start, with
  /// Start fresh to move on without an import (the first run here) or a second import that succeeds (the second).
  func testAnImportCancelledBeforeAnythingCameOverReturnsToTheStepsStart() throws {
    for importsAgain in [false, true] {
      let stub = StubSidebar()
      let linkSpace = stub.addSpace(title: "Space 1")
      let window = makeWindow(stub)
      let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
      let importer = ScriptedProfileImporter()
      services.makeImportSource = {
        BrowserDataImportModel(coordinator: importer, root: URL(fileURLWithPath: "/nonexistent"), spaces: nil,
                               locale: Locale(identifier: "en_US"))
      }
      let onboarding = present(window, services)
      onboarding.performPrimary()                                           // Get started
      XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })

      let counts = ProfileDataCounts(historyURLs: 100, historyVisits: 48_210, bookmarks: 0, cookies: 0, logins: 0, extensions: 0)
      func runImport(_ summary: ProfileImportSummary) throws {
        importer.consent = nil
        onboarding.performPrimary()                                         // Import now
        let hero = try XCTUnwrap(onboarding.view.importHero)
        XCTAssertTrue(spin { importer.consent != nil })
        let answer = Task { @MainActor in await importer.consent?(counts) ?? nil }
        XCTAssertTrue(spin { hero.source.state.phase == .consent })
        hero.primaryButton.performClick(nil)                                // Import
        XCTAssertTrue(spin { hero.source.state.phase == .progress })
        if summary.cancelled { hero.source.cancel() }
        importer.finish(summary)
        XCTAssertTrue(spin { hero.source.state.phase == .result })
        hero.primaryButton.performClick(nil)
        XCTAssertTrue(spin { onboarding.view.importHero == nil })
        _ = answer
      }

      var cancelled = ProfileImportSummary()
      cancelled.cancelled = true
      cancelled.outcomes = [.history: .skipped(reason: "cancelled")]
      try runImport(cancelled)
      XCTAssertEqual(importer.cancels, 1)
      XCTAssertEqual(onboarding.flow.importPhase, .ready)
      let step = try stepView(onboarding)
      XCTAssertEqual(step.content.title, "Bring your stuff over.")
      XCTAssertEqual(onboarding.announcements.last, "Bring your stuff over.", "VoiceOver hears where the user is")
      XCTAssertEqual(onboarding.announcements.filter { $0 == "Bring your stuff over." }.count, 1, "once")
      XCTAssertTrue(window.window?.firstResponder === onboarding.view)
      XCTAssertNotEqual(onboarding.view.accessibilityLabel(), "Bring your stuff over.", "the focus does not read it again")
      XCTAssertEqual(step.primaryButton?.accessibilityIdentifier(), AXID.Onboarding.importData)
      XCTAssertEqual(step.primaryButton?.isEnabled, true)

      if importsAgain {
        var imported = ProfileImportSummary()
        imported.outcomes = [.history: .done(ImportItemCounts(written: 48_210))]
        try runImport(imported)
        XCTAssertEqual(onboarding.flow.importPhase, .imported(skipped: 0))
        XCTAssertEqual(try stepView(onboarding).content.title, "Your setup is here.")
        onboarding.performPrimary()                                         // Continue
        try changeTheSpace(onboarding)
        XCTAssertEqual(stub.spaceOrder.map { stub.space($0)?.title }, ["Space 1", "Work"],
                       "history only: the link's Space is not an imported one (#1140)")
        XCTAssertEqual(stub.spaceOrder.first, linkSpace)
      } else {
        let fresh = try XCTUnwrap(step.secondaryButton)
        XCTAssertEqual(fresh.accessibilityIdentifier(), AXID.Onboarding.startFresh)
        fresh.performClick(nil)
        XCTAssertEqual(onboarding.flow.step, .theme, "the first run goes on without an import")
      }
      window.close()
    }
  }

  // MARK: - No Arc: Make it yours first, a fresh Space

  /// The Space preview's drop survives the window's appearance (#767): AppKit resets a backing layer's shadow when the
  /// appearance changes, and the preview puts it back on its next display, in both appearances.
  func testTheSpacePreviewKeepsItsDropOnTheThemeStep() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    window.showWindow(nil)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let onboarding = present(window, services)
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .theme)
    let preview = try XCTUnwrap(stepView(onboarding).preview)
    let nsWindow = try XCTUnwrap(window.window)
    for name in [nil, NSAppearance.Name.darkAqua, .aqua] {
      if let name { nsWindow.appearance = NSAppearance(named: name) }
      nsWindow.displayIfNeeded()
      XCTAssertEqual(preview.layer?.shadowOpacity, 1, "the drop is drawn (\(name?.rawValue ?? "initial"))")
      XCTAssertEqual(preview.layer?.shadowOffset.height ?? 0, BrandTokens.spacePreviewShadow.offsetY
                       * preview.bounds.width / 340, accuracy: 0.001, "and falls down")
    }
    window.close()
  }

  func testNoArcBranchCreatesTheChosenSpace() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let onboarding = present(window, services)
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .theme)
    XCTAssertEqual(onboarding.view.progressLabel.text, "1 of 4")
    XCTAssertEqual(onboarding.theme?.selectedTitle, "Dune")
    XCTAssertEqual(onboarding.theme?.placeholder, "Space 1")
    let step = try stepView(onboarding)
    step.swatches?.onSelect?(3)                                           // Sage
    step.segment?.onChange?(.dark)
    step.nameField?.field.stringValue = "Work"
    step.nameField?.onChange?("Work")
    onboarding.performPrimary()                                           // Continue
    let space = try XCTUnwrap(stub.spaceOrder.first)
    XCTAssertEqual(stub.space(space)?.title, "Work")
    XCTAssertEqual(stub.space(space)?.theme, SpaceThemeCatalog.families[3].dark)
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    onboarding.performBack()                                              // back to Make it yours, then on again
    onboarding.performPrimary()
    XCTAssertEqual(stub.spaceOrder.count, 1, "a second visit edits the same Space")
    window.close()
  }

  func testAlreadyDefaultLeavesTheStepOutAndMakeDefaultAsksTheSystem() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    services.isDefault = true
    let onboarding = present(window, services)
    onboarding.performPrimary()
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .tour(tip: 1))
    window.close()

    let other = makeWindow()
    let asking = FakeOnboardingServices(sidebar: other.sidebar as! StubSidebar, arcFound: false)
    let second = present(other, asking)
    second.performPrimary()
    second.performPrimary()
    XCTAssertEqual(second.flow.step, .defaultBrowser)
    second.performPrimary()                                               // Make default
    XCTAssertTrue(spin { second.flow.step == .tour(tip: 1) })
    XCTAssertEqual(asking.makeDefaultCalls, 1)
    other.close()
  }

  /// Opens a flow with no Arc, walks to the default-browser step and presses Make default; the system prompt stays up
  /// until `services.answerDefaultPrompt()`.
  private func promptingDefault() -> (ShellWindowController, FakeOnboardingServices, OnboardingController) {
    let window = makeWindow()
    let services = FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false)
    services.holdsDefaultPrompt = true
    let onboarding = present(window, services)
    onboarding.performPrimary()
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    onboarding.performEscape()                                            // Not now, then Back: Right has somewhere to go
    XCTAssertEqual(onboarding.flow.step, .tour(tip: 1))
    onboarding.performBack()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    XCTAssertTrue(onboarding.flow.canGoForward)
    onboarding.performPrimary()                                           // Make default: the prompt is up
    XCTAssertTrue(spin { services.makeDefaultCalls == 1 })
    XCTAssertEqual(onboarding.lock, .promptingDefault)
    return (window, services, onboarding)
  }

  /// #879, the issue's sequence: Left while the system prompt is up used to move to Make it yours, and the answer then
  /// found no default-browser step to leave, so the flow stayed stuck there. Now Left waits and the answer moves on.
  func testLeftDuringTheDefaultBrowserPromptWaitsAndTheAnswerMovesOn() throws {
    let (_, services, onboarding) = promptingDefault()
    onboarding.view.onKey?(.left)
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser, "Left waits for the prompt")
    XCTAssertEqual(onboarding.lock, .promptingDefault)
    services.answerDefaultPrompt()
    XCTAssertTrue(spin { onboarding.flow.step == .tour(tip: 1) }, "the answer moves on from the step that asked")
    XCTAssertEqual(onboarding.lock, .idle)
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .tour(tip: 2), "the flow is not stuck")
    #if DEBUG
    XCTAssertEqual(onboarding.lockTransitions.map(\.to), [.promptingDefault, .idle], "Left took no transition")
    #endif
  }

  /// #879: every entry point (Back, the arrows, Escape, Return, Skip setup) waits while the prompt is up.
  func testEveryEntryPointWaitsForTheDefaultBrowserPrompt() throws {
    let (_, services, onboarding) = promptingDefault()
    var asked = 0
    onboarding.confirmSkip = { answer in
      asked += 1
      answer(false)
    }
    onboarding.performBack()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser, "Back waits for the prompt")
    onboarding.view.onBack?()
    onboarding.performRight()
    onboarding.performEscape()
    onboarding.performPrimary()
    onboarding.view.onSkipSetup?()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser, "the arrows, Escape and Return wait for the prompt")
    XCTAssertEqual(asked, 0, "Skip setup waits for the prompt")
    XCTAssertEqual(services.makeDefaultCalls, 1, "one prompt")
    #if DEBUG
    XCTAssertEqual(onboarding.lockTransitions.map(\.to), [.promptingDefault], "no entry point changed the lock")
    #endif
    XCTAssertFalse(onboarding.view.backButton.isEnabled, "Back is out of reach during the prompt")
    XCTAssertFalse(onboarding.view.skipButton.isEnabled, "Skip setup is out of reach during the prompt")
    services.answerDefaultPrompt()
    XCTAssertTrue(spin { onboarding.flow.step == .tour(tip: 1) })
    XCTAssertTrue(onboarding.view.backButton.isEnabled, "Back returns with the next step")
    XCTAssertTrue(onboarding.view.skipButton.isEnabled, "Skip setup returns with the next step")
    onboarding.performBack()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser, "navigation works again after the answer")
  }

  // MARK: - Skip setup

  /// The question is Arkt's own dialog (#1198): Cancel, then Skip setup, which Return presses. Cancel gives the
  /// focus back.
  func testSkipSetupAsksInTheSharedDialog() throws {
    let window = makeWindow()
    window.showWindow(nil)
    let nsWindow = try XCTUnwrap(window.window)
    let onboarding = presentTourAfterABack(window)
    let step = onboarding.flow.step
    let button = try XCTUnwrap(stepView(onboarding).primaryButton)
    XCTAssertTrue(nsWindow.makeFirstResponder(button))
    onboarding.view.onSkipSetup?()
    let dialog = try XCTUnwrap(onboarding.skipSheet)
    XCTAssertTrue(nsWindow.attachedSheet === dialog.window)
    XCTAssertEqual(dialog.content.title, "Skip setup?")
    XCTAssertEqual(dialog.view.primaryButton.title, "Skip setup")
    XCTAssertEqual(dialog.view.primaryButton.keyEquivalent, "\r")
    let cancel = try XCTUnwrap(dialog.view.cancelButton)
    XCTAssertLessThan(cancel.frame.maxX, dialog.view.primaryButton.frame.minX)
    cancel.performClick(nil)
    XCTAssertNil(onboarding.skipSheet)
    XCTAssertNil(nsWindow.attachedSheet)
    XCTAssertEqual(onboarding.flow.step, step)
    XCTAssertTrue(nsWindow.firstResponder === button)

    onboarding.view.onSkipSetup?()
    try XCTUnwrap(onboarding.skipSheet).view.primaryButton.performClick(nil)
    handOff(window)
    XCTAssertTrue(onboarding.isFinished, "Skip setup ends the first run")
    window.close()
  }

  func testSkipSetupCancelKeepsTheStepAndConfirmMakesSpace1InDune() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let onboarding = present(window, services)
    var answers = [false, true]
    onboarding.confirmSkip = { answer in answer(answers.removeFirst()) }
    onboarding.performEscape()                                            // Escape on Welcome asks
    XCTAssertEqual(onboarding.flow.step, .welcome)
    XCTAssertTrue(window.isShowingOnboarding)
    onboarding.performPrimary()
    try stepView(onboarding).swatches?.onSelect?(4)                       // Blossom previewed
    onboarding.view.onSkipSetup?()                                        // confirmed
    handOff(window)
    let space = try XCTUnwrap(stub.spaceOrder.first)
    XCTAssertEqual(stub.spaceOrder.count, 1)
    XCTAssertEqual(stub.space(space)?.title, "Space 1")
    XCTAssertEqual(stub.space(space)?.theme, SpaceThemeCatalog.defaultFamily.theme(onboarding.view.appearanceModel.flavor),
                   "a confirmed Skip setup drops the preview")
    XCTAssertEqual(services.completed, 1)
    window.commandBar.hide()
    window.close()
  }

  /// The window has no engine window while the first run covers it: it is made on the first tab. The first run ends
  /// without one (#1050), so the first page the user opens makes it, exactly once, after Skip setup and after Finish
  /// (#469).
  func testAfterSkipSetupTheFirstPageOpensTheFirstEngineWindowOnce() throws {
    let stub = StubSidebar()
    let engine = InMemoryEngine()
    let window = ShellWindowController(engine: engine, sidebar: stub)
    window.window?.setFrame(NSRect(x: 0, y: 0, width: 1120, height: 720), display: false)
    window.rootView.layoutSubtreeIfNeeded()
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let onboarding = present(window, services)
    XCTAssertTrue(engine.windowIDs.isEmpty, "the first run is shown before any engine window exists")
    onboarding.confirmSkip = { answer in answer(true) }
    onboarding.view.onSkipSetup?()
    handOff(window)
    XCTAssertTrue(engine.windowIDs.isEmpty, "the first page is the app's own")
    window.commandBar.onOpen?(try XCTUnwrap(URL(string: "https://example.com/")), .newTab)
    XCTAssertEqual(engine.windowIDs.count, 1, "the first page the user opens makes the first engine window")
    XCTAssertEqual(engine.tabIDs.count, 1)
    window.commandBar.hide()
    window.close()
  }

  func testAfterFinishTheFirstPageOpensTheFirstEngineWindowOnce() throws {
    let stub = StubSidebar()
    let engine = InMemoryEngine()
    let window = ShellWindowController(engine: engine, sidebar: stub)
    window.window?.setFrame(NSRect(x: 0, y: 0, width: 1120, height: 720), display: false)
    window.rootView.layoutSubtreeIfNeeded()
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let onboarding = present(window, services)
    XCTAssertTrue(engine.windowIDs.isEmpty, "the first run is shown before any engine window exists")
    var presses = 0
    while !onboarding.isFinished, presses < 12 {
      pressPrimaryAndWait(onboarding)
      presses += 1
    }
    XCTAssertTrue(onboarding.isFinished, "the primary button walks the flow to its end")
    handOff(window)
    XCTAssertTrue(engine.windowIDs.isEmpty, "the first page is the app's own")
    window.commandBar.onOpen?(try XCTUnwrap(URL(string: "https://example.com/")), .newTab)
    XCTAssertEqual(engine.windowIDs.count, 1, "the first page the user opens makes the first engine window")
    XCTAssertEqual(engine.tabIDs.count, 1)
    window.commandBar.hide()
    window.close()
  }

  func testSkipSetupDuringAnImportWaitsAndAddsNoSpace() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    let onboarding = present(window, services)
    onboarding.confirmSkip = { answer in answer(true) }
    onboarding.performPrimary()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    onboarding.performPrimary()
    XCTAssertTrue(spin { services.importStarted })
    onboarding.view.onSkipSetup?()
    XCTAssertEqual(onboarding.lock, .importing(skipWhenDone: true))
    XCTAssertFalse(onboarding.view.skipButton.isEnabled, "Skip setup has nothing left to do")
    XCTAssertTrue(handoff.delays.isEmpty, "the import finishes first")
    XCTAssertFalse(onboarding.isFinished)
    XCTAssertTrue(window.isShowingOnboarding)
    XCTAssertTrue(stub.spaceOrder.isEmpty)
    services.finishImport()
    XCTAssertTrue(spin { onboarding.isFinished }, "the finished import ends the first run")
    handOff(window)
    XCTAssertEqual(stub.spaceOrder.count, 1, "only the imported Space")
    XCTAssertEqual(window.currentSpace, stub.spaceOrder.first)
    window.commandBar.hide()
    window.close()
  }

  /// Skip setup asked while the import hero runs, the hero reaching its result while the question is up, then Yes
  /// (#896): the run finishes with no Continue, and the result is applied the way Continue applies it.
  func testSkipSetupConfirmedAfterTheHeroReachedItsResultFinishesWithoutContinue() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let personal = try stub.addSpace(title: "Personal")                  // what the import brought over
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    let importer = ScriptedProfileImporter()
    services.makeImportSource = {
      BrowserDataImportModel(coordinator: importer, root: URL(fileURLWithPath: "/nonexistent"), spaces: nil,
                             locale: Locale(identifier: "en_US"))
    }
    let onboarding = present(window, services)
    onboarding.confirmSkip = { [unowned self] answer in heldSkipAnswer = answer }
    onboarding.performPrimary()                                           // Get started
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    onboarding.performPrimary()                                           // Import now
    let hero = try XCTUnwrap(onboarding.view.importHero)
    XCTAssertTrue(spin { importer.consent != nil })
    let counts = ProfileDataCounts(historyURLs: 100, historyVisits: 48_210, bookmarks: 0, cookies: 3_904, logins: 312, extensions: 14)
    let consent = Task { @MainActor in await importer.consent?(counts) ?? nil }
    XCTAssertTrue(spin { hero.source.state.phase == .consent })
    hero.primaryButton.performClick(nil)                                  // Import
    XCTAssertTrue(spin { hero.source.state.phase == .progress })

    onboarding.view.onSkipSetup?()                                        // the question comes up
    XCTAssertNotNil(heldSkipAnswer)
    XCTAssertEqual(onboarding.lock, .askingSkip(duringImport: true))
    var summary = ProfileImportSummary()
    summary.outcomes = [.history: .done(ImportItemCounts(written: 48_210))]
    importer.finish(summary)
    XCTAssertTrue(spin { hero.source.state.phase == .result }, "the hero reaches its result under the question")
    XCTAssertEqual(hero.primaryButton.title, "Continue")
    XCTAssertEqual(onboarding.lock, .askingSkip(duringImport: true), "the result does not end the import")
    XCTAssertEqual(onboarding.flow.importPhase, .importing)
    XCTAssertFalse(onboarding.isFinished)

    let answer = try XCTUnwrap(heldSkipAnswer)
    heldSkipAnswer = nil
    answer(true)                                                          // Yes
    XCTAssertTrue(onboarding.isFinished, "Yes finishes the run with no Continue")
    XCTAssertEqual(hero.source.state.phase, .dismissed, "the result closed as Continue closes it")
    XCTAssertNil(onboarding.view.importHero)
    XCTAssertEqual(onboarding.flow.importPhase, .imported(skipped: 0, isPartial: true),
                   "the result is applied as Continue applies it; the types that did not run are missing")
    XCTAssertEqual(services.saved.last?.imported, true)
    XCTAssertEqual(services.completed, 1)
    #if DEBUG
    XCTAssertEqual(onboarding.lockTransitions.suffix(3).map(\.event),
                   [.skipAnswered(confirmed: true), .importEnded, .finish])
    #endif
    XCTAssertEqual(onboarding.lock, .finished)
    handoff.runAll()                                                      // the hero's fade and the finish
    XCTAssertFalse(window.isShowingOnboarding, "the browser shows")
    XCTAssertEqual(stub.spaceOrder, [personal], "no Space 1: the imported Space is the landing")
    XCTAssertEqual(window.currentSpace, personal)
    _ = consent
    window.commandBar.hide()
    window.close()
  }

  func testSkipSetupAfterAFailedImportMakesSpace1() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    services.importFails = true
    let onboarding = present(window, services)
    onboarding.confirmSkip = { answer in answer(true) }
    onboarding.performPrimary()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    onboarding.performPrimary()
    XCTAssertTrue(spin { services.importStarted })
    services.finishImport()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .failed })
    let step = try stepView(onboarding)
    XCTAssertEqual(step.primaryButton?.accessibilityIdentifier(), AXID.Onboarding.tryAgain)
    XCTAssertEqual(step.secondaryButton?.accessibilityIdentifier(), AXID.Onboarding.startFresh)
    onboarding.view.onSkipSetup?()
    handOff(window)
    XCTAssertEqual(stub.spaceOrder.map { stub.space($0)?.title }, ["Space 1"])
    window.commandBar.hide()
    window.close()
  }

  // MARK: - Keyboard

  func testEscapeInTheNameFieldRestoresTheValueItHadOnFocus() throws {
    let window = makeWindow()
    window.showWindow(nil)
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false))
    onboarding.performPrimary()
    let field = try XCTUnwrap(stepView(onboarding).nameField)
    XCTAssertTrue(window.window?.makeFirstResponder(field.field) == true)
    let editor = try XCTUnwrap(field.field.currentEditor() as? NSTextView)
    editor.insertText("Home", replacementRange: NSRange(location: 0, length: 0))
    XCTAssertEqual(onboarding.theme?.name, "Home")
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    XCTAssertEqual(field.field.stringValue, "")
    XCTAssertEqual(onboarding.theme?.name, "")
    XCTAssertEqual(onboarding.flow.step, .theme, "the first Escape only ends editing")
    XCTAssertTrue(window.window?.firstResponder === onboarding.view)
    onboarding.performEscape()                                            // the second Escape skips
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    window.close()
  }

  func testArrowsGoBackAndOnlyReturnAfterABack() throws {
    let window = makeWindow()
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false))
    onboarding.performPrimary()
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    onboarding.performRight()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser, "Right never commits a choice")
    onboarding.view.onKey?(.left)
    XCTAssertEqual(onboarding.flow.step, .theme)
    onboarding.performRight()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    window.close()
  }

  private enum TourKey: UInt16, CaseIterable { case left = 123, right = 124, escape = 53 }

  /// Sends `key` to whatever has the keyboard focus in `window`, as AppKit does.
  private func press(_ key: TourKey, in window: NSWindow) throws {
    let characters = switch key {
    case .left: String(try XCTUnwrap(UnicodeScalar(NSLeftArrowFunctionKey)))
    case .right: String(try XCTUnwrap(UnicodeScalar(NSRightArrowFunctionKey)))
    case .escape: "\u{1b}"
    }
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key.rawValue))
    window.firstResponder?.keyDown(with: event)
  }

  /// The tour at its first tip after a Back from the second, so Right has somewhere to go.
  private func presentTourAfterABack(_ window: ShellWindowController) -> OnboardingController {
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false),
                             resume: .init(step: "tour-1", imported: false, importSkipped: 0))
    onboarding.performPrimary()
    onboarding.performBack()
    XCTAssertEqual(onboarding.flow.step, .tour(tip: 1))
    return onboarding
  }

  private func switchAppearance(_ onboarding: OnboardingController) {
    let flavor: ThemeFlavor = onboarding.view.appearanceModel.flavor == .dark ? .light : .dark
    onboarding.appearanceChanged(OnboardingAppearance(flavor: flavor))
  }

  /// A light/dark change replaces the step's buttons (#1056): with Next focused, the keys still reach the tour.
  func testTheKeysReachTheTourAfterAnAppearanceChangeWithNextFocused() throws {
    for key in TourKey.allCases {
      let window = makeWindow()
      window.showWindow(nil)
      let nsWindow = try XCTUnwrap(window.window)
      let onboarding = presentTourAfterABack(window)
      if key == .left { onboarding.performRight() }
      let before = onboarding.flow.step
      let next = try XCTUnwrap(stepView(onboarding).primaryButton)
      XCTAssertTrue(nsWindow.makeFirstResponder(next))
      switchAppearance(onboarding)
      XCTAssertFalse(try stepView(onboarding).primaryButton === next, "the button was replaced")
      XCTAssertTrue(nsWindow.firstResponder === (try stepView(onboarding).primaryButton),
                    "\(key): the focus is on \(String(describing: nsWindow.firstResponder))")
      try press(key, in: nsWindow)
      XCTAssertNotEqual(onboarding.flow.step, before, "\(key) reaches the tour")
      window.close()
    }
  }

  /// Focus outside the step's own controls is not touched by a redraw (#1056).
  func testFocusOnTheFooterStaysThereWhenTheStepIsDrawnAgain() throws {
    let window = makeWindow()
    window.showWindow(nil)
    let nsWindow = try XCTUnwrap(window.window)
    let onboarding = presentTourAfterABack(window)
    XCTAssertTrue(nsWindow.makeFirstResponder(onboarding.view.skipButton))
    switchAppearance(onboarding)
    XCTAssertTrue(nsWindow.firstResponder === onboarding.view.skipButton)
    window.close()
  }

  /// A redraw is not a new step: VoiceOver is told nothing (#1056).
  func testARedrawAnnouncesNothing() throws {
    let window = makeWindow()
    window.showWindow(nil)
    let onboarding = presentTourAfterABack(window)
    XCTAssertEqual(window.window?.makeFirstResponder(try stepView(onboarding).primaryButton), true)
    let before = onboarding.announcements
    switchAppearance(onboarding)
    XCTAssertEqual(onboarding.announcements, before)
    window.close()
  }

  /// A control that cannot take the focus after the redraw leaves it to the tour as a whole (#1056): Make default is
  /// disabled while macOS asks.
  func testAFocusedControlThatIsDisabledByTheRedrawLeavesTheFocusToTheTour() throws {
    let window = makeWindow()
    window.showWindow(nil)
    let services = FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false)
    services.holdsDefaultPrompt = true
    let onboarding = present(window, services, resume: .init(step: "default", imported: false, importSkipped: 0))
    XCTAssertEqual(window.window?.makeFirstResponder(try stepView(onboarding).primaryButton), true)
    onboarding.performPrimary()
    XCTAssertEqual(try stepView(onboarding).primaryButton?.isEnabled, false)
    XCTAssertTrue(window.window?.firstResponder === onboarding.view)
    XCTAssertTrue(spin { services.makeDefaultCalls == 1 })
    services.answerDefaultPrompt()
    XCTAssertTrue(spin { onboarding.flow.step == .tour(tip: 1) })
    window.close()
  }

  /// The theme step with the name field focused, holding "Home".
  private func editingName(_ window: ShellWindowController) throws -> (OnboardingController, NSTextView) {
    window.showWindow(nil)
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false))
    onboarding.performPrimary()
    let field = try XCTUnwrap(stepView(onboarding).nameField)
    XCTAssertEqual(window.window?.makeFirstResponder(field.field), true)
    let editor = try XCTUnwrap(field.field.currentEditor() as? NSTextView)
    editor.insertText("Home", replacementRange: NSRange(location: 0, length: 0))
    return (onboarding, editor)
  }

  /// A light/dark change while a name is typed (#1056): the text, the cursor or selection and the editing go on, and
  /// Escape still ends only the edit, back to the value from before it.
  func testTypingANameGoesOnAfterAnAppearanceChange() throws {
    for selection in [NSRange(location: 2, length: 0), NSRange(location: 1, length: 2)] {
      let window = makeWindow()
      let (onboarding, editor) = try editingName(window)
      let old = try XCTUnwrap(stepView(onboarding).nameField)
      editor.selectedRange = selection
      switchAppearance(onboarding)
      let field = try XCTUnwrap(stepView(onboarding).nameField)
      XCTAssertFalse(field === old, "the field was replaced")
      let current = try XCTUnwrap(field.field.currentEditor() as? NSTextView, "the name is still being edited")
      XCTAssertTrue(window.window?.firstResponder === current)
      XCTAssertEqual(field.field.stringValue, "Home")
      XCTAssertEqual(current.selectedRange, selection)
      current.insertText("x", replacementRange: current.selectedRange)
      XCTAssertEqual(onboarding.theme?.name, selection.length == 0 ? "Hoxme" : "Hxe")
      current.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
      XCTAssertEqual(field.field.stringValue, "", "Escape restores the value from before the edit")
      XCTAssertEqual(onboarding.theme?.name, "")
      XCTAssertEqual(onboarding.flow.step, .theme, "Escape ends only the edit")
      window.close()
    }
  }

  /// Text that is still being composed (an input method, a dead key) is not cut off (#1056): the redraw waits for it.
  func testTheRedrawWaitsForAComposedName() throws {
    let window = makeWindow()
    let (onboarding, editor) = try editingName(window)
    let old = try XCTUnwrap(stepView(onboarding).nameField)
    let end = NSRange(location: 4, length: 0)
    editor.selectedRange = end
    editor.setMarkedText("\u{b4}", selectedRange: NSRange(location: 1, length: 0), replacementRange: end)
    XCTAssertTrue(editor.hasMarkedText())
    switchAppearance(onboarding)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    XCTAssertTrue(try stepView(onboarding).nameField === old, "the field stays while composing")
    XCTAssertTrue(editor.hasMarkedText(), "the input goes on")

    editor.insertText("\u{e9}", replacementRange: editor.markedRange())
    XCTAssertTrue(spin { onboarding.view.stepView?.nameField !== old }, "then the step is drawn again")
    let field = try XCTUnwrap(stepView(onboarding).nameField)
    XCTAssertEqual(field.appearanceModel.flavor, onboarding.view.appearanceModel.flavor)
    XCTAssertEqual(field.field.stringValue, "Home\u{e9}")
    XCTAssertEqual(field.field.currentEditor()?.selectedRange, NSRange(location: 5, length: 0))
    window.close()
  }

  /// The name "Home" with an accent being composed after it, and the light/dark change that waits for it.
  private func composingName(_ window: ShellWindowController) throws -> (OnboardingController, NSTextView, SpaceNameField) {
    let (onboarding, editor) = try editingName(window)
    let old = try XCTUnwrap(stepView(onboarding).nameField)
    let end = NSRange(location: 4, length: 0)
    editor.selectedRange = end
    editor.setMarkedText("\u{b4}", selectedRange: NSRange(location: 1, length: 0), replacementRange: end)
    switchAppearance(onboarding)
    XCTAssertTrue(try stepView(onboarding).nameField === old)
    return (onboarding, editor, old)
  }

  /// The other ways a composition ends (#1056): accepted as it stands, and cancelled.
  func testTheWaitingRedrawComesWhenTheCompositionIsAcceptedOrCancelled() throws {
    for accepts in [true, false] {
      let window = makeWindow()
      let (onboarding, editor, old) = try composingName(window)
      if accepts {
        editor.unmarkText()
      } else {
        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: editor.markedRange())
      }
      XCTAssertTrue(spin { onboarding.view.stepView?.nameField !== old }, "accepts \(accepts)")
      let field = try XCTUnwrap(stepView(onboarding).nameField)
      XCTAssertEqual(field.field.stringValue, accepts ? "Home\u{b4}" : "Home")
      XCTAssertEqual(onboarding.theme?.name, field.field.stringValue)
      XCTAssertNotNil(field.field.currentEditor(), "accepts \(accepts): the editing goes on")
      window.close()
    }
  }

  /// M7: the line under the name widens by 60 while the name is edited; under Reduce Motion it is wide at once.
  func testTheNamesLineWidensWhileTheNameIsEdited() throws {
    for reduceMotion in [false, true] {
      let window = makeWindow()
      window.showWindow(nil)
      let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false))
      onboarding.appearanceChanged(OnboardingAppearance(flavor: .light, reduceMotion: reduceMotion))
      onboarding.performPrimary()
      let name = try XCTUnwrap(stepView(onboarding).nameField)
      window.window?.contentView?.layoutSubtreeIfNeeded()
      let rest = name.underlineFrame
      XCTAssertEqual(name.underlineMotion, 0)
      XCTAssertEqual(window.window?.makeFirstResponder(name.field), true)
      XCTAssertEqual(name.underlineFrame.width, rest.width + 60)
      XCTAssertEqual(name.underlineFrame.midX, rest.midX)
      XCTAssertEqual(name.underlineMotion, reduceMotion ? 0 : 0.3)
      name.layout()
      XCTAssertEqual(name.underlineMotion, reduceMotion ? 0 : 0.3, "a layout leaves the motion alone")
      XCTAssertEqual(window.window?.makeFirstResponder(nil), true)
      XCTAssertEqual(name.underlineFrame, rest)
      window.close()
    }
  }

  /// Make it yours stands on the chosen Space's own gradient (#1198), so its text takes the tone of that color, not of
  /// the window. The next step has the window's look again.
  func testMakeItYoursTakesTheToneOfTheChosenSpaceColor() throws {
    let window = makeWindow()
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false))
    onboarding.appearanceChanged(OnboardingAppearance(flavor: .light, reduceMotion: true))
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .theme)
    XCTAssertNotNil(onboarding.view.appearanceModel.spaceColor)
    XCTAssertEqual(onboarding.view.wash.opacity, 1)
    for flavor in [ThemeFlavor.dark, .light, .dark] {
      try XCTUnwrap(stepView(onboarding).segment).onChange?(flavor)
      let step = try stepView(onboarding)
      XCTAssertEqual(onboarding.theme?.appearance, flavor)
      XCTAssertEqual(step.appearanceModel.flavor, flavor)
      XCTAssertEqual(step.primaryButton?.displayedFill, ShellTokens.mainButton.resolve(flavor))
      XCTAssertEqual(onboarding.view.skipButton.flavor, flavor)
      XCTAssertEqual(step.segment?.appearanceModel, onboarding.view.appearanceModel)
    }
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.view.appearanceModel, OnboardingAppearance(flavor: .light, reduceMotion: true))
    XCTAssertEqual(onboarding.view.wash.opacity, 0)
    window.close()
  }

  /// Focus the user moved while composing is not taken back by the waiting redraw (#1056).
  func testTheWaitingRedrawKeepsTheFocusTheUserMoved() throws {
    let window = makeWindow()
    let (onboarding, _, old) = try composingName(window)
    XCTAssertEqual(window.window?.makeFirstResponder(try stepView(onboarding).primaryButton), true)
    XCTAssertTrue(spin { onboarding.view.stepView?.nameField !== old })
    XCTAssertTrue(window.window?.firstResponder === (try stepView(onboarding).primaryButton))
    window.close()
  }

  /// Leaving the step ends the wait: the next step is drawn once (#1056).
  func testLeavingTheStepEndsTheWaitForTheRedraw() throws {
    let window = makeWindow()
    let (onboarding, _, _) = try composingName(window)
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    let shown = try stepView(onboarding)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    XCTAssertTrue(try stepView(onboarding) === shown, "no second redraw")
    window.close()
  }

  /// Two changes during one composition give one redraw, in the last colors (#1056).
  func testSeveralChangesWhileComposingGiveOneRedraw() throws {
    let window = makeWindow()
    let (onboarding, editor, old) = try composingName(window)
    switchAppearance(onboarding)
    let last = onboarding.view.appearanceModel.flavor
    editor.insertText("\u{e9}", replacementRange: editor.markedRange())
    XCTAssertTrue(spin { onboarding.view.stepView?.nameField !== old })
    let shown = try stepView(onboarding)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    XCTAssertTrue(try stepView(onboarding) === shown, "one redraw")
    XCTAssertEqual(shown.nameField?.appearanceModel.flavor, last)
    window.close()
  }

  /// Undo right after a redraw does nothing (#1056): the new field starts without the old one's history, and keeps the
  /// typed name.
  func testUndoRightAfterARedrawDoesNothing() throws {
    let window = makeWindow()
    let (onboarding, editor) = try editingName(window)
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))              // closes the undo group of the typing
    XCTAssertEqual(editor.undoManager?.canUndo, true, "before the redraw there is something to undo")
    switchAppearance(onboarding)
    let field = try XCTUnwrap(stepView(onboarding).nameField)
    let undo = try XCTUnwrap(field.field.currentEditor()?.undoManager)
    XCTAssertFalse(undo.canUndo)
    undo.undo()
    XCTAssertEqual(field.field.stringValue, "Home")
    XCTAssertEqual(onboarding.theme?.name, "Home")
    window.close()
  }

  /// Undo and redo in the name field (#1066): the tour's name follows what the field shows, also when the step is drawn
  /// again after them, and the Space gets that name, saved once.
  func testTheSpaceGetsTheNameTheFieldShowsAfterUndoAndRedo() throws {
    for (commands, name) in [(["undo:"], "Home"), (["undo:", "redo:"], "Homex")] {
      for redraws in [false, true] {
        let what = "\(commands), redraw \(redraws)"
        let stub = StubSidebar()
        let window = makeWindow(stub)
        let (onboarding, editor) = try editingName(window)
        let nsWindow = try XCTUnwrap(window.window)
        func endUndoGroup() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        editor.breakUndoCoalescing()
        endUndoGroup()
        editor.insertText("x", replacementRange: NSRange(location: 4, length: 0))
        endUndoGroup()
        XCTAssertEqual(onboarding.theme?.name, "Homex")
        for command in commands {
          // Up the responder chain, as the Edit menu sends it.
          XCTAssertEqual(nsWindow.firstResponder?.tryToPerform(NSSelectorFromString(command), with: nil), true, what)
          endUndoGroup()
        }
        XCTAssertEqual(try stepView(onboarding).nameField?.field.stringValue, name, what)
        XCTAssertEqual(onboarding.theme?.name, name, what)
        if redraws {
          switchAppearance(onboarding)
          XCTAssertEqual(try stepView(onboarding).nameField?.field.stringValue, name, what)
          XCTAssertEqual(onboarding.theme?.name, name, what)
        }

        var added = 0
        var titles: Set<String> = []
        let observation = stub.observe { change in
          if case .spaceAdded = change { added += 1 }
          titles.formUnion(stub.spaceOrder.compactMap { stub.space($0)?.title })
        }
        onboarding.performPrimary()
        XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
        XCTAssertEqual(added, 1, what)
        XCTAssertEqual(titles, [name], "\(what): the Space never has another name")
        withExtendedLifetime(observation) {}
        window.close()
      }
    }
  }

  /// Skip setup asked with Next focused, a light/dark change while it asks, then No (#1056).
  func testCancellingSkipSetupAfterARedrawKeepsTheFocusOnTheSameControl() throws {
    let window = makeWindow()
    window.showWindow(nil)
    let onboarding = presentTourAfterABack(window)
    var answer: (@MainActor (Bool) -> Void)?
    onboarding.confirmSkip = { answer = $0 }
    XCTAssertEqual(window.window?.makeFirstResponder(try stepView(onboarding).primaryButton), true)
    onboarding.view.onSkipSetup?()
    switchAppearance(onboarding)
    try XCTUnwrap(answer)(false)
    XCTAssertTrue(window.window?.firstResponder === (try stepView(onboarding).primaryButton))
    XCTAssertEqual(onboarding.lock, .idle)
    window.close()
  }

  func testArrowKeysInsideTheSwatchesBelongToTheSwatches() throws {
    let window = makeWindow()
    window.showWindow(nil)
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false))
    onboarding.performPrimary()
    let swatches = try XCTUnwrap(stepView(onboarding).swatches)
    XCTAssertTrue(window.window?.makeFirstResponder(swatches) == true)
    let right = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.window?.windowNumber ?? 0,
      context: nil, characters: String(UnicodeScalar(NSRightArrowFunctionKey)!),
      charactersIgnoringModifiers: String(UnicodeScalar(NSRightArrowFunctionKey)!), isARepeat: false, keyCode: 124))
    swatches.keyDown(with: right)
    XCTAssertEqual(onboarding.theme?.selectedTitle, "Mist")
    XCTAssertEqual(onboarding.flow.step, .theme)
    window.close()
  }

  // MARK: - Resume and re-entry

  func testResumeStartsAtTheSavedStepAndSavesAsTheUserMovesOn() throws {
    let window = makeWindow()
    let services = FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false)
    let onboarding = present(window, services,
                             resume: OnboardingFlow.Snapshot(step: "default", imported: false, importSkipped: 0))
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    onboarding.performEscape()
    XCTAssertEqual(services.saved.last?.step, "tour-1")
    window.close()
  }

  /// #1098: with a Space that a link made, only the saved step brings the first run back at the next launch.
  func testWelcomeIsSavedAsSoonAsItShows() {
    let window = makeWindow()
    let services = FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false)
    let onboarding = present(window, services)

    XCTAssertEqual(onboarding.flow.step, .welcome)
    XCTAssertEqual(services.saved.map(\.step), ["welcome"])
    window.close()
  }

  /// #1098: the Space is the link's, not one Make it yours made.
  func testARunLeftAtWelcomeStartsOverAndLeavesTheLinksSpaceAlone() throws {
    let stub = StubSidebar()
    let linkSpace = stub.addSpace(title: "Space 1")
    let theme = stub.space(linkSpace)?.theme
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let onboarding = present(window, services,
                             resume: OnboardingFlow.Snapshot(step: "welcome", imported: false, importSkipped: 0))
    XCTAssertEqual(onboarding.flow.step, .welcome)

    onboarding.performPrimary()                                           // Welcome to Make it yours
    XCTAssertEqual(onboarding.flow.step, .theme)
    onboarding.performPrimary()                                           // Continue

    XCTAssertEqual(stub.spaceOrder.count, 2, "a Space of its own")
    XCTAssertEqual(stub.spaceOrder.first, linkSpace)
    XCTAssertEqual(stub.space(linkSpace)?.title, "Space 1")
    XCTAssertEqual(stub.space(linkSpace)?.theme, theme)
    window.close()
  }

  func testResumeAfterMakeItYoursEditsTheSpaceItMadeOnBack() throws {
    let stub = StubSidebar()
    let made = stub.addSpace(title: "Work", theme: SpaceThemeCatalog.families[3].dark)   // Sage, before the quit
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let onboarding = present(window, services,
                             resume: OnboardingFlow.Snapshot(step: "default", imported: false, importSkipped: 0))
    onboarding.performBack()
    XCTAssertEqual(onboarding.flow.step, .theme)
    XCTAssertEqual(onboarding.theme?.placeholder, "Work")
    XCTAssertEqual(onboarding.theme?.selectedTitle, "Sage")
    onboarding.performPrimary()                                           // Continue
    XCTAssertEqual(stub.spaceOrder, [made], "the resumed run edits the Space it made")
    XCTAssertEqual(stub.space(made)?.title, "Work")
    XCTAssertEqual(stub.space(made)?.theme, SpaceThemeCatalog.families[3].dark)
    window.close()
  }

  /// Make it yours, changed: another name and Sage, then Continue.
  private func changeTheSpace(_ onboarding: OnboardingController) throws {
    XCTAssertEqual(onboarding.flow.step, .theme)
    let step = try stepView(onboarding)
    step.nameField?.onChange?("Work")
    step.swatches?.onSelect?(try XCTUnwrap(onboarding.theme?.swatches.firstIndex { $0.title == "Sage" }))
    onboarding.performPrimary()                                           // Continue
  }

  /// #1103: quit at the Import step, with a Space that a link made.
  func testARunResumedAtImportLeavesTheLinksSpaceAlone() throws {
    let stub = StubSidebar()
    let linkSpace = stub.addSpace(title: "Space 1")
    let theme = stub.space(linkSpace)?.theme
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    let onboarding = present(window, services, resume: .init(step: "import", imported: false, importSkipped: 0))
    XCTAssertEqual(onboarding.flow.step, .importData)

    onboarding.performEscape()                                            // Start fresh
    XCTAssertEqual(onboarding.theme?.placeholder, "Space 1")
    try changeTheSpace(onboarding)

    XCTAssertEqual(stub.space(linkSpace)?.title, "Space 1")
    XCTAssertEqual(stub.space(linkSpace)?.theme, theme)
    XCTAssertEqual(stub.spaceOrder.count, 2, "a Space of its own")
    XCTAssertEqual(stub.spaceOrder.last.flatMap { stub.space($0)?.title }, "Work")
    XCTAssertEqual(services.saved.last?.space, stub.spaceOrder.last)
    window.close()
  }

  /// #1103: made the Space, went back and quit: the next launch edits that one, though a link's Space comes first.
  func testAResumedRunEditsTheSpaceItMadeAndNotTheLinksSpace() throws {
    let stub = StubSidebar()
    let linkSpace = stub.addSpace(title: "Space 1")
    let first = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let firstRun = present(first, services)
    firstRun.performPrimary()                                             // Get started
    firstRun.performPrimary()                                             // Continue makes the Space
    firstRun.performBack()
    XCTAssertEqual(services.saved.last?.step, "theme")
    let made = try XCTUnwrap(stub.spaceOrder.last)
    first.close()

    let window = makeWindow(stub)
    let onboarding = present(window, services, resume: services.saved.last)
    try changeTheSpace(onboarding)

    XCTAssertEqual(stub.spaceOrder, [linkSpace, made], "no second Space")
    XCTAssertEqual(stub.space(made)?.title, "Work")
    XCTAssertEqual(stub.space(linkSpace)?.title, "Space 1")
    window.close()
  }

  /// #1103: the same after a finished import, whose Spaces come after the link's.
  func testARunResumedAfterTheImportEditsTheImportedSpace() throws {
    let stub = StubSidebar()
    let linkSpace = stub.addSpace(title: "Space 1")
    let theme = stub.space(linkSpace)?.theme
    let first = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    let firstRun = present(first, services)
    firstRun.performPrimary()                                             // Get started
    XCTAssertTrue(spin { firstRun.flow.importPhase == .ready })
    firstRun.performPrimary()                                             // Import
    XCTAssertTrue(spin { services.importStarted })
    services.finishImport()
    XCTAssertTrue(spin { firstRun.flow.importPhase == .imported(skipped: 0) })
    let imported = try XCTUnwrap(stub.spaceOrder.last)
    XCTAssertEqual(services.saved.last?.space, imported, "saved as the import ends")
    firstRun.performPrimary()                                             // Continue
    first.close()

    let window = makeWindow(stub)
    let onboarding = present(window, services, resume: services.saved.last)
    XCTAssertEqual(onboarding.theme?.placeholder, "Personal")
    try changeTheSpace(onboarding)

    XCTAssertEqual(stub.spaceOrder, [linkSpace, imported])
    XCTAssertEqual(stub.space(imported)?.title, "Work")
    XCTAssertEqual(stub.space(linkSpace)?.title, "Space 1")
    XCTAssertEqual(stub.space(linkSpace)?.theme, theme)
    finish(onboarding, window)
    XCTAssertEqual(window.currentSpace, imported, "the run ends on the first imported Space")
    window.close()
  }

  /// Goes on to Done and starts browsing.
  private func finish(_ onboarding: OnboardingController, _ window: ShellWindowController) {
    for _ in 0..<20 where onboarding.flow.step != .done { pressPrimaryAndWait(onboarding) }
    XCTAssertEqual(onboarding.flow.step, .done)
    onboarding.performPrimary()                                           // Start browsing
    handOff(window)
    window.commandBar.hide()
  }

  /// #1103: the saved Space was deleted since: none is taken, after an import neither, nor after another quit.
  func testASavedSpaceThatIsGoneTakesNoOther() throws {
    for imported in [false, true] {
      let stub = StubSidebar()
      let space = stub.addSpace(title: "Reading")
      let theme = stub.space(space)?.theme
      let first = makeWindow(stub)
      let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
      _ = present(first, services, resume: .init(step: "default", imported: imported, importSkipped: 0,
                                                 space: SpaceID()))
      first.close()

      let window = makeWindow(stub)
      let onboarding = present(window, services, resume: services.saved.last)
      onboarding.performBack()
      try changeTheSpace(onboarding)

      XCTAssertEqual(stub.space(space)?.title, "Reading", "imported: \(imported)")
      XCTAssertEqual(stub.space(space)?.theme, theme, "imported: \(imported)")
      XCTAssertEqual(stub.spaceOrder.count, 2, "imported: \(imported)")
      let made = try XCTUnwrap(stub.spaceOrder.last)
      XCTAssertEqual(stub.space(made)?.title, "Work", "imported: \(imported)")
      XCTAssertEqual(services.saved.last?.space, made, "imported: \(imported)")
      finish(onboarding, window)
      XCTAssertEqual(window.currentSpace, made, "imported: \(imported)")
      window.close()
    }
  }

  /// #1103: the import brought other data only and the profile has no Space: Make it yours makes the chosen one.
  func testMakeItYoursAfterAnImportWithoutSpacesMakesTheChosenSpace() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    services.importSpaces = []
    let onboarding = present(window, services)
    onboarding.performPrimary()                                           // Get started
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    onboarding.performPrimary()                                           // Import
    XCTAssertTrue(spin { services.importStarted })
    services.finishImport()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .imported(skipped: 0) })
    onboarding.performPrimary()                                           // Continue
    try changeTheSpace(onboarding)

    XCTAssertEqual(stub.spaceOrder.map { stub.space($0)?.title }, ["Work"])
    XCTAssertEqual(services.saved.last?.space, stub.spaceOrder.first)
    finish(onboarding, window)
    XCTAssertEqual(window.currentSpace, stub.spaceOrder.first)
    XCTAssertEqual(stub.spaceOrder.count, 1)
    window.close()
  }

  /// Runs an import that brings other data and no Space, up to the step's Imported state.
  private func importWithoutSpaces(_ onboarding: OnboardingController, _ services: FakeOnboardingServices) {
    services.importSpaces = []
    onboarding.performPrimary()                                           // Get started
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    onboarding.performPrimary()                                           // Import
    XCTAssertTrue(spin { services.importStarted })
    services.finishImport()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .imported(skipped: 0) })
  }

  /// #1140: a link's Space is not taken for an imported one, with and without a quit before Make it yours.
  func testAnImportWithoutSpacesLeavesTheLinksSpaceAlone() throws {
    for quits in [false, true] {
      let stub = StubSidebar()
      let linkSpace = stub.addSpace(title: "Space 1")
      let theme = stub.space(linkSpace)?.theme
      var window = makeWindow(stub)
      let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
      var onboarding = present(window, services)
      importWithoutSpaces(onboarding, services)
      XCTAssertNil(services.saved.last?.space, "quits: \(quits)")
      if quits {
        window.close()
        window = makeWindow(stub)
        onboarding = present(window, services, resume: services.saved.last)
        XCTAssertEqual(onboarding.flow.importPhase, .imported(skipped: 0))
      }
      onboarding.performPrimary()                                         // Continue
      XCTAssertEqual(try stepView(onboarding).content.lede, OnboardingCopy.themeLedeFresh, "quits: \(quits)")
      try changeTheSpace(onboarding)

      XCTAssertEqual(stub.space(linkSpace)?.title, "Space 1", "quits: \(quits)")
      XCTAssertEqual(stub.space(linkSpace)?.theme, theme, "quits: \(quits)")
      XCTAssertEqual(stub.spaceOrder.count, 2, "quits: \(quits)")
      let made = try XCTUnwrap(stub.spaceOrder.last)
      XCTAssertEqual(stub.space(made)?.title, "Work", "quits: \(quits)")
      finish(onboarding, window)
      XCTAssertEqual(window.currentSpace, made, "quits: \(quits)")
      window.close()
    }
  }

  /// #1140: quit on the import's result, before Continue: the next run imports again and adds nothing. It goes on with
  /// the Space the import brought, not with a link's and not with one more. The real merge and sidebar model.
  func testAQuitBeforeContinueGoesOnWithTheImportedSpace() throws {
    let source = ModelSidebarSource()
    let linkSpace = try source.addSpace(title: "Space 1")
    var arc = SidebarModel.Sidebar()
    let personal = arc.addSpace(title: "Personal")
    let imported = ArcImportResult(sidebar: arc, report: ImportReport(), nodeIDsByArcID: [:],
                                   spaceIDsByArcID: ["personal": personal])
    let services = FakeOnboardingServices(sidebar: StubSidebar(), arcFound: true)
    var record = ArcImportRecord()
    let importer = ScriptedProfileImporter()
    services.makeImportSource = {
      BrowserDataImportModel(
        coordinator: importer, root: URL(fileURLWithPath: "/nonexistent"),
        spaces: SpacesAndTabsStep(count: { SpacesAndTabsCount(items: 1, spaces: 1) }, run: {
          var counts = ArcImportMergeCounts()
          source.mutate { counts = ArcImportMerge.merge(imported, into: &$0, record: record) }
          record.formUnion(counts.handled)
          return SpacesAndTabsResult(items: counts.tabs, skipped: 0, failed: false,
                                     importedSpaces: counts.importedSpaces)
        }), locale: Locale(identifier: "en_US"))
    }
    /// Import, up to the result.
    func importUpToTheResult(_ onboarding: OnboardingController) throws -> ImportHeroView {
      XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
      importer.consent = nil
      onboarding.performPrimary()                                         // Import now
      let hero = try XCTUnwrap(onboarding.view.importHero)
      XCTAssertTrue(spin { importer.consent != nil })
      let counts = ProfileDataCounts(historyURLs: 1, historyVisits: 1, bookmarks: 0, cookies: 0, logins: 0,
                                     extensions: 0)
      let answer = Task { @MainActor in await importer.consent?(counts) ?? nil }
      XCTAssertTrue(spin { hero.source.state.phase == .consent })
      hero.primaryButton.performClick(nil)                                // Import
      XCTAssertTrue(spin {
        if case .imported? = hero.source.state.rows[.spacesAndTabs] { true } else { false }
      }, "the Spaces are in")
      var summary = ProfileImportSummary()
      summary.outcomes = [.history: .done(ImportItemCounts(written: 1))]
      importer.finish(summary)
      XCTAssertTrue(spin { hero.source.state.phase == .result })
      _ = answer
      return hero
    }
    let first = makeWindow(source)
    let firstRun = present(first, services)
    firstRun.performPrimary()                                             // Get started
    _ = try importUpToTheResult(firstRun)
    XCTAssertEqual(services.saved.last?.imported, false, "the user did not press Continue")
    first.close()

    let window = makeWindow(source)
    let onboarding = present(window, services, resume: services.saved.last)
    try importUpToTheResult(onboarding).primaryButton.performClick(nil)   // Continue
    XCTAssertTrue(spin { onboarding.flow.importPhase == .imported(skipped: 0) })
    XCTAssertEqual(services.saved.last?.space, personal)
    handoff.runAll()                                                      // the result leaves the step
    onboarding.performPrimary()                                           // Continue
    XCTAssertEqual(onboarding.theme?.placeholder, "Personal")
    XCTAssertEqual(onboarding.theme?.selectedTitle, "Imported")
    onboarding.performPrimary()                                           // Continue changes nothing
    XCTAssertEqual(source.spaceOrder, [linkSpace, personal], "no extra Space")
    XCTAssertEqual(source.spaceOrder.map { source.space($0)?.title }, ["Space 1", "Personal"])
    finish(onboarding, window)
    XCTAssertEqual(window.currentSpace, personal)
    window.close()
  }

  /// #1140: the link opens after the import, and then the user quits.
  func testALinksSpaceMadeAfterAnImportWithoutSpacesIsNotTakenOnResume() throws {
    let stub = StubSidebar()
    let first = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    importWithoutSpaces(present(first, services), services)
    let linkSpace = stub.addSpace(title: "Space 1")
    first.close()

    let window = makeWindow(stub)
    let onboarding = present(window, services, resume: services.saved.last)
    onboarding.performPrimary()                                           // Continue
    try changeTheSpace(onboarding)
    XCTAssertEqual(stub.spaceOrder.map { stub.space($0)?.title }, ["Space 1", "Work"])
    XCTAssertEqual(stub.spaceOrder.first, linkSpace)
    window.close()
  }

  /// #1140: Start fresh made a Space, then Back and an import without Spaces: Make it yours goes on with that Space.
  func testAnImportWithoutSpacesKeepsTheSpaceTheRunMade() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    services.importSpaces = []
    let onboarding = present(window, services)
    onboarding.performPrimary()                                           // Get started
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    onboarding.performEscape()                                            // Start fresh
    onboarding.performPrimary()                                           // Continue makes the Space
    let made = try XCTUnwrap(stub.spaceOrder.first)
    onboarding.performBack()
    onboarding.performBack()
    onboarding.performPrimary()                                           // Import
    XCTAssertTrue(spin { services.importStarted })
    services.finishImport()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .imported(skipped: 0) })
    onboarding.performPrimary()                                           // Continue
    try changeTheSpace(onboarding)
    XCTAssertEqual(stub.spaceOrder, [made])
    XCTAssertEqual(stub.space(made)?.title, "Work")
    window.close()
  }

  /// #1140: the run made its Space after an import without one, and then the user quits. It is not an imported one.
  func testASpaceMadeAfterAnImportWithoutSpacesIsNotImportedOnResume() throws {
    let stub = StubSidebar()
    let first = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    services.importSpaces = []
    let firstRun = present(first, services)
    firstRun.performPrimary()                                             // Get started
    XCTAssertTrue(spin { firstRun.flow.importPhase == .ready })
    firstRun.performPrimary()                                             // Import
    XCTAssertTrue(spin { services.importStarted })
    services.finishImport()
    XCTAssertTrue(spin { firstRun.flow.importPhase == .imported(skipped: 0) })
    firstRun.performPrimary()                                             // Continue
    firstRun.performPrimary()                                             // Continue makes the Space
    let made = try XCTUnwrap(stub.spaceOrder.first)
    first.close()

    let window = makeWindow(stub)
    let onboarding = present(window, services, resume: services.saved.last)
    onboarding.performBack()                                              // Make it yours
    XCTAssertEqual(onboarding.flow.step.kind, .theme)
    XCTAssertNotNil(onboarding.theme)
    XCTAssertNotEqual(onboarding.theme?.selectedTitle, "Imported")
    let read = accessibilityStrings(try stepView(onboarding))
    XCTAssertTrue(read.contains(OnboardingCopy.themeLedeFresh), "\(read)")
    XCTAssertFalse(read.contains(OnboardingCopy.themeLedeImported))
    try changeTheSpace(onboarding)
    XCTAssertEqual(stub.spaceOrder, [made])
    XCTAssertEqual(stub.space(made)?.title, "Work")
    window.close()
  }

  /// #1103: progress from before the id was saved, after a finished import: the first Space, as that version did.
  func testOlderProgressAfterAnImportEditsTheFirstSpace() throws {
    let stub = StubSidebar()
    let spaces = [stub.addSpace(title: "Personal"), stub.addSpace(title: "Reading")]
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    let onboarding = present(window, services, resume: .init(step: "theme", imported: true, importSkipped: 0))
    XCTAssertEqual(onboarding.theme?.placeholder, "Personal")
    try changeTheSpace(onboarding)
    XCTAssertEqual(stub.spaceOrder, spaces)
    XCTAssertEqual(spaces.map { stub.space($0)?.title }, ["Work", "Reading"])
    window.close()
  }

  /// #1140: progress that has the Space's id but not whether it was imported: as that version did.
  func testOlderProgressWithASpaceGoesOnWithIt() throws {
    for imported in [false, true] {
      let stub = StubSidebar()
      let spaces = [stub.addSpace(title: "Space 1"), stub.addSpace(title: "Reading")]
      let window = makeWindow(stub)
      let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
      let onboarding = present(window, services, resume: .init(step: "theme", imported: imported, importSkipped: 0,
                                                               space: spaces[1]))
      XCTAssertEqual(onboarding.theme?.selectedTitle == "Imported", imported)
      try changeTheSpace(onboarding)
      XCTAssertEqual(stub.spaceOrder, spaces, "imported: \(imported)")
      XCTAssertEqual(spaces.map { stub.space($0)?.title }, ["Space 1", "Work"], "imported: \(imported)")
      window.close()
    }
  }

  /// #1140: Skip setup after an import without Spaces: a link's Space stays as it is; with none, a "Space 1".
  func testSkipSetupAfterAnImportWithoutSpaces() throws {
    for hasLinkSpace in [true, false] {
      let stub = StubSidebar()
      let linkSpace = hasLinkSpace ? stub.addSpace(title: "Link") : nil
      let theme = linkSpace.flatMap { stub.space($0)?.theme }
      let window = makeWindow(stub)
      let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
      let onboarding = present(window, services)
      onboarding.confirmSkip = { answer in answer(true) }
      importWithoutSpaces(onboarding, services)
      onboarding.performPrimary()                                         // Continue
      try stepView(onboarding).swatches?.onSelect?(4)                     // Blossom previewed
      onboarding.view.onSkipSetup?()
      handOff(window)
      XCTAssertEqual(stub.spaceOrder.map { stub.space($0)?.title }, [hasLinkSpace ? "Link" : "Space 1"])
      if let linkSpace { XCTAssertEqual(stub.space(linkSpace)?.theme, theme) }
      XCTAssertEqual(window.currentSpace, stub.spaceOrder.first)
      window.commandBar.hide()
      window.close()
    }
  }

  /// #1103: the run was finished, but its record was not written, so an earlier step comes back at the next launch.
  func testAFinishedRunWhoseRecordWasNotSavedKeepsItsSpace() throws {
    for step in ["theme", "tour-1", "done"] {
      let stub = StubSidebar()
      let first = makeWindow(stub)
      let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
      let firstRun = present(first, services)
      firstRun.performPrimary()                                           // Get started
      try changeTheSpace(firstRun)
      finish(firstRun, first)
      let made = try XCTUnwrap(stub.spaceOrder.first)
      let theme = stub.space(made)?.theme
      let stale = try XCTUnwrap(services.saved.first { $0.step == step })
      first.close()

      let window = makeWindow(stub)
      let onboarding = present(window, services, resume: stale)
      XCTAssertEqual(onboarding.flow.step.identifier, step)
      finish(onboarding, window)

      XCTAssertEqual(stub.space(made)?.title, "Work", step)
      XCTAssertEqual(stub.space(made)?.theme, theme, step)
      window.close()
    }
  }

  /// #1103: progress from before the id was saved does not say which of two Spaces the run made: neither is changed.
  func testOlderProgressWithTwoSpacesChangesNeither() throws {
    let stub = StubSidebar()
    let spaces = [stub.addSpace(title: "Space 1"), stub.addSpace(title: "Reading")]
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let onboarding = present(window, services, resume: .init(step: "default", imported: false, importSkipped: 0))
    onboarding.performBack()
    try changeTheSpace(onboarding)

    XCTAssertEqual(spaces.map { stub.space($0)?.title }, ["Space 1", "Reading"])
    XCTAssertEqual(stub.spaceOrder.count, 3)
    window.close()
  }

  /// #1103: a step only another version knows. Nothing of that run is taken over, a finished import included.
  func testAnUnknownSavedStepStartsOverAndLeavesTheSpacesAlone() throws {
    for imported in [false, true] {
      let stub = StubSidebar()
      let space = stub.addSpace(title: "Space 1")
      let theme = stub.space(space)?.theme
      let window = makeWindow(stub)
      let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
      let onboarding = present(window, services,
                               resume: .init(step: "nonsense", imported: imported, importSkipped: 0))
      XCTAssertEqual(onboarding.flow.step, .welcome)

      onboarding.performPrimary()                                         // Get started
      try changeTheSpace(onboarding)

      XCTAssertEqual(stub.space(space)?.title, "Space 1", "imported: \(imported)")
      XCTAssertEqual(stub.space(space)?.theme, theme, "imported: \(imported)")
      XCTAssertEqual(stub.spaceOrder.count, 2, "imported: \(imported)")
      window.close()
    }
  }

  func testReentryEditsTheCurrentSpaceAndReturnsWithoutANewTab() throws {
    let stub = StubSidebar.sample()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let space = try XCTUnwrap(window.currentSpace)
    let before = stub.children(of: .today(space)).count
    let themeBefore = stub.space(space)?.theme
    let onboarding = present(window, services, mode: .reentry)
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.flow.step, .theme)
    onboarding.performEscape()                                            // Skip restores, nothing changes
    XCTAssertEqual(stub.space(space)?.theme, themeBefore)
    XCTAssertEqual(onboarding.theme?.selectedTitle, "Current", "the sample theme is none of the families")
    while onboarding.flow.step != .done { pressPrimaryAndWait(onboarding) }
    XCTAssertEqual(try stepView(onboarding).primaryButton?.title, "Back to browsing")
    onboarding.performPrimary()
    handOff(window)
    XCTAssertEqual(stub.children(of: .today(space)).count, before, "no new tab")
    XCTAssertFalse(window.commandBar.isVisible)
    XCTAssertTrue(services.saved.isEmpty)
    XCTAssertEqual(services.completed, 1, "finished here counts as finished (#1103)")
    window.close()
  }

  /// #1271: a theme the user made is kept when they pick one of the families here, as in the menu of the Space.
  func testReentryKeepsTheThemeTheUserMade() throws {
    let stub = StubSidebar.sample()
    let window = makeWindow(stub)
    let space = try XCTUnwrap(window.currentSpace)
    let own = try XCTUnwrap(stub.space(space)?.theme)
    XCTAssertNil(stub.space(space)?.keptTheme)
    let onboarding = present(window, FakeOnboardingServices(sidebar: stub, arcFound: false), mode: .reentry)
    onboarding.performPrimary()
    try changeTheSpace(onboarding)
    XCTAssertNotEqual(stub.space(space)?.theme, own)
    XCTAssertEqual(stub.space(space)?.keptTheme, own)
    window.close()
  }

  /// #1103: Skip setup in Help > Welcome to Arkt finishes the first run too; closing the window there does not.
  func testReentrySkippedCountsAsFinishedAndClosedDoesNot() {
    let window = makeWindow(StubSidebar.sample())
    let services = FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false)
    let onboarding = present(window, services, mode: .reentry)
    onboarding.confirmSkip = { answer in answer(true) }
    onboarding.performEscape()                                            // Escape on Welcome asks
    handOff(window)
    XCTAssertEqual(services.completed, 1)
    window.close()

    let closed = makeWindow(StubSidebar.sample())
    let closedServices = FakeOnboardingServices(sidebar: closed.sidebar as! StubSidebar, arcFound: false)
    let left = present(closed, closedServices, mode: .reentry)
    left.performPrimary()
    closed.close()
    XCTAssertEqual(closedServices.completed, 0)
    XCTAssertTrue(closedServices.saved.isEmpty)
  }

  // MARK: - Copy and accessibility

  func testNoVisibleStringOrLabelNamesArc() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
    let onboarding = present(window, services)
    onboarding.confirmSkip = { answer in answer(false) }
    var strings = accessibilityStrings(onboarding.view)
    onboarding.performPrimary()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
    strings += accessibilityStrings(onboarding.view)
    onboarding.performPrimary()
    XCTAssertTrue(spin { services.importStarted })
    strings += accessibilityStrings(onboarding.view)
    services.finishImport()
    XCTAssertTrue(spin { onboarding.flow.importPhase == .imported(skipped: 0) })
    while onboarding.flow.step != .done {
      strings += accessibilityStrings(onboarding.view)
      pressPrimaryAndWait(onboarding)
    }
    strings += accessibilityStrings(onboarding.view)
    XCTAssertGreaterThan(strings.count, 40)
    let word = try Regex("\\bArc\\b")
    for string in strings { XCTAssertNil(string.firstMatch(of: word), string) }
    XCTAssertTrue(strings.contains("Welcome to Arkt"))
    XCTAssertTrue(strings.contains("37 pinned tabs, imported"))
    XCTAssertTrue(strings.contains(OnboardingCopy.getStarted), "a step's button is read")
    XCTAssertTrue(strings.contains(OnboardingCopy.skipSetup), "a footer button is read")
    window.close()
  }

  func testRootValueReadsStepNOfTotal() throws {
    let window = makeWindow()
    let onboarding = present(window, FakeOnboardingServices(sidebar: window.sidebar as! StubSidebar, arcFound: false))
    XCTAssertEqual(onboarding.view.accessibilityValue() as? String, "")
    onboarding.performPrimary()
    XCTAssertEqual(onboarding.view.accessibilityValue() as? String, "Step 1 of 4")
    window.close()
  }

  // MARK: - Imported note

  /// Decision of #375: the Imported note says "All of it" only when nothing failed.
  func testImportedNoteSaysAllOrMostByWhatFailed() throws {
    for (skipped, note) in [(0, "All of it came over. Your other browser stays as it is."),
                            (3, "3 items couldn't be imported.")] {
      let stub = StubSidebar()
      let window = makeWindow(stub)
      let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
      services.importSkipped = skipped
      let onboarding = present(window, services)
      onboarding.performPrimary()                                         // Get started
      XCTAssertTrue(spin { onboarding.flow.importPhase == .ready })
      onboarding.performPrimary()                                         // Import
      XCTAssertTrue(spin { services.importStarted })
      services.finishImport()
      XCTAssertTrue(spin { onboarding.flow.importPhase == .imported(skipped: skipped) })
      XCTAssertEqual(try stepView(onboarding).ledeLabel.text, note)
      XCTAssertEqual(try stepView(onboarding).content.title,
                     skipped == 0 ? "Your setup is here." : "Most of it came over.")
      window.close()
    }
  }

  // MARK: - Finish

  /// The footer (Back, progress, Skip setup) the moment the fold began.
  private struct FooterAtFoldStart {
    var opacities: [Float]
    var fades: [CABasicAnimation?]
    var progress: String
    var enabled: [Bool]
    var inTree: Bool
  }

  /// Opens the flow on Default browser (Back, "2 of 4" and Skip setup all shown), confirms Skip setup and returns
  /// the footer's layers as they were when the fold began.
  private func footerAtFoldStart(reduceMotion: Bool) throws -> FooterAtFoldStart {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let stage = FoldWatchStage()
    let onboarding = window.presentOnboarding(
      services: services, options: .init(mode: .firstRun, includesExtensions: false), stage: stage)
    onboarding.view.layoutSubtreeIfNeeded()
    handoff.install(on: onboarding)
    spin { onboarding.flow.conditions.arc != .checking }
    var appearance = onboarding.view.appearanceModel
    appearance.reduceMotion = reduceMotion
    onboarding.appearanceChanged(appearance)
    onboarding.performPrimary()                                           // Welcome to Make it yours
    onboarding.performEscape()                                            // Skip to Default browser
    XCTAssertEqual(onboarding.flow.step, .defaultBrowser)
    let footer: [NSView] = [onboarding.view.backButton, onboarding.view.progressLabel, onboarding.view.skipButton]
    let layers = try footer.map { try XCTUnwrap($0.layer) }
    XCTAssertEqual(layers.map(\.opacity), [1, 1, 1], "the whole footer shows before the finish")
    // The step change fades the footer in, and the fold's fade starts from what is presented: the fade-in is run to
    // its end by hand (and committed, so the presented value is the model's), so the fold starts from 1 without
    // waiting on wall time.
    for layer in layers { layer.removeAllAnimations() }
    CATransaction.flush()
    let shownProgress = onboarding.view.progressLabel.text
    XCTAssertFalse(shownProgress.isEmpty)
    var seen: FooterAtFoldStart?
    stage.onFoldStart = { [view = onboarding.view] in
      seen = FooterAtFoldStart(
        opacities: layers.map(\.opacity),
        fades: layers.map { $0.animation(forKey: "opacity") as? CABasicAnimation },
        progress: view.progressLabel.text,
        enabled: [view.backButton.isEnabled, view.skipButton.isEnabled],
        inTree: (view.accessibilityChildren() ?? []).contains { ($0 as? NSView) === view.progressLabel })
    }
    onboarding.confirmSkip = { answer in answer(true) }
    onboarding.view.onSkipSetup?()
    let result = try XCTUnwrap(seen, "the fold began")
    XCTAssertEqual(result.progress, shownProgress, "the progress fades with its text, it does not blank first")
    XCTAssertEqual(handoff.reducesMotion, reduceMotion)
    handOff(window)
    window.commandBar.hide()
    window.close()
    return result
  }

  /// Decision of #375: the footer fades out at the start of the fold, with the content (160 ms, the strong
  /// ease-out), so the ribbon never passes behind it.
  func testFooterFadesOutAsTheFoldBegins() throws {
    let footer = try footerAtFoldStart(reduceMotion: false)
    XCTAssertEqual(footer.opacities, [0, 0, 0])
    for fade in footer.fades {
      let fade = try XCTUnwrap(fade, "the footer fades")
      XCTAssertEqual(fade.duration, 0.16, accuracy: 0.001)
      XCTAssertEqual(fade.fromValue as? Float, 1)
      XCTAssertEqual(fade.timingFunction, OnboardingMotion.easeOut)
    }
    XCTAssertEqual(footer.enabled, [false, false], "Back and Skip setup stop taking clicks at once")
    XCTAssertFalse(footer.inTree, "VoiceOver no longer reads the progress")
  }

  /// Reduce Motion: the browser appears at once (section 9), and the footer goes with it, without a fade.
  func testFooterGoesAtOnceUnderReduceMotion() throws {
    let footer = try footerAtFoldStart(reduceMotion: true)
    XCTAssertEqual(footer.opacities, [0, 0, 0])
    XCTAssertEqual(footer.fades.compactMap { $0 }.count, 0, "no fade under Reduce Motion")
    XCTAssertEqual(footer.enabled, [false, false])
    XCTAssertFalse(footer.inTree)
  }


  /// The particle field folds for about 1.7 s, longer than the 0.9 s until the browser shows and the window lets the
  /// controller go. The overlay still leaves when the fold ends, with nothing but the window holding the flow.
  func testOverlayLeavesWhenTheFoldEndsAfterTheControllerIsReleased() throws {
    let stub = StubSidebar()
    let window = makeWindow(stub)
    let services = FakeOnboardingServices(sidebar: stub, arcFound: false)
    let stage = LateFoldStage()
    weak var released: OnboardingController?
    let overlay: NSView
    do {
      let onboarding = window.presentOnboarding(
        services: services, options: .init(mode: .firstRun, includesExtensions: false), stage: stage)
      handoff.install(on: onboarding)
      spin { onboarding.flow.conditions.arc != .checking }
      onboarding.confirmSkip = { answer in answer(true) }
      onboarding.view.onSkipSetup?()                                      // confirmed on Welcome
      overlay = onboarding.view
      released = onboarding
    }
    handOff(window)
    XCTAssertNil(released, "the window let the controller go")
    XCTAssertNotNil(overlay.superview, "the field is still folding")
    stage.endFold()
    XCTAssertNil(overlay.superview, "the overlay leaves once the fold ended")
    window.commandBar.hide()
    window.close()
  }

  // MARK: - Layout

  /// Nothing scrolls and nothing overlaps the footer at 1000 x 680 and 1000 x 620 (section 4, compact).
  func testEveryStepFitsAt1000By620() throws {
    for height in [680.0, 620.0] {
      let stub = StubSidebar()
      let window = makeWindow(stub, height: height)
      let services = FakeOnboardingServices(sidebar: stub, arcFound: true)
      let onboarding = window.presentOnboarding(services: services,
                                                options: .init(mode: .firstRun, includesExtensions: true))
      window.window?.setFrame(NSRect(x: 0, y: 0, width: 1000, height: height), display: false)
      onboarding.view.layoutSubtreeIfNeeded()
      spin { onboarding.flow.conditions.arc == .found }
      onboarding.performPrimary()
      spin { onboarding.flow.importPhase == .ready }
      repeat {
        let step = try stepView(onboarding)
        step.layoutSubtreeIfNeeded()
        let footerTop = onboarding.view.backButton.frame.minY
        for button in [step.secondaryButton, step.primaryButton].compactMap({ $0 }) {
          XCTAssertLessThanOrEqual(button.frame.maxY, footerTop, "\(onboarding.flow.step) at \(height)")
        }
        XCTAssertEqual(step.compact, height < 700)
        onboarding.performEscape()
        if onboarding.flow.step == .welcome { onboarding.performPrimary() }
      } while onboarding.flow.step != .done
      window.close()
    }
  }
}
