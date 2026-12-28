import AppKit

/// The quick lookup bar (#354, docs/design/little-arkt.md "Quick lookup"): the command bar's results over the current
/// desktop, with the "Little Arkt" tag before the field. Return opens the result in a new Little Arkt window; Esc
/// closes the bar with nothing opened. It is keyboard-initiated, so it has no open or close animation.
///
/// Screen-anchored rather than tied to a browser window: the system-wide hotkey (BH-130) reaches it while another app,
/// a full-screen one included, is frontmost. That app stays active and Arkt's windows stay where they are until a
/// result opens (#416). It is the command bar's panel, rows and measures, light or dark with the
/// system.
@MainActor
public final class LittleArktLookupController: NSObject, NSTextFieldDelegate, NSTableViewDataSource,
  NSTableViewDelegate, NSWindowDelegate {
  /// Return on a URL or search result: open it in a new Little Arkt window.
  public var onOpen: ((URL) -> Void)?
  /// Return on a "Switch to Tab" result: the main window shows that tab.
  public var onSwitch: ((NodeID) -> Void)?
  public var openTabsProvider: () -> [CommandBarResults.OpenTab] = { [] }

  public private(set) var isVisible = false
  public private(set) var results: [CommandBarResults.Result] = []
  /// Speaks a keyboard selection move (the row's label, #608); replaced in tests.
  var announce: AXAnnouncement.Poster = AXAnnouncement.post

  let panel = LittleArktLookupPanel()
  let barView = LittleArktLookupView(frame: .zero)
  private var undoReporter: FieldUndoReporter?
  /// Test seam: stands in for the screen's backing scale.
  var backingScaleOverride: CGFloat?
  private var screen: NSScreen?
  /// Another app was active when the bar was shown.
  private var isOverAnotherApp = false { didSet { panel.keepsMenuKeysOut = isOverAnotherApp } }
  /// Whether Arkt is the active app, and what makes it that; tests replace both. `NSApp.isActive` is also true while
  /// the bar has the keyboard over another app, so a second press of the shortcut would take Arkt for active.
  var isAppActive: @MainActor () -> Bool = { NSRunningApplication.current.isActive }
  /// `NSApp.activate()` is only a request, which macOS refuses while another app is active: the result's window would
  /// open behind that app, or on a desktop nobody sees.
  var activateApp: @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) }
  /// Whether an app-modal question of Arkt is open (a save panel, the quit question); tests replace it.
  var hasModalQuestion: @MainActor () -> Bool = { NSApp.modalWindow != nil }
  private var cellScale: CGFloat = 0
  /// The rows are drawn again at the next reload, whatever they are.
  private var needsReload = false
  private var cellContrast = false
  /// The system's appearance, which the bar follows on each show; tests replace it.
  var appearance: @MainActor () -> NSAppearance = { NSApp.effectiveAppearance }

  private var backingScale: CGFloat { backingScaleOverride ?? screen?.backingScaleFactor ?? 2 }

  public override init() {
    super.init()
    panel.contentView = barView
    panel.delegate = self
    panel.onQuitKey = { [weak self] in self?.hide() }
    barView.field.delegate = self
    undoReporter = FieldUndoReporter(barView.field)
    barView.table.dataSource = self
    barView.table.delegate = self
    barView.table.target = self
    barView.table.action = #selector(rowClicked(_:))
    // Accessibility rows read the results, not row views: a row never laid out still has its title and caption.
    barView.table.axProxyRows.content = { [weak self] row in
      guard let self, results.indices.contains(row) else { return nil }
      return AXProxyRowContent(identifier: AXID.LittleArktLookup.row, label: results[row].title,
                               value: results[row].accessibilityCaption)
    }
    barView.onHoverRow = { [weak self] row in
      self?.select(row, byKeyboard: false)
      return row
    }
    barView.table.onMouseDownRow = { [weak self] row in self?.select(row, byKeyboard: false) }
    NotificationCenter.default.addObserver(self, selector: #selector(appDidResignActive(_:)),
                                           name: NSApplication.didResignActiveNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(appDidUpdate(_:)),
                                           name: NSApplication.didUpdateNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activeSpaceDidChange(_:)),
                                                      name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
  }

  // MARK: Show and hide

  /// Shows the bar on `screen` (else the one with the keyboard focus), empty, over whatever is frontmost. The panel
  /// takes the keyboard without activating Arkt. While Arkt has an app-modal question open the bar could not take the
  /// keyboard, so Arkt comes forward with its question instead.
  public func show(on screen: NSScreen?) {
    guard !hasModalQuestion() else {
      hide()
      activateApp()
      return
    }
    guard let screen = screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
    self.screen = screen
    isOverAnotherApp = !isAppActive()
    barView.field.stringValue = ""
    applyAppearance()
    reloadResults(display: false)
    panel.isPresented = true
    panel.orderFrontRegardless()
    isVisible = true
    panel.makeKey()
    if barView.field.currentEditor() == nil { panel.makeFirstResponder(barView.field) }
    undoReporter?.forgetHistory()
    (barView.field.currentEditor() as? NSTextView)?.insertionPointColor = BrandTokens.accentText
      .resolve(barView.flavor).nsColor()
    barView.field.currentEditor()?.selectAll(nil)
    panel.contentView?.layoutSubtreeIfNeeded()
  }

  /// Light or dark, solid under Reduce Transparency, edged under Increase Contrast, as the command bar.
  private func applyAppearance() {
    let flavor = ThemeFlavor(appearance: appearance())
    let contrast = barView.increaseContrast()
    let cellsChanged = flavor != barView.flavor || contrast != cellContrast
    cellContrast = contrast
    panel.appearance = NSAppearance(named: flavor == .dark ? .darkAqua : .aqua)
    barView.apply(flavor: flavor)
    if cellsChanged { needsReload = true }         // the reload that follows draws every row again
  }

  /// Esc, Return and losing key status. The keyboard goes back to the app in front, which stayed active.
  public func hide() {
    guard isVisible else { return }
    isVisible = false
    panel.isPresented = false
    panel.orderOut(nil)
  }

  /// Clicking into another app dismisses the bar, like the command bar.
  public func windowDidResignKey(_ notification: Notification) {
    hide()
  }

  /// Shown while Arkt was active, the bar goes when another app takes over.
  @objc private func appDidResignActive(_ notification: Notification) {
    hide()
  }

  /// An app-modal question that opens while the bar is up takes the keyboard from it.
  @objc private func appDidUpdate(_ notification: Notification) {
    if isVisible, hasModalQuestion() { hide() }
  }

  /// Over another app the bar belongs to the desktop it was opened on. The panel is on every desktop, so it would come
  /// along. macOS does not say which screen changed, so with separate desktops per screen a change on another screen
  /// closes the bar too.
  @objc private func activeSpaceDidChange(_ notification: Notification) {
    if isOverAnotherApp { hide() }
  }

  // MARK: Field and keys

  public func controlTextDidChange(_ obj: Notification) {
    reloadResults(display: true)
  }

  public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.cancelOperation(_:)): hide(); return true
    case #selector(NSResponder.insertNewline(_:)): commit(); return true
    case #selector(NSResponder.moveDown(_:)): moveSelection(+1); return true
    case #selector(NSResponder.moveUp(_:)): moveSelection(-1); return true
    case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): movePage(+1); return true
    case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): movePage(-1); return true
    default: return false
    }
  }

  /// Return on the selected result. Folders and extensions are not offered here (no providers), so they only close the
  /// bar.
  public func commit() {
    commit(row: max(barView.table.selectedRow, 0))
  }

  private func commit(row: Int) {
    guard results.indices.contains(row) else { hide(); return }
    switch results[row].kind {
    case .open(let url), .search(let url), .suggestion(let url), .pasteAndGo(let url), .history(let url),
         .bookmark(let url):
      hide()
      onOpen?(url)
      activateApp()                                 // after the window is key, so macOS shows that one's desktop
    case .switchTo(let node):
      hide()
      onSwitch?(node)
      activateApp()
    case .folder, .extensionAction, .command, .reload:
      hide()
    }
  }

  @objc private func rowClicked(_ sender: Any?) {
    let row = barView.table.clickedRow
    if row >= 0 { commit(row: row) }
  }

  /// Test hook: same path as typing into the field.
  func setQueryForTesting(_ query: String) {
    barView.field.stringValue = query
    controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: barView.field))
  }

  // MARK: Results

  /// Reloads the rows when they changed, keeps the first one selected, and sizes the panel to the row count.
  private func reloadResults(display: Bool) {
    let fresh = CommandBarResults.make(query: barView.field.stringValue, openTabs: openTabsProvider())
    let scale = backingScale
    if fresh != results || scale != cellScale || needsReload {
      needsReload = false
      results = fresh
      cellScale = scale
      barView.setHoveredRow(nil)
      barView.table.reloadData()
    }
    if !results.isEmpty, barView.table.selectedRow != 0 {
      barView.table.selectRowIndexes([0], byExtendingSelection: false)
    }
    resizePanel(display: display)
  }

  /// The frame follows the result count, top edge pinned; `display` redraws now for a keystroke.
  private func resizePanel(display: Bool) {
    guard let screen else { return }
    let frame = LittleArktLookup.frame(in: screen.visibleFrame, rowCount: results.count)
    guard panel.frame != frame else { return }
    panel.setFrame(frame, display: display)
    barView.needsLayout = true
  }

  /// Up / Down wrap at the ends, as the command bar does (KB-085).
  private func moveSelection(_ delta: Int) {
    guard let next = CommandBarSelection.step(from: barView.table.selectedRow, by: delta, count: results.count)
    else { return }
    select(next, byKeyboard: true)
  }

  private func movePage(_ pages: Int) {
    guard let next = CommandBarSelection.page(from: barView.table.selectedRow, by: pages, count: results.count)
    else { return }
    select(next, byKeyboard: true)
  }

  /// A keyboard move scrolls the row into view and, since focus stays in the field, speaks it in the command bar's
  /// words ("title, host, kind, k of n", #608). A hover does neither.
  private func select(_ row: Int, byKeyboard: Bool) {
    guard row >= 0, row < results.count else { return }
    let changed = barView.table.selectedRow != row
    if changed { barView.table.selectRowIndexes([row], byExtendingSelection: false) }
    guard byKeyboard else { return }
    barView.table.scrollRowToVisible(row)
    if changed {
      announce(results[row].accessibilityLabel(position: row + 1, of: results.count), AXAnnouncement.selectionPriority)
    }
  }

  // MARK: Table

  public func numberOfRows(in tableView: NSTableView) -> Int { results.count }

  public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard results.indices.contains(row) else { return nil }
    let cell = tableView.makeView(withIdentifier: CommandBarCellView.identifier, owner: nil) as? CommandBarCellView
      ?? CommandBarCellView(frame: .zero)
    cell.userInterfaceLayoutDirection = barView.userInterfaceLayoutDirection
    cell.configure(results[row], query: "", position: row + 1, count: results.count, flavor: barView.flavor,
                   scale: cellScale, groupHeader: nil, favicon: nil, increasedContrast: cellContrast, wording: .lookup)
    return cell
  }

  public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let rowView = tableView.makeView(withIdentifier: CommandBarRowView.identifier, owner: nil) as? CommandBarRowView
      ?? CommandBarRowView(frame: .zero)
    rowView.identifier = CommandBarRowView.identifier
    rowView.flavor = barView.flavor
    rowView.setAccessibilityIdentifier(AXID.LittleArktLookup.row)
    if results.indices.contains(row) {
      rowView.setAccessibilityLabel(results[row].title)
      rowView.setAccessibilityValue(results[row].accessibilityCaption)
    }
    return rowView
  }
}

// MARK: - Panel

/// The floating panel hosting the lookup bar: created once per app, the same shape as the command bar's panel but not
/// tied to a parent window. `.canJoinAllSpaces` and `.fullScreenAuxiliary` let it show on the current desktop and
/// over a full-screen app; `.nonactivatingPanel` lets it take the keyboard while that app stays active;
/// `animationBehavior` is `.none` because the bar is keyboard-initiated.
@MainActor
final class LittleArktLookupPanel: NSPanel {
  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: CommandBarGeometry.width,
                                   height: CommandBarGeometry.inputHeight),
               styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
    level = .statusBar                              // over another app's full-screen window
    hidesOnDeactivate = false                       // Arkt is not active when the bar is over another app
    canHide = false                                 // the bar also shows while Arkt is hidden (Command-H)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    animationBehavior = .none
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    alphaValue = 0
    ignoresMouseEvents = true
  }

  /// Presented is alpha 1 and clickable; hidden is alpha 0 and inert. No animation either way.
  var isPresented = false {
    didSet {
      guard isPresented != oldValue else { return }
      if !isPresented { tellClicksEnd() }
      alphaValue = isPresented ? 1 : 0
      ignoresMouseEvents = !isPresented
    }
  }

  /// Over another app that app's menu bar shows, so Arkt's menu must not take the keys: Command-N would open an Arkt
  /// window. The bar keeps the Edit commands and the field's own keys, and Quit closes the bar.
  var keepsMenuKeysOut = false
  var onQuitKey: (() -> Void)?

  private static let quitActions = ["terminate:", "quit:"]
  private static let editActions = ["undo:", "redo:", "cut:", "copy:", "paste:", "selectAll:"]

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard keepsMenuKeysOut, !event.modifierFlags.isDisjoint(with: [.command, .control]) else {
      return super.performKeyEquivalent(with: event)
    }
    if super.performKeyEquivalent(with: event) { return true }
    if menu(of: Self.quitActions, action: #selector(quitKeyPressed(_:))).performKeyEquivalent(with: event) {
      return true
    }
    if menu(of: Self.editActions, action: #selector(editKeyPressed(_:))).performKeyEquivalent(with: event) {
      return true
    }
    (firstResponder as? NSTextView)?.keyDown(with: event)      // Command-Left and the like; not on to the main menu
    return true
  }

  @objc private func quitKeyPressed(_ sender: Any?) { onQuitKey?() }

  /// Straight to the field: a nil target would look through Arkt's other windows.
  @objc private func editKeyPressed(_ item: NSMenuItem) {
    guard let command = item.representedObject as? String else { return }
    firstResponder?.tryToPerform(NSSelectorFromString(command), with: item)
  }

  /// The main menu's items with one of `names`, with the keys the user gave them; each sends `action` here.
  private func menu(of names: [String], action: Selector) -> NSMenu {
    let menu = NSMenu()
    for item in (NSApp.mainMenu?.items ?? []).flatMap({ $0.submenu?.items ?? [] }) {
      guard let name = item.action.map(NSStringFromSelector), names.contains(name) else { continue }
      let copy = NSMenuItem(title: item.title, action: action, keyEquivalent: item.keyEquivalent)
      copy.keyEquivalentModifierMask = item.keyEquivalentModifierMask
      copy.representedObject = name
      copy.target = self
      menu.addItem(copy)
    }
    return menu
  }

  /// The command bar's 2 pt caret.
  private lazy var lookupFieldEditor: CommandBarFieldEditor = {
    let editor = CommandBarFieldEditor(frame: .zero)
    editor.isFieldEditor = true
    return editor
  }()

  override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
    object is NSTextField ? lookupFieldEditor : super.fieldEditor(createFlag, for: object)
  }

  override var canBecomeKey: Bool { isPresented }
  override var canBecomeMain: Bool { false }

  override func isAccessibilityElement() -> Bool { isPresented && super.isAccessibilityElement() }
  override func accessibilityChildren() -> [Any]? { isPresented ? super.accessibilityChildren() : [] }
}

// MARK: - View

/// The command bar's panel with the "Little Arkt" tag in the magnifier's place.
@MainActor
final class LittleArktLookupView: CommandBarView {
  let tagView = LittleArktLookupTagView()

  init(frame: NSRect) {
    super.init(frame: frame, identity: Identity(
      root: AXID.LittleArktLookup.root, label: nil, field: AXID.LittleArktLookup.field,
      fieldLabel: LittleArktLookup.fieldLabel, placeholder: LittleArktLookup.placeholder,
      results: AXID.LittleArktLookup.results))
    magnifier.isHidden = true
    addSubview(tagView, positioned: .below, relativeTo: field)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var fieldTextStart: CGFloat {
    CommandBarGeometry.edgeInset + tagView.intrinsicSize.width + CommandBarGeometry.partGap
  }

  override func layout() {
    super.layout()
    let size = tagView.intrinsicSize
    tagView.frame = placed(NSRect(x: CommandBarGeometry.edgeInset,
                                  y: (CommandBarGeometry.inputHeight - size.height) / 2, width: size.width,
                                  height: size.height))
  }
}

/// The tag before the input: the design's `accent` fill with `onAccent` text, 22 pt high, 6 pt corners.
@MainActor
final class LittleArktLookupTagView: NSView {
  static let height: CGFloat = 22
  static let cornerRadius = ShellRadius.small
  static let horizontalPadding: CGFloat = 8

  private let label = NSTextField(labelWithString: LittleArktLookup.tag)

  /// The tag's text, for the tests.
  var text: String { label.stringValue }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = Self.cornerRadius
    layer?.cornerCurve = .continuous
    layer?.backgroundColor = BrandTokens.accent.resolve(.dark).cgColor
    label.font = ShellType.captionEmphasis.font
    label.textColor = BrandTokens.onAccent.resolve(.dark).nsColor()
    label.lineBreakMode = .byTruncatingTail
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityIdentifier(AXID.LittleArktLookup.tag)
    setAccessibilityLabel(LittleArktLookup.tag)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// The fill and the text with the padding; the tag never truncates in the app's copy.
  var intrinsicSize: NSSize {
    NSSize(width: ceil(label.fittingSize.width) + 2 * (Self.horizontalPadding - CommandBarGeometry.labelInset),
           height: Self.height)
  }

  override var isFlipped: Bool { true }

  /// Capitals in the middle; the label's text starts `labelInset` inside its frame.
  override func layout() {
    super.layout()
    let x = Self.horizontalPadding - CommandBarGeometry.labelInset
    let baseline = ControlStyle.baseline(height: bounds.height, capHeight: ShellType.captionEmphasis.font.capHeight,
                                         scale: shellBackingScale)
    label.frame = NSRect(x: x, y: baseline - label.firstBaselineOffsetFromTop, width: max(0, bounds.width - 2 * x),
                         height: ceil(label.intrinsicContentSize.height))
  }
}
