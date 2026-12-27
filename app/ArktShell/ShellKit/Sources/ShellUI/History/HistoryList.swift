import AppKit
import EngineAPI
import Motion

/// A day in the History list: its heading and the time it covers.
struct HistoryDay: Equatable, Sendable {
  var heading: ArchiveDay
  var interval: DateInterval
}

/// One line of the History table: a day's heading, a page visited that day, or the auto-load row at the end.
enum HistoryListEntry: Equatable {
  case day(HistoryDay)
  case visit(Int)
  case loading

  var visitIndex: Int? {
    if case .visit(let index) = self { return index }
    return nil
  }

  /// The table's lines for `visits`, newest first: a heading before the first page of each day.
  static func lines(for visits: [BrowsingVisit], now: Date, calendar: Calendar) -> [HistoryListEntry] {
    var lines: [HistoryListEntry] = []
    lines.reserveCapacity(visits.count + 16)
    var day: DateInterval?
    for (index, visit) in visits.enumerated() {
      // Half open: `DateInterval.contains` takes the next midnight in.
      if day.map({ visit.visited < $0.start || visit.visited >= $0.end }) ?? true,
         let next = calendar.dateInterval(of: .day, for: visit.visited) {
        day = next
        lines.append(.day(HistoryDay(heading: ArchiveDay(of: visit.visited, now: now, calendar: calendar),
                                     interval: next)))
      }
      lines.append(.visit(index))
    }
    return lines
  }

  /// `lines` without the pages at `gone` (indices of visits), a day that has none left, and the lines that went. The
  /// pages that stay are numbered anew.
  static func removing(_ gone: IndexSet, from lines: [HistoryListEntry])
    -> (lines: [HistoryListEntry], removed: IndexSet) {
    var kept: [HistoryListEntry] = []
    var removed = IndexSet()
    var heading: (line: Int, day: HistoryDay)?
    var next = 0
    for (line, entry) in lines.enumerated() {
      switch entry {
      case .day(let day):
        if let heading { removed.insert(heading.line) }
        heading = (line, day)
      case .visit(let index) where gone.contains(index):
        removed.insert(line)
      case .visit:
        if let day = heading?.day { kept.append(.day(day)) }
        heading = nil
        kept.append(.visit(next))
        next += 1
      case .loading:
        if let heading { removed.insert(heading.line) }
        heading = nil
        kept.append(.loading)
      }
    }
    if let heading { removed.insert(heading.line) }
    return (kept, removed)
  }
}

/// The words of the History section.
enum HistoryText {
  static func title(of visit: BrowsingVisit) -> String {
    visit.title.isEmpty ? "Untitled" : HostDisplay.title(visit.title, for: visit.url)
  }

  /// The host with its port, or the whole address of a page without one.
  static func host(of url: URL) -> String {
    guard HostDisplay.host(of: url) != nil, let port = url.port else { return HostDisplay.hostOrAddress(url) }
    return "\(HostDisplay.hostOrAddress(url)):\(port)"
  }

  static func pages(_ count: Int) -> String { count == 1 ? "1 page" : "\(count.formatted()) pages" }
  static func visits(_ count: Int) -> String { count == 1 ? "1 visit" : "\(count.formatted()) visits" }
  static func results(_ count: Int) -> String {
    count == 0 ? "No results" : count == 1 ? "1 result" : "\(count.formatted()) results"
  }

  static func source(_ source: BrowsingHistorySource) -> String {
    switch source {
    case .all: "All history"
    case .local: "This Mac"
    case .imported: "Imported"
    }
  }

  /// "Friday 25 December", with the year when that is another one: the day in the sheet and in VoiceOver's hint.
  static func fullDate(_ day: HistoryDay, now: Date, calendar: Calendar) -> String {
    let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
      .weekday(.wide).day().month(.wide)
    let isThisYear = calendar.isDate(day.interval.start, equalTo: now, toGranularity: .year)
    return day.interval.start.formatted(isThisYear ? style : style.year())
  }
}

enum HistoryMetrics {
  /// The row of the Show pop-up.
  static let filterRow: CGFloat = 32
  static let filterToResults: CGFloat = 10
  /// The profile picker is not wider; a longer name ends in "...".
  static let profileWidth: CGFloat = 208
  /// How many pages of history one read asks for.
  static let pageSize = 100
}

/// History motion (design/library-history, Motion), as data.
enum HistoryMotion {
  struct Removal: Equatable {
    var duration: TimeInterval
    var curve: MotionCurve
    /// The rows below slide up while the rows go; otherwise the gap closes at once, after the fade.
    var slides: Bool
  }

  static func removal(reduceMotion: Bool) -> Removal {
    reduceMotion ? Removal(duration: 0.15, curve: .strongEaseOut, slides: false)
      : Removal(duration: 0.24, curve: MotionCurve(0.25, 1, 0.5, 1), slides: true)
  }

  /// Search results replace the list; nil: at once.
  static func swap(reduceMotion: Bool) -> TimeInterval? { reduceMotion ? nil : 0.15 }
}

/// A day's heading: the day, the date, and "Delete Day..." at its end while the pointer is on it. VoiceOver finds the
/// button whether it shows or not.
@MainActor
final class HistoryDayCellView: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("HistoryDayCell")
  let heading = ArchiveDayCellView()
  let deleteLink = ArchiveLinkButton(style: .destructive, title: "Delete Day...", fontSize: 12)
  private let fill = CALayer()
  var onDelete: (@MainActor () -> Void)?
  var isHovered = false { didSet { if isHovered != oldValue { restyle() } } }

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 400, height: ArchiveMetrics.dayHeight))
    identifier = Self.identifier
    wantsLayer = true
    ControlStyle.round(fill, corner: ShellRadius.small)
    layer?.addSublayer(fill)
    addSubview(heading)
    addSubview(deleteLink)
    deleteLink.target = self
    deleteLink.action = #selector(deletePressed(_:))
    deleteLink.setAccessibilityIdentifierWithCell(AXID.History.deleteDay)
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func show(_ day: HistoryDay, hint: String, flavor: ThemeFlavor) {
    heading.show(day.heading, flavor: flavor)
    deleteLink.setAccessibilityLabelWithCell("Delete \(day.heading.title)")
    deleteLink.setAccessibilityHelpWithCell(hint)
    restyle()
  }

  private func restyle() {
    deleteLink.enabledOpacity = isHovered ? 1 : 0
    ArchiveMotion.set {
      fill.backgroundColor = isHovered ? ShellTokens.controlFill0.resolve(archiveFlavor).cgColor : nil
    }
  }

  @objc private func deletePressed(_ sender: Any?) { onDelete?() }

  /// An unseen button takes no click; the pointer shows it before it can press it.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === deleteLink && !isHovered ? nil : hit
  }

  override func layout() {
    super.layout()
    heading.frame = bounds
    let size = deleteLink.intrinsicContentSize
    // The heading's line is as tall as its text and ends `dayToRow` above the rows; the fill and the link center on it.
    let line = ceil(heading.titleField.intrinsicContentSize.height)
    let middle = bounds.height - ArchiveMetrics.dayToRow - line / 2
    let height = min(24, 2 * (bounds.height - middle))
    ArchiveMotion.set { fill.frame = CGRect(x: 0, y: middle - height / 2, width: bounds.width, height: height) }
    deleteLink.frame = NSRect(x: bounds.width - ArchiveMetrics.rowPadding + deleteLink.textInset - size.width,
                              y: (middle - size.height / 2).rounded(), width: size.width, height: size.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }
}

/// A visited page: the site's icon on a tile, the title over the host, both with the match marked, and the time.
@MainActor
final class HistoryRowCellView: NSTableCellView, LibraryRowCell {
  static let identifier = NSUserInterfaceItemIdentifier("HistoryRowCell")

  let icon = NSImageView()
  let titleView = ArchiveTitleView()
  let hostView = ArchiveTitleView()
  let timeField = TokenLabel(labelWithString: "")
  private let tile = CALayer()
  private var iconSize = ArchiveMetrics.tile
  private var timeWidth = ArchiveMetrics.timeWidth
  var buttonWidth: CGFloat = 0 { didSet { if buttonWidth != oldValue { needsLayout = true } } }
  var timeX: CGFloat { bounds.width - ArchiveMetrics.rowPadding - timeWidth }

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 400, height: ArchiveMetrics.rowHeight))
    identifier = Self.identifier
    wantsLayer = true
    ControlStyle.round(tile, corner: ArchiveMetrics.tileRadius)
    layer?.addSublayer(tile)
    icon.imageScaling = .scaleProportionallyUpOrDown
    timeField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    timeField.alignment = .right
    timeField.lineBreakMode = .byClipping
    for view in [icon, titleView, hostView, timeField] as [NSView] {
      addSubview(view)
      view.hideFromAccessibility()
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.cell)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func show(_ visit: BrowsingVisit, query: BrowsingHistoryQuery, favicon: NSImage?, clock: ArchiveClock,
            flavor: ThemeFlavor, scale: CGFloat) {
    let title = HistoryText.title(of: visit)
    let host = HistoryText.host(of: visit.url)
    let secondary = ShellTokens.secondaryText.resolve(flavor)
    titleView.show(title, marks: query.matches(inTitle: title), font: ShellType.rowTitle.font,
                   color: ShellTokens.primaryText.resolve(flavor), flavor: flavor)
    hostView.show(host, marks: query.matches(inAddress: host), font: ShellType.caption.font, color: secondary,
                  flavor: flavor)
    timeWidth = clock.width
    timeField.stringValue = clock.time(visit.visited)
    timeField.textColor = secondary.nsColor()
    icon.image = favicon ?? SidebarGlyphs.letter(for: title, url: visit.url, flavor: flavor, size: ArchiveMetrics.tile,
                                                 scale: scale, fill: ShellTokens.controlFill1)
    iconSize = favicon == nil ? ArchiveMetrics.tile : ArchiveMetrics.favicon
    ArchiveMotion.set {
      tile.isHidden = favicon == nil
      tile.backgroundColor = ShellTokens.controlFill1.resolve(flavor).cgColor
    }
    setAccessibilityLabel("\(title), \(host), \(clock.time(visit.visited))")
    toolTip = "\(title)\n\(HostDisplay.address(visit.url))"
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let height = ArchiveMetrics.rowHeight
    let slot = NSRect(x: ArchiveMetrics.rowPadding, y: (height - ArchiveMetrics.tile) / 2, width: ArchiveMetrics.tile,
                      height: ArchiveMetrics.tile)
    ArchiveMotion.set { tile.frame = slot }
    let inset = (ArchiveMetrics.tile - iconSize) / 2
    icon.frame = slot.insetBy(dx: inset, dy: inset)
    let timeHeight = ceil(timeField.intrinsicContentSize.height)
    timeField.frame = NSRect(x: timeX, y: ((height - timeHeight) / 2).rounded(), width: timeWidth, height: timeHeight)
    let titleX = slot.maxX + ArchiveMetrics.rowGap
    let end = timeX - ArchiveMetrics.rowGap - (buttonWidth > 0 ? buttonWidth + ArchiveMetrics.rowGap : 0)
    let width = max(0, end - titleX)
    titleView.frame = NSRect(x: titleX, y: 5, width: width, height: 19)
    hostView.frame = NSRect(x: titleX, y: 23, width: width, height: 16)
  }
}
