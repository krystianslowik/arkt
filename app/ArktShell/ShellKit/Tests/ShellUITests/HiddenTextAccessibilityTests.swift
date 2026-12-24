import AppKit
import EngineAPI
import EngineAPITestSupport
import Testing
@testable import ShellUI

/// Texts that something else already says to VoiceOver (#1094). AppKit offers a control through its cell, so a label
/// switched off only on the control is still read. Each test walks what a client reaches and checks both halves: the
/// drawn text is not offered again, and what it said is still said by the element that stands for it.
@MainActor
struct HiddenTextAccessibilityTests {
  /// Everything a client reaches from `root`, `root` first; ignored views are skipped, their children are not.
  /// A view that lists its children itself gets no such help from AppKit (#799); `ListedButtonAccessibilityTests`
  /// covers those lists as they are.
  private func reached(from root: any NSAccessibilityProtocol) -> [any NSAccessibilityProtocol] {
    [root] + NSAccessibility.unignoredChildren(from: root.accessibilityChildren() ?? [])
      .compactMap { $0 as? any NSAccessibilityProtocol }.flatMap { reached(from: $0) }
  }

  /// The plain texts among them, as a client reads each one: its label, else its value.
  private func texts(in root: NSView) -> [String] {
    reached(from: root).filter { $0.accessibilityRole() == .staticText }.map { element in
      if let label = element.accessibilityLabel(), !label.isEmpty { return label }
      return element.accessibilityValue() as? String ?? ""
    }
  }

  /// The one element with `identifier`.
  private func element(_ identifier: String, in root: NSView,
                       sourceLocation: SourceLocation = #_sourceLocation) throws -> any NSAccessibilityProtocol {
    let found = reached(from: root).filter { $0.accessibilityIdentifier() == identifier }
    #expect(found.count == 1, "\(identifier)", sourceLocation: sourceLocation)
    return try #require(found.first, sourceLocation: sourceLocation)
  }

  // MARK: The helper

  @Test func theHelperHidesAControlAndItsCell() {
    let group = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let label = NSTextField(labelWithString: "Text")
    let image = NSImageView(image: NSImage(size: NSSize(width: 8, height: 8)))
    for view in [label, image] as [NSView] { group.addSubview(view) }
    label.setAccessibilityElement(false)
    #expect(texts(in: group) == ["Text"], "switched off only on the control: AppKit still offers the cell")
    for view in [label, image] as [NSView] { view.hideFromAccessibility() }
    #expect(reached(from: group).count == 1, "nothing but the group")
  }

  // MARK: Address bar

  @Test(arguments: [URLBarView.Style.host, .full])
  func theAddressBarSaysTheAddressOnce(style: URLBarView.Style) {
    let bar = URLBarView(style: style)
    bar.frame = NSRect(x: 0, y: 0, width: 240, height: 32)
    bar.url = URL(string: "https://fieldguide.example/trails")
    for flavor in [ThemeFlavor.light, .dark] {
      bar.flavor = flavor
      #expect(texts(in: bar).isEmpty, "neither the light nor the dark label")
      #expect(bar.accessibilityValue() as? String == bar.label.stringValue)
      #expect(!bar.label.stringValue.isEmpty)
    }
  }

  // MARK: Dialog

  @Test func aDialogsCheckboxSaysItsTitleOnce() throws {
    let view = DialogSheetView(content: DialogContent(title: "Remove?", primaryTitle: "Remove",
                                                      checkbox: .init("Report abuse")))
    #expect(!texts(in: view).contains("Report abuse"))
    #expect(texts(in: view).contains("Remove?"), "the dialog's own texts stay")
    let boxes = reached(from: view).filter { $0.accessibilityRole() == .checkBox }
    #expect(boxes.map { $0.accessibilityTitle() } == ["Report abuse"])
  }

  // MARK: Downloads

  @Test func theLibrarysTitleIsTheWindowsTitle() throws {
    let suite = "arkt.tests.hidden-texts.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    let library = LibraryWindowController(model: DownloadsModel(engine: InMemoryEngine(), settings: settings),
                                          settings: settings)
    let window = try #require(library.window)
    let content = try #require(window.contentView)
    #expect(window.title == "Library")
    #expect(!texts(in: content).contains("Library"))
  }

  @Test func aRailItemSaysItsCountInItsLabelOnly() {
    let item = LibraryRailItem(section: .downloads)
    item.count = 12
    let group = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    item.frame = group.bounds
    group.addSubview(item)
    #expect(!texts(in: group).contains("12"))
    #expect(reached(from: group).filter { $0.accessibilityRole() == .button }.map { $0.accessibilityLabel() }
              == ["\(LibrarySection.downloads.title), 12"])
  }

  /// Nothing else says the day, so a heading stays readable.
  @Test func theLibrarysDayHeadingsAreRead() {
    let list = LibraryListView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
    let item = DownloadItem(url: URL(string: "https://files.example/a.zip")!, filename: "a.zip", state: .complete)
    let now = item.startTime
    list.now = { now }
    list.reload([item], animated: false)
    #expect(texts(in: list) == ["Today"])
  }

  @Test func theDownloadsPopoverSaysTheKeyAsTheButtonsHelp() throws {
    let view = DownloadsPopoverView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    let key = try #require(ShortcutKeyText(ShortcutBinding(key: "l", modifiers: [.command, .option])))
    view.showKey(key)
    #expect(!texts(in: view).contains(key.glyphs))
    #expect(try element(AXID.Downloads.popoverShowLibrary, in: view).accessibilityHelp() == key.hyphenated)
    view.showKey(nil)
    #expect(try element(AXID.Downloads.popoverShowLibrary, in: view).accessibilityHelp()?.isEmpty ?? true)
  }

  // MARK: Extensions panel

  @Test func theExtensionsPanelSaysItsHintOnce() {
    let view = ExtensionsPanelView(frame: NSRect(x: 0, y: 0, width: ExtensionsPanelMetrics.width, height: 400))
    view.reload(ExtensionsPanelModel(actions: [ExtensionAction(id: "a", name: "Notes")]))
    #expect(texts(in: view).filter { $0 == ExtensionsPanelCopy.hint }.count == 1)
  }

  /// Every state a row has: each site access, not available on the page, pinned or not.
  @Test(arguments: [
    (true, ExtensionSiteAccess.noSiteAccess, "Doesn't need site access"),
    (true, .onClick, "Needs access to this site"),
    (true, .onThisSite, "Can read this site"),
    (true, .onAllSites, "Can read this site"),
    (false, .onThisSite, "Not available on this page"),
  ], [false, true])
  func anExtensionsRunButtonSaysItsNameAndStatus(
    state: (isEnabled: Bool, access: ExtensionSiteAccess, status: String), isPinned: Bool
  ) throws {
    // The row starts in another state, so the update in place is covered too.
    let row = ExtensionsPanelRow(action: ExtensionAction(id: "a", name: "Before", isEnabled: !state.isEnabled))
    let action = ExtensionAction(id: "a", name: "Notes", isEnabled: state.isEnabled, isPinned: isPinned,
                                 siteAccess: state.access)
    row.apply(action, place: isPinned ? (index: 0, count: 1) : nil)
    row.layoutSubtreeIfNeeded()
    #expect(texts(in: row).isEmpty, "neither the name nor the status as a text of its own")
    let run = try element(AXID.Extensions.rowRun, in: row)
    #expect(run.accessibilityRole() == .button)
    #expect(run.accessibilityLabel() == "Notes, \(state.status)")
    #expect(run.isAccessibilityEnabled())
    #expect(!row.runButton.isHidden && !row.runButton.frame.isEmpty)
  }

  // MARK: Page info

  @Test(arguments: [SystemPermissionBlock.appAccess, .locationServices])
  func pageInfosRowsSayTheirTextsThroughTheirControls(block: SystemPermissionBlock) throws {
    let info = PageInfo(tab: TabID(), origin: "https://fieldguide.example", host: "fieldguide.example",
                        connection: .secure, siteData: SiteData(cookies: 14, bytes: 2_400_000),
                        permissions: [SitePermission(kind: .location, title: "Location", setting: .allow,
                                                     isDefault: false)])
    let model = try #require(PageInfoModel(info, deniedInMacOS: [.location: block]))
    let view = PageInfoPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
    view.reload(model)

    let offered = texts(in: view)
    #expect(offered.contains("fieldguide.example"), "the header's texts stay")
    for text in ["Cookies and site data", model.siteDataText, "Location", block.note] {
      #expect(!offered.contains(text), "\(text)")
    }
    let data = try element(AXID.PageInfo.siteData, in: view)
    #expect(data.accessibilityLabel() == "Cookies and site data")
    #expect(data.accessibilityValue() as? String == model.siteDataText)
    let popUp = try element(AXID.PageInfo.permission(.location), in: view)
    let label = try #require(popUp.accessibilityLabel())
    #expect(label.contains("Location"))
    #expect(label.localizedCaseInsensitiveContains(block.note), "the note is said too: \(label)")
    #expect(popUp.accessibilityValue() as? String == view.rows.first?.popUp.titleOfSelectedItem)
  }

  // MARK: Restore pages

  /// The kind is a text of its own under the title. It stays readable: a label with both on the title's cell would
  /// differ from the cell's value, and VoiceOver may read only the value.
  @Test func theRestoreOfferSaysEachTitleAndKindOnce() {
    let engine = InMemoryEngine()
    let pages = ["One", "Two", "Three", "Four", "Five"].enumerated().map { index, title in
      ShellRecoveryPage(title: title, url: URL(string: "https://example.invalid/\(index)")!,
                        kind: index == 1 ? .littleArkt : .peek)
    }
    engine.crashedSession.simulateCrashedExit()
    let view = RestorePagesView(model: RestorePagesModel(recovery: engine.crashedSession, pages: pages) { _ in true },
                                pages: pages)
    #expect(texts(in: view).suffix(7) == ["One", "Peek", "Two", "Little Arkt window", "Three", "Peek", "and 2 more"])
  }

  // MARK: Settings

  @Test func theSettingsTitleIsTheWindowsTitle() {
    let chrome = SettingsChromeView(items: SettingsPane.allCases.map(SettingsPaneItemView.init(pane:)))
    chrome.titleLabel.stringValue = SettingsPane.privacy.title
    #expect(texts(in: chrome).isEmpty)
  }

  // MARK: Edit Pin

  @Test func editPinsFieldsCarryTheirNamesAndTheError() throws {
    let view = EditPinView(nodeID: NodeID(), title: "Edit Pinned Tab")
    #expect(!texts(in: view).contains("Name"))
    #expect(!texts(in: view).contains("Pinned URL"))
    #expect(try element(AXID.EditPin.name, in: view).accessibilityLabel() == "Name")
    let url = try element(AXID.EditPin.url, in: view)
    #expect(url.accessibilityLabel() == "Pinned URL")
    view.setErrorShown(true)
    #expect(url.accessibilityHelp() == EditPinForm.invalidAddressMessage)
    view.setErrorShown(false)
    #expect(url.accessibilityHelp()?.isEmpty ?? true)
  }

  // MARK: Private pages

  @Test func thePagesListCarriesItsHeading() throws {
    let view = PrivatePagesView(frame: NSRect(x: 0, y: 0, width: 240, height: 300))
    let tab = TabID()
    view.setPages([PrivatePageRowContent(tab: tab, title: "Radio", url: nil, favicon: nil, isShown: true)])
    #expect(texts(in: view).isEmpty)
    #expect(try element(AXID.PrivatePages.list, in: view).accessibilityLabel() == "Pages")
    #expect(try element(AXID.PrivatePages.row, in: view).accessibilityLabel() == "Radio")
  }
}
