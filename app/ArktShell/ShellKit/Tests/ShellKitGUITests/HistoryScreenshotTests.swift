import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Pictures of the Library window on its History (#631), light and dark at 2x, in the states of design/library-history.
/// Skipped unless `ARKT_HISTORY_SHOTS_DIR` names a folder. Drawn from the window's own layers with synthetic pages;
/// nothing is captured from the screen.
@MainActor
final class HistoryScreenshotTests: XCTestCase {
  private var folder: URL!
  private var library: LibraryWindowController?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_HISTORY_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_HISTORY_SHOTS_DIR to write the pictures of the History")
    }
    folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    library?.window?.close()
    library = nil
  }

  func testShots() async throws {
    for flavor in [ThemeFlavor.light, .dark] {
      try await shot("default", flavor) { $0.tableView.selectRowIndexes([2], byExtendingSelection: false) }
      try await shot("search", flavor) {
        $0.setSearchText("lichen")
        await $0.pendingLoad?.value
        $0.tableView.selectRowIndexes([1], byExtendingSelection: false)
      }
      try await shot("delete-day", flavor) { ($0.tableView as? ArchiveTableView)?.hover(0) }
      try await shot("delete-day-sheet", flavor, extra: { section in
        guard case .day(let day)? = section.entries.first else { return nil }
        section.askToDelete(day)
        await section.pendingCount?.value
        let sheet = section.window?.attachedSheet
        sheet?.contentView?.layoutSubtreeIfNeeded()
        sheet?.displayIfNeeded()
        return sheet
      }) { ($0.tableView as? ArchiveTableView)?.hover(0) }
      try await shot("several", flavor) { $0.tableView.selectRowIndexes([1, 2, 3], byExtendingSelection: false) }
      try await shot("empty", flavor, pages: 0)
      try await shot("no-results", flavor) {
        $0.setSearchText("glacier")
        await $0.pendingLoad?.value
      }
      try await shot("failed", flavor, fails: true)
      try await shot("worst", flavor, pages: 12_000) { $0.tableView.selectRowIndexes([1], byExtendingSelection: false) }
      try await shot("small", flavor, size: NSSize(width: 640, height: 420), pages: 40) {
        $0.tableView.selectRowIndexes([1], byExtendingSelection: false)
      }
    }
  }

  private static let titles: [(title: String, host: String)] = [
    ("Field guide to lichens: crustose, foliose and fruticose forms", "fieldguide.example"),
    ("Pull request 4821: rework the sidebar outline diffing for very large Spaces and folders", "code.example"),
    ("Search results for lichen identification key", "search.example"),
    ("Release checklist", "docs.example"), ("", "localhost:5173"),
    ("Weekend recipes: sourdough, starter ratios and a long autolyse", "kitchen.example"),
    ("Trail map, north ridge", "maps.example"), ("Quarterly report, final draft (shared)", "docs.example"),
  ]

  private func shot(_ name: String, _ flavor: ThemeFlavor, size: NSSize = NSSize(width: 800, height: 540),
                    pages: Int = 14, fails: Bool = false,
                    extra: ((HistorySectionController) async throws -> NSWindow?)? = nil,
                    _ change: (HistorySectionController) async -> Void = { _ in }) async throws {
    let memory = MemoryBrowsingHistory()
    memory.calendar = .sample
    let now = ArchiveRow.sampleNow
    let step = pages > 1_000 ? 40.0 : 6_600
    let long = "Pneumonoultramicroscopicsilicovolcanoconiosis".repeated(4)
    memory.record((0..<pages).compactMap { index -> ImportedVisitRecord? in
      let page = Self.titles[index % Self.titles.count]
      let isWorst = pages > 1_000 && index % 3 == 1
      let host = isWorst ? "xn--80ak6aa92e.example" : page.host
      let scheme = host.hasPrefix("localhost") ? "http" : "https"
      return ImportedVisitRecord(url: "\(scheme)://\(host)/\(index)", title: isWorst ? long : page.title,
                                 time: now.addingTimeInterval(-Double(index) * step), transition: 0)
    })
    memory.isUnavailable = fails
    let settings = AppSettings.ephemeral()
    settings.libraryLastSection = .history
    let section = HistorySectionController(history: memory)
    section.now = { now }
    section.calendar = { .sample }
    section.searchDebounce = .zero
    section.reduceMotion = { true }
    section.toastView.reduceMotion = { true }
    section.announce = { _, _ in }
    section.clearBrowsingData = { _ in }
    let library = LibraryWindowController(
      model: DownloadsModel(engine: InMemoryEngine(), settings: settings), settings: settings,
      archive: ArchiveSectionController(dataSource: ArchiveRowsStub(count: 0)),
      spaces: SpacesSectionController(source: StubSidebar(), mover: SpacesMover(source: StubSidebar()) { [] }),
      history: section)
    self.library?.window?.close()
    self.library = library
    let window = try XCTUnwrap(library.window), content = try XCTUnwrap(window.contentView)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.setContentSize(size)
    library.show(section: .history)
    await section.pendingLoad?.value
    content.layoutSubtreeIfNeeded()
    await change(section)
    content.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()

    var parts = [(try image(of: window), NSPoint.zero)]
    if let extra = try await extra?(section) {
      let origin = extra.frame.origin
      parts.append((try image(of: extra), NSPoint(x: origin.x - window.frame.minX, y: origin.y - window.frame.minY)))
    }
    let drawn = try joined(parts)
    let png = try XCTUnwrap(NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:]))
    let suffix = flavor == .dark ? "dark" : "light"
    try png.write(to: self.folder.appendingPathComponent("library-history-\(name)-\(suffix).png"))
    if let sheet = window.attachedSheet { window.endSheet(sheet) }
  }

  /// A window as its layers draw it, at 2x.
  private func image(of window: NSWindow) throws -> CGImage {
    let content = try XCTUnwrap(window.contentView)
    let layer = try XCTUnwrap(content.superview?.layer ?? content.layer), scale: CGFloat = 2
    let context = try self.context(layer.bounds.size)
    context.scaleBy(x: scale, y: scale)
    if layer.contentsAreFlipped() {
      context.translateBy(x: 0, y: layer.bounds.height)
      context.scaleBy(x: 1, y: -1)
    }
    layer.render(in: context)
    return try XCTUnwrap(context.makeImage())
  }

  private func context(_ size: CGSize) throws -> CGContext {
    let colors = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    return try XCTUnwrap(CGContext(
      data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
      space: colors, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  }

  /// The first picture with the others on it, each at its place in points from the lower left corner.
  private func joined(_ parts: [(image: CGImage, origin: NSPoint)]) throws -> CGImage {
    guard let first = parts.first, parts.count > 1 else { return try XCTUnwrap(parts.first?.image) }
    let context = try self.context(CGSize(width: first.image.width / 2, height: first.image.height / 2))
    for part in parts {
      if part.origin != .zero { context.setShadow(offset: CGSize(width: 0, height: -8), blur: 40) }
      context.draw(part.image, in: CGRect(x: part.origin.x * 2, y: part.origin.y * 2, width: CGFloat(part.image.width),
                                          height: CGFloat(part.image.height)))
    }
    return try XCTUnwrap(context.makeImage())
  }
}

private extension String {
  func repeated(_ count: Int) -> String { String(repeating: self, count: count) }
}
