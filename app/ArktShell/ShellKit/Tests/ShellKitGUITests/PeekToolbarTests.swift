import AppKit
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@_spi(Smoke) @testable import ShellUI

/// The Toolbar strip in the Peek card and Cmd-L on the Peek's address (#347, docs/design/peek.md, Layout and Keyboard).
/// Motion is stepped by hand and the Peek opens through `open(_:from:)`, so nothing waits on time.
@MainActor
final class PeekToolbarTests: XCTestCase {
  private static let mail = URL(string: "https://mail.example.com/inbox")!
  private static let atlas = URL(string: "https://atlas.example/lisbon")!
  private static let porto = URL(string: "https://atlas.example/porto")!

  @MainActor
  private final class Harness {
    let engine = InMemoryEngine()
    let setting = ToolbarSetting.ephemeral()
    let sidebar: ModelSidebarSource
    let controller: ShellWindowController
    let space: UUID
    let source: UUID
    var panes: [UUID] = []

    init(width: CGFloat = 1200, toolbar: Bool = true, split: Bool = false, reduceMotion: Bool = false) throws {
      var model = SidebarModel.Sidebar()
      space = model.addSpace(title: "Work")
      if split {
        let id = try model.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
        panes = try (0..<2).map {
          try model.addTab(url: URL(string: "https://notes.example/s\($0)")!, title: "S\($0)", in: .split(id))
        }
        source = panes[0]
      } else {
        source = try model.addTab(url: PeekToolbarTests.mail, title: "Mail", in: .pinned(space))
      }
      setting.isVisible = toolbar
      sidebar = ModelSidebarSource(sidebar: model, now: { Date(timeIntervalSinceReferenceDate: 800_000_000) })
      controller = ShellWindowController(engine: engine, sidebar: sidebar, toolbarSetting: setting)
      controller.window?.setFrame(NSRect(x: 0, y: 0, width: width, height: 800), display: false)
      controller.peek.reduceMotion = { reduceMotion }
      controller.peek.animator.drivesDisplayLink = false
      controller.peek.linkSettings = { PeekLinkSettings() }
      controller.peek.announce = { _, _ in }
      controller.peek.scheduleClosedToast = { _, _ in }
      controller.activate(node: source)
      layout()
    }

    var peek: PeekController { controller.peek }
    var bar: CommandBarController { controller.commandBar }
    func layout() { controller.window?.contentView?.layoutSubtreeIfNeeded() }
    func settle() { peek.animator.settleNow() }
    func url(_ tab: TabID) -> URL? { engine.snapshot(of: tab)?.url }

    /// Opens a Peek over the source and returns its tab, its card and the source's tab.
    func open(settled: Bool = true) throws -> (tab: TabID, card: PeekCardView, source: TabID) {
      let sourceTab = try XCTUnwrap(controller.engineTab(of: source))
      peek.open(PeekToolbarTests.atlas, from: sourceTab)
      if settled { settle() }
      layout()
      return (try XCTUnwrap(peek.session).tab, try XCTUnwrap(peek.overlay).card, sourceTab)
    }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  /// `view`'s distance from the card's top edge, and its height.
  private func span(_ view: NSView, in card: PeekCardView) -> [CGFloat] {
    let frame = card.convert(view.bounds, from: view)
    return [frame.minY, frame.height]
  }

  // MARK: The strip

  /// 32 pt plus the hairline at the top of the card; the page fills the rest and never lies under the strip.
  func testThePeekHasTheToolbarAboveItsPageWhileTheToolbarIsOn() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open()
    XCTAssertFalse(card.toolbar.isHidden)
    XCTAssertEqual(span(card.toolbar, in: card), [0, 33])
    XCTAssertEqual(card.toolbar.frame.width, card.bounds.width)
    XCTAssertEqual(span(try XCTUnwrap(card.page), in: card), [33, card.bounds.height - 33])
    XCTAssertEqual(card.toolbar.urlBar.url, Self.atlas)
    XCTAssertEqual(harness.controller.rootView.card.toolbar.urlBar.url, Self.mail, "the source keeps its own address")
  }

  func testThePeekHasNoToolbarWhileTheToolbarIsOff() throws {
    let harness = try Harness(toolbar: false)
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open()
    XCTAssertTrue(card.toolbar.isHidden)
    XCTAssertEqual(span(try XCTUnwrap(card.page), in: card), [0, card.bounds.height])
    XCTAssertEqual(harness.controller.urlBar.url, Self.atlas, "the sidebar's bar shows the Peek")
  }

  /// Cmd-Shift-D and Show Full URL act on an open Peek at once, also from the strip's own menu.
  func testTheSettingChangesAnOpenPeek() throws {
    let harness = try Harness(toolbar: false)
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open()
    harness.controller.toggleToolbar(nil)
    XCTAssertFalse(card.toolbar.isHidden)
    XCTAssertEqual(span(try XCTUnwrap(card.page), in: card), [33, card.bounds.height - 33])
    XCTAssertEqual(card.toolbar.urlBar.style, harness.setting.showsFullURL ? .full : .host)
    harness.setting.showsFullURL.toggle()
    XCTAssertEqual(card.toolbar.urlBar.style, harness.setting.showsFullURL ? .full : .host)

    XCTAssertEqual(card.toolbar.urlBar.contextMenu().items.map(\.title), [ToolbarSetting.menuTitle(isVisible: true)])
    card.toolbar.urlBar.onToggleToolbar?()
    XCTAssertTrue(card.toolbar.isHidden)
    XCTAssertEqual(span(try XCTUnwrap(card.page), in: card), [0, card.bounds.height])
  }

  /// Back, Forward and Reload act on the Peek's page, never on the source, and follow its history.
  func testTheButtonsActOnThePeeksPage() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (tab, card, source) = try harness.open()
    XCTAssertFalse(card.toolbar.backButton.isEnabled)
    harness.engine.navigate(tab, to: Self.porto)
    XCTAssertEqual(card.toolbar.urlBar.url, Self.porto)
    XCTAssertTrue(card.toolbar.backButton.isEnabled)
    XCTAssertFalse(harness.controller.rootView.card.toolbar.backButton.isEnabled, "the source has no history")

    card.toolbar.backButton.performClick(nil)
    XCTAssertEqual(harness.url(tab), Self.atlas)
    XCTAssertEqual(card.toolbar.urlBar.url, Self.atlas)
    XCTAssertTrue(card.toolbar.forwardButton.isEnabled)
    card.toolbar.forwardButton.performClick(nil)
    XCTAssertEqual(harness.url(tab), Self.porto)
    XCTAssertEqual(harness.url(source), Self.mail)
    XCTAssertEqual(card.toolbar.backHistoryMenu()?.items.count, 1)
  }

  /// A Peek that comes back with its source has the strip as the setting is now, on the page it shows now.
  func testARestoredPeekHasTheToolbarOfNow() throws {
    let harness = try Harness(toolbar: false)
    defer { harness.controller.close() }
    let (tab, _, _) = try harness.open()
    let other = try harness.sidebar.addTab(url: Self.mail, title: "Other", in: .today(harness.space), at: nil)
    harness.controller.activate(node: other)
    XCTAssertNil(harness.peek.overlay, "fixture: hidden")
    harness.controller.toggleToolbar(nil)
    harness.engine.navigate(tab, to: Self.porto)
    harness.controller.activate(node: harness.source)
    let card = try XCTUnwrap(harness.peek.overlay).card
    XCTAssertFalse(card.toolbar.isHidden)
    XCTAssertEqual(card.toolbar.urlBar.url, Self.porto)
    XCTAssertTrue(card.toolbar.backButton.isEnabled)
  }

  /// In a narrow window the controls sit on the page, below the strip, not on its address.
  func testTheControlsOfANarrowPeekSitBelowTheToolbar() throws {
    let harness = try Harness(width: 760)
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    XCTAssertEqual(overlay.geometry?.controlsInside, true, "fixture: \(overlay.bounds)")
    XCTAssertEqual(overlay.controlsView.frame.minY, card.frame.minY + 33 + 12)
    harness.controller.toggleToolbar(nil)
    XCTAssertEqual(overlay.controlsView.frame.minY, card.frame.minY + 12)
  }

  /// Open as Tab: the strip and the page stay where they are while the mask grows (Motion: sizes change through it).
  func testTheToolbarAndThePageStayInPlaceWhileThePeekExpands() throws {
    for toolbar in [true, false] {
      let harness = try Harness(toolbar: toolbar)
      defer { harness.controller.close() }
      let (tab, card, _) = try harness.open()
      let overlay = try XCTUnwrap(harness.peek.overlay)
      let page = try XCTUnwrap(card.page)
      let views: [NSView] = toolbar ? [page, card.toolbar] : [page]
      let before = views.map { overlay.convert($0.bounds, from: $0) }
      harness.peek.openAsTab()
      XCTAssertEqual(harness.peek.session?.phase, .expanding)
      harness.layout()
      XCTAssertEqual(views.map { overlay.convert($0.bounds, from: $0) }, before, "toolbar \(toolbar)")
      harness.settle()
      XCTAssertEqual(harness.controller.currentTab, tab)
      XCTAssertEqual(harness.controller.rootView.card.toolbar.urlBar.url, Self.atlas)
    }
  }

  /// Reduce Motion: the strip is part of the card and only fades with it.
  func testReduceMotionFadesTheToolbarWithTheCard() throws {
    let harness = try Harness(reduceMotion: true)
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open(settled: false)
    let overlay = try XCTUnwrap(harness.peek.overlay)
    XCTAssertEqual(overlay.scene[.cardScale], 1)
    XCTAssertEqual(overlay.scene[.cardY], 0)
    XCTAssertEqual(card.toolbar.alphaValue, 1)
    XCTAssertNil(card.toolbar.layer?.animationKeys())
    XCTAssertEqual(span(card.toolbar, in: card), [0, 33])
  }

  /// A crashed page's view covers the page only, so Reload and the address stay in reach.
  func testTheCrashedTabViewLeavesTheToolbarFree() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open()
    let view = NSView()
    card.setPageOverlay(view)
    XCTAssertEqual(span(view, in: card), [33, card.bounds.height - 33])
  }

  // MARK: The source's address

  /// The grabber sits on the source's address, so the address is not drawn while the Peek is open. It keeps its text
  /// and its value, and is back after every way out.
  func testTheSourcesAddressIsNotDrawnUnderThePeek() throws {
    let ways: [(String, @MainActor (Harness) throws -> Void)] = [
      ("close", { $0.peek.close(.control) }), ("tab", { $0.peek.openAsTab() }),
      ("split", { $0.peek.addToSplitView() }),
      ("another tab", {
        let other = try $0.sidebar.addTab(url: Self.porto, title: "Other", in: .today($0.space), at: nil)
        $0.controller.activate(node: other)
      }),
    ]
    for (name, leave) in ways {
      let harness = try Harness()
      defer { harness.controller.close() }
      let bar = harness.controller.rootView.card.toolbar.urlBar
      let value = bar.accessibilityValue() as? String
      XCTAssertEqual(bar.alphaValue, 1)
      let (_, card, _) = try harness.open()
      XCTAssertEqual(bar.alphaValue, 0, name)
      XCTAssertEqual(card.toolbar.urlBar.alphaValue, 1, "the Peek's own address shows")
      XCTAssertEqual(bar.accessibilityValue() as? String, value)
      XCTAssertFalse(bar.isHidden)
      try leave(harness)
      harness.settle()
      XCTAssertNil(harness.peek.overlay, name)
      XCTAssertEqual(bar.alphaValue, 1, name)
      XCTAssertEqual(harness.controller.rootView.split.paneCards.filter { $0.toolbar.urlBar.alphaValue != 1 }.count, 0,
                     name)
    }
  }

  /// A drag takes the grabber away, so the address comes back with it, and goes again when the card springs back.
  func testTheSourcesAddressFollowsTheGrabberInADrag() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    _ = try harness.open()
    let handle = try XCTUnwrap(harness.peek.overlay).dragHandle
    let bar = harness.controller.rootView.card.toolbar.urlBar
    handle.onBegan?()
    handle.onChanged?(30)
    XCTAssertGreaterThan(bar.alphaValue, 0)
    XCTAssertLessThan(bar.alphaValue, 1)
    handle.onChanged?(80)
    XCTAssertEqual(bar.alphaValue, 1)
    handle.onEnded?(80, 0)
    harness.settle()
    XCTAssertEqual(bar.alphaValue, 0)
  }

  /// Over a wide pane only that pane's address goes; a window made narrow puts the Peek over both panes.
  func testOnlyTheAddressUnderThePeekGoesInASplit() throws {
    let harness = try Harness(width: 1720, split: true)
    defer { harness.controller.close() }
    _ = try harness.open()
    let bars = harness.controller.rootView.split.paneCards.map(\.toolbar.urlBar)
    XCTAssertEqual(bars.map(\.alphaValue), [0, 1])
    harness.controller.window?.setContentSize(NSSize(width: 1000, height: 800))
    harness.layout()
    XCTAssertEqual(bars.map(\.alphaValue), [0, 0])
    harness.peek.close(.control)
    harness.settle()
    XCTAssertEqual(bars.map(\.alphaValue), [1, 1])
  }

  // MARK: The loading line (#649)

  /// The source's line stays on its card, under the Peek's scrim and unannounced. The Peek's own page shows none: the
  /// design has it on content cards only.
  func testTheLoadingLineStaysOnTheSourcesCard() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let loading = harness.controller.pageLoading
    var time = 0.0, timers: [@MainActor () -> Void] = [], said: [String] = []
    loading.now = { time }
    loading.schedule = { _, fire in
      timers.append(fire)
      return {}
    }
    loading.announce = { said.append($0) }
    let source = try XCTUnwrap(harness.controller.engineTab(of: harness.source))
    harness.engine.finishLoad(source, title: "Mail")
    time = 5
    for fire in timers { fire() }
    timers = []
    said = []
    let (tab, card, _) = try harness.open()
    let sourceCard = harness.controller.rootView.card
    time = 10
    for fire in timers { fire() }
    XCTAssertEqual(harness.engine.snapshot(of: tab)?.isLoading, true, "fixture: the Peek's page loads")
    XCTAssertNotEqual(sourceCard.loadingEdge?.isShown, true)
    XCTAssertFalse(card.surface.subviews.contains { $0 is LoadingEdgeView })

    timers = []
    harness.engine.reload(source)
    time = 20
    for fire in timers { fire() }
    XCTAssertEqual(sourceCard.loadingEdge?.isShown, true)
    XCTAssertEqual(said, [], "the source is out of VoiceOver's reach")
    let order = harness.controller.rootView.subviews
    XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: sourceCard)),
                      try XCTUnwrap(order.firstIndex(of: try XCTUnwrap(harness.peek.overlay))))
  }

  // MARK: Split View

  /// Over a wide pane the strip belongs to the Peek; both panes keep their own address.
  func testAPeekOverASplitPaneHasItsOwnToolbar() throws {
    let harness = try Harness(width: 1720, split: true)
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open()
    let cards = harness.controller.rootView.split.paneCards
    XCTAssertEqual(try XCTUnwrap(harness.peek.overlay).scrim.frame.width, cards[0].frame.width, "fixture: one pane")
    XCTAssertEqual(card.toolbar.urlBar.url, Self.atlas)
    XCTAssertEqual(cards.map(\.toolbar.urlBar.url?.lastPathComponent), ["s0", "s1"])
  }

  /// VoiceOver presses the other pane's address: that pane is meant, so the Peek closes, as for a click there.
  func testTheOtherPanesAddressClosesThePeek() throws {
    let harness = try Harness(width: 1720, split: true)
    defer { harness.controller.close() }
    _ = try harness.open()
    let other = harness.controller.rootView.split.paneCards[1].toolbar.urlBar
    XCTAssertTrue(other.accessibilityPerformPress())
    XCTAssertNotEqual(harness.peek.session?.phase, .open)
    XCTAssertEqual(harness.bar.mode, .currentTab(URL(string: "https://notes.example/s1")))
    harness.bar.hide()
  }

  // MARK: Cmd-L

  /// Cmd-L, or a press on the strip's address, shows the Peek's address; Return navigates the Peek, not the source.
  func testCommandLNavigatesThePeek() throws {
    for toolbar in [true, false] {
      let harness = try Harness(toolbar: toolbar)
      defer { harness.controller.close() }
      let (tab, card, source) = try harness.open()
      if toolbar { card.toolbar.urlBar.onPress?() } else { harness.controller.openLocation(nil) }
      XCTAssertEqual(harness.bar.mode, .currentTab(Self.atlas))
      harness.bar.setQueryForTesting("atlas.example/porto")
      harness.bar.commit()
      XCTAssertEqual(harness.url(tab), Self.porto)
      XCTAssertEqual(harness.url(source), Self.mail)
      XCTAssertEqual(harness.peek.session?.tab, tab, "the Peek stays open")
      XCTAssertEqual(harness.controller.urlBar.url, Self.porto)
    }
  }

  /// KB-004: Return on the untouched address reloads the Peek.
  func testReturnOnTheUntouchedAddressReloadsThePeek() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (tab, _, source) = try harness.open()
    for id in [tab, source] { harness.engine.finishLoad(id, title: "Loaded") }
    var reloaded: [TabID] = []
    let observation = harness.engine.observe(window: try XCTUnwrap(harness.controller.engineWindow)) { event in
      if case .loadingChanged(let id, true) = event { reloaded.append(id) }
    }
    harness.controller.openLocation(nil)
    harness.bar.commit()
    observation.cancel()
    XCTAssertTrue(reloaded.contains(tab))
    XCTAssertFalse(reloaded.contains(source))
  }

  /// The Peek is gone before Return (its page closed itself): the address opens in a new tab and the source stays.
  func testAnAddressForAPeekThatWentOpensInANewTab() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (tab, _, source) = try harness.open()
    harness.controller.openLocation(nil)
    harness.bar.setQueryForTesting("atlas.example/porto")
    harness.engine.closeTab(tab, mode: .skipUnloadHandlers)
    XCTAssertNil(harness.peek.session, "fixture: gone")
    harness.bar.commit()
    XCTAssertEqual(harness.url(source), Self.mail)
    XCTAssertEqual(harness.controller.currentTab.flatMap(harness.url), Self.porto)
    XCTAssertEqual(harness.sidebar.children(of: .today(harness.space)).count, 1)
  }

  /// Cmd-L on the source, then a Peek opens over it: the address was typed for the source, which takes it.
  func testAnAddressForTheSourceNeverGoesToAPeekThatOpenedLater() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    harness.controller.openLocation(nil)
    harness.bar.setQueryForTesting("atlas.example/porto")
    let (tab, _, source) = try harness.open()
    harness.bar.commit()
    XCTAssertEqual(harness.url(tab), Self.atlas)
    XCTAssertEqual(harness.url(source), Self.porto)
  }

  /// Cmd-L on a Peek, then another Peek takes its place, or it hides with its source: the address opens in a new tab;
  /// neither the other Peek nor the tab shown now takes it.
  func testAnAddressForAPeekNeverGoesToAnotherPage() throws {
    for replaced in [true, false] {
      let harness = try Harness()
      defer { harness.controller.close() }
      let (tab, _, source) = try harness.open()
      harness.controller.openLocation(nil)
      harness.bar.setQueryForTesting("atlas.example/porto")
      let shown: TabID
      if replaced {
        harness.peek.teardown(closingTab: true)
        shown = try harness.open().tab
        XCTAssertNotEqual(shown, tab, "fixture: another Peek")
      } else {
        let other = try harness.sidebar.addTab(url: Self.mail, title: "Other", in: .today(harness.space), at: nil)
        harness.controller.activate(node: other)
        shown = try XCTUnwrap(harness.controller.engineTab(of: other))
        XCTAssertNotNil(harness.peek.hiddenPeeks[source], "fixture: hidden")
      }
      let before = harness.url(shown)
      harness.controller.commandBar.onOpen?(Self.porto, .currentTab)
      XCTAssertEqual(harness.url(shown), before, "replaced \(replaced)")
      XCTAssertEqual(harness.url(source), Self.mail)
      XCTAssertEqual(harness.controller.currentTab.flatMap(harness.url), Self.porto)
      harness.bar.hide()
    }
  }

  /// A Blank or Incognito window opens addresses its own way: a Peek there still takes its own address, and one whose
  /// Peek went makes a new private page. Nothing reaches the shared sidebar.
  func testCommandLNavigatesThePeekInAPrivateWindow() throws {
    for incognito in [true, false] {
      let harness = try Harness()
      defer { harness.controller.close() }
      if incognito { harness.controller.makeIncognito() } else { harness.controller.makeBlank() }
      harness.controller.openPrivately(Self.mail, inNewPage: true)
      let source = try XCTUnwrap(harness.controller.currentTab)
      harness.peek.open(Self.atlas, from: source)
      harness.settle()
      let tab = try XCTUnwrap(harness.peek.session).tab
      harness.controller.openLocation(nil)
      XCTAssertEqual(harness.bar.mode, .currentTab(Self.atlas))
      harness.bar.setQueryForTesting("atlas.example/porto")
      harness.bar.commit()
      XCTAssertEqual(harness.url(tab), Self.porto, "incognito \(incognito)")
      XCTAssertEqual(harness.url(source), Self.mail)

      harness.controller.openLocation(nil)
      harness.bar.setQueryForTesting("atlas.example/lisbon")
      harness.engine.closeTab(tab, mode: .skipUnloadHandlers)
      harness.bar.commit()
      XCTAssertEqual(harness.url(source), Self.mail)
      XCTAssertEqual(harness.controller.currentTab.flatMap(harness.url), Self.atlas)
      XCTAssertEqual(harness.sidebar.children(of: .today(harness.space)).count, 0)
    }
  }

  // MARK: Private windows

  /// A private window with a Peek over its second page, whose Peek has a history.
  private func openPrivatePeek(_ harness: Harness) throws -> (first: TabID, source: TabID, peek: TabID) {
    harness.controller.makeIncognito()
    harness.controller.openPrivately(Self.mail, inNewPage: true)
    let first = try XCTUnwrap(harness.controller.currentTab)
    harness.controller.openPrivately(Self.mail, inNewPage: true)
    let source = try XCTUnwrap(harness.controller.currentTab)
    harness.peek.open(Self.atlas, from: source)
    harness.settle()
    let tab = try XCTUnwrap(harness.peek.session).tab
    harness.engine.navigate(tab, to: Self.porto)
    return (first, source, tab)
  }

  private func activeTab(_ harness: Harness) throws -> TabID? {
    harness.engine.activeTab(in: try XCTUnwrap(harness.controller.engineWindow))
  }

  /// Cmd-click on the strip's Back: the page opens behind, and the Peek's page stays the engine's active tab.
  func testBackInANewTabKeepsAPrivatePeekActive() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (_, _, tab) = try openPrivatePeek(harness)
    let pages = harness.controller.privatePageOrder.pages.count
    try XCTUnwrap(harness.peek.overlay).card.toolbar.onBackInNewTab?()
    XCTAssertEqual(harness.controller.privatePageOrder.pages.count, pages + 1)
    XCTAssertEqual(harness.peek.session?.tab, tab)
    XCTAssertEqual(try activeTab(harness), tab)
    XCTAssertEqual(harness.sidebar.children(of: .today(harness.space)).count, 0)
  }

  /// Another private page hides the Peek with its page, as another tab does; both come back, the Peek active.
  func testAPrivatePeekHidesAndComesBackWithItsPage() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (first, source, tab) = try openPrivatePeek(harness)
    harness.controller.selectPrivatePage(first)
    XCTAssertNil(harness.peek.session)
    XCTAssertEqual(harness.peek.hiddenPeeks[source]?.tab, tab)
    XCTAssertEqual(try activeTab(harness), first)
    harness.controller.selectPrivatePage(source)
    harness.settle()
    XCTAssertEqual(harness.peek.session?.tab, tab)
    XCTAssertEqual(try activeTab(harness), tab)
    XCTAssertEqual(harness.url(tab), Self.porto)
  }

  /// A private page that closes takes its open Peek with it, and the page shown next brings its own Peek back.
  func testAClosedPrivatePageTakesItsPeekWithIt() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (first, source, tab) = try openPrivatePeek(harness)
    harness.controller.selectPrivatePage(first)
    harness.peek.open(Self.atlas, from: first)
    harness.settle()
    let other = try XCTUnwrap(harness.peek.session).tab
    XCTAssertTrue(harness.controller.closePrivatePage(first))
    harness.settle()
    XCTAssertNil(harness.url(other), "closed with its page")
    XCTAssertEqual(harness.controller.currentTab, source)
    XCTAssertEqual(harness.peek.session?.tab, tab)
    XCTAssertEqual(try activeTab(harness), tab)
  }

  // MARK: After the Peek

  /// After the Peek is closed, Cmd-L is the source's again.
  func testCommandLAfterTheCloseIsTheSources() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (_, _, source) = try harness.open()
    harness.controller.openLocation(nil)
    harness.bar.hide()
    harness.peek.close(.keyboard)
    harness.controller.openLocation(nil)
    XCTAssertEqual(harness.bar.mode, .currentTab(Self.mail), "also while the close runs")
    harness.settle()
    harness.bar.setQueryForTesting("atlas.example/porto")
    harness.bar.commit()
    XCTAssertEqual(harness.url(source), Self.porto)
  }

  // MARK: Keyboard and VoiceOver

  /// Tab goes page, controls, Toolbar and back to the page; the loop follows the setting.
  func testTheKeyboardLoopHasTheToolbar() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    let page = try XCTUnwrap(card.page), bar = card.toolbar
    func loop() -> [NSView] {
      var views: [NSView] = [page]
      while let next = views.last?.nextKeyView, next !== page, views.count < 20 { views.append(next) }
      return views
    }
    let controls: [NSView] = [page, overlay.closeButton, overlay.expandButton, overlay.splitButton]
    XCTAssertEqual(loop(), controls + [bar.backButton, bar.forwardButton, bar.reloadButton])
    harness.controller.toggleToolbar(nil)
    XCTAssertEqual(loop(), controls)
    harness.controller.toggleToolbar(nil)
    XCTAssertEqual(loop().count, 7)
  }

  /// The Toolbar goes while one of its buttons has the focus: the focus stays in the Peek, on a view that shows.
  func testTheFocusLeavesTheToolbarWithIt() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open()
    let window = try XCTUnwrap(harness.controller.window)
    XCTAssertTrue(window.makeFirstResponder(card.toolbar.reloadButton), "fixture")
    harness.controller.toggleToolbar(nil)
    let focused = try XCTUnwrap(window.firstResponder as? NSView)
    XCTAssertFalse(focused.isHiddenOrHasHiddenAncestor)
    XCTAssertTrue(focused.isDescendant(of: try XCTUnwrap(harness.peek.overlay)), "\(focused)")
  }

  /// The strip is a toolbar inside the Peek's dialog group, with the address as its value.
  func testVoiceOverFindsTheToolbarInThePeek() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (_, card, _) = try harness.open()
    XCTAssertEqual(card.toolbar.accessibilityRole(), .toolbar)
    XCTAssertEqual(card.toolbar.accessibilityLabel(), "Toolbar")
    XCTAssertEqual(card.toolbar.accessibilityIdentifier(), AXID.Peek.toolbar)
    let children = try XCTUnwrap(card.accessibilityChildren()).compactMap { $0 as? NSView }
    XCTAssertTrue(children.contains(card.toolbar))
    XCTAssertEqual(card.toolbar.urlBar.accessibilityValue() as? String, card.toolbar.urlBar.displayedText)
    XCTAssertTrue(harness.controller.rootView.card.isAccessibilityHidden(), "the source's Toolbar is out of reach")
  }

  /// The Peek's chrome follows a change of the Space's theme while it is open.
  func testAnOpenPeekFollowsTheThemesFlavor() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    _ = try harness.open()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    for (color, flavor) in [(UInt32(0x101010), ThemeFlavor.dark), (0xFAFAFA, .light), (0x101010, .dark)] {
      harness.sidebar.setTheme(harness.space, to: SpaceThemeInfo(baseColors: [.srgb(hex: color)],
                                                                 isDark: flavor == .dark))
      XCTAssertEqual(harness.controller.toasts.view?.flavor, flavor, "fixture")
      XCTAssertEqual(overlay.flavor, flavor)
    }
  }
}
