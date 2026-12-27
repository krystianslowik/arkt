import AppKit
import XCTest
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
        guard [.found, .safari].contains(shot) else { continue }
        let hero = ImportHeroView(source: Source(Self.state(shot)),
                                  appearance: OnboardingAppearance(flavor: dark ? .dark : .light, reduceMotion: true),
                                  compact: false)
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled],
                            backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.appearance = look
        host.backgroundColor = dark ? NSColor(white: 0.1, alpha: 1) : NSColor(white: 0.97, alpha: 1)
        host.contentView = hero
        try save(host, to: folder.appendingPathComponent("source-hero-\(name).png"))
      }
    }
  }

  /// The first run's Import step with what a browser without Spaces has (#654).
  func testFirstRunCountShots() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_IMPORT_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_IMPORT_SHOTS_DIR to write the screenshots of the first run's counts")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let shots = [("counts", OnboardingCounts(bookmarks: nil, visits: 18_400)),
                 ("named", OnboardingCounts(browser: "Google Chrome"))]
    for (name, counts) in shots { for dark in [false, true] {
      let look = NSAppearance(named: dark ? .darkAqua : .aqua)
      let appearance = OnboardingAppearance(flavor: dark ? .dark : .light, reduceMotion: true)
      let step = OnboardingStepView(
        content: .init(step: .importData, eyebrow: OnboardingCopy.importEyebrow(.ready, mode: .firstRun),
                       title: OnboardingCopy.importTitle(.ready), titleRole: .importTitle,
                       lede: OnboardingCopy.importNote(.ready, mode: .firstRun, browser: counts.browser),
                       ledeRole: .note, extra: .counts,
                       secondary: .init(title: OnboardingCopy.startFresh, identifier: "secondary"),
                       primary: .init(title: OnboardingCopy.importButton, identifier: "primary")),
        appearance: appearance, compact: false)
      step.countsView?.update(counts, state: .ready, failed: false)
      let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled],
                          backing: .buffered, defer: true)
      host.isReleasedWhenClosed = false
      host.appearance = look
      host.backgroundColor = dark ? NSColor(white: 0.1, alpha: 1) : NSColor(white: 0.97, alpha: 1)
      host.contentView = step
      try save(host, to: folder.appendingPathComponent("first-run-\(name)-\(dark ? "dark" : "light").png"))
    } }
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
