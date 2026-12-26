import AppKit
import EngineAPI
import XCTest
@testable import ShellUI

/// The shared dialog (alerts design 3): layout, buttons and keys, and its three hosts.
@MainActor
final class DialogTests: XCTestCase {
  /// A logout that starts while the quit question is up answers Quit, so the question never holds it up (#1069).
  func testALogoutAnswersTheQuitQuestion() {
    _ = NSApplication.shared
    let alert = DialogAlert(content: .quitUnsaved())
    alert.panel.alphaValue = 0                         // nothing to see on screen
    let center = NotificationCenter()
    let gate = QuitWarningGate(powerOff: center)
    var activations = 0
    gate.activate = { activations += 1 }
    XCTAssertEqual(gate.begin(.init(warns: true)), .ask(.quit(windowIsOpen: true)))
    RunLoop.main.perform(inModes: [.common]) {
      center.post(name: NSWorkspace.willPowerOffNotification, object: nil)
    }
    var gaveUp = false
    let rescue = Timer(timeInterval: 10, repeats: false) { _ in
      MainActor.assumeIsolated {
        gaveUp = true
        alert.close(answering: .cancel)
      }
    }
    RunLoop.main.add(rescue, forMode: .common)         // only so that a broken build fails instead of hanging
    XCTAssertTrue(gate.show(alert))
    XCTAssertEqual(activations, 1, "Arkt comes to the front before it asks (#928)")
    XCTAssertTrue(alert.panel.preventsApplicationTerminationWhenModal, "a second quit would wait inside the alert")
    let late = DialogAlert(content: .quitUnsaved())
    late.panel.alphaValue = 0
    RunLoop.main.perform(inModes: [.modalPanel]) { [weak late] in late?.close(answering: .cancel) }
    XCTAssertTrue(gate.show(late), "a question about to open does not open")
    rescue.invalidate()
    XCTAssertFalse(gaveUp)
    XCTAssertFalse(alert.panel.isVisible)
  }

  /// The quit event of a logout can come first, without the notification (#975).
  func testTheSystemsQuitAnswersTheOpenQuitQuestion() {
    let alert = DialogAlert(content: .quitWarning)
    alert.panel.alphaValue = 0
    let gate = QuitWarningGate(powerOff: NotificationCenter())
    gate.activate = {}
    XCTAssertEqual(gate.begin(.init(warns: true)), .ask(.quit(windowIsOpen: true)))
    var second: QuitWarningGate.Decision?
    RunLoop.main.perform(inModes: [.modalPanel]) {
      MainActor.assumeIsolated { second = gate.begin(.init(isSystem: true)) }
    }
    let rescue = Timer(timeInterval: 10, repeats: false) { _ in
      MainActor.assumeIsolated { alert.close(answering: .cancel) }
    }
    RunLoop.main.add(rescue, forMode: .common)         // only so that a broken build fails instead of hanging
    XCTAssertTrue(gate.show(alert))
    rescue.invalidate()
    XCTAssertEqual(second, .wait)
    XCTAssertFalse(alert.panel.isVisible)
  }

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  private static let failure = DialogContent.launchFailure(errorCode: "SQLiteError 11")

  /// Launch failure: the 56 pt app icon above the title, Try Again the mustard Return default on the trailing edge,
  /// Quit neutral to its left, Show Data Folder a quiet link at the leading edge, the error code its own line.
  func testTheLaunchAlertLayout() throws {
    let view = DialogSheetView(content: Self.failure)
    let height = view.layoutContent(width: 420)
    view.frame = NSRect(x: 0, y: 0, width: 420, height: height)
    let icon = try XCTUnwrap(view.iconView)
    XCTAssertEqual(icon.frame, NSRect(x: 20, y: 20, width: 56, height: 56))
    XCTAssertGreaterThan(view.titleField.frame.minY, icon.frame.maxY, "the title stacks under the icon")
    XCTAssertEqual(view.titleField.frame.minX, 18, "a label starts its text 2 in, so the text is at 20")
    XCTAssertEqual(view.paragraphFields.map(\.stringValue),
                   ["Nothing was changed. Try again, or show the data folder.", "Error: SQLiteError 11"])
    let tryAgain = view.primaryButton
    let quit = try XCTUnwrap(view.cancelButton)
    let link = try XCTUnwrap(view.footerLinkButton)
    XCTAssertEqual(tryAgain.style, .primary)
    XCTAssertEqual(tryAgain.keyEquivalent, "\r")
    XCTAssertEqual(quit.keyEquivalent, "")
    XCTAssertEqual(tryAgain.frame.maxX, 400)
    XCTAssertEqual(quit.frame.maxX, tryAgain.frame.minX - 8)
    XCTAssertEqual(tryAgain.frame.height, 28)
    XCTAssertGreaterThanOrEqual(quit.frame.width, 64)
    XCTAssertEqual(link.frame.minX + ControlStyle.normal.padding, 20, "its text starts where the text above does")
    XCTAssertEqual(link.frame.midY, tryAgain.frame.midY, accuracy: 1)
    XCTAssertEqual(height, tryAgain.frame.maxY + 20)
    XCTAssertTrue(view.initialFocus === tryAgain, "focus starts on the default button")
    XCTAssertEqual(view.accessibilityRole(), .group)
    XCTAssertEqual(view.accessibilityLabel(), "Arkt couldn't open its data")
  }

  /// Labels that do not fit side by side stack whole, the action on top and Cancel at the bottom, and Tab follows what
  /// one sees (#1196).
  func testLongLabelsStackAndNeverTruncate() throws {
    let content = DialogContent(title: "Move them?", paragraphs: [.init("Text")],
                                primaryTitle: "Move Every Open Tab There", secondaryTitle: "Copy Them",
                                cancelTitle: "Keep Every Open Tab Where It Is", width: 320)
    let view = DialogSheetView(content: content)
    view.frame = NSRect(x: 0, y: 0, width: 320, height: view.layoutContent(width: 320))
    let action = view.primaryButton
    let extra = try XCTUnwrap(view.secondaryButton), cancel = try XCTUnwrap(view.cancelButton)
    XCTAssertEqual([action, extra, cancel].map(\.frame.width), [280, 280, 280])
    XCTAssertEqual(extra.frame.minY, action.frame.maxY + 8)
    XCTAssertEqual(cancel.frame.minY, extra.frame.maxY + 8)
    for button in [action, extra, cancel] {
      XCTAssertLessThanOrEqual(button.intrinsicContentSize.width, button.frame.width, "\(button.title) is whole")
    }
    XCTAssertTrue(action.nextKeyView === extra && extra.nextKeyView === cancel && cancel.nextKeyView === action)
  }

  func testTabFollowsTheRow() throws {
    let view = DialogSheetView(content: .crashReportAsk)
    _ = view.layoutContent(width: 420)
    let row = [try XCTUnwrap(view.secondaryButton), try XCTUnwrap(view.cancelButton), view.primaryButton]
    XCTAssertEqual(row.map(\.frame.minX), row.map(\.frame.minX).sorted())
    XCTAssertTrue(row[0].nextKeyView === row[1] && row[1].nextKeyView === row[2])
    XCTAssertEqual(row.map(\.style), [.neutral, .neutral, .primary], "one main button, the action")
  }

  /// The crash report ask (#129) in its sheet: Send is the main button and the Return default on the trailing edge,
  /// Don't Send directly left of it and Always Send before that, all inside the 420 pt width, nothing clipped.
  func testTheCrashReportAskLaysOutThreeAnswers() throws {
    let view = DialogSheetView(content: .crashReportAsk)
    let height = view.layoutContent(width: 420)
    view.frame = NSRect(x: 0, y: 0, width: 420, height: height)
    let send = view.primaryButton
    let always = try XCTUnwrap(view.secondaryButton)
    let dont = try XCTUnwrap(view.cancelButton)
    XCTAssertEqual(send.style, .primary)
    XCTAssertEqual(send.keyEquivalent, "\r")
    XCTAssertEqual(send.frame.maxX, 400)
    XCTAssertEqual(dont.frame.maxX, send.frame.minX - 8)
    XCTAssertEqual(always.frame.maxX, dont.frame.minX - 8)
    XCTAssertGreaterThanOrEqual(always.frame.minX, 20, "the row fits the sheet")
    XCTAssertEqual(view.paragraphFields.count, 2)
    for field in view.paragraphFields {
      XCTAssertLessThanOrEqual(field.frame.maxX, 402)
      XCTAssertLessThanOrEqual(field.frame.maxY, send.frame.minY)
    }
    XCTAssertEqual(view.titleField.stringValue, "Arkt quit unexpectedly. Send a report?")
    XCTAssertTrue(view.initialFocus === send)
  }

  /// Each answer reports itself once: Send primary, Always Send secondary, Don't Send cancel (Escape).
  func testTheCrashReportAskAnswers() {
    let view = DialogSheetView(content: .crashReportAsk)
    var answers: [DialogContent.Answer] = []
    view.onAnswer = { answers.append($0) }
    view.primaryButton.performClick(nil)
    view.secondaryButton?.performClick(nil)
    view.cancelButton?.performClick(nil)
    XCTAssertEqual(answers, [.primary, .secondary, .cancel])
  }

  /// A 32 pt icon sits beside the title (5 pt lower), and the body is indented 44 under it.
  func testABesideIconIndentsTheBody() throws {
    let prompt = SpaceRemovalPrompt(space: UUID(), title: "Work", hasItems: true)
    let content = prompt.dialogContent(pinnedTabs: 3, todayTabs: 3,
                                       theme: SpaceThemeInfo(baseColors: [.srgb(hex: 0x3B82F6)], isDark: false),
                                       icon: nil)
    let view = DialogSheetView(content: content)
    _ = view.layoutContent(width: 420)
    let icon = try XCTUnwrap(view.iconView)
    XCTAssertEqual(icon.frame, NSRect(x: 20, y: 20, width: 32, height: 32))
    XCTAssertEqual(view.titleField.frame.minX, 62)
    XCTAssertEqual(view.titleField.frame.minY, 25)
    for field in view.paragraphFields { XCTAssertEqual(field.frame.minX, 62) }
    XCTAssertNil(view.footerLinkButton)
    XCTAssertTrue(view.initialFocus === view.cancelButton, "no default: focus starts on Cancel")
  }

  /// The buttons answer; the footer link does not.
  func testButtonsAnswerAndTheLinkDoesNot() throws {
    let view = DialogSheetView(content: Self.failure)
    var answers: [DialogContent.Answer] = []
    var links = 0
    view.onAnswer = { answers.append($0) }
    view.onFooterLink = { links += 1 }
    view.primaryButton.performClick(nil)
    view.cancelButton?.performClick(nil)
    view.footerLinkButton?.performClick(nil)
    XCTAssertEqual(answers, [.primary, .cancel])
    XCTAssertEqual(links, 1)
    XCTAssertFalse(view.escape(), "the launch alert ignores Escape")
  }

  /// A page's dialog hangs from the page's top edge: the panel's upper corners lie above its window, its content fills
  /// the window.
  func testAHungDialogShowsOnlyItsLowerCorners() throws {
    let panel = DialogPanel(content: DialogContent(title: "example.com says", primaryTitle: "OK"))
    let frameView = try XCTUnwrap(panel.container as? DialogFrameView)
    let body = frameView.body
    XCTAssertEqual(body.frame.minY, 0)
    XCTAssertGreaterThanOrEqual(body.frame.maxY, frameView.bounds.maxY + 16)
    XCTAssertEqual(panel.view.convert(panel.view.bounds, to: frameView), frameView.bounds)
  }

  /// The app-modal alert: a borderless dialog window that shows the shared panel, Escape ignored; its entrance
  /// scales about the center on a spring with a fade (Reduce Motion: the fade only). Not run modally here.
  func testTheAppModalAlertPanel() throws {
    let alert = DialogAlert(content: Self.failure)
    XCTAssertEqual(alert.panel.accessibilitySubrole(), .dialog)
    XCTAssertTrue(alert.panel.styleMask.contains(.borderless))
    let frameView = try XCTUnwrap(alert.container as? DialogFrameView)
    XCTAssertFalse(alert.panel.isOpaque)
    XCTAssertEqual(frameView.body.clip.layer?.cornerRadius, 16)
    XCTAssertEqual(frameView.body.frame, frameView.bounds)
    alert.reduceMotion = { false }
    alert.enter()
    XCTAssertTrue(alert.container.layer?.animation(forKey: "dialogTransform") is CASpringAnimation)
    XCTAssertNotNil(alert.container.layer?.animation(forKey: "dialogFade"))
    alert.container.layer?.removeAllAnimations()
    alert.reduceMotion = { true }
    alert.enter()
    XCTAssertNil(alert.container.layer?.animation(forKey: "dialogTransform"))
    XCTAssertNotNil(alert.container.layer?.animation(forKey: "dialogFade"))
    var links = 0
    alert.onFooterLink = { links += 1 }
    alert.view.footerLinkButton?.performClick(nil)
    XCTAssertEqual(links, 1)
    alert.panel.cancelOperation(nil)
    XCTAssertNil(alert.answer, "Escape does not answer the launch alert")
    alert.view.primaryButton.performClick(nil)
    XCTAssertEqual(alert.answer, .primary)
  }

  /// Every sheet on `DialogSheet` (#728): Delete Space, Clear Archive, the dangerous download, the extension remove
  /// sheet and the crash report ask. Each window keeps AppKit's role (a window, then a sheet while it hangs from its
  /// parent) and reports the dialog subrole throughout, so VoiceOver reads an alert dialog. The title, the description
  /// and the reading order (title, subtitle, body, checkbox, footer link, then the answers) stay as they were, and
  /// focus starts where it did.
  func testEverySheetIsADialogThatReadsTitleThenBodyThenAnswers() throws {
    let space = SpaceRemovalPrompt(space: UUID(), title: "Work", hasItems: true)
      .dialogContent(pinnedTabs: 3, todayTabs: 3,
                     theme: SpaceThemeInfo(baseColors: [.srgb(hex: 0x3B82F6)], isDark: false), icon: nil)
    let download = DownloadItem(url: URL(string: "https://files.example/a.zip")!, filename: "a.zip",
                                dangerType: .dangerousFile)
    let copy = ArchiveKeptCopy(id: "a", date: Date())
    let sheets: [(name: String, sheet: DialogSheet)] = [
      ("Delete Space", DialogSheet(content: space)),
      ("Clear Archive", ArchiveClearSheet(count: 12, hiddenByFilters: true).sheet),
      ("Clear Archive, a kept copy", ArchiveClearSheet(count: 12, hiddenByFilters: true, keptCopies: [copy]).sheet),
      ("Delete the kept copy", ArchiveClearSheet(count: 0, hiddenByFilters: false, keptCopies: [copy]).sheet),
      ("Dangerous download", DownloadDangerSheet(item: download, folderName: "Downloads").sheet),
      ("Extension remove", ExtensionRemoveSheet(action: ExtensionAction(id: "a", name: "A")).sheet),
      ("Crash report ask", DialogSheet(content: .crashReportAsk)),
      ("Reset settings", DialogSheet(content: SettingsWindowController.resetSettingsContent)),
    ]
    let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled],
                          backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    defer { parent.close() }
    for (name, sheet) in sheets {
      let window = try XCTUnwrap(sheet.window, name)
      let view = sheet.view
      let content = sheet.content
      XCTAssertEqual(window.accessibilityRole(), .window, name)
      XCTAssertEqual(window.accessibilitySubrole(), .dialog, name)
      XCTAssertEqual(window.accessibilityLabel(), content.title, name)
      sheet.begin(on: parent)
      XCTAssertTrue(parent.attachedSheet === window, name)
      XCTAssertEqual(window.accessibilityRole(), .sheet, "\(name): AppKit's sheet role while it hangs from its parent")
      XCTAssertEqual(window.accessibilitySubrole(), .dialog, "\(name): the subrole while it is a sheet")
      XCTAssertEqual(window.accessibilityLabel(), content.title, name)
      XCTAssertEqual(view.accessibilityRole(), .group, name)
      XCTAssertEqual(view.accessibilityLabel(), content.title, name)
      XCTAssertEqual(view.accessibilityHelp(), content.accessibilityDescription, name)
      XCTAssertEqual(view.titleField.stringValue, content.title, name)
      // Reading order: the subviews in the order VoiceOver walks them.
      let reading: [NSView] = [view.titleField, view.subtitleField, view.bodyScroll].compactMap { $0 }
        + (view.bodyScroll == nil ? view.paragraphFields : [])
        + [view.checkbox, view.footerLinkButton, view.cancelButton, view.secondaryButton,
           view.primaryButton].compactMap { $0 }
      let indices = try reading.map { part in try XCTUnwrap(view.subviews.firstIndex { $0 === part }, name) }
      XCTAssertEqual(indices, indices.sorted(), "\(name): title, then body, then the answers")
      XCTAssertEqual(view.paragraphFields.map(\.stringValue), content.paragraphs.map(\.text), name)
      XCTAssertTrue(window.firstResponder === view.initialFocus, "\(name): focus starts where it did")
      sheet.dismiss()
      XCTAssertNil(parent.attachedSheet, name)
    }
  }

  /// The anchored panel: on the anchor's top edge, 12 pt from its leading one, a non-activating child of the window, a
  /// spring entrance; Escape answers Cancel and leaves at once.
  func testTheAnchoredPanel() throws {
    // Both inside the screen: on a CI runner's small screen AppKit moves a parent that does not fit, and its child
    // panel moves with it.
    let screen = try XCTUnwrap(NSScreen.main?.visibleFrame)
    let parent = NSWindow(contentRect: NSRect(x: screen.minX, y: screen.minY, width: 700, height: screen.height / 2),
                          styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    let content = DialogContent(title: "example.com wants to", paragraphs: [.init("Know your location")],
                                primaryTitle: "Allow", cancelTitle: "Never Allow", defaultButton: .none, width: 320)
    let panel = DialogPanel(content: content)
    panel.reduceMotion = { false }
    let anchor = NSRect(x: screen.minX + 40, y: screen.minY + 20, width: 600, height: min(600, screen.height - 40))
    panel.show(over: parent, anchoredTo: anchor)
    XCTAssertEqual(panel.panel.frame.minX, anchor.minX + 12)
    XCTAssertEqual(panel.panel.frame.maxY, anchor.maxY)
    XCTAssertTrue(panel.panel.styleMask.contains(.nonactivatingPanel))
    XCTAssertTrue(panel.panel.parent === parent)
    let frameView = try XCTUnwrap(panel.container as? DialogFrameView)
    XCTAssertEqual(frameView.body.clip.layer?.cornerRadius, 16)
    panel.resize(width: 280)
    XCTAssertEqual(frameView.body.frame.width, 280, "the panel follows a new size at once")
    XCTAssertEqual(panel.view.frame.size, frameView.bounds.size)
    panel.resize(width: 320)
    XCTAssertTrue(panel.container.layer?.animation(forKey: "dialogTransform") is CASpringAnimation)
    var answers: [DialogContent.Answer] = []
    panel.onAnswer = { answers.append($0) }
    panel.panel.cancelOperation(nil)
    XCTAssertEqual(answers, [.cancel])
    XCTAssertNil(panel.panel.parent, "a keyboard answer takes the panel down at once")
    XCTAssertFalse(panel.panel.isVisible)
    parent.close()
  }
}
