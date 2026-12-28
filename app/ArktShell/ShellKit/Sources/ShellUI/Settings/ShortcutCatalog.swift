import AppKit
import Carbon.HIToolbox
import EngineAPI
import ObjectiveC

/// Settings > Shortcuts: the main menu's commands and their key equivalents by top-level menu, what the shortcut editor
/// can change of them (#119, #946), and the search over them.
@MainActor
public enum ShortcutCatalog {
  /// The id of a command the editor can change (`ShortcutCommands`).
  private static func actionID(_ item: NSMenuItem) -> ShortcutActionID? {
    guard let command = ShortcutCommands.command(for: item), command.readOnlyReason == nil else { return nil }
    return command.id
  }

  /// The item's key, "" for none. A key the user removed in System Settings (App Shortcuts) reads as U+0000.
  private static func key(of item: NSMenuItem) -> String { item.keyEquivalent == "\0" ? "" : item.keyEquivalent }

  private static func title(of item: NSMenuItem) -> String {
    ShortcutCommands.command(for: item)?.title ?? item.title
  }

  private static func items(in menu: NSMenu) -> [NSMenuItem] {
    menu.items.flatMap { item in [item] + (item.submenu.map { items(in: $0) } ?? []) }
  }

  /// The first visible occurrence supplies the original default for each supported action.
  /// Binding changes key equivalents, so capture the original before either reading or applying an override.
  public static func definitions(from menu: NSMenu) -> [ShortcutDefinition] {
    var seen: Set<ShortcutActionID> = []
    return items(in: menu).compactMap { item in
      guard let id = actionID(item), seen.insert(id).inserted else { return nil }
      return ShortcutDefinition(id: id, title: title(of: item), defaultBinding: originalBinding(for: item))
    }
  }

  /// Replacing a binding disconnects the previous model before applying the new one.
  public static func bind(model: ShortcutEditorModel, to menu: NSMenu) {
    unbind(from: menu)
    let binding = MenuBinding(model: model, menu: menu)
    objc_setAssociatedObject(menu, &bindingKey, binding, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    binding.start()
  }

  /// Disconnect a menu being replaced, even if another owner still retains it.
  public static func unbind(from menu: NSMenu) {
    if let previous = objc_getAssociatedObject(menu, &bindingKey) as? MenuBinding {
      previous.model.removeObserver(previous.observer)
      previous.model.protectedOwners = nil
      objc_setAssociatedObject(menu, &bindingKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
  }

  /// The shortcut editor's model `menu` follows.
  static func boundModel(of menu: NSMenu) -> ShortcutEditorModel? {
    (objc_getAssociatedObject(menu, &bindingKey) as? MenuBinding)?.model
  }

  /// The bound model's overrides are routed before a focused page; a default keeps the routing it has without the
  /// editor (`ReservedKeys`; Cmd-S stays the page's first, so an editor page keeps its Save), and a cleared action
  /// reserves nothing. A binding matches as
  /// `ReservedKeys` matches (#497): by the character the key types without modifiers, or, when that is not ASCII (a
  /// Cyrillic layout), by the US key code for the binding's character; Caps Lock changes nothing.
  static func reserves(_ event: NSEvent, in menu: NSMenu?) -> Bool {
    guard let menu, let bound = objc_getAssociatedObject(menu, &bindingKey) as? MenuBinding,
          let press = ShortcutPress(event) else { return false }
    return bound.model.catalog.contains { definition in
      guard case .binding? = bound.model.overrides[definition.id],
            let binding = bound.model.binding(for: definition.id) else { return false }
      return matches(binding, typed: press.typed, keyCode: press.keyCode, modifiers: press.modifiers)
    }
  }

  /// The command whose key `event` is and what the user chose for it (#441); nil without a choice.
  static func chosenPriority(for event: NSEvent,
                             in menu: NSMenu?) -> (id: ShortcutActionID, priority: ShortcutPriority)? {
    ShortcutPress(event).flatMap { chosenPriority(for: $0, in: menu) }
  }

  static func chosenPriority(for press: ShortcutPress,
                             in menu: NSMenu?) -> (id: ShortcutActionID, priority: ShortcutPriority)? {
    guard let model = menu.flatMap(boundModel(of:)), !model.priorities.isEmpty else { return nil }
    let chosen = command(for: press, among: model.priorities.keys.lazy.filter(model.canChangePriority), of: model)
    if let chosen { return (chosen, model.priority(for: chosen)) }
    return menu.flatMap { secondKeyPriority(for: press, in: $0, of: model) }
  }

  /// The same for a command's hidden second key, which keeps its key when the first one changes.
  private static func secondKeyPriority(for press: ShortcutPress, in menu: NSMenu, of model: ShortcutEditorModel)
    -> (id: ShortcutActionID, priority: ShortcutPriority)? {
    for item in items(in: menu) where !key(of: item).isEmpty {
      guard let id = ShortcutCommands.command(forSecondKeyOf: item)?.id, model.priorities[id] != nil,
            model.canChangePriority(of: id) else { continue }
      let binding = ShortcutBinding(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask)
      guard [binding, binding.canonical].contains(where: {
        matches($0, typed: press.typed, keyCode: press.keyCode, modifiers: press.modifiers)
      }) else { continue }
      let priority = model.priority(for: id)
      // As `canPreferWebsite`: a page's unused F12 may never come back to the menu.
      let isLost = priority == .website && !model.pagesReturnAllKeys && !binding.modifiers.contains(.command)
      return (id, isLost ? .arkt : priority)
    }
    return nil
  }

  /// The first of `ids` whose key `press` is.
  static func command(for press: ShortcutPress, among ids: some Sequence<ShortcutActionID>,
                      of model: ShortcutEditorModel) -> ShortcutActionID? {
    ids.first { id in
      guard let binding = model.binding(for: id) else { return false }
      return [binding, binding.canonical].contains {
        matches($0, typed: press.typed, keyCode: press.keyCode, modifiers: press.modifiers)
      }
    }
  }

  /// Whether a key press that types `typed` (without modifiers) on `keyCode` is `binding`.
  static func matches(_ binding: ShortcutBinding, typed: [String], keyCode: Int,
                      modifiers: NSEvent.ModifierFlags) -> Bool {
    guard binding.modifiers == ReservedKeys.significant(modifiers) else { return false }
    let typed = typed.map { $0.lowercased() }.filter { !$0.isEmpty }
    if typed.contains(binding.key) { return true }
    let ascii = typed.first.map { $0.unicodeScalars.count == 1 && $0.unicodeScalars.allSatisfy(\.isASCII) } ?? false
    return !ascii && usKeyCodes[binding.key] == keyCode
  }

  /// The US key code of each ASCII character a binding can hold.
  private static let usKeyCodes: [String: Int] = {
    let keys: [(String, Int)] = [
      ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E), ("f", kVK_ANSI_F),
      ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J), ("k", kVK_ANSI_K), ("l", kVK_ANSI_L),
      ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O), ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R),
      ("s", kVK_ANSI_S), ("t", kVK_ANSI_T), ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X),
      ("y", kVK_ANSI_Y), ("z", kVK_ANSI_Z), ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3),
      ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
      ("-", kVK_ANSI_Minus), ("=", kVK_ANSI_Equal), ("[", kVK_ANSI_LeftBracket), ("]", kVK_ANSI_RightBracket),
      (";", kVK_ANSI_Semicolon), ("'", kVK_ANSI_Quote), (",", kVK_ANSI_Comma), (".", kVK_ANSI_Period),
      ("/", kVK_ANSI_Slash), ("\\", kVK_ANSI_Backslash), ("`", kVK_ANSI_Grave),
    ]
    return Dictionary(uniqueKeysWithValues: keys)
  }()

  /// Whether `event` is the key of a command that no page and no Developer Tools may take
  /// (`ShortcutCommands.alwaysArktFirst`), as `menu` has it now, so a key the user recorded counts too.
  static func isAlwaysArktFirst(_ event: NSEvent, in menu: NSMenu?) -> Bool {
    guard let menu, event.type == .keyDown else { return false }
    let typed = [event.characters(byApplyingModifiers: []), event.charactersIgnoringModifiers].compactMap { $0 }
    return items(in: menu).contains { item in
      guard !key(of: item).isEmpty, let id = ShortcutCommands.command(for: item)?.id,
            ShortcutCommands.alwaysArktFirst.contains(id) else { return false }
      let binding = ShortcutBinding(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask)
      return matches(binding, typed: typed, keyCode: Int(event.keyCode), modifiers: event.modifierFlags)
    }
  }

  /// Keys Arkt owns outside the main menu, and Space 1 ... 9's Ctrl-digits, which the Spaces menu lists only for the
  /// main shell window (none while Settings is main). Recording one opens the protected conflict notice; a saved one
  /// is Unavailable. Return and Tab keys (the command bar's Cmd-Return, Ctrl-Tab) are refused by the recorder first.
  static let ownersOutsideTheMenu: [ShortcutEditorModel.ProtectedConflict] = {
    var owners: [ShortcutEditorModel.ProtectedConflict] = [
      .init(title: "Open in Space (Peek, Little Arkt)", binding: ShortcutBinding(key: "o", modifiers: .command)),
      .init(title: "Open In (Little Arkt)", binding: ShortcutBinding(key: "o", modifiers: [.command, .option])),
      .init(title: "Tab Switcher", binding: ShortcutBinding(key: "`", modifiers: .control)),
      .init(title: "Close Tab in the Tab Switcher", binding: ShortcutBinding(key: "w", modifiers: .control)),
      .init(title: "Remove Suggestion (command bar)",
            binding: ShortcutBinding(key: "\u{7f}", modifiers: [.command, .option])),
    ]
    owners += (1...SpacesMenu.keyedCount).map {
      .init(title: "Space \($0)", binding: ShortcutBinding(key: "\($0)", modifiers: .control))
    }
    return owners
  }()

  /// What Arkt keeps, by binding (#597), in one walk of the menu: main-menu items whose action is not in `editable`
  /// (the editor's own actions are checked through the editor), and the keys owned outside the menu.
  static func keptOwnerIndex(in menu: NSMenu?, editable: Set<ShortcutActionID>) -> [ShortcutBinding: [String]] {
    var index: [ShortcutBinding: [String]] = [:]
    func add(_ title: String, _ binding: ShortcutBinding) {
      if !(index[binding] ?? []).contains(title) { index[binding, default: []].append(title) }
    }
    for item in menu.map(items(in:)) ?? [] where item.submenu == nil && !item.isSeparatorItem
      && !key(of: item).isEmpty {
      if let id = actionID(item), editable.contains(id) { continue }
      add(item.title, ShortcutBinding(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask))
    }
    for owner in ownersOutsideTheMenu { add(owner.title, owner.binding) }
    return index
  }

  private static var bindingKey: UInt8 = 0
  private static var originalBindingKey: UInt8 = 0

  @MainActor private final class OriginalBinding {
    let value: ShortcutBinding?
    init(_ value: ShortcutBinding?) { self.value = value }
  }

  private static var alternateKey: UInt8 = 0

  /// Whether the menu was built with the item as an alternate; asked before a binding changes it.
  private static func isAlternateByDefault(_ item: NSMenuItem) -> Bool {
    if let original = objc_getAssociatedObject(item, &alternateKey) as? NSNumber { return original.boolValue }
    objc_setAssociatedObject(item, &alternateKey, NSNumber(value: item.isAlternate), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return item.isAlternate
  }

  private static func originalBinding(for item: NSMenuItem) -> ShortcutBinding? {
    if let original = objc_getAssociatedObject(item, &originalBindingKey) as? OriginalBinding {
      return original.value
    }
    let binding = key(of: item).isEmpty ? nil : ShortcutBinding(key: item.keyEquivalent,
                                                                    modifiers: item.keyEquivalentModifierMask)
    objc_setAssociatedObject(item, &originalBindingKey, OriginalBinding(binding), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return binding
  }

  @MainActor private final class MenuBinding {
    let model: ShortcutEditorModel
    weak var menu: NSMenu?
    var observer = UUID()
    init(model: ShortcutEditorModel, menu: NSMenu) { self.model = model; self.menu = menu }
    func start() {
      model.protectedOwners = { [weak self, weak menu] candidate in
        guard let self, let menu else { return [] }
        let editable = Set(self.model.catalog.map(\.id))
        let inMenu = ShortcutCatalog.items(in: menu).compactMap { item -> ShortcutEditorModel.ProtectedConflict? in
          guard item.submenu == nil, !item.isSeparatorItem,
                !ShortcutCatalog.key(of: item).isEmpty else { return nil }
          if let id = ShortcutCatalog.actionID(item), editable.contains(id) { return nil }
          let binding = ShortcutBinding(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask)
          guard binding.canonical == candidate.canonical else { return nil }
          return ShortcutEditorModel.ProtectedConflict(title: item.title, binding: binding)
        }
        return inMenu.isEmpty ? ShortcutCatalog.ownersOutsideTheMenu.filter { $0.binding.canonical == candidate.canonical } : inMenu
      }
      observer = model.observe { [weak self] in self?.apply() }
      apply()
    }
    func apply() {
      guard let menu else { return }
      let supported = Set(model.catalog.map(\.id))
      var alternates: [NSMenuItem] = []
      for item in ShortcutCatalog.items(in: menu) {
        guard let id = ShortcutCatalog.actionID(item), supported.contains(id) else { continue }
        _ = ShortcutCatalog.originalBinding(for: item)
        if ShortcutCatalog.isAlternateByDefault(item) { alternates.append(item) }
        let binding = model.menuBinding(for: id)
        item.keyEquivalent = binding?.key ?? ""
        item.keyEquivalentModifierMask = binding?.modifiers ?? []
      }
      // AppKit pairs an alternate with the item before it by their common key. Without one it is an item of its own.
      for item in alternates {
        guard let menu = item.menu, case let index = menu.index(of: item), index > 0,
              let previous = menu.item(at: index - 1) else { continue }
        item.isAlternate = !item.keyEquivalent.isEmpty && item.keyEquivalent == previous.keyEquivalent
          && item.keyEquivalentModifierMask != previous.keyEquivalentModifierMask
      }
    }
  }

  public struct Entry: Equatable, Sendable {
    public var title: String
    public var actionID: ShortcutActionID? = nil
    /// Keycaps in AppKit's order: Control, Option, Shift, Command, then the key.
    public var keys: [String]
    /// The keys as VoiceOver reads them: "Shift Command D".
    public var spoken: String
    /// Why the row cannot be changed, for a command the editor leaves alone.
    public var reason: String? = nil
    /// A numbered family's last key ("1" to "8"); nil for a row with one key.
    public var lastKeys: [String]? = nil
    /// What the search finds a numbered family by: each member's title and spoken keys.
    var members: [Member] = []

    struct Member: Equatable, Sendable {
      var title: String
      var spoken: String
    }

    /// The title without a trailing ellipsis.
    public var displayTitle: String {
      for suffix in ["...", "\u{2026}"] where title.hasSuffix(suffix) { return String(title.dropLast(suffix.count)) }
      return title
    }
  }

  public struct Section: Equatable, Sendable {
    public var title: String
    public var entries: [Entry]
  }

  /// Every visible item with a key equivalent, submenus included, grouped by top-level menu; menus without one are
  /// left out. A numbered family is one entry.
  public static func sections(from menu: NSMenu, includeEditableWithoutBindings: Bool = false) -> [Section] {
    menu.items.compactMap { top in
      guard let submenu = top.submenu, !top.isHidden else { return nil }
      var entries: [Entry] = []
      collect(submenu, into: &entries, includeEditableWithoutBindings: includeEditableWithoutBindings)
      return entries.isEmpty ? nil : Section(title: top.title, entries: entries)
    }
  }

  private static func collect(_ menu: NSMenu, into entries: inout [Entry], includeEditableWithoutBindings: Bool) {
    // The Spaces menu lists the main window's Spaces, none while Settings is main; their keys are listed regardless.
    let spaces = menu as? SpacesMenu
    for (index, item) in menu.items.enumerated() {
      if index == spaces?.leadingCount { entries.append(entry(for: .space)) }
      guard !item.isHidden, !item.isSeparatorItem else { continue }
      if item.isAlternate, actionID(item) == nil { continue }
      if let family = ShortcutCommands.family(for: item) {
        let entry = entry(for: family)
        if !entries.contains(entry) { entries.append(entry) }
      } else if let submenu = item.submenu {
        collect(submenu, into: &entries, includeEditableWithoutBindings: includeEditableWithoutBindings)
      } else if let entry = entry(for: item) {
        entries.append(entry)
      } else if includeEditableWithoutBindings, let id = actionID(item) {
        entries.append(Entry(title: title(of: item), actionID: id, keys: [], spoken: "None"))
      }
    }
  }

  private static func entry(for family: ShortcutFamily) -> Entry {
    let members = family.members.compactMap { member in
      entry(for: member.binding).map { (title: member.title, keys: $0.keys, spoken: $0.spoken) }
    }
    let first = members[0], last = members[members.count - 1]
    let isRange = members.count > 1
    return Entry(title: family.title, keys: first.keys,
                 spoken: isRange ? "\(first.spoken) to \(last.spoken)" : first.spoken, reason: family.reason,
                 lastKeys: isRange ? last.keys : nil,
                 members: members.map { Entry.Member(title: $0.title, spoken: $0.spoken) })
  }

  /// The keycaps and words of a binding on its own; nil without a key.
  static func entry(for binding: ShortcutBinding) -> Entry? {
    let item = NSMenuItem(title: "", action: nil, keyEquivalent: binding.key)
    item.keyEquivalentModifierMask = binding.modifiers
    return entry(for: item)
  }

  /// A binding as every notice and the quit warning name it: "Command Comma", where the row's `spoken` has the
  /// character.
  static func words(for binding: ShortcutBinding) -> String {
    let spoken = entry(for: binding)?.spoken ?? binding.key.uppercased()
    guard let name = punctuation[binding.key] else { return spoken }
    return spoken.dropLast(binding.key.count) + name
  }

  private static let punctuation: [String: String] = [
    ",": "Comma", ".": "Period", "/": "Slash", "\\": "Backslash", ";": "Semicolon", ":": "Colon", "'": "Apostrophe",
    "\"": "Quotation Mark", "`": "Backtick", "~": "Tilde", "-": "Hyphen", "_": "Underscore", "=": "Equals", "+": "Plus",
    "[": "Left Bracket", "]": "Right Bracket", "{": "Left Brace", "}": "Right Brace", "(": "Left Parenthesis",
    ")": "Right Parenthesis", "<": "Less Than", ">": "Greater Than", "?": "Question Mark", "!": "Exclamation Mark",
    "@": "At Sign", "#": "Number Sign", "$": "Dollar Sign", "%": "Percent", "^": "Caret", "&": "Ampersand",
    "*": "Asterisk", "|": "Vertical Bar",
  ]

  static func entry(for item: NSMenuItem) -> Entry? {
    let key = key(of: item)
    guard !key.isEmpty else { return nil }
    var modifiers = item.keyEquivalentModifierMask
    if key.count == 1, key.lowercased() != key { modifiers.insert(.shift) }   // "D" is Shift-Command-D
    var keys: [String] = []
    var words: [String] = []
    let order: [(NSEvent.ModifierFlags, String, String)] = [
      (.control, "\u{2303}", "Control"), (.option, "\u{2325}", "Option"), (.shift, "\u{21E7}", "Shift"),
      (.command, "\u{2318}", "Command"),
    ]
    for (flag, glyph, word) in order where modifiers.contains(flag) {
      keys.append(glyph)
      words.append(word)
    }
    let (glyph, word) = name(of: key)
    keys.append(glyph)
    words.append(word)
    return Entry(title: title(of: item), actionID: actionID(item), keys: keys, spoken: words.joined(separator: " "),
                 reason: ShortcutCommands.command(for: item)?.readOnlyReason)
  }

  private static func name(of key: String) -> (glyph: String, word: String) {
    switch key.unicodeScalars.first.map({ Int($0.value) }) {
    case NSRightArrowFunctionKey: ("\u{2192}", "Right Arrow")
    case NSLeftArrowFunctionKey: ("\u{2190}", "Left Arrow")
    case NSUpArrowFunctionKey: ("\u{2191}", "Up Arrow")
    case NSDownArrowFunctionKey: ("\u{2193}", "Down Arrow")
    case 0x20: ("Space", "Space")
    case 0x0D, 0x03: ("\u{21A9}", "Return")
    case 0x09: ("\u{21E5}", "Tab")
    case 0x1B: ("\u{238B}", "Escape")
    case 0x08, 0x7F: ("\u{232B}", "Delete")
    // Keys an extension command can name (#597).
    case NSDeleteFunctionKey: ("\u{2326}", "Forward Delete")
    case NSHomeFunctionKey: ("\u{2196}", "Home")
    case NSEndFunctionKey: ("\u{2198}", "End")
    case NSPageUpFunctionKey: ("\u{21DE}", "Page Up")
    case NSPageDownFunctionKey: ("\u{21DF}", "Page Down")
    case NSInsertFunctionKey: ("Insert", "Insert")
    case let code? where (NSF1FunctionKey...NSF35FunctionKey).contains(code):
      ("F\(code - NSF1FunctionKey + 1)", "F\(code - NSF1FunctionKey + 1)")
    // AppKit's other function keys and control characters draw nothing.
    case let code? where (0xF700...0xF8FF).contains(code) || code < 0x20: ("?", "Unnamed Key")
    default: (key.uppercased(), key.uppercased())
    }
  }

  /// Entries whose title, spoken keys ("Command-E" and "command e" match "Command E") or keycaps ("⌘E") contain
  /// `query`, folded (`SearchText`); sections without a match are dropped. A blank query keeps everything.
  ///
  /// A query that spells a whole shortcut ("Command-E", "shift command d", "\u{2318}E") matches exactly that
  /// combination, so Command-T does not also find Shift-Command-T.
  public static func filter(_ sections: [Section], query: String) -> [Section] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !trimmed.isEmpty else { return sections }
    let combination = Combination(query: trimmed), name = SearchText.fold(trimmed)
    return sections.compactMap { section in
      let entries = section.entries.filter { entry in
        let names = entry.members.isEmpty ? [Entry.Member(title: entry.title, spoken: entry.spoken)] : entry.members
        if let combination, names.contains(where: { combination == Combination(spoken: $0.spoken) }) { return true }
        // "command bar" still finds Open Command Bar
        return ([entry.title] + names.map(\.title)).contains { SearchText.fold($0).contains(name) }
      }
      return entries.isEmpty ? nil : Section(title: section.title, entries: entries)
    }
  }

  /// Modifiers and key, order-free.
  private struct Combination: Equatable {
    var modifiers: Set<String>
    var key: String

    private static let words: [String: String] = [
      "command": "command", "cmd": "command", "shift": "shift", "option": "option", "opt": "option",
      "alt": "option", "control": "control", "ctrl": "control",
    ]
    private static let glyphs: [Character: String] = [
      "\u{2318}": "command", "\u{21E7}": "shift", "\u{2325}": "option", "\u{2303}": "control",
    ]

    init(spoken: String) {
      let words = spoken.lowercased().split(separator: " ").map(String.init)
      let modifiers = words.prefix { Self.words[$0] != nil }
      self.modifiers = Set(modifiers.compactMap { Self.words[$0] })
      key = words.dropFirst(modifiers.count).joined(separator: " ")
    }

    /// nil unless `query` is one or more modifiers followed by a key, as words or as glyphs.
    init?(query: String) {
      let words = query.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "+" }).map(String.init)
      let modifiers = words.prefix { Self.words[$0] != nil }
      if !modifiers.isEmpty, modifiers.count < words.count {
        self.modifiers = Set(modifiers.compactMap { Self.words[$0] })
        key = words.dropFirst(modifiers.count).joined(separator: " ")
        return
      }
      let glyphs = query.prefix { Self.glyphs[$0] != nil }
      guard !glyphs.isEmpty, glyphs.count < query.count else { return nil }
      self.modifiers = Set(glyphs.compactMap { Self.glyphs[$0] })
      key = String(query.dropFirst(glyphs.count)).trimmingCharacters(in: .whitespaces)
    }
  }
}
