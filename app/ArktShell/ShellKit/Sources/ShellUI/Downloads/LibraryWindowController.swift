import AppKit
import EngineAPI

/// One row of the Library's rail: the section's glyph, its name and, but for History, how many there are. The current
/// one takes the `tabCurrent` fill and the light shadow of a current tab, and an edge under Increase Contrast. A real
/// button, so the keyboard and VoiceOver reach it. The ink focus ring sits outside it (#687); the items are 2 pt apart,
/// so a focused one is raised above its neighbors.
@MainActor
final class LibraryRailItem: NSButton {
  let section: LibrarySection
  /// Shown while the item has keyboard focus.
  private(set) lazy var keyboardFocusRing = KeyboardFocusRingView.attach(outside: self,
                                                                          radius: DownloadsMetrics.rowCorner,
                                                                          raisesHost: true)
  /// The fill and its shadow. A layer of its own: AppKit resets the shadow of a view's own layer.
  let plate = ShadowPathLayer()
  let face: LibraryRailFace
  private let countField = NSTextField(labelWithString: "")
  var isCurrent = false { didSet { if isCurrent != oldValue { restyle() } } }
  var count: Int? { didSet { if count != oldValue { restyle() } } }

  init(section: LibrarySection) {
    self.section = section
    face = LibraryRailFace(section: section)
    super.init(frame: .zero)
    title = ""
    isBordered = false
    bezelStyle = .regularSquare
    setButtonType(.momentaryChange)
    focusRingType = .none
    wantsLayer = true
    layer?.masksToBounds = false
    ControlStyle.round(plate, corner: DownloadsMetrics.rowCorner)
    plate.shadowRadius = ShellTokens.rowLiftShadow.radius
    plate.shadowOffset = ShellTokens.rowLiftShadow.flippedOffset
    layer?.addSublayer(plate)
    addSubview(face)
    countField.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    countField.alignment = .right
    countField.hideFromAccessibility()
    addSubview(countField)
    setAccessibilityIdentifierWithCell(AXID.Downloads.railItem(section.rawValue))
    IncreasedContrast.observe(self, selector: #selector(displayOptionsChanged(_:)))
    restyle()
  }

  @objc private func displayOptionsChanged(_ note: Notification) { restyle() }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func becomeFirstResponder() -> Bool {
    let became = super.becomeFirstResponder()
    if became { keyboardFocusRing.setFocused(true) }
    return became
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()
    if resigned { keyboardFocusRing.setFocused(false) }
    return resigned
  }

  private func restyle() {
    let flavor = archiveFlavor
    countField.stringValue = count.map { $0.formatted() } ?? ""
    countField.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    countField.isHidden = (count ?? 0) == 0
    ArchiveMotion.set {
      plate.backgroundColor = isCurrent ? ShellTokens.tabCurrent.resolve(flavor).cgColor : nil
      let shadow = ShellTokens.rowLiftShadow.color.resolve(flavor)
      plate.shadowColor = shadow.cgColor
      plate.shadowOpacity = isCurrent && shadow.alpha > 0 ? 1 : 0
      IncreasedContrast.setEdge(on: plate, increased: isCurrent && ControlStyle.increaseContrast(), flavor: flavor)
    }
    face.isCurrent = isCurrent
    face.needsDisplay = true
    let label = count.map { $0 > 0 ? "\(section.title), \($0.formatted())" : section.title } ?? section.title
    setAccessibilityLabelWithCell(label)
    setAccessibilityValueWithCell(isCurrent ? "selected" : nil)
  }

  override func layout() {
    super.layout()
    ArchiveMotion.set { plate.frame = bounds }
    face.frame = bounds
    countField.sizeToFit()
    countField.frame = NSRect(x: bounds.width - 10 - max(24, countField.frame.width),
                              y: ((bounds.height - countField.frame.height) / 2).rounded(),
                              width: max(24, countField.frame.width), height: countField.frame.height)
  }

}

/// The glyph and name of a rail item, above its plate. Drawn in `draw(_:)`, so it must not opt into `updateLayer()`:
/// AppKit then never calls `draw(_:)` and the rail shows a blank fill (#997).
@MainActor
final class LibraryRailFace: NSView {
  private let section: LibrarySection
  var isCurrent = false

  init(section: LibrarySection) {
    self.section = section
    super.init(frame: .zero)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    let flavor = archiveFlavor
    let color = (isCurrent ? ShellTokens.primaryText : ShellTokens.sidebarForeground).resolve(flavor)
    let glyph = SymbolImageCache.shared.symbol(section.symbolName, box: 16, color: color, scale: shellBackingScale)
    glyph.draw(in: NSRect(x: 9, y: ((bounds.height - 16) / 2).rounded(), width: 16, height: 16))
    let text = NSAttributedString(string: section.title, attributes: [
      .font: ShellType.body.font, .foregroundColor: ShellTokens.primaryText.resolve(flavor).nsColor(),
    ])
    text.draw(at: NSPoint(x: 9 + 16 + 9, y: ((bounds.height - text.size().height) / 2).rounded()))
  }
}

/// The Library window (design/downloads, direction A; design/look-2027, group 8; Cmd-Shift-L, Cmd-Shift-J on Downloads,
/// Cmd-Y on History; KB-065): a section rail (Archive, Downloads, History, Spaces, Boosts) and the section, with its
/// search field in the title bar and, for Downloads, the place files go and Clear List in the footer. The Archive,
/// History, Spaces and Boosts bring their own views (`ArchiveSectionController`, `HistorySectionController`,
/// `SpacesSectionController`, `BoostsSectionController`). One window per app. It reopens on the section used last
/// (BH-181). AppKit and Core Animation only: frames are set in `layoutContent()`.
@MainActor
public final class LibraryWindowController: NSWindowController, NSSearchFieldDelegate {
  let model: DownloadsModel
  /// The Archive; nil leaves it out of the rail.
  public let archive: ArchiveSectionController?
  /// The board of Spaces (#635); nil leaves it out of the rail.
  public let spaces: SpacesSectionController?
  /// The History (#631); nil for an engine without one to read, and the section shows its placeholder.
  public let history: HistorySectionController?
  /// The list of Boosts (#645); nil leaves it out of the rail.
  public let boosts: BoostsSectionController?
  private let settings: AppSettings
  private(set) var section: LibrarySection
  private let content = LibraryContentView(frame: .zero)
  private let dragView = ArchiveDragView(frame: .zero)
  let titleLabel = NSTextField(labelWithString: "Library")
  let searchField = ArchiveSearchField(frame: .zero)
  private var undoReporter: FieldUndoReporter?
  private let railItems: [LibraryRailItem]
  let listView = LibraryListView(frame: .zero)
  private let scrollView = NSScrollView(frame: .zero)
  private let savingLabel = NSTextField(labelWithString: "")
  let changeLink = ArchiveLinkButton(style: .secondary, title: "Change...", fontSize: 12)
  let clearLink = ArchiveLinkButton(style: .destructive, title: "Clear List", fontSize: 12)
  private let emptyTitle = NSTextField(labelWithString: "")
  private let emptyDetail = NSTextField(wrappingLabelWithString: "")
  private let emptyTile = CALayer()
  private let emptyGlyph = NSImageView()
  let openFolderPill = ArchivePillButton(style: .primary, title: "Open Downloads Folder")
  private var observation: DownloadsObservation?
  private var filterText = ""
  /// Settings > General, from the footer's Change link; the link is inert while nil.
  public var onChangeLocation: (@MainActor () -> Void)?
  /// A held file's Review: the center presents the dangerous-file sheet.
  var onReview: (@MainActor (DownloadID) -> Void)?
  /// Opens the downloads folder (the empty state's pill); default: Finder.
  var openFolder: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion } {
    didSet { listView.reduceMotion = reduceMotion }
  }

  public init(model: DownloadsModel, settings: AppSettings, archive: ArchiveSectionController? = nil,
              spaces: SpacesSectionController? = nil, history: HistorySectionController? = nil,
              boosts: BoostsSectionController? = nil) {
    self.model = model
    self.settings = settings
    self.archive = archive
    self.spaces = spaces
    self.history = history
    self.boosts = boosts
    let sections = LibrarySection.allCases.filter {
      switch $0 {
      case .archive: archive != nil
      case .spaces: spaces != nil
      case .boosts: boosts != nil
      case .downloads, .history: true
      }
    }
    railItems = sections.map { LibraryRailItem(section: $0) }
    let last = settings.libraryLastSection
    section = sections.contains(last) ? last : .downloads
    let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
    let frame = NSWindow.frameRect(forContentRect: NSRect(origin: .zero, size: DownloadsMetrics.libraryContent), styleMask: style)
    let window = LibraryWindow(contentRect: NSRect(origin: .zero, size: frame.size),
                               styleMask: style.union(.fullSizeContentView), backing: .buffered, defer: true)
    window.title = "Library"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    window.minSize = NSWindow.frameRect(forContentRect: NSRect(origin: .zero, size: DownloadsMetrics.libraryMinimum),
                                        styleMask: style).size
    window.setAccessibilityIdentifier(AXID.Downloads.libraryWindow)
    super.init(window: window)
    window.onFind = { [weak self] in self?.focusSearch() }
    window.onEscape = { [weak self] in self?.cancelOperation(nil) }
    buildContent(in: window)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: Showing

  /// Shows the window on `section` (the last one used when nil). Downloads clears the unseen dot. The Archive starts
  /// unfiltered with the focus on its list, unless it is what the window shows already; Spaces does too.
  public func show(section requested: LibrarySection? = nil) {
    let wasOpen = window.map { $0.isVisible || $0.isMiniaturized } ?? false
    let isNew = !wasOpen || (requested ?? section) != section
    if !wasOpen { history?.forgetProfile() }
    if let requested, requested != section || !keepsItsState(requested) { switchTo(requested) }
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    startObserving()
    reload()
    if isNew || !keepsItsState(section) { window?.makeFirstResponder(firstView) }
    enter(isNew: isNew)
  }

  /// Whether asking again for the section while it shows changes nothing: a filter, a selection and the scrolled place
  /// stay.
  private func keepsItsState(_ section: LibrarySection) -> Bool {
    section == .archive || section == .spaces || section == .boosts
      || (section == .history && history != nil)
  }

  /// Escape: clears a search, else closes the window.
  public override func cancelOperation(_ sender: Any?) {
    if section == .archive, let archive {
      if !archive.clearSearchText() { window?.performClose(sender) }
    } else if section == .spaces, let spaces {
      if !spaces.clearSearchText() { window?.performClose(sender) }
    } else if section == .history, let history {
      if !history.clearSearchText() { window?.performClose(sender) }
    } else if section == .boosts, let boosts {
      if !boosts.clearSearchText() { window?.performClose(sender) }
    } else if !searchField.stringValue.isEmpty {
      searchField.stringValue = ""
      setSearchText("")
    } else {
      window?.performClose(sender)
    }
  }

  func focusSearch() { window?.makeFirstResponder(shownSearchField) }

  private var shownSearchField: ArchiveSearchField {
    switch section {
    case .archive: archive?.searchField ?? searchField
    case .spaces: spaces?.searchField ?? searchField
    case .history: history?.searchField ?? searchField
    case .boosts: boosts?.searchField ?? searchField
    case .downloads: searchField
    }
  }

  /// What has the focus when the window opens on the section. Nothing on History's placeholder, whose search is off,
  /// and on Downloads without a list: macOS 26 would give the focus of a hidden list to the search field. Tab goes to
  /// the rail then.
  private var firstView: NSView? {
    switch section {
    case .archive: archive?.tableView ?? listView
    case .downloads: empty == .none ? listView : nil
    case .history: history?.firstView
    case .spaces: spaces?.firstView
    case .boosts: boosts?.firstView
    }
  }

  /// The rail: shows `next`. The item of the Archive, of Spaces, of Boosts or of a History with a list changes nothing
  /// while that section shows.
  func select(_ next: LibrarySection) {
    guard next != section || !keepsItsState(next) else { return }
    let isNew = next != section
    switchTo(next)
    if window?.isVisible == true { enter(isNew: isNew) }
  }

  /// Shows `next` and remembers it for the next opening. `next` takes the focus, also when nothing had it, as on
  /// History; only a rail item keeps it.
  private func switchTo(_ next: LibrarySection) {
    guard railItems.contains(where: { $0.section == next }) else { return }
    let movesFocus = !(window?.firstResponder is LibraryRailItem)
    if movesFocus { window?.makeFirstResponder(nil) }       // typing ends while its field is still on screen
    if section == .archive, next != .archive { archive?.leave() }
    if section == .spaces, next != .spaces { spaces?.leave() }
    if section == .history, next != .history { history?.leave() }
    section = next
    settings.libraryLastSection = next
    searchField.stringValue = ""
    filterText = ""
    reload()
    updateKeyViewLoop()
    if movesFocus { window?.makeFirstResponder(firstView) }
  }

  /// The section came on screen: what it shows is read again, and the rail's count of the Archive beside another one.
  private func enter(isNew: Bool) {
    if section == .downloads { model.markSeen() }
    if section == .archive { archive?.open(startsOver: isNew) } else { archive?.refreshCount() }
    if section == .history { history?.open(startsOver: isNew) }
    if section == .boosts { boosts?.open(startsOver: isNew) }
    guard section == .spaces, let spaces else { return }
    spaces.open(startsOver: isNew)
    // Its columns are made by now, and only now can one take the focus; a rail item that was pressed keeps it.
    if isNew, let window, window.firstResponder === window { window.makeFirstResponder(spaces.firstView) }
  }

  private func startObserving() {
    guard observation == nil else { return }
    observation = model.addObserver { [weak self] change in
      guard self?.window?.isVisible == true else { return }
      switch change {
      case .seen: break
      default: self?.reload(animated: true)
      }
    }
  }

  // MARK: Search

  public func controlTextDidChange(_ obj: Notification) {
    guard (obj.object as? NSSearchField) === searchField else { return }
    setSearchText(searchField.stringValue)
  }

  /// Filters the list by name or host, as typing does.
  func setSearchText(_ text: String) {
    if searchField.stringValue != text { searchField.stringValue = text }
    filterText = text.trimmingCharacters(in: .whitespacesAndNewlines)
    reload()
  }

  public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard control === searchField else { return false }
    switch selector {
    case #selector(NSResponder.cancelOperation(_:)):
      cancelOperation(nil)
      return true
    case #selector(NSResponder.moveDown(_:)):
      guard empty == .none else { return true }          // no list to go to: typing goes on
      window?.makeFirstResponder(listView)
      if listView.selectedID == nil { listView.moveSelection(by: 1) }
      return true
    case #selector(NSResponder.insertNewline(_:)):
      return true
    default:
      return false
    }
  }

  // MARK: Content

  /// The downloads the list shows now: the model's, filtered by the search.
  var visibleItems: [DownloadItem] {
    guard !filterText.isEmpty else { return model.items }
    let name = SearchText.fold(filterText), host = SearchText.shownHost(filterText)
    return model.items.filter {
      SearchText.fold($0.filename).contains(name)
        || SearchText.shownHost(DownloadsFormat.host(of: $0.url)).contains(host)
    }
  }

  /// Whether the empty state shows, and which words.
  enum Empty: Equatable { case none, noDownloads, noMatches, history }

  var empty: Empty {
    switch section {
    case .archive, .spaces, .boosts: .none            // they have their own
    case .history: history == nil ? .history : .none
    case .downloads: model.items.isEmpty ? .noDownloads : (visibleItems.isEmpty ? .noMatches : .none)
    }
  }

  func reload(animated: Bool = false) {
    let isDownloads = section == .downloads
    let hadList = !scrollView.isHidden
    for item in railItems {
      item.isCurrent = item.section == section
    }
    updateRailCounts()
    let isArchive = section == .archive
    let isSpaces = section == .spaces
    let isHistory = section == .history && history != nil
    let isBoosts = section == .boosts
    searchField.isHidden = isArchive || isSpaces || isHistory || isBoosts
    for view in archiveViews { view.isHidden = !isArchive }
    for view in spacesViews { view.isHidden = !isSpaces }
    for view in historyViews { view.isHidden = !isHistory }
    for view in boostsViews { view.isHidden = !isBoosts }
    showProfilePicker()
    searchField.isEnabled = isDownloads
    searchField.placeholder = isDownloads ? "Search downloads" : "Search history"
    searchField.setAccessibilityLabelWithCell(searchField.placeholder)
    listView.reload(isDownloads ? visibleItems : [], animated: animated)
    let place = settings.downloadLocation.placeName(defaultFolder: model.engine.downloadDefaultFolder)
    savingLabel.stringValue = settings.downloadLocation.asksWhereToSave ? "Asking where to save" : "Saving to \(place)"
    clearLink.isEnabled = model.items.contains { $0.state.isFinished && !$0.dangerType.needsSheet }
    if window?.firstResponder === listView, firstView !== listView { window?.makeFirstResponder(nil) }
    applyEmpty()
    footerVisibility(isDownloads)
    if hadList == scrollView.isHidden {        // the list came or went
      updateKeyViewLoop()
      if window?.firstResponder === window { window?.makeFirstResponder(firstView) }
    }
    content.needsLayout = true
    window?.setAccessibilityLabel(section.title)
  }

  private func updateRailCounts() {
    for item in railItems {
      item.count = switch item.section {
      case .archive: archive?.count
      case .downloads: model.items.count
      case .boosts: boosts?.count
      case .history, .spaces: nil
      }
    }
  }

  private var archiveViews: [NSView] { archive.map { [$0.view, $0.searchField, $0.filterButton] } ?? [] }

  private var spacesViews: [NSView] { spaces.map { [$0.view, $0.searchField] } ?? [] }

  /// The History's profile picker, while there is a profile to choose (#101).
  private func showProfilePicker() {
    guard let history else { return }
    let hadFocus = window?.firstResponder === history.profilePopUp
    history.profilePopUp.isHidden = section != .history || history.shownProfile == nil
    content.needsLayout = true
    if hadFocus, history.profilePopUp.isHidden { window?.makeFirstResponder(firstView) }
  }

  private var historyViews: [NSView] { history.map { [$0.view, $0.searchField] } ?? [] }
  private var boostsViews: [NSView] { boosts.map { [$0.view, $0.searchField] } ?? [] }

  private func footerVisibility(_ shown: Bool) {
    for view in [savingLabel, changeLink, clearLink] as [NSView] { view.isHidden = !shown }
  }

  private func applyEmpty() {
    let state = empty
    let flavor = content.archiveFlavor
    let showsEmpty = state != .none
    for view in [emptyTitle, emptyDetail, emptyGlyph, openFolderPill] as [NSView] { view.isHidden = !showsEmpty }
    emptyTile.isHidden = !showsEmpty
    scrollView.isHidden = showsEmpty || section != .downloads
    openFolderPill.isHidden = state != .noDownloads
    switch state {
    case .none: break
    case .noDownloads:
      emptyTitle.stringValue = "No downloads yet"
      emptyDetail.stringValue = "Files you download appear here."
      setEmptyGlyph("arrow.down.to.line", flavor)
    case .noMatches:
      emptyTitle.stringValue = "No results"
      emptyDetail.stringValue = "Nothing in Downloads matches \u{201C}\(filterText)\u{201D}."
      setEmptyGlyph("magnifyingglass", flavor)
    case .history:
      emptyTitle.stringValue = "History"
      emptyDetail.stringValue = "Pages you visit will be listed here."
      setEmptyGlyph("clock.arrow.circlepath", flavor)
    }
  }

  private func setEmptyGlyph(_ name: String, _ flavor: ThemeFlavor) {
    emptyGlyph.image = SymbolImageCache.shared.symbol(name, box: 20, color: ShellTokens.primaryText.resolve(flavor),
                                                      scale: content.shellBackingScale)
  }

  private func perform(_ action: DownloadRowAction, _ id: DownloadID) {
    guard let item = model.item(id) else { return }
    switch action {
    case .cancel: model.cancel(id)
    case .open:
      if item.dangerType.needsSheet { onReview?(id) } else { model.open(id) }
    case .showInFinder: model.showInFinder(id)
    case .retry: model.retry(id)
    case .remove: model.remove(id)
    case .review: onReview?(id)
    case .keep: model.keep(id)
    case .discard: model.discard(id)
    }
  }

  // MARK: Building

  private func buildContent(in window: NSWindow) {
    content.autoresizingMask = [.width, .height]
    content.frame = NSRect(origin: .zero, size: window.frame.size)
    content.onLayout = { [weak self] in self?.layoutContent() }
    content.onAppearanceChange = { [weak self] in self?.appearanceDidChange() }
    titleLabel.font = ShellType.bodyEmphasis.font
    titleLabel.hideFromAccessibility()             // the window title says it
    searchField.delegate = self
    undoReporter = FieldUndoReporter(searchField)
    searchField.setAccessibilityIdentifier(AXID.Downloads.librarySearch)
    searchField.cell?.setAccessibilityIdentifier(AXID.Downloads.librarySearch)
    for item in railItems {
      item.target = self
      item.action = #selector(railPressed(_:))
      content.addSubview(item)
    }
    listView.onAction = { [weak self] action, id in self?.perform(action, id) }
    listView.onDelete = { [weak self] id in self?.model.remove(id) }
    listView.onEscape = { [weak self] in self?.cancelOperation(nil) }
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.documentView = listView
    savingLabel.font = ShellType.caption.font
    savingLabel.lineBreakMode = .byTruncatingMiddle
    savingLabel.setAccessibilityIdentifier(AXID.Downloads.libraryFooter)
    changeLink.target = self
    changeLink.action = #selector(changePressed(_:))
    changeLink.setAccessibilityIdentifierWithCell(AXID.Downloads.libraryChange)
    clearLink.target = self
    clearLink.action = #selector(clearPressed(_:))
    clearLink.setAccessibilityIdentifierWithCell(AXID.Downloads.libraryClear)
    emptyTitle.font = ShellType.dialogTitle.font
    emptyTitle.alignment = .center
    emptyDetail.font = ShellType.caption.font
    emptyDetail.alignment = .center
    emptyDetail.isSelectable = false
    emptyTile.cornerRadius = ShellRadius.tile
    emptyTile.cornerCurve = .continuous
    emptyGlyph.imageScaling = .scaleNone
    openFolderPill.target = self
    openFolderPill.action = #selector(openFolderPressed(_:))
    openFolderPill.setAccessibilityIdentifierWithCell(AXID.Downloads.libraryOpenFolder)
    content.layer?.addSublayer(emptyTile)
    for view in [dragView, titleLabel, searchField, scrollView, savingLabel, changeLink, clearLink, emptyTitle, emptyDetail,
                 emptyGlyph, openFolderPill] as [NSView] {
      content.addSubview(view)
    }
    for view in archiveViews + spacesViews + historyViews + boostsViews { content.addSubview(view) }
    if let history { content.addSubview(history.profilePopUp) }
    for view in railItems { content.addSubview(view) }
    archive?.onCountChange = { [weak self] in self?.updateRailCounts() }
    archive?.onKeyViewsChange = { [weak self] in self?.updateKeyViewLoop() }
    spaces?.onKeyViewsChange = { [weak self] in self?.updateKeyViewLoop() }
    history?.onKeyViewsChange = { [weak self] in self?.updateKeyViewLoop() }
    boosts?.onCountChange = { [weak self] in self?.updateRailCounts() }
    boosts?.onKeyViewsChange = { [weak self] in self?.updateKeyViewLoop() }
    history?.onProfileChange = { [weak self] in self?.showProfilePicker() }
    window.contentView = content
    window.autorecalculatesKeyViewLoop = false
    updateKeyViewLoop()
    appearanceDidChange()
    reload()
    window.center()
  }

  /// Tab's order: the title bar, the rail, the section from top to bottom, and around again.
  private func updateKeyViewLoop() {
    let bar: [NSView], views: [NSView]
    switch section {
    case .archive:
      bar = archive.map { [$0.filterButton, $0.searchField] } ?? []
      views = archive?.keyViews ?? []
    case .spaces:
      bar = [shownSearchField]
      views = spaces?.keyViews ?? []
    case .history where history != nil:
      bar = history.map { [$0.profilePopUp, $0.searchField] } ?? []
      views = history?.keyViews ?? []
    case .boosts:
      bar = [shownSearchField]
      views = boosts?.keyViews ?? []
    case .downloads, .history:
      bar = [searchField]
      views = [listView, changeLink, clearLink, openFolderPill]
    }
    let loop = bar + railItems + views
    for (index, view) in loop.enumerated() { view.nextKeyView = loop[(index + 1) % loop.count] }
    window?.initialFirstResponder = firstView ?? railItems.first { $0.section == section }
  }

  @objc private func railPressed(_ sender: LibraryRailItem) { select(sender.section) }
  @objc private func changePressed(_ sender: Any?) { onChangeLocation?() }
  @objc private func clearPressed(_ sender: Any?) { model.clearList() }
  @objc private func openFolderPressed(_ sender: Any?) { openFolder(model.engine.downloadDefaultFolder) }

  private func appearanceDidChange() {
    let flavor = content.archiveFlavor
    titleLabel.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    savingLabel.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    emptyTitle.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    emptyDetail.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    ArchiveMotion.set { emptyTile.backgroundColor = DownloadsTokens.rowFill.resolve(flavor).cgColor }
    searchField.restyle()
    applyEmpty()
  }

  private func layoutContent() {
    guard let window, let contentView = window.contentView else { return }
    let bounds = contentView.bounds
    let bar = DownloadsMetrics.barHeightWindow
    dragView.frame = bounds
    (window as? LibraryWindow)?.layoutTrafficLights()
    titleLabel.sizeToFit()
    titleLabel.frame.origin = NSPoint(x: DownloadsMetrics.titleLeading,
                                      y: ((bar - titleLabel.frame.height) / 2).rounded())
    let fieldWidth = DownloadsMetrics.searchWidth(window: bounds.width)
    let field = NSRect(x: bounds.width - DownloadsMetrics.titleBarTrailing - fieldWidth,
                       y: ((bar - ArchiveMetrics.fieldHeight) / 2).rounded(),
                       width: fieldWidth, height: ArchiveMetrics.fieldHeight)
    searchField.frame = field
    var y = bar + 6
    for item in railItems {
      item.frame = NSRect(x: DownloadsMetrics.railMargin, y: y, width: DownloadsMetrics.railItemWidth,
                          height: DownloadsMetrics.railRow)
      y += DownloadsMetrics.railRow + 2
    }
    let mainX = DownloadsMetrics.railWidth
    if let archive {
      let button = ArchiveMetrics.filterButtonSize
      archive.searchField.frame = field
      archive.filterButton.frame = NSRect(x: field.minX - ArchiveMetrics.fieldToFilterButton - button,
                                          y: ((bar - button) / 2).rounded(), width: button, height: button)
      archive.view.frame = NSRect(x: mainX, y: bar, width: bounds.width - mainX, height: max(0, bounds.height - bar))
    }
    if let spaces {
      spaces.searchField.frame = field
      spaces.view.frame = NSRect(x: mainX, y: bar, width: bounds.width - mainX, height: max(0, bounds.height - bar))
    }
    if let history {
      history.searchField.frame = field
      let picker = history.profilePopUp.intrinsicContentSize
      let width = min(picker.width, HistoryMetrics.profileWidth)
      history.profilePopUp.frame = NSRect(x: field.minX - ArchiveMetrics.fieldToFilterButton - width,
                                          y: ((bar - picker.height) / 2).rounded(), width: width, height: picker.height)
      history.view.frame = NSRect(x: mainX, y: bar, width: bounds.width - mainX, height: max(0, bounds.height - bar))
    }
    if let boosts {
      boosts.searchField.frame = field
      boosts.view.frame = NSRect(x: mainX, y: bar, width: bounds.width - mainX, height: max(0, bounds.height - bar))
    }
    let footer = section == .downloads ? DownloadsMetrics.footerHeight : 0
    let mainFrame = NSRect(x: mainX, y: bar, width: bounds.width - mainX, height: max(0, bounds.height - bar - footer))
    scrollView.frame = NSRect(x: mainX, y: bar, width: mainFrame.width - 10, height: mainFrame.height)
    listView.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width, height: max(scrollView.contentSize.height, listView.contentHeight))
    let footerTop = bounds.height - DownloadsMetrics.footerHeight
    savingLabel.sizeToFit()
    let footerRect = NSRect(x: mainX + 16, y: footerTop, width: bounds.width - mainX - 32,
                            height: DownloadsMetrics.footerHeight)
    // Quiet buttons: their text keeps the margins, not their edges.
    let clear = ButtonGroup(extra: [clearLink]), change = ButtonGroup(extra: [changeLink])
    clear.placeRow(in: footerRect.offsetBy(dx: clearLink.textInset, dy: 0), at: .trailing)
    let room = max(0, clearLink.frame.minX - footerRect.minX - change.rowWidth - 24)
    savingLabel.frame = NSRect(x: footerRect.minX, y: (footerRect.midY - 8).rounded(),
                               width: min(savingLabel.frame.width, room), height: 16)
    change.placeRow(in: NSRect(x: savingLabel.frame.maxX + 2, y: footerTop, width: change.rowWidth,
                               height: footerRect.height), at: .leading)
    // The empty state, centered in the main area.
    let center = NSPoint(x: mainFrame.midX, y: mainFrame.midY)
    let pillHeight = openFolderPill.isHidden ? 0 : ArchiveMetrics.pillHeight + 14
    let blockHeight: CGFloat = 44 + 12 + 20 + 4 + 34 + pillHeight
    var top = center.y - blockHeight / 2
    emptyTile.frame = CGRect(x: center.x - 22, y: top, width: 44, height: 44)
    emptyGlyph.frame = NSRect(x: center.x - 10, y: top + 12, width: 20, height: 20)
    top += 44 + 12
    emptyTitle.sizeToFit()
    emptyTitle.frame = NSRect(x: center.x - 160, y: top, width: 320, height: 20)
    top += 24
    emptyDetail.frame = NSRect(x: center.x - 160, y: top, width: 320, height: 34)
    top += 34 + 14
    let pillWidth = openFolderPill.intrinsicContentSize.width
    openFolderPill.frame = NSRect(x: center.x - pillWidth / 2, y: top, width: pillWidth, height: ArchiveMetrics.pillHeight)
  }
}

/// The window's content: lays itself out through the controller and reports appearance changes.
@MainActor
final class LibraryContentView: NSView {
  var onLayout: (@MainActor () -> Void)?
  var onAppearanceChange: (@MainActor () -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.backgroundColor = AlertTokens.dialogSurface.resolve(archiveFlavor).cgColor
  }

  override func layout() {
    super.layout()
    onLayout?()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    onAppearanceChange?()
  }
}
