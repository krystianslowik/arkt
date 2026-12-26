import AppKit
import EngineAPI

/// The popover's content (design/downloads, direction B; design/look-2027, group 2): a title, the six most recent
/// downloads as rows, and a footer with Show Library and Clear. In a window too low for them the rows
/// scroll. Frames are set in `layout()`. Rows come and go with the 0.24 s rise and the 0.16 s fade; a row that is
/// already there only updates, so a progress stream never rebuilds anything.
@MainActor
final class DownloadsPopoverView: NSView {
  /// The shortcut keycaps beside the Library button.
  static let keycapsFontSize: CGFloat = 11
  let titleLabel = NSTextField(labelWithString: "Downloads")
  let scrollView = NSScrollView(frame: .zero)
  private let listView = FlippedView(frame: .zero)
  private let emptyLabel = NSTextField(labelWithString: "No downloads yet")
  private let divider = CALayer()
  private let showLibraryButton = ArchivePillButton(style: .neutral, title: "Show Library", metrics: .small)
  private let keycaps = NSTextField(labelWithString: "")
  let clearButton = ArchivePillButton(style: .neutral, title: "Clear", metrics: .small)
  private(set) var rows: [DownloadID: DownloadRowView] = [:]
  /// The ids listed, newest first.
  private(set) var order: [DownloadID] = []
  var onAction: (@MainActor (DownloadRowAction, DownloadID) -> Void)?
  var onShowLibrary: (@MainActor () -> Void)?
  var onClear: (@MainActor () -> Void)?
  var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion } {
    didSet { for row in rows.values { row.reduceMotion = reduceMotion } }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    titleLabel.font = ShellType.dialogTitle.font
    titleLabel.hideFromAccessibility()            // the panel has the name
    addSubview(titleLabel)
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.scrollerStyle = .overlay
    scrollView.documentView = listView
    addSubview(scrollView)
    emptyLabel.font = ShellType.body.font
    emptyLabel.alignment = .center
    emptyLabel.setAccessibilityElement(true)
    listView.addSubview(emptyLabel)
    layer?.addSublayer(divider)
    keycaps.font = .systemFont(ofSize: Self.keycapsFontSize, weight: .medium)
    keycaps.hideFromAccessibility()                // the button's help says it
    for view in [showLibraryButton, keycaps, clearButton] as [NSView] { addSubview(view) }
    showLibraryButton.target = self
    showLibraryButton.action = #selector(showLibraryPressed(_:))
    showLibraryButton.setAccessibilityIdentifierWithCell(AXID.Downloads.popoverShowLibrary)
    showLibraryButton.setAccessibilityLabelWithCell("Show Library")
    clearButton.target = self
    clearButton.action = #selector(clearPressed(_:))
    clearButton.setAccessibilityIdentifierWithCell(AXID.Downloads.popoverClear)
    clearButton.setAccessibilityLabelWithCell("Clear finished downloads")
    setAccessibilityRole(.group)
    setAccessibilityIdentifier(AXID.Downloads.popover)
    setAccessibilityLabel("Downloads")
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func showLibraryPressed(_ sender: Any?) { onShowLibrary?() }
  @objc private func clearPressed(_ sender: Any?) { onClear?() }

  // MARK: Content

  /// Downloads' key beside Show Library; nothing for a command without one (#1021).
  func showKey(_ key: ShortcutKeyText?) {
    keycaps.stringValue = key?.glyphs ?? ""
    keycaps.isHidden = key == nil
    showLibraryButton.setAccessibilityHelpWithCell(key?.hyphenated)
    needsLayout = true
  }

  private var listHeight: CGFloat {
    order.isEmpty ? DownloadsMetrics.popoverRow : order.reduce(0) { $0 + (rows[$1]?.rowHeight ?? 0) }
  }

  /// The height the content needs.
  var preferredHeight: CGFloat { PopoverLayout.height(list: listHeight) }

  /// Lists `items` (newest first). New ids rise in, gone ones fade out, the rest update in place. `canClear`: there is a
  /// finished row to clear. Returns whether the height changed (the panel then resizes).
  @discardableResult
  func reload(_ items: [DownloadItem], canClear: Bool) -> Bool {
    let ids = items.map(\.id)
    let changed = ids != order
    let before = preferredHeight
    var leaving: [DownloadRowView] = []
    for (id, row) in rows where !ids.contains(id) {
      leaving.append(row)
      rows[id] = nil
    }
    for item in items {
      if let row = rows[item.id] {
        row.update(item)
      } else {
        let row = DownloadRowView(style: .popover, item: item)
        row.reduceMotion = reduceMotion
        row.onAction = { [weak self] action, id in self?.onAction?(action, id) }
        rows[item.id] = row
        listView.addSubview(row)
        row.frame = NSRect(x: 0, y: -row.rowHeight, width: listView.bounds.width, height: row.rowHeight)
        if changed { row.playAppearance() }
      }
    }
    order = ids
    emptyLabel.isHidden = !items.isEmpty
    clearButton.isEnabled = canClear
    for row in leaving {
      row.playRemoval { row.removeFromSuperview() }
    }
    let resized = preferredHeight != before
    if changed || resized { needsLayout = true }
    return resized
  }

  // MARK: Layout

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let parts = PopoverLayout(size: bounds.size)
    titleLabel.frame = parts.title
    scrollView.frame = parts.list
    listView.frame = NSRect(x: 0, y: 0, width: parts.list.width, height: listHeight)
    var y: CGFloat = 0
    for id in order {
      guard let row = rows[id] else { continue }
      row.frame = NSRect(x: 0, y: y, width: listView.bounds.width, height: row.rowHeight)
      y += row.rowHeight
    }
    emptyLabel.frame = NSRect(x: 0, y: (DownloadsMetrics.popoverRow - 18) / 2, width: listView.bounds.width, height: 18)
    ArchiveMotion.set { divider.frame = parts.hairline }
    ButtonGroup(extra: [showLibraryButton]).placeRow(in: parts.footer, at: .leading)
    ButtonGroup(action: clearButton).placeRow(in: parts.footer, at: .trailing)
    keycaps.sizeToFit()
    keycaps.frame.origin = NSPoint(x: showLibraryButton.frame.maxX + 6,
                                   y: (parts.footer.midY - keycaps.frame.height / 2).rounded())
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  private func restyle() {
    let flavor = archiveFlavor
    titleLabel.textColor = ShellTokens.primaryText.resolve(flavor).nsColor()
    emptyLabel.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    keycaps.textColor = ShellTokens.secondaryText.resolve(flavor).nsColor()
    ArchiveMotion.set { divider.backgroundColor = ShellTokens.sidebarDivider.resolve(flavor).cgColor }
  }
}
