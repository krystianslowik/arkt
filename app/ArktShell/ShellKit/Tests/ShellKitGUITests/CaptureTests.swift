import AppKit
import Carbon.HIToolbox
@testable import CoreBridge
import EngineAPI
import EngineAPITestSupport
import ImageIO
import SidebarModel
import XCTest
@testable import ShellUI

/// Capture in a browser window and in Little Arkt (#646, design/capture): the frame by pointer, keys and VoiceOver, the
/// copied and saved picture, the toast, the full page, a held drag, and every way out. The windows are never on screen
/// and the pointer is not moved: the events go to the views.
@MainActor
final class CaptureTests: XCTestCase {
  private var harness: EngineHarnessWindow!
  private var world: EngineWorld!
  private var set: ShellWindowSet?
  private var folder: URL!
  private var pasteboard: NSPasteboard!
  private var spoken: [String] = []
  private var revealed: [URL] = []

  private var controller: ShellWindowController { harness.controller }
  private var engine: InMemoryEngine { harness.engine }
  private var capture: CaptureController { controller.capture }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    folder = FileManager.default.temporaryDirectory.appending(path: "capture-tests-\(UUID())")
    pasteboard = NSPasteboard(name: NSPasteboard.Name("capture-tests-\(UUID())"))
    world = try EngineWorld.make()
    harness = EngineHarnessWindow(world.sidebar)
    controller.pasteboard = pasteboard
    prepare(capture)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
  }

  override func tearDown() async throws {
    harness.controller.close()
    harness = nil
    for little in set?.littleArkts ?? [] { little.window.close() }
    set?.closeAllForTesting()
    set = nil
    pasteboard.releaseGlobally()
    try? FileManager.default.removeItem(at: folder)
    spoken = []
    revealed = []
  }

  private func prepare(_ capture: CaptureController) {
    capture.folder = CaptureFolder(url: folder)
    capture.reveal = { [unowned self] in revealed.append($0) }
    capture.announce = { [unowned self] in spoken.append($0) }
    capture.now = { EngineWorld.now }
    capture.reduceMotion = { false }
  }

  // MARK: Events

  private func overlay(_ of: CaptureController? = nil) throws -> CaptureOverlayView {
    try XCTUnwrap((of ?? capture).overlay)
  }

  /// `point` in the overlay's own points.
  private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, in view: NSView, flags: NSEvent.ModifierFlags = [],
                     clicks: Int = 1) throws -> NSEvent {
    try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: flags,
                                     timestamp: 0, windowNumber: try XCTUnwrap(view.window).windowNumber, context: nil,
                                     eventNumber: 0, clickCount: clicks, pressure: 1))
  }

  private func drag(from start: CGPoint, to end: CGPoint, on overlay: CaptureOverlayView) throws {
    overlay.mouseDown(with: try mouse(.leftMouseDown, start, in: overlay))
    overlay.mouseDragged(with: try mouse(.leftMouseDragged, end, in: overlay))
    overlay.mouseUp(with: try mouse(.leftMouseUp, end, in: overlay))
  }

  /// Sent to whatever has the keyboard.
  private func press(_ code: Int, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow? = nil) throws {
    let window = try XCTUnwrap(window ?? controller.window)
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
      context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
    try XCTUnwrap(window.firstResponder).keyDown(with: event)
  }

  private func files() -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
  }

  private func size(_ png: Data?) throws -> CGSize {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(try XCTUnwrap(png) as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    return CGSize(width: image.width, height: image.height)
  }

  // MARK: Start and frame

  func testCaptureDimsThePageAndTakesTheKeyboard() throws {
    let page = try XCTUnwrap(engine.contentView(for: try XCTUnwrap(controller.currentTab)))
    controller.capturePage(nil)
    let overlay = try overlay()
    XCTAssertTrue(overlay.superview === page.superview)
    XCTAssertEqual(overlay.frame, page.frame)
    XCTAssertEqual(overlay.scrim[0].frame, overlay.bounds, "without a frame all of the page is dimmed")
    XCTAssertTrue(controller.window?.firstResponder === overlay.areaView)
    XCTAssertEqual(spoken, ["Capture. Drag to select, or press Return for the visible page"])
    XCTAssertTrue(overlay.readout.isHidden)
    XCTAssertTrue(overlay.bounds.contains(overlay.dock.frame))
  }

  func testADragMakesAFrameWithItsSizeAndTheDockUnderIt() throws {
    capture.start()
    let overlay = try overlay()
    try drag(from: CGPoint(x: 100, y: 80), to: CGPoint(x: 500, y: 270), on: overlay)
    XCTAssertEqual(overlay.area, CGRect(x: 100, y: 80, width: 400, height: 190))
    XCTAssertEqual(overlay.areaView.frame, overlay.area)
    XCTAssertEqual(overlay.readout.text, "400 \u{D7} 190")
    XCTAssertEqual(overlay.readout.frame.origin, CGPoint(x: 100, y: 52))
    XCTAssertEqual(overlay.dock.frame.origin, CGPoint(x: 100, y: 282))
    let covered = overlay.scrim.reduce(0) { $0 + $1.frame.width * $1.frame.height }
    XCTAssertEqual(covered, overlay.bounds.width * overlay.bounds.height - 400 * 190, accuracy: 0.5)
    for layer in overlay.scrim {
      let shared = layer.frame.intersection(try XCTUnwrap(overlay.area))
      XCTAssertTrue(shared.isNull || shared.width * shared.height == 0, "nothing dims the frame")
    }
  }

  func testTheFrameMovesResizesAndIsDrawnAgain() throws {
    capture.start()
    let overlay = try overlay()
    try drag(from: CGPoint(x: 100, y: 80), to: CGPoint(x: 300, y: 180), on: overlay)
    try drag(from: CGPoint(x: 200, y: 130), to: CGPoint(x: 220, y: 150), on: overlay)
    XCTAssertEqual(overlay.area, CGRect(x: 120, y: 100, width: 200, height: 100))
    try drag(from: CGPoint(x: 320, y: 200), to: CGPoint(x: 350, y: 240), on: overlay)
    XCTAssertEqual(overlay.area, CGRect(x: 120, y: 100, width: 230, height: 140))
    try drag(from: CGPoint(x: 400, y: 300), to: CGPoint(x: 403, y: 302), on: overlay)
    XCTAssertEqual(overlay.area?.width, 230, "a click beside the frame keeps it")
    try drag(from: CGPoint(x: 400, y: 300), to: CGPoint(x: 450, y: 340), on: overlay)
    XCTAssertEqual(overlay.area, CGRect(x: 400, y: 300, width: 50, height: 40))
  }

  func testArrowKeysMoveTheFrameAndSayItsSize() throws {
    capture.start()
    let overlay = try overlay()
    spoken = []
    try press(kVK_RightArrow)
    let first = try XCTUnwrap(overlay.area, "the first arrow makes a frame")
    XCTAssertEqual(first, CaptureGeometry.initialFrame(in: overlay.bounds))
    try press(kVK_RightArrow)
    try press(kVK_DownArrow, .shift)
    XCTAssertEqual(overlay.area, first.offsetBy(dx: 1, dy: 10))
    try press(kVK_LeftArrow)
    try press(kVK_UpArrow, .shift)
    XCTAssertEqual(overlay.area, first)
    XCTAssertEqual(spoken.last, "\(Int(first.width)) by \(Int(first.height)) points")
    XCTAssertEqual(spoken.count, 5)
  }

  func testVoiceOverAdjustsTheFrameAndReachesTheDock() throws {
    capture.start()
    let overlay = try overlay()
    let area = overlay.areaView
    XCTAssertEqual(area.accessibilityRole(), .slider)
    XCTAssertEqual(area.accessibilityLabel(), "Selected area")
    XCTAssertEqual(area.accessibilityValue() as? String, "The visible page")
    try drag(from: CGPoint(x: 100, y: 80), to: CGPoint(x: 500, y: 270), on: overlay)
    XCTAssertEqual(area.accessibilityValue() as? String, "400 by 190 points")
    XCTAssertTrue(area.accessibilityPerformIncrement())
    XCTAssertEqual(area.accessibilityValue() as? String, "410 by 200 points")
    XCTAssertTrue(area.accessibilityPerformDecrement())
    XCTAssertEqual(overlay.area, CGRect(x: 100, y: 80, width: 400, height: 190))
    XCTAssertTrue(overlay.isAccessibilityModal(), "not the page under the scrim")
    XCTAssertEqual(overlay.dock.accessibilityRole(), .toolbar)
    XCTAssertEqual(overlay.dock.accessibilityLabel(), "Capture")
    XCTAssertEqual(overlay.dock.buttons.row.map { $0.cell?.accessibilityLabel() }, ["Full Page", "Cancel", "Capture"])
    XCTAssertEqual(overlay.dock.captureButton.displayedTitleText, "Capture \u{21A9}")
  }

  func testTabStaysInTheCapture() throws {
    capture.start()
    let overlay = try overlay()
    let stops: [NSView] = [overlay.areaView, overlay.dock.fullPageButton, overlay.dock.cancelButton,
                           overlay.dock.captureButton]
    for (stop, next) in zip(stops, stops.dropFirst() + [stops[0]]) { XCTAssertTrue(stop.nextKeyView === next) }
    controller.window?.makeFirstResponder(overlay.dock.cancelButton)
    XCTAssertTrue(capture.isCapturing, "the dock is part of it")
    try press(kVK_Escape)
    XCTAssertFalse(capture.isCapturing, "Esc works from the dock too")
  }

  // MARK: Result

  func testReturnCopiesAndSavesTheFrame() async throws {
    capture.start()
    let overlay = try overlay()
    let bounds = overlay.bounds
    try drag(from: CGPoint(x: 0, y: 0), to: CGPoint(x: (bounds.width / 2).rounded(), y: (bounds.height / 4).rounded()),
             on: overlay)
    let area = try XCTUnwrap(overlay.area)
    try press(kVK_Return)
    XCTAssertFalse(overlay.dock.captureButton.isEnabled, "once is enough")
    await capture.work?.value

    XCTAssertNil(capture.overlay)
    XCTAssertNil(overlay.superview)
    let copied = pasteboard.data(forType: .png)
    let expected = CaptureGeometry.pixels(of: area, page: bounds.size, image: CGSize(width: 1200, height: 720))
    XCTAssertEqual(try size(copied), expected?.size)
    XCTAssertEqual(files().count, 1)
    XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(files().first)), copied)
    let toast = try XCTUnwrap(controller.toasts.current)
    XCTAssertEqual(toast.text, "Copied, and saved to Captures")
    XCTAssertEqual(toast.actionTitle, "Show")
    XCTAssertTrue(toast.hasQuietAction)
    XCTAssertNotNil(toast.picture)
    controller.toasts.performAction()
    XCTAssertEqual(revealed.map(\.lastPathComponent), files().map(\.lastPathComponent))
    let page = try XCTUnwrap(engine.contentView(for: try XCTUnwrap(controller.currentTab)))
    XCTAssertTrue(controller.window?.firstResponder === page, "the page has the keyboard again")
  }

  func testTheFileNameSaysNothingOfThePage() async throws {
    capture.start()
    capture.capture()
    await capture.work?.value
    let name = try XCTUnwrap(files().first).lastPathComponent
    XCTAssertNotNil(name.wholeMatch(of: /Capture \d{4}-\d\d-\d\d at \d\d\.\d\d\.\d\d\.png/), name)
    XCTAssertEqual(try size(pasteboard.data(forType: .png)), CGSize(width: 1200, height: 720), "the visible page")
  }

  func testAFolderThatCannotBeWrittenStillCopies() async throws {
    try Data().write(to: folder)
    capture.start()
    capture.capture()
    await capture.work?.value
    XCTAssertNotNil(pasteboard.data(forType: .png))
    let toast = try XCTUnwrap(controller.toasts.current)
    XCTAssertEqual(toast.text, "Copied. It could not be saved to Captures.")
    XCTAssertEqual(toast.kind, .error)
    XCTAssertNil(toast.actionTitle)
  }

  func testAPageWithoutAPictureSaysSoAndKeepsThePasteboard() async throws {
    pasteboard.clearContents()
    pasteboard.setString("mine", forType: .string)
    engine.setFrameAvailable(try XCTUnwrap(controller.currentTab), false)
    capture.start()
    capture.capture()
    await capture.work?.value
    XCTAssertFalse(capture.isCapturing)
    XCTAssertEqual(controller.toasts.current?.text, "Could not capture this page.")
    XCTAssertEqual(pasteboard.string(forType: .string), "mine")
    XCTAssertTrue(files().isEmpty)
  }

  // MARK: Ends

  func testEscAndCancelCopyNothing() async throws {
    let change = pasteboard.changeCount
    capture.start()
    try press(kVK_Escape)
    XCTAssertNil(capture.overlay)
    capture.start()
    try overlay().dock.cancelButton.performClick(nil)
    XCTAssertNil(capture.overlay)
    capture.start()
    capture.capture()
    let work = capture.work
    try press(kVK_Escape)
    await work?.value
    XCTAssertFalse(capture.isCapturing)
    XCTAssertEqual(pasteboard.changeCount, change, "also while the picture was on its way")
    XCTAssertNil(controller.toasts.current)
    XCTAssertTrue(files().isEmpty)
  }

  func testADialogEndsIt() throws {
    let tab = try XCTUnwrap(controller.currentTab)
    capture.start()
    engine.raiseDialog(in: tab, kind: .confirm, message: "Really?")
    XCTAssertFalse(capture.isCapturing)
    XCTAssertFalse(capture.canStart, "the dialog has the page")
  }

  func testAPromptSheetOfThePageEndsIt() throws {
    let tab = try XCTUnwrap(controller.currentTab)
    capture.start()
    _ = try XCTUnwrap(engine.raisePagePrompt(in: tab, .signIn(SignInPrompt(isSecure: true, userName: "robin"))))
    XCTAssertFalse(capture.isCapturing)
  }

  func testACrashEndsIt() throws {
    capture.start()
    engine.crash(try XCTUnwrap(controller.currentTab), status: .crashed)
    XCTAssertFalse(capture.isCapturing)
  }

  func testAnotherTabEndsIt() throws {
    let other = try XCTUnwrap(world.today.first { $0 != controller.currentNode })
    capture.start()
    let overlay = try overlay()
    controller.activate(node: other)
    XCTAssertFalse(capture.isCapturing)
    XCTAssertNil(overlay.superview)
  }

  func testTheKeyboardElsewhereInTheWindowEndsItAndStaysThere() throws {
    capture.start()
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    controller.window?.contentView?.addSubview(field)
    defer { field.removeFromSuperview() }
    controller.window?.makeFirstResponder(field)
    XCTAssertFalse(capture.isCapturing)
    XCTAssertNotNil(field.currentEditor())
  }

  func testAClosedWindowEndsIt() {
    capture.start()
    controller.close()
    XCTAssertFalse(capture.isCapturing)
  }

  func testTheFrameFollowsAWindowThatShrinks() throws {
    capture.start()
    let overlay = try overlay()
    try drag(from: CGPoint(x: overlay.bounds.maxX - 200, y: overlay.bounds.maxY - 150),
             to: CGPoint(x: overlay.bounds.maxX - 10, y: overlay.bounds.maxY - 10), on: overlay)
    controller.window?.setFrame(NSRect(x: 0, y: 0, width: 800, height: 560), display: false)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let page = try XCTUnwrap(overlay.page)
    XCTAssertEqual(overlay.frame, page.frame)
    XCTAssertTrue(overlay.bounds.contains(try XCTUnwrap(overlay.area)))
    XCTAssertTrue(overlay.bounds.contains(overlay.dock.frame))
  }

  // MARK: Full page

  func testTheFullPageShowsItsPartsAndIsSaved() async throws {
    engine.holdsFullPageParts = true
    capture.start()
    try overlay().dock.fullPageButton.performClick(nil)
    let panel = try XCTUnwrap(overlay().panel)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let before = panel.detailField.frame.height
    await suspendUntil("the first part") { panel.progress == FullPageProgress(part: 1, count: 3) }
    engine.finishFullPagePart()
    await suspendUntil("the second part") { panel.progress == FullPageProgress(part: 2, count: 3) }
    XCTAssertEqual(panel.detailField.stringValue,
                   "Part 2 of 3. Scroll stays where it is; the page is copied as it loads.")
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    let room = NSRect(x: 0, y: 0, width: panel.detailField.frame.width, height: 400)
    let needed = try XCTUnwrap(panel.detailField.cell).cellSize(forBounds: room).height
    XCTAssertGreaterThanOrEqual(panel.detailField.frame.height, needed, "the whole sentence shows")
    XCTAssertGreaterThan(panel.detailField.frame.height, before, "a line more than before the first part")
    XCTAssertEqual(panel.progressBar.fraction ?? 0, 1.0 / 3, accuracy: 0.001)
    engine.holdsFullPageParts = false
    engine.finishFullPagePart()
    await capture.work?.value
    XCTAssertFalse(capture.isCapturing)
    XCTAssertEqual(try size(pasteboard.data(forType: .png)), CGSize(width: 1200, height: 2160))
    XCTAssertEqual(controller.toasts.current?.text, "Copied, and saved to Captures")
  }

  func testStopAndEscEndTheFullPage() async throws {
    engine.holdsFullPageParts = true
    for stop in [true, false] {
      controller.captureFullPage(nil)
      let work = capture.work
      if stop { try overlay().panel?.stopButton.performClick(nil) } else { try press(kVK_Escape) }
      await work?.value
      XCTAssertFalse(capture.isCapturing)
    }
    XCTAssertNil(pasteboard.data(forType: .png))
    XCTAssertNil(controller.toasts.current)
  }

  func testStopHasTheKeyboardInTheFullPagePanel() async throws {
    engine.holdsFullPageParts = true
    controller.captureFullPage(nil)
    let work = capture.work
    XCTAssertTrue(controller.window?.firstResponder === (try overlay().panel?.stopButton))
    try press(kVK_Escape)
    await work?.value
    XCTAssertFalse(capture.isCapturing, "Esc still works")
  }

  /// Here only the crash itself ends it: the keyboard, which leaves for the crash page's Reload, is watched while a
  /// frame is chosen and not now.
  func testACrashEndsTheFullPageAtOnceAndSavesNothing() async throws {
    engine.holdsFullPageParts = true
    controller.captureFullPage(nil)
    await suspendUntil("the first part") { self.capture.overlay?.panel?.progress?.part == 1 }
    let work = try XCTUnwrap(capture.work)
    engine.crash(try XCTUnwrap(controller.currentTab), status: .crashed)
    XCTAssertFalse(capture.isCapturing)
    engine.holdsFullPageParts = false              // a capture that went on would come to its end here
    engine.finishFullPagePart()
    await work.value
    XCTAssertNil(pasteboard.data(forType: .png))
    XCTAssertTrue(files().isEmpty)
    XCTAssertNil(controller.toasts.current)
  }

  func testAPageThatGoesElsewhereMeanwhileIsNotSaved() async throws {
    engine.holdsFullPageParts = true
    controller.captureFullPage(nil)
    await suspendUntil("the first part") { self.capture.overlay?.panel?.progress?.part == 1 }
    engine.navigate(try XCTUnwrap(controller.currentTab), to: EngineWorld.url("elsewhere"))
    engine.finishFullPagePart()
    await capture.work?.value
    XCTAssertEqual(controller.toasts.current?.text, "Could not capture this page.")
    XCTAssertTrue(files().isEmpty)
  }

  /// Esc after Space on the dock's Capture: the button that had the keyboard is off by then.
  func testEscWorksWhileThePictureIsTakenFromTheDock() async throws {
    capture.start()
    let overlay = try overlay()
    controller.window?.makeFirstResponder(overlay.dock.captureButton)
    overlay.dock.captureButton.performClick(nil)
    let work = capture.work
    XCTAssertTrue(controller.window?.firstResponder === overlay.areaView)
    try press(kVK_Escape)
    await work?.value
    XCTAssertFalse(capture.isCapturing)
    XCTAssertNil(pasteboard.data(forType: .png))
    XCTAssertTrue(files().isEmpty)
  }

  // MARK: Private windows

  func testABlankWindowOffersNoFullPage() async throws { try await checkPrivateWindow { $0.makeBlank() } }
  func testAnIncognitoWindowOffersNoFullPage() async throws { try await checkPrivateWindow { $0.makeIncognito() } }

  /// The visible page can be captured there, the full page cannot, however it is asked for.
  private func checkPrivateWindow(_ make: (ShellWindowController) -> Void) async throws {
    let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: InMemoryEngine(), sidebar: source)
    self.set = set
    let window = set.openWindow(opensFirstTab: false)
    make(window)
    window.openPrivately(EngineWorld.url("private"))
    window.window?.contentView?.layoutSubtreeIfNeeded()
    window.pasteboard = pasteboard
    prepare(window.capture)

    XCTAssertTrue(window.validateMenuItem(menuItem(#selector(ShellWindowController.capturePage(_:)))))
    XCTAssertFalse(window.validateMenuItem(menuItem(#selector(ShellWindowController.captureFullPage(_:)))))
    window.captureFullPage(nil)
    XCTAssertFalse(window.capture.isCapturing)
    window.capturePage(nil)
    let overlay = try overlay(window.capture)
    XCTAssertEqual(overlay.dock.buttons.row.map(\.title), ["Cancel", "Capture"])
    window.captureFullPage(nil)
    XCTAssertTrue(window.capture.overlay === overlay, "nor from an open capture")
    try drag(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 220, y: 120), on: overlay)
    window.capture.capture()
    await window.capture.work?.value
    XCTAssertNotNil(pasteboard.data(forType: .png))
    let name = try XCTUnwrap(files().first).lastPathComponent
    XCTAssertNotNil(name.wholeMatch(of: /Capture [\d-]+ at [\d.]+\.png/), "only the time: \(name)")
  }

  // MARK: Small pages

  /// The narrowest split pane is 240 pt.
  func testTheDockAndThePanelFitANarrowPane() async throws {
    let page = try XCTUnwrap(engine.contentView(for: try XCTUnwrap(controller.currentTab)))
    capture.start()
    let overlay = try overlay()
    XCTAssertFalse(overlay.dock.fullPageButton.isHidden)
    controller.window?.makeFirstResponder(overlay.dock.fullPageButton)
    page.setFrameSize(NSSize(width: SplitLayout.minimumPaneLength, height: 500))
    capture.layoutDidFinish()
    XCTAssertEqual(overlay.bounds.width, 240)
    XCTAssertEqual(overlay.dock.buttons.row.map(\.title), ["Cancel", "Capture"])
    XCTAssertTrue(overlay.bounds.contains(overlay.dock.frame), "\(overlay.dock.frame)")
    XCTAssertTrue(controller.window?.firstResponder === overlay.areaView, "not on a button that is gone")
    XCTAssertTrue(capture.isCapturing)
    page.setFrameSize(NSSize(width: 600, height: 500))
    capture.layoutDidFinish()
    XCTAssertEqual(overlay.dock.buttons.row.map(\.title), ["Full Page", "Cancel", "Capture"], "room again")
    capture.cancel()

    engine.holdsFullPageParts = true
    page.setFrameSize(NSSize(width: SplitLayout.minimumPaneLength, height: SplitLayout.minimumPaneLength))
    capture.captureFullPage()
    let small = try self.overlay()
    let panel = try XCTUnwrap(small.panel)
    panel.show(FullPageProgress(part: 12, count: 30))
    panel.layoutSubtreeIfNeeded()
    XCTAssertFalse(panel.showsStrip)
    XCTAssertTrue(small.bounds.contains(panel.frame), "\(panel.frame)")
    for view in [panel.titleField, panel.detailField, panel.progressBar, panel.stopButton] as [NSView] {
      XCTAssertTrue(panel.bounds.contains(view.frame), "\(view)")
    }
    XCTAssertGreaterThanOrEqual(panel.titleField.frame.width, panel.titleField.intrinsicContentSize.width)
    XCTAssertGreaterThan(panel.stopButton.frame.minY, panel.progressBar.frame.maxY)
    let work = capture.work
    capture.cancel()
    await work?.value
  }

  // MARK: What the engine offers

  func testAnEngineWithoutCaptureOffersNone() throws {
    engine.offersPageCapture = false
    XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ShellWindowController.capturePage(_:)))))
    XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ShellWindowController.captureFullPage(_:)))))
    controller.capturePage(nil)
    controller.captureFullPage(nil)
    XCTAssertFalse(capture.isCapturing)
    XCTAssertFalse(capture.beginDrag(on: try XCTUnwrap(controller.currentTab), at: .zero))
  }

  func testAnEngineWithoutFullPagesShowsNoButtonForIt() throws {
    engine.capturesFullPage = false
    XCTAssertTrue(controller.validateMenuItem(menuItem(#selector(ShellWindowController.capturePage(_:)))))
    XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(ShellWindowController.captureFullPage(_:)))))
    capture.start()
    XCTAssertEqual(try overlay().dock.buttons.row.map(\.title), ["Cancel", "Capture"])
  }

  private func menuItem(_ action: Selector) -> NSMenuItem { NSMenuItem(title: "", action: action, keyEquivalent: "") }

  // MARK: Motion

  func testReduceMotionOnlyFades() throws {
    controller.window?.orderFrontRegardless()
    capture.start()
    XCTAssertNotNil(try overlay().dock.layer?.animation(forKey: PopoverMotion.scaleKey))
    XCTAssertNotNil(try overlay().scrim[0].animation(forKey: CaptureStyle.fadeKey))
    capture.cancel()
    capture.reduceMotion = { true }
    capture.start()
    XCTAssertNil(try overlay().dock.layer?.animation(forKey: PopoverMotion.scaleKey))
    XCTAssertNotNil(try overlay().dock.layer?.animation(forKey: PopoverMotion.fadeKey))
  }

  // MARK: Holding Command and Shift

  private let held: NSEvent.ModifierFlags = [.command, .shift]

  private func heldDrag() throws -> (CaptureDrag, page: NSView) {
    let page = try XCTUnwrap(engine.contentView(for: try XCTUnwrap(controller.currentTab)))
    let drag = CaptureDrag { [unowned self] event in
      controller.captureTab(at: event.locationInWindow).map { (capture, $0) }
    }
    return (drag, page)
  }

  func testAHeldDragCapturesOnRelease() async throws {
    let (drag, page) = try heldDrag()
    let down = try mouse(.leftMouseDown, CGPoint(x: 100, y: 100), in: page, flags: held)
    XCTAssertNil(drag.handle(down))
    XCTAssertNil(drag.handle(try mouse(.leftMouseDragged, CGPoint(x: 102, y: 100), in: page, flags: held)))
    XCTAssertFalse(capture.isCapturing, "not a drag yet")
    XCTAssertNil(drag.handle(try mouse(.leftMouseDragged, CGPoint(x: 300, y: 200), in: page, flags: held)))
    let overlay = try overlay()
    XCTAssertEqual(overlay.area?.size, CGSize(width: 200, height: 100))
    XCTAssertNil(overlay.dock.superview, "no dock: it is captured on release")
    XCTAssertNil(drag.handle(try mouse(.leftMouseUp, CGPoint(x: 300, y: 200), in: page, flags: held)))
    await capture.work?.value
    XCTAssertEqual(files().count, 1)
    XCTAssertFalse(capture.isCapturing)
  }

  /// The release of a held drag can go to another app: the next press must not leave the frame behind.
  func testANewPressEndsADragWhoseReleaseNeverCame() throws {
    let (drag, page) = try heldDrag()
    _ = drag.handle(try mouse(.leftMouseDown, CGPoint(x: 100, y: 100), in: page, flags: held))
    _ = drag.handle(try mouse(.leftMouseDragged, CGPoint(x: 300, y: 200), in: page, flags: held))
    XCTAssertTrue(capture.isCapturing)
    let next = try mouse(.leftMouseDown, CGPoint(x: 50, y: 50), in: page)
    XCTAssertTrue(drag.handle(next) === next)
    XCTAssertFalse(capture.isCapturing)
    XCTAssertNil(capture.overlay)
    XCTAssertNil(pasteboard.data(forType: .png))
  }

  /// The click goes through the app again, so the window's own monitor focuses the pane under it.
  func testAClickWithBothKeysFocusesTheOtherPane() throws {
    var sidebar = SidebarModel.Sidebar()
    let space = sidebar.addSpace(title: "Work")
    let split = try sidebar.addSplit(orientation: .horizontal, widthFactors: [0.5, 0.5], in: .today(space))
    let panes = try ["a", "b"].map { try sidebar.addTab(url: EngineWorld.url($0), title: $0, in: .split(split)) }
    // This monitor and the window's own run in any order: AppKit keeps none. Either way the click ends in the pane.
    weak var shown: ShellWindowController?
    let drag = CaptureDrag { event in
      shown.flatMap { window in window.captureTab(at: event.locationInWindow).map { (window.capture, $0) } }
    }
    drag.isOn = true
    defer { drag.isOn = false }
    let rig = EngineHarnessWindow(sidebar)
    defer { rig.controller.close() }
    let window = rig.controller
    shown = window
    window.showWindow(nil)
    window.activate(node: panes[0])
    window.window?.contentView?.layoutSubtreeIfNeeded()
    let other = try XCTUnwrap(window.engineTab(of: panes[1]))
    let page = try XCTUnwrap(rig.engine.contentView(for: other))
    let probe = ClickProbe(frame: page.bounds)
    page.addSubview(probe)
    let point = CGPoint(x: page.bounds.midX, y: page.bounds.midY)
    // The app's current event keeps the held keys after this test, and a later one would read them.
    defer {
      if let plain = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
        NSApp.postEvent(plain, atStart: true)
        _ = NSApp.nextEvent(matching: .applicationDefined, until: .distantPast, inMode: .default, dequeue: true)
      }
    }
    NSApp.sendEvent(try mouse(.leftMouseDown, point, in: page, flags: held))
    XCTAssertEqual(probe.presses, 0, "it waits for a drag")
    NSApp.sendEvent(try mouse(.leftMouseUp, point, in: page, flags: held))
    for _ in 0..<2 {
      let next = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: .distantPast, inMode: .default,
                                 dequeue: true)
      NSApp.sendEvent(try XCTUnwrap(next))
    }
    XCTAssertEqual(probe.presses, 1)
    XCTAssertEqual(probe.releases, 1)
    XCTAssertEqual(window.currentTab, other)
    XCTAssertFalse(window.capture.isCapturing)
  }

  func testAClickWithBothKeysReachesThePage() throws {
    let (drag, page) = try heldDrag()
    var back: [NSEvent] = []
    drag.putBack = { back += $0 }
    let point = CGPoint(x: 100, y: 100)
    let down = try mouse(.leftMouseDown, point, in: page, flags: held)
    let up = try mouse(.leftMouseUp, point, in: page, flags: held)
    XCTAssertNil(drag.handle(down))
    XCTAssertTrue(back.isEmpty)
    XCTAssertNil(drag.handle(up))
    XCTAssertTrue(back.count == 2 && back[0] === down && back[1] === up, "press and release, in this order")
    for event in back { XCTAssertTrue(drag.handle(event) === event, "left alone the second time") }
    XCTAssertFalse(capture.isCapturing)
    XCTAssertNil(drag.handle(down), "the next click is looked at again")
  }

  func testOtherPressesAreLeftAlone() throws {
    let (drag, page) = try heldDrag()
    let point = CGPoint(x: 100, y: 100)
    for flags: NSEvent.ModifierFlags in [[], .command, .shift, [.command, .shift, .option]] {
      let down = try mouse(.leftMouseDown, point, in: page, flags: flags)
      XCTAssertTrue(drag.handle(down) === down)
    }
    let sidebar = try mouse(.leftMouseDown, CGPoint(x: 20, y: 200), in: controller.sidebarController.view, flags: held)
    XCTAssertTrue(drag.handle(sidebar) === sidebar, "not on a page")
  }

  func testEscEndsAHeldDrag() async throws {
    let (drag, page) = try heldDrag()
    _ = drag.handle(try mouse(.leftMouseDown, CGPoint(x: 100, y: 100), in: page, flags: held))
    _ = drag.handle(try mouse(.leftMouseDragged, CGPoint(x: 300, y: 200), in: page, flags: held))
    let esc = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: held, timestamp: 0, windowNumber: 0, context: nil,
      characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Escape)))
    XCTAssertNil(drag.handle(esc))
    XCTAssertFalse(capture.isCapturing)
    XCTAssertNil(drag.handle(try mouse(.leftMouseUp, CGPoint(x: 300, y: 200), in: page, flags: held)))
    await capture.work?.value
    XCTAssertTrue(files().isEmpty)
  }

  /// Nothing listens until the setting is on and the engine captures.
  func testTheSettingTurnsTheDragOn() throws {
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source)
    self.set = set
    let settings = AppSettings.ephemeral()
    set.applyKeyHolds(settings)
    XCTAssertFalse(set.captureDrag.isListening)
    settings.capturesOnHeldDrag = true
    engine.offersPageCapture = false
    set.applyKeyHolds(settings)
    XCTAssertFalse(set.captureDrag.isListening)
    engine.offersPageCapture = true
    set.applyKeyHolds(settings)
    XCTAssertTrue(set.captureDrag.isListening)
    settings.capturesOnHeldDrag = false
    set.applyKeyHolds(settings)
    XCTAssertFalse(set.captureDrag.isListening)
  }

  // MARK: Little Arkt

  func testLittleArktCapturesWithItsOpenButtonNeutral() async throws {
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source)
    self.set = set
    set.captureFolder = CaptureFolder(url: folder)
    set.littleArktReduceMotion = { true }
    set.littleArktConfigure = { little in little.drivesDisplayLink = false }
    let little = set.openLittleArkt(url: EngineWorld.url("little"))
    little.finishMotion()
    little.window.contentView?.layoutSubtreeIfNeeded()
    little.pasteboard = pasteboard
    XCTAssertEqual(little.capture.folder.url, folder, "the set hands it the folder")
    prepare(little.capture)
    XCTAssertTrue(little.topBar.usesAccent)

    XCTAssertTrue(little.window.tryToPerform(#selector(ShellWindowController.capturePage(_:)), with: nil))
    let overlay = try overlay(little.capture)
    XCTAssertFalse(little.topBar.usesAccent, "Capture is the one main button")
    try drag(from: CGPoint(x: 20, y: 60), to: CGPoint(x: 220, y: 160), on: overlay)
    try press(kVK_Return, in: little.window)
    await little.capture.work?.value
    XCTAssertTrue(little.topBar.usesAccent)
    XCTAssertEqual(files().count, 1)
    XCTAssertEqual(little.card.toastView?.isShowingToast, true)

    little.capture.start()
    little.requestClose(withMotion: false)
    XCTAssertFalse(little.capture.isCapturing)
  }

  func testACrashEndsItInLittleArkt() throws {
    let engine = InMemoryEngine()
    let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source)
    self.set = set
    set.littleArktReduceMotion = { true }
    set.littleArktConfigure = { little in little.drivesDisplayLink = false }
    let little = set.openLittleArkt(url: EngineWorld.url("little"))
    little.finishMotion()
    little.window.contentView?.layoutSubtreeIfNeeded()
    prepare(little.capture)
    little.capture.start()
    XCTAssertTrue(little.capture.isCapturing)
    engine.crash(try XCTUnwrap(little.shownTab), status: .crashed)
    XCTAssertFalse(little.capture.isCapturing)
  }

  func testAPrivateLittleArktOffersNoFullPage() throws {
    let source = ModelSidebarSource(sidebar: try EngineWorld.make().sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: InMemoryEngine(), sidebar: source)
    self.set = set
    set.littleArktReduceMotion = { true }
    set.littleArktConfigure = { little in little.drivesDisplayLink = false }
    let little = set.openLittleArkt(url: EngineWorld.url("little"))
    little.isPrivate = true
    little.finishMotion()
    little.window.contentView?.layoutSubtreeIfNeeded()
    prepare(little.capture)
    little.captureFullPage(nil)
    XCTAssertFalse(little.capture.isCapturing)
    little.capturePage(nil)
    XCTAssertEqual(try overlay(little.capture).dock.buttons.row.map(\.title), ["Cancel", "Capture"])
  }

  // MARK: Toast

  func testTheToastShowsThePictureInTheGlyphsPlace() async throws {
    capture.start()
    capture.capture()
    await capture.work?.value
    let toast = try XCTUnwrap(controller.toasts.view as? ToastView)
    toast.superview?.layoutSubtreeIfNeeded()
    toast.layoutSubtreeIfNeeded()
    XCTAssertTrue(toast.glyphView.isHidden)
    XCTAssertFalse(toast.pictureLayer.isHidden)
    XCTAssertEqual(toast.pictureLayer.frame.size, CGSize(width: 28, height: 20))
    XCTAssertLessThan(toast.pictureLayer.frame.maxX, toast.label.frame.minX + 3)
    XCTAssertTrue(toast.showsWholeText)
    XCTAssertEqual(toast.actionButton.style, .quiet)
    controller.toasts.show(Toast(text: "Restored"))
    XCTAssertTrue(toast.pictureLayer.isHidden)
    controller.toasts.show(Toast(text: "Archived", actionTitle: "Undo"))
    XCTAssertEqual(toast.actionButton.style, .neutral)
  }
}

private final class ClickProbe: NSView {
  var presses = 0
  var releases = 0
  /// The test's app is not the active one, and its window not key.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { presses += 1 }
  override func mouseUp(with event: NSEvent) { releases += 1 }
}
