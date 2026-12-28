import AppKit
import UniformTypeIdentifiers

// The From list and the step that asks for a file (#654), in the sheet and in the first run.

/// The icons of the From list: the installed browser's own, or a plain symbol.
@MainActor
enum ImportSourceIcon {
  nonisolated static let size: CGFloat = 18
  /// Finds an app's icon by bundle identifier, off the main actor: it reads the app from the disk. Tests replace it, so
  /// that no picture depends on what is installed.
  static var find: @Sendable (String) async -> NSImage? = { await installed($0) }

  @concurrent
  private static func installed(_ bundle: String) async -> NSImage? {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle),
          let icon = NSWorkspace.shared.icon(forFile: app.path).copy() as? NSImage else { return nil }
    icon.size = NSSize(width: size, height: size)
    return icon
  }

  /// What stands there until the icon is found, and for what has none.
  static func symbol(for source: BrowserDataSource) -> NSImage? {
    let name = source.kind == .bookmarksFile ? "doc" : "globe"
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
  }
}

/// "From" and the list of browsers. The list is a native menu.
@MainActor
final class ImportSourceRow: NSView {
  let label: ImportText
  let list: ShellPopUpButton
  var onChoose: (@MainActor (BrowserDataSource.ID) -> Void)?
  private var sources: [BrowserDataSource] = []
  private var iconSearch: Task<Void, Never>?

  init(style: ImportViewStyle) {
    label = ImportText(role: .subtitle, style: style)
    list = ShellPopUpButton(size: style.isHero ? ControlStyle.Size.firstRunFooter : .normal)
    super.init(frame: .zero)
    label.text = "From"
    label.tone = .secondary
    list.showsImage = true
    list.target = self
    list.action = #selector(chosen(_:))
    list.setAccessibilityLabelWithCell("From")
    list.setAccessibilityIdentifierWithCell(AXID.BrowserDataImport.source)
    addSubview(label)
    addSubview(list)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func apply(style: ImportViewStyle) {
    label.apply(style: style)
    needsLayout = true
  }

  func apply(_ new: [BrowserDataSource], chosen: BrowserDataSource.ID?) {
    if new != sources {
      sources = new
      let menu = NSMenu()
      menu.autoenablesItems = false
      for source in new {
        // The page of bookmarks is no browser: it stands apart.
        if source.kind == .bookmarksFile { menu.addItem(.separator()) }
        let item = NSMenuItem(title: source.menuTitle, action: nil, keyEquivalent: "")
        item.representedObject = source.id
        item.image = ImportSourceIcon.symbol(for: source)
        menu.addItem(item)
      }
      list.menu = menu
      findIcons(new)
    }
    let index = list.indexOfItem(withRepresentedObject: chosen)
    if index >= 0, index != list.indexOfSelectedItem { list.selectItem(at: index) }
    list.shownTitle = new.first { $0.id == chosen }?.title
    needsLayout = true
  }

  private func findIcons(_ sources: [BrowserDataSource]) {
    iconSearch?.cancel()
    iconSearch = Task { [weak self] in
      for source in sources {
        guard let bundle = source.bundleIdentifier, let icon = await ImportSourceIcon.find(bundle) else { continue }
        guard let self, !Task.isCancelled else { return }
        let index = list.indexOfItem(withRepresentedObject: source.id)
        if index >= 0 { list.item(at: index)?.image = icon }
        list.needsLayout = true
      }
    }
  }

  @objc private func chosen(_ sender: NSPopUpButton) {
    guard let id = sender.selectedItem?.representedObject as? BrowserDataSource.ID else { return }
    onChoose?(id)
  }

  var preferredHeight: CGFloat { list.size.height }

  /// The label and the list side by side: from the left in the sheet, centered in the first run.
  func place(centered: Bool) {
    let gap: CGFloat = 8
    let text = label.fitting(width: bounds.width / 3)
    let width = min(list.intrinsicContentSize.width, max(80, bounds.width - text.width - gap))
    let x = centered ? ((bounds.width - text.width - gap - width) / 2).rounded() : 0
    label.place(x: x, y: ((bounds.height - text.height) / 2).rounded(), width: text.width)
    list.frame = NSRect(x: x + ceil(text.width) + gap, y: 0, width: width, height: list.size.height)
  }
}

/// The step that asks for a file: what to do in the other browser, and a place to drop the file.
@MainActor
final class ImportFileView: NSView {
  let steps: ImportText
  let dropTitle: ImportText
  let problem: ImportText
  private(set) var step: BrowserDataFileStep?
  var onDrop: (@MainActor (URL) -> Void)?
  private var style: ImportViewStyle
  private let field = CALayer()
  private let box = CAShapeLayer()
  private var isTargeted = false { didSet { if isTargeted != oldValue { needsLayout = true } } }
  private var isReading = false

  static let boxHeight: CGFloat = 96

  init(style: ImportViewStyle) {
    self.style = style
    steps = ImportText(role: .name, style: style, accessible: true)
    dropTitle = ImportText(role: .name, style: style, alignment: .center, accessible: true)
    problem = ImportText(role: .name, style: style, accessible: true)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(field)
    layer?.addSublayer(box)
    for text in [steps, dropTitle, problem] {
      text.wraps = true
      addSubview(text)
    }
    dropTitle.tone = .secondary
    problem.setAccessibilityIdentifier(AXID.BrowserDataImport.fileProblem)
    registerForDraggedTypes([.fileURL])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var isFlipped: Bool { true }

  func apply(style: ImportViewStyle) {
    self.style = style
    for text in [steps, dropTitle, problem] { text.apply(style: style) }
    needsLayout = true
  }

  func apply(_ step: BrowserDataFileStep, isReading: Bool) {
    self.step = step
    self.isReading = isReading
    steps.text = step.steps.joined(separator: "\n")
    dropTitle.text = isReading ? "Reading the file..." : step.dropTitle
    problem.text = step.problemText ?? ""
    needsLayout = true
  }

  private var inset: CGFloat { 14 }

  func fittingHeight(width: CGFloat) -> CGFloat {
    let list = steps.fitting(width: max(1, width - 2 * inset)).height + 24
    let said = problem.text.isEmpty ? 0 : 10 + problem.fitting(width: width).height
    return list + 12 + Self.boxHeight + said
  }

  override func layout() {
    super.layout()
    let inner = max(1, bounds.width - 2 * inset)
    let stepsHeight = steps.fitting(width: inner).height
    steps.place(x: inset, y: 12, width: inner)
    let boxTop = stepsHeight + 24 + 12
    let title = dropTitle.fitting(width: inner)
    dropTitle.place(x: inset, y: boxTop + ((Self.boxHeight - title.height) / 2).rounded(), width: inner)
    problem.place(x: 0, y: boxTop + Self.boxHeight + 10, width: bounds.width)
    let frame = CGRect(x: 0, y: boxTop, width: bounds.width, height: Self.boxHeight).insetBy(dx: 0.75, dy: 0.75)
    ArchiveMotion.set {
      field.backgroundColor = style.isHero ? nil : style.palette.field.cgColor
      field.cornerRadius = ShellRadius.field
      field.cornerCurve = .continuous
      field.frame = CGRect(x: 0, y: 0, width: bounds.width, height: stepsHeight + 24)
      box.path = ControlStyle.path(in: frame, corner: ShellRadius.field)
      box.lineWidth = 1.5
      box.lineDashPattern = isTargeted ? nil : [5, 4]
      box.fillColor = isTargeted ? style.palette.field.cgColor : nil
      box.strokeColor = (isTargeted ? style.palette.text : style.palette.secondary).withAlphaComponent(0.5).cgColor
    }
  }

  // MARK: Dropping

  /// The one file of a drag that this step takes. Its content is checked when it is read.
  func accepted(_ urls: [URL]) -> URL? {
    guard let step, !isReading, urls.count == 1, let url = urls.first, url.isFileURL,
          step.fileExtensions.contains(url.pathExtension.lowercased()) else { return nil }
    return url
  }

  private func file(of drag: any NSDraggingInfo) -> URL? {
    let urls = drag.draggingPasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    return accepted(urls ?? [])
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    isTargeted = file(of: sender) != nil
    return isTargeted ? .copy : []
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) { isTargeted = false }
  override func draggingEnded(_ sender: any NSDraggingInfo) { isTargeted = false }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard let url = file(of: sender) else { return false }
    onDrop?(url)
    return true
  }
}

/// Asks for the file with the system's panel; tests replace it.
@MainActor
enum ImportFilePanel {
  static var ask: @MainActor (BrowserDataFileStep, NSWindow, @escaping @MainActor (URL) -> Void) -> Void = {
    step, window, chosen in
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = step.fileExtensions.compactMap { UTType(filenameExtension: $0) }
    panel.beginSheetModal(for: window) { answer in
      if answer == .OK, let url = panel.url { chosen(url) }
    }
  }
}
