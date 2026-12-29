import AppKit

/// The Spaces section of the Library window (#635, design/library-spaces): a board with one column for each Space, to
/// see everything at once and to move tabs between Spaces, to an empty one too. Moves go through `SpacesMover`, so they
/// follow the sidebar's rules in every open window; Undo is on the toast and in the Edit menu.
///
/// Changes of the sidebar are collected and shown once per turn, only for the columns they touch, and not at all while
/// the section is off screen: then the board is read again when it comes back.
@MainActor
public final class SpacesSectionController: NSObject, SpacesColumnOwner, NSSearchFieldDelegate {
  let source: any SidebarSource
  private let mover: SpacesMover
  let board = SpacesBoardView(frame: .zero)
  let searchField = ArchiveSearchField(frame: .zero)
  let toasts: ToastPresenter
  private(set) var model: SpacesBoardModel
  private(set) var drag: SpacesDrag?
  var dragged: [NodeID] { drag?.nodes ?? [] }

  /// The browser window used last, never a private one; nil when none is open. The menu of a Space runs there when that
  /// window has the Space (#1271).
  var browserWindow: (@MainActor () -> ShellWindowController?)?
  /// Every open browser window but the private ones.
  var browserWindows: (@MainActor () -> [ShellWindowController])?
  var openBrowserWindow: (@MainActor () -> ShellWindowController?)?
  /// Archives rows while no browser window is open.
  public var onArchive: (@MainActor ([NodeID]) -> Void)?
  /// Brings rows back that `onArchive` took.
  public var onReopenArchived: (@MainActor ([ReturningRow]) -> [NodeID: NodeID])?
  /// Removes a Space the user said yes to; its tabs go to the Archive. Nil: Delete Space is off.
  public var onRemoveSpace: (@MainActor (SpaceID) -> Void)?
  var spaceRemovalSheet: DialogSheet?
  var linkPasteboard = NSPasteboard.general
  /// Shows a tab in a browser window.
  public var onShowTab: (@MainActor (NodeID) -> Void)?
  /// A moved tab arrived in Today: its idle clock restarts.
  public var onTabEnteredToday: (@MainActor (NodeID) -> Void)? {
    didSet { mover.restartIdleClock = onTabEnteredToday }
  }
  /// Asks before rows go to a Space with another profile and opens their pages again there (#101). Without it, such a
  /// Space takes none.
  public var profileMover: ProfileMover? { didSet { model.asksAcrossProfiles = profileMover != nil } }
  /// The favicon an open window has for a tab.
  public var openFavicon: (@MainActor (NodeID) -> NSImage?)?
  /// The stored favicons of tabs no window has one for.
  public var storedFavicons: (@MainActor (Set<NodeID>) async -> [NodeID: Data])?
  /// The view Tab goes to changed.
  var onKeyViewsChange: (@MainActor () -> Void)?
  /// What VoiceOver is told; tests replace it.
  var announce: @MainActor (String) -> Void = { text in
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
      .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
    ])
  }
  var reduceMotion: @MainActor () -> Bool = { ArchiveMotion.reduceMotion() }
  /// Whether changes are worth showing now; tests replace it.
  lazy var isOnScreen: @MainActor () -> Bool = { [weak self] in
    guard let self, let window = board.window else { return false }
    return isOpen && window.isVisible && !board.isHiddenOrHasHiddenAncestor
  }

  private var isOpen = false
  private var observation: SidebarObservation?
  private var undoReporter: FieldUndoReporter?
  private var undoStack: [SpacesMove] = []
  private var redoStack: [SpacesMove] = []
  private static let undoLimit = 50
  /// A Clear of Today, with how many moves were on the undo stack then, so Undo takes them in order.
  private struct Clear {
    let id: UUID
    var moves: Int
    var rows: Set<NodeID>
    var undo: @MainActor () -> Bool?
  }
  private var clears: [Clear] = []
  /// The rows an Undo here can still take back from the Archive, so it keeps their entries (#1072).
  var archivedRowsToReopen: Set<NodeID> { clears.reduce(into: []) { $0.formUnion($1.rows) } }
  /// The column the keyboard goes to.
  private weak var focusedColumn: SpacesColumnView?
  private weak var targetColumn: SpacesColumnView?
  /// Where the drag is in the window, and the view AppKit told last.
  private var dragPlace: (point: NSPoint, view: ObjectIdentifier)?
  let dragClock = SpacesDragClock()

  // What changed since the board was last read.
  private var staleSpaces: Set<SpaceID> = []
  private var isBoardStale = true
  private var isFlushScheduled = false
  /// How often a column was read, for tests.
  private(set) var columnReads = 0

  private let faviconLoader = FaviconImageLoader<NodeID>()
  private var favicons: [NodeID: NSImage] = [:]
  private var askedFavicons: Set<NodeID> = []
  private var wantedFavicons: Set<NodeID> = []
  private(set) var faviconTask: Task<Void, Never>?

  public init(source: any SidebarSource, mover: SpacesMover, toastSleep: ToastSleep? = nil) {
    self.source = source
    self.mover = mover
    model = SpacesBoardModel(source: source)
    toasts = ToastPresenter(sleep: toastSleep)
    super.init()
    board.toastView.presenter = toasts
    toasts.view = board.toastView
    board.toastView.theme = ToastView.plainTheme(board.archiveFlavor)
    board.columnsView.owner = self
    dragClock.onFrame = { [weak self] seconds in self?.scrollForDrag(seconds: seconds) ?? false }
    board.onUndo = { [weak self] in self?.undo() }
    board.onRedo = { [weak self] in self?.redo() }
    board.canUndo = { [weak self] in
      self?.forgetTakenBackClears()
      return self.map { !$0.undoStack.isEmpty || !$0.clears.isEmpty } ?? false
    }
    board.canRedo = { [weak self] in self?.redoStack.isEmpty == false }
    board.onShown = { [weak self] in self?.flushIfShown() }
    searchField.placeholder = "Search tabs"
    searchField.setAccessibilityLabelWithCell("Search tabs")
    searchField.setAccessibilityIdentifierWithCell(AXID.LibrarySpaces.search)
    searchField.delegate = self
    undoReporter = FieldUndoReporter(searchField)
    observation = source.observe { [weak self] change in self?.note(change) }
  }

  // MARK: The Library window

  var view: NSView { board }
  var columns: [SpacesColumnView] { board.columns }
  var isSearching: Bool { model.isSearching }

  /// What has the focus when the section comes up: the column used last, else the first with rows.
  var firstView: NSView? { keyboardColumn?.table }
  var keyViews: [NSView] { firstView.map { [$0] } ?? [] }

  private var keyboardColumn: SpacesColumnView? {
    if let focusedColumn, !focusedColumn.column.nodes.isEmpty, columns.contains(where: { $0 === focusedColumn }) {
      return focusedColumn
    }
    return columns.first { !$0.column.nodes.isEmpty }
  }

  /// The section came on screen. `startsOver`: with an empty search.
  func open(startsOver: Bool) {
    isOpen = true
    if startsOver { setSearchText("") }
    isBoardStale = true
    flush(animated: false)
  }

  /// Another section shows.
  func leave() {
    isOpen = false
    toasts.dismiss()
  }

  /// Escape: clears the search; false when there was none.
  func clearSearchText() -> Bool {
    guard !searchField.stringValue.isEmpty else { return false }
    setSearchText("")
    return true
  }

  func setSearchText(_ text: String) {
    if searchField.stringValue != text { searchField.stringValue = text }
    guard text != model.query else { return }
    model.query = text
    isBoardStale = true
    flush(animated: false)
  }

  public func controlTextDidChange(_ obj: Notification) { setSearchText(searchField.stringValue) }

  public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.cancelOperation(_:)):
      if !clearSearchText() { board.window?.performClose(nil) }
      return true
    case #selector(NSResponder.moveDown(_:)):
      guard let column = keyboardColumn else { return true }
      board.window?.makeFirstResponder(column.table)
      if column.selectedNodes.isEmpty, let row = column.column.lines.firstIndex(where: { $0.node != nil }) {
        column.table.moveKeyboard(to: row)
      }
      return true
    case #selector(NSResponder.insertNewline(_:)):
      return true
    default:
      return false
    }
  }

  // MARK: Changes of the sidebar

  private func note(_ change: SidebarChange) {
    switch change {
    case .structure(let location):
      if case .favorites = location { return }
      if let space = self.space(of: location) { staleSpaces.insert(space) } else { isBoardStale = true }
    case .node(let id):
      guard let space = source.spaceID(containing: id) else { return }
      staleSpaces.insert(space)
    case .spaceAdded, .spaceRemoved, .spaceMoved, .spaceChanged:
      isBoardStale = true
    }
    guard isOnScreen(), !isFlushScheduled else { return }
    isFlushScheduled = true
    Task { [weak self] in
      guard let self else { return }
      isFlushScheduled = false
      flush(animated: false)
    }
  }

  private func space(of location: SidebarLocation) -> SpaceID? {
    switch location {
    case .pinned(let space), .today(let space): space
    case .folder(let id), .split(let id): source.spaceID(containing: id)
    case .favorites: nil
    }
  }

  private func flushIfShown() {
    if isOpen, isBoardStale || !staleSpaces.isEmpty { flush(animated: false) }
  }

  /// Shows what changed since the last time.
  func flush(animated: Bool) {
    guard isOpen else { return }
    let place = focusPlace
    showChanges(animated: animated)
    keepFocus(from: place)
  }

  private func showChanges(animated: Bool) {
    let reduce = reduceMotion()
    if isBoardStale {
      isBoardStale = false
      staleSpaces = []
      model.openFolders = model.openFolders.filter { source.node($0) != nil }
      let known = Dictionary(uniqueKeysWithValues: columns.map { ($0.space, $0) })
      columnReads += source.spaceOrder.count
      board.setColumns(model.columns().map { column in
        let view = known[column.id] ?? SpacesColumnView(column: column, owner: self, board: board.scrollView)
        show(column, in: view, animated: animated, reduceMotion: reduce)
        return view
      })
    } else {
      let stale = staleSpaces
      staleSpaces = []
      for view in columns where stale.contains(view.space) {
        guard let column = model.column(view.space) else { continue }
        columnReads += 1
        show(column, in: view, animated: animated, reduceMotion: reduce)
      }
    }
    onKeyViewsChange?()
  }

  /// The focus before a change: what has it, the position of its column, and whether the board had rows.
  private var focusPlace: (holder: NSResponder?, index: Int?, hadRows: Bool) {
    let holder = board.window?.firstResponder
    return (holder, columns.firstIndex { $0.table === holder }, firstView != nil)
  }

  /// A column that lost its rows, or went with its Space, gave up the focus: the nearest one with rows takes it and
  /// comes into sight. When nothing had the focus because there were no rows, the first column that has some takes it.
  private func keepFocus(from place: (holder: NSResponder?, index: Int?, hadRows: Bool)) {
    guard let window = board.window else { return }
    guard let index = place.index else {
      if place.holder === window, !place.hadRows, let firstView { window.makeFirstResponder(firstView) }
      return
    }
    let withRows = columns.indices.filter { !columns[$0].column.nodes.isEmpty }
    guard !withRows.contains(where: { columns[$0].table === place.holder }) else { return }
    guard let nearest = withRows.min(by: { abs($0 - index) < abs($1 - index) }) else {
      window.makeFirstResponder(nil)
      return
    }
    focus(columns[nearest])
  }

  private func focus(_ column: SpacesColumnView) {
    board.layoutSubtreeIfNeeded()
    board.reveal(column)
    board.window?.makeFirstResponder(column.table)
  }

  private func show(_ column: SpacesColumn, in view: SpacesColumnView, animated: Bool, reduceMotion: Bool) {
    guard let theme = source.space(column.id)?.theme else { return }
    view.apply(column, theme: theme, animated: animated, reduceMotion: reduceMotion)
  }

  func reveal(_ column: SpacesColumnView) {
    board.layoutSubtreeIfNeeded()
    board.reveal(column)
  }

  func rename(_ space: SpaceID, to title: String) { source.renameSpace(space, to: title) }

  func column(of space: SpaceID) -> SpacesColumnView? { columns.first { $0.space == space } }

  // MARK: Icons

  func icon(of node: NodeID, showsRows: Bool, flavor: ThemeFlavor, scale: CGFloat) -> NSImage? {
    switch source.node(node) {
    case .folder?:
      source.nodeIcon(node).map {
        SidebarGlyphs.customIcon($0, flavor: flavor, size: SpacesMetrics.icon, scale: scale)
      } ?? SidebarGlyphs.symbol(showsRows ? "folder.fill" : "folder", flavor: flavor, scale: scale)
    case .split?: SidebarGlyphs.symbol("rectangle.split.2x1", flavor: flavor, scale: scale)
    case .tab(_, let url, let title)?:
      favicon(of: node)
        ?? SidebarGlyphs.letter(for: title, url: url, flavor: flavor, size: SpacesMetrics.icon, scale: scale)
    case nil: nil
    }
  }

  private func favicon(of node: NodeID) -> NSImage? {
    if let image = favicons[node] ?? openFavicon?(node) { return image }
    if storedFavicons != nil, askedFavicons.insert(node).inserted {
      wantedFavicons.insert(node)
      loadFavicons()
    }
    return nil
  }

  /// One read for the rows that came up in this turn.
  private func loadFavicons() {
    guard faviconTask == nil else { return }
    faviconTask = Task { [weak self] in
      await Task.yield()
      guard let self else { return }
      let wanted = wantedFavicons
      wantedFavicons = []
      let loaded = await storedFavicons?(wanted) ?? [:]
      setFavicons(loaded.filter { self.favicons[$0.key] == nil })
      faviconTask = nil
      if !wantedFavicons.isEmpty { loadFavicons() }
    }
  }

  /// A page reported another favicon.
  public func faviconChanged(_ data: Data?, of node: NodeID) {
    guard let data else {
      faviconLoader.cancel(node)
      if favicons.removeValue(forKey: node) != nil { refreshRow(of: [node]) }
      return
    }
    setFavicons([node: data])
  }

  /// Favicons that came with an import or a restore, or from the store.
  public func setFavicons(_ batch: [NodeID: Data]) {
    guard !batch.isEmpty else { return }
    faviconLoader.load(batch) { [weak self] images in
      guard let self else { return }
      for (node, image) in images { favicons[node] = image }
      refreshRow(of: Set(images.keys))
    }
  }

  private func refreshRow(of nodes: Set<NodeID>) {
    guard isOnScreen() else { return }
    for view in columns where view.column.nodes.contains(where: nodes.contains) { view.refreshRows() }
  }

  func settleFavicons() async {
    while let task = faviconTask { await task.value }
    await faviconLoader.settle()
  }

  // MARK: Selection and focus

  /// One column has the selection.
  func selectionChanged(in column: SpacesColumnView) {
    guard !column.selectedNodes.isEmpty else { return }
    for other in columns where other !== column { other.clearSelection() }
    setFocusedColumn(column)
  }

  func focusChanged(to column: SpacesColumnView) { setFocusedColumn(column) }

  private func setFocusedColumn(_ column: SpacesColumnView) {
    guard column !== focusedColumn else { return }
    focusedColumn = column
    onKeyViewsChange?()
  }

  func moveFocus(from column: SpacesColumnView, by step: Int) {
    guard let index = columns.firstIndex(where: { $0 === column }) else { return }
    var next = index + step
    while let candidate = columns[safe: next] {
      if !candidate.column.nodes.isEmpty {
        board.reveal(candidate)
        candidate.takeKeyboard(near: column.keyboardHeight)
        return
      }
      next += step
    }
  }

  func open(_ node: NodeID) {
    switch source.node(node) {
    case .tab?: onShowTab?(node)
    case .split?: if let pane = source.children(of: .split(node)).first { onShowTab?(pane) }
    case .folder?, nil: break
    }
  }

  func setFolder(_ node: NodeID, open: Bool) {
    if open { model.openFolders.insert(node) } else { model.openFolders.remove(node) }
    if let space = source.spaceID(containing: node) { staleSpaces.insert(space) }
    flush(animated: true)
  }

  // MARK: Moving

  /// The other Spaces rows of `space` can go to, in sidebar order. One with another profile is left out where that move
  /// cannot be asked first (#611).
  func moveTargets(from space: SpaceID) -> [SpacesTarget] {
    let profile = source.space(space)?.profile
    var names: Set<String> = []
    let count = source.spaceOrder.count
    return source.spaceOrder.enumerated().compactMap { index, id in
      guard let info = source.space(id) else { return nil }
      var name = info.title                          // a later one with the same name gets its position
      while !names.insert(name).inserted { name += ", \((index + 1).formatted()) of \(count.formatted())" }
      return id != space && (profileMover != nil || info.profile == profile) ? SpacesTarget(id: id, title: name) : nil
    }
  }

  func menu(for nodes: [NodeID], in space: SpaceID) -> NSMenu? {
    let menu = NSMenu()
    menu.autoenablesItems = false
    if nodes.count == 1, let node = nodes.first {
      switch source.node(node) {
      case .folder?: break
      case .split?, .tab?:
        menu.addItem(SpacesMenuItem("Show Tab") { [weak self] in self?.open(node) })
        menu.addItem(.separator())
      case nil: return nil
      }
    }
    let submenu = NSMenu()
    submenu.autoenablesItems = false
    for target in moveTargets(from: space) {
      submenu.addItem(SpacesMenuItem(target.title) { [weak self] in self?.move(nodes, toSpace: target.id) })
    }
    let item = NSMenuItem(title: "Move to Space", action: nil, keyEquivalent: "")
    item.submenu = submenu
    item.isEnabled = !submenu.items.isEmpty
    menu.addItem(item)
    return menu
  }

  func move(_ nodes: [NodeID], toSpace space: SpaceID) { perform(nodes, to: .space(space)) }

  @discardableResult
  private func perform(_ nodes: [NodeID], to place: SpacesPlace) -> Bool {
    let location: SidebarLocation = switch place {
    case .space(let id): .today(id)
    case .at(let location, _): location
    }
    let asked = profileMover?.move(mover.moved(nodes), to: location, on: board.window,
                                   onError: { [weak self] in self?.showError($0) }) { [weak self] in
      self?.write(nodes, to: place, acrossProfiles: true) ?? false
    }
    return asked ?? write(nodes, to: place, acrossProfiles: false)
  }

  private func write(_ nodes: [NodeID], to place: SpacesPlace, acrossProfiles: Bool) -> Bool {
    do {
      guard let move = try mover.move(nodes, to: place, acrossProfiles: acrossProfiles) else { return false }
      undoStack.append(move)
      if undoStack.count > Self.undoLimit {
        undoStack.removeFirst()
        for index in clears.indices { clears[index].moves = max(0, clears[index].moves - 1) }
      }
      redoStack = []
      showMoved(move)
      // Without a toast of its own, it takes down the one of the move before: that is not the newest any more.
      if move.changedSpace { showToast(for: move) } else { toasts.dismiss { $0.kind == .undo } }
      return true
    } catch {
      showError(error as? SpacesMoveError == .otherProfile
        ? "Tabs can\u{2019}t move to a Space with another profile yet" : Self.failed)
      return false
    }
  }

  private static let failed = "The move didn\u{2019}t work"

  private func showError(_ text: String) {
    toasts.show(Toast(text: text, kind: .error))
    board.needsLayout = true
  }

  /// Its Undo takes back this move only, never an older one.
  private func showToast(for move: SpacesMove) {
    guard let title = source.space(move.space)?.title else { return }
    toasts.show(Toast(text: "Moved to \(title)", kind: .undo, glyph: "arrow.right", actionTitle: "Undo")) {
      [weak self] in
      guard let self, undoStack.last == move else { return }
      step(from: \.undoStack, to: \.redoStack, verb: "Undone", triesOlder: false)
    }
    board.needsLayout = true
  }

  /// The rows show in their new place, selected, and the focus goes with them when it was on the board: straight there,
  /// so the board does not scroll to a column near the old place first.
  private func showMoved(_ move: SpacesMove) {
    let place = focusPlace
    if isOpen { showChanges(animated: true) }
    let column = self.column(of: move.space)
    column?.select(move.nodes)
    // A search can hide the moved rows.
    if place.index != nil, let column, !column.column.nodes.isEmpty { focus(column) } else { keepFocus(from: place) }
  }

  /// The newest first, a move or a Clear. What moved on since, or was taken back in a window, has nothing to undo.
  func undo() {
    forgetTakenBackClears()
    while true {
      if let clear = clears.last, clear.moves >= undoStack.count {
        clears.removeLast()
        if undoClear(clear.rows, clear.undo) { return }
      } else if undoStack.isEmpty || step(from: \.undoStack, to: \.redoStack, verb: "Undone", triesOlder: false) {
        return
      }
    }
  }

  /// A Clear taken back in a window has all its rows again: there is nothing left to undo here.
  private func forgetTakenBackClears() {
    clears.removeAll { clear in !clear.rows.isEmpty && clear.rows.allSatisfy { source.node($0) != nil } }
  }

  /// Today tabs went to the Archive from the menu of a Space (#1271): the message is where the user clicked. The same
  /// `id` again: more of that Clear's tabs went.
  func showCleared(_ id: UUID, rows: Set<NodeID>, tabs: Int, undo: @escaping @MainActor () -> Bool?) {
    if let index = clears.firstIndex(where: { $0.id == id }) {
      clears[index].rows = rows
      clears[index].undo = undo
    } else {
      clears.append(Clear(id: id, moves: undoStack.count, rows: rows, undo: undo))
      if clears.count > Self.undoLimit { clears.removeFirst() }
      redoStack = []
    }
    guard isOpen, isNewest(id) else { return }
    let text = ShellWindowController.archivedToastText(count: tabs)
    toasts.show(Toast(text: text, kind: .undo, actionTitle: "Undo")) { [weak self] in
      guard let self, isNewest(id) else { return }
      clears.removeLast()
      undoClear(rows, undo)
    }
    board.needsLayout = true
  }

  private func isNewest(_ id: UUID) -> Bool {
    clears.last.map { $0.id == id && $0.moves >= undoStack.count } ?? false
  }

  /// True when this Undo ends here: the tabs are back, or it said that they stay in the Archive, and then nothing
  /// older goes with the same press. `undo` answers nil when the Clear was taken back already: nothing to say.
  @discardableResult
  private func undoClear(_ rows: Set<NodeID>, _ undo: @MainActor () -> Bool?) -> Bool {
    toasts.dismiss { $0.kind == .undo }
    switch undo() {
    case true?:
      announce("Undone")
      return true
    case false? where rows.allSatisfy({ source.node($0) == nil }):
      showError(ShellWindowController.restoreFailedText)
      return true
    default: return false
    }
  }

  func redo() { step(from: \.redoStack, to: \.undoStack, verb: "Moved again") }

  /// Takes the newest move back. One whose rows have all moved on since has nothing to take back: with `triesOlder` the
  /// next older one is tried. One the sidebar refuses whole stays the newest, so it can be tried again, and no older
  /// one goes before it. When only some rows are refused, the others go back and the refused ones stay where they are.
  /// False when there was nothing to take back.
  ///
  /// A page that has to open again in its old profile and asks before it closes is asked first (#101). The move stays
  /// the newest until every page has agreed to go; one that stays, or that waits for an answer already, stops it. After
  /// an answer (`isAnswered`) the same move goes on, and never an older one.
  @discardableResult
  private func step(from: ReferenceWritableKeyPath<SpacesSectionController, [SpacesMove]>,
                    to: ReferenceWritableKeyPath<SpacesSectionController, [SpacesMove]>, verb: String,
                    triesOlder: Bool = true, isAnswered: Bool = false) -> Bool {
    toasts.dismiss { $0.kind == .undo }
    while let move = self[keyPath: from].last {
      let tabs = mover.tabsChangingProfile(undoing: move)
      if let profileMover, !tabs.isEmpty {
        if profileMover.isWaitingToClose(tabs) {
          showError(ProfileMover.waitsToClose)
          return true                                          // it stays the newest: nothing older goes first
        }
        if !isAnswered { profileMover.showLeftPages() }           // of an Undo that never got its answer
        let asks = profileMover.askBeforeClosing(tabs) { [weak self] leaves in
          guard let self else { return }
          if leaves, self[keyPath: from].last == move {
            step(from: from, to: to, verb: verb, triesOlder: false, isAnswered: true)
            return
          }
          profileMover.showLeftPages()
          if !leaves { showError(ProfileMover.staysOpen) }
        }
        if asks { return true }
      }
      self[keyPath: from].removeLast()
      let (again, wasRefused) = takeBack(move, reloading: tabs)
      if let again {
        self[keyPath: to].append(again)
        showMoved(again)
      } else if wasRefused {
        self[keyPath: from].append(move)
      }
      if wasRefused { showError(Self.failed) } else if again != nil { announce(verb) }
      if again != nil || wasRefused { return true }
      if !triesOlder { return false }
    }
    return false
  }

  /// The pages of `tabs` open again in their old profile.
  private func takeBack(_ move: SpacesMove, reloading tabs: [NodeID]) -> (again: SpacesMove?, wasRefused: Bool) {
    guard !tabs.isEmpty, let profileMover else { return mover.undo(move) }
    var result: (again: SpacesMove?, wasRefused: Bool) = (nil, true)            // refused, unless it gets to the rows
    profileMover.exchange(tabs) {
      result = mover.undo(move)
      return result.again != nil
    }
    return result
  }

  // MARK: Dragging

  func beginDrag(of nodes: [NodeID]) {
    drag = model.drag(of: mover.moved(nodes))
    for view in columns { view.refreshRows() }
  }

  func endDrag() {
    drag = nil
    dragPlace = nil
    dragClock.stop()
    showTarget(nil, in: nil)
    for view in columns {
      view.refreshRows()
      view.table.hoverUnderPointer()
    }
  }

  func dragMoved(to windowPoint: NSPoint, over view: NSView) -> NSDragOperation {
    guard drag != nil else { return [] }
    dragPlace = (windowPoint, ObjectIdentifier(view))
    let (column, drop) = target(at: windowPoint)
    showTarget(drop, in: column)
    let scrolls = board.scrollTarget(forDragAt: windowPoint, step: 1) != nil
      || column?.scrollTarget(forDragAt: windowPoint, step: 1) != nil
    if scrolls { dragClock.start(in: board) } else { dragClock.stop() }
    // AppKit may not ask again before the drop, and the scroll can still bring a column here: `performDrop` decides.
    return drop != nil || scrolls ? .move : []
  }

  /// The drag left `view`; it may be over another one already.
  func dragLeft(_ view: NSView) {
    guard dragPlace?.view == ObjectIdentifier(view) else { return }
    dragPlace = nil
    dragClock.stop()
    showTarget(nil, in: nil)
  }

  func performDrop(at windowPoint: NSPoint) -> Bool {
    dragPlace = nil
    dragClock.stop()
    guard let drop = target(at: windowPoint).drop else {
      showTarget(nil, in: nil)
      return false
    }
    let nodes = dragged
    endDrag()
    return perform(nodes, to: drop.place)
  }

  /// Scrolls for a frame of `seconds` while the drag rests near an edge, and shows what is under the pointer then.
  /// False: there is nothing to scroll.
  @discardableResult
  func scrollForDrag(seconds: Double) -> Bool {
    guard drag != nil, let point = dragPlace?.point else { return false }
    let step = max(1, (SpacesMetrics.scrollSpeed * min(seconds, 0.05)).rounded())
    let column = target(at: point).column
    let x = board.scrollTarget(forDragAt: point, step: step), y = column?.scrollTarget(forDragAt: point, step: step)
    if let x { board.scroll(toX: x) }
    if let y { column?.scroll(toY: y) }
    guard x != nil || y != nil else { return false }
    let next = target(at: point)
    showTarget(next.drop, in: next.column)
    return true
  }

  private func target(at windowPoint: NSPoint) -> (column: SpacesColumnView?, drop: SpacesBoardModel.Drop?) {
    guard let column = columns.first(where: { $0.bounds.contains($0.convert(windowPoint, from: nil)) })
    else { return (nil, nil) }
    return (column, column.drop(at: column.convert(windowPoint, from: nil)))
  }

  private func showTarget(_ drop: SpacesBoardModel.Drop?, in column: SpacesColumnView?) {
    for other in columns where other !== column { other.show(nil) }
    column?.show(drop)
    if targetColumn !== column { targetColumn = nil }
    guard let column, drop != nil, targetColumn == nil else { return }
    targetColumn = column
    announce("Drop in \(column.column.title)")
  }
}

/// A menu item that runs a closure.
@MainActor
final class SpacesMenuItem: NSMenuItem {
  private let run: @MainActor () -> Void

  init(_ title: String, run: @escaping @MainActor () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(chosen(_:)), keyEquivalent: "")
    target = self
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func chosen(_ sender: Any?) { run() }
}
