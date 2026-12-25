import AppKit
import XCTest
@testable import ShellUI

/// Arkt > About Arkt (#71).
@MainActor
final class AboutWindowTests: XCTestCase {
  private var controller: AboutWindowController!
  private var opened: [URL] = []
  private var canOpen = true

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
  }

  override func tearDown() async throws {
    controller?.close()
    controller = nil
  }

  private func open(_ info: AboutInfo = .example) -> AboutWindowController {
    controller = AboutWindowController(info: info, canOpenWebsite: { [unowned self] in canOpen },
                                       openWebsite: { [unowned self] in opened.append($0) })
    controller.show()
    controller.content.layoutSubtreeIfNeeded()
    return controller
  }

  private func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                   windowNumber: 0, context: nil, characters: characters,
                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
  }

  func testTheWindowShowsTheVersionsAndTheMark() throws {
    let about = open(), window = try XCTUnwrap(about.window), view = about.content
    XCTAssertTrue(window.isVisible)
    XCTAssertEqual(window.title, "About Arkt")
    XCTAssertEqual(view.frame.size, NSSize(width: 480, height: 300))
    XCTAssertEqual(view.versionLabel.stringValue, "Version 0.1.0 (2)")
    XCTAssertEqual(view.chromiumLabel.stringValue, "Chromium 142.0.7444.0")
    XCTAssertEqual(view.websiteButton.title, "arkt.dev")
    XCTAssertNotNil(ArktMarkView.artwork)
    XCTAssertEqual(view.markView.frame, NSRect(x: 260, y: 44, width: 176, height: 167))
    XCTAssertEqual(view.websiteButton.frame.maxY, 272)
    XCTAssertEqual(window.standardWindowButton(.closeButton)?.isHidden, false)
    XCTAssertEqual(window.standardWindowButton(.zoomButton)?.isHidden, true)
    XCTAssertFalse(window.styleMask.contains(.resizable))
  }

  /// Where the wordmark's letters are in the window, without the artwork's empty space.
  private func drawnLetters(of view: AboutView) -> CGRect {
    let frame: CGRect = view.wordmarkView.frame
    let letters: CGRect = AboutView.wordmarkLetters
    let scale: CGFloat = frame.width / AboutView.wordmarkArtwork.width
    let x: CGFloat = letters.minX * scale
    let y: CGFloat = letters.minY * scale
    let width: CGFloat = letters.width * scale
    let height: CGFloat = letters.height * scale
    return CGRect(x: frame.minX + x, y: frame.minY + y, width: width, height: height)
  }

  /// The letters stand where the text does, 34 high, at the design's place.
  func testTheWordmarkLinesUpWithTheText() throws {
    let view = open().content
    let drawn = drawnLetters(of: view)
    XCTAssertEqual(drawn.minX, 28, accuracy: 0.01)
    XCTAssertEqual(drawn.minY, 136, accuracy: 0.01)
    XCTAssertEqual(drawn.height, 34, accuracy: 0.01)
    XCTAssertLessThan(drawn.maxX, view.markView.frame.minX)

    // The artwork really has its letters there.
    let letters = AboutView.wordmarkLetters
    let image = try XCTUnwrap(AboutView.wordmark), bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 360, pixelsHigh: 152, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: 360, height: 152))
    NSGraphicsContext.restoreGraphicsState()
    var ink = CGRect.null
    for y in 0..<152 {
      for x in 0..<360 where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
        ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
      }
    }
    let half = CGAffineTransform(scaleX: 0.5, y: 0.5)
    let found: CGRect = ink.applying(half)
    XCTAssertEqual(found.minX, letters.minX, accuracy: 1)
    XCTAssertEqual(found.minY, letters.minY, accuracy: 1)
    XCTAssertEqual(found.width, letters.width, accuracy: 1)
    XCTAssertEqual(found.height, letters.height, accuracy: 1)
  }

  func testWithoutTheEngineTheLinesMoveDown() throws {
    let full: CGRect = drawnLetters(of: open().content)
    controller.close()
    let view = open(AboutInfo(infoDictionary: ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "2"])).content
    XCTAssertTrue(view.chromiumLabel.isHidden)
    XCTAssertEqual(full.minY, 136, accuracy: 0.01)
    XCTAssertEqual(drawnLetters(of: view).minY, 155, accuracy: 0.01)
    XCTAssertEqual(view.versionLabel.frame.maxY, 226, accuracy: 0.01)
    XCTAssertEqual(view.websiteButton.frame.minY, 244, accuracy: 0.01)
  }

  func testAskingAgainKeepsTheOneWindowWhereItIs() throws {
    let about = open(), window = try XCTUnwrap(about.window)
    window.setFrameOrigin(NSPoint(x: 120, y: 140))
    let origin = window.frame.origin
    about.show()
    XCTAssertEqual(window.frame.origin, origin)
    XCTAssertTrue(window.isVisible)
    XCTAssertEqual(NSApp.windows.filter { $0 is AboutWindow && $0.isVisible }, [window])
  }

  func testEscapeAndCommandWClose() throws {
    let about = open(), window = try XCTUnwrap(about.window)
    window.sendEvent(try key("\u{1B}", code: 53))
    XCTAssertFalse(window.isVisible)
    about.show()
    XCTAssertTrue(window.isVisible)
    XCTAssertTrue(window.performKeyEquivalent(with: try key("w", code: 13, .command)))
    XCTAssertFalse(window.isVisible)
    about.show()
    XCTAssertFalse(window.performKeyEquivalent(with: try key("w", code: 13, [.command, .shift])), "the menu's")
    // With the versions selected, their editor has the focus.
    window.makeFirstResponder(about.content.versionLabel)
    window.firstResponder?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    XCTAssertFalse(window.isVisible)
  }

  func testTheButtonOpensTheWebsiteOnceThereIsABrowser() throws {
    canOpen = false
    let about = open(), button = about.content.websiteButton
    XCTAssertFalse(button.isEnabled)
    button.performClick(nil)
    XCTAssertEqual(opened, [])
    canOpen = true
    about.show()
    XCTAssertTrue(button.isEnabled)
    button.performClick(nil)
    XCTAssertEqual(opened, [URL(string: "https://arkt.dev")])
    XCTAssertTrue(try XCTUnwrap(about.window).isVisible)
  }

  func testNothingHasTheFocusOnOpening() throws {
    let about = open(), window = try XCTUnwrap(about.window)
    XCTAssertTrue(window.firstResponder === window)
    about.close()
    about.show()
    XCTAssertTrue(window.firstResponder === window, "opened again")
  }

  /// The version lines can be selected with the pointer, but are no stops of their own. The button is one only with
  /// keyboard navigation on (System Settings), as every button.
  func testTabGoesToTheButtonAndNotToTheVersions() throws {
    let about = open(), window = try XCTUnwrap(about.window)
    for step in 1...3 {
      window.selectNextKeyView(nil)
      let focused = window.firstResponder
      XCTAssertFalse(focused is NSText, "Tab \(step) went to a version line")
      XCTAssertFalse(focused === about.content.versionLabel, "Tab \(step) went to the version")
      XCTAssertFalse(focused === about.content.chromiumLabel, "Tab \(step) went to the Chromium version")
      if NSApp.isFullKeyboardAccessEnabled {
        XCTAssertTrue(focused === about.content.websiteButton, "Tab \(step)")
      }
    }
  }

  func testVoiceOverReadsTheNameTheVersionsAndTheButton() throws {
    let view = open().content
    // VoiceOver gets a control's cell.
    XCTAssertEqual(view.wordmarkView.cell?.accessibilityLabel(), "Arkt")
    XCTAssertEqual(view.wordmarkView.cell?.accessibilityRole(), .image)
    XCTAssertEqual(view.versionLabel.cell?.accessibilityValue() as? String, "Version 0.1.0 (2)")
    XCTAssertEqual(view.websiteButton.cell?.accessibilityHelp(), "Opens in a new tab")
    XCTAssertEqual(view.websiteButton.cell?.accessibilityIdentifier(), AXID.About.website)
    let shown = NSAccessibility.unignoredChildren(from: view.subviews)
    XCTAssertEqual(shown.count, 4, "the wordmark, two lines and the button; not the mark")
  }

  func testTheColorsFollowTheAppearance() throws {
    let about = open(), view = about.content, window = try XCTUnwrap(about.window)
    for (name, flavor) in [(NSAppearance.Name.aqua, ThemeFlavor.light), (.darkAqua, .dark)] {
      window.appearance = NSAppearance(named: name)
      XCTAssertEqual(view.layer?.backgroundColor, BrandTokens.surfaceBrand.resolve(flavor).cgColor)
      XCTAssertEqual(color(of: view.versionLabel), ShellTokens.primaryText.resolve(flavor).nsColor())
      XCTAssertEqual(view.wordmarkView.contentTintColor, BrandTokens.brandTextPrimary.resolve(flavor).nsColor())
      XCTAssertEqual(color(of: view.chromiumLabel), ShellTokens.secondaryText.resolve(flavor).nsColor())
    }
  }

  private func color(of label: NSTextField) -> NSColor? {
    label.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
  }

  /// A long version, as a development build of the engine can have, wraps: the column grows upward, clear of the mark.
  func testALongVersionWrapsUpward() throws {
    let long = "142.0.7444.0-development-with-a-long-name"
    let view = open(AboutInfo(infoDictionary: ["CFBundleShortVersionString": "0.1.0",
                                               "ArktEngineFrameworkVersion": long])).content
    XCTAssertEqual(view.chromiumLabel.frame.height, 2 * 19)
    XCTAssertEqual(view.chromiumLabel.frame.maxY, 226)
    XCTAssertEqual(view.versionLabel.frame.maxY, view.chromiumLabel.frame.minY)
    XCTAssertEqual(view.versionLabel.frame.height, 19)
    XCTAssertLessThanOrEqual(view.chromiumLabel.frame.maxX, view.markView.frame.minX - 14)
  }

  func testRightToLeftTheMarkAndTheColumnChangeSides() throws {
    let view = open().content, wide = view.wordmarkView.frame
    view.userInterfaceLayoutDirection = .rightToLeft
    view.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.markView.frame, NSRect(x: 44, y: 44, width: 176, height: 167))
    XCTAssertEqual(view.websiteButton.frame.maxX, 452)
    XCTAssertEqual(drawnLetters(of: view).maxX, 452, accuracy: 0.01)
    XCTAssertEqual(view.wordmarkView.frame.size, wide.size)
    let style = view.versionLabel.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
    XCTAssertEqual((style as? NSParagraphStyle)?.alignment, .right)
  }

  func testReturnPressesTheButton() throws {
    let window = try XCTUnwrap(open().window)
    XCTAssertTrue(window.performKeyEquivalent(with: try key("\r", code: 36)))
    XCTAssertEqual(opened, [AboutWindowController.website])
    XCTAssertTrue(window.isVisible)
  }
}

extension AboutInfo {
  static let example = AboutInfo(infoDictionary: ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "2",
                                                  "ArktEngineFrameworkVersion": "142.0.7444.0"])
}
