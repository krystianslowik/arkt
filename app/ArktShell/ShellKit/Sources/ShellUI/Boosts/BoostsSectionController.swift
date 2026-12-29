import AppKit
import EngineAPI

/// The Boosts section of the Library window (#645, design/boosts/README.md, "In the Library"): every Boost in one list,
/// by site, to turn off, to open its site or to delete. A search by site or by what a Boost changes; the footer says
/// what a Boost is.
@MainActor
public final class BoostsSectionController: NSObject, NSSearchFieldDelegate {
  let center: BoostsCenter
  let board = BoostsBoardView(frame: .zero)
  let searchField = ArchiveSearchField(frame: .zero)
  private(set) var query = ""
  private(set) var deleteSheet: DialogSheet?
  /// Has VoiceOver say something; tests replace it.
  var announce: @MainActor (String) -> Void = { AXAnnouncement.post($0, priority: .medium) }
  private var observation: BoostsCenter.Observation?
  private var undoReporter: FieldUndoReporter?

  /// Opens a site in a browser window.
  public var onOpenSite: (@MainActor (URL) -> Void)?
  var onKeyViewsChange: (@MainActor () -> Void)?
  var onCountChange: (@MainActor () -> Void)?

  public init(center: BoostsCenter) {
    self.center = center
    super.init()
    searchField.placeholder = "Search Boosts"
    searchField.setAccessibilityLabelWithCell("Search Boosts")
    searchField.setAccessibilityIdentifierWithCell(AXID.Boosts.search)
    searchField.delegate = self
    undoReporter = FieldUndoReporter(searchField)
    observation = center.observe { [weak self] _ in
      self?.reload()
      self?.onCountChange?()
    }
    reload()
  }

  // MARK: The Library window

  var view: NSView { board }
  var count: Int { center.boosts.count }
  var firstView: NSView? { board.rows.first?.onSwitch }
  var keyViews: [NSView] { board.rows.flatMap { [$0.onSwitch, $0.moreButton] as [NSView] } }

  func open(startsOver: Bool) { if startsOver { setSearchText("") } }

  /// Escape: clears the search; false when there was none.
  func clearSearchText() -> Bool {
    guard !searchField.stringValue.isEmpty else { return false }
    setSearchText("")
    return true
  }

  func setSearchText(_ text: String) {
    if searchField.stringValue != text { searchField.stringValue = text }
    let old = query
    query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    reload()
    guard query != old, !query.isEmpty, board.window?.isVisible == true, !board.isHidden else { return }
    let count = board.rows.count
    announce(count == 0 ? "No results" : count == 1 ? "1 result" : "\(count.formatted()) results")
  }

  public func controlTextDidChange(_ obj: Notification) { setSearchText(searchField.stringValue) }

  public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.cancelOperation(_:)):
      if !clearSearchText() { board.window?.performClose(nil) }
      return true
    case #selector(NSResponder.moveDown(_:)):
      if let firstView { board.window?.makeFirstResponder(firstView) }
      return true
    case #selector(NSResponder.insertNewline(_:)): return true
    default: return false
    }
  }

  // MARK: Rows

  /// By site or by what a Boost changes, compared as every search does it (#1262): a host ignores case only, so a
  /// look-alike is not found by its plain name (#732).
  var visible: [SiteBoost] {
    guard !query.isEmpty else { return center.boosts }
    let host = SearchText.shownHost(query), name = SearchText.fold(query)
    return center.boosts.filter { boost in
      [boost.site, boost.shownSite].contains { SearchText.shownHost($0).contains(host) }
        || SearchText.fold(boost.summary).contains(name)
    }
  }

  private func reload() {
    let visible = visible
    let sites = visible.map(\.site)
    if sites == board.rows.map(\.boost.site) {
      for (row, boost) in zip(board.rows, visible) { row.update(boost, animated: board.window != nil) }
    } else {
      let old = board.rows
      let focused = old.firstIndex { row in
        (board.window?.firstResponder as? NSView)?.isDescendant(of: row) == true
      }
      let kept = Dictionary(uniqueKeysWithValues: old.map { ($0.boost.site, $0) })
      board.show(visible.map { boost in
        let row = kept[boost.site] ?? makeRow(boost)
        row.update(boost, animated: false)
        return row
      })
      // The row with the keyboard went: the next one takes it.
      if let focused, !sites.contains(old[focused].boost.site) {
        let next: NSView = board.rows.isEmpty ? searchField : board.rows[min(focused, board.rows.count - 1)].onSwitch
        board.window?.makeFirstResponder(next)
      }
      onKeyViewsChange?()
    }
    board.showEmpty(!visible.isEmpty ? nil : center.boosts.isEmpty
      ? ("No Boosts yet", "Open a site, Control-click its address and choose Boost This Site.",
         LibrarySection.boosts.symbolName)
      : ("No results", "Nothing in Boosts matches \u{201C}\(query)\u{201D}.", "magnifyingglass"))
  }

  private func makeRow(_ boost: SiteBoost) -> BoostRowView {
    let row = BoostRowView(boost)
    row.onSwitched = { [weak self] site, on in self?.center.setOn(on, for: site) }
    row.onOpen = { [weak self] site in self?.openSite(site) }
    row.onDelete = { [weak self] site in self?.confirmDelete(site) }
    return row
  }

  private func openSite(_ site: String) {
    // The scheme the address bar would take. One word is a search there; here it is a host of the user's network.
    if let url = URLInputParser.url(from: site) ?? URL(string: "http://\(site)") { onOpenSite?(url) }
  }

  private func confirmDelete(_ site: String) {
    guard deleteSheet == nil, let window = board.window, let boost = center.boost(of: site) else { return }
    let sheet = DialogSheet(content: WindowBoosts.deleteQuestion(boost))
    deleteSheet = sheet
    sheet.onAnswer = { [weak self] answer in
      self?.deleteSheet = nil
      if answer == .primary { self?.center.remove(site) }
    }
    sheet.begin(on: window)
  }
}

/// One Boost: the site's letter on a tile, the site, what is changed, the switch and the menu.
@MainActor
final class BoostRowView: NSView {
  static let height: CGFloat = 56
  static let tile: CGFloat = 32
  static let dimmed: CGFloat = 0.5
  private(set) var boost: SiteBoost
  private let tile = NSView()
  private let letter = TokenLabel(labelWithString: "")
  let siteLabel = TokenLabel(labelWithString: "")
  let summaryLabel = TokenLabel(labelWithString: "")
  let onSwitch = SettingsSwitch(frame: .zero)
  let moreButton: DownloadIconButton
  var onSwitched: (@MainActor (String, Bool) -> Void)?
  var onOpen: (@MainActor (String) -> Void)?
  var onDelete: (@MainActor (String) -> Void)?

  init(_ boost: SiteBoost) {
    self.boost = boost
    moreButton = DownloadIconButton(symbol: "ellipsis", label: "More for \(boost.shownSite)")
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    tile.wantsLayer = true
    ControlStyle.round(tile.layer, corner: ControlStyle.corner(height: Self.tile))
    letter.font = ShellType.bodyEmphasis.font
    letter.alignment = .center
    letter.stringValue = boost.shownSite.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "#"
    letter.hideFromAccessibility()
    siteLabel.stringValue = boost.shownSite
    siteLabel.toolTip = boost.shownSite
    siteLabel.font = ShellType.rowTitle.font
    siteLabel.lineBreakMode = .byTruncatingMiddle
    siteLabel.baseWritingDirection = .leftToRight
    summaryLabel.font = ShellType.caption.font
    summaryLabel.lineBreakMode = .byTruncatingTail
    for label in [siteLabel, summaryLabel] { label.hideFromAccessibility() }                  // the row says them
    onSwitch.setAccessibilityLabelWithCell("Boost for \(boost.shownSite)")
    onSwitch.onChange = { [weak self] on in self.map { $0.onSwitched?($0.boost.site, on) } }
    moreButton.target = self
    moreButton.action = #selector(morePressed(_:))
    for view in [tile, siteLabel, summaryLabel, onSwitch, moreButton] as [NSView] { addSubview(view) }
    tile.addSubview(letter)
    update(boost, animated: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func update(_ boost: SiteBoost, animated: Bool) {
    self.boost = boost
    summaryLabel.stringValue = boost.summary
    summaryLabel.toolTip = boost.summary
    onSwitch.setOn(boost.isOn, animated: animated)
    for view in [tile, siteLabel, summaryLabel] as [NSView] { view.alphaValue = boost.isOn ? 1 : Self.dimmed }
    setAccessibilityLabel("\(boost.shownSite), \(boost.summary), \(boost.isOn ? "on" : "off")")
  }

  func makeMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let open = NSMenuItem(title: "Open Site", action: #selector(openSite(_:)), keyEquivalent: "")
    let delete = NSMenuItem(title: "Delete Boost...", action: #selector(deleteBoost(_:)), keyEquivalent: "")
    for item in [open, delete] { item.target = self }
    menu.items = [open, .separator(), delete]
    return menu
  }

  override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

  @objc private func morePressed(_ sender: NSButton) {
    makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
  }
  @objc private func openSite(_ sender: Any?) { onOpen?(boost.site) }
  @objc private func deleteBoost(_ sender: Any?) { onDelete?(boost.site) }

  override func layout() {
    super.layout()
    let flavor = archiveFlavor, side = ControlStyle.small.height, inset: CGFloat = 10
    ArchiveMotion.set { tile.layer?.backgroundColor = ShellTokens.controlFill1.resolve(flavor).cgColor }
    for label in [letter, siteLabel] { label.textColor = ShellTokens.primaryText.resolve(flavor).nsColor() }
    summaryLabel.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    tile.frame = NSRect(x: inset, y: (bounds.height - Self.tile) / 2, width: Self.tile, height: Self.tile)
    letter.frame = NSRect(x: 0, y: (Self.tile - 17) / 2, width: Self.tile, height: 17)
    moreButton.frame = NSRect(x: bounds.width - inset - side, y: (bounds.height - side) / 2, width: side, height: side)
    let size = SettingsMetrics.switchSize
    onSwitch.frame = NSRect(x: moreButton.frame.minX - 10 - size.width, y: (bounds.height - size.height) / 2,
                            width: size.width, height: size.height)
    let x = tile.frame.maxX + 12, width = max(0, onSwitch.frame.minX - 12 - x)
    siteLabel.frame = NSRect(x: x, y: 11, width: width, height: 17)
    siteLabel.stringValue = siteLabel.font.map {
      SiteText(hostOrAddress: boost.shownSite).fitted(width: width, font: $0)
    } ?? boost.shownSite
    summaryLabel.frame = NSRect(x: x, y: 29, width: width, height: 16)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// The section's list with its footer, or the empty state.
@MainActor
final class BoostsBoardView: NSView {
  static let footerHeight: CGFloat = 44
  private(set) var rows: [BoostRowView] = []
  let scrollView = NSScrollView()
  private let list = FlippedView()
  let footer = TokenLabel(
    labelWithString: "Boosts change how a site looks on this Mac. Each one runs only on its own site.")
  let emptyState = ArchiveEmptyStateView(frame: .zero)

  override init(frame: NSRect) {
    super.init(frame: frame)
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.scrollerStyle = .overlay
    scrollView.documentView = list
    list.setAccessibilityElement(true)
    list.setAccessibilityRole(.list)
    list.setAccessibilityLabel("Boosts")
    footer.font = ShellType.caption.font
    footer.lineBreakMode = .byTruncatingTail
    footer.toolTip = footer.stringValue
    for view in [scrollView, footer, emptyState] as [NSView] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func show(_ next: [BoostRowView]) {
    for row in rows where !next.contains(row) { row.removeFromSuperview() }
    rows = next
    for row in next where row.superview == nil { list.addSubview(row) }
    list.setAccessibilityChildren(next)
    needsLayout = true
  }

  /// The words in place of the list; nil: the list.
  func showEmpty(_ text: (title: String, detail: String, symbol: String)?) {
    emptyState.isHidden = text == nil
    scrollView.isHidden = text != nil
    if let text { emptyState.show(title: text.title, detail: text.detail, symbol: text.symbol) }
  }

  override func layout() {
    super.layout()
    let flavor = archiveFlavor
    footer.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    let height = max(0, bounds.height - Self.footerHeight)
    scrollView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
    emptyState.frame = scrollView.frame
    // 18: a label draws its text 2 further in, so the words start below the rows' tiles.
    footer.frame = NSRect(x: 18, y: height + (Self.footerHeight - 16) / 2, width: max(0, bounds.width - 34), height: 16)
    let width = max(0, scrollView.contentSize.width - ArchiveMetrics.listLeading - ArchiveMetrics.listTrailing)
    var y = ArchiveMetrics.stripAbove
    for row in rows {
      row.frame = NSRect(x: ArchiveMetrics.listLeading, y: y, width: width, height: BoostRowView.height)
      y += BoostRowView.height + 2
    }
    list.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width,
                        height: max(scrollView.contentSize.height, y + 6))
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}
