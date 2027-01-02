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

  /// The source's line stays on its card, under the Peek's scrim and unannounced. The Peek's own page has its line on
  /// the Peek's card (#1173).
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
    XCTAssertEqual(card.loadingEdge?.isShown, true)
    XCTAssertEqual(said, ["Loading"], "the Peek's own line")
    said = []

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

  /// A web search typed for a Peek is told from an address there too (#819), in a normal and in a private window.
  func testASearchForAPeekIsToldFromAnAddress() throws {
    for incognito in [false, true] {
      let harness = try Harness()
      defer { harness.controller.close() }
      if incognito { harness.controller.makeIncognito() }
      harness.controller.open(Self.mail, inNewTab: true)
      let source = try XCTUnwrap(harness.controller.currentTab)
      harness.peek.open(Self.atlas, from: source)
      harness.settle()
      let tab = try XCTUnwrap(harness.peek.session).tab
      for text in ["tide tables", "atlas.example/porto"] {
        harness.controller.openLocation(nil)
        harness.bar.setQueryForTesting(text)
        harness.bar.commit()
      }
      XCTAssertEqual(harness.engine.addressBarNavigations.map(\.tab), [tab, tab], "incognito \(incognito)")
      XCTAssertEqual(harness.engine.addressBarNavigations.map(\.isSearch), [true, false], "incognito \(incognito)")
    }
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

  /// Cmd-T, the command bar's split pane and Paste and Go with a Peek open: a new private page on top, as a normal
  /// window opens a new tab. The page under the Peek stays, and the Peek hides with it.
  func testANewAddressOverAPrivatePeekOpensANewPage() throws {
    let link = URL(string: "https://atlas.example/faro")!
    let ways: [(String, @MainActor (ShellWindowController) throws -> Void)] = [
      ("Cmd-T", {
        $0.newTab(nil)
        $0.commandBar.setQueryForTesting("atlas.example/faro")
        $0.commandBar.commit()
      }),
      ("split pane", { $0.commandBar.onOpen?(link, .newSplitPane) }),
      ("Paste and Go", { try XCTUnwrap($0.sidebarController.onPasteAndGo)(link) }),
    ]
    for (name, open) in ways {
      let harness = try Harness()
      defer { harness.controller.close() }
      let (_, source, tab) = try openPrivatePeek(harness)
      let pages = harness.controller.privatePageOrder.pages
      try open(harness.controller)
      XCTAssertEqual(harness.url(source), Self.mail, "\(name): the page under the Peek stays")
      XCTAssertEqual(harness.url(tab), Self.porto, name)
      let shown = try XCTUnwrap(harness.controller.currentTab)
      XCTAssertEqual(harness.url(shown), link, name)
      XCTAssertEqual(harness.controller.privatePageOrder.pages, pages + [shown], name)
      XCTAssertEqual(try activeTab(harness), shown, name)
      XCTAssertNil(harness.peek.session, name)
      XCTAssertEqual(harness.peek.hiddenPeeks[source]?.tab, tab, "\(name): the Peek hides with its page")
      XCTAssertEqual(harness.sidebar.children(of: .today(harness.space)).count, 0, name)
    }
  }

  /// Cmd-L for the private page, then its Peek opens before Return: the address does not load unseen under the Peek.
  func testAPeekThatOpensBeforeReturnDoesNotHideTheNewAddress() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    harness.controller.makeIncognito()
    harness.controller.openPrivately(Self.mail, inNewPage: true)
    let source = try XCTUnwrap(harness.controller.currentTab)
    harness.controller.openLocation(nil)
    harness.peek.open(Self.atlas, from: source)
    harness.settle()
    harness.bar.setQueryForTesting("atlas.example/porto")
    harness.bar.commit()
    XCTAssertEqual(harness.url(source), Self.mail)
    XCTAssertEqual(harness.controller.currentTab.flatMap(harness.url), Self.porto)
    XCTAssertNil(harness.peek.session)
  }

  /// At the cap no page opens, and the toast says why: the Peek and the page under it stay as they are.
  func testANewAddressOverAPrivatePeekAtTheCapChangesNothing() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (_, source, tab) = try openPrivatePeek(harness)
    while !harness.controller.privatePageOrder.isFull { harness.controller.openPrivatelyInBackground(Self.mail) }
    harness.controller.commandBar.onOpen?(Self.atlas, .newTab)
    XCTAssertEqual(harness.url(source), Self.mail)
    XCTAssertEqual(harness.url(tab), Self.porto)
    XCTAssertEqual(harness.peek.session?.tab, tab)
    XCTAssertNotNil(harness.controller.toasts.current)
  }

  /// Without a Peek in front, also while one closes, a new address loads in the shown private page, as before.
  func testANewAddressAfterAPrivatePeekLoadsInTheShownPage() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let (_, source, _) = try openPrivatePeek(harness)
    let pages = harness.controller.privatePageOrder.pages
    harness.peek.close(.keyboard)
    XCTAssertTrue(harness.peek.isClosing, "fixture")
    harness.controller.commandBar.onOpen?(Self.porto, .newTab)
    XCTAssertEqual(harness.url(source), Self.porto)
    harness.settle()
    harness.controller.sidebarController.onPasteAndGo?(Self.atlas)
    XCTAssertEqual(harness.url(source), Self.atlas)
    XCTAssertEqual(harness.controller.privatePageOrder.pages, pages)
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

  // MARK: Find and zoom

  private static func words(_ count: Int) -> URL { InMemoryEngine.findPageURL(occurrences: count, link: atlas) }

  /// Cmd-F, then "nee" searched at once.
  private func find(_ harness: Harness) {
    XCTAssertTrue(harness.controller.engineHost.perform(.find, disposition: .currentTab))
    harness.controller.findBar.setText("nee")
    harness.controller.findBar.step(forward: true)
    harness.layout()
  }

  /// `view`'s distance from the top and trailing edges of the Peek's page.
  private func corner(_ view: NSView, in card: PeekCardView) throws -> [CGFloat] {
    let page = try XCTUnwrap(card.page)
    let area = card.convert(page.bounds, from: page), frame = card.convert(view.bounds, from: view)
    return [frame.minY - area.minY, area.maxX - frame.maxX]
  }

  /// A normal, a Blank and an Incognito window, each with a page of 3 matches under a Peek with 5.
  private func eachWindowWithAPeek(
    _ check: @MainActor (Harness, TabID, TabID, PeekCardView, String) throws -> Void
  ) throws {
    for kind in ["normal", "blank", "incognito"] {
      let harness = try Harness()
      defer { harness.controller.close() }
      if kind == "blank" { harness.controller.makeBlank() }
      if kind == "incognito" { harness.controller.makeIncognito() }
      if kind != "normal" { harness.controller.openPrivately(Self.words(3), inNewPage: true) }
      let source = try XCTUnwrap(harness.controller.currentTab)
      if kind == "normal" { harness.engine.navigate(source, to: Self.words(3)) }
      harness.peek.open(Self.words(5), from: source)
      harness.settle()
      harness.layout()
      let card = try XCTUnwrap(harness.peek.overlay).card
      try check(harness, source, try XCTUnwrap(harness.peek.session).tab, card, kind)
    }
  }

  /// Cmd-F, Find Next, Find Previous and Esc act on the Peek's page, with the bar in its corner.
  func testFindActsOnThePeeksPage() throws {
    try eachWindowWithAPeek { harness, source, tab, card, kind in
      find(harness)
      let bar = try XCTUnwrap(card.findBarView, kind)
      XCTAssertNil(harness.controller.rootView.card.findBarView, kind)
      XCTAssertFalse(bar.isHidden, kind)
      XCTAssertEqual(bar.countLabel.stringValue, "1 of 5", kind)
      XCTAssertEqual(try corner(bar, in: card), [12, 12], kind)
      let host = harness.controller.engineHost
      XCTAssertTrue(host.perform(.findNext, disposition: .currentTab))
      XCTAssertEqual(bar.countLabel.stringValue, "2 of 5", kind)
      XCTAssertTrue(host.perform(.findPrevious, disposition: .currentTab))
      XCTAssertEqual(bar.countLabel.stringValue, "1 of 5", kind)

      let window = try XCTUnwrap(harness.controller.window)
      XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: bar) == true, "\(kind): the field")
      let field = try XCTUnwrap(window.firstResponder as? NSTextView)
      field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
      XCTAssertTrue(bar.isHidden, kind)
      XCTAssertEqual(harness.peek.session?.phase, .open, "\(kind): Esc closes the bar, not the Peek")
      XCTAssertTrue(window.firstResponder === harness.engine.contentView(for: tab), "\(kind): the keys")
      XCTAssertEqual(try harness.engine.selectedText(tab), "nee", kind)
      XCTAssertEqual(try harness.engine.selectedText(source), "", "\(kind): the page under the Peek was not searched")
    }
  }

  /// The source's own search hides under the Peek and comes back with its page, as soon as the Peek starts to close.
  func testEachPageKeepsItsSearchAcrossThePeek() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let source = try XCTUnwrap(harness.controller.currentTab)
    harness.engine.navigate(source, to: Self.words(3))
    find(harness)
    let bar = try XCTUnwrap(harness.controller.rootView.card.findBarView)
    harness.peek.open(Self.words(5), from: source)
    XCTAssertTrue(bar.isHidden)
    harness.settle()
    find(harness)
    XCTAssertEqual(bar.countLabel.stringValue, "1 of 5")
    harness.peek.close(.keyboard)
    XCTAssertTrue(harness.controller.rootView.card.findBarView === bar)
    XCTAssertFalse(bar.isHidden)
    XCTAssertEqual(bar.countLabel.stringValue, "1 of 3")
    XCTAssertTrue(harness.peek.reverseClose())
    XCTAssertEqual(bar.countLabel.stringValue, "1 of 5")
    XCTAssertEqual(try corner(bar, in: try XCTUnwrap(harness.peek.overlay).card), [12, 12], "placed at once")
    harness.peek.close(.keyboard)
    harness.settle()
    XCTAssertTrue(bar.superview === harness.controller.rootView.card)
    XCTAssertEqual(bar.countLabel.stringValue, "1 of 3")
  }

  /// A Peek that becomes a tab or a pane, or hides and comes back, keeps its open search.
  func testAPeeksSearchGoesWhereItsPageGoes() throws {
    for way in ["tab", "pane", "hidden"] {
      let harness = try Harness()
      defer { harness.controller.close() }
      let source = try XCTUnwrap(harness.controller.currentTab)
      harness.peek.open(Self.words(5), from: source)
      harness.settle()
      find(harness)
      let bar = try XCTUnwrap(harness.peek.overlay?.card.findBarView, way)
      let root = harness.controller.rootView
      switch way {
      case "tab":
        harness.peek.openAsTab()
        harness.settle()
        XCTAssertTrue(root.card.findBarView === bar)
      case "pane":
        harness.peek.addToSplitView()
        harness.settle()
        XCTAssertTrue(root.split.paneCards.last?.findBarView === bar)
      default:
        let other = try harness.sidebar.addTab(url: Self.porto, title: "", in: .today(harness.space), at: 0)
        harness.controller.activate(node: other)
        XCTAssertTrue(bar.isHidden)
        XCTAssertTrue(root.card.findBarView === bar)
        harness.controller.activate(node: harness.source)
        harness.settle()
        XCTAssertTrue(harness.peek.overlay?.card.findBarView === bar)
      }
      harness.layout()
      XCTAssertNil(way == "hidden" ? nil : harness.peek.session, way)
      XCTAssertFalse(bar.isHidden, way)
      XCTAssertEqual(bar.field.stringValue, "nee", way)
      XCTAssertEqual(bar.countLabel.stringValue, "1 of 5", way)
    }
  }

  /// Cmd-+, Cmd-- and Cmd-0 go to the engine, which zooms its active tab: that is the Peek's page while a Peek is
  /// open, also after it was hidden and came back, and the page under it once the Peek has closed.
  func testTheZoomKeysReachTheEngineWithThePeekActive() throws {
    try eachWindowWithAPeek { harness, source, tab, _, kind in
      let window = try XCTUnwrap(harness.controller.window as? ShellWindow)
      let commands = [EngineCommand.zoomIn, .zoomOut, .zoomReset]
      @MainActor func press(expecting active: TabID, _ when: String) throws {
        let before = harness.engine.executedCommands.count
        for command in commands {
          let item = NSMenuItem(title: "", action: #selector(ShellWindow.commandDispatch(_:)), keyEquivalent: "")
          item.tag = command.rawValue
          window.commandDispatch(item)
          XCTAssertEqual(try activeTab(harness), active, "\(kind), \(when)")
        }
        let sent = harness.engine.executedCommands.dropFirst(before)
        XCTAssertEqual(sent.map(\.command), commands, "\(kind), \(when)")
        XCTAssertTrue(sent.allSatisfy { $0.window == harness.controller.engineWindow }, kind)
      }
      try press(expecting: tab, "open")
      if kind == "normal" {
        let other = try harness.sidebar.addTab(url: Self.porto, title: "", in: .today(harness.space), at: 0)
        harness.controller.activate(node: other)
        harness.controller.activate(node: harness.source)
      } else {
        harness.controller.openPrivately(Self.porto, inNewPage: true)
        harness.controller.selectPrivatePage(source)
      }
      XCTAssertEqual(harness.peek.session?.tab, tab, "\(kind): came back")
      try press(expecting: tab, "back")
      harness.settle()
      harness.peek.close(.keyboard)
      harness.settle()
      XCTAssertEqual(harness.controller.currentTab, source, "\(kind): the window stays on the page under the Peek")
      try press(expecting: source, "closed")
    }
  }

  /// Add to Split View with a search in both pages: the new pane keeps the Peek's, the source's pane its own.
  func testBothSearchesStayWhenThePeekBecomesAPane() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    let source = try XCTUnwrap(harness.controller.currentTab)
    harness.engine.navigate(source, to: Self.words(3))
    let findBar = harness.controller.findBar
    XCTAssertTrue(harness.controller.engineHost.perform(.find, disposition: .currentTab))
    findBar.setText("needle")
    findBar.step(forward: true)
    harness.peek.open(Self.words(5), from: source)
    harness.settle()
    let tab = try XCTUnwrap(harness.peek.session).tab
    find(harness)
    harness.peek.addToSplitView()
    harness.settle()
    XCTAssertEqual(findBar.visibleTab, tab, "fixture: the new pane has the focus")
    XCTAssertEqual(findBar.display, FindBarDisplay(text: "nee", countText: "1 of 5", hasNoMatches: false))
    XCTAssertTrue(findBar.isOpen(source))
    let pane = try XCTUnwrap(harness.controller.nodeByTab[source])
    harness.controller.activate(node: pane)
    XCTAssertEqual(findBar.visibleTab, source, "fixture: back in the first pane")
    XCTAssertEqual(findBar.display, FindBarDisplay(text: "needle", countText: "1 of 3", hasNoMatches: false))
  }

  /// A zoom of the Peek's page shows the pill in the page's corner, below an open find bar; a zoom of the page under
  /// it shows nothing. The pill goes with the Peek.
  func testTheZoomPillIsOnThePeek() throws {
    try eachWindowWithAPeek { harness, source, tab, card, kind in
      let pill = try XCTUnwrap(card.zoomPillView, kind)
      pill.pointerInWindow = { _ in nil }
      harness.engine.zoomIn(source)
      XCTAssertTrue(pill.isHidden, kind)
      harness.engine.zoomIn(tab)
      harness.layout()
      XCTAssertFalse(pill.isHidden, kind)
      XCTAssertEqual(pill.percentLabel.stringValue, "110%", kind)
      XCTAssertEqual(try corner(pill, in: card), [12, 12], kind)
      pill.zoomInButton.performClick(nil)
      XCTAssertEqual(harness.engine.snapshot(of: tab)?.zoom.percent, 125, kind)
      find(harness)
      XCTAssertEqual(try corner(pill, in: card), [12 + 36 + 8, 12], kind)
      harness.peek.close(.keyboard)
      XCTAssertTrue(pill.isHidden, kind)
      XCTAssertTrue(harness.controller.rootView.card.zoomPillView === pill, kind)
    }
  }

  /// Without a Peek a private window has the count and the pill too: its pages have no row to route the events by.
  func testFindAndZoomWorkInAPrivateWindow() throws {
    let harness = try Harness()
    defer { harness.controller.close() }
    harness.controller.makeIncognito()
    harness.controller.openPrivately(Self.words(3), inNewPage: true)
    find(harness)
    let card = harness.controller.rootView.card
    XCTAssertEqual(card.findBarView?.countLabel.stringValue, "1 of 3")
    harness.engine.zoomIn(try XCTUnwrap(harness.controller.currentTab))
    XCTAssertEqual(card.zoomPillView?.isHidden, false)
  }

  /// In a narrow window the round controls are in the card's corner: the bar and the pill sit beside them.
  func testTheFindBarOfANarrowPeekLeavesTheControlsFree() throws {
    let harness = try Harness(width: 760)
    defer { harness.controller.close() }
    let (tab, card, _) = try harness.open()
    let overlay = try XCTUnwrap(harness.peek.overlay)
    XCTAssertEqual(overlay.geometry?.controlsInside, true, "fixture")
    find(harness)
    harness.engine.zoomIn(tab)
    harness.layout()
    let controls = overlay.controlsView.frame
    for view in [try XCTUnwrap(card.findBarView) as NSView, try XCTUnwrap(card.zoomPillView)] {
      let frame = overlay.convert(view.bounds, from: view)
      XCTAssertFalse(view.isHidden)
      XCTAssertEqual(frame.maxX, controls.minX - 12)
      XCTAssertGreaterThanOrEqual(frame.minX, card.frame.minX + 12)
    }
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
