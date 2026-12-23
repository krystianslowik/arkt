import AppKit
import Testing
@testable import ShellUI

/// Buttons in containers that list their accessibility children themselves (#799). A client gets such a list as it is:
/// a button's view in it reads as an element of unknown role without a press, around the real button. The list must
/// hold the button itself, once, with its role, title, enabled state and press.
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
}
