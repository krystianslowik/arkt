import AppKit
import CoreBridge
import EngineAPI
import EngineAPITestSupport
import SidebarModel
import XCTest
@_spi(Smoke) @testable import ShellUI

/// Previews of pinned sites and Favorites (#650, BH-030, GS-020; design/previews/README.md): when a card opens and
/// closes, what it is made from, and that it never opens or loads a page.
@MainActor
final class SitePreviewTests: XCTestCase {
  private static let mailURL = URL(string: "https://mail.google.com/mail/u/0/")!
  private static let calendarURL = URL(string: "https://calendar.google.com/calendar/u/0/r")!
  private static let itemURL = URL(string: "https://mail.google.com/mail/u/0/#inbox/1")!
  private static let otherURL = URL(string: "https://example.com/")!
  private static let mailReply = """
    {"unread":12,"summary":"trail@hut.example","items":[
      {"title":"Hut warden","subject":"Second hut water is back on","detail":"The pump was fixed","time":"9:41",
       "unread":true,"url":"https://mail.google.com/mail/u/0/#inbox/1"},
      {"title":"Trail crew","subject":"Bridge plan","detail":"See you there","time":"8:02"}]}
    """
  private static let calendarReply = """
    {"summary":"Today, 1 event","items":[
      {"title":"Trail crew stand-up","time":"9:30","end":"10:00","detail":"Hut meeting room"}]}
    """

  /// Favorites `[mail]`, Pinned `[calendar, other]`, Today `[today]`, all open but `asleep` (pinned, mail's site).
  @MainActor
  private final class Harness {
    let engine = InMemoryEngine()
    let source: ModelSidebarSource
    let window: ShellWindowController
    let mail, calendar, other, asleep, today: UUID
    var clock: TimeInterval = 100
    var preview: SitePreviewController { window.sidebarController.sitePreview }

    init(readers: Bool = true) throws {
      var sidebar = SidebarModel.Sidebar()
      let space = sidebar.addSpace(title: "Work")
      mail = try sidebar.addTab(url: mailURL, title: "Mail", in: .favorites(profile: "default"))
      calendar = try sidebar.addTab(url: calendarURL, title: "Calendar", in: .pinned(space))
      other = try sidebar.addTab(url: otherURL, title: "Other", in: .pinned(space))
      asleep = try sidebar.addTab(url: mailURL, title: "Asleep", in: .pinned(space))
      today = try sidebar.addTab(url: mailURL, title: "Today", in: .today(space))
      let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
      source = ModelSidebarSource(sidebar: sidebar, now: { now })
      window = ShellWindowController(engine: engine, sidebar: source)
      window.window?.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
      window.showWindow(nil)
      for node in [mail, calendar, other, today] { window.activate(node: node) }
      if readers {
        window.previewSites = SitePreviewSite.all.map { .init(kind: $0.kind, host: $0.host, script: "read()") }
        engine.pageAnswers = [try tab(mail): mailReply, try tab(calendar): calendarReply]
      }
      preview.now = { [unowned self] in self.clock }
      preview.isKeyWindow = { true }
      window.window?.contentView?.layoutSubtreeIfNeeded()
    }

    func tab(_ node: UUID) throws -> TabID { try XCTUnwrap(window.engineTab(of: node)) }

    /// Rests the pointer on `node` until its card is there, or would be.
    func rest(on node: UUID) async {
      preview.hoverChanged(node, hovered: true)
      preview.firePendingTimer()
      await loaded()
    }

    func loaded() async { await preview.loading?.value }

    func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
      try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.window?.windowNumber ?? 0, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private func make(readers: Bool = true) throws -> Harness {
    let harness = try Harness(readers: readers)
    addTeardownBlock { @MainActor in harness.window.close() }
    return harness
  }

  // MARK: What it shows

  func testRestingOnAFavoriteShowsItsMailBesideTheSidebar() async throws {
    let h = try make()
    let tile = try XCTUnwrap(h.window.sidebarController.view.favorites.tile(for: h.mail))
    tile.isHovered = true
    await h.loaded()
    XCTAssertNil(h.preview.shownNode, "it waits for the hover delay")
    h.preview.firePendingTimer()
    await h.loaded()

    XCTAssertEqual(h.preview.shownNode, h.mail)
    let view = h.preview.view
    XCTAssertEqual(view.rowViews.map { $0.accessibilityLabel() },
                   ["Hut warden, Second hut water is back on, 9:41, unread", "Trail crew, Bridge plan, 8:02"])
    XCTAssertEqual(view.header.accessibilityLabel(), "Open Mail, 12 unread, trail@hut.example")
    XCTAssertEqual(view.accessibilityLabel(), "Mail preview")
    XCTAssertEqual(view.highlightedRow, 0)
    XCTAssertEqual(view.highlightLayer.frame.minX, PopoverMetrics.padding, "a panel row's fill, not edge to edge")
    XCTAssertEqual(view.highlightLayer.frame.maxX, view.bounds.width - PopoverMetrics.padding)
    XCTAssertEqual(view.highlightLayer.cornerRadius, ShellRadius.panelRow)
    let sidebar = h.window.sidebarController.view
    XCTAssertEqual(view.convert(view.bounds, to: nil).minX, sidebar.convert(sidebar.bounds, to: nil).maxX + 8,
                   accuracy: 0.5)
    XCTAssertEqual(view.convert(view.bounds, to: nil).maxY, tile.convert(tile.bounds, to: nil).maxY, accuracy: 0.5)
    XCTAssertTrue(view.accessibilityChildren()?.first as? NSView === view.header)
  }

  func testRestingOnAPinnedRowShowsItsEvents() async throws {
    let h = try make()
    let outline = try XCTUnwrap(h.window.sidebarController.currentPage?.outlineController)
    let row = try XCTUnwrap(outline.outlineView.rowView(atRow: outline.row(for: h.calendar), makeIfNecessary: true)
                            as? SidebarRowView)
    row.isHovered = true
    h.preview.firePendingTimer()
    await h.loaded()
    XCTAssertEqual(h.preview.view.rowViews.map { $0.accessibilityLabel() },
                   ["Trail crew stand-up, 9:30 to 10:00, Hut meeting room"])
    XCTAssertTrue(h.preview.view.header.count.isHidden)
  }

  /// The reader can take up to 2 s to give up, so the picture does not wait for that.
  func testThePictureIsAskedForWhileTheReaderStillRuns() async throws {
    let h = try make()
    var asked = false, askedBeforeTheAnswer = false
    h.preview.picture = { _ in
      asked = true
      return nil
    }
    h.preview.read = { _ in
      for _ in 0..<100 where !asked { await Task.yield() }
      askedBeforeTheAnswer = asked
      return nil
    }
    await h.rest(on: h.mail)
    XCTAssertTrue(askedBeforeTheAnswer)
  }

  /// The card still comes once: the rows of a reader that answers, without waiting for the picture, which is then
  /// given up.
  func testRowsDoNotWaitForASlowPicture() async throws {
    let h = try make()
    var release: CheckedContinuation<Void, Never>?
    var givenUp = false
    h.preview.picture = { _ in
      await withCheckedContinuation { release = $0 }
      givenUp = Task.isCancelled
      return nil
    }
    h.preview.hoverChanged(h.mail, hovered: true)
    h.preview.firePendingTimer()
    for _ in 0..<1_000 where h.preview.shownNode == nil || release == nil { await Task.yield() }
    XCTAssertEqual(h.preview.view.rowViews.count, 2)
    XCTAssertNotNil(release, "fixture")
    release?.resume()
    for _ in 0..<1_000 where !givenUp { await Task.yield() }
    XCTAssertTrue(givenUp)
    await h.loaded()
  }

  /// The pointer runs down the list: only the row it stops on costs the engine anything.
  func testASweepOverRowsAsksTheEngineForTheLastOneOnly() async throws {
    let h = try make()
    var reads: [TabID] = [], pictures: [TabID] = []
    h.preview.read = { reads.append($0.tab); return nil }
    h.preview.picture = { pictures.append($0.tab); return nil }
    for node in [h.mail, h.calendar, h.mail, h.calendar] {
      h.preview.hoverChanged(node, hovered: true)
      h.preview.firePendingTimer()
    }
    await h.loaded()
    for _ in 0..<100 { await Task.yield() }                     // the loads that were left behind
    XCTAssertEqual(reads, [try h.tab(h.calendar)])
    XCTAssertEqual(pictures, [try h.tab(h.calendar)])
  }

  /// The next row is reached while the reader still runs: the picture is given up at once.
  func testMovingOnGivesUpThePictureWhileTheReaderStillRuns() async throws {
    let h = try make()
    let mail = try h.tab(h.mail)
    var reader: CheckedContinuation<Void, Never>?
    var asked = false, givenUp = false
    h.preview.read = { subject in
      if subject.tab == mail { await withCheckedContinuation { reader = $0 } }
      return nil
    }
    h.preview.picture = { subject in
      guard subject.tab == mail else { return nil }
      asked = true
      for _ in 0..<1_000 where !Task.isCancelled { await Task.yield() }
      givenUp = Task.isCancelled
      return nil
    }
    h.preview.hoverChanged(h.mail, hovered: true)
    h.preview.firePendingTimer()
    for _ in 0..<1_000 where reader == nil || !asked { await Task.yield() }
    h.preview.hoverChanged(h.calendar, hovered: true)
    h.preview.firePendingTimer()
    for _ in 0..<2_000 where !givenUp { await Task.yield() }
    XCTAssertTrue(givenUp)
    reader?.resume()
    await h.loaded()
  }

  func testWithoutAReaderOrAnAnswerTheCardIsAPictureOfThePage() async throws {
    for readers in [false, true] {
      let h = try make(readers: readers)
      h.engine.pageAnswers = [:]
      await h.rest(on: h.mail)
      XCTAssertEqual(h.preview.shownNode, h.mail)
      XCTAssertNotNil(h.preview.view.pictureLayer.contents)
      XCTAssertTrue(h.preview.view.rowViews.isEmpty)
      XCTAssertEqual(h.preview.view.accessibilityLabel(), "Mail preview, picture of the tab")
      XCTAssertEqual(h.preview.view.footer.stringValue, "Click to open the tab")
      XCTAssertEqual(h.engine.pageReads.count, readers ? 1 : 0)
    }
  }

  /// A hidden tab's picture is its last drawn frame, so the card gives it no time.
  func testOnlyATabOnScreenSaysItsPictureIsNew() async throws {
    let h = try make(readers: false)
    await h.rest(on: h.mail)
    XCTAssertEqual(h.preview.view.header.accessibilityLabel(), "Open Mail, Picture of the tab")
    XCTAssertEqual(h.preview.view.accessibilityLabel(), "Mail preview, picture of the tab")

    h.preview.hide(animated: false)
    h.window.activate(node: h.mail)
    await h.rest(on: h.mail)
    XCTAssertEqual(h.preview.view.header.accessibilityLabel(), "Open Mail, Updated just now")
    XCTAssertEqual(h.preview.view.accessibilityLabel(), "Mail preview, picture of the tab, updated just now")
  }

  func testAPointerOpensNoCardInAWindowThatIsNotKey() async throws {
    let h = try make()
    var isKey = false
    h.preview.isKeyWindow = { isKey }
    await h.rest(on: h.mail)
    XCTAssertNil(h.preview.shownNode)
    XCTAssertTrue(h.engine.pageReads.isEmpty, "the page is not read for it")

    isKey = true
    h.preview.hoverChanged(h.mail, hovered: true)
    h.preview.firePendingTimer()
    isKey = false                                                 // another app came in front while it loaded
    await h.loaded()
    XCTAssertNil(h.preview.shownNode)

    XCTAssertTrue(h.preview.showWithKeyboard(h.mail), "the menu and VoiceOver ask for it")
    await h.loaded()
    XCTAssertEqual(h.preview.shownNode, h.mail)
  }

  func testAPointerThatEntersAFadingCardDoesNotHoldTheNextOne() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    h.preview.hide(animated: true)
    h.preview.pointerInCardChanged(true)
    await h.rest(on: h.mail)
    h.preview.hoverChanged(h.mail, hovered: false)
    h.preview.firePendingTimer()
    XCTAssertNil(h.preview.shownNode)
  }

  func testAClosedCardKeepsNoMailAndNoPicture() async throws {
    for readers in [true, false] {
      let h = try make(readers: readers)
      await h.rest(on: h.mail)
      h.preview.hide(animated: false)
      let view = h.preview.view
      XCTAssertNil(view.pictureLayer.contents)
      XCTAssertTrue(view.rowViews.isEmpty)
      XCTAssertEqual(view.header.accessibilityLabel(), "Open ")
    }
  }

  func testSwitchingAKindOffClosesItsCard() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    h.window.showsSitePreviews = { _ in false }
    h.window.sitePreviewSettingsDidChange()
    XCTAssertNil(h.preview.shownNode)
  }

  func testHidingTheSidebarTakesTheCardWithIt() async throws {
    let h = try make()
    XCTAssertTrue(h.preview.showWithKeyboard(h.mail))
    await h.loaded()
    XCTAssertEqual(h.preview.shownNode, h.mail)
    h.window.toggleSidebarVisibility(nil)
    XCTAssertNil(h.preview.shownNode)
  }

  func testWithoutAPictureEitherThereIsNoCard() async throws {
    let h = try make(readers: false)
    h.preview.picture = { _ in nil }
    await h.rest(on: h.mail)
    XCTAssertNil(h.preview.shownNode)
  }

  func testAnEmptyInboxSaysSo() async throws {
    let h = try make()
    h.engine.pageAnswers[try h.tab(h.mail)] = #"{"items":[],"unread":0}"#
    await h.rest(on: h.mail)
    XCTAssertEqual(h.preview.view.emptyTitle.stringValue, "Inbox zero")
    XCTAssertTrue(h.preview.view.header.count.isHidden, "no 0 beside it")
    XCTAssertEqual(h.preview.view.header.accessibilityLabel(), "Open Mail")
    XCTAssertFalse(h.preview.view.emptyTitle.isHidden)
    XCTAssertNil(h.preview.view.highlightedRow)
  }

  /// The site's name and the times are never cut, whatever else the card holds.
  func testTheSitesNameAndShortTimesAreWhole() async throws {
    let h = try make()
    for node in [h.mail, h.calendar] {
      await h.rest(on: node)
      let view = h.preview.view
      view.layoutSubtreeIfNeeded()
      XCTAssertFalse(view.header.title.stringValue.isEmpty)
      let times = view.rowViews.flatMap(\.subviews).compactMap { $0 as? NSTextField }
        .filter { $0.stringValue.contains(":") }
      XCTAssertFalse(times.isEmpty)
      for field in [view.header.title] + times {
        XCTAssertTrue(try XCTUnwrap(field.cell).expansionFrame(withFrame: field.bounds, in: field).isEmpty,
                      field.stringValue)
      }
      h.preview.hoverChanged(node, hovered: false)
    }
  }

  func testALongTimeIsWholeAndTheSenderGivesWay() async throws {
    let h = try make()
    let long = String(repeating: "Long name ", count: 15), time = "Yesterday, 11:59 PM"
    h.engine.pageAnswers[try h.tab(h.mail)] =
      #"{"items":[{"title":"\#(long)","subject":"Minutes","time":"\#(time)"}]}"#
    await h.rest(on: h.mail)
    let row = try XCTUnwrap(h.preview.view.rowViews.first)
    h.preview.view.layoutSubtreeIfNeeded()
    let fields = row.subviews.compactMap { $0 as? NSTextField }
    let field = try XCTUnwrap(fields.first { $0.stringValue == time })
    let sender = try XCTUnwrap(fields.first { $0.stringValue.hasPrefix("Long name") })
    XCTAssertTrue(try XCTUnwrap(field.cell).expansionFrame(withFrame: field.bounds, in: field).isEmpty)
    XCTAssertFalse(try XCTUnwrap(sender.cell).expansionFrame(withFrame: sender.bounds, in: sender).isEmpty)
    XCTAssertLessThan(sender.frame.maxX, field.frame.minX)
  }

  func testLongTextsStayInsideTheCard() async throws {
    let h = try make()
    let long = String(repeating: "Long name ", count: 15)
    h.engine.pageAnswers[try h.tab(h.mail)] =
      #"{"unread":123456,"summary":"\#(long)","items":[{"title":"\#(long)","subject":"\#(long)","time":"\#(long)"}]}"#
    await h.rest(on: h.mail)
    let view = h.preview.view
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.header.count.stringValue, "9,999+")
    for part in [view.header] + view.rowViews as [NSView] {
      for field in part.subviews {
        XCTAssertGreaterThanOrEqual(field.frame.minX, 0)
        XCTAssertLessThanOrEqual(field.frame.maxX, SitePreviewView.width)
        XCTAssertGreaterThan(field.frame.width, 4, "\(field)")
      }
    }
  }

  /// Text starts and ends 16 from the card's edge, the line above the footer 10. A label draws 2 inside its frame.
  func testTextAndLinesKeepTheirDistanceFromTheEdge() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    let view = h.preview.view
    view.layoutSubtreeIfNeeded()
    XCTAssertFalse(view.rowViews.isEmpty)
    XCTAssertEqual(view.footer.frame.minX, 14)
    XCTAssertEqual(view.separator.frame.minX, 10)
    XCTAssertEqual(view.separator.frame.maxX, view.bounds.width - 10)
    for part in [view.header] + view.rowViews as [NSView] {
      part.layoutSubtreeIfNeeded()
      XCTAssertEqual(part.subviews.map(\.frame.maxX).max(), view.bounds.width - 14, "\(part)")
    }
  }

  // MARK: What has none

  func testOnlyOpenPinnedAndFavoriteSitesHaveACardAndNothingIsOpenedForIt() async throws {
    let h = try make()
    for node in [h.other, h.asleep, h.today] {
      await h.rest(on: node)
      XCTAssertNil(h.preview.shownNode)
      h.preview.hoverChanged(node, hovered: false)
    }
    XCTAssertNil(h.window.engineTab(of: h.asleep), "a pin that is not open stays that way")
    XCTAssertTrue(h.engine.pageReads.isEmpty)
    await h.rest(on: h.mail)
    XCTAssertEqual(h.engine.snapshot(of: try h.tab(h.mail))?.url, Self.mailURL, "its page did not move")
  }

  func testAPinThatWentToAnotherSiteHasNoCard() async throws {
    let h = try make()
    h.engine.navigate(try h.tab(h.mail), to: Self.otherURL)
    await h.rest(on: h.mail)
    XCTAssertNil(h.preview.shownNode)
  }

  func testAPrivateWindowHasNone() async throws {
    let h = try make()
    h.window.isPrivateWindow = true
    await h.rest(on: h.mail)
    XCTAssertNil(h.preview.shownNode)
    XCTAssertTrue(h.engine.pageReads.isEmpty)
  }

  func testAKindSwitchedOffHasNone() async throws {
    let h = try make()
    h.window.showsSitePreviews = { $0 != .mail }
    await h.rest(on: h.mail)
    XCTAssertNil(h.preview.shownNode)
    h.preview.hoverChanged(h.mail, hovered: false)
    await h.rest(on: h.calendar)
    XCTAssertEqual(h.preview.shownNode, h.calendar)
  }

  /// Edit Pin holds a hidden sidebar out itself, so a card must neither cover it nor let the sidebar go.
  func testThereIsNoCardWhileEditPinIsOpen() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    XCTAssertTrue(h.window.sidebarController.openEditPin(node: h.calendar, focus: .name, currentPage: nil))
    XCTAssertNil(h.preview.shownNode)
    h.preview.hoverChanged(h.mail, hovered: false)
    await h.rest(on: h.mail)
    XCTAssertNil(h.preview.shownNode)
    XCTAssertTrue(h.window.rootView.sidebarOverlay.isHeldOpen)
  }

  /// A site's question stands where the card opens; like under every popover it waits, and is back when the card goes.
  func testTheCardLiesAboveAQuestionOfThePage() async throws {
    let h = try make()
    let page = try h.tab(h.today)
    _ = try XCTUnwrap(h.engine.askPermission(in: page, kinds: [.camera]))
    let question = try XCTUnwrap(h.window.messageCards.panel(for: page))
    XCTAssertFalse(question.isCovered)
    await h.rest(on: h.mail)
    XCTAssertEqual(h.preview.shownNode, h.mail)
    XCTAssertTrue(question.isCovered)
    h.preview.hide(animated: false)
    XCTAssertFalse(question.isCovered)
  }

  /// One popover at a time: the pointer closes none the user opened, the menu item does, and one that opens closes the
  /// card.
  func testTheCardAndAPopoverAreNeverOpenTogether() async throws {
    let h = try make()
    let window = try XCTUnwrap(h.window.window), owner = NSObject()
    var closed = 0
    let open = { @MainActor in
      OpenPopover.willOpen(owner, in: window) {
        closed += 1
        OpenPopover.didClose(owner)
      }
    }
    addTeardownBlock { @MainActor in OpenPopover.didClose(owner) }
    open()
    await h.rest(on: h.mail)
    XCTAssertNil(h.preview.shownNode)
    XCTAssertEqual(closed, 0)

    XCTAssertTrue(h.preview.showWithKeyboard(h.mail))
    await h.loaded()
    XCTAssertEqual(h.preview.shownNode, h.mail)
    XCTAssertEqual(closed, 1)

    open()
    XCTAssertNil(h.preview.shownNode)
    XCTAssertTrue(OpenPopover.isOpen(in: window), "the card's end leaves the new one")
  }

  // MARK: Timing

  func testLeavingBeforeTheDelayOrWhileItLoadsShowsNothing() async throws {
    let h = try make()
    h.preview.hoverChanged(h.mail, hovered: true)
    h.preview.hoverChanged(h.mail, hovered: false)
    h.preview.firePendingTimer()
    await h.loaded()
    XCTAssertNil(h.preview.shownNode)

    h.preview.hoverChanged(h.mail, hovered: true)
    h.preview.firePendingTimer()
    let load = try XCTUnwrap(h.preview.loading)
    h.preview.hoverChanged(h.mail, hovered: false)
    await load.value
    XCTAssertNil(h.preview.shownNode)
  }

  func testTheNextRowIsReachedWithoutANewDelay() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    h.preview.hoverChanged(h.mail, hovered: false)
    h.preview.hoverChanged(h.calendar, hovered: true)
    await h.loaded()
    XCTAssertEqual(h.preview.shownNode, h.calendar)

    h.preview.hoverChanged(h.calendar, hovered: false)
    h.preview.firePendingTimer()
    XCTAssertNil(h.preview.shownNode)
    h.clock += 0.2
    h.preview.hoverChanged(h.mail, hovered: true)
    await h.loaded()
    XCTAssertEqual(h.preview.shownNode, h.mail, "within 0.3 seconds of leaving")

    h.preview.hoverChanged(h.mail, hovered: false)
    h.preview.firePendingTimer()
    h.clock += 0.4
    h.preview.hoverChanged(h.calendar, hovered: true)
    XCTAssertNil(h.preview.loading, "later the delay counts again")
  }

  /// The rows report in either order: the old row's exit must not cancel the new row's wait.
  func testALateExitOfTheOldRowKeepsTheNewRowsWait() async throws {
    let h = try make()
    h.preview.hoverChanged(h.mail, hovered: true)
    h.preview.hoverChanged(h.calendar, hovered: true)
    h.preview.hoverChanged(h.mail, hovered: false)
    h.preview.firePendingTimer()
    await h.loaded()
    XCTAssertEqual(h.preview.shownNode, h.calendar)
  }

  func testTheCardStaysWhileThePointerIsInItAndClosesAfter() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    h.preview.hoverChanged(h.mail, hovered: false)
    h.preview.pointerInCardChanged(true)
    h.preview.firePendingTimer()
    XCTAssertEqual(h.preview.shownNode, h.mail)
    h.preview.pointerInCardChanged(false)
    XCTAssertEqual(h.preview.shownNode, h.mail, "a short grace")
    h.preview.firePendingTimer()
    XCTAssertNil(h.preview.shownNode)
  }

  func testAHiddenSidebarStaysOutWhileTheCardIsShown() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    XCTAssertTrue(h.window.rootView.sidebarOverlay.isHeldOpen)
    h.preview.hide(animated: false)
    XCTAssertFalse(h.window.rootView.sidebarOverlay.isHeldOpen)
  }

  func testTheCardClosesWithItsPageAndWhenADragBegins() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    h.engine.navigate(try h.tab(h.mail), to: Self.otherURL)
    XCTAssertNil(h.preview.shownNode)
    h.preview.hoverChanged(h.mail, hovered: false)

    await h.rest(on: h.calendar)
    h.window.sidebarController.view.favorites.onNodeDragBegan?(h.mail)
    XCTAssertNil(h.preview.shownNode)
  }

  // MARK: Choosing

  func testAClickOnARowOpensTheTabOnThatItem() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    XCTAssertTrue(h.preview.view.rowViews[0].accessibilityPerformPress())
    XCTAssertNil(h.preview.shownNode)
    XCTAssertEqual(h.window.sidebarController.current, h.mail)
    XCTAssertEqual(h.engine.snapshot(of: try h.tab(h.mail))?.url, Self.itemURL)
  }

  func testTheHeaderAndAnItemWithoutALinkOpenTheTabWhereItIs() async throws {
    let h = try make()
    for press in [{ h.preview.view.header.onClick?() }, { h.preview.view.rowViews[1].onClick?() }] {
      h.window.activate(node: h.today)
      h.preview.hoverChanged(h.mail, hovered: false)
      await h.rest(on: h.mail)
      press()
      XCTAssertEqual(h.window.sidebarController.current, h.mail)
      XCTAssertEqual(h.engine.snapshot(of: try h.tab(h.mail))?.url, Self.mailURL)
    }
  }

  // MARK: Keyboard and VoiceOver

  func testEscapeClosesACardOpenedByThePointerAndOtherKeysPass() async throws {
    let h = try make()
    await h.rest(on: h.mail)
    let before = h.window.window?.firstResponder
    XCTAssertFalse(h.preview.takesKey(try h.key(0, "a")))
    XCTAssertEqual(h.preview.shownNode, h.mail)
    XCTAssertTrue(h.preview.takesKey(try h.key(53, "\u{1B}")))
    XCTAssertNil(h.preview.shownNode)
    XCTAssertTrue(h.window.window?.firstResponder === before, "it never had the keyboard")
    XCTAssertFalse(h.preview.takesKey(try h.key(53, "\u{1B}")), "the next Esc is the page's")
  }

  func testShowPreviewFromTheKeyboardTakesTheArrowsAndGivesTheFocusBack() async throws {
    let h = try make()
    let item = NSMenuItem(title: "", action: #selector(ShellWindowController.showSitePreview(_:)), keyEquivalent: "")
    XCTAssertFalse(h.window.validateMenuItem(item), "no row has the keyboard")
    let favorites = h.window.sidebarController.view.favorites
    h.window.activate(node: h.mail)
    h.window.revealCurrentTab(nil)                                 // Ctrl-Space, as a person gets there
    XCTAssertTrue(h.window.validateMenuItem(item))

    h.window.showSitePreview(nil)
    await h.loaded()
    let view = h.preview.view
    XCTAssertTrue(h.window.window?.firstResponder === view)
    view.doCommand(by: #selector(NSResponder.moveDown(_:)))
    view.doCommand(by: #selector(NSResponder.moveDown(_:)))
    XCTAssertEqual(view.highlightedRow, 1)
    h.preview.hoverChanged(h.calendar, hovered: true)
    XCTAssertEqual(h.preview.shownNode, h.mail, "the pointer does not take it away")
    view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    XCTAssertNil(h.preview.shownNode)
    XCTAssertTrue(h.window.window?.firstResponder === favorites.collectionView)
    XCTAssertEqual(favorites.keyboardFocusID, h.mail)
  }

  func testVoiceOverHasTheActionOnlyWhereThereIsAPreview() async throws {
    let h = try make()
    let tile = try XCTUnwrap(h.window.sidebarController.view.favorites.tile(for: h.mail))
    let title = SitePreviewController.actionTitle
    let action = try XCTUnwrap(tile.accessibilityCustomActions()?.first { $0.name == title })
    XCTAssertEqual(action.handler?(), true)
    await h.loaded()
    XCTAssertEqual(h.preview.shownNode, h.mail)
    XCTAssertTrue(h.preview.hasKeyboard)
    h.preview.hide(animated: false)

    let outline = try XCTUnwrap(h.window.sidebarController.currentPage?.outlineController)
    XCTAssertTrue(outline.accessibilityActions(for: h.calendar).contains { $0.name == title })
    XCTAssertFalse(outline.accessibilityActions(for: h.other).contains { $0.name == title })
    h.window.showsSitePreviews = { _ in false }
    XCTAssertFalse(tile.accessibilityCustomActions()?.contains { $0.name == title } ?? false)
  }

  // MARK: Motion and colors

  func testReduceMotionKeepsOnlyTheFades() async throws {
    for reduced in [false, true] {
      let h = try make()
      h.preview.reduceMotion = { reduced }
      await h.rest(on: h.mail)
      let layer = try XCTUnwrap(h.preview.view.layer)
      XCTAssertNotNil(layer.animation(forKey: SitePreviewView.enterOpacityKey))
      XCTAssertEqual(layer.animation(forKey: SitePreviewView.enterSlideKey) == nil, reduced)
      XCTAssertEqual(layer.animation(forKey: SitePreviewView.enterScaleKey) == nil, reduced)
      h.preview.hoverChanged(h.mail, hovered: false)
      h.preview.hoverChanged(h.calendar, hovered: true)
      await h.loaded()
      let moves = (layer.animationKeys() ?? []).filter { $0.hasPrefix(SitePreviewView.moveKey) }
      XCTAssertEqual(moves.isEmpty, reduced)
    }
  }

  func testTheCardFollowsLightAndDark() async throws {
    let h = try make()
    var fills: [CGColor?] = []
    for flavor in [ThemeFlavor.light, .dark] {
      h.preview.flavor = { flavor }
      await h.rest(on: h.mail)
      fills.append(h.preview.view.layer?.sublayers?.first { $0.borderWidth == 0.5 }?.backgroundColor)
      h.preview.hoverChanged(h.mail, hovered: false)
      h.preview.hide(animated: false)
    }
    XCTAssertEqual(fills, [BrandTokens.surfaceBrand.resolve(.light).cgColor,
                           BrandTokens.surfaceBrand.resolve(.dark).cgColor])
  }

  func testTheCardStaysInsideASmallWindow() {
    let bounds = NSRect(x: 0, y: 0, width: 500, height: 320)
    let row = NSRect(x: 8, y: 200, width: 232, height: 36)
    let frame = SitePreviewController.frame(height: 300, anchor: row, in: bounds)
    XCTAssertTrue(bounds.contains(frame), "\(frame)")
  }
}
