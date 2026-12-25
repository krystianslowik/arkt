import AppKit

/// What a column asks of the board.
@MainActor
protocol SpacesColumnOwner: AnyObject {
  var model: SpacesBoardModel { get }
  /// The drag on the board now.
  var drag: SpacesDrag? { get }
  /// `showsRows`: for a folder, whether its rows show.
  func icon(of node: NodeID, showsRows: Bool, flavor: ThemeFlavor, scale: CGFloat) -> NSImage?
  func selectionChanged(in column: SpacesColumnView)
  func focusChanged(to column: SpacesColumnView)
  func open(_ node: NodeID)
  func setFolder(_ node: NodeID, open: Bool)
  func moveFocus(from column: SpacesColumnView, by step: Int)
  func menu(for nodes: [NodeID], in space: SpaceID) -> NSMenu?
  func moveTargets(from space: SpaceID) -> [SpacesTarget]
  func move(_ nodes: [NodeID], toSpace space: SpaceID)
  func beginDrag(of nodes: [NodeID])
  func endDrag()
  func dragMoved(to drop: SpacesBoardModel.Drop?, in column: SpacesColumnView)
  func dragLeft(_ column: SpacesColumnView)
  func performDrop(_ drop: SpacesBoardModel.Drop) -> Bool
  func scrollBoard(forDragAt windowPoint: NSPoint)
}

/// A Space rows can move to. `title` tells it from others with the same name: a later one has its position, as in
/// "Work, 2 of 5".
struct SpacesTarget: Equatable, Sendable {
  let id: SpaceID
  let title: String
}

/// One Space on the board: its swatch, name and number of tabs, then its rows in a table that scrolls up and down. The
/// whole column takes drops. Frames are set in `layout()`.
@MainActor
final class SpacesColumnView: NSView, NSTableViewDataSource, NSTableViewDelegate {
  let space: SpaceID
  weak var owner: (any SpacesColumnOwner)?
  private(set) var column: SpacesColumn
  let table = SpacesColumnTable(frame: .zero)
  let scrollView = SpacesColumnScrollView(frame: .zero)
  let well = SpacesWellView(frame: .zero)
  let titleField = NSTextField(labelWithString: "")
  let countField = NSTextField(labelWithString: "")
  private let plate = CALayer()
  private let swatch = CAGradientLayer()
  /// Where dragged rows land. Two show when pinned and other rows both keep their sections.
  let dropLines = [CALayer(), CALayer()]
  /// The drop shown now.
  private(set) var drop: SpacesBoardModel.Drop?
  var swatchFrame: CGRect { swatch.frame }
  private var theme: SpaceThemeInfo?
  private var isApplying = false

  init(column: SpacesColumn, owner: any SpacesColumnOwner, board: NSScrollView) {
    space = column.id
    self.column = column
    self.owner = owner
    super.init(frame: .zero)
    wantsLayer = true
    ControlStyle.round(plate, corner: SpacesMetrics.columnCorner)
    layer?.addSublayer(plate)
    swatch.startPoint = CGPoint(x: 0, y: 0)
    swatch.endPoint = CGPoint(x: 1, y: 1)
    ControlStyle.round(swatch, corner: SpacesMetrics.swatchCorner)
    layer?.addSublayer(swatch)
    titleField.font = ShellType.bodyEmphasis.font
    titleField.lineBreakMode = .byTruncatingTail
    countField.font = .monospacedDigitSystemFont(ofSize: ShellType.caption.size, weight: .regular)
    countField.alignment = .right
    for field in [titleField, countField] { field.hideFromAccessibility() }
    table.column = self
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(clicked(_:))
    table.doubleAction = #selector(doubleClicked(_:))
    scrollView.board = board
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.scrollerStyle = .overlay
    scrollView.autohidesScrollers = true
    scrollView.horizontalScrollElasticity = .none
    scrollView.documentView = table
    scrollView.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(rowsScrolled(_:)),
                                           name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    table.wantsLayer = true
    for line in dropLines {
      line.isHidden = true
      line.zPosition = 1
      table.layer?.addSublayer(line)
    }
    for view in [titleField, countField, scrollView, well] as [NSView] { addSubview(view) }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier(AXID.LibrarySpaces.column)
    wireAccessibility()
    registerForDraggedTypes([.spacesBoardNode])
    table.reloadData()
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  // MARK: Content

  var selectedNodes: [NodeID] { table.selectedRowIndexes.compactMap { node(atRow: $0) } }

  func node(atRow row: Int) -> NodeID? { column.lines.indices.contains(row) ? column.lines[row].node : nil }
  func row(of node: NodeID) -> Int? { column.lines.firstIndex { $0.node == node } }

  @objc private func rowsScrolled(_ note: Notification) { table.hoverUnderPointer() }

  /// Selects `nodes`, or the nearest folder around them that has a row, and scrolls there. The board's selection
  /// moves here.
  func select(_ nodes: [NodeID]) {
    var rows = IndexSet(nodes.compactMap(row(of:)))
    var around = nodes.first
    while rows.isEmpty, let node = around {
      around = owner?.model.source.parent(of: node)?.containerNode
      if let row = around.flatMap(row(of:)) { rows = [row] }
    }
    table.selectRowIndexes(rows, byExtendingSelection: false)
    if let first = rows.first { table.scrollRowToVisible(first) }
  }

  func clearSelection() {
    table.forgetKeyboard()
    table.deselectAll(nil)
  }

  /// The middle of the selected row in the window's coordinates, for the way to a neighbor column.
  var keyboardHeight: CGFloat {
    let row = max(0, table.selectedRow)
    return table.convert(NSPoint(x: 0, y: table.rect(ofRow: row).midY), to: nil).y
  }

  /// Shows `next`, keeping the selection on the rows that are still there. `animated`: lines that came or went do so on
  /// the board's motion; with Reduce Motion new rows fade in where they are.
  func apply(_ next: SpacesColumn, theme: SpaceThemeInfo, animated: Bool, reduceMotion: Bool) {
    let old = column
    let selected = selectedNodes, keyboardNode = node(atRow: table.keyboardRow)
    column = next
    if theme != self.theme {
      self.theme = theme
      restyle()
    }
    if next.lines != old.lines {
      isApplying = true
      let change = next.lines.difference(from: old.lines)
      if animated, change.count <= SpacesMotion.mostAnimatedLines {
        if reduceMotion {
          table.reloadData()
          fadeIn(change.insertions)
        } else {
          animate(change)
        }
      } else {
        table.reloadData()
      }
      table.axProxyRows.invalidate()
      let rows = IndexSet(selected.compactMap(row(of:)))
      if table.selectedRowIndexes != rows { table.selectRowIndexes(rows, byExtendingSelection: false) }
      if let keyboardNode, let row = self.row(of: keyboardNode), rows.contains(row) {
        table.keepKeyboard(at: row)
      } else {
        table.forgetKeyboard()
      }
      isApplying = false
      table.hoverUnderPointer()
    }
    refreshRows()
    showHeader()
    needsLayout = true
  }

  private func animate(_ change: CollectionDifference<SpacesLine>) {
    NSAnimationContext.runAnimationGroup { context in
      context.duration = SpacesMotion.settle
      context.timingFunction = SpacesMotion.firm.timingFunction
      table.beginUpdates()
      for step in change {
        switch step {
        case .remove(let offset, _, _): table.removeRows(at: [offset], withAnimation: .effectFade)
        case .insert(let offset, _, _): table.insertRows(at: [offset], withAnimation: [.effectFade, .slideDown])
        }
      }
      table.endUpdates()
    }
  }

  private func fadeIn(_ insertions: [CollectionDifference<SpacesLine>.Change]) {
    table.layoutSubtreeIfNeeded()
    for case .insert(let row, _, _) in insertions {
      guard let layer = table.rowView(atRow: row, makeIfNecessary: false)?.layer else { continue }
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 0
      fade.toValue = 1
      fade.duration = SpacesMotion.reducedSettle
      layer.add(fade, forKey: "settle")
    }
  }

  /// Titles, icons and states of the rows there are views for.
  func refreshRows() {
    table.enumerateAvailableRowViews { view, row in
      guard let rowView = view as? SpacesRowView else { return }
      self.configure(rowView, row: row)
      switch rowView.view(atColumn: 0) {
      case let cell as SpacesRowCell: self.configure(cell, row: row)
      case let cell as SpacesHeadingCell:
        if case .heading(let group)? = self.column.lines[safe: row] { cell.show(group, flavor: self.archiveFlavor) }
      default: break
      }
    }
  }

  private func showHeader() {
    titleField.stringValue = column.title
    titleField.toolTip = column.title
    countField.stringValue = column.tabCount.formatted()
    setAccessibilityLabel(column.accessibilityLabel)
    let isEmpty = column.lines.isEmpty
    well.restingText = owner?.model.isSearching == true ? "No matches" : "No tabs"
    well.isHidden = !isEmpty
    if isEmpty { giveUpFocus() }
    scrollView.isHidden = isEmpty
  }

  /// Before the rows go out of sight: macOS 26 would give the focus of a hidden table to a text field. The section
  /// gives it to the next column with rows.
  func giveUpFocus() {
    if let window, window.firstResponder === table { window.makeFirstResponder(nil) }
  }

  private func restyle() {
    let flavor = archiveFlavor
    titleField.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    countField.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    ArchiveMotion.set {
      plate.backgroundColor = plateFill.resolve(flavor).cgColor
      IncreasedContrast.setEdge(on: plate, increased: ControlStyle.increaseContrast(), flavor: flavor)
      for line in dropLines { line.backgroundColor = SpacesTokens.dropLine.resolve(flavor).cgColor }
      swatch.borderWidth = 0.5
      swatch.borderColor = ShellTokens.overlayEdge.resolve(flavor).cgColor
      if let theme {
        let stops = ThemeGradient.composite(base: theme.baseColors.isEmpty ? [.white(1)] : theme.baseColors,
                                            overlay: theme.overlayColors)
        swatch.colors = (stops.count == 1 ? stops + stops : stops).map { $0.color.cgColor }
        swatch.locations = stops.count == 1 ? [0, 1] : stops.map { NSNumber(value: $0.location) }
      }
    }
    refreshRows()
    showHeader()
  }

  private var plateFill: TokenPair { drop == nil ? SpacesTokens.column : SpacesTokens.columnTarget }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    refreshRows()
  }

  override func layout() {
    super.layout()
    let inner = bounds.insetBy(dx: SpacesMetrics.columnPadding, dy: 0)
    ArchiveMotion.set {
      plate.frame = bounds
      let y = SpacesMetrics.headerTop + ((SpacesMetrics.headerHeight - 6 - SpacesMetrics.swatch) / 2).rounded()
      swatch.frame = CGRect(x: inner.minX + SpacesMetrics.headerPadding, y: y, width: SpacesMetrics.swatch,
                            height: SpacesMetrics.swatch)
    }
    let middle = swatch.frame.midY
    let countSize = countField.intrinsicContentSize
    let countX = inner.maxX - SpacesMetrics.headerPadding - ceil(countSize.width)
    countField.frame = NSRect(x: countX, y: (middle - countSize.height / 2).rounded(), width: ceil(countSize.width) + 2,
                              height: ceil(countSize.height))
    let titleHeight = ceil(titleField.intrinsicContentSize.height)
    let titleX = swatch.frame.maxX + SpacesMetrics.headerGap - 2
    titleField.frame = NSRect(x: titleX, y: (middle - titleHeight / 2).rounded(),
                              width: max(0, countX - SpacesMetrics.headerGap - titleX), height: titleHeight)
    let top = SpacesMetrics.headerTop + SpacesMetrics.headerHeight
    scrollView.frame = NSRect(x: inner.minX, y: top, width: inner.width,
                              height: max(0, bounds.height - top - SpacesMetrics.columnPadding))
    well.frame = NSRect(x: inner.minX, y: top + SpacesMetrics.wellTop - 6, width: inner.width,
                        height: SpacesMetrics.wellHeight)
    table.sizeLastColumnToFit()
    placeDropLines()
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int { column.lines.count }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    if case .heading? = column.lines[safe: row] { SpacesMetrics.headingHeight } else { SpacesMetrics.rowPitch }
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { node(atRow: row) != nil }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let view = tableView.makeView(withIdentifier: SpacesRowView.identifier, owner: self) as? SpacesRowView
      ?? SpacesRowView(frame: .zero)
    configure(view, row: row)
    return view
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    switch column.lines[safe: row] {
    case .heading(let group)?:
      let cell = tableView.makeView(withIdentifier: SpacesHeadingCell.identifier, owner: self) as? SpacesHeadingCell
        ?? SpacesHeadingCell()
      cell.show(group, flavor: archiveFlavor)
      return cell
    case .row?:
      let cell = tableView.makeView(withIdentifier: SpacesRowCell.identifier, owner: self) as? SpacesRowCell
        ?? SpacesRowCell()
      configure(cell, row: row)
      return cell
    case nil: return nil
    }
  }

  private func configure(_ view: SpacesRowView, row: Int) {
    let node = self.node(atRow: row)
    view.isInteractive = node != nil
    view.isHovered = row == table.hoveredRow
    view.isDragged = node.map { owner?.drag?.ids.contains($0) == true } ?? false
    view.isDropTarget = drop?.mark == .folder(line: row)
    view.hasKeyboardRing = table.hasKeyboardRing(row)
  }

  private func configure(_ cell: SpacesRowCell, row: Int) {
    guard let owner, case .row(let node, let level)? = column.lines[safe: row] else { return }
    let flavor = archiveFlavor
    cell.show(title: owner.model.title(of: node), icon: icon(of: node, owner), level: level,
              query: owner.model.query, flavor: flavor)
  }

  private func icon(of node: NodeID, _ owner: any SpacesColumnOwner) -> NSImage? {
    owner.icon(of: node, showsRows: column.shownFolders.contains(node), flavor: archiveFlavor, scale: shellBackingScale)
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    if !isApplying { owner?.selectionChanged(in: self) }
  }

  func tableTookFocus() { owner?.focusChanged(to: self) }

  // MARK: Clicks and keys

  /// A plain click on a folder opens or closes it, as in the sidebar; not one the search holds open.
  @objc private func clicked(_ sender: Any?) {
    let flags = NSApp.currentEvent?.modifierFlags ?? []
    guard flags.isDisjoint(with: [.command, .shift]), (NSApp.currentEvent?.clickCount ?? 1) == 1 else { return }
    click(row: table.clickedRow)
  }

  func click(row: Int) {
    guard let node = self.node(atRow: row), isFolder(node), !column.heldFolders.contains(node) else { return }
    owner?.setFolder(node, open: owner?.model.isOpen(node) == false)
  }

  @objc private func doubleClicked(_ sender: Any?) {
    guard let node = self.node(atRow: table.clickedRow), !isFolder(node) else { return }
    owner?.open(node)
  }

  /// Return: shows the tab, or opens or closes the folder.
  func open(row: Int) {
    guard let node = self.node(atRow: row) else { return }
    if isFolder(node) { click(row: row) } else { owner?.open(node) }
  }

  func moveRight() {
    if let node = self.node(atRow: table.selectedRow), isFolder(node), !column.shownFolders.contains(node) {
      owner?.setFolder(node, open: true)
    } else {
      owner?.moveFocus(from: self, by: 1)
    }
  }

  /// Closes an open folder; from a row inside one goes to the folder; else to the column on the left.
  func moveLeft() {
    if let node = self.node(atRow: table.selectedRow) {
      if column.shownFolders.contains(node), !column.heldFolders.contains(node) {
        owner?.setFolder(node, open: false)
        return
      }
      if let folder = owner?.model.source.parent(of: node)?.containerNode, let row = self.row(of: folder) {
        table.moveKeyboard(to: row)
        return
      }
    }
    owner?.moveFocus(from: self, by: -1)
  }

  private func isFolder(_ node: NodeID) -> Bool {
    if case .folder? = owner?.model.source.node(node) { true } else { false }
  }

  /// The keyboard comes in from another column at `y` (the window's coordinates): the row nearest to it.
  func takeKeyboard(near y: CGFloat) {
    let point = table.convert(NSPoint(x: 0, y: y), from: nil)
    let rows = column.lines.indices.filter { column.lines[$0].node != nil }
    func distance(_ row: Int) -> CGFloat { abs(table.rect(ofRow: row).midY - point.y) }
    guard let row = rows.min(by: { distance($0) < distance($1) }) else { return }
    window?.makeFirstResponder(table)
    table.moveKeyboard(to: row)
  }

  // MARK: Menu

  /// The rows a menu on `row` acts on: the selection when the row is in it, else that row.
  func menuNodes(forRow row: Int) -> [NodeID] {
    guard let node = self.node(atRow: row) else { return [] }
    let selected = selectedNodes
    return selected.contains(node) ? selected : [node]
  }

  func menu(forRow row: Int) -> NSMenu? {
    let nodes = menuNodes(forRow: row)
    return nodes.isEmpty ? nil : owner?.menu(for: nodes, in: space)
  }

  /// VoiceOver's show-menu; tests replace it. The menu opens in this view, which clients reach.
  lazy var presentMenu: @MainActor (NSMenu, NSPoint) -> Void = { [weak self] menu, point in
    guard let self else { return }
    menu.popUp(positioning: nil, at: point, in: self)
  }

  // MARK: Accessibility

  static let movePrefix = "Move to "

  private func wireAccessibility() {
    let proxies = table.axProxyRows
    proxies.setParent(self)
    proxies.content = { [weak self] row in
      guard let self, let owner = self.owner else { return nil }
      switch self.column.lines[safe: row] {
      case .heading(let group)?:
        return AXProxyRowContent(identifier: AXID.LibrarySpaces.heading, label: group.title, role: .heading)
      case .row(let node, let level)?:
        return AXProxyRowContent(identifier: AXID.LibrarySpaces.row, label: owner.model.accessibilityLabel(of: node),
                                 disclosureLevel: level,
                                 isExpanded: self.isFolder(node) ? self.column.shownFolders.contains(node) : nil)
      case nil: return nil
      }
    }
    proxies.customActionNames = { [weak self] row in
      guard let self, self.node(atRow: row) != nil else { return [] }
      return self.owner?.moveTargets(from: self.space).map { Self.movePrefix + $0.title } ?? []
    }
    proxies.performCustomAction = { [weak self] row, name in
      guard let self, let owner = self.owner,
            let target = owner.moveTargets(from: self.space).first(where: { Self.movePrefix + $0.title == name })
      else { return false }
      let nodes = self.menuNodes(forRow: row)
      guard !nodes.isEmpty else { return false }
      owner.move(nodes, toSpace: target.id)
      return true
    }
    proxies.performPress = { [weak self] row in
      guard let self, self.node(atRow: row) != nil else { return false }
      self.open(row: row)
      return true
    }
    proxies.performShowMenu = { [weak self] row in
      guard let self, let menu = self.menu(forRow: row) else { return false }
      let rect = self.table.rect(ofRow: row)
      self.presentMenu(menu, self.convert(NSPoint(x: rect.minX, y: rect.maxY), from: self.table))
      return true
    }
  }

  /// The proxy table stands for the scroll view; an empty Space says so in its label.
  override func accessibilityChildren() -> [Any]? { column.lines.isEmpty ? [] : [table.axProxyRows.element] }

  // MARK: Drag source

  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
    guard let node = self.node(atRow: row) else { return nil }
    let item = NSPasteboardItem()
    item.setString(node.uuidString, forType: .spacesBoardNode)
    return item
  }

  func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                 forRowIndexes rowIndexes: IndexSet) {
    session.draggingFormation = .pile
    session.animatesToStartingPositionsOnCancelOrFail = !ArchiveMotion.reduceMotion()
    let images = rowIndexes.prefix(SpacesMetrics.mostLiftedRows).compactMap { row in
      dragImage(ofRow: row).map { (row, $0) }
    }
    var next = images.makeIterator()
    session.enumerateDraggingItems(options: [], for: table, classes: [NSPasteboardItem.self]) { item, _, _ in
      guard let (row, image) = next.next() else {
        item.imageComponentsProvider = nil
        return
      }
      let frame = self.table.rect(ofRow: row)
      item.setDraggingFrame(NSRect(x: frame.midX - image.size.width / 2,
                                   y: frame.minY + SpacesMetrics.rowHeight / 2 - image.size.height / 2,
                                   width: image.size.width, height: image.size.height), contents: image)
    }
    owner?.beginDrag(of: rowIndexes.compactMap(node(atRow:)))
  }

  func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                 operation: NSDragOperation) {
    owner?.endDrag()
  }

  /// The lifted row: on a plate with the overlay's shadow, a little larger than the row (Reduce Motion: as large).
  func dragImage(ofRow row: Int) -> NSImage? {
    guard let owner, case .row(let node, _)? = column.lines[safe: row] else { return nil }
    let flavor = archiveFlavor, scale = ArchiveMotion.reduceMotion() ? 1 : SpacesMetrics.liftScale
    let shadow = ShellTokens.overlayShadow, reach = shadow.radius + abs(shadow.flippedOffset.height)
    let size = NSSize(width: table.bounds.width * scale, height: SpacesMetrics.rowHeight * scale)
    let title = owner.model.title(of: node), icon = self.icon(of: node, owner)
    return NSImage(size: NSSize(width: size.width + 2 * reach, height: size.height + 2 * reach), flipped: true) { _ in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.translateBy(x: reach, y: reach)
      context.saveGState()
      let path = ControlStyle.path(in: CGRect(origin: .zero, size: size), corner: ControlStyle.rowCorner * scale)
      // A shadow is set in the image's own space, where up is positive.
      context.setShadow(offset: CGSize(width: 0, height: -abs(shadow.flippedOffset.height)), blur: shadow.radius,
                        color: shadow.color.resolve(flavor).cgColor)
      context.addPath(path)
      context.setFillColor(AlertTokens.dialogSurface.resolve(flavor).cgColor)
      context.fillPath()
      context.restoreGState()
      context.scaleBy(x: scale, y: scale)
      let side = SpacesMetrics.icon, height = SpacesMetrics.rowHeight
      icon?.draw(in: NSRect(x: SpacesMetrics.rowPadding, y: (height - side) / 2, width: side, height: side),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingTail
      let font = ShellType.body.font, x = SpacesMetrics.rowPadding + side + SpacesMetrics.iconToTitle
      let line = ceil(font.ascender - font.descender)
      (title as NSString).draw(
        with: NSRect(x: x, y: ((height - line) / 2).rounded(), width: size.width / scale - x - SpacesMetrics.rowPadding,
                     height: line),
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: [.font: font, .foregroundColor: ShellTokens.primaryText.resolve(flavor).nsColor(),
                     .paragraphStyle: style])
      return true
    }
  }

  // MARK: Drag destination

  /// The drop at `point` of this view.
  func drop(at point: NSPoint) -> SpacesBoardModel.Drop? {
    guard let owner, let drag = owner.drag, !drag.nodes.isEmpty else { return nil }
    let inTable = table.convert(point, from: self)
    // The strips beside the rows count as the rows next to them.
    let isOverRows = !scrollView.isHidden && (scrollView.frame.minY..<scrollView.frame.maxY).contains(point.y)
    let row = isOverRows ? table.row(at: NSPoint(x: table.bounds.midX, y: inTable.y)) : -1
    let rect = row >= 0 ? table.rect(ofRow: row) : .zero
    let fraction = rect.height > 0 ? (inTable.y - rect.minY) / rect.height : 0
    return owner.model.drop(of: drag, in: column, over: row >= 0 ? row : nil,
                            below: point.y > scrollView.frame.minY, fraction: fraction)
  }

  /// Shows where a drop lands; nil: no drag is over the column.
  func show(_ next: SpacesBoardModel.Drop?) {
    guard next != drop else { return }
    let wasTarget = drop != nil
    drop = next
    if wasTarget != (next != nil) {
      ArchiveMotion.animate(plate, "backgroundColor", to: plateFill.resolve(archiveFlavor).cgColor,
                            duration: SpacesMotion.highlight)
      well.setTarget(next != nil, pins: owner?.drag?.isAllPinned == true)
    }
    placeDropLines()
    table.enumerateAvailableRowViews { view, row in
      (view as? SpacesRowView)?.isDropTarget = next?.mark == .folder(line: row)
    }
  }

  private func placeDropLines() {
    let places: [(before: Int, level: Int)] = switch drop?.mark {
    case .line(let before, let level)?: [(before, level)]
    case .column(let lines)?: lines.map { ($0, 0) }
    case .folder?, nil: []
    }
    let rows = table.numberOfRows, thickness = SpacesMetrics.dropLine
    ArchiveMotion.set {
      for (index, line) in dropLines.enumerated() {
        line.isHidden = index >= places.count
        guard let place = places[safe: index] else { continue }
        let y = place.before < rows ? table.rect(ofRow: place.before).minY
          : (rows > 0 ? table.rect(ofRow: rows - 1).maxY : 0)
        let x = SpacesMetrics.rowPadding + CGFloat(place.level) * SpacesMetrics.levelIndent
        line.frame = CGRect(x: x, y: max(0, y - thickness / 2 - 0.5), width: max(0, table.bounds.width - x - 4),
                            height: thickness)
      }
    }
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard isBoardDrag(sender) else { return [] }
    return drag(to: convert(sender.draggingLocation, from: nil))
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) { owner?.dragLeft(self) }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard isBoardDrag(sender) else { return false }
    sender.animatesToDestination = false
    return dropDragged(at: convert(sender.draggingLocation, from: nil))
  }

  func drag(to point: NSPoint) -> NSDragOperation {
    autoscroll(at: point)
    owner?.scrollBoard(forDragAt: convert(point, to: nil))
    let drop = self.drop(at: point)
    owner?.dragMoved(to: drop, in: self)
    return drop == nil ? [] : .move
  }

  func dropDragged(at point: NSPoint) -> Bool {
    guard let drop = self.drop(at: point) else { return false }
    return owner?.performDrop(drop) ?? false
  }

  /// Scrolls the rows while the pointer rests near their top or bottom, a few points at each update.
  private func autoscroll(at point: NSPoint) {
    let frame = scrollView.frame, clip = scrollView.contentView
    guard !scrollView.isHidden, (frame.minY..<frame.maxY).contains(point.y) else { return }
    let step: CGFloat = point.y < frame.minY + SpacesMetrics.scrollBand ? -SpacesMetrics.scrollStep
      : (point.y > frame.maxY - SpacesMetrics.scrollBand ? SpacesMetrics.scrollStep : 0)
    let y = min(max(clip.bounds.minY + step, 0), max(0, table.frame.height - clip.bounds.height))
    guard step != 0, y != clip.bounds.minY else { return }
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
    scrollView.reflectScrolledClipView(clip)
  }
}

extension Array {
  /// The element at `index`; nil outside.
  subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
