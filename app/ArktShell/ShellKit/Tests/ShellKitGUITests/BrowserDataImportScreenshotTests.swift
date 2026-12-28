import AppKit
import EngineAPITestSupport
import Metal
import XCTest
import simd
@testable import ShellUI

/// The import's result with its Archive row (#1020), as the sheet and as the first run shows it, in light and dark:
/// typical counts, the longest ones and an archive that could not be read. Skipped unless `ARKT_IMPORT_SHOTS_DIR` names a folder; writes
/// `import-<sheet|hero>-<typical|worst|unreadable>-<light|dark>.png` there. Synthetic counts only.
@MainActor
final class BrowserDataImportScreenshotTests: XCTestCase {
  private final class Source: BrowserDataImportSource {
    let state: BrowserDataImportState
    var onChange: (@MainActor () -> Void)?
    var onFinish: (@MainActor (BrowserDataImportOutcome) -> Void)?

    init(_ state: BrowserDataImportState) { self.state = state }

    func start() {}
    func setSelected(_ kind: BrowserDataKind, _ isOn: Bool) {}
    func beginImport() {}
    func cancel() {}
    func retry() {}
    func finish() {}
  }

  private enum Shot: String, CaseIterable { case typical, worst, unreadable }

  private static func state(_ shot: Shot) -> BrowserDataImportState {
    let worst = shot == .worst
    var rows: [BrowserDataKind: BrowserDataRowStatus] = worst
      ? [.spacesAndTabs: .imported(count: 9_999_999, failed: 9_999_999),
         .archive: .imported(count: 9_999_999, failed: 9_999_999),
         .history: .imported(count: 9_999_999, failed: 9_999_999, tooOld: 9_999_999),
         .extensions: .imported(count: 14, failed: 2), .cookies: .notImported(.keychainDenied),
         .passwords: .notImported(.keychainDenied)]
      : [.spacesAndTabs: .imported(count: 213, failed: 1), .archive: .imported(count: 1_204, failed: 3),
         .history: .imported(count: 48_210, failed: 0), .extensions: .imported(count: 14, failed: 0),
         .cookies: .imported(count: 3_904, failed: 0), .passwords: .imported(count: 312, failed: 0)]
    if shot == .unreadable { rows[.archive] = .notImported(.unreadable) }
    return BrowserDataImportState(
      phase: .result, counts: BrowserDataCounts(items: [:], spaces: worst ? 9_999_999 : 4),
      selection: Set(rows.keys), rows: rows, result: BrowserDataImportResult(canRetry: worst),
      locale: Locale(identifier: "en_US"))
  }

  func testImportResultShots() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_IMPORT_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_IMPORT_SHOTS_DIR to write the import result screenshots")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    for dark in [false, true] {
      let look = NSAppearance(named: dark ? .darkAqua : .aqua)
      for shot in Shot.allCases {
        let name = "\(shot.rawValue)-\(dark ? "dark" : "light")"
        let sheet = BrowserDataImportSheet(source: Source(Self.state(shot)), reduceMotion: true)
        let window = try XCTUnwrap(sheet.window)
        window.appearance = look
        try save(window, to: folder.appendingPathComponent("import-sheet-\(name).png"))

        let appearance = OnboardingAppearance(flavor: dark ? .dark : .light, reduceMotion: true)
        let hero = ImportHeroView(source: Source(Self.state(shot)), appearance: appearance, compact: false)
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 860), styleMask: [.titled],
                            backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.appearance = look
        host.backgroundColor = dark ? NSColor(white: 0.1, alpha: 1) : NSColor(white: 0.97, alpha: 1)
        host.contentView = hero
        try save(host, to: folder.appendingPathComponent("import-hero-\(name).png"))
      }
    }
  }

  private enum SourceShot: String, CaseIterable {
    case counting, found, problems, safari, wrongfile, result
  }

  /// The From list and what it leads to (#654). The icons are plain symbols: no picture shows another maker's logo.
  private static func state(_ shot: SourceShot) -> BrowserDataImportState {
    let chrome = BrowserDataSource(id: "a", title: "Google Chrome, Work")
    let safari = BrowserDataSource(id: "b", title: "Safari", kind: .safari)
    var state = BrowserDataImportState(
      phase: .consent, counts: BrowserDataCounts(items: [.history: 18_400]), selection: [.history],
      locale: Locale(identifier: "en_US"))
    state.kinds = [.history]
    state.sources = [chrome, safari]
    state.sourceID = chrome.id
    switch shot {
    case .counting: state.isReading = true
    case .found: break
    case .problems:
      state.counts.items[.history] = nil
      state.notes[.history] = .quitBrowser("Google Chrome")
    case .safari, .wrongfile:
      state.sourceID = safari.id
      state.phase = .file
      state.file = BrowserDataFileStep(kind: .safari, offersBookmarks: false)
      if shot == .wrongfile { state.file?.problem = .wrongFile }
    case .result:
      state.phase = .result
      state.rows = [.history: .imported(count: 18_400, failed: 0)]
    }
    return state
  }

  func testImportSourceShots() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_IMPORT_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_IMPORT_SHOTS_DIR to write the screenshots of the From list")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let find = ImportSourceIcon.find
    defer { ImportSourceIcon.find = find }
    ImportSourceIcon.find = { _ in nil }
    for dark in [false, true] {
      let look = NSAppearance(named: dark ? .darkAqua : .aqua)
      for shot in SourceShot.allCases {
        let name = "\(shot.rawValue)-\(dark ? "dark" : "light")"
        let sheet = BrowserDataImportSheet(source: Source(Self.state(shot)), reduceMotion: true)
        let window = try XCTUnwrap(sheet.window)
        window.appearance = look
        try save(window, to: folder.appendingPathComponent("source-sheet-\(name).png"))
      }
    }
  }

  /// The first run in its whole window (#654): the Import step with and without numbers, then the consent and
  /// Safari's step after the click on Import.
  func testFirstRunShots() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_IMPORT_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_IMPORT_SHOTS_DIR to write the screenshots of the first run")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let find = ImportSourceIcon.find
    defer { ImportSourceIcon.find = find }
    ImportSourceIcon.find = { _ in nil }
    let named = OnboardingCounts(browser: "Google Chrome")
    let shots: [(name: String, counts: OnboardingCounts, source: SourceShot?, height: CGFloat)] = [
      ("first-run-named", named, nil, 720), ("first-run-named-low", named, nil, 680),
      ("first-run-counts", OnboardingCounts(bookmarks: nil, visits: 18_400), nil, 720),
      ("source-hero-found", named, .found, 720), ("source-hero-safari", named, .safari, 720),
      ("source-hero-safari-low", named, .safari, 680),
    ]
    for shot in shots {
      for dark in [false, true] {
        let sidebar = StubSidebar()
        let controller = ShellWindowController(engine: InMemoryEngine(), sidebar: sidebar)
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setFrame(NSRect(x: 80, y: 80, width: 1120, height: shot.height), display: true)
        controller.showWindow(nil)
        let services = FakeOnboardingServices(sidebar: sidebar, arcFound: true)
        services.countsToSend = [shot.counts]
        if let source = shot.source { services.makeImportSource = { Source(Self.state(source)) } }
        let stage = try XCTUnwrap(StillParticleStage())
        let run = controller.presentOnboarding(
          services: services, options: .init(mode: .firstRun, includesExtensions: true), stage: stage)
        pump { run.flow.conditions.arc == .found }
        run.performPrimary()                                              // Get started
        pump { run.flow.importPhase == .ready }
        if shot.source != nil { run.performPrimary() }                    // Import
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))          // the step's words have come in
        let frame = try XCTUnwrap(window.contentView?.superview)
        let rep = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
          .write(to: folder.appendingPathComponent("\(shot.name)-\(dark ? "dark" : "light").png"))
        controller.close()
      }
    }
  }

  private func pump(_ condition: () -> Bool) {
    for _ in 0..<500 where !condition() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    XCTAssertTrue(condition())
  }

  private func save(_ window: NSWindow, to file: URL) throws {
    let view = try XCTUnwrap(window.contentView)
    window.orderFront(nil)
    defer { window.close() }
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    if let context = NSGraphicsContext(bitmapImageRep: rep) {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = context
      window.backgroundColor.setFill()
      view.bounds.fill()
      NSGraphicsContext.restoreGraphicsState()
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
  }
}

/// The particle field at rest, for pictures: a view can't be captured with Metal in it, so this one draws the motes
/// where the real field's own kernel puts them.
@MainActor
private final class StillParticleStage: OnboardingStage {
  private final class Field: NSView {
    var motes: [ParticleState] = []
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
      for mote in motes {
        let size = CGFloat(mote.sizeSeed.x)
        NSColor(srgbRed: CGFloat(mote.color.x), green: CGFloat(mote.color.y), blue: CGFloat(mote.color.z),
                alpha: CGFloat(mote.color.w)).setFill()
        NSBezierPath(ovalIn: NSRect(x: CGFloat(mote.positionVelocity.x) - size / 2,
                                    y: CGFloat(mote.positionVelocity.y) - size / 2, width: size, height: size)).fill()
      }
    }
  }

  private let field = Field()
  private let device: any MTLDevice
  var view: NSView { field }
  var drawsCounts: Bool { true }

  init?() {
    guard let device = MTLCreateSystemDefaultDevice() else { return nil }
    self.device = device
  }

  func show(_ formation: OnboardingFormation, appearance: OnboardingAppearance, animated: Bool) {
    let size = SIMD2(Float(max(1, field.bounds.width)), Float(max(1, field.bounds.height)))
    let dark = appearance.flavor == .dark
    let ink = dark ? ParticleColors.porcelain : ParticleColors.graphite
    guard let renderer = ParticleRenderer(device: device, tier: .full, size: size, ink: ink) else { return }
    let input = ParticleFormationBuilder.Input(size: size, count: renderer.count, now: 0, epoch: 1, dark: dark,
                                               mark: MetalOnboardingStage.markSamples)
    renderer.upload(ParticleFormationBuilder(input: input).build(formation))
    for step in 1...360 {                                                 // 3 s at 120 Hz: settled
      renderer.stepForTest(uniforms: ParticleUniforms(
        time: SIMD4(Float(step) / 120, 1.0 / 120, 2, 0), view: SIMD4(size.x, size.y, 2, 1),
        config: SIMD4(Float(renderer.count), 3.4, 3.2, 0)))
    }
    field.motes = renderer.readStates()
    field.needsDisplay = true
  }

  func finish(onto card: CGRect, appearance: OnboardingAppearance, completion: @escaping @MainActor () -> Void) {
    completion()
  }
  func setVisible(_ visible: Bool) {}
}
