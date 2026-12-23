import AppKit
import Testing
@testable import ShellUI

/// A command's current key as a text names it (#1021): one lookup by the command's id, over the shortcut editor's
/// model, the one the quit warning reads.
@MainActor
struct ShortcutKeyTextTests {
  /// A menu with the tour's commands, and New Window as a second command. Bound to a model with its own defaults.
  @MainActor
  private final class Fixture {
    let menu = NSMenu()
    let model: ShortcutEditorModel
    private let suite = "dev.arkt.tests.keyText.\(UUID().uuidString)"

    init(bound: Bool = true, saved: [ShortcutActionID: ShortcutBinding] = [:]) throws {
      for (title, selector, key) in [("New Tab", "newTab:", "t"), ("Open Command Bar", "openLocation:", "l"),
                                     ("Archive Tab", "closeTab:", "w"), ("New Window", "newWindow:", "n"),
                                     ("Copy", "copy:", "c")] {
        menu.addItem(NSMenuItem(title: title, action: NSSelectorFromString(selector), keyEquivalent: key))
      }
      let defaults = try #require(UserDefaults(suiteName: suite))
      let definitions = ShortcutCatalog.definitions(from: menu)
      let writer = ShortcutEditorModel(catalog: definitions, defaults: defaults)
      for (id, binding) in saved { writer.setBinding(binding, for: id) }
      model = ShortcutEditorModel(catalog: definitions, defaults: defaults)
      if bound { ShortcutCatalog.bind(model: model, to: menu) }
    }

    deinit { UserDefaults().removePersistentDomain(forName: suite) }
  }

  private static let newTab = ShortcutCommands.newTab

  @Test func namesTheDefaultKeyInEveryForm() throws {
    let fixture = try Fixture()
    let text = try #require(ShortcutCatalog.keyText(for: Self.newTab, in: fixture.menu))
    #expect(text.keys == ["\u{2318}", "T"])
    #expect(text.glyphs == "\u{2318}T")
    #expect(text.spoken == "Command T")
    #expect(text.hyphenated == "Command-T")
  }

  @Test func followsARebindInTheMenusOrder() throws {
    let fixture = try Fixture()
    fixture.model.setBinding(ShortcutBinding(key: "y", modifiers: [.command, .shift, .option]), for: Self.newTab)
    let text = try #require(ShortcutCatalog.keyText(for: Self.newTab, in: fixture.menu))
    #expect(text.glyphs == "\u{2325}\u{21E7}\u{2318}Y")
    #expect(text.hyphenated == "Option-Shift-Command-Y")
    #expect(text.spoken == "Option Shift Command Y")
  }

  /// Hyphens join the modifiers and the key, and leave a key's own name alone.
  @Test func namesPunctuationAndArrowsInWords() {
    let comma = ShortcutKeyText(ShortcutBinding(key: ",", modifiers: .command))
    #expect(comma?.hyphenated == "Command-Comma")
    #expect(comma?.spoken == "Command Comma")
    #expect(comma?.glyphs == "\u{2318},")
    let arrow = ShortcutKeyText(ShortcutBinding(key: String(UnicodeScalar(NSRightArrowFunctionKey)!),
                                                modifiers: [.command, .option]))
    #expect(arrow?.hyphenated == "Option-Command-Right Arrow")
  }

  @Test func aClearedCommandHasNoText() throws {
    let fixture = try Fixture()
    fixture.model.setBinding(nil, for: Self.newTab)
    #expect(ShortcutCatalog.keyText(for: Self.newTab, in: fixture.menu) == nil)
  }

  /// Saved on Cmd-C, which Copy keeps: the saved key does nothing, so no text names it.
  @Test func aSavedButUnavailableKeyHasNoText() throws {
    let fixture = try Fixture(saved: [Self.newTab: ShortcutBinding(key: "c", modifiers: .command)])
    #expect(fixture.model.blockedOverrides[Self.newTab] != nil)
    #expect(ShortcutCatalog.keyText(for: Self.newTab, in: fixture.menu) == nil)
  }

  /// By identity: a new title, a hidden item and a disabled one change nothing.
  @Test func findsARetitledHiddenOrDisabledCommand() throws {
    let fixture = try Fixture()
    fixture.model.setBinding(ShortcutBinding(key: "y", modifiers: .command), for: Self.newTab)
    let item = try #require(fixture.menu.items.first)
    item.title = "Something Else"
    item.isEnabled = false
    item.isHidden = true
    #expect(ShortcutCatalog.keyText(for: Self.newTab, in: fixture.menu)?.glyphs == "\u{2318}Y")
  }

  /// Settings hands its editor over; it wins over what the menu says.
  @Test func anEditorPassedInIsTheSource() throws {
    let fixture = try Fixture(bound: false)
    fixture.model.setBinding(ShortcutBinding(key: "y", modifiers: .command), for: Self.newTab)
    #expect(ShortcutCatalog.keyText(for: Self.newTab, in: fixture.menu, editor: fixture.model)?.glyphs == "\u{2318}Y")
    #expect(ShortcutCatalog.keyText(for: Self.newTab, in: fixture.menu)?.glyphs == "\u{2318}T", "the menu's own key")
    #expect(ShortcutCatalog.keyText(for: Self.newTab, in: nil) == nil)
  }

  @Test func theTourReadsItsThreeCommands() throws {
    let fixture = try Fixture()
    fixture.model.setBinding(ShortcutBinding(key: "y", modifiers: .command), for: ShortcutCommands.openLocation)
    fixture.model.setBinding(nil, for: ShortcutCommands.closeTab)
    let keys = TourKeys.current(in: fixture.menu)
    #expect(keys.newTab?.glyphs == "\u{2318}T")
    #expect(keys.openCommandBar?.glyphs == "\u{2318}Y")
    #expect(keys.archiveTab == nil)
  }
}
