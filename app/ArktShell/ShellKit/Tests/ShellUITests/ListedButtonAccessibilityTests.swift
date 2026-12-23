import AppKit
import EngineAPI
import Testing
@testable import ShellUI

/// Buttons and text fields in containers that list their accessibility children themselves (#799, #1006). A client gets
/// such a list as it is: a button's view in it reads as an element of unknown role without a press, around the real
/// button. The list must hold the button itself, once, with its role, title, enabled state and press.
@MainActor
struct ListedButtonAccessibilityTests {
  private final class Source: BrowserDataImportSource {
    var state: BrowserDataImportState { didSet { onChange?() } }
    var onChange: (@MainActor () -> Void)?
    var onFinish: (@MainActor (BrowserDataImportOutcome) -> Void)?
    private(set) var calls: [String] = []

    init(_ state: BrowserDataImportState) { self.state = state }

    func start() { calls.append("start") }
    func setSelected(_ kind: BrowserDataKind, _ isOn: Bool) { calls.append("select") }
    func beginImport() { calls.append("import") }
    func cancel() { calls.append("cancel") }
    func retry() { calls.append("retry") }
    func finish() { calls.append("finish") }
  }

  private static let appearance = OnboardingAppearance(flavor: .light, reduceMotion: true)

  private static func state(_ phase: BrowserDataImportPhase, ticked: Bool = true) -> BrowserDataImportState {
    var state = BrowserDataImportState(phase: phase, counts: BrowserDataCounts(items: [.spacesAndTabs: 3], spaces: 2),
                                       locale: Locale(identifier: "en_US"))
    state.selection = ticked ? [.spacesAndTabs] : []
    return state
  }

  /// Everything a client reaches from `root`, following each element's own list without skipping anything in it.
  private func listed(under root: any NSAccessibilityProtocol) -> [any NSAccessibilityProtocol] {
    (root.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
      .flatMap { [$0] + listed(under: $0) }
  }

  /// The one element with `identifier`, checked to be a button.
  private func button(
    _ identifier: String, under root: any NSAccessibilityProtocol, sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> any NSAccessibilityProtocol {
    let matches = listed(under: root).filter { $0.accessibilityIdentifier() == identifier }
    #expect(matches.map { $0.accessibilityRole() } == [.button], "\(identifier)", sourceLocation: sourceLocation)
    return try #require(matches.first, sourceLocation: sourceLocation)
  }

  // MARK: The import

  @Test(arguments: [false, true])
  func theImportButtonsAreListedAsButtonsThatPress(hero: Bool) throws {
    let source = Source(Self.state(.consent))
    let sheet = hero ? nil : BrowserDataImportSheet(source: source, reduceMotion: true)
    let root: NSView = sheet?.content ?? ImportHeroView(source: source, appearance: Self.appearance, compact: false)

    var primary = try button(AXID.BrowserDataImport.primary, under: root)
    #expect(primary.accessibilityTitle() == "Import")
    #expect(primary.isAccessibilityEnabled())
    _ = primary.accessibilityPerformPress()     // a button cell presses and still answers false
    let secondary = try button(AXID.BrowserDataImport.secondary, under: root)
    #expect(secondary.accessibilityTitle() == (hero ? "Not now" : "Cancel"))
    _ = secondary.accessibilityPerformPress()
    #expect(source.calls == ["import", "cancel"])

    source.state = Self.state(.consent, ticked: false)
    #expect(try !button(AXID.BrowserDataImport.primary, under: root).isAccessibilityEnabled(), "nothing is ticked")

    source.state = Self.state(.progress)
    #expect(!listed(under: root).contains { $0.accessibilityIdentifier() == AXID.BrowserDataImport.primary },
            "Cancel is the only button while importing")

    source.state = Self.state(.result)
    primary = try button(AXID.BrowserDataImport.primary, under: root)
    #expect(primary.accessibilityTitle() == (hero ? "Continue" : "Done"))
    #expect(primary.isAccessibilityEnabled())
    _ = primary.accessibilityPerformPress()
    #expect(source.calls == ["import", "cancel", "finish"])
    withExtendedLifetime(sheet) {}
  }

  // MARK: Containers built the same way

  @Test func theFirstRunsButtonsAreListedAsButtons() throws {
    let view = OnboardingView(stage: CoreAnimationOnboardingStage(), appearance: Self.appearance)
    view.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
    view.setStep(OnboardingStepView(
      content: .init(step: .importData, title: "Title", titleRole: .welcomeTitle,
                     secondary: .init(title: "Start fresh", identifier: AXID.Onboarding.startFresh),
                     primary: .init(title: "Import now", identifier: AXID.Onboarding.importData, isEnabled: false)),
      appearance: Self.appearance, compact: false), animated: false)
    view.setFooter(showsBack: true, progress: "1 of 5", showsSkip: true, animated: false)
    var pressed: [String] = []
    view.onBack = { pressed.append("back") }
    view.onSkipSetup = { pressed.append("skip") }

    #expect(try button(AXID.Onboarding.startFresh, under: view).accessibilityTitle() == "Start fresh")
    #expect(try !button(AXID.Onboarding.importData, under: view).isAccessibilityEnabled())
    _ = try button(AXID.Onboarding.back, under: view).accessibilityPerformPress()
    _ = try button(AXID.Onboarding.skipSetup, under: view).accessibilityPerformPress()
    #expect(pressed == ["back", "skip"])

    let controls = [AXID.Onboarding.startFresh, AXID.Onboarding.importData, AXID.Onboarding.back,
                    AXID.Onboarding.progress, AXID.Onboarding.skipSetup]
    func shown() -> [String] { listed(under: view).compactMap { $0.accessibilityIdentifier() }.filter(controls.contains) }
    #expect(shown() == controls, "the step's buttons, then the footer")
    view.setFooter(showsBack: false, progress: nil, showsSkip: false, animated: false)
    #expect(shown() == Array(controls.prefix(2)), "a hidden footer is not listed")
    view.setFooter(showsBack: true, progress: "1 of 5", showsSkip: true, animated: false)
    view.concealFooter(reduceMotion: true)
    #expect(shown() == Array(controls.prefix(2)), "a concealed footer is not listed")
  }

  @Test func theFirstRunsNameFieldIsListedAsATextField() throws {
    let step = OnboardingStepView(
      content: .init(step: .theme, title: "Title", titleRole: .nameField, extra: .theme), appearance: Self.appearance,
      compact: false)
    let fields = listed(under: step).filter { $0.accessibilityIdentifier() == AXID.Onboarding.name }
    #expect(fields.map { $0.accessibilityRole() } == [.textField])
    #expect(fields.first?.accessibilityLabel() == OnboardingCopy.nameLabel)
  }

  @Test func theArchiveChipsAndBannersButtonsAreListedAsButtons() throws {
    let chip = ArchiveChipView(name: "Work", mark: .symbol("moon"), identifier: AXID.Archive.chip("work"))
    var removed = 0
    chip.onRemove = { removed += 1 }
    let remove = listed(under: chip)
    #expect(remove.map { $0.accessibilityRole() } == [.button])
    #expect(remove.first?.accessibilityLabel() == "Remove filter")
    _ = remove.first?.accessibilityPerformPress()
    #expect(removed == 1)

    let banner = ArchiveBannerView(banner: ArchiveBanner(headline: "Headline", detail: "Detail"), showsSettings: true)
    #expect(listed(under: banner).map { $0.accessibilityRole() } == [.button, .button])
    #expect(listed(under: banner).map { $0.accessibilityTitle() } == ["Got It", "Open Settings"])
    let plain = ArchiveBannerView(banner: ArchiveBanner(headline: "Headline", detail: "Detail"), showsSettings: false)
    #expect(listed(under: plain).map { $0.accessibilityTitle() } == ["Got It"])
  }

  // MARK: Rows (#1006)

  /// What `view` itself lists, without going into it.
  private func children(of view: NSView) -> [any NSAccessibilityProtocol] {
    (view.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
  }

  @Test func anInfobarsControlsAreListedAsButtonsThatPress() throws {
    func infobar(okEnabled: Bool) -> Infobar {
      Infobar(id: InfobarID(), tab: TabID(), message: "Message", linkTitle: "Learn more",
              linkAccessibilityLabel: "Learn more about this", ok: InfobarButton(title: "Allow", isEnabled: okEnabled),
              cancel: InfobarButton(title: "Block", tooltip: "Keep it blocked"), closeLabel: "Dismiss")
    }
    let row = InfobarRowView(infobar: infobar(okEnabled: true))
    var actions: [InfobarAction] = []
    row.onAction = { actions.append($0) }
    #expect(children(of: row).map { $0.accessibilityIdentifier() }
              == [AXID.Infobar.link, AXID.Infobar.ok, AXID.Infobar.cancel, AXID.Infobar.close], "in reading order")
    #expect(children(of: row).map { $0.accessibilityRole() } == [.button, .button, .button, .button])
    #expect(children(of: row).map { $0.accessibilityLabel() } == ["Learn more about this", "Allow", "Block", "Dismiss"])
    #expect(children(of: row).prefix(3).map { $0.accessibilityTitle() } == ["Learn more", "Allow", "Block"])
    #expect(try button(AXID.Infobar.cancel, under: row).accessibilityHelp() == "Keep it blocked")
    for child in children(of: row) { _ = child.accessibilityPerformPress() }
    #expect(actions == [.link, .ok, .cancel, .close])

    row.update(infobar(okEnabled: false))
    #expect(try !button(AXID.Infobar.ok, under: row).isAccessibilityEnabled())
    #expect(try button(AXID.Infobar.cancel, under: row).isAccessibilityEnabled())
    row.update(Infobar(id: InfobarID(), tab: TabID(), message: "Message", closeLabel: "Close"))
    #expect(children(of: row).map { $0.accessibilityLabel() } == ["Close"], "only the controls the infobar has")
  }

  /// The strip answers for the keyboard itself (#941): the element it reports as focused must be one the row lists.
  @Test func theInfobarStripReportsAListedButtonAsFocused() throws {
    let row = InfobarRowView(infobar: Infobar(id: InfobarID(), tab: TabID(), message: "Message",
                                              ok: InfobarButton(title: "Allow"), closeLabel: "Dismiss"))
    let stack = InfobarStackView()
    stack.addSubview(row)
    stack.focusedControl = row.okButton
    let focused = try #require(stack.accessibilityFocusedUIElement as? any NSAccessibilityProtocol)
    #expect(focused === children(of: row).first)
    #expect(focused.accessibilityLabel() == "Allow")
  }

  @Test(arguments: [
    (DownloadState.inProgress, DownloadDangerType.notDangerous, true, [AXID.Downloads.progress, AXID.Downloads.cancel]),
    (.complete, .notDangerous, true, [AXID.Downloads.showInFinder]),
    (.complete, .notDangerous, false, [AXID.Downloads.showInFinder, AXID.Downloads.open]),
    (.cancelled, .notDangerous, true, [AXID.Downloads.remove, AXID.Downloads.retry]),
    (.complete, .uncommonContent, true, [AXID.Downloads.keep, AXID.Downloads.discard]),
    (.complete, .dangerousFile, true, [AXID.Downloads.remove, AXID.Downloads.review]),
  ])
  func aDownloadsButtonsAreListedAsButtonsThatPress(
    state: DownloadState, danger: DownloadDangerType, popover: Bool, shown: [String]
  ) throws {
    let item = DownloadItem(url: URL(string: "https://files.example/a.zip")!, filename: "a.zip", totalBytes: 1_000,
                            receivedBytes: 130, state: state, dangerType: danger, bytesPerSecond: 100)
    let row = DownloadRowView(style: popover ? .popover : .library, item: item)
    var actions: [DownloadRowAction] = []
    row.onAction = { action, _ in actions.append(action) }
    if !popover {
      #expect(children(of: row).isEmpty, "no button before the row is selected")
      row.isSelected = true
    }
    #expect(children(of: row).map { $0.accessibilityIdentifier() } == shown, "in reading order, nothing hidden")
    let names = [AXID.Downloads.cancel: "Cancel download", AXID.Downloads.showInFinder: "Show in Finder",
                 AXID.Downloads.remove: "Remove from list", AXID.Downloads.open: "Open", AXID.Downloads.retry: "Retry",
                 AXID.Downloads.review: "Review", AXID.Downloads.keep: "Keep", AXID.Downloads.discard: "Delete"]
    let buttons = shown.filter { $0 != AXID.Downloads.progress }
    for identifier in buttons {
      let button = try button(identifier, under: row)
      #expect(button.accessibilityLabel() == names[identifier])
      #expect(button.isAccessibilityEnabled())
      _ = button.accessibilityPerformPress()
    }
    let expected: [String: DownloadRowAction] = [
      AXID.Downloads.cancel: .cancel, AXID.Downloads.showInFinder: .showInFinder, AXID.Downloads.remove: .remove,
      AXID.Downloads.open: .open, AXID.Downloads.retry: .retry, AXID.Downloads.review: .review,
      AXID.Downloads.keep: .keep, AXID.Downloads.discard: .discard]
    #expect(actions == buttons.compactMap { expected[$0] })
  }

  @Test func aPrivatePagesButtonsAreListedAsButtonsThatPress() {
    let tab = TabID()
    let row = PrivatePageRowView(tab: tab)
    var pressed: [String] = []
    row.onClose = { _ in pressed.append("close") }
    row.onToggleMute = { _ in pressed.append("mute") }
    func show(_ title: String, _ audio: TabAudio) {
      row.apply(PrivatePageRowContent(tab: tab, title: title, url: nil, favicon: nil, isShown: true, audio: audio),
                favicon: nil)
    }
    show("Radio", .silent)
    #expect(children(of: row).map { $0.accessibilityLabel() } == ["Close Radio"], "no mute button without sound")
    show("Radio", .playing)
    #expect(children(of: row).map { $0.accessibilityLabel() } == ["Mute Radio", "Close Radio"])
    #expect(children(of: row).map { $0.accessibilityRole() } == [.button, .button])
    #expect(children(of: row).allSatisfy { $0.isAccessibilityElement() }, "the buttons, not views around them")
    #expect(listed(under: row).count == 2, "each button once")
    #expect(children(of: row).allSatisfy { $0.isAccessibilityEnabled() })
    for child in children(of: row) { _ = child.accessibilityPerformPress() }
    #expect(pressed == ["mute", "close"], "also while the close button is not drawn")
    show("News", .muted)
    #expect(children(of: row).map { $0.accessibilityLabel() } == ["Unmute News", "Close News"], "a new title and state")
  }

  @Test func theFolderPreviewsSearchFieldIsListedAsATextField() {
    let preview = FolderPreviewView(frame: .zero)
    let rows = ["One", "Two"].map { FolderPreviewRow(node: NodeID(), title: $0, favicon: NSImage()) }
    preview.show(title: "Folder", rows: rows, highlighted: nil, flavor: .light,
                 frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    #expect(children(of: preview).map { $0.accessibilityRole() } == [.textField, .button, .button])
    #expect(children(of: preview).map { $0.accessibilityLabel() } == ["Search folder", "One", "Two"])
    #expect(children(of: preview).first?.accessibilityIdentifier() == AXID.FolderPreview.search)
    preview.searchField.stringValue = "tw"
    preview.update(rows: [rows[1]], highlighted: 0)
    #expect(children(of: preview).first?.accessibilityValue() as? String == "tw")
    #expect(children(of: preview).map { $0.accessibilityLabel() } == ["Search folder", "Two"])
  }
}
