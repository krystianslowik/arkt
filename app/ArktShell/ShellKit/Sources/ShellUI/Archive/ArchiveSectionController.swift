import AppKit

/// The Archive in the Library window (#1199; E5c, #111; behavior design/archive-search, look design/look-2027 group 8):
/// the first section, with its search field and filter button in the title bar while it shows, filter chips, the
/// one-time education banner, the archived items by day in rows that load further pages as the list scrolls, Clear
/// Archive and the count in the footer. Restore is on the selected row; with several selected it is in the footer.
///
/// Searching and filtering run in the data source's store, off the main actor; the section only awaits pages and
/// reloads the table, and a row never decodes or measures more than its own title. While on screen it refreshes when
/// the data source reports a change (an entry archived or its archive write landed, #88). Every opening starts
/// unfiltered with an empty search. Not a hot path, but AppKit and Core Animation only, never a SwiftUI list.
///
/// The Library (`LibraryWindowController`) places `view`, `searchField` and `filterButton`, hides them while another
/// section shows, and calls `open(startsOver:)`.
@MainActor
public final class ArchiveSectionController: NSObject, NSTableViewDataSource, NSTableViewDelegate,
  NSSearchFieldDelegate {
  private let archiveTable = ArchiveTableView(frame: .zero)
  public var tableView: NSTableView { archiveTable }
  private(set) lazy var view = ArchiveSectionView(table: archiveTable, scrollView: scrollView)
  /// On the one selected row.
  let restorePill = ArchivePillButton(style: .primary, title: "Restore", metrics: .small)
  public var restoreButton: NSButton { restorePill }
  /// On the row under the pointer, when that is not the selected one.
  let hoverRestoreButton = ShellIconButton(symbol: "arrow.uturn.backward", label: "Restore", size: ControlStyle.small)
  /// "Restore 3 Items", in the footer.
  let restoreSeveralPill = ArchivePillButton(style: .primary, title: "Restore")
  /// "42 items", "3 results", "3 of 42 items", plus unreadable items or the load failure; "3 of 42 selected".
  public let footerLabel: NSTextField = TokenLabel(labelWithString: "")
  let searchField = ArchiveSearchField(frame: .zero)
  private var undoReporter: FieldUndoReporter?
  let filterButton = ArchiveFilterButton(frame: .zero)
  let clearLink = ArchiveLinkButton(style: .destructive, title: "Clear Archive...", fontSize: 13)
  let chipStrip = ArchiveChipStrip(frame: .zero)
  let emptyState = ArchiveEmptyStateView(frame: .zero)
  private(set) var bannerView: ArchiveBannerView?
  private(set) var clearSheet: ArchiveClearSheet?
  /// The section's toasts (the cleared confirmation), 16 pt above the footer.
  public let toasts = ToastPresenter()
  let toastView = ToastView(frame: .zero)

  /// The rows on screen, newest first.
  public private(set) var rows: [ArchiveRow] = []
  /// The table's lines: the days, rows, the tabs shown under opened folders, and the auto-load row.
  private(set) var entries: [ArchiveListEntry] = []
  /// The search and filters in effect.
  public private(set) var query = ArchiveQuery()
  /// The load started by `open(startsOver:)`, a search, a filter or auto-load; tests await it.
  public private(set) var pendingLoad: Task<Void, Never>?
  /// The generation of a refresh that is scheduled and has not begun to read: it reads later changes too.
  private var waitingRefresh: Int?
  /// More pages may exist beyond `rows`.
  public private(set) var mayHaveMore = false
  /// The next page is loading (the auto-load row shows).
  public var isLoadingMore: Bool { load.phase == .nextPage }
  /// What is loading, and the list it is loading for; tests read it.
  private(set) var load = ArchiveLoad()
  /// The ids of the rows as the table has them, for the time between a change of `rows` and the table's reload.
  private var shownIDs: [UUID] = []
  /// A page is being put on screen: the selection it restores is not the user's.
  private var isApplying = false
  /// The debounce between a keystroke and the search it starts (design section 4).
  public var searchDebounce: Duration = .milliseconds(150)
  /// Open Settings in the education banner (Settings > Spaces); the link is hidden while nil.
  public var onOpenSettings: (@MainActor () -> Void)?

  private let dataSource: any ArchiveListDataSource
  /// Every archived item, for the rail; nil until one is counted.
  public private(set) var count: Int? { didSet { if count != oldValue { onCountChange?() } } }
  var onCountChange: (@MainActor () -> Void)?
  /// The views Tab reaches changed.
  var onKeyViewsChange: (@MainActor () -> Void)?
  /// Has VoiceOver say something; tests replace it.
  var announce: @MainActor (String, NSView) -> Void = { text, element in
    NSAccessibility.post(element: element, notification: .announcementRequested, userInfo: [
      .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
    ])
  }
  /// The time and the calendar the days and times are read in; tests set them.
  var now: @MainActor () -> Date = { Date() }
  var calendar: @MainActor () -> Calendar = {
    var calendar = Calendar.autoupdatingCurrent
    calendar.locale = .autoupdatingCurrent
    return calendar
  }
  private lazy var clock = ArchiveClock(calendar: calendar())
  private var clockObservers: [NSObjectProtocol] = []
  private var countTask: Task<Void, Never>?
  private var countIsStale = false

  private let scrollView = NSScrollView(frame: .zero)
  private var total: Int? { didSet { if let total { count = total } } }
  private var matching: Int?
  private var unreadable = 0
  /// nil: not listed yet, or they could not be listed.
  private var keptCopies: [ArchiveKeptCopy]?
  private var failed = false
  /// Favicons by id, decoded off the main actor when their bytes arrive (#605); rows show their letter until then.
  private var favicons: [UUID: NSImage] = [:]
  private let faviconLoader = FaviconImageLoader<UUID>()
  private var requestedFavicons: Set<UUID> = []
  private var searchTask: Task<Void, Never>?

  public init(dataSource: any ArchiveListDataSource) {
    self.dataSource = dataSource
    super.init()
    buildContent()
    // Accessibility rows read `rows`, not row views: one announcement per item (title, then place, date and reason,
    // #91), and nothing is built for a row that was never laid out.
    archiveTable.axProxyRows.content = { [weak self] row in self?.accessibilityContent(row: row) }
    archiveTable.axProxyRows.children = { [weak self] row in self?.accessibilityButtons(row: row) ?? [] }
    dataSource.onChange = { [weak self] in self?.dataSourceDidChange() }
    // Midnight, another time zone, another language or clock: the days and times are other ones.
    for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
                 NSLocale.currentLocaleDidChangeNotification] {
      clockObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in MainActor.assumeIsolated { self?.clockDidChange() }
      })
    }
  }

  isolated deinit { clockObservers.forEach(NotificationCenter.default.removeObserver) }

  var window: NSWindow? { view.window }
  /// The section is what the Library shows now.
  private var isOnScreen: Bool { window?.isVisible == true && !view.isHidden }

  // MARK: Showing and loading

  /// The Library shows the section: loads the first page (and the education banner, when it is due) again.
  /// `startsOver`: it was not on screen before, so it starts unfiltered with an empty search.
  func open(startsOver: Bool) {
    if startsOver { resetQuery() }
    pendingLoad = Task { [weak self] in
      guard let self else { return }
      if self.bannerView == nil, let banner = await self.dataSource.educationBanner() { self.installBanner(banner) }
      await self.reload()
    }
  }

  /// Another section shows now: a search that waits for the end of the typing does not start any more.
  func leave() { searchTask?.cancel() }

  /// Says `text`, unless another section shows.
  private func say(_ text: String, from element: NSView) {
    if isOnScreen { announce(text, element) }
  }

  /// Counts the archive for the rail while another section shows; changes meanwhile are counted once more.
  func refreshCount() {
    countIsStale = true
    guard countTask == nil else { return }
    countTask = Task { [weak self] in
      while let self, self.countIsStale {
        self.countIsStale = false
        let count = await self.dataSource.count()
        if let count, !self.isOnScreen { self.count = count }
      }
      self?.countTask = nil
    }
  }

  /// Loads the first page with the current query, starting over. A reload overtaken by a newer one is dropped. When the
  /// archive changes meanwhile, the page shows and the list is read again before the load ends, so whoever awaits it
  /// (Clear Archive's count) sees the change.
  public func reload() async {
    load.send(.startOver)
    let generation = load.generation
    var page = await dataSource.loadPage()
    while load.accepts(generation: generation), load.phase == .firstPage(changed: true) {
      load.send(.readingChange)
      apply(page)
      page = await dataSource.refresh()
    }
    land(page, generation: generation)
  }

  /// Loads the next page, unless something is loading already.
  public func loadMore() async {
    guard load.phase == .idle || load.phase == .failed else { return }
    load.send(.loadMore)
    await loadNextPage(generation: load.generation)
  }

  /// Reads the next page of the list `generation` stands for. When the list started over since, the data source is
  /// not even asked: its newest load wins, so a late one would overtake the new list's first page.
  private func loadNextPage(generation: Int) async {
    guard load.accepts(generation: generation) else { return }
    land(await dataSource.loadMore(), generation: generation)
  }

  /// Ends the load started under `generation` and shows its page, unless the list started over since.
  private func land(_ page: ArchiveListPage, generation: Int) {
    guard load.accepts(generation: generation) else { return }
    load.send(.landed(generation: generation, failed: page.failed))
    apply(page)
  }

  /// Escape's first use: true when there was a search to clear.
  func clearSearchText() -> Bool {
    guard !searchField.stringValue.isEmpty else { return false }
    clearSearch()
    return true
  }

  /// The list changed elsewhere: on screen, read it again at the loaded depth; beside another section, only count it;
  /// in a closed window, nothing (`open(startsOver:)` reloads).
  /// When the list starts over before the refresh begins, that load reads the change, and the refresh must not
  /// overtake it. While a first page loads, that load takes the change over. Changes in one turn (an undo of many rows)
  /// are read once.
  private func dataSourceDidChange() {
    guard isOnScreen else {
      if window?.isVisible == true { refreshCount() }
      return
    }
    if case .firstPage = load.phase {
      load.send(.changed)
      return
    }
    let generation = load.generation
    guard waitingRefresh != generation else { return }
    waitingRefresh = generation
    pendingLoad = Task { [weak self] in
      guard let self else { return }
      if self.waitingRefresh == generation { self.waitingRefresh = nil }
      guard self.load.accepts(generation: generation) else { return }
      let page = await self.dataSource.refresh()
      guard self.load.accepts(generation: generation) else { return }
      self.load.send(.refreshed(failed: page.failed))
      self.apply(page)
    }
  }

  // MARK: Search

  /// Sets the search text, as typing does, and searches after the debounce. Tests await `pendingLoad`.
  public func setSearchText(_ text: String) {
    if searchField.stringValue != text { searchField.stringValue = text }
    scheduleSearch()
  }

  /// Typing on cancels the pause before a search, never a search that is being read: its rows show until the next
  /// ones arrive, where a cancelled read would show as a failure (#1008).
  private func scheduleSearch() {
    searchTask?.cancel()
    let text = searchField.stringValue
    let debounce = searchDebounce
    let task = Task { [weak self] in
      if debounce > .zero {
        do { try await Task.sleep(for: debounce) } catch { return }
      }
      guard let self, !Task.isCancelled else { return }
      self.searchTask = nil
      await self.run(ArchiveQuery(text: text, space: self.query.space, closeType: self.query.closeType))
    }
    searchTask = task
    pendingLoad = task
  }

  private func clearSearch() {
    searchTask?.cancel()
    searchField.stringValue = ""
    pendingLoad = Task { [weak self] in
      guard let self else { return }
      await self.run(ArchiveQuery(space: self.query.space, closeType: self.query.closeType))
    }
  }

  /// Applies `query` and loads its first page; the list starts at the top.
  private func run(_ newQuery: ArchiveQuery) async {
    query = newQuery
    dataSource.setQuery(newQuery)
    updateChips(animated: true)
    await reload()
    tableView.scrollRowToVisible(0)
  }

  /// Back to unfiltered with an empty search, for `open(startsOver:)`, which loads the first page once the banner is
  /// settled; a load of the old query that returns before that is dropped.
  private func resetQuery() {
    load.send(.startOver)
    searchTask?.cancel()
    searchField.stringValue = ""
    query = ArchiveQuery()
    dataSource.setQuery(query)
    updateChips(animated: false)
  }

  public func controlTextDidChange(_ obj: Notification) {
    guard (obj.object as? NSSearchField) === searchField else { return }
    scheduleSearch()
  }

  /// In the search field: Escape clears a query (then closes, with an empty one); Down moves to the first row.
  public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard control === searchField else { return false }
    switch selector {
    case #selector(NSResponder.cancelOperation(_:)):
      if !clearSearchText() { window?.performClose(nil) }
      return true
    case #selector(NSResponder.moveDown(_:)):
      guard !rows.isEmpty else { return true }           // no list to go to: typing goes on
      window?.makeFirstResponder(tableView)
      if archiveTable.selectedRow < 0 { archiveTable.moveSelection(by: 1) }
      return true
    case #selector(NSResponder.insertNewline(_:)):
      return true
    default:
      return false
    }
  }

  // MARK: Filters

  /// Sets the Space filter (nil: Everywhere) and reloads.
  public func setSpaceFilter(_ space: ArchiveSpaceFilter?) {
    var next = query
    next.space = space
    startFilterLoad(next)
  }

  /// Sets the close-type filter (nil: Closed and Auto Archived) and reloads.
  public func setCloseTypeFilter(_ closeType: ArchiveCloseType?) {
    var next = query
    next.closeType = closeType
    startFilterLoad(next)
  }

  @objc func clearFiltersPressed(_ sender: Any?) {
    startFilterLoad(ArchiveQuery(text: query.text))
  }

  private func startFilterLoad(_ next: ArchiveQuery) {
    guard next != query else { return }
    pendingLoad = Task { [weak self] in await self?.run(next) }
  }

  /// The filter menu (design section 5): a Space section (Everywhere, each Space with its color dot, Little Arkt)
  /// and a Close Type section, one checkmark per section. Native items only.
  func makeFilterMenu() -> NSMenu {
    let menu = NSMenu(title: "Filter")
    menu.autoenablesItems = false
    let flavor = view.archiveFlavor
    let scale = window?.backingScaleFactor ?? 2
    menu.addItem(.sectionHeader(title: "Space"))
    menu.addItem(filterItem("Everywhere", checked: query.space == nil) { $0.setSpaceFilter(nil) })
    for option in dataSource.spaceOptions {
      let item = filterItem(option.title, checked: query.space == .space(option.id)) {
        $0.setSpaceFilter(.space(option.id))
      }
      item.image = ArchiveGlyphs.dot(option.color ?? ShellTokens.sidebarForeground.resolve(flavor), size: 10,
                                     scale: scale)
      menu.addItem(item)
    }
    let little = filterItem("Little Arkt", checked: query.space == .littleArkt) { $0.setSpaceFilter(.littleArkt) }
    let glyph = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?
      .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular))
    glyph?.isTemplate = true
    little.image = glyph
    menu.addItem(little)
    menu.addItem(.separator())
    menu.addItem(.sectionHeader(title: "Close Type"))
    menu.addItem(filterItem("Closed and Auto Archived", checked: query.closeType == nil) {
      $0.setCloseTypeFilter(nil)
    })
    for type in ArchiveCloseType.allCases {
      menu.addItem(filterItem(type.title, checked: query.closeType == type) { $0.setCloseTypeFilter(type) })
    }
    return menu
  }

  private func filterItem(_ title: String, checked: Bool,
                          _ choose: @escaping @MainActor (ArchiveSectionController) -> Void) -> NSMenuItem {
    let item = ArchiveFilterMenuItem(title: title, action: #selector(filterMenuItemChosen(_:)), keyEquivalent: "")
    item.target = self
    item.state = checked ? .on : .off
    item.choose = choose
    return item
  }

  @objc private func filterMenuItemChosen(_ sender: NSMenuItem) {
    (sender as? ArchiveFilterMenuItem)?.choose?(self)
  }

  @objc func filterButtonPressed(_ sender: Any?) {
    let menu = makeFilterMenu()
    // Below the button, from its leading edge: the search field after it leaves the room.
    let bounds = filterButton.bounds
    let y = filterButton.isFlipped ? bounds.height + 4 : -4
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: filterButton)
  }

  /// One chip per active filter, plus Clear Filters; the strip fades in and out (layout never animates).
  private func updateChips(animated: Bool) {
    var chips: [ArchiveChipView] = []
    switch query.space {
    case .space(let id)?:
      let option = dataSource.spaceOptions.first { $0.id == id }
      let title = option?.title ?? "Space"
      let chip = ArchiveChipView(name: title, mark: .dot(option?.color), identifier: AXID.Archive.chip(title))
      chip.onRemove = { [weak self] in self?.setSpaceFilter(nil) }
      chips.append(chip)
    case .littleArkt?:
      let chip = ArchiveChipView(name: "Little Arkt", mark: .symbol("macwindow"),
                                 identifier: AXID.Archive.chip("Little Arkt"))
      chip.onRemove = { [weak self] in self?.setSpaceFilter(nil) }
      chips.append(chip)
    case nil:
      break
    }
    if let type = query.closeType {
      let glyph = type == .closed ? "xmark.square" : "clock.arrow.circlepath"
      let chip = ArchiveChipView(name: type.title, mark: .symbol(glyph), identifier: AXID.Archive.chip(type.title))
      chip.onRemove = { [weak self] in self?.setCloseTypeFilter(nil) }
      chips.append(chip)
    }
    chipStrip.setChips(chips)
    chipStrip.setShown(!chips.isEmpty, animated: animated)
    filterButton.isActive = query.hasFilters
    let count = (query.space == nil ? 0 : 1) + (query.closeType == nil ? 0 : 1)
    let active = "\(count) \(count == 1 ? "filter" : "filters") active"
    filterButton.setAccessibilityValueWithCell(count == 0 ? nil : active)
    view.needsLayout = true
    onKeyViewsChange?()
  }

  // MARK: Applying pages

  /// Applies a page; the selected rows stay selected when they are still listed.
  private func apply(_ page: ArchiveListPage) {
    let selected = selectedIDs
    rows = page.rows
    mayHaveMore = page.mayHaveMore
    total = page.total
    matching = page.matching
    unreadable = page.unreadable
    keptCopies = page.keptCopies
    failed = page.failed
    showRows(selecting: selected, showsLoading: isLoadingMore)
    loadFavicons()
    checkAutoLoad()
  }

  /// Puts `rows` in the table with today's day headings, and selects the items of `selected` that are listed.
  private func showRows(selecting selected: Set<UUID>, showsLoading: Bool) {
    isApplying = true
    defer { isApplying = false }
    let keyboardItem = itemIndex(archiveTable.keyboardRow).map { shownIDs[$0] }
    entries = ArchiveListEntry.lines(for: rows, now: now(), calendar: calendar())
    if showsLoading { entries.append(.loading) }
    shownIDs = rows.map(\.id)
    tableView.reloadData()
    var chosen = IndexSet()
    if !selected.isEmpty || keyboardItem != nil {
      for (line, entry) in entries.enumerated() {
        guard let id = entry.itemIndex.map({ shownIDs[$0] }) else { continue }
        if selected.contains(id) { chosen.insert(line) }
        if id == keyboardItem { archiveTable.keepKeyboard(at: line) }
      }
    }
    if chosen != tableView.selectedRowIndexes { tableView.selectRowIndexes(chosen, byExtendingSelection: false) }
    updateFooter()
    updateEmptyState()
    updateRestoreButtons()
  }

  /// The day, the time zone or the way times are written changed.
  private func clockDidChange() {
    clock = ArchiveClock(calendar: calendar())
    showRows(selecting: selectedIDs, showsLoading: entries.last == .loading)
  }

  /// The footer's count, the unreadable note or the failure.
  private func updateFooter() {
    var text: String
    let selected = tableView.numberOfSelectedRows
    if selected > 1 {
      text = "\(selected.formatted()) of \((matching ?? total ?? rows.count).formatted()) selected"
    } else if failed {
      text = "The Archive could not be read."
    } else {
      text = Self.countText(query: query, shown: rows.count, total: total, matching: matching)
      if unreadable > 0 {
        let note = "\(unreadable) \(unreadable == 1 ? "item" : "items") could not be read"
        text = text.isEmpty ? note : "\(text), \(note)"
      }
    }
    if footerLabel.stringValue != text {
      footerLabel.stringValue = text
      if !text.isEmpty { say(text, from: footerLabel) }
    }
    footerLabel.isHidden = text.isEmpty
    clearLink.isEnabled = (total ?? rows.count) > 0 || keptCopies?.isEmpty == false
    restoreSeveralPill.isHidden = selected < 2
    restoreSeveralPill.isEnabled = dataSource.canRestore
    if selected > 1 { restoreSeveralPill.title = "Restore \(selected.formatted()) Items" }
    view.needsLayout = true
  }

  /// "42 items" unfiltered, "3 results" while searching, "3 of 42 items" while only filters narrow the list; empty
  /// when nothing matches.
  static func countText(query: ArchiveQuery, shown: Int, total: Int?, matching: Int?) -> String {
    let matches = matching ?? shown
    let all = total ?? shown
    func items(_ n: Int) -> String { n == 1 ? "1 item" : "\(n.formatted()) items" }
    if query.hasText { return matches == 0 ? "" : (matches == 1 ? "1 result" : "\(matches.formatted()) results") }
    if query.hasFilters { return matches == 0 ? "" : "\(matches.formatted()) of \(items(all))" }
    return all == 0 ? "" : items(all)
  }

  /// Not while more may come: a restore of every loaded row leaves a list that is read again.
  private func updateEmptyState() {
    let empty = rows.isEmpty && !failed && !mayHaveMore
    emptyState.isHidden = !empty
    guard empty else { return }
    if query.hasText {
      emptyState.show(title: "No Results",
                      detail: "Nothing in the Archive matches \u{201C}\(query.text.trimmingCharacters(in: .whitespaces))\u{201D}.",
                      symbol: "magnifyingglass")
    } else if query.hasFilters {
      emptyState.show(title: "No Results", detail: "Nothing in the Archive matches these filters.",
                      symbol: "line.3.horizontal.decrease")
    } else {
      emptyState.show(title: "No Archived Tabs", detail: "Tabs you close appear here, ready to restore.",
                      symbol: "archivebox")
    }
  }

  // MARK: Auto-load

  /// Starts the next page when the list shows a row within 10 of its end (design section 11), unless a page is loading
  /// or the last read failed.
  func checkAutoLoad() {
    guard mayHaveMore, load.phase == .idle, !rows.isEmpty, isOnScreen else { return }
    let visible = tableView.rows(in: tableView.visibleRect)
    let lastVisible = visible.length > 0 ? visible.location + visible.length - 1 : -1
    let lastSelected = tableView.selectedRow
    guard max(lastVisible, lastSelected) >= entries.count - 1 - ArchiveMetrics.autoLoadDistance else { return }
    load.send(.loadMore)
    let generation = load.generation
    entries.append(.loading)
    tableView.insertRows(at: [entries.count - 1], withAnimation: [])
    pendingLoad = Task { [weak self] in await self?.loadNextPage(generation: generation) }
  }

  /// The list moved, by the user or because its height changed.
  @objc private func listDidScroll(_ notification: Notification) {
    archiveTable.hoverUnderPointer()
    checkAutoLoad()
  }

  @objc private func userDidScroll(_ notification: Notification) { userDidMove() }

  /// The user scrolled or pressed a navigation key: a failed load is tried again when the end is near.
  private func userDidMove() {
    load.send(.retry)
    checkAutoLoad()
  }

  // MARK: Favicons

  /// Asks the data source once per id for stored favicons of the rows (and the tabs under opened folders); rows
  /// show their letter tile until an image arrives, then only the visible rows reload.
  private func loadFavicons() {
    var wanted: Set<UUID> = []
    for row in rows {
      if case .tab = row.kind, !requestedFavicons.contains(row.id) { wanted.insert(row.id) }
      for child in row.matchedChildren where !requestedFavicons.contains(child.id) { wanted.insert(child.id) }
    }
    guard !wanted.isEmpty else { return }
    requestedFavicons.formUnion(wanted)
    Task { [weak self] in
      guard let self else { return }
      let loaded = await self.dataSource.favicons(for: wanted)
      guard !loaded.isEmpty else { return }
      self.faviconLoader.load(loaded) { [weak self] images in self?.applyFavicons(images) }
    }
  }

  /// Stores decoded favicons, then draws the rows there are again.
  private func applyFavicons(_ images: [UUID: NSImage?]) {
    for (id, image) in images { favicons[id] = image }
    redrawCells()
  }

  /// Fills the cells that exist again, in place: their rows keep the buttons they hold.
  private func redrawCells() {
    tableView.enumerateAvailableRowViews { rowView, row in
      guard rowView.numberOfColumns > 0, let cell = rowView.view(atColumn: 0) as? NSView else { return }
      self.fill(cell, row: row)
    }
  }

  /// Tests: how favicons are decoded (production: off the main actor).
  var faviconDecoder: FaviconDecoder {
    get { faviconLoader.decoder }
    set { faviconLoader.decoder = newValue }
  }

  /// Tests: returns once every favicon requested so far is decoded and shown.
  func settleFaviconDecodes() async { await faviconLoader.settle() }

  // MARK: Restore

  /// Restore on the row, Restore 3 Items and Return: restores what is selected.
  @objc public func restoreSelected(_ sender: Any?) {
    restore(lines: tableView.selectedRowIndexes)
  }

  /// The item the last single click on the list hit; nil once something was restored. The list moves up under a still
  /// pointer then, so the second half of a double-click on Restore hits the next item.
  private var clickedItem: UUID?

  /// The first click of what may become a double-click.
  func rowClicked(_ row: Int) { clickedItem = itemIndex(row).map { rows[$0].id } }

  /// A double-click restores the item both clicks hit.
  func rowDoubleClicked(at row: Int) {
    guard let clickedItem, let item = itemIndex(row), rows[item].id == clickedItem else { return }
    restore(lines: [row])
  }

  /// Double-click: the clicked row; without a mouse event (keyboard, tests), the selected row.
  @objc func rowDoubleClicked(_ sender: Any?) {
    let isMouse = NSApp.currentEvent.map { [.leftMouseDown, .leftMouseUp].contains($0.type) } ?? false
    if tableView.clickedRow >= 0 {
      rowDoubleClicked(at: tableView.clickedRow)
    } else if !isMouse, tableView.selectedRow >= 0 {
      restore(lines: [tableView.selectedRow])
    }
  }

  /// The button on the row under the pointer, whatever is selected. The next row comes under the pointer.
  @objc func restoreHovered(_ sender: Any?) {
    let event = NSApp.currentEvent.flatMap { [.leftMouseDown, .leftMouseUp].contains($0.type) ? $0 : nil }
    restoreHovered(clickCount: event?.clickCount ?? 1)
  }

  /// The second click of a double-click is not meant for the next row.
  func restoreHovered(clickCount: Int) {
    let row = archiveTable.hoveredRow
    guard row >= 0, clickCount < 2 else { return }
    restore(lines: [row])
    archiveTable.hover(row)
  }

  private func itemIndex(_ row: Int) -> Int? { entries.indices.contains(row) ? entries[row].itemIndex : nil }

  private var selectedIDs: Set<UUID> {
    Set(tableView.selectedRowIndexes.compactMap { itemIndex($0).map { shownIDs[$0] } })
  }

  private func restore(lines: IndexSet) {
    let ids = lines.compactMap { itemIndex($0).map { rows[$0].id } }
    guard dataSource.canRestore, let first = ids.first else { return }
    let selected = selectedIDs
    let gone = ids.count > 1 ? dataSource.restore(ids) : dataSource.restore(first) ? [first] : []
    guard !gone.isEmpty else { return }
    clickedItem = nil
    rows.removeAll { gone.contains($0.id) }
    total = total.map { max(0, $0 - gone.count) }
    matching = matching.map { max(0, $0 - gone.count) }
    // The loading row stays as long as the table has it: a reload may have replaced its load already (#1008).
    showRows(selecting: selected, showsLoading: entries.last == .loading)
  }

  /// The row that has `restorePill`, and the one that has `hoverRestoreButton`; -1: none.
  private var restoreRow: Int { tableView.numberOfSelectedRows == 1 ? tableView.selectedRow : -1 }
  private var hoverRestoreRow: Int {
    let row = archiveTable.hoveredRow
    return tableView.numberOfSelectedRows > 1 || row == restoreRow ? -1 : row
  }

  /// Puts the two buttons on their rows. With several rows selected neither shows: the footer's one restores them all.
  private func updateRestoreButtons() {
    restorePill.isEnabled = dataSource.canRestore && restoreRow >= 0
    hoverRestoreButton.isEnabled = dataSource.canRestore
    let hadFocus = window?.firstResponder === restorePill
    var isPlaced = false
    tableView.enumerateAvailableRowViews { rowView, row in
      guard let rowView = rowView as? ArchiveRowView, let button = self.button(row) else { return }
      if button === self.restorePill { isPlaced = true }
      rowView.setButton(button)
    }
    tableView.enumerateAvailableRowViews { rowView, row in
      guard let rowView = rowView as? ArchiveRowView, rowView.button != nil, self.button(row) == nil else { return }
      rowView.setButton(nil)
    }
    if !isPlaced { restorePill.removeFromSuperview() }
    if hadFocus, !isPlaced { window?.makeFirstResponder(tableView) }
  }

  private func button(_ row: Int) -> NSButton? {
    row < 0 ? nil : row == restoreRow ? restorePill : row == hoverRestoreRow ? hoverRestoreButton : nil
  }

  // MARK: Clear Archive

  /// Clear Archive (BH-087): asks first in a sheet; on Clear Archive, empties the archive and confirms with a toast.
  /// The sheet offers to delete the kept copies too, and asks only about them when the archive is empty (#1087). An
  /// archive that could not be read is not empty: a copy may be the only good data then, so nothing offers to delete
  /// it.
  public func confirmClearArchive() {
    guard clearSheet == nil, let window else { return }
    if failed || (total == nil && rows.isEmpty), keptCopies?.isEmpty != true {
      toasts.show(Toast(text: "The Archive could not be read.", kind: .error))
      return
    }
    if total == 0, keptCopies == nil {                       // nothing to clear, and no copy to ask about
      toasts.show(Toast(text: ArchiveClearSheet.unlistedNote, kind: .error))
      return
    }
    let sheet = ArchiveClearSheet(count: total ?? rows.count, hiddenByFilters: query.hasText || query.hasFilters,
                                  keptCopies: keptCopies)
    sheet.onFinish = { [weak self, weak sheet] confirmed in
      guard let self, let sheet else { return }
      let (clears, copies) = (sheet.clearsArchive, sheet.copiesToDelete)
      self.clearSheet = nil
      guard confirmed else { return }
      self.pendingLoad = Task { [weak self] in
        await self?.clearArchive(clears, deleting: copies)
      }
    }
    clearSheet = sheet
    sheet.begin(on: window)
  }

  @objc func clearLinkPressed(_ sender: Any?) { confirmClearArchive() }

  /// The copies go last, and only when the archive was emptied: they may be the only other place its items are in.
  private func clearArchive(_ clears: Bool, deleting copies: [ArchiveKeptCopy]) async {
    let cleared = clears ? await dataSource.clearArchive() : true
    let deleted = cleared && !copies.isEmpty ? await dataSource.deleteKeptCopies(copies) : nil
    if clears {
      favicons = [:]
      faviconLoader.cancelAll()
      requestedFavicons = []
    }
    await reload()
    let (text, isError) = ArchiveClearSheet.result(cleared: clears ? cleared : nil, deleted: deleted,
                                                   copies: copies.count)
    toasts.show(isError ? Toast(text: text, kind: .error) : Toast(text: text))
  }

  // MARK: Banner

  private func installBanner(_ banner: ArchiveBanner) {
    let bannerView = ArchiveBannerView(banner: banner, showsSettings: onOpenSettings != nil)
    bannerView.gotIt.target = self
    bannerView.gotIt.action = #selector(bannerGotIt(_:))
    bannerView.openSettings.target = self
    bannerView.openSettings.action = #selector(bannerOpenSettings(_:))
    view.addSubview(bannerView)
    self.bannerView = bannerView
    view.needsLayout = true
    onKeyViewsChange?()
    say("\(banner.headline) \(banner.detail)", from: bannerView)
  }

  @objc func bannerGotIt(_ sender: Any?) { dismissBanner() }

  @objc func bannerOpenSettings(_ sender: Any?) {
    dismissBanner()
    onOpenSettings?()
  }

  private func dismissBanner() {
    dataSource.dismissEducationBanner()
    bannerView?.removeFromSuperview()
    bannerView = nil
    view.needsLayout = true
    onKeyViewsChange?()
    window?.makeFirstResponder(tableView)
  }

  // MARK: Table

  public func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

  public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    guard entries.indices.contains(row) else { return ArchiveMetrics.rowPitch }
    return switch entries[row] {
    case .day: row == 0 ? ArchiveMetrics.firstDayHeight : ArchiveMetrics.dayHeight
    case .item: ArchiveMetrics.rowPitch
    case .child: ArchiveMetrics.childHeight
    case .loading: ArchiveMetrics.loadingRowHeight
    }
  }

  public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard entries.indices.contains(row) else { return nil }
    let cell: NSView = switch entries[row] {
    case .day:
      tableView.makeView(withIdentifier: ArchiveDayCellView.identifier, owner: self) ?? ArchiveDayCellView()
    case .loading:
      tableView.makeView(withIdentifier: ArchiveLoadingCellView.identifier, owner: self) ?? ArchiveLoadingCellView()
    case .item, .child:
      tableView.makeView(withIdentifier: ArchiveRowCellView.identifier, owner: self) ?? ArchiveRowCellView()
    }
    fill(cell, row: row)
    return cell
  }

  private func fill(_ cell: NSView, row: Int) {
    guard entries.indices.contains(row) else { return }
    let scale = window?.backingScaleFactor ?? 2
    let flavor = tableView.archiveFlavor            // a new cell is not in the window yet; the table is
    switch entries[row] {
    case .day(let day): (cell as? ArchiveDayCellView)?.show(day, flavor: flavor)
    case .loading: (cell as? ArchiveLoadingCellView)?.start(flavor: flavor)
    case .item(let index):
      (cell as? ArchiveRowCellView)?.show(rows[index], query: query.text, favicon: favicon(rows[index].id),
                                          clock: clock, flavor: flavor, scale: scale)
    case .child(let index, let child):
      let tab = rows[index].matchedChildren[child]
      (cell as? ArchiveRowCellView)?.showChild(tab, parentTitle: rows[index].title, query: query.text,
                                               favicon: favicon(tab.id), flavor: flavor, scale: scale)
    }
  }

  /// The decoded favicon of `id`; nil until its bytes are decoded, or when there are none.
  private func favicon(_ id: UUID) -> NSImage? { favicons[id] }

  public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let rowView = tableView.makeView(withIdentifier: ArchiveRowView.identifier, owner: self) as? ArchiveRowView
      ?? ArchiveRowView(frame: .zero)
    rowView.isInteractive = itemIndex(row) != nil
    rowView.isHovered = archiveTable.hoveredRow == row
    rowView.hasKeyboardRing = archiveTable.hasKeyboardRing(row)
    if let content = accessibilityContent(row: row) { rowView.setAccessibilityLabel(content.label) }
    return rowView
  }

  /// A row scrolled into view: with its cell in place it takes its button, or gives back one it had as another row.
  public func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
    (rowView as? ArchiveRowView)?.setButton(button(row))
  }

  public func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
    guard let rowView = rowView as? ArchiveRowView, let button = rowView.button else { return }
    let hadFocus = window?.firstResponder === button
    rowView.setButton(nil)
    if hadFocus { window?.makeFirstResponder(tableView) }
  }

  public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { itemIndex(row) != nil }

  /// A click, also with Shift or Command: items only. One that hits nothing else changes nothing.
  public func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
    let items = proposed.filteredIndexSet { itemIndex($0) != nil }
    return items.isEmpty && !proposed.isEmpty ? tableView.selectedRowIndexes : items
  }

  public func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isApplying else { return }
    updateFooter()
    updateRestoreButtons()
    load.send(.retry)
    checkAutoLoad()
  }

  /// Restore as the selected row's child.
  private func accessibilityButtons(row: Int) -> [NSView] {
    guard row == restoreRow, restorePill.window != nil else { return [] }
    let parent = archiveTable.axProxyRows.rowElement(forRow: row)
    restorePill.setAccessibilityParent(parent)
    restorePill.cell?.setAccessibilityParent(parent)
    return [restorePill]
  }

  /// One proxy row per table row: a day is a heading; an item reads its title, then its place, date and reason (and a
  /// folder's tab count); a tab under an opened folder reads "in <folder>"; the auto-load row reads "Loading more".
  private func accessibilityContent(row: Int) -> AXProxyRowContent? {
    guard entries.indices.contains(row) else { return nil }
    switch entries[row] {
    case .day(let day):
      return AXProxyRowContent(identifier: AXID.Archive.day, label: day.label, role: .heading)
    case .item(let index):
      let item = rows[index]
      var value = "\(item.detail), \(item.reason)"
      if case .folder(let count) = item.kind { value += ", \(count) \(count == 1 ? "tab" : "tabs")" }
      return AXProxyRowContent(identifier: AXID.Archive.row, label: item.title, value: value)
    case .child(let index, let child):
      let parent = rows[index]
      return AXProxyRowContent(identifier: AXID.Archive.row, label: parent.matchedChildren[child].title,
                               value: "in \(parent.title)")
    case .loading:
      return AXProxyRowContent(identifier: AXID.Archive.row, label: "Loading more")
    }
  }

  // MARK: Layout

  private func buildContent() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
    column.resizingMask = .autoresizingMask
    tableView.addTableColumn(column)
    tableView.headerView = nil
    tableView.rowHeight = ArchiveMetrics.rowPitch
    tableView.intercellSpacing = .zero
    tableView.usesAutomaticRowHeights = false
    tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    tableView.allowsMultipleSelection = true
    tableView.allowsEmptySelection = true
    tableView.style = .plain
    tableView.backgroundColor = .clear
    tableView.selectionHighlightStyle = .none   // ArchiveRowView draws the selection (#796)
    tableView.focusRingType = .none
    tableView.dataSource = self
    tableView.delegate = self
    tableView.target = self
    tableView.doubleAction = #selector(rowDoubleClicked(_:))
    archiveTable.isSelectableRow = { [weak self] row in
      self?.itemIndex(row) != nil
    }
    archiveTable.onHoverChange = { [weak self] in self?.updateRestoreButtons() }
    archiveTable.onFirstClick = { [weak self] row in self?.rowClicked(row) }
    archiveTable.onNavigationKey = { [weak self] in self?.userDidMove() }
    archiveTable.onReturn = { [weak self] in self?.restoreSelected(nil) }

    view.onLayout = { [weak self] in self?.layoutContent() }
    view.onAppearanceChange = { [weak self] in self?.appearanceDidChange() }

    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.documentView = tableView
    scrollView.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(listDidScroll(_:)),
                                           name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    NotificationCenter.default.addObserver(self, selector: #selector(userDidScroll(_:)),
                                           name: NSScrollView.didLiveScrollNotification, object: scrollView)

    searchField.delegate = self
    undoReporter = FieldUndoReporter(searchField)
    searchField.setAccessibilityIdentifier(AXID.Archive.search)
    searchField.cell?.setAccessibilityIdentifier(AXID.Archive.search)
    searchField.setAccessibilityLabelWithCell("Search Archive")

    filterButton.target = self
    filterButton.action = #selector(filterButtonPressed(_:))
    filterButton.setAccessibilityIdentifierWithCell(AXID.Archive.filter)
    filterButton.setAccessibilityLabelWithCell("Filter")

    chipStrip.clearFilters.target = self
    chipStrip.clearFilters.action = #selector(clearFiltersPressed(_:))
    chipStrip.clearFilters.setAccessibilityIdentifierWithCell(AXID.Archive.clearFilters)
    chipStrip.setShown(false, animated: false)

    for pill in [restorePill, restoreSeveralPill] {
      pill.target = self
      pill.action = #selector(restoreSelected(_:))
      pill.isEnabled = false
    }
    restoreSeveralPill.isHidden = true
    restoreSeveralPill.setAccessibilityIdentifierWithCell(AXID.Archive.restoreSeveral)
    hoverRestoreButton.target = self
    hoverRestoreButton.action = #selector(restoreHovered(_:))
    restorePill.setAccessibilityIdentifierWithCell(AXID.Archive.restore)

    clearLink.target = self
    clearLink.action = #selector(clearLinkPressed(_:))
    clearLink.isEnabled = false
    clearLink.setAccessibilityIdentifierWithCell(AXID.Archive.clear)

    footerLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    footerLabel.alignment = .right
    footerLabel.lineBreakMode = .byTruncatingHead
    footerLabel.isHidden = true
    footerLabel.setAccessibilityIdentifierWithCell(AXID.Archive.footer)

    emptyState.isHidden = true
    toastView.presenter = toasts
    toasts.view = toastView

    for subview in [chipStrip, scrollView, emptyState, clearLink, footerLabel, restoreSeveralPill,
                    toastView] as [NSView] {
      view.addSubview(subview)
    }
    appearanceDidChange()
  }

  private func appearanceDidChange() {
    let flavor = view.archiveFlavor
    footerLabel.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    toastView.theme = ToastView.plainTheme(flavor)       // the Library follows the system, untinted
    searchField.restyle()
    redrawCells()
  }

  /// What Tab reaches in the section, after the title bar and the rail: the chips (when shown), the banner, the list,
  /// the selected row's Restore, Clear Archive and Restore Items. AppKit passes over hidden ones.
  var keyViews: [NSView] {
    var views: [NSView] = []
    if query.hasFilters {
      views += chipStrip.chips.map(\.removeButton)
      views.append(chipStrip.clearFilters)
    }
    if let bannerView { views += [bannerView.gotIt, bannerView.openSettings] }
    return views + [tableView, restorePill, clearLink, restoreSeveralPill]
  }

  private func layoutContent() {
    let width = view.bounds.width
    let footerTop = view.bounds.height - ArchiveMetrics.footerHeight
    let listX = ArchiveMetrics.listLeading
    let listWidth = max(0, width - listX - ArchiveMetrics.listTrailing)
    var top: CGFloat = 0
    // Not whether the strip is hidden: it still fades out when the list has its place already.
    if query.hasFilters {
      top += ArchiveMetrics.stripAbove
      let inset = ArchiveMetrics.rowPadding
      chipStrip.frame = NSRect(x: listX + inset, y: top, width: max(0, listWidth - 2 * inset),
                               height: ArchiveMetrics.chipHeight)
      top += ArchiveMetrics.chipHeight + ArchiveMetrics.stripBelow
    }
    if let bannerView {
      if top == 0 { top += ArchiveMetrics.stripAbove }
      let height = bannerView.height(forWidth: listWidth)
      bannerView.frame = NSRect(x: listX, y: top, width: listWidth, height: height)
      top += height + ArchiveMetrics.stripBelow
    }
    scrollView.frame = NSRect(x: listX, y: top, width: listWidth, height: max(0, footerTop - top))
    emptyState.frame = scrollView.frame

    let footer = NSRect(x: ArchiveMetrics.footerLeading, y: footerTop,
                        width: max(0, width - ArchiveMetrics.footerLeading - ArchiveMetrics.footerTrailing),
                        height: ArchiveMetrics.footerHeight)
    // The words start under the headings; the button's hover fill reaches out to the left of them.
    ButtonGroup(extra: [clearLink]).placeRow(in: footer.offsetBy(dx: -clearLink.textInset, dy: 0), at: .leading)
    ButtonGroup(action: restoreSeveralPill).placeRow(in: footer, at: .trailing)
    let labelHeight = ceil(footerLabel.intrinsicContentSize.height)
    let labelX = clearLink.frame.maxX + 2
    // The count ends under the times.
    let labelEnd = restoreSeveralPill.isHidden ? scrollView.frame.maxX - ArchiveMetrics.rowPadding - 2
      : restoreSeveralPill.frame.minX - ArchiveMetrics.countToRestore
    footerLabel.frame = NSRect(x: labelX, y: (footer.midY - labelHeight / 2).rounded(),
                               width: max(0, labelEnd + 2 - labelX), height: labelHeight)

    let toastSize = toastView.preferredSize(maxWidth: max(0, width - 32))
    toastView.frame = NSRect(x: ((width - toastSize.width) / 2).rounded(),
                             y: footerTop - ArchiveMetrics.toastAboveFooter - toastSize.height,
                             width: toastSize.width, height: toastSize.height)
  }
}

/// A filter menu item and what choosing it does.
@MainActor
private final class ArchiveFilterMenuItem: NSMenuItem {
  var choose: (@MainActor (ArchiveSectionController) -> Void)?
}
