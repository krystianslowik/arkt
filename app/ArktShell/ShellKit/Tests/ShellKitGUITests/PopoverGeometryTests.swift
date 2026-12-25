import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Where the popovers of a real window stand (#1197, design/look-2027, group 2): the tail at the middle of the control,
/// the panel clear of it, and one left edge for headings, icons and section titles.
@MainActor
final class PopoverGeometryTests: XCTestCase {
  private var engine: InMemoryEngine!
  private var controller: ShellWindowController!
  private var center: DownloadsCenter!
  private var folder: URL!

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    folder = FileManager.default.temporaryDirectory.appending(path: "arkt-popover-geometry-\(UUID().uuidString)")
  }

  override func tearDown() async throws {
    close()
    try? FileManager.default.removeItem(at: folder)
  }

  private func open(sidebarWidth: CGFloat, rightToLeft: Bool) throws {
    engine = InMemoryEngine(downloadFolder: folder)
    controller = ShellWindowController(engine: engine, sidebar: StubSidebar.sample())
    let window = try XCTUnwrap(controller.window)
    window.setFrame(NSRect(x: 100, y: 100, width: 1000, height: 700), display: false)
    controller.rootView.sidebarWidth = sidebarWidth
    center = try XCTUnwrap(DownloadsCenter(engine: engine, settings: AppSettings.ephemeral()))
    center.announce = { _ in }
    center.primaryWindow = { [weak controller] in controller }
    center.attach(to: controller)
    controller.showWindow(nil)
    if rightToLeft { mirror(try XCTUnwrap(window.contentView)) }
    controller.rootView.layoutSubtreeIfNeeded()
    controller.pageInfo.deniedInMacOS = { [:] }
  }

  private func mirror(_ view: NSView) {
    view.userInterfaceLayoutDirection = .rightToLeft
    view.needsLayout = true
    view.subviews.forEach(mirror)
  }

  private func close() {
    center?.library.window?.close()
    controller?.close()
    center = nil
    controller = nil
    engine = nil
  }

  /// Shows each popover in turn and hands over its shell and its control's rectangle in the window.
  private func forEachPopover(_ check: (String, PopoverPanel, NSView, NSRect) throws -> Void) throws {
    let tab = try XCTUnwrap(controller.currentTab)
    engine.navigate(tab, to: try XCTUnwrap(URL(string: "https://example.com/")))
    engine.finishLoad(tab, title: "Page")
    let bar = controller.urlBar
    bar.onPressSiteGlyph?()
    let glyph = bar.convert(bar.siteGlyph.frame, to: nil), field = bar.convert(bar.bounds, to: nil)
    try check("page info", try XCTUnwrap(controller.pageInfo.shell), try XCTUnwrap(controller.pageInfo.contentView),
              NSRect(x: glyph.minX, y: field.minY, width: glyph.width, height: field.height))
    controller.pageInfo.hide(keyboard: true)

    engine.setExtensionActions(["a", "b"].map {
      ExtensionAction(id: $0, name: $0, iconPNG: nil, isPinned: $0 == "a", siteAccess: .onThisSite)
    }, in: try XCTUnwrap(controller.engineWindow))
    let extensions = try XCTUnwrap(controller.extensionsPanel), puzzle = try XCTUnwrap(controller.extensionsButton)
    puzzle.performClick(nil)
    try check("extensions", try XCTUnwrap(extensions.shell), try XCTUnwrap(extensions.contentView),
              puzzle.convert(puzzle.bounds, to: nil))
    extensions.hide(keyboard: true)

    // Shown before the window has laid out the button the first download brings in.
    let id = engine.beginDownload(url: try XCTUnwrap(URL(string: "https://files.example/a")), filename: "a.bin",
                                  totalBytes: 1_000)
    engine.deliverDownloadBytes(id, 400)
    let downloads = try XCTUnwrap(center.popover(of: controller))
    downloads.show(takesKey: false)
    controller.rootView.layoutSubtreeIfNeeded()
    let button = try XCTUnwrap(controller.sidebarController.view.libraryButton)
    try check("downloads", try XCTUnwrap(downloads.shell), try XCTUnwrap(downloads.contentView),
              button.convert(button.bounds, to: nil))
    downloads.hide(keyboard: true)
  }

  func testEveryTailPointsAtTheMiddleOfItsControlAndNoPanelCoversIt() throws {
    let metrics = ShellMetrics.standard
    for width in [metrics.sidebarMinWidth, metrics.sidebarDefaultWidth, metrics.sidebarMaxWidth] {
      for rightToLeft in [false, true] {
        try open(sidebarWidth: width, rightToLeft: rightToLeft)
        let window = try XCTUnwrap(controller.window)
        try forEachPopover { name, shell, _, control in
          let what = "\(name), sidebar \(width), right to left \(rightToLeft)"
          let placement = try XCTUnwrap(shell.placement, what), target = window.convertToScreen(control)
          let nearest = window.frame.minX + PopoverMetrics.windowMargin + PopoverMetrics.tailInset
          XCTAssertEqual(placement.body.minX + placement.tail.offset, max(target.midX, nearest), accuracy: 0.5, what)
          XCTAssertFalse(placement.body.intersects(target), "\(what): the panel covers its control")
          XCTAssertTrue(window.frame.contains(shell.panel.frame), "\(what): inside the window")
        }
        close()
      }
    }
  }

  /// Each popover keeps its tail on its control when the window changes its size under it.
  func testEveryTailStaysOnItsControlThroughAResize() throws {
    try open(sidebarWidth: ShellMetrics.standard.sidebarDefaultWidth, rightToLeft: false)
    let window = try XCTUnwrap(controller.window), frame = window.frame
    try forEachPopover { name, shell, _, control in
      let before = shell.bodyFrame
      let gap = CGPoint(x: control.midX, y: name == "page info" ? frame.height - control.minY : control.maxY)
      for size in [NSSize(width: 900, height: 560), frame.size] {
        window.setFrame(NSRect(origin: NSPoint(x: frame.minX, y: frame.maxY - size.height), size: size), display: true)
        window.contentView?.layoutSubtreeIfNeeded()
        let placement = try XCTUnwrap(shell.placement, name)
        XCTAssertEqual(shell.panel.frame, placement.tail.frame(around: placement.body, flipped: false), name)
        let middle = max(gap.x, PopoverMetrics.windowMargin + PopoverMetrics.tailInset)
        XCTAssertEqual(placement.body.minX + placement.tail.offset, window.frame.minX + middle, accuracy: 0.5, name)
        let edge = name == "page info" ? window.frame.maxY - gap.y - placement.body.maxY
          : placement.body.minY - window.frame.minY - gap.y
        XCTAssertEqual(edge, PopoverMetrics.distance, accuracy: 0.5, "\(name) at \(size)")
      }
      XCTAssertEqual(shell.bodyFrame, before, "\(name): back where it was")
    }
  }

  private func assertOneLeftEdge(_ name: String, _ content: NSView) {
    var found = 0
    func walk(_ view: NSView) {
      guard !view.isHidden else { return }
      var start: CGFloat?
      if let label = view as? NSTextField, !label.stringValue.isEmpty, !label.isEditable {
        start = label.convert(label.bounds, to: content).minX + DialogSheetView.labelTextInset
      } else if view is NSImageView || view is DownloadTileView {
        start = view.convert(view.bounds, to: content).minX
      }
      if let start, start < 40 {
        found += 1
        let what = "\(name): \((view as? NSTextField)?.stringValue ?? "\(type(of: view))")"
        XCTAssertEqual(start, PopoverMetrics.textInset, what)
      }
      view.subviews.forEach(walk)
    }
    walk(content)
    XCTAssertGreaterThan(found, 1, name)
  }

  /// The two popovers inside the window keep the same edge.
  func testEditPinAndTheThemeCreatorShareTheLeftEdge() throws {
    try open(sidebarWidth: ShellMetrics.standard.sidebarDefaultWidth, rightToLeft: false)
    let sidebar = controller.sidebarController, space = try XCTUnwrap(sidebar.currentSpace)
    let pin = try XCTUnwrap(sidebar.source.children(of: .pinned(space)).first)
    XCTAssertTrue(sidebar.openEditPin(node: pin, focus: .name, currentPage: nil))
    let edit = try XCTUnwrap(sidebar.editPin?.view)
    edit.layoutSubtreeIfNeeded()
    assertOneLeftEdge("Edit Pin", edit)
    sidebar.editPin?.close(animated: false)
    sidebar.openThemeCreator(for: space)
    let theme = try XCTUnwrap(sidebar.themeCreator?.view)
    theme.layoutSubtreeIfNeeded()
    assertOneLeftEdge("the theme creator", theme)
    sidebar.closeThemeCreator(animated: false)
  }

  /// What starts near the panel's left edge starts exactly on the text edge, a label by its text.
  func testHeadingsIconsAndSectionTitlesShareOneLeftEdge() throws {
    try open(sidebarWidth: ShellMetrics.standard.sidebarDefaultWidth, rightToLeft: false)
    try forEachPopover { name, shell, content, _ in
      shell.panel.contentView?.layoutSubtreeIfNeeded()
      assertOneLeftEdge(name, content)
      for row in (content as? ExtensionsPanelView)?.model.pinned.compactMap({ (content as? ExtensionsPanelView)?
        .row(for: $0.id) }) ?? [] {
        let icon = row.nameLabel.convert(row.nameLabel.bounds, to: content).minX - 10 - ExtensionsPanelMetrics.iconSize
        XCTAssertEqual(icon, PopoverMetrics.textInset, "the extension's icon")
      }
      for row in (content as? DownloadsPopoverView)?.rows.values.map({ $0 }) ?? [] {
        XCTAssertEqual(row.bar.frame.minX, row.nameField.frame.minX + DialogSheetView.labelTextInset,
                       "the progress bar under the text")
      }
    }
  }
}
