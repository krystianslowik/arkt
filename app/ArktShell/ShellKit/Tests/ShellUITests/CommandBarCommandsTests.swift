import AppKit
import Testing
@testable import ShellUI

/// The Commands group (#561, BH-114; design/command-bar/README.md, "Commands"): which commands there are, how they
/// match and in what order, and that none is selected by itself.
@MainActor
struct CommandBarCommandsTests {
  private typealias Results = CommandBarResults

  private static let names = ["Zoom In", "Copy", "Copy Link", "Add Split View", "Show Archive", "Archive Tab"]
  private let commands = Self.names.map { Results.Command(id: Self.id($0), title: $0, menus: "Menu") }

  private static func id(_ title: String) -> ShortcutActionID { ShortcutActionID(title) }

  private func rows(_ query: String, searchesMenus: Bool = false, recent: [String] = [],
                    _ build: (inout Results.Input) -> Void = { _ in }) -> [Results.Result] {
    var input = Results.Input()
    input.commands = commands
    input.recentCommands = recent.map(Self.id)
    input.searchesMenus = searchesMenus
    build(&input)
    return Results.grouped(query: query, input: input)
  }

  private func titles(_ rows: [Results.Result]) -> [String] { rows.filter(\.isCommand).map(\.title) }

  private func initial(_ query: String, _ rows: [Results.Result], searchesMenus: Bool) -> Int? {
    Results.initialSelection(of: rows, isEmptyField: query.isEmpty, searchesMenus: searchesMenus)
  }

  // MARK: Safety: what Return would run

  @Test func theEmptyMenuSearchSelectsNothing() {
    let shown = rows("", searchesMenus: true, recent: ["Copy"])
    #expect(titles(shown) == ["Copy"])
    #expect(initial("", shown, searchesMenus: true) == nil)
  }

  @Test func afterCmdTTheFirstSelectedRowIsNeverACommand() throws {
    let shown = rows("copy")
    #expect(shown.map(\.kind.name) == ["command", "command", "search"])
    #expect(initial("copy", shown, searchesMenus: false) == 2)
  }

  @Test func theMenuSearchSelectsTheBestCommandAndATypedAddressKeepsItsGoRow() {
    let shown = rows("copy", searchesMenus: true)
    #expect(shown[0].title == "Copy")
    #expect(initial("copy", shown, searchesMenus: true) == 0)
    let address = rows("example.com", searchesMenus: true)
    #expect(address[0].kind.name == "open")
    #expect(initial("example.com", address, searchesMenus: true) == 0)
  }

  @Test func aChangeBehindTheUserNeverPutsTheSelectionOnACommand() {
    let folder = Results.Folder(node: NodeID(), title: "Copy ideas", tabCount: 2)
    let old = rows("copy") { $0.folders = [folder] }
    let fresh = rows("copy")
    #expect(old.map(\.kind.name) == ["folder", "command", "command", "search"])
    #expect(Results.keptSelection(0, of: old, in: fresh, initial: 2) == 2, "the folder went; Copy took its place")
    #expect(Results.keptSelection(3, of: old, in: fresh, initial: 2) == 2)
    #expect(Results.keptSelection(1, of: old, in: fresh, initial: 2) == 0, "a command the user picked stays picked")
    #expect(Results.keptSelection(-1, of: old, in: fresh, initial: nil) == nil)
    let history = Results.keptSelection(2, of: rows("zz"), in: rows("copy", searchesMenus: true), initial: 0)
    #expect(history == 2)
  }

  // MARK: Matching and order

  @Test func everyWordStartsAWordOfTheNameOnly() {
    #expect(titles(rows("spl")) == ["Add Split View"])
    #expect(titles(rows("view add")) == ["Add Split View"])
    #expect(titles(rows("lit")).isEmpty)
    #expect(titles(rows("menu")).isEmpty, "the names of menus do not match")
    #expect(titles(rows("COPY L\u{00EF}nk")) == ["Copy Link"])
  }

  @Test func namesThatBeginWithTheTextComeFirstThenLastUsedThenTheMenuBar() {
    #expect(titles(rows("archive")) == ["Archive Tab", "Show Archive"])
    #expect(titles(rows("archive", recent: ["Show Archive"])) == ["Archive Tab", "Show Archive"])
    #expect(titles(rows("copy")) == ["Copy", "Copy Link"])
    #expect(titles(rows("copy", recent: ["Copy Link"])) == ["Copy Link", "Copy"])
  }

  @Test func afterCmdTCommandsNeedTwoCharactersAndStandAboveSearch() {
    #expect(titles(rows("c")).isEmpty)
    #expect(titles(rows("c", searchesMenus: true)) == ["Copy", "Copy Link"])
    #expect(rows("co").last?.kind.name == "search")
    #expect(titles(rows("")).isEmpty)
    #expect(rows("zqxv") == rows("zqxv") { $0.commands = [] }, "nothing matches: the list is as it was")
  }

  @Test func atMostThreeRowsAndUnusableOnesArePassedOver() {
    let recent = ["Gone", "Zoom In", "Copy", "Show Archive", "Copy Link"]
    #expect(titles(rows("", searchesMenus: true, recent: recent)) == ["Zoom In", "Copy", "Show Archive"])
    let many = rows("tab", searchesMenus: true) {
      $0.commands = (1...5).map { Results.Command(id: Self.id("\($0)"), title: "Tab \($0)", menus: "") }
    }
    #expect(titles(many).count == 3)
    #expect(Results.groupHeaders(of: many)[0] == "Commands")
  }

  // MARK: Rows

  @Test func aRowSaysItsNameMenusAndKey() {
    let shown = rows("add split", searchesMenus: true) {
      $0.commands = [.init(id: Self.id("a"), title: "Add Split View", menus: "View", shortcut: "\u{2303}\u{21E7}=",
                           spokenShortcut: "Control Shift Equals")]
    }
    #expect(shown[0].symbolName == "command")
    #expect(shown[0].secondaryText == "View")
    #expect(shown[0].verb == nil)
    #expect(shown[0].commandBarLabel(position: 1, of: 8)
              == "Add Split View, View, Control Shift Equals, menu command, 1 of 8")
  }

  // MARK: The menu bar

  /// Answers every command, so the whole menu bar counts as usable.
  private final class Everything: NSResponder {
    override func responds(to selector: Selector!) -> Bool { true }
  }

  @Test func theListIsWhatSettingsListsOneByOne() throws {
    _ = NSApplication.shared
    let menu = MainMenu.make(commands: AppCommands()).menu
    let found = MenuCommands.available(in: menu, from: Everything())
    let names = found.map(\.title)
    #expect(Set(names).count == names.count, "no name twice")
    #expect(!names.contains("Search Menus...") && !names.contains("Open Command Bar"))
    #expect(!names.contains { $0.hasPrefix("Go to Sidebar Item") || $0.hasPrefix("Switch to Split View") })
    let print = try #require(found.first { $0.title == "Print..." })
    #expect(print.menus == "File")
    #expect(print.spokenShortcut == "Command P")
    #expect(names.contains("Copy") && names.contains("Zoom In"))
    #expect(found.contains { $0.menus.contains(" > ") })
  }

  @Test func aCommandNobodyAnswersIsLeftOut() {
    _ = NSApplication.shared
    let commands = AppCommands()                    // the menu items hold it weakly
    let menu = MainMenu.make(commands: commands).menu
    let names = withExtendedLifetime(commands) { MenuCommands.available(in: menu, from: nil).map(\.title) }
    #expect(!names.contains("Copy") && !names.contains("New Tab"))
    #expect(names.contains("New Window"), "it has a target of its own")
  }

  // MARK: Last used

  @Test func lastUsedKeepsTenIdentifiersTheNewestFirst() throws {
    let name = "arkt.tests.recent-commands.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let settings = CommandBarSettings(defaults: defaults)
    for index in 0..<12 { settings.noteCommandUsed(Self.id("\(index)")) }
    settings.noteCommandUsed(Self.id("5"))
    let expected = ["5", "11", "10", "9", "8", "7", "6", "4", "3", "2"]
    #expect(settings.recentCommands.map(\.rawValue) == expected)
    #expect(CommandBarSettings(defaults: defaults).recentCommands.map(\.rawValue) == expected)
    #expect(defaults.persistentDomain(forName: name)?.keys.sorted() == [CommandBarSettings.recentCommandsDefaultsKey])
  }

  // MARK: Size

  @Test func sixFullGroupsAre859HighAndFitFrom1246() {
    let headers = Set(stride(from: 0, to: 18, by: 3))
    let window = NSRect(x: 0, y: 0, width: 1280, height: 1246)
    #expect(CommandBarGeometry.frame(in: window, pageArea: nil, rowCount: 18, headers: headers).height == 859)
  }
}
