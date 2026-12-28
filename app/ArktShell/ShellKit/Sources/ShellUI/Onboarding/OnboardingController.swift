import AppKit
import os

/// How an import run by the first run ended.
public enum OnboardingImportResult: Equatable, Sendable {
  /// `importedSpaces` in the source's order; the browser lands on the first one.
  case imported(skipped: Int, importedSpaces: [SpaceID], isPartial: Bool = false)
  case failed
}

/// What the app provides to the first run: the Arc check, the count pass and the import (CoreBridge, through the
/// app), the default-browser registration, and where progress is saved. ShellUI never sees the database or Arc's
/// files.
@MainActor
public protocol OnboardingServices: AnyObject {
  /// The first run's look for browsers with data to import. It may read their profiles' names, no more.
  func checkArc() async -> Bool
  /// Whether a browser to import from is there: existence only. The first page asks each time Arkt becomes active.
  func hasBrowserData() async -> Bool
  /// The read-only count pass: cumulative counts as it walks the data.
  func countArcData() -> AsyncThrowingStream<OnboardingCounts, any Error>
  /// The run moved on from the Import step, or has not come to it: what was read for its numbers is not needed.
  func importStepLeft()
  /// The browser data import the Import step hands off to (#514): Import opens its consent in place of the step, and
  /// finishing returns to the step's Imported state. nil: the step imports at once through `importArcData`.
  func makeBrowserDataImport() -> (any BrowserDataImportSource)?
  /// Imports, without the summary alert.
  func importArcData() async -> OnboardingImportResult
  /// Arkt opens http and https links now.
  func isDefaultBrowser() -> Bool
  /// Asks macOS to make Arkt the default browser; returns when the system prompt closed, whatever the answer.
  func makeDefaultBrowser() async
  /// The step the user reached, saved as they move on (first run only).
  func saveProgress(_ snapshot: OnboardingFlow.Snapshot)
  /// Start browsing or a confirmed Skip setup, Help > Welcome to Arkt included: `onboardingCompletedVersion` is
  /// written and the saved step cleared.
  func markCompleted()
}

extension OnboardingServices {
  public func importStepLeft() {}
  public func makeBrowserDataImport() -> (any BrowserDataImportSource)? { nil }
}

/// Runs the first run (or Help > Welcome to Arkt) over one window: the flow model, the step views, the stage, the
/// import, Make it yours, the default-browser step and the landing in the browser (sections 2, 6, 8, 10 to 13).
@MainActor
public final class OnboardingController {
  public struct Options: Sendable {
    public var mode: OnboardingMode
    /// The Chromium engine configuration shows the Extensions step.
    public var includesExtensions: Bool
    /// Resume at a saved step, without the Welcome reveal. A run left at Welcome starts over.
    public var resume: OnboardingFlow.Snapshot?
    /// The Chrome Web Store's address for the extensions option.
    public var webStoreURL: URL

    public init(mode: OnboardingMode, includesExtensions: Bool, resume: OnboardingFlow.Snapshot? = nil,
                webStoreURL: URL = Options.chromeWebStore) {
      self.mode = mode
      self.includesExtensions = includesExtensions
      self.resume = resume
      self.webStoreURL = webStoreURL
    }

    // A constant literal that always parses.
    public static let chromeWebStore = URL(string: "https://chromewebstore.google.com/")!
  }

  static let log = Logger(subsystem: ShellSignposts.subsystem, category: "onboarding")
  /// Count updates re-form the numbers at most 12 times a second (P4).
  static let countInterval: TimeInterval = 1.0 / 12

  public private(set) var flow: OnboardingFlow
  public private(set) var theme: OnboardingTheme?
  public private(set) var counts = OnboardingCounts()
  public private(set) var webStoreOn = false
  /// What holds the flow in place: the default-browser prompt, the Skip setup question, an import, or the end
  /// (#879). Every navigation entry point asks it; `send(_:)` is the only way it changes.
  var lock: OnboardingLock { lockState.lock }
  public var isFinished: Bool { lock.isFinished }
  /// The Space Make it yours created (fresh path); later visits edit it.
  public private(set) var createdSpace: SpaceID?
  /// The Spaces the import added.
  public private(set) var importedSpaces: [SpaceID] = []
  /// The Import step brought something over, in this run or before it was resumed.
  public var importedBrowserData: Bool { if case .imported = flow.importPhase { true } else { false } }
  /// Called once the flow ended and the overlay is gone.
  public var onFinish: (@MainActor () -> Void)?
  /// Test seam: runs instead of the dialog; answer true to confirm Skip setup.
  public var confirmSkip: (@MainActor (@escaping @MainActor (Bool) -> Void) -> Void)?
  /// The "Skip setup?" question while it is up.
  private(set) var skipSheet: DialogSheet?
  /// Runs `work` after `delay` seconds; the import hero's removal after its fade, and the finish's reveal and browser
  /// handoff, wait on it. Tests run it by hand.
  var schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
  }

  let view: OnboardingView
  private weak var window: ShellWindowController?
  private let services: any OnboardingServices
  private let options: Options
  private var themeOpened: OnboardingTheme?
  private var countTask: Task<Void, Never>?
  private var pendingCounts: OnboardingCounts?
  private var hasCounts = false
  /// Nothing is known yet, not even what will be counted: no zeros, and room for the numbers or the mark.
  private var awaitsCounts: Bool { flow.importPhase == .counting && !hasCounts }
  private var countTimer: Timer?
  private var lastCountApply: TimeInterval = 0
  private var landed: Set<OnboardingCounts.Kind> = []
  private var lockState = OnboardingLockState()
  private var browserViews: [(NSView, Bool)] = []
  /// The step is to be drawn again once the name being composed is final (#1056).
  private var redrawWaits = false
  /// The browser data import while it replaces the Import step's content (#514), and what it drives.
  private var importHero: ImportHeroView?
  private var importSource: (any BrowserDataImportSource)?

  public var stage: any OnboardingStage { view.stage }

  public init(window: ShellWindowController, services: any OnboardingServices, options: Options,
              stage: any OnboardingStage = CoreAnimationOnboardingStage(),
              appearance: OnboardingAppearance? = nil) {
    self.window = window
    self.services = services
    let conditions = OnboardingFlow.Conditions(
      arc: .checking, isDefaultBrowser: services.isDefaultBrowser(),
      includesExtensions: options.includesExtensions, mode: options.mode,
      offersProfiles: window.engine.offersProfiles)
    let resumed = options.resume.map { OnboardingFlow(resuming: $0, conditions: conditions) }
    var options = options
    if let resumed, resumed.step != .welcome {
      flow = resumed
    } else {
      // Left at Welcome (#1098), or at a step this version does not know (#1103): a new run, with nothing taken over.
      options.resume = nil
      flow = OnboardingFlow(conditions: conditions)
    }
    self.options = options
    let resolved = appearance ?? OnboardingAppearance.current(
      for: window.window?.effectiveAppearance ?? NSAppearance.currentDrawing())
    systemAppearance = resolved
    view = OnboardingView(stage: stage, appearance: resolved)
    view.onKey = { [weak self] key in self?.handle(key) }
    view.onBack = { [weak self] in self?.back() }
    view.onSkipSetup = { [weak self] in self?.askSkipSetup() }
    view.onAppearanceChange = { [weak self] in self?.systemAppearanceChanged() }
    view.onResize = { [weak self] in self?.relayout() }
    displayOptionsObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.systemAppearanceChanged() }
    }
  }

  isolated deinit {
    if let displayOptionsObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayOptionsObserver) }
  }

  private var displayOptionsObserver: (any NSObjectProtocol)?

  /// Light or dark, Reduce Motion, Reduce Transparency or Increase Contrast changed while the flow shows.
  private func systemAppearanceChanged() {
    appearanceChanged(OnboardingAppearance.current(for: view.effectiveAppearance))
  }

  /// The window's own look. Make it yours draws in the Space's instead.
  private var systemAppearance: OnboardingAppearance

  // MARK: - Start

  /// Covers the window, checks for Arc, and shows the first step (Welcome with M1, or the saved step at rest).
  public func start() {
    guard let window, let root = window.window?.contentView else { return }
    view.frame = root.bounds
    view.autoresizingMask = [.width, .height]
    root.addSubview(view)
    view.layoutSubtreeIfNeeded()                      // the stage builds its first shape from the laid-out views
    hideBrowser(true)
    if options.mode == .firstRun, let resume = options.resume { takeSpace(of: resume, in: window.sidebar) }
    showStep(animated: false, firstReveal: options.resume == nil)
    window.window?.makeFirstResponder(view)
    // The window lets this controller go soon after the end, so an answer after it goes to the first page (#1050).
    Task { [weak self, weak window, services, mode = options.mode] in
      let found = await services.checkArc()
      if let self, !self.isFinished {
        self.arcChecked(found)
      } else if found, mode == .firstRun {
        window?.firstPage?.send(.dataFound)
      }
    }
  }

  /// The Space a resumed run goes on with: the saved one, never a Space that a link made meanwhile, and none when it
  /// was deleted since (#1103). Progress from before the id was saved: after an import the profile's first Space, and
  /// after Make it yours the profile's Space when it is the only one. Newer progress says whether the Space was
  /// imported, and without an id that there is none (#1140).
  private func takeSpace(of resume: OnboardingFlow.Snapshot, in sidebar: any SidebarSource) {
    if let isImported = resume.isSpaceImported {
      if isImported { importedSpaces = resume.space.map { [$0] } ?? [] } else { createdSpace = resume.space }
    } else if case .imported = flow.importPhase {
      importedSpaces = resume.space.map { [$0] } ?? Array(sidebar.spaceOrder.prefix(1))
    } else if let saved = resume.space {
      createdSpace = saved
    } else if flow.step.kind > .theme, sidebar.spaceOrder.count == 1 {
      createdSpace = sidebar.spaceOrder.first
    }
  }

  /// The imported Space Make it yours edits and the run ends on, while it exists.
  private var importedSpace: SpaceID? {
    guard case .imported = flow.importPhase, let first = importedSpaces.first,
          window?.sidebar.space(first) != nil else { return nil }
    return first
  }

  /// Saves the step with the Space Make it yours edits, on the first run only.
  private func saveProgress() {
    guard options.mode == .firstRun else { return }
    var snapshot = flow.snapshot
    snapshot.space = importedSpace ?? createdSpace ?? importedSpaces.first
    snapshot.isSpaceImported = snapshot.space.map(importedSpaces.contains) ?? false
    services.saveProgress(snapshot)
  }

  private func arcChecked(_ found: Bool) {
    guard !isFinished else { return }
    let wasImport = flow.step == .importData
    flow.setArc(found ? .found : .notFound)
    if wasImport, flow.step != .importData {
      showStep(animated: true)                        // "no Arc": Import is replaced by Make it yours
    } else if flow.step == .importData {
      startCountingIfNeeded()
      refreshFooter(animated: true)
    } else {
      refreshFooter(animated: false)
    }
  }

  // MARK: - Steps

  private func showStep(animated: Bool, firstReveal: Bool = false) {
    redrawWaits = false
    let signpost = ShellSignposts.signposter.beginInterval("onboarding.step")
    let compact = view.bounds.height < 700
    if flow.step == .theme { prepareTheme() }
    view.appearanceModel = stepAppearance
    let stepView = OnboardingStepView(content: content(for: flow.step), appearance: view.appearanceModel,
                                      compact: compact)
    configure(stepView)
    view.setStep(stepView, animated: animated)
    refreshFooter(animated: animated)
    if animated || firstReveal {
      stepView.reveal(reduceMotion: view.appearanceModel.reduceMotion, firstReveal: firstReveal)
    } else {
      stepView.showAtRest()
    }
    view.stage.show(formation(for: stepView), appearance: view.appearanceModel, animated: animated || firstReveal)
    view.setWash(flow.step == .theme ? theme.map(drawn) : nil, animated: animated)
    if flow.step == .importData { startCountingIfNeeded() } else { services.importStepLeft() }
    // Welcome too: a link can make the profile's first Space under it, and without saved progress the first run would
    // not come back after a quit (#1098).
    saveProgress()
    view.window?.makeFirstResponder(view)
    NSAccessibility.post(element: view, notification: .layoutChanged,
                         userInfo: [.uiElements: [stepView.voiceOverStart]])
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { ShellSignposts.signposter.endInterval("onboarding.step", signpost) }
  }

  private func refreshFooter(animated: Bool) {
    let progress = flow.progress
    // Back and Skip setup would do nothing while the system prompt is up, and Skip setup nothing once a skip waits for
    // the import: they step out of sight, keeping their place.
    let prompting = lock.isPromptingDefault
    view.stepValue = progress.map { OnboardingCopy.stepValue($0.index, of: $0.total) } ?? ""
    view.setFooter(showsBack: flow.showsBack && !prompting,
                   progress: flow.showsProgress ? progress.map { OnboardingCopy.progress($0.index, of: $0.total) } : nil,
                   showsSkip: flow.showsSkipSetup && !prompting && !lock.skipsWhenImportEnds, animated: animated)
  }

  /// The one way the lock changes. Returns false, changing nothing, when the lock ignores `event`.
  @discardableResult
  private func send(_ event: OnboardingLock.Event) -> Bool {
    guard lockState.send(event) else { return false }
    #if DEBUG
    if let last = lockState.log.last {
      let from = String(describing: last.from), to = String(describing: last.to)
      Self.log.debug("lock \(from, privacy: .public) -> \(to, privacy: .public)")
    }
    #endif
    return true
  }

  #if DEBUG
  /// The lock's accepted transitions in order, for tests. Debug builds only.
  var lockTransitions: [OnboardingLockState.Transition] { lockState.log }
  #endif

  private func content(for step: OnboardingStep) -> OnboardingStepView.Content {
    typealias C = OnboardingCopy
    typealias B = OnboardingStepView.Button
    let reentry = options.mode == .reentry
    switch step {
    case .welcome:
      return .init(step: step, eyebrow: nil, title: C.welcomeTitle, titleRole: .welcomeTitle, lede: C.welcomeLede,
                   ledeRole: .welcomeLede, primary: B(title: C.getStarted, identifier: AXID.Onboarding.getStarted),
                   stageLabel: C.markLabel)
    case .importData:
      let phase = flow.importPhase
      let primaryID: String = switch phase {
      case .failed: AXID.Onboarding.tryAgain
      case .imported: AXID.Onboarding.continueButton
      default: AXID.Onboarding.importData
      }
      let secondary: B? = switch phase {
      case .imported: nil
      default: B(title: C.startFresh, identifier: AXID.Onboarding.startFresh, isEnabled: phase != .importing)
      }
      return .init(step: step, eyebrow: C.importEyebrow(phase, mode: options.mode), title: C.importTitle(phase),
                   titleRole: .importTitle,
                   lede: C.importNote(phase, mode: options.mode, browser: counts.browser), ledeRole: .note,
                   extra: .counts, secondary: secondary,
                   primary: B(title: C.importPrimaryTitle(phase), identifier: primaryID,
                              isEnabled: phase != .counting && phase != .importing),
                   stageLabel: counts.kinds.isEmpty ? C.markLabel : nil)
    case .theme:
      let fresh = flow.conditions.offersProfiles ? C.themeLedeProfiles : C.themeLedeFresh
      let lede = importedSpace != nil ? C.themeLedeImported : fresh
      return .init(step: step, eyebrow: C.themeEyebrow, title: theme?.resolvedName ?? "", titleRole: .nameField,
                   lede: lede, ledeRole: .note, ledeOnOneLine: importedSpace == nil, extra: .theme,
                   secondary: B(title: C.skip, identifier: AXID.Onboarding.skip),
                   primary: B(title: C.continueButton, identifier: AXID.Onboarding.continueButton))
    case .spaceProfiles:
      return .init(step: step, eyebrow: C.profilesEyebrow, title: C.profilesTitle, titleRole: .pairTitle,
                   lede: C.profilesLede, extra: .profiles,
                   primary: B(title: C.continueButton, identifier: AXID.Onboarding.continueButton),
                   stageLabel: C.profilesPicture)
    case .defaultBrowser:
      let isPrompting = lock.isPromptingDefault
      return .init(step: step, eyebrow: nil, title: C.defaultTitle, titleRole: .stepTitle,
                   lede: isPrompting ? C.defaultPrompting : C.defaultLede,
                   secondary: B(title: C.notNow, identifier: AXID.Onboarding.notNow, isEnabled: !isPrompting),
                   primary: B(title: C.makeDefault, identifier: AXID.Onboarding.makeDefault, isEnabled: !isPrompting))
    case .extensions:
      return .init(step: step, eyebrow: nil, title: C.extensionsTitle, titleRole: .stepTitle, lede: C.extensionsLede,
                   extra: .option(isOn: webStoreOn),
                   secondary: B(title: C.skip, identifier: AXID.Onboarding.skip),
                   primary: B(title: C.continueButton, identifier: AXID.Onboarding.continueButton))
    case .tour(let tip):
      let info = C.tips[tip - 1]
      let last = tip == OnboardingStep.tipCount
      return .init(step: step, eyebrow: C.tipEyebrow(tip), title: info.title, titleRole: .stepTitle, lede: info.lede,
                   ledeEmphasis: info.keys,
                   secondary: B(title: C.skipTour, identifier: AXID.Onboarding.skipTour),
                   primary: B(title: last ? C.done : C.next, identifier: AXID.Onboarding.next),
                   stageLabel: info.stageLabel)
    case .done:
      return .init(step: step, eyebrow: nil, title: C.doneTitle, titleRole: .stepTitle,
                   lede: reentry ? C.doneLedeReentry : C.doneLede,
                   primary: B(title: reentry ? C.backToBrowsing : C.startBrowsing,
                              identifier: AXID.Onboarding.startBrowsing),
                   stageLabel: C.markLabel)
    }
  }

  private func configure(_ stepView: OnboardingStepView) {
    stepView.primaryButton?.onPress = { [weak self] in self?.primary() }
    stepView.secondaryButton?.onPress = { [weak self] in self?.secondary() }
    if let countsView = stepView.countsView {
      countsView.drawsDigits = !view.stage.drawsCounts
      countsView.update(counts, state: countState, hidesNumbers: flow.importPhase == .failed || awaitsCounts)
      if case .imported = flow.importPhase { countsView.landAll() } else { countsView.land(landed, reduceMotion: true) }
    }
    if stepView.nameField != nil { configureTheme(stepView) }
    stepView.option?.onToggle = { [weak self] on in self?.webStoreOn = on }
  }

  private var countState: OnboardingCopy.CountState {
    switch flow.importPhase {
    case .counting: .counting
    case .imported: .imported
    default: .ready
    }
  }

  /// The stage's shape for `stepView`, from its laid-out rects.
  private func formation(for stepView: OnboardingStepView) -> OnboardingFormation {
    let rect = stepView.convert(stepView.stageRect, to: view)
    func mark(_ size: CGFloat) -> CGRect {
      CGRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size)
    }
    switch flow.step {
    case .welcome:
      return .welcome(mark: CGRect(x: rect.minX + rect.width * 0.04, y: rect.minY + rect.height * 0.04,
                                   width: rect.width * 0.92, height: rect.height * 0.92))
    case .importData: return counts.kinds.isEmpty ? .welcome(mark: mark(150)) : .counts(countFormation(stepView))
    case .theme:
      let preview = stepView.preview.map { stepView.convert($0.frame, to: view) } ?? rect
      return .theme(preview: preview, theme: theme?.resolvedTheme ?? SpaceThemeCatalog.defaultFamily.light,
                    origin: nil)
    case .spaceProfiles: return .none
    case .defaultBrowser: return .defaultBrowser(mark: mark(150))
    case .extensions: return .extensions(mark: mark(104), rings: rect)
    case .tour(let tip): return .tour(tip: tip, stage: rect)
    case .done: return .done(mark: mark(168))
    }
  }

  private func countFormation(_ stepView: OnboardingStepView) -> OnboardingCountFormation {
    let numbers = awaitsCounts ? [] : stepView.countsView?.numberFrames().map { item in
      OnboardingCountFormation.Number(kind: item.kind, text: item.text,
                                      frame: stepView.countsView.map { $0.convert(item.frame, to: view) } ?? item.frame,
                                      fontSize: item.size)
    } ?? []
    let state: OnboardingCountFormation.State = switch flow.importPhase {
    case .counting: .counting
    case .ready: .ready
    case .importing: .importing(landed: landed)
    case .imported: .imported
    case .failed: .failed
    }
    return OnboardingCountFormation(numbers: numbers, state: state)
  }

  // MARK: - Actions

  private func primary() {
    guard lock.acceptsNavigation, let action = flow.primaryAction else { return }
    // The store opens when setup ends; a resumed run no longer knows that, so the first page has to offer it.
    if flow.step == .extensions { flow.setExtensionsDone(!webStoreOn) }
    switch action {
    case .getStarted, .continue, .nextTip, .finishTour:
      leaveTheme(keeping: true)
      advance()
    case .importData, .tryAgain: startImport()
    case .makeDefault: makeDefault()
    case .startBrowsing: finish(skipped: false)
    }
  }

  private func secondary() {
    guard lock.acceptsNavigation, let action = flow.secondaryAction else { return }
    switch action {
    case .askSkipSetup: askSkipSetup()
    case .startFresh, .notNow, .skipExtensions:
      if action == .skipExtensions {
        webStoreOn = false
        flow.setExtensionsDone(false)
      }
      advance()
    case .skipTheme:
      leaveTheme(keeping: false)
      advance()
    case .skipTour:
      flow.skipTour()
      showStep(animated: true)
    }
  }

  private func advance() {
    flow.advance()
    showStep(animated: true)
  }

  private func back() {
    guard lock.acceptsNavigation, flow.showsBack || flow.step.kind == .tour else { return }
    let before = flow.step
    flow.back()
    guard flow.step != before else { return }
    showStep(animated: true)
  }

  private func handle(_ key: OnboardingView.Key) {
    // Escape belongs to the browser data import's own controls while it shows (its consent's Not now).
    if case .importing = lock, let importHero {
      if key == .escape { importHero.handleEscape() }
      return
    }
    guard lock.acceptsNavigation else { return }
    switch key {
    case .escape:
      if flow.secondaryAction != nil { secondary() }
    case .left:
      guard flow.showsBack else { return }
      back()
    case .right:
      guard flow.goForward() else { return }
      showStep(animated: true)
    }
  }

  // MARK: - Import

  private func startCountingIfNeeded() {
    guard flow.step == .importData, flow.importPhase == .counting, countTask == nil,
          flow.conditions.arc == .found else { return }
    countTask = Task { [weak self, services] in
      do {
        for try await update in services.countArcData() {
          self?.receive(update)
        }
        self?.countingFinished(failed: false)
      } catch {
        self?.countingFinished(failed: true)
      }
    }
  }

  private func receive(_ update: OnboardingCounts) {
    pendingCounts = update
    let now = ProcessInfo.processInfo.systemUptime
    if now - lastCountApply >= Self.countInterval {
      applyPendingCounts()
    } else if countTimer == nil {
      countTimer = Timer.scheduledTimer(withTimeInterval: Self.countInterval, repeats: false) { [weak self] _ in
        MainActor.assumeIsolated { self?.applyPendingCounts() }
      }
    }
  }

  private func applyPendingCounts() {
    countTimer?.invalidate()
    countTimer = nil
    guard let pending = pendingCounts else { return }
    pendingCounts = nil
    lastCountApply = ProcessInfo.processInfo.systemUptime
    counts = pending
    hasCounts = true
    refreshCounts()
  }

  private func refreshCounts() {
    guard flow.step == .importData, let stepView = view.stepView, let countsView = stepView.countsView else { return }
    countsView.update(counts, state: countState, hidesNumbers: flow.importPhase == .failed || awaitsCounts)
    stepView.layoutSubtreeIfNeeded()
    view.stage.show(formation(for: stepView), appearance: view.appearanceModel, animated: true)
  }

  private func countingFinished(failed: Bool) {
    applyPendingCounts()
    countTask = nil
    guard flow.importPhase == .counting else { return }
    flow.setImportPhase(failed ? .failed : .ready)
    rebuildImportStep()
    announce(failed ? OnboardingCopy.importTitle(.failed) : OnboardingCopy.foundAnnouncement(counts))
  }

  private func startImport() {
    if let source = services.makeBrowserDataImport() {
      presentImportHero(source)
      return
    }
    guard send(.importStarted) else { return }
    flow.setImportPhase(.importing)
    landed = []
    rebuildImportStep()
    announce(OnboardingCopy.importStartedAnnouncement)
    Task { [weak self, services] in
      let result = await services.importArcData()
      self?.importFinished(result)
    }
  }

  // MARK: Browser data import (#514)

  /// Import now: the consent, progress and result replace the step's content in place, in the Hero style. The step
  /// stays underneath, hidden; the particle field, the footer's progress and Skip setup stay.
  private func presentImportHero(_ source: any BrowserDataImportSource) {
    guard importHero == nil, let stepView = view.stepView, send(.importStarted) else { return }
    flow.setImportPhase(.importing)
    landed = []
    let hero = ImportHeroView(source: source, appearance: view.appearanceModel, compact: view.bounds.height < 700)
    hero.onAnnouncement = { [weak self] text in self?.announce(text) }
    // A confirmed Skip setup during the import finishes the run when the result shows: no Continue to press.
    hero.onPhaseChange = { [weak self] _ in self?.endImportForSkip() }
    importHero = hero
    importSource = source
    view.importHero = hero
    source.onFinish = { [weak self] outcome in self?.importFlowFinished(outcome) }
    hero.frame = view.bounds
    hero.autoresizingMask = [.width, .height]
    hero.wantsLayer = true
    view.addSubview(hero, positioned: .below, relativeTo: view.backButton)
    stepView.isHidden = true
    hero.layoutSubtreeIfNeeded()
    // The step's content and the hero's cross-fade in 200 ms, Reduce Motion or not.
    if let layer = hero.layer {
      OnboardingMotion.set { layer.opacity = 0 }
      OnboardingMotion.animate(layer, "opacity", to: Float(1), duration: 0.2)
    }
    refreshFooter(animated: true)
    view.rebuildKeyLoop()
    view.stage.show(.counts(OnboardingCountFormation(numbers: [], state: .importing(landed: []))),
                    appearance: view.appearanceModel, animated: true)
    source.start()
    hero.focusFirstControl()
  }

  /// The import flow ended (Not now, a cancelled consent, or Continue on the result): the hero leaves and the step
  /// shows its own Imported state (the first run lands on the first imported Space), Try again, or its Ready state.
  private func importFlowFinished(_ outcome: BrowserDataImportOutcome) {
    guard let hero = importHero else { return }
    importHero = nil
    importSource = nil
    view.importHero = nil
    hero.source.onChange = nil
    if let layer = hero.layer {
      OnboardingMotion.animate(layer, "opacity", to: Float(0), duration: 0.2)
    }
    schedule(0.22) { [weak hero] in hero?.removeFromSuperview() }
    if outcome.importedAnything {
      importedSpaces = outcome.importedSpaces        // none: a link's Space is not an imported one (#1140)
      landed = Set(OnboardingCounts.Kind.allCases)
      flow.setImportPhase(.imported(skipped: outcome.skippedSidebarItems, isPartial: outcome.isPartial))
      announce(OnboardingCopy.importFinishedAnnouncement)
    } else if outcome.attempted {
      flow.setImportPhase(.failed)
      announce(OnboardingCopy.importTitle(.failed))
    } else {
      flow.setImportPhase(.ready)
    }
    saveProgress()
    if importEnded() {
      finish(skipped: true)
      return
    }
    rebuildImportStep()
    // Back at the step's start: a cancel or a declined consent (#938).
    if flow.importPhase == .ready { announce(OnboardingCopy.importTitle(.ready)) }
    if case .imported = flow.importPhase {
      view.stepView?.countsView?.land(landed, reduceMotion: view.appearanceModel.reduceMotion)
    }
    view.rebuildKeyLoop()
    view.window?.makeFirstResponder(view)
  }

  private func importFinished(_ result: OnboardingImportResult) {
    switch result {
    case .imported(let skipped, let added, let isPartial):
      importedSpaces = added
      // Per-category completion is not reported by the importer: every category lands together (M4 fallback).
      landed = Set(OnboardingCounts.Kind.allCases)
      flow.setImportPhase(.imported(skipped: skipped, isPartial: isPartial))
      announce(OnboardingCopy.importFinishedAnnouncement)
    case .failed:
      flow.setImportPhase(.failed)
      announce(OnboardingCopy.importTitle(.failed))
    }
    saveProgress()
    if importEnded() {
      finish(skipped: true)
      return
    }
    rebuildImportStep()
    if case .imported = flow.importPhase { view.stepView?.countsView?.land(landed, reduceMotion: view.appearanceModel.reduceMotion) }
  }

  /// Mutates the lock (sends `.importEnded`) and returns the skip decision: true when Skip setup was confirmed during
  /// the import, so the run finishes now.
  private func importEnded() -> Bool {
    let skips = lock.skipsWhenImportEnds
    send(.importEnded)
    return skips
  }

  /// The Import step's state changed: its text crossfades (M5) while the stage keeps its shape.
  private func rebuildImportStep() {
    guard flow.step == .importData, !isFinished else { return }
    let stepView = OnboardingStepView(content: content(for: .importData), appearance: view.appearanceModel,
                                      compact: view.bounds.height < 700)
    configure(stepView)
    view.setStep(stepView, animated: true)
    stepView.showAtRest()
    stepView.isHidden = importHero != nil
    if let layer = stepView.layer {
      OnboardingMotion.set { layer.opacity = 0 }
      OnboardingMotion.animate(layer, "opacity", to: Float(1), duration: 0.2)
    }
    refreshFooter(animated: true)
    view.stage.show(formation(for: stepView), appearance: view.appearanceModel, animated: true)
    view.window?.makeFirstResponder(view)
  }

  // MARK: - Make it yours

  private var systemFlavor: ThemeFlavor { systemAppearance.flavor }

  /// The chosen theme as a window draws it, so that text shows on every color.
  private func drawn(_ theme: OnboardingTheme) -> SpaceThemeInfo {
    ThemeContrast.drawn(theme.resolvedTheme, in: ThemeContext(appearance: systemAppearance.flavor,
                                                              increaseContrast: systemAppearance.increaseContrast))
  }

  /// The look of the current step: the window's, or on Make it yours the one that belongs to the Space's color.
  private var stepAppearance: OnboardingAppearance {
    guard flow.step == .theme, let theme else { return systemAppearance }
    let drawn = drawn(theme)
    var appearance = systemAppearance
    appearance.flavor = drawn.isDark ? .dark : .light
    appearance.spaceColor = ThemeGradient.composite(base: [ThemeGradient.sample(drawn.baseColors, at: 0.5)],
                                                    overlay: drawn.overlayColors).first?.color
    return appearance
  }

  private func prepareTheme() {
    guard let window else { return }
    if options.mode == .reentry {
      if theme == nil, let space = window.currentSpace, let info = window.sidebar.space(space) {
        theme = .current(theme: info.theme, name: info.title, appearance: systemFlavor)
      }
    } else if let first = importedSpace, let info = window.sidebar.space(first) {
      if theme?.swatches.first?.isOwn != true {
        theme = .imported(theme: info.theme, name: info.title, appearance: systemFlavor)
      }
    } else if theme == nil, let created = createdSpace, let info = window.sidebar.space(created) {
      theme = .current(theme: info.theme, name: info.title, appearance: systemFlavor)   // resumed: what it was given
    } else if theme == nil || theme?.swatches.first?.isOwn == true {
      theme = .fresh(appearance: systemFlavor, placeholder: "\(ShellWindowController.newSpaceTitle) 1")
    }
    if theme == nil { theme = .fresh(appearance: systemFlavor) }
    themeOpened = theme
  }

  private func configureTheme(_ stepView: OnboardingStepView) {
    guard let theme else { return }
    stepView.title.isHidden = true                   // the name field is the headline
    stepView.nameField?.configure(name: theme.name, placeholder: theme.placeholder)
    stepView.nameField?.onChange = { [weak self] text in self?.setName(text) }
    stepView.nameField?.onRestore = { [weak self] text in self?.setName(text) }
    stepView.nameField?.onEditorChange = { [weak self] in self?.redrawIfWaiting() }
    stepView.swatches?.configure(theme)
    stepView.swatches?.onSelect = { [weak self] index in self?.selectSwatch(index) }
    stepView.segment?.setValue(theme.appearance, animated: false)
    stepView.segment?.isEnabled = theme.isAppearanceEnabled
    stepView.segment?.onChange = { [weak self] flavor in self?.setAppearance(flavor) }
    stepView.themeName?.text = theme.selectedTitle
    stepView.preview?.configure(theme: theme.resolvedTheme, name: theme.resolvedName, animated: false)
  }

  private func setName(_ text: String) {
    theme?.name = text
    guard let theme, let stepView = view.stepView else { return }
    stepView.preview?.configure(theme: theme.resolvedTheme, name: theme.resolvedName, animated: false)
  }

  private func selectSwatch(_ index: Int) {
    theme?.select(index)
    themeChanged(origin: view.stepView?.swatches.flatMap { row in
      row.swatchViews.indices.contains(index) ? row.convert(NSPoint(x: row.swatchViews[index].frame.midX,
                                                                    y: row.swatchViews[index].frame.midY), to: view)
        : nil
    })
  }

  private func setAppearance(_ flavor: ThemeFlavor) {
    guard theme?.isAppearanceEnabled == true else { return }
    theme?.appearance = flavor
    themeChanged(origin: view.stepView?.segment.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: view) })
  }

  /// M6: the preview crossfades, the swatch ring and the segmented thumb move, the wash changes and the stage
  /// re-tints from the pressed control (P6).
  private func themeChanged(origin: CGPoint?) {
    guard let theme else { return }
    let appearance = stepAppearance
    let flips = appearance.flavor != view.appearanceModel.flavor
    view.appearanceModel = appearance
    if flips { showStepContentInPlace() }              // the text changes its tone with the color behind it
    guard let stepView = view.stepView else { return }
    stepView.segment?.appearanceModel = appearance
    stepView.swatches?.configure(theme)
    stepView.segment?.setValue(theme.appearance, animated: true)
    stepView.segment?.isEnabled = theme.isAppearanceEnabled
    stepView.themeName?.text = theme.selectedTitle
    stepView.preview?.configure(theme: theme.resolvedTheme, name: theme.resolvedName, animated: true)
    view.setWash(drawn(theme), animated: true)
    let preview = stepView.preview.map { stepView.convert($0.frame, to: view) } ?? .zero
    view.stage.show(.theme(preview: preview, theme: theme.resolvedTheme, origin: origin),
                    appearance: view.appearanceModel, animated: true)
  }

  /// Leaving Make it yours forward: Continue keeps the choice, Skip restores what the step opened with. The Space is
  /// created (fresh path) or updated (import path, re-entry) now.
  private func leaveTheme(keeping: Bool) {
    guard flow.step == .theme, var chosen = theme, let window else { return }
    if !keeping, let opened = themeOpened {
      chosen.restore(opened)
      theme = chosen
    }
    let sidebar = window.sidebar
    switch (options.mode, importedSpace) {
    case (.firstRun, nil):
      if let created = createdSpace, sidebar.space(created) != nil {
        sidebar.renameSpace(created, to: chosen.resolvedName)
      } else {
        do { createdSpace = try sidebar.addSpace(title: chosen.resolvedName) } catch {
          window.onError?(.addSpace, error)
          return
        }
      }
      if let created = createdSpace { sidebar.setTheme(created, to: chosen.resolvedTheme) }
    case (.firstRun, let first?):
      if !chosen.name.trimmingCharacters(in: .whitespaces).isEmpty { sidebar.renameSpace(first, to: chosen.resolvedName) }
      if !chosen.selectedSwatch.isOwn { sidebar.pickTheme(first, chosen.resolvedTheme) }
    case (.reentry, _):
      guard let space = window.currentSpace, keeping else { return }
      if !chosen.name.trimmingCharacters(in: .whitespaces).isEmpty { sidebar.renameSpace(space, to: chosen.resolvedName) }
      if !chosen.selectedSwatch.isOwn { sidebar.pickTheme(space, chosen.resolvedTheme) }
    }
  }

  // MARK: - Default browser

  /// Asks macOS. Until the prompt closes the lock holds the step: Back, the arrows, Escape, the buttons and Skip setup
  /// wait (#879), so the answer always moves on from this step.
  private func makeDefault() {
    guard send(.promptDefault) else { return }
    showStepContentInPlace()
    refreshFooter(animated: true)
    Task { [weak self, services] in
      await services.makeDefaultBrowser()
      guard let self, self.send(.promptClosed) else { return }
      self.advance()
    }
  }

  /// Rebuilds the current step's text without the step-change motion (the prompt note). The keyboard focus goes on in
  /// the control that replaces the focused one (#1056). While a name is being composed the redraw waits: replacing the
  /// field would end the input.
  private func showStepContentInPlace() {
    redrawWaits = view.stepView?.nameField?.isComposing == true
    guard !redrawWaits else { return }
    let focus = stepFocus()
    let stepView = OnboardingStepView(content: content(for: flow.step), appearance: view.appearanceModel,
                                      compact: view.bounds.height < 700)
    configure(stepView)
    view.setStep(stepView, animated: false)
    stepView.showAtRest()
    stepView.isHidden = importHero != nil
    if let focus { restore(focus, in: stepView) }
  }

  /// The name field reported a change: the redraw that waited for a composition runs, after the field is done with that
  /// change, or goes on waiting while the text is not final.
  private func redrawIfWaiting() {
    guard redrawWaits else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.redrawWaits, !self.isFinished else { return }
      self.showStepContentInPlace()
    }
  }

  private struct StepFocus {
    var identifier: String
    var edit: SpaceNameField.Edit?
  }

  /// The step's control with the keyboard focus; nil when the focus is elsewhere.
  private func stepFocus() -> StepFocus? {
    guard let stepView = view.stepView, var control = view.window?.firstResponder as? NSView else { return nil }
    // A text field being edited is not the first responder itself: its field editor is.
    if let editor = control as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView { control = field }
    guard control.isDescendant(of: stepView) else { return nil }
    return StepFocus(identifier: control.accessibilityIdentifier(), edit: stepView.nameField?.edit)
  }

  /// Focuses the control that replaces the one in `focus`, or the whole tour when it is gone or disabled.
  private func restore(_ focus: StepFocus, in stepView: OnboardingStepView) {
    let control = stepView.keyViews.first { $0.accessibilityIdentifier() == focus.identifier && $0.acceptsFirstResponder }
    view.window?.makeFirstResponder(control ?? view)
    if control != nil, let edit = focus.edit { stepView.nameField?.resume(edit) }
  }

  // MARK: - Skip setup (6.9)

  private func askSkipSetup() {
    guard flow.showsSkipSetup, send(.askSkip) else { return }
    let responder = view.window?.firstResponder
    let answer: @MainActor (Bool) -> Void = { [weak self] confirmed in
      guard let self, self.send(.skipAnswered(confirmed: confirmed)) else { return }
      if confirmed {
        self.skipConfirmed()
      } else {
        self.returnFocus(to: responder)
      }
    }
    if let confirmSkip {
      confirmSkip(answer)
      return
    }
    guard let sheetWindow = view.window else {
      answer(false)
      return
    }
    let sheet = DialogSheet(content: DialogContent(
      title: OnboardingCopy.skipTitle, paragraphs: [.init(OnboardingCopy.skipMessage)],
      primaryTitle: OnboardingCopy.skipConfirm, cancelTitle: OnboardingCopy.cancel, defaultButton: .primary))
    sheet.onAnswer = { [weak self] response in
      self?.skipSheet = nil
      answer(response == .primary)
    }
    skipSheet = sheet
    sheet.begin(on: sheetWindow)
  }

  /// Cancelled: the focus is where it was before the question. A step drawn again meanwhile replaced that control and
  /// focused its successor, which then keeps the focus (#1056).
  private func returnFocus(to responder: NSResponder?) {
    guard let window = view.window else { return }
    if let responder, (responder as? NSView).map({ $0.window === window }) ?? true {
      window.makeFirstResponder(responder)
    } else if (window.firstResponder as? NSView)?.isDescendant(of: view) != true {
      window.makeFirstResponder(view)
    }
  }

  /// Confirmed: a theme preview is dropped; with no import a fresh "Space 1" in Dune; during an import the import
  /// finishes first (no Space is added), or at once when its result already shows (#896); after one the browser
  /// opens on the first imported Space.
  private func skipConfirmed() {
    if flow.step == .theme, let opened = themeOpened { theme = opened }
    view.setWash(nil, animated: true)
    view.appearanceModel = systemAppearance
    if lock.skipsWhenImportEnds {
      refreshFooter(animated: true)                 // Skip setup has nothing left to do
      endImportForSkip()
      return
    }
    finish(skipped: true)
  }

  /// A confirmed Skip setup waits for the browser data import: the hero is closed the way its own buttons close it,
  /// and its end (`importFlowFinished`) finishes the run. Counting or asking: nothing to wait for, so it is cancelled.
  /// The result: closed as Continue closes it, whether it showed before the answer or after. Importing: the result
  /// comes later and calls this again.
  private func endImportForSkip() {
    guard lock.skipsWhenImportEnds, let importSource else { return }
    switch importSource.state.phase {
    case .counting, .file, .consent: importSource.cancel()
    case .result: importSource.finish()
    case .progress, .dismissed: break
    }
  }

  // MARK: - Finish (M8, P9)

  /// Start browsing, a confirmed Skip setup, or Back to browsing on re-entry.
  private func finish(skipped: Bool) {
    guard let window, send(.finish) else { return }
    countTask?.cancel()
    countTimer?.invalidate()
    let signpost = ShellSignposts.signposter.beginInterval("onboarding.finish")
    services.markCompleted()                         // Help > Welcome to Arkt too (#1103)
    let landing = landingSpace(skipped: skipped, window: window)
    let reduceMotion = view.appearanceModel.reduceMotion
    view.stepView?.conceal(duration: OnboardingStepView.finishConcealDuration)
    view.concealFooter(reduceMotion: reduceMotion)
    let card = window.rootView.convert(window.rootView.card.frame, to: view)
    // The stage folds onto the card and fades on its own clock (P9); the overlay leaves once it is done and the
    // command bar is up. The fold can outlast the controller (the window lets it go once the browser shows), so the
    // overlay is captured, not the controller.
    var stageDone = false, browserShown = false
    let removeOverlay = { [view] in
      guard stageDone, browserShown else { return }
      view.removeFromSuperview()
    }
    view.stage.finish(onto: card, appearance: view.appearanceModel) {
      stageDone = true
      removeOverlay()
    }
    hideBrowser(false)
    let landsOnTab = options.mode == .firstRun && land(on: landing, window: window)
    if importedBrowserData { window.firstPage?.send(.importFinished) }   // Help > Welcome over it
    view.passesEventsThrough = true
    let reveal: CFTimeInterval = reduceMotion ? 0 : 0.65
    schedule(reveal) { [weak self] in
      // The browser shows through: the brand surface and the wash fade, the field stays for its fold.
      guard let self else { return }
      for layer in [self.view.surface, self.view.wash] as [CALayer] {
        OnboardingMotion.animate(layer, "opacity", to: Float(0), duration: reduceMotion ? 0 : 0.24)
      }
    }
    let commandBarDelay: CFTimeInterval = reduceMotion ? 0.05 : 0.9
    schedule(commandBarDelay) { [weak self] in
      guard let self else { return }
      browserShown = true
      removeOverlay()
      if self.options.mode == .firstRun, !self.webStoreOn {
        window.window?.makeFirstResponder(nil)
        window.commandBar.toggle(landsOnTab ? .currentTab(nil) : .newTab)
        self.announce(OnboardingCopy.finishedAnnouncement)
      } else {
        self.announce(OnboardingCopy.finishedReentryAnnouncement)
      }
      ShellSignposts.signposter.endInterval("onboarding.finish", signpost)
      window.onboardingDidFinish()
      self.onFinish?()
    }
  }

  private func landingSpace(skipped: Bool, window: ShellWindowController) -> SpaceID? {
    let sidebar = window.sidebar
    if let first = importedSpace { return first }
    if let created = createdSpace, sidebar.space(created) != nil { return created }
    guard options.mode == .firstRun else { return window.currentSpace }
    if let existing = sidebar.spaceOrder.first { return existing }
    // No import ran and Make it yours never created one: a fresh "Space 1" in Dune.
    do {
      let space = try sidebar.addSpace(title: "\(ShellWindowController.newSpaceTitle) 1")
      sidebar.setTheme(space, to: SpaceThemeCatalog.defaultFamily.theme(systemFlavor))
      return space
    } catch {
      window.onError?(.addSpace, error)
      return nil
    }
  }

  /// The browser on the landing Space: the first page with the steps that were skipped (#1050), without a tab. With the
  /// Web Store option on, the store as the current Today tab instead; when a link or an extension opened a tab
  /// meanwhile, a blank "New Tab". The command bar opens over all but the store. True when it added a tab.
  private func land(on space: SpaceID?, window: ShellWindowController) -> Bool {
    guard let space else { return false }
    window.sidebarController.showSpace(space)
    guard webStoreOn || window.hasOutsideTab || window.hasOpenPage else {
      flow.setDefaultBrowser(services.isDefaultBrowser())          // the real setting, whatever the prompt's answer was
      window.showFirstPage(steps: flow.skippedSteps, services: services, webStoreURL: options.webStoreURL)
      return false
    }
    let (url, title) = webStoreOn ? (options.webStoreURL, "Chrome Web Store")
      : (ShellWindowController.blankPage, "New Tab")
    do {
      let node = try window.sidebar.addTab(url: url, title: title, in: .today(space), at: 0)
      window.activate(node: node)
      return true
    } catch {
      window.onError?(.addTab, error)
      return false
    }
  }

  /// Hides the browser's views from VoiceOver and the key loop while the overlay covers them; shows them again for
  /// M8. The page stays loaded.
  private func hideBrowser(_ hide: Bool) {
    guard let root = window?.rootView else { return }
    if hide {
      browserViews = [root.sidebarContainer, root.card, root.split].map { ($0, $0.isHidden) }
      for (view, _) in browserViews { view.isHidden = true }
    } else {
      for (view, wasHidden) in browserViews { view.isHidden = wasHidden }
      browserViews = []
    }
  }

  /// What VoiceOver was told, in order, for tests.
  private(set) var announcements: [String] = []

  private func announce(_ text: String) {
    announcements.append(text)
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }

  // MARK: - System changes

  /// The window's appearance or an accessibility display option changed: the current step is drawn again at rest.
  func appearanceChanged(_ appearance: OnboardingAppearance) {
    guard !isFinished, appearance != systemAppearance else { return }
    systemAppearance = appearance
    let appearance = stepAppearance
    view.appearanceModel = appearance
    showStepContentInPlace()
    importHero?.restyle(appearance)
    view.stage.show(view.stepView.map(formation(for:)) ?? .none, appearance: appearance, animated: false)
    view.setWash(flow.step == .theme ? theme.map(drawn) : nil, animated: false)
    refreshFooter(animated: false)
  }

  /// A resize moves the step's views: the stage's shape follows them. The stage draws a tip with the current keys, so
  /// a tip whose keys changed while it was on screen gets its text again too (#1053). Both then wait for the next main
  /// loop turn: this runs inside the view's layout, which must not replace the step.
  private func relayout() {
    guard !isFinished, let stepView = view.stepView else { return }
    guard showsOldKeys(stepView) else {
      fitStage()
      return
    }
    DispatchQueue.main.async { [weak self] in
      // A step that replaced this one meanwhile has the current keys and size.
      guard let self, !self.isFinished, self.view.stepView === stepView else { return }
      if self.showsOldKeys(stepView) { self.showStepContentInPlace() }
      self.fitStage()
    }
  }

  private func showsOldKeys(_ stepView: OnboardingStepView) -> Bool {
    guard case .tour = flow.step else { return false }
    let current = content(for: flow.step)
    return stepView.content.lede != current.lede || stepView.content.stageLabel != current.stageLabel
  }

  private func fitStage() {
    guard let stepView = view.stepView else { return }
    stepView.layoutSubtreeIfNeeded()
    view.stage.show(formation(for: stepView), appearance: view.appearanceModel, animated: false)
  }

  /// Occluded, miniaturized or hidden: the stage draws no frames.
  func windowVisibilityChanged(_ visible: Bool) {
    view.stage.setVisible(visible)
  }

  // MARK: - Test seams

  /// Presses the step's primary button as Return would.
  public func performPrimary() { primary() }
  /// Runs the step's secondary action as Escape would.
  public func performEscape() { handle(.escape) }
  public func performBack() { back() }
  public func performRight() { handle(.right) }
}
