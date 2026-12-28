import AppKit
import EngineAPI
import Motion

/// The History in the Library window (#631, design/library-history, with the rows of design/look-2027): the pages
/// visited, by day, with the Show pop-up above them and Clear browsing data and the total below. Open is on the
/// selected row; Delete removes what is selected, Delete Day a whole day.
///
/// Reading, searching and counting are the engine's, off the main actor; the section awaits pages of the list and reads
/// on as it scrolls. A page is one line a day (`BrowsingVisit`). Not a hot path, but AppKit and Core Animation only,
/// never a SwiftUI list.
///
/// The Library (`LibraryWindowController`) places `view` and `searchField`, hides them while another section shows, and
/// calls `open(startsOver:)`. Without a history to read there is no section, and the Library shows its placeholder.
@MainActor
public final class HistorySectionController: NSObject, NSTableViewDataSource, NSTableViewDelegate,
  NSSearchFieldDelegate {
  private let table = ArchiveTableView(frame: .zero, identifier: AXID.History.table)
  var tableView: NSTableView { table }
  private(set) lazy var view = ArchiveSectionView(table: table, scrollView: scrollView, label: "History")
  let searchField = ArchiveSearchField(frame: .zero)
  private var undoReporter: FieldUndoReporter?
  let sourcePopUp = ShellPopUpButton(size: ControlStyle.normal)
  /// "Profile: Work", in the Library's title bar beside `searchField`, which places it and hides it without
  /// `shownProfile`.
  let profilePopUp = ShellPopUpButton(size: ControlStyle.normal)
  /// "3 results", beside the pop-up.
  let resultsLabel = TokenLabel(labelWithString: "")
  let openPill = ArchivePillButton(style: .primary, title: "Open", metrics: .small)
  let clearLink = ArchiveLinkButton(style: .secondary, title: "Clear Browsing Data...", fontSize: 13)
  let footerLabel = TokenLabel(labelWithString: "")
  let emptyState = ArchiveEmptyStateView(frame: .zero)
  let tryAgainPill = ArchivePillButton(style: .neutral, title: "Try Again")
  private(set) var deleteDaySheet: HistoryDeleteDaySheet?
  public let toasts = ToastPresenter()
  let toastView = ToastView(frame: .zero)
  private let scrollView = NSScrollView(frame: .zero)

  /// Opens a page in a browser window; true: in the background, without leaving the Library.
  public var onOpen: (@MainActor (BrowsingVisit, Bool) -> Void)?
  /// What shows the Clear browsing data sheet of a profile (`shownProfile`) on a window; nil, and no link, while that
  /// cannot be cleared.
  public var clearBrowsingData: (@MainActor (_ profile: HistoryProfile?) -> (@MainActor (NSWindow) -> Void)?)? {
    didSet { updateClearLink() }
  }
  private func updateClearLink() {
    let isHidden = clearBrowsingData?(shownProfile) == nil
    guard clearLink.isHidden != isHidden else { return }
    clearLink.isHidden = isHidden
    view.needsLayout = true
    onKeyViewsChange?()
  }
  /// The profiles to choose from (#101); without them the section shows the history it was made with.
  public var profiles: HistoryProfiles? {
    didSet {
      profileObservation = profiles?.observe { [weak self] in self?.profilesDidChange() }
    }
  }
  /// The profile whose history shows; nil while there is only one, which nothing names.
  public private(set) var shownProfile: HistoryProfile?
  /// `shownProfile` changed, so `profilePopUp` has another width, or comes or goes.
  var onProfileChange: (@MainActor () -> Void)?
  /// The views Tab reaches changed.
  var onKeyViewsChange: (@MainActor () -> Void)?
  /// Has VoiceOver say something; tests replace it.
  var announce: @MainActor (String, NSView) -> Void = { text, element in
    NSAccessibility.post(element: element, notification: .announcementRequested, userInfo: [
      .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
    ])
  }
  /// The debounce between a keystroke and the search it starts.
  var searchDebounce: Duration = .milliseconds(150)
  var reduceMotion: @MainActor () -> Bool = { ArchiveMotion.reduceMotion() }
  /// How rows leave; tests take the time out of it.
  var removalMotion: @MainActor (Bool) -> HistoryMotion.Removal = { HistoryMotion.removal(reduceMotion: $0) }
  /// The time and the calendar the days and times are read in; tests set them.
  var now: @MainActor () -> Date = { Date() }
  var calendar: @MainActor () -> Calendar = {
    var calendar = Calendar.autoupdatingCurrent
    calendar.locale = .autoupdatingCurrent
    return calendar
  } {
    didSet { clock = ArchiveClock(calendar: calendar()) }
  }
  private lazy var clock = ArchiveClock(calendar: calendar())
  private var clockObservers: [NSObjectProtocol] = []

  /// The history of `profileID`; nil until that profile is open.
  private var history: (any EngineBrowsingHistory)?
  private var observation: EngineObservation?
  private var profileObservation: SidebarObservation?
  private var profileID = EngineProfileID.default
  private var listedProfiles: [HistoryProfile] = []
  /// The profile is chosen until the Library closes, by the user or by the Space that was in front.
  private var keepsProfile = false

  /// The pages on screen, newest first, and the table's lines for them.
  private(set) var visits: [BrowsingVisit] = []
  private(set) var entries: [HistoryListEntry] = []
  /// The count of the last query says nothing about a new one.
  private(set) var query = BrowsingHistoryQuery() { didSet { if query != oldValue { matching = nil } } }
  private(set) var mayHaveMore = false
  /// What is loading, and the list it is loading for.
  private(set) var load = ArchiveLoad()
  /// The read or the search started last; tests await it.
  private(set) var pendingLoad: Task<Void, Never>?
  private var searchTask: Task<Void, Never>?
  /// The refresh of the list on screen, scheduled or reading, and whether the history changed since its last read began.
  private var refreshing: (generation: Int, isDue: Bool)?
  /// What the rows on screen are the answer to: `query`, except until a new one is read. Delete goes by this one.
  private var shownQuery = BrowsingHistoryQuery()
  /// When the first page of that list was asked for, and when it came.
  private(set) var listRead: (asked: Date, came: Date)?
  private var failed = false
  /// Every page of the history, the ones that match the query, and the imported ones; nil until counted.
  private(set) var total: Int?
  private(set) var matching: Int?
  private(set) var importedCount: Int?
  private(set) var pendingCount: Task<Void, Never>?
  private var countGeneration = 0
  /// A list is being put on screen: the selection it restores is not the user's.
  private var isApplying = false

  /// What was deleted here and is not gone from the engine yet: a page of the list read meanwhile leaves it out.
  private var deletions: [Int: Deletion] = [:]
  private var nextDeletion = 0
  /// A page read before one of them ended may still hold what it took.
  private var endedDeletions = 0
  /// The engine's answers to the deletions; tests await them.
  private(set) var pendingDeletions: [Int: Task<Void, Never>] = [:]
  /// Rows that fade out before they leave the table (Reduce Motion): what the list becomes after that.
  private var fading: (visits: [BrowsingVisit], entries: [HistoryListEntry], removed: IndexSet, next: PageID?)?
  /// Row removals on screen now; a refresh waits for them, or it would cut them short.
  private var runningRemovals = 0
  private var refreshIsDue = false
  /// The history or the profile changed while the section was not on screen, as in a minimized window.
  private var isStale = false

  private var favicons: [URL: NSImage] = [:]
  private let faviconLoader = FaviconImageLoader<URL>()
  private var requestedFavicons: Set<URL> = []

  /// A page on a day, whatever its latest visit.
  private struct PageID: Hashable {
    var url: URL
    var day: Date
  }

  private enum Deletion {
    case pages(Set<PageID>, BrowsingHistorySource)
    case matching(BrowsingHistoryQuery)
  }

  public init(history: any EngineBrowsingHistory) {
    self.history = history
    super.init()
    buildContent()
    table.axProxyRows.content = { [weak self] row in self?.accessibilityContent(row: row) }
    table.axProxyRows.children = { [weak self] row in self?.accessibilityButtons(row: row) ?? [] }
    table.axProxyRows.customActionNames = { [weak self] row in self?.accessibilityActions(row: row) ?? [] }
    table.axProxyRows.performCustomAction = { [weak self] row, _ in
      self?.performAccessibilityAction(row: row) ?? false
    }
    observe(history)
    // Midnight, another time zone, another language or clock: the days and times are other ones.
    for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
                 NSLocale.currentLocaleDidChangeNotification] {
      clockObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in MainActor.assumeIsolated { self?.clockDidChange() }
      })
    }
    for name in [NSWindow.didDeminiaturizeNotification, NSApplication.didUnhideNotification] {
      clockObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in MainActor.assumeIsolated { self?.windowMayBeBack() }
      })
    }
  }

  isolated deinit { clockObservers.forEach(NotificationCenter.default.removeObserver) }

  var window: NSWindow? { view.window }
  /// The section is what the Library shows now.
  private var isOnScreen: Bool { window?.isVisible == true && !view.isHidden }

  // MARK: Showing and loading

  /// The Library shows the section. `startsOver`: it was not on screen before, so it starts with every page and an
  /// empty search.
  func open(startsOver: Bool) {
    updateProfiles(showing: keepsProfile ? profileID : profiles?.front() ?? .default)
    keepsProfile = true
    if startsOver {
      searchTask?.cancel()
      searchField.stringValue = ""
      // Rows of the last search are no answer to an empty field.
      if shownQuery != BrowsingHistoryQuery() { clearList() }
      query = BrowsingHistoryQuery()
      updateCounts()
      sourcePopUp.selectItem(at: 0)
      sourceDidChange()
      requestedFavicons.formIntersection(favicons.keys)       // a page may have got its icon meanwhile
    }
    startOver()
  }

  /// An empty list, and no word about it, until the next read answers.
  private func clearList() {
    endFade()
    (visits, entries, mayHaveMore, failed) = ([], [], false, false)
    reloadTable(selecting: [], keyboard: nil)
    emptyState.isHidden = true
    tryAgainPill.isHidden = true
    scrollView.isHidden = false
  }

  /// The Library opens its window: the next `open` starts with the profile of the Space in front.
  func forgetProfile() { keepsProfile = false }

  /// Another section shows now: a search that waits for the end of the typing does not start any more.
  func leave() { searchTask?.cancel() }

  /// Reads the first page of the list `query` stands for. A read overtaken by a newer one is dropped.
  private func startOver(isNewQuery: Bool = false) {
    isStale = false
    load.send(.startOver)
    let generation = load.generation
    pendingLoad = Task { [weak self] in await self?.readFirstPage(generation: generation, isNewQuery: isNewQuery) }
  }

  private func readFirstPage(generation: Int, isNewQuery: Bool) async {
    guard load.accepts(generation: generation) else { return }
    var page: BrowsingHistoryPage?
    var ended: Int
    var asked: Date
    // Read again only when a deletion ended meanwhile: what it took would come back for a moment. Any other change waits
    // until the page is on screen. An import changes the history all the time.
    repeat {
      load.send(.readingChange)
      ended = endedDeletions
      asked = now()
      page = await read(after: nil, limit: HistoryMetrics.pageSize)
      guard load.accepts(generation: generation) else { return }
    } while ended != endedDeletions
    // This load refreshes too, once it has counted: a change until then starts no refresh beside it.
    refreshing = (generation, isDue: load.phase == .firstPage(changed: true))
    load.send(.landed(generation: generation, failed: page == nil))
    if isNewQuery { crossfade() }
    shownQuery = query
    listRead = (asked, came: now())
    // Rows of another query are no answer to this one, so a failure does not leave them there.
    show(page ?? BrowsingHistoryPage(), failed: page == nil)
    if isNewQuery { table.scrollRowToVisible(0) }
    await count()
    if !query.text.isEmpty, load.accepts(generation: generation) {
      say(resultsLabel.stringValue, from: resultsLabel)
    }
    await refreshWhileDue(generation: generation)
  }

  private func readNextPage(generation: Int) async {
    guard load.accepts(generation: generation) else { return }
    var page: BrowsingHistoryPage?
    var start: BrowsingVisit?
    // The list may end at another visit when the answer comes: the page behind the old end would leave a gap.
    repeat {
      endFade()
      start = visits.last
      page = await read(after: start, limit: HistoryMetrics.pageSize)
      guard load.accepts(generation: generation) else { return }
      endFade()
    } while visits.last?.visited != start?.visited || visits.last?.url != start?.url
    load.send(.landed(generation: generation, failed: page == nil))
    let known = Set(visits)
    let next = page?.visits.filter { !known.contains($0) } ?? []
    show(BrowsingHistoryPage(visits: visits + next, hasMore: page?.hasMore ?? mayHaveMore), failed: page == nil)
  }

  private func read(after: BrowsingVisit?, limit: Int) async -> BrowsingHistoryPage? {
    try? await openHistory()?.visits(matching: query, after: after, limit: limit)
  }

  /// The history changed: on screen, read the list again at the loaded depth; otherwise nothing, `open(startsOver:)`
  /// reads it. One refresh at a time: what changes while it reads and counts is read once more after it. None while rows
  /// leave or a deletion is on its way.
  private func historyDidChange() {
    guard isOnScreen else {
      isStale = true
      return
    }
    if case .firstPage = load.phase { return load.send(.changed) }
    guard runningRemovals == 0, deletions.isEmpty else {
      refreshIsDue = true
      return
    }
    let generation = load.generation
    let isRunning = refreshing?.generation == generation
    refreshing = (generation, isDue: true)
    if isRunning { return }
    pendingLoad = Task { [weak self] in await self?.refreshWhileDue(generation: generation) }
  }

  private func refreshWhileDue(generation: Int) async {
    while let next = refreshing, next.generation == generation, next.isDue, load.accepts(generation: generation) {
      refreshing = (generation, isDue: false)
      await refresh(generation: generation)
    }
    if refreshing?.generation == generation { refreshing = nil }
  }

  private func refresh(generation: Int) async {
    guard runningRemovals == 0, deletions.isEmpty else {
      refreshIsDue = true
      return
    }
    let ended = endedDeletions
    let asked = now()
    let page = await read(after: nil, limit: max(HistoryMetrics.pageSize, visits.count))
    guard load.accepts(generation: generation) else { return }
    load.send(.refreshed(failed: page == nil))
    // Rows began to leave meanwhile: what was read is of before that.
    if runningRemovals > 0 || !deletions.isEmpty {
      refreshIsDue = true
    } else if ended != endedDeletions {
      refreshing = (generation, isDue: true)
      return
    } else if let page {
      listRead = (asked, came: now())
      show(page, failed: false)
    } else {
      endFade()
      show(BrowsingHistoryPage(visits: visits, hasMore: mayHaveMore), failed: true)
    }
    await count()
  }

  private func refreshIfDue() {
    guard refreshIsDue, runningRemovals == 0, deletions.isEmpty else { return }
    refreshIsDue = false
    historyDidChange()
  }

  /// Counts the history, what matches, and the imported pages. The newest call wins.
  private func count() async {
    guard let history else { return }
    countGeneration += 1
    let generation = countGeneration
    let query = query
    let isAll = query == BrowsingHistoryQuery()
    let total = try? await history.count(matching: BrowsingHistoryQuery())
    let imported = try? await history.count(matching: BrowsingHistoryQuery(source: .imported))
    let matching = isAll ? total : try? await history.count(matching: query)
    guard generation == countGeneration, query == self.query else { return }
    (self.total, importedCount, self.matching) = (total, imported, matching)
    updateCounts()
  }

  // MARK: Profiles (#101)

  private func observe(_ history: any EngineBrowsingHistory) {
    observation = history.observe { [weak self] in self?.historyDidChange() }
  }

  /// The history of the shown profile; nil when that could not be opened, or another one was chosen meanwhile.
  private func openHistory() async -> (any EngineBrowsingHistory)? {
    if let history { return history }
    let id = profileID
    guard let found = await profiles?.history(id), id == profileID else { return nil }
    if history == nil {
      history = found
      observe(found)
      updateClearLink()                              // the profile is open now
    }
    return history
  }

  /// Lists the profiles again and shows `id`, or Default when there is no such profile to choose. True when that is
  /// another one than before: the list is empty then, and has to be read.
  @discardableResult
  private func updateProfiles(showing id: EngineProfileID) -> Bool {
    guard let profiles else { return false }
    let all = profiles.all(), next = all.count > 1 && all.contains { $0.id == id } ? id : .default
    let isOther = next != profileID
    if isOther { leaveHistory(for: next) }
    listedProfiles = all.count > 1 ? all : []
    let shown = listedProfiles.first { $0.id == next }
    updateProfilePopUp(shown)
    if shown != shownProfile {
      shownProfile = shown
      updateClearLink()
      onProfileChange?()
    }
    return isOther
  }

  private func updateProfilePopUp(_ shown: HistoryProfile?) {
    guard let shown, let menu = profilePopUp.menu else { return }
    if menu.items.map(\.title) != listedProfiles.map(\.name) {
      menu.removeAllItems()
      for profile in listedProfiles { menu.addItem(NSMenuItem(title: profile.name, action: nil, keyEquivalent: "")) }
    }
    profilePopUp.selectItem(at: listedProfiles.firstIndex(of: shown) ?? 0)
    let title = profilePopUp.titlePrefix + shown.name
    profilePopUp.toolTip = title
    profilePopUp.setAccessibilityLabelWithCell(title)
    profilePopUp.needsLayout = true
  }

  /// Nothing of the old profile stays: its rows, counts and icons, and what is being deleted there, which goes on. The
  /// search and the filter do.
  private func leaveHistory(for next: EngineProfileID) {
    profileID = next
    history = nil
    observation = nil
    (deletions, refreshIsDue, listRead) = ([:], false, nil)
    deleteDaySheet?.sheet.dismiss()                  // it asks about the profile that goes
    deleteDaySheet = nil
    (favicons, requestedFavicons) = ([:], [])
    countGeneration += 1
    (total, matching, importedCount) = (nil, nil, nil)
    clearList()
    updateCounts()
  }

  /// A profile was added, renamed or deleted. Off screen the rows of a deleted one go as well; the next one is
  /// read when the section shows again.
  private func profilesDidChange() {
    guard updateProfiles(showing: profileID) else { return }
    if isOnScreen { return startOver(isNewQuery: true) }
    load.send(.startOver)                            // a read on its way does not bring the old rows back
    isStale = true
  }

  /// A window came back from the Dock, or the app from being hidden: nothing was read while the Library was away.
  private func windowMayBeBack() {
    guard isStale, isOnScreen else { return }
    isStale = false
    if history == nil { startOver(isNewQuery: true) } else { historyDidChange() }
  }

  @objc private func profileChosen(_ sender: Any?) {
    let index = profilePopUp.indexOfSelectedItem
    guard listedProfiles.indices.contains(index) else { return }
    showProfile(listedProfiles[index].id)
  }

  /// Shows the history of another profile, from its top.
  func showProfile(_ id: EngineProfileID) {
    if updateProfiles(showing: id) { startOver(isNewQuery: true) }
  }

  // MARK: Search and filter

  /// Escape's first use: true when there was a search to clear.
  func clearSearchText() -> Bool {
    guard !searchField.stringValue.isEmpty else { return false }
    setSearchText("", debounce: .zero)
    return true
  }

  func setSearchText(_ text: String) { setSearchText(text, debounce: searchDebounce) }

  private func setSearchText(_ text: String, debounce: Duration) {
    if searchField.stringValue != text { searchField.stringValue = text }
    searchTask?.cancel()
    let task = Task { [weak self] in
      if debounce > .zero {
        do { try await Task.sleep(for: debounce) } catch { return }
      }
      guard let self, !Task.isCancelled else { return }
      self.searchTask = nil
      var next = self.query
      next.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard next != self.query else { return }
      self.query = next
      self.load.send(.startOver)
      await self.readFirstPage(generation: self.load.generation, isNewQuery: true)
    }
    searchTask = task
    pendingLoad = task
  }

  public func controlTextDidChange(_ obj: Notification) {
    guard (obj.object as? NSSearchField) === searchField else { return }
    setSearchText(searchField.stringValue)
  }

  /// In the search field: Escape clears a query (then closes, with an empty one); Down moves to the first row.
  public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard control === searchField else { return false }
    switch selector {
    case #selector(NSResponder.cancelOperation(_:)):
      if !clearSearchText() { window?.performClose(nil) }
      return true
    case #selector(NSResponder.moveDown(_:)):
      guard !visits.isEmpty else { return true }       // the hidden table takes no focus
      window?.makeFirstResponder(tableView)
      if table.selectedRow < 0 { table.moveSelection(by: 1) }
      return true
    case #selector(NSResponder.insertNewline(_:)):
      return true
    default:
      return false
    }
  }

  @objc private func sourceChosen(_ sender: Any?) {
    let index = sourcePopUp.indexOfSelectedItem
    guard BrowsingHistorySource.allCases.indices.contains(index) else { return }
    setSource(BrowsingHistorySource.allCases[index])
  }

  func setSource(_ source: BrowsingHistorySource) {
    guard source != query.source else { return }
    query.source = source
    sourcePopUp.selectItem(at: BrowsingHistorySource.allCases.firstIndex(of: source) ?? 0)
    sourceDidChange()
    startOver(isNewQuery: true)
  }

  private func sourceDidChange() {
    // Set, because macOS 26 adds the item's badge to it ("Imported, 1").
    sourcePopUp.setAccessibilityValueWithCell(sourcePopUp.titleOfSelectedItem)
    sourcePopUp.invalidateIntrinsicContentSize()
    sourcePopUp.needsLayout = true
    view.needsLayout = true
  }

  // MARK: The list on screen

  private var isFiltered: Bool { query != BrowsingHistoryQuery() }

  /// Says `text`, unless another section shows.
  private func say(_ text: String, from element: NSView) {
    if isOnScreen, !text.isEmpty { announce(text, element) }
  }

  /// Puts a list on screen without what is being deleted; the selected pages stay selected when they are listed.
  private func show(_ page: BrowsingHistoryPage, failed: Bool) {
    endFade()
    let selected = selectedPages
    let keyboard = pageID(atRow: table.keyboardRow)
    visits = deletions.isEmpty ? page.visits : page.visits.filter { !isBeingDeleted($0) }
    mayHaveMore = page.hasMore
    self.failed = failed
    entries = HistoryListEntry.lines(for: visits, now: now(), calendar: calendar())
    if load.phase == .nextPage { entries.append(.loading) }
    reloadTable(selecting: selected, keyboard: keyboard)
    updateState()
    loadFavicons()
    checkAutoLoad()
  }

  private func reloadTable(selecting selected: Set<PageID>, keyboard: PageID?) {
    isApplying = true
    defer { isApplying = false }
    tableView.reloadData()
    var chosen = IndexSet()
    if !selected.isEmpty || keyboard != nil {
      for row in entries.indices {
        guard let id = pageID(atRow: row) else { continue }
        if selected.contains(id) { chosen.insert(row) }
        if id == keyboard { table.keepKeyboard(at: row) }
      }
    }
    if chosen != tableView.selectedRowIndexes { tableView.selectRowIndexes(chosen, byExtendingSelection: false) }
    updateOpenButton()
    table.hoverUnderPointer()
  }

  private func isBeingDeleted(_ visit: BrowsingVisit) -> Bool { deletions.values.contains { covers($0, visit) } }

  /// Whether nothing is left of a listed page once `deletion` is done, as far as the rows on screen can tell.
  private func covers(_ deletion: Deletion, _ visit: BrowsingVisit) -> Bool {
    switch deletion {
    case .pages(let pages, let source):
      (source == .all || source == shownQuery.source) && pages.contains(pageID(of: visit))
    case .matching(let gone):
      (gone.source == .all || gone.source == shownQuery.source)
        && (gone.text.isEmpty || gone.text == shownQuery.text)
        && gone.interval.map { visit.visited >= $0.start && visit.visited < $0.end } ?? true
    }
  }

  private func pageID(of visit: BrowsingVisit) -> PageID {
    PageID(url: visit.url, day: calendar().startOfDay(for: visit.visited))
  }

  private func visitIndex(_ row: Int) -> Int? { entries.indices.contains(row) ? entries[row].visitIndex : nil }
  private func pageID(atRow row: Int) -> PageID? { visitIndex(row).map { pageID(of: visits[$0]) } }
  private var selectedPages: Set<PageID> { Set(tableView.selectedRowIndexes.compactMap { pageID(atRow: $0) }) }

  /// The day, the time zone or the way times are written changed.
  private func clockDidChange() {
    clock = ArchiveClock(calendar: calendar())
    endFade()
    show(BrowsingHistoryPage(visits: visits, hasMore: mayHaveMore), failed: failed)
  }

  /// Search results replace the list with a fade of the whole list, never row by row.
  private func crossfade() {
    guard isOnScreen, let duration = HistoryMotion.swap(reduceMotion: reduceMotion()) else { return }
    let fade = CATransition()
    fade.type = .fade
    fade.duration = duration
    fade.timingFunction = ArchiveMotion.easeOut
    scrollView.layer?.add(fade, forKey: kCATransition)      // the key Core Animation gives every transition
  }
  /// Tests: whether the list is being replaced with a fade.
  var isCrossfading: Bool { scrollView.layer?.animation(forKey: kCATransition) != nil }

  /// The empty state, the counts and the footer.
  private func updateState() {
    var isReadingAnew = false                        // no word about a new search before its answer
    if case .firstPage = load.phase { isReadingAnew = true }
    let empty = visits.isEmpty && !mayHaveMore && load.phase != .nextPage && !isReadingAnew
    let listHadKeyboard = window?.firstResponder === tableView
    emptyState.isHidden = !empty
    scrollView.isHidden = empty
    let hadRetry = !tryAgainPill.isHidden
    tryAgainPill.isHidden = !(empty && failed)
    if empty {
      if failed {
        emptyState.show(title: "History could not be read", detail: "Nothing was changed or deleted.",
                        symbol: "exclamationmark.triangle")
      } else if !query.text.isEmpty {
        emptyState.show(title: "No results", detail: "Nothing in History matches \u{201C}\(query.text)\u{201D}.",
                        symbol: "magnifyingglass")
      } else if query.source == .imported {
        emptyState.show(title: "No imported history", detail: "History you import from another browser is listed here.",
                        symbol: "square.and.arrow.down")
      } else {
        emptyState.show(title: "No history yet", detail: "Pages you visit will be listed here.",
                        symbol: "clock.arrow.circlepath")
      }
      if listHadKeyboard { window?.makeFirstResponder(searchField) }
    }
    if hadRetry == tryAgainPill.isHidden { onKeyViewsChange?() }
    updateCounts()
  }

  private func updateCounts() {
    let selected = tableView.numberOfSelectedRows
    if selected > 1 {
      footerLabel.stringValue = "\(selected.formatted()) of \((matching ?? visits.count).formatted()) selected"
    } else if failed, !visits.isEmpty {
      footerLabel.stringValue = "History could not be read."
    } else {
      footerLabel.stringValue = total.map { $0 == 0 ? "" : HistoryText.visits($0) } ?? ""
    }
    resultsLabel.stringValue = isFiltered && !failed ? matching.map(HistoryText.results) ?? "" : ""
    if let item = sourcePopUp.item(at: BrowsingHistorySource.allCases.firstIndex(of: .imported) ?? 0) {
      item.badge = importedCount.flatMap { $0 > 0 ? NSMenuItemBadge(string: $0.formatted()) : nil }
    }
    clearLink.isEnabled = total != 0
    view.needsLayout = true
  }

  @objc func tryAgain(_ sender: Any?) { startOver() }

  // MARK: Auto-load

  /// Reads the next page when the list shows a row within 10 of its end, unless something loads or a read failed. Not
  /// while the engine deletes: the page could be full of what goes, and be asked for again and again.
  func checkAutoLoad() {
    guard mayHaveMore, load.phase == .idle, fading == nil, deletions.isEmpty, isOnScreen else { return }
    let visible = tableView.rows(in: tableView.visibleRect)
    let last = max(visible.length > 0 ? visible.location + visible.length - 1 : -1, tableView.selectedRow)
    guard last >= entries.count - 1 - ArchiveMetrics.autoLoadDistance else { return }
    load.send(.loadMore)
    let generation = load.generation
    entries.append(.loading)
    tableView.insertRows(at: [entries.count - 1], withAnimation: [])
    table.axProxyRows.invalidate()
    pendingLoad = Task { [weak self] in await self?.readNextPage(generation: generation) }
  }

  @objc private func listDidScroll(_ notification: Notification) {
    table.hoverUnderPointer()
    checkAutoLoad()
  }

  @objc private func userDidScroll(_ notification: Notification) { userDidMove() }

  /// The user scrolled or pressed a navigation key: a failed read is tried again when the end is near.
  private func userDidMove() {
    load.send(.retry)
    checkAutoLoad()
  }

  // MARK: Open

  /// The row that has Open: the selected one, when it is one.
  private var openRow: Int { tableView.numberOfSelectedRows == 1 ? tableView.selectedRow : -1 }

  @objc private func openPressed(_ sender: Any?) {
    openSelected(inBackground: NSApp.currentEvent?.modifierFlags.contains(.command) ?? false)
  }

  /// Open, Return and a double-click; with Command in the background.
  func openSelected(inBackground: Bool) {
    guard let index = visitIndex(openRow) else { return }
    onOpen?(visits[index], inBackground)
  }

  @objc private func rowDoubleClicked(_ sender: Any?) {
    guard visitIndex(tableView.clickedRow) != nil, tableView.clickedRow == openRow else { return }
    openPressed(sender)
  }

  private func updateOpenButton() {
    openPill.isEnabled = openRow >= 0
    let hadFocus = window?.firstResponder === openPill
    var isPlaced = false
    tableView.enumerateAvailableRowViews { rowView, row in
      guard let rowView = rowView as? ArchiveRowView else { return }
      if row == self.openRow {
        isPlaced = true
        rowView.setButton(self.openPill)
      } else if rowView.button != nil {
        rowView.setButton(nil)
      }
    }
    if !isPlaced { openPill.removeFromSuperview() }
    if hadFocus, !isPlaced { window?.makeFirstResponder(tableView) }
  }

  // MARK: Delete

  /// The Delete key: the selected pages go at once, and the page after them is selected, so Delete can go on.
  func deleteSelected() {
    endFade()
    let gone = IndexSet(tableView.selectedRowIndexes.compactMap(visitIndex))
    guard let last = gone.last else { return }
    let pages = gone.map { visits[$0] }
    let after = visits.indices.first { $0 > last } ?? visits.indices.last { !gone.contains($0) }
    let source = shownQuery.source                   // what the filter hides stays
    delete(.pages(Set(pages.map(pageID(of:))), source), rows: gone, selecting: after.map { pageID(of: visits[$0]) },
           saying: "\(HistoryText.pages(pages.count)) deleted") { try await $0.delete(pages, source: source) }
  }

  /// Delete Day...: asks first, with the number of pages that go: the day's, as far as the search and the filter show
  /// them. A visit made after the list was read is not on it: it is not counted and stays, also when a new list comes
  /// while the sheet asks.
  func askToDelete(_ day: HistoryDay) {
    guard deleteDaySheet == nil, window != nil, let history else { return }
    var gone = shownQuery
    gone.interval = day.interval
    let listedAt = self.listedAt(for: day)
    if let listedAt, listedAt < day.interval.end {
      gone.interval = DateInterval(start: day.interval.start, end: listedAt)
    }
    let isFiltered = shownQuery != BrowsingHistoryQuery()
    pendingCount = Task { [weak self] in
      let count = try? await history.count(matching: gone)
      guard let self, self.history === history, self.deleteDaySheet == nil, self.isOnScreen,
            let window = self.window else { return }
      let sheet = HistoryDeleteDaySheet(content: HistoryDeleteDaySheet.content(
        day: day.heading.inSentence, date: HistoryText.fullDate(day, now: self.now(), calendar: self.calendar()),
        count: count, isFiltered: isFiltered))
      sheet.onFinish = { [weak self] confirmed in
        guard let self else { return }
        self.deleteDaySheet = nil
        // The profile it asked about may have been deleted meanwhile: nothing goes from the one shown now.
        if confirmed, self.history === history {
          self.deleteDay(matching: gone, listedAt: listedAt, count: count)
        }
      }
      self.deleteDaySheet = sheet
      sheet.begin(on: window)
    }
  }

  /// Visits from this time on are not on the list. Nil for a day with a visit dated later than the list came, by a
  /// clock that was wrong: such a visit cannot be told from a new one, and the user asked to delete it. A visit made
  /// after the list was read then goes too.
  private func listedAt(for day: HistoryDay) -> Date? {
    guard let listRead, listRead.asked > day.interval.start else { return nil }
    let newest = visits.first { $0.visited >= day.interval.start && $0.visited < day.interval.end }
    return newest.map { $0.visited > listRead.came } ?? false ? nil : listRead.asked
  }

  /// `count`: the pages that go, also those not listed yet; nil when they could not be counted.
  private func deleteDay(matching query: BrowsingHistoryQuery, listedAt: Date?, count: Int?) {
    endFade()
    // Another list may have come while the sheet asked: what stays in that one keeps its row.
    let gone = IndexSet(visits.indices.filter { covers(.matching(query), visits[$0]) })
    delete(.matching(query), rows: gone, selecting: nil,
           saying: "\(count.map(HistoryText.pages) ?? "Pages") deleted") {
      try await $0.delete(matching: query, listedAt: listedAt)
    }
  }

  /// Takes the rows off the list and has the engine delete them. When it cannot, the list is read again with them.
  private func delete(_ deletion: Deletion, rows gone: IndexSet, selecting next: PageID?, saying text: String,
                      _ run: @escaping @MainActor (any EngineBrowsingHistory) async throws -> Void) {
    guard let history else { return }
    let key = nextDeletion
    let profile = profileID
    nextDeletion += 1
    deletions[key] = deletion
    removeRows(gone, selecting: next)
    pendingDeletions[key] = Task { [weak self] in
      var isDone = true
      do { try await run(history) } catch { isDone = false }
      guard let self else { return }
      self.deletions[key] = nil
      self.pendingDeletions[key] = nil
      self.endedDeletions += 1
      // Another profile may show by now: then the text names the one it is about, or says nothing when that is gone.
      let name = self.listedProfiles.first { $0.id == profile }?.name
      if profile == self.profileID || name != nil {
        let other = profile == self.profileID ? nil : name
        if isDone {
          self.say(other.map { "\(text) in \($0)" } ?? text, from: self.tableView)
        } else {
          let failure = other.map { "History in \($0) could not be deleted." } ?? "History could not be deleted."
          self.toasts.show(Toast(text: failure, kind: .error))
        }
      }
      self.refreshIsDue = true                  // the counts, and the rows again when they are not gone
      self.refreshIfDue()
    }
  }

  private func removeRows(_ gone: IndexSet, selecting next: PageID?) {
    guard !gone.isEmpty else { return }
    var left = visits
    for index in gone.reversed() { left.remove(at: index) }
    let after = HistoryListEntry.removing(gone, from: entries)
    let motion = removalMotion(reduceMotion())
    fading = (left, after.lines, after.removed, next)
    guard isOnScreen else { return endFade() }
    runningRemovals += 1
    if motion.slides {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = motion.duration
        context.timingFunction = motion.curve.timingFunction
        context.allowsImplicitAnimation = true
        self.endFade(animation: [.effectFade, .slideUp])
      } completionHandler: { [weak self] in
        MainActor.assumeIsolated { self?.removalDidEnd() }
      }
    } else {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = motion.duration
        context.timingFunction = motion.curve.timingFunction
        self.tableView.enumerateAvailableRowViews { rowView, row in
          if after.removed.contains(row) { rowView.animator().alphaValue = 0 }
        }
      } completionHandler: { [weak self] in
        MainActor.assumeIsolated {
          self?.endFade()
          self?.removalDidEnd()
        }
      }
    }
  }

  /// Takes the rows that go out of the table, now. Before anything else changes the list, too.
  private func endFade(animation: NSTableView.AnimationOptions = []) {
    guard let fading else { return }
    self.fading = nil
    isApplying = true
    let first = entries.first
    tableView.enumerateAvailableRowViews { rowView, _ in rowView.alphaValue = 1 }
    (visits, entries) = (fading.visits, fading.entries)
    tableView.beginUpdates()
    tableView.removeRows(at: fading.removed, withAnimation: animation)
    tableView.endUpdates()
    // The first heading stands closer to the top than the others.
    if entries.first != first, !entries.isEmpty { tableView.noteHeightOfRows(withIndexesChanged: [0]) }
    table.axProxyRows.invalidate()
    if let next = fading.next, let row = entries.indices.first(where: { pageID(atRow: $0) == next }) {
      tableView.selectRowIndexes([row], byExtendingSelection: false)
      table.keepKeyboard(at: row)
      tableView.scrollRowToVisible(row)
    }
    isApplying = false
    updateOpenButton()
    if animation.isEmpty { updateState() } else { updateCounts() }
  }

  private func removalDidEnd() {
    runningRemovals -= 1
    if runningRemovals == 0 {
      updateState()
      checkAutoLoad()
    }
    refreshIfDue()
  }

  /// Tests: no rows leave and no deletion is on its way.
  var isSettled: Bool { runningRemovals == 0 && deletions.isEmpty && !refreshIsDue }

  private func dayMenu(_ day: HistoryDay) -> NSMenu {
    let menu = NSMenu()
    let item = HistoryDayMenuItem(title: "Delete Day...", action: #selector(deleteDayChosen(_:)), keyEquivalent: "")
    item.target = self
    item.day = day
    menu.addItem(item)
    return menu
  }

  @objc private func deleteDayChosen(_ sender: NSMenuItem) {
    if let day = (sender as? HistoryDayMenuItem)?.day { askToDelete(day) }
  }

  @objc func clearPressed(_ sender: Any?) {
    if let window { clearBrowsingData?(shownProfile)?(window) }
  }

  // MARK: Favicons

  /// Asks once for the icons of the pages listed; a row shows its letter until its icon arrives.
  private func loadFavicons() {
    let wanted = Set(visits.map(\.url)).subtracting(requestedFavicons)
    guard !wanted.isEmpty, let history else { return }
    requestedFavicons.formUnion(wanted)
    Task { [weak self] in
      let found = await history.favicons(of: Array(wanted))
      guard let self, self.history === history, !found.isEmpty else { return }
      self.faviconLoader.load(found) { [weak self] images in
        guard let self, self.history === history else { return }
        for (url, image) in images { self.favicons[url] = image }
        self.redrawCells()
      }
    }
  }

  private func redrawCells() {
    tableView.enumerateAvailableRowViews { rowView, row in
      guard rowView.numberOfColumns > 0, let cell = rowView.view(atColumn: 0) as? NSView else { return }
      self.fill(cell, row: row)
    }
  }

  // MARK: Table

  public func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

  public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    guard entries.indices.contains(row) else { return ArchiveMetrics.rowPitch }
    return switch entries[row] {
    case .day: row == 0 ? ArchiveMetrics.firstDayHeight : ArchiveMetrics.dayHeight
    case .visit: ArchiveMetrics.rowPitch
    case .loading: ArchiveMetrics.loadingRowHeight
    }
  }

  public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard entries.indices.contains(row) else { return nil }
    let cell: NSView = switch entries[row] {
    case .day: tableView.makeView(withIdentifier: HistoryDayCellView.identifier, owner: self) ?? HistoryDayCellView()
    case .visit: tableView.makeView(withIdentifier: HistoryRowCellView.identifier, owner: self) ?? HistoryRowCellView()
    case .loading:
      tableView.makeView(withIdentifier: ArchiveLoadingCellView.identifier, owner: self) ?? ArchiveLoadingCellView()
    }
    fill(cell, row: row)
    return cell
  }

  private func fill(_ cell: NSView, row: Int) {
    guard entries.indices.contains(row) else { return }
    let flavor = tableView.archiveFlavor            // a new cell is not in the window yet; the table is
    switch entries[row] {
    case .day(let day):
      guard let cell = cell as? HistoryDayCellView else { return }
      let date = HistoryText.fullDate(day, now: now(), calendar: calendar())
      let hint = shownQuery == BrowsingHistoryQuery() ? "Deletes every page visited on \(date)"
        : "Deletes the pages visited on \(date) that match the search or filter"
      cell.show(day, hint: hint, flavor: flavor)
      cell.isHovered = table.hoveredRow == row
      cell.onDelete = { [weak self] in self?.askToDelete(day) }
    case .visit(let index):
      let visit = visits[index]
      (cell as? HistoryRowCellView)?.show(visit, query: shownQuery, favicon: favicons[visit.url], clock: clock,
                                          flavor: flavor, scale: window?.backingScaleFactor ?? 2)
    case .loading:
      (cell as? ArchiveLoadingCellView)?.start(flavor: flavor)
    }
  }

  public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let rowView = tableView.makeView(withIdentifier: ArchiveRowView.identifier, owner: self) as? ArchiveRowView
      ?? ArchiveRowView(frame: .zero)
    rowView.alphaValue = 1                           // it may have faded out as another row
    rowView.isInteractive = visitIndex(row) != nil
    rowView.isHovered = table.hoveredRow == row
    rowView.hasKeyboardRing = table.hasKeyboardRing(row)
    rowView.setAccessibilityIdentifier(AXID.History.row)
    if let content = accessibilityContent(row: row) { rowView.setAccessibilityLabel(content.label) }
    return rowView
  }

  public func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
    (rowView as? ArchiveRowView)?.setButton(row == openRow ? openPill : nil)
  }

  public func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
    guard let rowView = rowView as? ArchiveRowView, let button = rowView.button else { return }
    let hadFocus = window?.firstResponder === button
    rowView.setButton(nil)
    if hadFocus { window?.makeFirstResponder(tableView) }
  }

  public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { visitIndex(row) != nil }

  /// A click, also with Shift or Command: pages only. One that hits nothing else changes nothing.
  public func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
    let pages = proposed.filteredIndexSet { visitIndex($0) != nil }
    return pages.isEmpty && !proposed.isEmpty ? tableView.selectedRowIndexes : pages
  }

  public func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isApplying else { return }
    updateCounts()
    updateOpenButton()
    userDidMove()
  }

  private func hoverDidChange() {
    tableView.enumerateAvailableRowViews { rowView, row in
      guard rowView.numberOfColumns > 0, let cell = rowView.view(atColumn: 0) as? HistoryDayCellView else { return }
      cell.isHovered = row == self.table.hoveredRow
    }
  }

  // MARK: Accessibility

  private func accessibilityContent(row: Int) -> AXProxyRowContent? {
    guard entries.indices.contains(row) else { return nil }
    switch entries[row] {
    case .day(let day):
      return AXProxyRowContent(identifier: AXID.History.day, label: day.heading.label, role: .heading)
    case .visit(let index):
      let visit = visits[index]
      let label = "\(HistoryText.title(of: visit)), \(HistoryText.host(of: visit.url)), \(clock.time(visit.visited))"
      return AXProxyRowContent(identifier: AXID.History.row, label: label)
    case .loading:
      return AXProxyRowContent(identifier: AXID.History.row, label: "Loading more")
    }
  }

  /// Open as the selected row's child, and a heading's Delete Day, of the row views there are.
  private func accessibilityButtons(row: Int) -> [NSView] {
    let button: NSButton
    if row == openRow, openPill.window != nil {
      button = openPill
    } else if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? HistoryDayCellView {
      button = cell.deleteLink
    } else {
      return []
    }
    let parent = table.axProxyRows.rowElement(forRow: row)
    button.setAccessibilityParent(parent)
    button.cell?.setAccessibilityParent(parent)
    return [button]
  }

  /// A page can be deleted where VoiceOver is, without the keyboard's selection.
  private func accessibilityActions(row: Int) -> [String] { visitIndex(row) == nil ? [] : ["Delete"] }

  private func performAccessibilityAction(row: Int) -> Bool {
    guard visitIndex(row) != nil else { return false }
    tableView.selectRowIndexes([row], byExtendingSelection: false)
    deleteSelected()
    return true
  }

  // MARK: Building

  private func buildContent() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("page"))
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
    tableView.selectionHighlightStyle = .none        // ArchiveRowView draws the selection
    tableView.focusRingType = .none
    tableView.dataSource = self
    tableView.delegate = self
    tableView.target = self
    tableView.doubleAction = #selector(rowDoubleClicked(_:))
    table.isSelectableRow = { [weak self] row in self?.visitIndex(row) != nil }
    table.isHoverableRow = { [weak self] row in
      guard let self, self.entries.indices.contains(row) else { return false }
      return self.entries[row] != .loading
    }
    table.onHoverChange = { [weak self] in self?.hoverDidChange() }
    table.onNavigationKey = { [weak self] in self?.userDidMove() }
    table.onReturn = { [weak self] in self?.openPressed(nil) }
    table.onDelete = { [weak self] in self?.deleteSelected() }
    table.menuForRow = { [weak self] row in
      guard let self, self.entries.indices.contains(row), case .day(let day) = self.entries[row] else { return nil }
      return self.dayMenu(day)
    }

    view.onLayout = { [weak self] in self?.layoutContent() }
    view.onAppearanceChange = { [weak self] in self?.appearanceDidChange() }

    scrollView.wantsLayer = true
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.documentView = tableView
    scrollView.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(listDidScroll(_:)),
                                           name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    NotificationCenter.default.addObserver(self, selector: #selector(userDidScroll(_:)),
                                           name: NSScrollView.didLiveScrollNotification, object: scrollView)

    searchField.placeholder = "Search history"
    searchField.delegate = self
    undoReporter = FieldUndoReporter(searchField)
    searchField.setAccessibilityIdentifierWithCell(AXID.History.search)
    searchField.setAccessibilityLabelWithCell("Search history")

    sourcePopUp.titlePrefix = "Show: "
    sourcePopUp.addItems(withTitles: BrowsingHistorySource.allCases.map(HistoryText.source))
    sourcePopUp.target = self
    sourcePopUp.action = #selector(sourceChosen(_:))
    sourcePopUp.setAccessibilityIdentifierWithCell(AXID.History.source)
    sourcePopUp.setAccessibilityLabelWithCell("Show")          // its value is the choice
    sourceDidChange()

    profilePopUp.titlePrefix = "Profile: "
    profilePopUp.target = self
    profilePopUp.action = #selector(profileChosen(_:))
    profilePopUp.setAccessibilityIdentifierWithCell(AXID.History.profile)

    openPill.target = self
    openPill.action = #selector(openPressed(_:))
    openPill.isEnabled = false
    openPill.setAccessibilityIdentifierWithCell(AXID.History.open)
    clearLink.target = self
    clearLink.action = #selector(clearPressed(_:))
    clearLink.isHidden = true
    clearLink.setAccessibilityIdentifierWithCell(AXID.History.clearData)
    tryAgainPill.target = self
    tryAgainPill.action = #selector(tryAgain(_:))
    tryAgainPill.isHidden = true
    tryAgainPill.setAccessibilityIdentifierWithCell(AXID.History.tryAgain)

    for label in [resultsLabel, footerLabel] {
      label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    }
    footerLabel.alignment = .right
    footerLabel.lineBreakMode = .byTruncatingHead
    resultsLabel.lineBreakMode = .byTruncatingTail
    resultsLabel.setAccessibilityIdentifierWithCell(AXID.History.results)
    footerLabel.setAccessibilityIdentifierWithCell(AXID.History.footer)
    emptyState.isHidden = true
    toastView.presenter = toasts
    toasts.view = toastView

    for subview in [sourcePopUp, resultsLabel, scrollView, emptyState, tryAgainPill, clearLink, footerLabel,
                    toastView] as [NSView] {
      view.addSubview(subview)
    }
    appearanceDidChange()
  }

  private func appearanceDidChange() {
    let flavor = view.archiveFlavor
    for label in [resultsLabel, footerLabel] {
      label.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    }
    toastView.theme = ToastView.plainTheme(flavor)       // the Library follows the system, untinted
    searchField.restyle()
    redrawCells()
  }

  /// What Tab reaches in the section, after the title bar and the rail. AppKit passes over hidden ones.
  var keyViews: [NSView] { [sourcePopUp, tableView, openPill, tryAgainPill, clearLink] }
  /// What has the focus when the section opens.
  var firstView: NSView { tableView }

  private func layoutContent() {
    let width = view.bounds.width
    let footerTop = view.bounds.height - ArchiveMetrics.footerHeight
    let listX = ArchiveMetrics.listLeading
    let listWidth = max(0, width - listX - ArchiveMetrics.listTrailing)
    let popUp = sourcePopUp.intrinsicContentSize
    let rowTop = ArchiveMetrics.stripAbove
    sourcePopUp.frame = NSRect(x: listX, y: rowTop + ((HistoryMetrics.filterRow - popUp.height) / 2).rounded(),
                               width: popUp.width, height: popUp.height)
    let labelHeight = ceil(footerLabel.intrinsicContentSize.height)
    let resultsX = sourcePopUp.frame.maxX + HistoryMetrics.filterToResults
    resultsLabel.frame = NSRect(x: resultsX, y: (sourcePopUp.frame.midY - labelHeight / 2).rounded(),
                                width: max(0, listX + listWidth - resultsX), height: labelHeight)
    let top = rowTop + HistoryMetrics.filterRow + ArchiveMetrics.stripBelow
    scrollView.frame = NSRect(x: listX, y: top, width: listWidth, height: max(0, footerTop - top))
    emptyState.frame = scrollView.frame
    let retry = tryAgainPill.intrinsicContentSize
    tryAgainPill.frame = NSRect(x: (scrollView.frame.midX - retry.width / 2).rounded(),
                                y: (scrollView.frame.midY + 62).rounded(), width: retry.width, height: retry.height)

    let footer = NSRect(x: ArchiveMetrics.footerLeading, y: footerTop,
                        width: max(0, width - ArchiveMetrics.footerLeading - ArchiveMetrics.footerTrailing),
                        height: ArchiveMetrics.footerHeight)
    ButtonGroup(extra: [clearLink]).placeRow(in: footer.offsetBy(dx: -clearLink.textInset, dy: 0), at: .leading)
    let labelX = clearLink.isHidden ? footer.minX : clearLink.frame.maxX + 2
    // The total ends under the times.
    let labelEnd = scrollView.frame.maxX - ArchiveMetrics.rowPadding
    footerLabel.frame = NSRect(x: labelX, y: (footer.midY - labelHeight / 2).rounded(),
                               width: max(0, labelEnd - labelX), height: labelHeight)

    let toastSize = toastView.preferredSize(maxWidth: max(0, width - 32))
    toastView.frame = NSRect(x: ((width - toastSize.width) / 2).rounded(),
                             y: footerTop - ArchiveMetrics.toastAboveFooter - toastSize.height,
                             width: toastSize.width, height: toastSize.height)
  }
}

/// "Delete Day..." of a heading's menu, with its day.
@MainActor
private final class HistoryDayMenuItem: NSMenuItem {
  var day: HistoryDay?
}
