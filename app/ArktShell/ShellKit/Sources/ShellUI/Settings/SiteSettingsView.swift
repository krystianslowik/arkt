import AppKit
import EngineAPI

/// The list of sites with permissions of their own (#133, #629; `design/site-settings`): a title with the permission
/// filter and the search, and one row per site that opens in place. One block, so any pane can hold it: the pane says
/// what follows a change (`onChange`) and asks Reset Site's question (`onResetSite`).
///
/// A change that keeps the rows updates them in place, so the control just used stays under the pointer and keeps the
/// focus; anything else rebuilds the list and leaves the title row, so the search keeps its text and its cursor.
@MainActor
final class SiteSettingsView: SettingsBlockView {
  static let emptyText = "No site has its own settings yet."
  static let noMatchText = "No results"

  /// What a change means for the window around the view.
  enum Change { case rowsOpenedOrClosed, rowsFiltered }

  let model: SiteSettingsModel
  private let header = SiteSettingsHeaderView()
  private var group = SettingsGroupView([])
  /// The rows of closed sites, kept while their site stays the same.
  private var closedRows: [String: (site: SiteSettingsModel.Site, row: SettingsRowView)] = [:]
  private(set) var openDetails: SiteDetailsView?
  private var drawn: Drawn?

  /// The list was rebuilt: its height and its controls changed.
  var onChange: (@MainActor (Change) -> Void)?
  /// Reset Site... of the open site; `reset` is the answer yes.
  var onResetSite: (@MainActor (SiteSettingsModel.Site) -> Void)?
  /// Escape in the search field.
  var onEscape: (@MainActor () -> Void)?
  var announce: (@MainActor (String) -> Void)?
  /// Runs a change outside the menu or the button that asked for it: the Chromium engine puts off a change made inside
  /// a nested run loop, so its list would still say the old setting when it is read back. A test seam.
  var onNextTurn: @MainActor (@escaping @MainActor () -> Void) -> Void = { work in
    RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { work() } }
  }

  private struct Drawn: Equatable {
    var sites: [SiteSettingsModel.Site]
    var open: String?
    var isEmpty: Bool

    /// The same rows with the same controls: only what they show differs.
    func hasTheRows(of other: Drawn) -> Bool {
      isEmpty == other.isEmpty && open == other.open && sites.map(\.name) == other.sites.map(\.name)
        && sites.map(\.origin) == other.sites.map(\.origin) && !sites.isEmpty
        && openSite?.hasOtherPermissions == other.openSite?.hasOtherPermissions
        && (openSite?.autoPictureInPicture == nil) == (other.openSite?.autoPictureInPicture == nil)
        && openSite?.permissions.map(\.isBlockedAfterUnansweredQuestions)
          == other.openSite?.permissions.map(\.isBlockedAfterUnansweredQuestions)
        && openSite?.permissions.map(\.isManaged) == other.openSite?.permissions.map(\.isManaged)
        && openSite?.permissions.map(\.kind) == other.openSite?.permissions.map(\.kind)
        && openSite?.permissions.map(\.options) == other.openSite?.permissions.map(\.options)
    }

    var openSite: SiteSettingsModel.Site? { sites.first { $0.origin == open } }
  }

  static func identifier(_ name: String) -> String { AXID.Settings.control("sites", name) }

  init(engine: any EngineSiteSettings) {
    model = SiteSettingsModel(engine: engine)
    super.init(frame: .zero)
    addSubview(header)
    addSubview(group)
    header.search.delegate = self
    header.filter.onChange = { [weak self] title in self?.chooseFilter(title) }
    update(.rowsOpenedOrClosed)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  var search: NSSearchField { header.search }
  var filter: SettingsPopUpButton { header.filter }

  // MARK: Following the engine

  /// Reads the engine's list again (Settings came forward).
  func refresh() {
    model.refresh()
    update(.rowsOpenedOrClosed)
  }

  /// Shows only the sites that match `text`, as if it was typed.
  func setSearch(_ text: String) {
    if header.search.stringValue != text { header.search.stringValue = text }
    model.query = text
    update(.rowsFiltered)
  }

  private func chooseFilter(_ title: String) {
    model.setFilter(model.filters.first { $0.title == title }?.kind)
    update(.rowsFiltered)
  }

  private func update(_ change: Change) {
    let now = Drawn(sites: model.shownSites, open: model.openOrigin, isEmpty: model.isEmpty)
    header.show(filters: model.filters, selected: model.filter, isEmpty: model.isEmpty)
    guard now != drawn else { return }
    let before = drawn
    drawn = now
    if let before, before.hasTheRows(of: now) {
      for site in now.sites where site.origin != now.open { closedRow(site).setCaption(site.summary) }
      if let site = now.openSite { openDetails?.show(site) }
      return
    }
    let focus = focusInList()
    let old = group
    group = SettingsGroupView(blocks(now))
    addSubview(group, positioned: .above, relativeTo: header)
    old.removeFromSuperview()
    let kept = Set(now.sites.map(\.origin))
    closedRows = closedRows.filter { kept.contains($0.key) && $0.key != now.open }
    needsLayout = true
    onChange?(change)
    if let focus { restoreFocus(focus) }
  }

  // MARK: Rows

  private func blocks(_ now: Drawn) -> [SettingsBlockView] {
    openDetails = nil
    guard !now.sites.isEmpty else {
      return [SiteSettingsNoteView(now.isEmpty ? Self.emptyText : Self.noMatchText)]
    }
    return now.sites.map { site in
      guard site.origin == now.open else { return closedRow(site) }
      let details = SiteDetailsView(site: site)
      details.onChoose = { [weak self] kind, setting in self?.choose(kind, setting, of: site.origin) }
      details.onSwitch = { [weak self] isOn in self?.setAutoPictureInPicture(isOn, of: site.origin) }
      details.onReset = { [weak self] in self?.onResetSite?(site) }
      openDetails = details
      return SettingsOpenBlockView(row: makeRow(site, open: true), details: details)
    }
  }

  private func closedRow(_ site: SiteSettingsModel.Site) -> SettingsRowView {
    if let known = closedRows[site.origin], known.site.name == site.name {
      known.row.setCaption(site.summary)
      return known.row
    }
    let row = makeRow(site, open: false)
    closedRows[site.origin] = (site, row)
    return row
  }

  private func makeRow(_ site: SiteSettingsModel.Site, open: Bool) -> SettingsRowView {
    let row = SettingsRowView(label: site.name, caption: open ? nil : site.summary,
                              leading: ExtensionLetterTile(letter: site.letter),
                              trailing: [SiteDisclosureView(open: open)], singleLine: !open, isSiteName: true,
                              open: open)
    row.toolTip = open ? nil : site.name
    let button = SettingsRowButton(label: site.name)
    button.setAccessibilityHelpWithCell(open ? "Hides its permissions" : "Shows its permissions")
    button.setAccessibilityExpanded(open)
    button.setAccessibilityIdentifierWithCell(Self.identifier("row.\(site.origin)"))
    button.identifier = NSUserInterfaceItemIdentifier(site.origin)
    button.target = self
    button.action = #selector(rowPressed(_:))
    row.setRowButton(button)
    return row
  }

  // MARK: Actions

  @objc private func rowPressed(_ sender: NSButton) {
    guard let origin = sender.identifier?.rawValue else { return }
    model.toggle(origin)
    update(.rowsOpenedOrClosed)
  }

  private func choose(_ kind: SitePermissionKind, _ setting: PermissionSetting, of origin: String) {
    change { $0.set(kind, to: setting, of: origin) }
  }

  private func setAutoPictureInPicture(_ isOn: Bool, of origin: String) {
    change { $0.setAutoPictureInPicture(isOn, of: origin) }
  }

  /// The control shows the choice already; the list is read once the engine has it.
  private func change(_ work: @escaping @MainActor (SiteSettingsModel) -> Void) {
    onNextTurn { [weak self] in
      guard let self else { return }
      work(self.model)
      self.update(.rowsOpenedOrClosed)
      if let site = self.drawn?.openSite { self.openDetails?.show(site) }      // the engine may have refused the choice
    }
  }

  /// Reset Site's question was answered with yes.
  func reset(_ site: SiteSettingsModel.Site) {
    onNextTurn { [weak self] in
      guard let self else { return }
      let isGone = self.model.reset(site.origin)
      self.update(.rowsOpenedOrClosed)
      self.announce?(isGone ? "Settings reset for \(site.name)" : "\(site.name): \(SiteDetailsView.keptText)")
    }
  }

  // MARK: Focus

  /// Where the keyboard focus is in the list: its control and the row it belongs to.
  private struct Focus {
    var identifier: String
    var row: Int
  }

  private func focusInList() -> Focus? {
    guard let view = window?.firstResponder as? NSView, view.isDescendant(of: group),
          let row = group.blocks.firstIndex(where: { view.isDescendant(of: $0) }) else { return nil }
    return Focus(identifier: view.accessibilityIdentifier(), row: row)
  }

  /// The same control again; when it went away with its site, the row that took its place, else the last one.
  private func restoreFocus(_ focus: Focus) {
    guard let window else { return }
    if let same = Self.view(focus.identifier, in: group) {
      window.makeFirstResponder(same)
      return
    }
    guard !group.blocks.isEmpty, let sites = drawn?.sites, !sites.isEmpty else {
      window.makeFirstResponder(nil)
      return
    }
    let site = sites[min(focus.row, sites.count - 1)]
    window.makeFirstResponder(Self.view(Self.identifier("row.\(site.origin)"), in: group))
  }

  private static func view(_ identifier: String, in root: NSView) -> NSView? {
    if root.accessibilityIdentifier() == identifier { return root }
    for child in root.subviews {
      if let hit = view(identifier, in: child) { return hit }
    }
    return nil
  }

  // MARK: Layout

  override func fittingHeight(width: CGFloat) -> CGFloat {
    header.fittingHeight(width: width) + group.fittingHeight(width: width)
  }

  override func layout() {
    super.layout()
    let width = bounds.width
    let top = header.fittingHeight(width: width)
    header.frame = NSRect(x: 0, y: 0, width: width, height: top)
    group.frame = NSRect(x: 0, y: top, width: width, height: group.fittingHeight(width: width))
  }
}

extension SiteSettingsView: NSSearchFieldDelegate {
  func controlTextDidChange(_ note: Notification) { setSearch(header.search.stringValue) }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
    onEscape?()
    return true
  }
}

/// The list's title, and at its end the permission filter and the search; without a site only the title.
@MainActor
final class SiteSettingsHeaderView: SettingsBlockView {
  static let allPermissions = "All permissions"
  static let searchWidth: CGFloat = 190

  private let title = settingsLabel("Sites with their own settings", size: 12, weight: .semibold, wraps: false)
  let filter = SettingsPopUpButton(items: [SiteSettingsHeaderView.allPermissions],
                                   selected: SiteSettingsHeaderView.allPermissions, size: ControlStyle.small)
  let search = ArchiveSearchField(frame: .zero)
  private var undoReporter: FieldUndoReporter?

  init() {
    super.init(frame: .zero)
    search.placeholder = "Search sites"
    search.setAccessibilityLabelWithCell("Search sites")
    search.setAccessibilityIdentifierWithCell(SiteSettingsView.identifier("search"))
    undoReporter = FieldUndoReporter(search)
    filter.setAccessibilityLabelWithCell("Show sites with a setting for")
    filter.setAccessibilityIdentifierWithCell(SiteSettingsView.identifier("filter"))
    [title, filter, search].forEach(addSubview)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func show(filters: [SiteSettingsModel.Filter], selected: SitePermissionKind?, isEmpty: Bool) {
    filter.setItems([Self.allPermissions] + filters.map(\.title),
                    selected: filters.first { $0.kind == selected }?.title ?? Self.allPermissions)
    filter.isHidden = isEmpty
    search.isHidden = isEmpty
    needsLayout = true
  }

  override func fittingHeight(width: CGFloat) -> CGFloat {
    let line = search.isHidden ? ceil(title.intrinsicContentSize.height) : ControlStyle.small.height
    return line + SettingsMetrics.sectionTitleBelow
  }

  override func layout() {
    super.layout()
    let line = bounds.height - SettingsMetrics.sectionTitleBelow
    let controls = ControlStyle.small.height
    search.frame = NSRect(x: bounds.width - Self.searchWidth, y: 0, width: Self.searchWidth, height: controls)
    let size = filter.intrinsicContentSize
    filter.frame = NSRect(x: search.frame.minX - ControlStyle.gap - size.width, y: 0, width: size.width,
                          height: controls)
    let height = ceil(title.intrinsicContentSize.height)
    let end = search.isHidden ? bounds.width : filter.frame.minX - ControlStyle.gap
    let x = SettingsMetrics.sectionTitleLeading
    title.frame = NSRect(x: x, y: ((line - height) / 2).rounded(), width: max(0, end - x), height: height)
  }

  private func restyle() { title.textColor = ShellTokens.secondaryText.resolve(archiveFlavor).nsColor() }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }
}
