import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Pictures of the Library window on its board of Spaces (#635), light and dark at 2x, in the states of
/// design/library-spaces. Skipped unless `ARKT_SPACES_SHOTS_DIR` names a folder. Drawn from the window's own layers
/// with synthetic tabs; nothing is captured from the screen.
@MainActor
final class SpacesScreenshotTests: XCTestCase {
  private var folder: URL!
  private var library: LibraryWindowController?

  override func setUp() async throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_SPACES_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_SPACES_SHOTS_DIR to write the pictures of the board")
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

  func testShots() throws {
    for flavor in [ThemeFlavor.light, .dark] {
      try shot("default", flavor)
      try shot("drag", flavor) { section, ids in
        section.beginDrag(of: [ids.today])
        _ = section.column(of: ids.empty)?.drag(to: NSPoint(x: 70, y: 70))
      }
      try shot("drag-between", flavor) { section, ids in
        section.beginDrag(of: [ids.today])
        guard let column = section.column(of: ids.home) else { return }
        let rect = column.table.rect(ofRow: 3)
        _ = column.drag(to: column.convert(NSPoint(x: 60, y: rect.minY + 2), from: column.table))
      }
      try shot("done", flavor) { section, ids in section.move([ids.today], toSpace: ids.empty) }
      try shot("folder", flavor) { section, ids in
        section.setFolder(ids.folder, open: true)
        section.column(of: ids.work)?.select([ids.folder])
      }
      try shot("search", flavor) { section, _ in section.setSearchText("trail") }
      try shot("worst", flavor, more: true)
      try shot("small", flavor, size: NSSize(width: 640, height: 420), more: true)
    }
  }

  private struct IDs { var work, home, empty: SpaceID; var folder, today: NodeID }

  private func shot(_ name: String, _ flavor: ThemeFlavor, size: NSSize = NSSize(width: 800, height: 540),
                    more: Bool = false, _ change: (SpacesSectionController, IDs) -> Void = { _, _ in }) throws {
    let source = StubSidebar()
    let families = SpaceThemeCatalog.families
    func space(_ title: String, _ index: Int) -> SpaceID {
      let id = source.addSpace(title: title)
      source.setTheme(id, to: families[index % families.count].theme(flavor))
      return id
    }
    @discardableResult func tab(_ title: String, _ host: String, _ location: SidebarLocation) -> NodeID {
      source.addTab(url: URL(string: "https://\(host).example/")!, title: title, in: location)
    }
    let work = space("Work", 0), home = space("Home", 1), empty = space("Reading", 2)
    let travel = space(more ? "Travel and everything to plan for it" : "Travel", 3)
    tab("Release tracker", "tracker", .pinned(work))
    let folder = source.addFolder(title: "Field guides", in: .pinned(work))
    tab("North ridge trail", "fieldguide", .folder(folder))
    tab("River trail", "fieldguide", .folder(folder))
    let today = tab("Glossary of terms", "notes", .today(work))
    tab("Build results for the week", "builds", .today(work))
    let split = source.addSplit(in: .today(work))
    tab("Map", "map", .split(split))
    tab("Trail notes", "notes", .split(split))
    tab("Recipes", "kitchen", .pinned(home))
    tab("Garden plan", "garden", .today(home))
    tab("Weather", "weather", .today(home))
    tab("Night trains", "rail", .today(travel))
    if more {
      for index in 1...14 { tab("Place to stay \(index), with a long name", "stay\(index)", .today(travel)) }
      tab("Scales", "music", .today(space("Music", 4)))
      tab("Budget", "sums", .pinned(space("Money", 5)))
    }
    let settings = AppSettings.ephemeral()
    settings.libraryLastSection = .spaces
    let section = SpacesSectionController(source: source, mover: SpacesMover(source: source) { [] })
    section.announce = { _ in }
    section.reduceMotion = { true }
    section.board.toastView.reduceMotion = { true }
    let library = LibraryWindowController(model: DownloadsModel(engine: InMemoryEngine(), settings: settings),
                                          settings: settings,
                                          archive: ArchiveSectionController(dataSource: ArchiveRowsStub(count: 0)),
                                          spaces: section)
    self.library?.window?.close()
    self.library = library
    let window = try XCTUnwrap(library.window), content = try XCTUnwrap(window.contentView)
    window.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    window.setContentSize(size)
    library.show(section: .spaces)
    content.layoutSubtreeIfNeeded()
    change(section, IDs(work: work, home: home, empty: empty, folder: folder, today: today))
    content.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()

    let layer = try XCTUnwrap(content.superview?.layer ?? content.layer), scale: CGFloat = 2
    let colors = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(CGContext(
      data: nil, width: Int(layer.bounds.width * scale), height: Int(layer.bounds.height * scale), bitsPerComponent: 8,
      bytesPerRow: 0, space: colors,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.scaleBy(x: scale, y: scale)
    if layer.contentsAreFlipped() {
      context.translateBy(x: 0, y: layer.bounds.height)
      context.scaleBy(x: 1, y: -1)
    }
    layer.render(in: context)
    let drawn = try XCTUnwrap(context.makeImage())
    let png = try XCTUnwrap(NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:]))
    let suffix = flavor == .dark ? "dark" : "light"
    try png.write(to: self.folder.appendingPathComponent("library-spaces-\(name)-\(suffix).png"))
  }
}
