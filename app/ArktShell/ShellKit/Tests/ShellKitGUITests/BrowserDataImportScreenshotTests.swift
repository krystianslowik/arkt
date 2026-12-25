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
