import AppKit
import EngineAPI
import EngineAPITestSupport
@testable import CoreBridge
import SidebarModel
import XCTest
@testable import ShellUI

/// The quick lookup bar (#354, docs/design/little-arkt.md "Quick lookup"): the "Little Arkt" tag before the field,
/// the field's label, Return opening the result in a new Little Arkt window, Esc closing it with nothing, no open or
/// close animation, and the Settings row that reports a taken combination.
@MainActor
final class LittleArktLookupBarTests: XCTestCase {
  private var bars: [LittleArktLookupController] = []
  private var sets: [ShellWindowSet] = []
  private var controllers: [SettingsWindowController] = []
  private var suiteName = ""
  private var defaults = UserDefaults.standard

  override func setUp() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    NSApp.activate()
    suiteName = "dev.arkt.tests.lookupBar.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  // XCTest keeps each test case object until the run ends: release the windows too, not only hide them (#805).
  override func tearDown() async throws {
    for bar in bars { bar.hide() }
    bars = []
    for set in sets {
      for controller in set.controllers { controller.close() }
      for little in set.littleArkts { little.window.close() }
    }
    for set in sets { set.closeAllForTesting() }
    sets = []
    controllers.forEach { $0.window?.close() }
    controllers = []
    UserDefaults().removePersistentDomain(forName: suiteName)
  }

  private func makeBar() -> LittleArktLookupController {
    let bar = LittleArktLookupController()
    bars.append(bar)
    return bar
  }

  /// The table keeps no row of the last show when the look changed and the new list is empty.
  func testAChangeOfLookWithAnEmptyListLeavesNoRows() throws {
    let bar = makeBar()
    bar.appearance = { NSAppearance(named: .aqua)! }
    bar.openTabsProvider = { [.init(node: NodeID(), title: "Notes", url: URL(string: "https://notes.example")!)] }
    bar.show(on: nil)
    XCTAssertEqual(bar.barView.table.numberOfRows, 1)
    bar.hide()
    bar.openTabsProvider = { [] }
    bar.appearance = { NSAppearance(named: .darkAqua)! }
    bar.show(on: nil)
    XCTAssertTrue(bar.results.isEmpty)
    XCTAssertEqual(bar.barView.table.numberOfRows, 0)
    XCTAssertNil(bar.tableView(bar.barView.table, viewFor: nil, row: 0))
  }

  // MARK: Menu

  /// File > New Little Arkt Window on Cmd-Opt-N (KB-044), in the File menu after New Window. Incognito and Blank
  /// Window sit between them (#487).
  func testFileMenuHasNewLittleArktWindowOnOptionCommandN() throws {
    _ = NSApplication.shared
    let commands = AppCommands()
    let menu = MainMenu.make(commands: commands).menu
    let file = try XCTUnwrap(menu.items.first { $0.title == "File" }?.submenu)
    let item = try XCTUnwrap(file.items.first { $0.title == "New Little Arkt Window" })
    XCTAssertEqual(item.keyEquivalent, "n")
    XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .option])
    XCTAssertEqual(item.action, #selector(AppCommands.newLittleArktWindow(_:)))
    XCTAssertNotNil(item.target, "targets the app's commands, so the engine's AppController never sees it")
    let newWindow = try XCTUnwrap(file.items.firstIndex { $0.title == "New Window" })
    XCTAssertEqual(file.items.firstIndex(of: item), newWindow + 3)
  }

  // MARK: Bar

  /// The tag, the placeholder and the field's label; the panel is the command bar's, centered on the screen.
  func testTheBarShowsTheTagAndTheFieldLabel() throws {
    let bar = makeBar()
    let screen = try XCTUnwrap(NSScreen.main)
    bar.show(on: screen)
    XCTAssertTrue(bar.isVisible)
    XCTAssertTrue(bar.panel.isVisible)
    XCTAssertEqual(bar.panel.animationBehavior, .none, "keyboard-initiated: no open animation")
    XCTAssertEqual(bar.panel.alphaValue, 1, accuracy: 0.001)
    let expected = LittleArktLookup.frame(in: screen.visibleFrame, rowCount: bar.results.count)
    XCTAssertEqual(bar.panel.frame.size, expected.size)
    XCTAssertEqual(bar.panel.frame.midX, expected.midX, accuracy: 0.5)
    XCTAssertEqual(bar.panel.frame.maxY, expected.maxY, accuracy: 1)
    XCTAssertEqual(bar.barView.tagView.text, "Little Arkt")
    XCTAssertEqual(bar.barView.field.placeholderAttributedString?.string, "Search or enter address")
    XCTAssertEqual(bar.barView.field.accessibilityLabel(), "Little Arkt: Search or enter address")
    XCTAssertEqual(bar.barView.tagView.accessibilityLabel(), "Little Arkt")
    XCTAssertFalse(bar.barView.tagView.isHidden, "the tag is part of the lookup bar, not the Cmd-T bar")
  }

  /// The tag sits before the input and the input starts after it.
  func testTheTagSitsBeforeTheInput() throws {
    let bar = makeBar()
    bar.show(on: try XCTUnwrap(NSScreen.main))
    bar.barView.layoutSubtreeIfNeeded()
    XCTAssertGreaterThan(bar.barView.tagView.frame.width, 0)
    XCTAssertGreaterThanOrEqual(bar.barView.field.frame.minX, bar.barView.tagView.frame.maxX,
                               "no overlap between the tag and the field")
    XCTAssertLessThan(bar.barView.tagView.frame.minX, bar.barView.field.frame.minX)
  }

  /// The rows are the command bar's in the lookup's words: the query, then "Search ..."; an open tab says so also when
  /// it is not selected.
  func testTheRowsAreTheCommandBarsInTheLookupsWords() throws {
    let bar = makeBar()
    bar.openTabsProvider = {
      [.init(node: NodeID(), title: "Notes", url: URL(string: "https://notes.example")!),
       .init(node: NodeID(), title: "Notes two", url: URL(string: "https://two.example")!, isSplitPane: true)]
    }
    bar.show(on: try XCTUnwrap(NSScreen.main))
    bar.setQueryForTesting("notes")
    func cell(_ row: Int) throws -> CommandBarCellView {
      try XCTUnwrap(bar.barView.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandBarCellView)
    }
    XCTAssertEqual(try cell(0).trailingText.stringValue, "Switch to Tab")
    XCTAssertFalse(try cell(0).returnKey.isHidden)
    XCTAssertEqual(try cell(1).trailingText.stringValue, CommandBarResults.switchToSplitHint)
    XCTAssertTrue(try cell(1).returnKey.isHidden)
    XCTAssertEqual(try cell(2).title.stringValue, "notes")
    XCTAssertTrue(try cell(2).subtitle.stringValue.hasPrefix("Search "))
  }

  /// Light or dark with the system, on each show; the caret is the command bar's.
  func testTheBarFollowsTheSystemsAppearance() throws {
    let bar = makeBar()
    bar.openTabsProvider = { [.init(node: NodeID(), title: "Notes", url: URL(string: "https://notes.example")!)] }
    for (name, flavor) in [(NSAppearance.Name.aqua, ThemeFlavor.light), (.darkAqua, .dark), (.aqua, .light)] {
      bar.appearance = { NSAppearance(named: name)! }
      bar.show(on: try XCTUnwrap(NSScreen.main))
      XCTAssertEqual(bar.barView.flavor, flavor)
      let row = try XCTUnwrap(bar.barView.table.rowView(atRow: 0, makeIfNecessary: true) as? CommandBarRowView)
      XCTAssertEqual(row.flavor, flavor)
      let editor = try XCTUnwrap(bar.barView.field.currentEditor() as? CommandBarFieldEditor)
      XCTAssertEqual(editor.insertionPointColor, BrandTokens.accentText.resolve(flavor).nsColor())
      bar.hide()
    }
  }

  /// Return opens the typed URL through the app and closes the bar with no close animation (one alpha step).
  func testReturnOpensTheResultAndClosesTheBar() throws {
    let bar = makeBar()
    var opened: URL?
    let entry = expectation(description: "open")
    bar.onOpen = { url in opened = url; entry.fulfill() }
    bar.show(on: try XCTUnwrap(NSScreen.main))
    bar.setQueryForTesting("atlas.example/three-days")
    bar.commit()
    wait(for: [entry], timeout: 1)
    XCTAssertEqual(opened?.absoluteString, "https://atlas.example/three-days")
    XCTAssertFalse(bar.isVisible)
    XCTAssertFalse(bar.panel.isVisible)
    XCTAssertEqual(bar.panel.alphaValue, 0)
  }

  /// Return opens what the field shows after an undo and after a redo (#1067).
  func testReturnOpensTheTextOnScreenAfterUndoAndRedo() throws {
    for (commands, text) in [(["undo:"], "atlas.example"), (["undo:", "redo:"], "atlas.example/two")] {
      let bar = makeBar()
      var opened: URL?
      bar.onOpen = { opened = $0 }
      bar.show(on: try XCTUnwrap(NSScreen.main))
      try bar.panel.typeSteps(["atlas.example", "/two"])
      for command in commands { bar.panel.sendEdit(command) }
      XCTAssertEqual(bar.barView.field.stringValue, text, "\(commands)")
      try bar.panel.editingText().doCommand(by: #selector(NSResponder.insertNewline(_:)))
      XCTAssertEqual(opened?.absoluteString, "https://\(text)", "\(commands)")
    }
  }

  /// Text typed and deleted by hand is not brought back in the bar shown next (#1067).
  func testAReopenedBarForgetsWhatWasTypedAndDeleted() throws {
    let bar = makeBar()
    let screen = try XCTUnwrap(NSScreen.main)
    bar.show(on: screen)
    try bar.panel.typeSteps(["abc"])
    let editor = try bar.panel.editingText()
    for _ in 0..<3 { editor.deleteBackward(nil) }
    bar.hide()
    bar.show(on: screen)
    for _ in 0..<2 {
      _ = bar.panel.firstResponder?.tryToPerform(NSSelectorFromString("undo:"), with: nil)
      XCTAssertEqual(bar.barView.field.stringValue, "")
    }
    try bar.panel.typeSteps(["new"])
    bar.panel.sendEdit("undo:")
    XCTAssertEqual(bar.barView.field.stringValue, "")
  }

  /// Esc closes the bar with nothing opened.
  func testEscapeClosesWithNothingOpened() throws {
    let bar = makeBar()
    var opened: URL?
    bar.onOpen = { opened = $0 }
    bar.show(on: try XCTUnwrap(NSScreen.main))
    bar.setQueryForTesting("atlas.example")
    // Esc reaches a text field's delegate as `cancelOperation:`; that is the path a key press takes.
    XCTAssertTrue(bar.control(bar.barView.field, textView: NSTextView(frame: .zero),
                              doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    XCTAssertNil(opened)
    XCTAssertFalse(bar.isVisible)
    XCTAssertFalse(bar.panel.isVisible, "no close animation: the panel is gone at once")
  }

  // MARK: Over another app (#416)

  /// A bar shown while another app is active; `activations` counts how often Arkt was brought forward.
  private func makeBarOverAnotherApp(activations: @escaping @MainActor () -> Void) -> LittleArktLookupController {
    let bar = makeBar()
    bar.isAppActive = { false }
    bar.activateApp = activations
    return bar
  }

  /// The panel takes the keyboard without activating Arkt, and stays on screen while Arkt is not active.
  func testThePanelTakesTheKeyboardWithoutTheApp() throws {
    let panel = makeBar().panel
    XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
    XCTAssertFalse(panel.hidesOnDeactivate)
    XCTAssertTrue(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
  }

  /// Only a result brings Arkt forward, once and after its window opened: not the show, not Esc.
  func testOnlyAResultBringsArktForward() throws {
    var steps: [String] = []
    let bar = makeBarOverAnotherApp { steps.append("activate") }
    let node = NodeID()
    let url = try XCTUnwrap(URL(string: "https://atlas.example/notes"))
    bar.openTabsProvider = { [CommandBarResults.OpenTab(node: node, title: "Notes", url: url)] }
    bar.onOpen = { _ in steps.append("open") }
    bar.onSwitch = { _ in steps.append("switch") }

    bar.show(on: nil)
    XCTAssertTrue(bar.control(bar.barView.field, textView: NSTextView(frame: .zero),
                              doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    XCTAssertFalse(bar.isVisible)
    XCTAssertEqual(steps, [])

    bar.show(on: nil)
    bar.setQueryForTesting("atlas.example/three-days")
    bar.commit()
    XCTAssertEqual(steps, ["open", "activate"])

    bar.show(on: nil)
    bar.setQueryForTesting("Notes")
    bar.commit()
    XCTAssertEqual(steps, ["open", "activate", "switch", "activate"])
  }

  /// macOS itself makes Arkt the active app for a result, with the result's window in front: from a bar over another
  /// app, whether Arkt's windows were showing or hidden. Nothing stands in for the activation here.
  func testMacOSBringsArktForwardForAResult() throws {
    func wait(_ what: String, until done: () -> Bool) {
      for _ in 0..<200 where !done() { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
      XCTAssertTrue(done(), what)
    }
    func frontWindow() -> Int? {
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      let front = (list as? [[String: Any]])?.first { $0[kCGWindowLayer as String] as? Int == 0 }
      return front?[kCGWindowNumber as String] as? Int
    }
    defer { NSApp.unhideWithoutActivation() }
    for isHidden in [false, true] {
      let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled],
                            backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      NSApp.hide(nil)
      wait("another app is active") { !NSRunningApplication.current.isActive && NSApp.isHidden }
      if !isHidden {
        NSApp.unhideWithoutActivation()
        wait("Arkt shows again") { !NSApp.isHidden }
      }
      let bar = makeBar()
      bar.onOpen = { _ in window.makeKeyAndOrderFront(nil) }
      bar.show(on: nil)
      XCTAssertFalse(NSRunningApplication.current.isActive, "the bar alone does not bring Arkt forward")
      bar.setQueryForTesting("atlas.example/three-days")
      bar.commit()
      wait("Arkt is active") { NSRunningApplication.current.isActive }
      wait("the window is in front") { frontWindow() == window.windowNumber }
      XCTAssertFalse(NSApp.isHidden)
    }
  }

  /// The panel is on every desktop, so over another app it goes when the desktop changes. Opened in Arkt it stays.
  func testAChangeOfDesktopClosesOnlyABarOverAnotherApp() throws {
    let center = NSWorkspace.shared.notificationCenter
    func change() { center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) }
    let bar = makeBarOverAnotherApp {}
    bar.show(on: nil)
    change()
    XCTAssertFalse(bar.isVisible)

    bar.isAppActive = { true }
    bar.show(on: nil)
    change()
    XCTAssertTrue(bar.isVisible)
  }

  /// A click into another window or app takes the keyboard from the panel.
  func testLosingTheKeyboardClosesTheBar() throws {
    let bar = makeBarOverAnotherApp { XCTFail("Arkt stays where it is") }
    bar.show(on: nil)
    bar.panel.resignKey()
    XCTAssertFalse(bar.isVisible)
  }

  /// Arkt hidden with Command-H: the bar shows, and Arkt's windows stay hidden.
  func testTheBarShowsWhileArktIsHidden() throws {
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()
    defer {
      NSApp.unhideWithoutActivation()
      window.close()
    }
    NSApp.hide(nil)
    for _ in 0..<200 where !NSApp.isHidden {
      RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
    }
    XCTAssertTrue(NSApp.isHidden)
    let bar = makeBarOverAnotherApp { XCTFail("Arkt stays hidden") }
    bar.show(on: nil)
    var numbers: [Int] = []
    for _ in 0..<200 where !numbers.contains(bar.panel.windowNumber) {      // the window server shows it a turn later
      RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
      let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
      numbers = onScreen.compactMap { $0[kCGWindowNumber as String] as? Int }
    }
    XCTAssertTrue(numbers.contains(bar.panel.windowNumber), "the bar is on screen")
    XCTAssertFalse(numbers.contains(window.windowNumber), "Arkt's window is not")
    XCTAssertFalse(makeBar().isAppActive(), "the keyboard in the bar does not make Arkt the active app")
    XCTAssertTrue(NSApp.isHidden)
    // What VoiceOver asks for: the bar has the focus, and is listed. On macOS 26 the list of a hidden app missed it.
    XCTAssertTrue(NSApp.accessibilityFocusedWindow() as? NSWindow === bar.panel)
    func isListed() -> Bool { NSApp.accessibilityWindows()?.contains { $0 as? NSWindow === bar.panel } == true }
    for _ in 0..<200 where !isListed() {
      RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
    }
    if #available(macOS 27, *) {
      XCTAssertTrue(isListed())
    } else {
      let kinds = NSApp.accessibilityWindows()?.map { "\(type(of: $0))" }
      print("lookup.hidden listed=\(isListed()) windows=\(kinds?.description ?? "nil")")
    }
  }

  /// A question that blocks all of Arkt also blocks the bar's keyboard: no bar, Arkt comes forward with the question.
  func testNoBarOpensOverAQuestionThatBlocksArkt() throws {
    var activations = 0
    let bar = makeBarOverAnotherApp { activations += 1 }
    bar.hasModalQuestion = { true }
    bar.show(on: nil)
    XCTAssertFalse(bar.isVisible)
    XCTAssertFalse(bar.panel.isVisible)
    XCTAssertEqual(activations, 1)
  }

  /// The same question closes a bar that is open, through AppKit's own modal loop.
  func testAQuestionThatBlocksArktClosesTheBar() throws {
    let bar = makeBarOverAnotherApp {}
    bar.panel.delegate = nil                                  // not by losing the keyboard
    bar.show(on: nil)
    let question = NSPanel(contentRect: NSRect(x: 200, y: 200, width: 200, height: 100), styleMask: [.titled],
                           backing: .buffered, defer: false)
    question.isReleasedWhenClosed = false
    defer { question.close() }
    var turns = 0
    let timer = Timer(timeInterval: 0.01, repeats: true) { _ in
      MainActor.assumeIsolated {
        turns += 1
        if !bar.isVisible || turns > 500 { NSApp.stopModal() }
      }
    }
    RunLoop.main.add(timer, forMode: .modalPanel)
    NSApp.runModal(for: question)
    timer.invalidate()
    XCTAssertFalse(bar.isVisible)
  }

  private func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command, code: UInt16,
                     in panel: NSPanel) throws -> Bool {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: panel.windowNumber,
      context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
    return panel.performKeyEquivalent(with: event)
  }

  /// Over another app Arkt's menu keys do nothing: Quit closes the bar; the Edit commands and the field's keys work.
  func testOverAnotherAppArktsMenuKeysStayOut() throws {
    let commands = AppCommands(), before = NSApp.mainMenu
    let menu = MainMenu.make(commands: commands).menu
    NSApp.mainMenu = menu
    defer { NSApp.mainMenu = before }
    let bar = makeBarOverAnotherApp { XCTFail("Arkt stays where it is") }
    bar.show(on: nil)
    try bar.panel.typeSteps(["atlas"])
    let editor = try bar.panel.editingText()

    XCTAssertTrue(try press("a", code: 0, in: bar.panel))
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 5), "Select All")
    let left = String(try XCTUnwrap(UnicodeScalar(NSLeftArrowFunctionKey)))
    XCTAssertTrue(try press(left, [.command, .function, .numericPad], code: 123, in: bar.panel))
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 0), "Command-Left")
    XCTAssertTrue(try press("z", code: 6, in: bar.panel))
    XCTAssertEqual(bar.barView.field.stringValue, "", "Undo")

    for (key, code) in [("n", 45), (",", 43), ("h", 4), ("t", 17), ("w", 13), ("f", 3)] as [(String, UInt16)] {
      XCTAssertTrue(try press(key, code: code, in: bar.panel), "Command-\(key) goes no further")
    }
    XCTAssertTrue(bar.isVisible)
    XCTAssertTrue(try press("q", code: 12, in: bar.panel))
    XCTAssertFalse(bar.isVisible)
    XCTAssertEqual(commands.quits, 0)
  }

  /// With Arkt active its menu keys are its own: the panel leaves them to the main menu.
  func testWithArktActiveTheMenuKeysAreLeftToTheMenu() throws {
    let bar = makeBar()
    bar.isAppActive = { true }
    bar.show(on: nil)
    XCTAssertFalse(try press("q", code: 12, in: bar.panel))
    XCTAssertFalse(try press("n", code: 45, in: bar.panel))
    XCTAssertTrue(bar.isVisible)
  }

  /// Text an input method was still composing does not come back with the next bar.
  func testComposedTextLeftBehindIsGoneInTheNextBar() throws {
    let bar = makeBarOverAnotherApp {}
    bar.show(on: nil)
    try bar.panel.editingText().setMarkedText("\u{306B}", selectedRange: NSRange(location: 1, length: 0),
                                              replacementRange: NSRange(location: NSNotFound, length: 0))
    bar.panel.resignKey()
    XCTAssertFalse(bar.isVisible)
    bar.show(on: nil)
    XCTAssertEqual(bar.barView.field.stringValue, "")
    let editor = try bar.panel.editingText()
    XCTAssertEqual(editor.string, "")
    XCTAssertFalse(editor.hasMarkedText())
  }

  /// Text an input method is still composing stays marked while the results follow it.
  func testComposedTextStaysMarkedWhileTheResultsFollow() throws {
    let bar = makeBarOverAnotherApp {}
    bar.show(on: nil)
    let editor = try XCTUnwrap(bar.barView.field.currentEditor() as? NSTextView)
    editor.setMarkedText("\u{306B}", selectedRange: NSRange(location: 1, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
    bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.barView.field))
    XCTAssertTrue(editor.hasMarkedText())
    editor.insertText("\u{65E5}\u{672C}", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertFalse(editor.hasMarkedText())
    XCTAssertEqual(bar.barView.field.stringValue, "\u{65E5}\u{672C}")
    XCTAssertEqual(bar.results.first?.title, "\u{65E5}\u{672C}")
  }

  /// A "Switch to Tab" result hands the row to the app instead of opening a page.
  func testASwitchToTabResultHandsTheNodeToTheApp() throws {
    let bar = makeBar()
    let node = NodeID()
    let url = try XCTUnwrap(URL(string: "https://atlas.example/notes"))
    bar.openTabsProvider = { [CommandBarResults.OpenTab(node: node, title: "Notes", url: url)] }
    var switched: NodeID?
    bar.onSwitch = { switched = $0 }
    bar.show(on: try XCTUnwrap(NSScreen.main))
    bar.setQueryForTesting("Notes")
    bar.commit()
    XCTAssertEqual(switched, node)
    XCTAssertFalse(bar.isVisible)
  }

  /// Up / Down keep focus in the field, so VoiceOver hears the newly selected row (#608), the same words as the command
  /// bar's rows; a pointer hover selects without speaking.
  func testArrowMovesAnnounceTheSelectedRowAndHoverDoesNot() throws {
    let bar = makeBar()
    var spoken: [(text: String, priority: NSAccessibilityPriorityLevel)] = []
    bar.announce = { spoken.append(($0, $1)) }
    bar.openTabsProvider = {
      (1...3).map { CommandBarResults.OpenTab(node: NodeID(), title: "Notes \($0)",
                                              url: URL(string: "https://notes\($0).example")!) }
    }
    bar.show(on: try XCTUnwrap(NSScreen.main))
    bar.setQueryForTesting("Notes")
    let count = bar.results.count
    XCTAssertGreaterThanOrEqual(count, 3)
    XCTAssertTrue(spoken.isEmpty, "typing selects the first row without a row announcement")
    func move(_ action: Selector) -> Bool {
      bar.control(bar.barView.field, textView: NSTextView(frame: .zero), doCommandBy: action)
    }
    XCTAssertTrue(move(#selector(NSResponder.moveDown(_:))))
    XCTAssertEqual(spoken.last?.text, bar.results[1].accessibilityLabel(position: 2, of: count))
    XCTAssertEqual(spoken.last?.priority, .high)
    XCTAssertTrue(move(#selector(NSResponder.moveUp(_:))))
    XCTAssertTrue(move(#selector(NSResponder.moveUp(_:))))
    XCTAssertEqual(spoken.last?.text, bar.results[count - 1].accessibilityLabel(position: count, of: count),
                   "wraps to the last row")
    XCTAssertEqual(spoken.count, 3)
    _ = bar.barView.onHoverRow?(0)
    XCTAssertEqual(bar.barView.table.selectedRow, 0)
    XCTAssertEqual(spoken.count, 3, "a pointer hover selects without speaking")
  }

  /// The bar's root carries no "open" / "closed" value for VoiceOver to read (#608): a hidden bar is simply absent
  /// from the accessibility tree.
  func testTheRootHasNoSpokenStateValue() throws {
    let bar = makeBar()
    XCTAssertNil(bar.barView.accessibilityValue())
    XCTAssertEqual(bar.panel.accessibilityChildren()?.count, 0, "hidden: nothing in the tree")
    bar.show(on: try XCTUnwrap(NSScreen.main))
    XCTAssertNil(bar.barView.accessibilityValue())
    XCTAssertFalse(bar.panel.accessibilityChildren()?.isEmpty ?? true, "shown: the bar is in the tree")
    bar.hide()
    XCTAssertNil(bar.barView.accessibilityValue())
  }

  // MARK: The Little Arkt window

  private func makeSet() throws -> (set: ShellWindowSet, engine: InMemoryEngine) {
    let engine = InMemoryEngine()
    let world = try EngineWorld.make()
    let source = ModelSidebarSource(sidebar: world.sidebar, now: { EngineWorld.now })
    let set = ShellWindowSet(engine: engine, sidebar: source, hostLookup: { [engine] in engine.host(of: $0) })
    engine.windowHostProvider = { [weak set] request in
      guard let set else { preconditionFailure("the set outlives the test") }
      return set.host(for: request)
    }
    sets.append(set)
    return (set, engine)
  }

  /// The lookup's result becomes its own Little Arkt window, with the page in it and no browser window built.
  func testTheResultOpensInANewLittleArktWindow() throws {
    let (set, engine) = try makeSet()
    _ = set.openWindow(opensFirstTab: false)
    let url = try XCTUnwrap(URL(string: "https://atlas.example/three-days"))

    let little = set.openLittleArkt(url: url)

    XCTAssertEqual(set.littleArkts.count, 1)
    XCTAssertEqual(set.controllers.count, 1, "no browser window")
    XCTAssertTrue(little.window.isVisible)
    let id = try XCTUnwrap(little.engineWindow)
    let tab = try XCTUnwrap(engine.activeTab(in: id))
    XCTAssertEqual(engine.snapshot(of: tab)?.url, url)
    XCTAssertEqual(little.topBar.hostLabel.stringValue, "atlas.example")
  }

  /// Two results cascade from the top-right, the layout's 28 pt step.
  func testASecondLookupWindowCascades() throws {
    let (set, _) = try makeSet()
    let first = try XCTUnwrap(URL(string: "https://atlas.example/one"))
    let second = try XCTUnwrap(URL(string: "https://atlas.example/two"))
    let one = set.openLittleArkt(url: first)
    let two = set.openLittleArkt(url: second)
    XCTAssertEqual(two.window.frame.minX, one.window.frame.minX - LittleArktLayout.cascadeStep)
    XCTAssertEqual(two.window.frame.maxY, one.window.frame.maxY - LittleArktLayout.cascadeStep)
  }

  // MARK: Settings > Links

  private func makeSettings() -> SettingsWindowController {
    let controller = SettingsWindowController(settings: AppSettings(defaults: defaults), services: SettingsServices())
    controllers.append(controller)
    return controller
  }

  /// The Links section carries the switch, off by default, and the design's row label.
  func testTheLinksSectionCarriesTheHotKeySwitch() throws {
    let controller = makeSettings()
    controller.show(pane: .general)
    let toggle = try XCTUnwrap(Self.view(AXID.Settings.control("general", "littleArktHotKey"),
                                         in: controller) as? SettingsSwitch)
    XCTAssertEqual(toggle.state, .off, "off by default (decision 2026-10-25)")
    let row = try XCTUnwrap(toggle.enclosingSettingsRow)
    XCTAssertEqual(row.labelText, "Open Little Arkt when I press \u{2325}\u{2318}N")
    XCTAssertEqual(row.captionText, "", "no conflict line while the combination is free")
  }

  /// A combination another app holds reads under the switch, and the line can arrive while the window is open.
  func testTheTakenCombinationShowsTheConflictLine() throws {
    let settings = AppSettings(defaults: defaults)
    settings.applyLittleArktHotKeyState(.taken)
    let controller = SettingsWindowController(settings: settings, services: SettingsServices())
    controllers.append(controller)
    controller.show(pane: .general)
    let toggle = try XCTUnwrap(Self.view(AXID.Settings.control("general", "littleArktHotKey"),
                                         in: controller) as? SettingsSwitch)
    XCTAssertEqual(toggle.enclosingSettingsRow?.captionText, "\u{2325}\u{2318}N is used by another app.")

    settings.applyLittleArktHotKeyState(.active)
    XCTAssertEqual(toggle.enclosingSettingsRow?.captionText, "", "the line goes when the combination is free")
  }

  /// A combination macOS refuses turns the switch off again, and the line under it says why.
  func testARefusedCombinationTurnsTheSwitchOffAndSaysSo() throws {
    let settings = AppSettings(defaults: defaults)
    let controller = SettingsWindowController(settings: settings, services: SettingsServices())
    controllers.append(controller)
    controller.show(pane: .general)
    let toggle = try XCTUnwrap(Self.view(AXID.Settings.control("general", "littleArktHotKey"),
                                         in: controller) as? SettingsSwitch)
    toggle.setOn(true, animated: false)
    toggle.onChange?(true)
    settings.applyLittleArktHotKeyState(.failed(-50))
    XCTAssertEqual(toggle.state, .off)
    XCTAssertEqual(toggle.enclosingSettingsRow?.captionText, "\u{2325}\u{2318}N could not be turned on.")
  }

  /// The switch writes the app setting the hotkey reads.
  func testTheSwitchWritesTheSetting() throws {
    let settings = AppSettings(defaults: defaults)
    let controller = SettingsWindowController(settings: settings, services: SettingsServices())
    controllers.append(controller)
    controller.show(pane: .general)
    let toggle = try XCTUnwrap(Self.view(AXID.Settings.control("general", "littleArktHotKey"),
                                         in: controller) as? SettingsSwitch)
    toggle.onChange?(true)
    XCTAssertTrue(settings.opensLittleArktWithHotKey)
    XCTAssertTrue(defaults.bool(forKey: AppSettings.Key.globalLittleBrowserHotkeyEnabled))
  }

  private static func view(_ identifier: String, in controller: SettingsWindowController) -> NSView? {
    func find(_ root: NSView) -> NSView? {
      if root.accessibilityIdentifier() == identifier { return root }
      for child in root.subviews {
        if let hit = find(child) { return hit }
      }
      return nil
    }
    guard let root = controller.window?.contentView else { return nil }
    return find(root)
  }
}
