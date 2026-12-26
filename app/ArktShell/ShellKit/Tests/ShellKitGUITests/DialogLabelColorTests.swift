import AppKit
import EngineAPI
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// The text AppKit draws in the sidebar banner's popover and the launch-failure alert lands on `primaryText` and
/// `secondaryText` over the dialog surface, in light and dark (#711). Each label is drawn through `cacheDisplay` at 2x
/// and its most saturated text pixel (the brightest in dark, the darkest in light) is compared with the token filled
/// over the surface in the same kind of bitmap, so color management treats both alike.
@MainActor
final class DialogLabelColorTests: XCTestCase {
  private static let announcement = SidebarNotice.announcement(
    id: "label-color", title: "Archived tabs can now be searched", body: "Open the Archive and type a few words.",
    actionTitle: "Open Archive")

  private var windows: [NSWindow] = []

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    for window in windows { window.close() }
    windows = []
  }

  // MARK: - Popover

  func testThePopoversLabelsDrawTheirTokensInDark() throws {
    try assertPopoverLabels(.dark)
  }

  func testThePopoversLabelsDrawTheirTokensInLight() throws {
    try assertPopoverLabels(.light)
  }

  private func assertPopoverLabels(_ flavor: ThemeFlavor, file: StaticString = #filePath, line: UInt = #line) throws {
    let popover = SidebarBannerPopover()
    popover.reduceMotion = { true }
    let row = try anchorRow(flavor)
    popover.show(Self.announcement, beside: row, flavor: flavor, takesKey: false)
    defer { popover.hide(keyboard: true) }            // at once: nothing waits for a fade here
    let panel = try XCTUnwrap(popover.panel)
    let container = try XCTUnwrap(panel.contentView)
    let content = try XCTUnwrap(popover.contentView)
    panel.display()
    let shot = try Shot(container)
    try shot.assert(content.titleLabel, drawn: ShellTokens.primaryText, flavor: flavor, "title", file: file, line: line)
    try shot.assert(content.bodyLabel, drawn: ShellTokens.secondaryText, flavor: flavor, "body", file: file, line: line)
    try shot.assert(content.dismissButton, drawn: ShellTokens.secondaryText, flavor: flavor, "Dismiss", file: file,
                    line: line)
  }

  /// A window holding a plain row for the popover to open beside.
  private func anchorRow(_ flavor: ThemeFlavor) throws -> NSView {
    let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 640, height: 480), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = SidebarBannerPopoverView.appearance(for: flavor)
    let row = NSView(frame: NSRect(x: 0, y: 40, width: 220, height: 34))
    try XCTUnwrap(window.contentView).addSubview(row)
    window.orderFrontRegardless()
    windows.append(window)
    return row
  }

  // MARK: - Launch-failure alert

  func testTheLaunchFailureAlertsLabelsDrawTheirTokensInDark() throws {
    try assertAlertLabels(.dark)
  }

  func testTheLaunchFailureAlertsLabelsDrawTheirTokensInLight() throws {
    try assertAlertLabels(.light)
  }

  private func assertAlertLabels(_ flavor: ThemeFlavor, file: StaticString = #filePath, line: UInt = #line) throws {
    let alert = DialogAlert(content: .launchFailure(errorCode: "SQLiteError 11"))
    alert.panel.isReleasedWhenClosed = false
    alert.panel.appearance = SidebarBannerPopoverView.appearance(for: flavor)
    alert.panel.orderFrontRegardless()
    windows.append(alert.panel)
    alert.panel.display()
    let shot = try Shot(alert.container)
    let view = alert.view
    try shot.assert(view.titleField, drawn: ShellTokens.primaryText, flavor: flavor, "title", file: file, line: line)
    XCTAssertEqual(view.paragraphFields.count, 2, file: file, line: line)
    try shot.assert(view.paragraphFields[0], drawn: ShellTokens.primaryText, flavor: flavor, "paragraph", file: file,
                    line: line)
    try shot.assert(view.paragraphFields[1], drawn: ShellTokens.secondaryText, flavor: flavor, "error code",
                    file: file, line: line)
    try shot.assert(try XCTUnwrap(view.footerLinkButton), drawn: ShellTokens.secondaryText, flavor: flavor,
                    "footer link", file: file, line: line)
  }

  // MARK: - Settings (#1188)

  func testSettingsTextDrawsItsTokens() throws {
    for flavor in [ThemeFlavor.light, .dark] {
      let row = SettingsRowView(label: "Developer mode", caption: "Load unpacked extensions from a folder.")
      let section = SettingsSectionView(title: "Installed", body: SettingsGroupView([row]), note: "Click a row.")
      let window = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 480, height: 160), styleMask: [.borderless],
                            backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.appearance = SidebarBannerPopoverView.appearance(for: flavor)
      windows.append(window)
      let root = try XCTUnwrap(window.contentView)
      root.wantsLayer = true
      root.layer?.backgroundColor = AlertTokens.dialogSurface.resolve(flavor).cgColor
      section.frame = root.bounds
      root.addSubview(section)
      window.orderFrontRegardless()
      window.display()
      let shot = try Shot(root)
      func label(_ text: String, in view: NSView) throws -> NSTextField {
        try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == text }, text)
      }
      try shot.assert(try label("Installed", in: section), drawn: ShellTokens.secondaryText, flavor: flavor,
                      "section title", file: #filePath, line: #line)
      try shot.assert(try label("Click a row.", in: section), drawn: ShellTokens.secondaryText, flavor: flavor,
                      "note", file: #filePath, line: #line)
      try shot.assert(try label(row.labelText, in: row), drawn: ShellTokens.primaryText, flavor: flavor, "label",
                      over: SettingsTokens.groupField, file: #filePath, line: #line)
      try shot.assert(try label(row.captionText, in: row), drawn: ShellTokens.secondaryText, flavor: flavor,
                      "caption", over: SettingsTokens.groupField, file: #filePath, line: #line)
    }
  }

  /// No pane, and not the window's title, draws text through AppKit's own text layer. The Spaces,
  /// Archive and extension rows are only drawn with something in them, so the test gives them something.
  func testEverySettingsPaneUsesLabelsThatDrawTheirTokens() throws {
    let suiteName = "dev.arkt.tests.settingsLabels.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { UserDefaults().removePersistentDomain(forName: suiteName) }
    var services = SettingsServices()
    let shortcuts = MainMenu.make(commands: AppCommands()).menu
    services.shortcutsMenu = { shortcuts }
    services.spaces = { SettingsSpaceSummary.list(from: StubSidebar.sample()) }
    services.archiveRows = SettingsArchiveRows(tabsAfter: { "12 hours" }, setTabsAfter: { _ in },
                                               littleArktAfter: { "6 hours" }, setLittleArktAfter: { _ in })
    let engine = InMemoryEngine()
    engine.setInstalledExtensions([InstalledExtensionInfo(id: "json", name: "JSON Formatter", version: "0.9",
                                                          description: "Formats JSON.")])
    services.extensions = engine
    engine.setPermission(.camera, to: .block, forOrigin: "https://fieldguide.example")
    services.siteSettings = engine
    let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: services)
    let window = try XCTUnwrap(controller.window)
    windows.append(window)
    func labels(in view: NSView) -> [NSTextField] {
      view.subviews.flatMap { child -> [NSTextField] in
        if let field = child as? NSTextField { return field.isEditable ? [] : [field] }
        return labels(in: child)
      }
    }
    for pane in controller.panes {
      controller.show(pane: pane)
      let found = labels(in: try XCTUnwrap(window.contentView))
      // The labels were found: the window's title, a row's text and the last line.
      let texts = found.map(\.stringValue)
      let row = switch pane {
      case .general: "Warn before quitting"
      case .spaces: "Archive Little Arkt windows after"
      case .appearance: "Haptic feedback when reordering tabs"
      case .shortcuts: "New Tab"
      case .extensions: "JSON Formatter"
      case .sites: "fieldguide.example"
      case .privacy: "Send crash reports"
      case .advanced: "Reset all settings"
      }
      let last = SettingsWindowController.comingLater(in: pane).map { "\(SettingsComingLaterView.lead) \($0)" }
      for text in [pane.title, row, last].compactMap(\.self) { XCTAssertTrue(texts.contains(text), "\(pane): \(text)") }
      let plain = found.filter { !($0 is TokenLabel) && !($0 is ShortcutRangeLabel) }.map(\.stringValue)
      XCTAssertEqual(plain, [], "\(pane)")
    }
  }

  // MARK: - Checkbox, subtitle and list

  /// A dialog with every kind of text the sheet draws: subtitle, paragraph, a list with its heading, and a checkbox.
  private static let fullContent = DialogContent(
    title: "Remove Quiet Reader?", subtitle: "Added from the Chrome Web Store",
    paragraphs: [.init("Its settings on this Mac are removed too.")], listHeading: "It could read",
    listItems: ["Pages you open", "Your downloads"], primaryTitle: "Remove", cancelTitle: "Cancel",
    isDestructive: true, checkbox: .init("Report abuse"))

  func testASheetsSubtitleListAndCheckboxDrawTheirTokensInDark() throws {
    try assertFullSheet(.dark)
  }

  func testASheetsSubtitleListAndCheckboxDrawTheirTokensInLight() throws {
    try assertFullSheet(.light)
  }

  private func makeAlert(_ content: DialogContent, _ flavor: ThemeFlavor) -> DialogAlert {
    let alert = DialogAlert(content: content)
    alert.panel.isReleasedWhenClosed = false
    alert.panel.appearance = SidebarBannerPopoverView.appearance(for: flavor)
    alert.panel.orderFrontRegardless()
    windows.append(alert.panel)
    alert.panel.display()
    return alert
  }

  private func assertFullSheet(_ flavor: ThemeFlavor, file: StaticString = #filePath, line: UInt = #line) throws {
    let alert = makeAlert(Self.fullContent, flavor)
    let shot = try Shot(alert.container)
    let view = alert.view
    let list = try XCTUnwrap(view.listField, file: file, line: line)
    try shot.assert(try XCTUnwrap(view.subtitleField), drawn: ShellTokens.secondaryText, flavor: flavor, "subtitle",
                    file: file, line: line)
    try shot.assert(try XCTUnwrap(list.headingField), drawn: ShellTokens.secondaryText, flavor: flavor,
                    "list heading", over: ArchiveTokens.listField, file: file, line: line)
    for (index, item) in list.itemFields.enumerated() {
      try shot.assert(item, drawn: ShellTokens.primaryText, flavor: flavor, "list item \(index)",
                      over: ArchiveTokens.listField, file: file, line: line)
    }
    let label = try XCTUnwrap(view.checkboxTitleLabel, file: file, line: line)
    XCTAssertEqual(label.stringValue, "Report abuse", file: file, line: line)
    try shot.assert(label, drawn: ShellTokens.primaryText, flavor: flavor, "checkbox title", file: file, line: line)
  }

  /// The box's edge when off, its fill when on, and the check on that fill stand out at 3:1 as drawn.
  func testTheCheckboxsBoxStandsOutFromTheDialog() throws {
    for flavor in [ThemeFlavor.light, .dark] {
      for isOn in [false, true] {
        var content = Self.fullContent
        content.checkbox = .init("Report abuse", isOn: isOn)
        let alert = makeAlert(content, flavor)
        let shot = try Shot(alert.container)
        let checkbox = try XCTUnwrap(alert.view.checkbox)
        XCTAssertEqual(checkbox.frame.size, NSSize(width: 16, height: 16))
        let box = checkbox.convert(checkbox.bounds, to: alert.container)
        let top = alert.container.isFlipped ? box.minY : alert.container.bounds.height - box.maxY
        func color(_ x: CGFloat, _ y: CGFloat) throws -> RGBA { try shot.color(x: box.minX + x, y: top + y) }
        let surface = try color(-3, 8)
        let name = "\(flavor) \(isOn ? "on" : "off")"
        for (x, y) in [(0.75, 8.0), (15.25, 8), (8, 0.75), (8, 15.25)] {
          XCTAssertGreaterThanOrEqual(Contrast.ratio(try color(x, y), surface), Contrast.minimumNonText,
                                      "\(name): the edge at \(x), \(y)")
        }
        let inside = try color(4, 4)
        if isOn {
          XCTAssertGreaterThanOrEqual(Contrast.ratio(inside, surface), Contrast.minimumNonText, "\(name): the fill")
          XCTAssertGreaterThanOrEqual(Contrast.ratio(try color(7, 10.5), inside), Contrast.minimumNonText,
                                      "\(name): the check")
        } else {
          XCTAssertLessThan(Contrast.ratio(inside, surface), 1.05, "\(name): empty")
        }
      }
    }
  }

  /// The box and its title are one checkbox: a click on either, or between them, toggles it; Space
  /// toggles it; VoiceOver reads the title and the state, and nothing twice. Mirrored right to left.
  func testTheCheckboxAndItsTitleAreOneControl() throws {
    for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
      let alert = makeAlert(Self.fullContent, .light)
      let view = alert.view
      view.userInterfaceLayoutDirection = direction
      _ = view.layoutContent(width: view.bounds.width)
      let checkbox = try XCTUnwrap(view.checkbox)
      let title = try XCTUnwrap(view.checkboxTitleLabel)
      let gap: CGFloat
      if direction == .leftToRight {
        let text = view.paragraphFields[0].frame.minX + DialogSheetView.labelTextInset
        XCTAssertEqual(checkbox.frame.minX, text, "the box starts where the text above it does")
        gap = title.frame.minX + DialogSheetView.labelTextInset - checkbox.frame.maxX
      } else {
        gap = checkbox.frame.minX + DialogSheetView.labelTextInset - title.frame.maxX
      }
      XCTAssertEqual(gap, DialogSheetView.checkboxTitleGap, "from the box to the text")
      XCTAssertEqual(checkbox.frame.midY, title.frame.midY, accuracy: 1)

      let betweenX = direction == .leftToRight ? checkbox.frame.maxX + 3 : checkbox.frame.minX - 3
      let clicks = [("box", checkbox.frame.midX), ("title", title.frame.midX), ("gap", betweenX)]
      for (index, (name, x)) in clicks.enumerated() {
        try click(NSPoint(x: x, y: title.frame.midY), in: view)
        XCTAssertEqual(view.isCheckboxOn, index.isMultiple(of: 2), "a click on the \(name) toggles it")
      }
      XCTAssertTrue(view.isCheckboxOn)
      XCTAssertEqual(checkbox.accessibilityValue() as? Int, 1)
      try click(NSPoint(x: title.frame.midX, y: title.frame.maxY + 6), in: view)
      XCTAssertTrue(view.isCheckboxOn, "a click below it does nothing")

      XCTAssertTrue(alert.panel.makeFirstResponder(checkbox))
      XCTAssertTrue(checkbox.keyboardFocusRing.isFocused, "the keyboard's focus draws the ring")
      let space = try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: alert.panel.windowNumber,
        context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
      checkbox.keyDown(with: space)
      XCTAssertFalse(view.isCheckboxOn, "Space toggles it")

      XCTAssertEqual(checkbox.accessibilityRole(), .checkBox)
      XCTAssertEqual(checkbox.accessibilityLabel(), "Report abuse")
      XCTAssertEqual(checkbox.accessibilityValue() as? Int, 0)
      XCTAssertEqual(checkbox.accessibilityIdentifier(), AXID.Dialog.checkbox)
      XCTAssertFalse(title.isAccessibilityElement(), "the title is not read a second time")
      XCTAssertTrue(checkbox.accessibilityPerformPress())
      XCTAssertTrue(view.isCheckboxOn, "VoiceOver toggles it")
    }
  }

  /// Presses and releases at `point` (the dialog view's coordinates) on the view the window would send it to.
  private func click(_ point: NSPoint, in view: DialogSheetView) throws {
    let window = try XCTUnwrap(view.window)
    let location = view.convert(point, to: nil)
    let root = try XCTUnwrap(window.contentView)
    let target = try XCTUnwrap(root.hitTest(root.superview?.convert(location, from: nil) ?? location))
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
    }
  }

  // MARK: - Screenshots

  /// 2x shots of both dialogs in light and dark for the pull request, written as `<dialog>-<flavor>.png`. Skipped
  /// unless `ARKT_LABEL_SHOTS_DIR` names a folder.
  func testShots() throws {
    guard let path = ProcessInfo.processInfo.environment["ARKT_LABEL_SHOTS_DIR"], !path.isEmpty else {
      throw XCTSkip("set ARKT_LABEL_SHOTS_DIR to write the label screenshots")
    }
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for flavor in [ThemeFlavor.light, .dark] {
      let suffix = flavor == .dark ? "dark" : "light"
      let popover = SidebarBannerPopover()
      popover.reduceMotion = { true }
      popover.show(Self.announcement, beside: try anchorRow(flavor), flavor: flavor, takesKey: false)
      let panel = try XCTUnwrap(popover.panel)
      panel.display()
      try Shot(try XCTUnwrap(panel.contentView)).write(to: folder.appendingPathComponent("popover-\(suffix).png"))
      popover.hide()
      let alert = DialogAlert(content: .launchFailure(errorCode: "SQLiteError 11"))
      alert.panel.isReleasedWhenClosed = false
      alert.panel.appearance = SidebarBannerPopoverView.appearance(for: flavor)
      alert.panel.orderFrontRegardless()
      windows.append(alert.panel)
      alert.panel.display()
      try Shot(alert.container).write(to: folder.appendingPathComponent("launch-failure-\(suffix).png"))
      let full = makeAlert(Self.fullContent, flavor)
      try Shot(full.container).write(to: folder.appendingPathComponent("checkbox-list-\(suffix).png"))
    }
  }
}

// MARK: - Measuring

/// A 2x `cacheDisplay` of a dialog's root view, and the surface the dialog draws on.
@MainActor
private struct Shot {
  let root: NSView
  let rep: NSBitmapImageRep
  let scale: CGFloat

  init(_ root: NSView) throws {
    self.root = root
    scale = 2
    rep = try XCTUnwrap(Self.rep(size: root.bounds.size, scale: scale))
    root.cacheDisplay(in: root.bounds, to: rep)
  }

  static func rep(size: NSSize, scale: CGFloat) -> NSBitmapImageRep? {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                               pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                               bitsPerPixel: 0)
    rep?.size = size
    return rep
  }

  /// The token filled over the dialog surface, drawn the way `cacheDisplay` draws: the level its text should reach.
  func expectedLevel(_ token: TokenPair, flavor: ThemeFlavor, over underlay: TokenPair? = nil) throws -> Int {
    let swatch = try XCTUnwrap(Self.rep(size: NSSize(width: 4, height: 4), scale: scale))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: swatch))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    AlertTokens.dialogSurface.resolve(flavor).nsColor().setFill()
    NSRect(x: 0, y: 0, width: 4, height: 4).fill()
    if let underlay {
      underlay.resolve(flavor).nsColor().setFill()
      NSRect(x: 0, y: 0, width: 4, height: 4).fill(using: .sourceOver)
    }
    token.resolve(flavor).nsColor().setFill()
    NSRect(x: 0, y: 0, width: 4, height: 4).fill(using: .sourceOver)
    NSGraphicsContext.restoreGraphicsState()
    return try XCTUnwrap(Self.level(swatch, x: 4, y: 4))
  }

  /// The most saturated text level inside `view`: the brightest pixel in dark, the darkest in light.
  func drawnLevel(of view: NSView, flavor: ThemeFlavor) throws -> Int {
    let frame = view.convert(view.bounds, to: root)
    let top = root.isFlipped ? frame.minY : root.bounds.height - frame.maxY
    let minX = max(0, Int((frame.minX * scale).rounded(.down)))
    let maxX = min(rep.pixelsWide, Int((frame.maxX * scale).rounded(.up)))
    let minY = max(0, Int((top * scale).rounded(.down)))
    let maxY = min(rep.pixelsHigh, Int(((top + frame.height) * scale).rounded(.up)))
    XCTAssertLessThan(minX, maxX)
    XCTAssertLessThan(minY, maxY)
    var best = flavor == .dark ? 0 : 255
    for y in minY..<maxY {
      for x in minX..<maxX {
        guard let level = Self.level(rep, x: x, y: y) else { continue }
        best = flavor == .dark ? max(best, level) : min(best, level)
      }
    }
    return best
  }

  func assert(_ view: NSView, drawn token: TokenPair, flavor: ThemeFlavor, _ name: String, over underlay: TokenPair? = nil,
              file: StaticString, line: UInt) throws {
    let expected = try expectedLevel(token, flavor: flavor, over: underlay)
    let drawn = try drawnLevel(of: view, flavor: flavor)
    XCTAssertLessThanOrEqual(abs(drawn - expected), DialogLabelColorTestsTolerance.levels,
                             "\(name) in \(flavor): drawn \(drawn), token \(expected)", file: file, line: line)
  }

  /// The color drawn at a point (from the top left).
  func color(x: CGFloat, y: CGFloat) throws -> RGBA {
    let color = try XCTUnwrap(rep.colorAt(x: Int(x * scale), y: Int(y * scale)))
    return RGBA(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: 1)
  }

  func write(to file: URL) throws {
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
  }

  /// The green level (the surfaces and text tokens are near-neutral, so one channel stands for the gray level).
  static func level(_ rep: NSBitmapImageRep, x: Int, y: Int) -> Int? {
    guard x < rep.pixelsWide, y < rep.pixelsHigh, let color = rep.colorAt(x: x, y: y) else { return nil }
    return Int((color.greenComponent * 255).rounded())
  }
}

/// Levels (0 to 255) a label's text may differ from its token. The bug drew dark labels 30 to 40 levels brighter.
private enum DialogLabelColorTestsTolerance {
  static let levels = 4
}
