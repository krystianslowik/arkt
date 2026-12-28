import AppKit
import Carbon.HIToolbox
import Foundation

/// A stable identifier supplied by the shortcut catalog, independent of the displayed title.
public struct ShortcutActionID: Hashable, Codable, Sendable {
  public let rawValue: String
  public init(_ rawValue: String) { self.rawValue = rawValue }
}

public struct ShortcutBinding: Hashable, Sendable {
  public let key: String
  public let modifiers: NSEvent.ModifierFlags

  public init(key: String, modifiers: NSEvent.ModifierFlags) {
    self.key = key.lowercased()
    var flags = modifiers.intersection([.command, .option, .control, .shift])
    if key.lowercased() != key { flags.insert(.shift) }
    self.modifiers = flags
  }

  /// One form for the ways a shifted key is written: a menu item holds "+", or "=" with Shift, and the recorder gets
  /// "+" with Shift. US punctuation; compare bindings by it, never store it.
  var canonical: ShortcutBinding {
    guard let base = Self.unshifted[key] else { return self }
    return ShortcutBinding(key: base, modifiers: modifiers.union(.shift))
  }

  private static let unshifted: [String: String] = [
    "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "_": "-",
    "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
  ]

  public func hash(into hasher: inout Hasher) {
    hasher.combine(key)
    hasher.combine(modifiers.rawValue)
  }
}

public struct ShortcutDefinition: Sendable {
  public let id: ShortcutActionID
  public let title: String
  public let defaultBinding: ShortcutBinding?

  public init(id: ShortcutActionID, title: String, defaultBinding: ShortcutBinding?) {
    self.id = id
    self.title = title
    self.defaultBinding = defaultBinding
  }
}

/// A missing override means the catalog default; a cleared override deliberately has no binding.
public enum ShortcutOverride: Equatable, Sendable {
  case binding(ShortcutBinding)
  case cleared
}

@MainActor
public final class ShortcutEditorModel {
  private struct StoredOverride: Codable {
    let key: String?
    let modifiers: UInt?
  }

  /// A damaged entry must not discard the rest of the user's overrides.
  private struct DecodedOverride: Decodable {
    let value: StoredOverride?
    init(from decoder: Decoder) { value = try? StoredOverride(from: decoder) }
  }

  private static let defaultsKey = "shortcutOverrides"
  private static let prioritiesKey = "shortcutPriorities"
  public let catalog: [ShortcutDefinition]
  public private(set) var overrides: [ShortcutActionID: ShortcutOverride] = [:]
  /// Who gets the key first, for the commands where the user chose something else (#441).
  public private(set) var priorities: [ShortcutActionID: ShortcutPriority] = [:]
  public private(set) var recordingAction: ShortcutActionID?
  public private(set) var conflictingActions: [ShortcutActionID] = []
  public struct ProtectedConflict: Equatable {
    public let title: String
    public let binding: ShortcutBinding
    /// How the user frees the key, for an owner that can be turned off.
    public var remedy: String? = nil
  }
  public private(set) var protectedConflicts: [ProtectedConflict] = []
  /// Why the last key pressed while recording was refused; nil once a key is accepted or recording ends.
  public enum Rejection: Equatable, Sendable {
    case needsCommandOrControl, textEditing, confirmOrFocusKey
    /// Extension shortcuts only (#597): a key `chrome.commands` cannot name, and Option with Command or Control.
    case notAnExtensionKey, optionWithCommandOrControl
  }
  public private(set) var rejection: Rejection?
  /// Saved entries for actions this build does not list (a newer build's catalog); written back on every save.
  private var foreignOverrides: [String: StoredOverride] = [:]
  /// The same for priorities, and for a value this build does not know.
  private var foreignPriorities: [String: String] = [:]
  /// Reset asks about the default key first: Use then takes the priority back too.
  private var resetsPriority = false
  /// The engine tells every shortcut a page left, also one without Command (`EngineClient.reportsPageKeys`).
  public var pagesReturnAllKeys = false
  private var usedByPage: Set<ShortcutActionID> = []
  /// The "press twice" commands that ran.
  var presses = ShortcutPresses()
  /// Saved requests that cannot currently be applied without taking a noneditable command's key.
  public private(set) var blockedOverrides: [ShortcutActionID: [ProtectedConflict]] = [:]
  public var pendingShortcut: ShortcutBinding? { pendingBinding }
  var protectedOwners: (@MainActor (ShortcutBinding) -> [ProtectedConflict])? {
    didSet { refreshBlockedOverrides() }
  }
  /// The extension commands that hold a binding (#597, `ExtensionShortcutsModel.connect`). Unlike a protected owner,
  /// Use takes the binding from them (`releaseExtensionOwners`).
  var extensionOwners: (@MainActor (ShortcutBinding) -> [ProtectedConflict])?
  /// Clears the binding from every extension command that holds it; false when the engine kept it on any of them (and
  /// nothing changed).
  var releaseExtensionOwners: (@MainActor (ShortcutBinding) -> Bool)?
  /// The extension commands holding the recorded binding while the conflict notice is open.
  public private(set) var extensionConflicts: [ProtectedConflict] = []
  /// The recorded binding has an owner, so the conflict notice is open.
  public var hasConflict: Bool {
    !conflictingActions.isEmpty || !protectedConflicts.isEmpty || !extensionConflicts.isEmpty
  }
  private var pendingBinding: ShortcutBinding?
  /// Settings > General > Links: the system-wide Option-Command-N (#354) is on. It takes the key before any menu.
  private var littleArktHotKeyIsOn = false
  private static let littleArktHotKey = ShortcutBinding(key: "n", modifiers: [.command, .option])
  private let defaults: UserDefaults
  private var observers: [UUID: @MainActor () -> Void] = [:]

  func observe(_ callback: @escaping @MainActor () -> Void) -> UUID {
    let id = UUID()
    observers[id] = callback
    return id
  }

  func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }

  public init(catalog: [ShortcutDefinition], defaults: UserDefaults) {
    // The first definition owns an ID; duplicate definitions cannot alter lookup or conflict behavior.
    var seen: Set<ShortcutActionID> = []
    self.catalog = catalog.filter { seen.insert($0.id).inserted }
    self.defaults = defaults
    loadPriorities()
    guard let data = defaults.data(forKey: Self.defaultsKey),
          let stored = try? JSONDecoder().decode([String: DecodedOverride].self, from: data) else { return }
    let known = Set(self.catalog.map(\.id.rawValue))
    for (id, entry) in stored where !known.contains(id) {
      if let value = entry.value { foreignOverrides[id] = value }
    }
    for definition in self.catalog {
      guard let value = stored[definition.id.rawValue]?.value else { continue }
      if let key = value.key, let flags = value.modifiers, !key.isEmpty {
        overrides[definition.id] = .binding(ShortcutBinding(key: key, modifiers: .init(rawValue: flags)))
      } else if value.key == nil && value.modifiers == nil {
        overrides[definition.id] = .cleared
      }
    }
    refreshBlockedOverrides()
  }

  private func loadPriorities() {
    let known = Set(catalog.map(\.id))
    for (key, value) in defaults.dictionary(forKey: Self.prioritiesKey) ?? [:] {
      guard let value = value as? String else { continue }
      let id = ShortcutActionID(key)
      if known.contains(id), let priority = ShortcutPriority(rawValue: value) {
        priorities[id] = priority
      } else {
        foreignPriorities[key] = value
      }
    }
  }

  /// Who gets the command's key first: the user's choice, else `ownPriority(of:)`.
  public func priority(for id: ShortcutActionID) -> ShortcutPriority {
    guard canChangePriority(of: id) else { return .arkt }
    let priority = priorities[id] ?? ownPriority(of: id)
    return priority == .website && !canPreferWebsite(id) ? .arkt : priority
  }

  /// Quitting, closing and opening stay Arkt's whatever key they have, so no page can hold the user
  /// (`ShortcutCommands.alwaysArktFirst`). Every other command's key can be given to the page.
  public func canChangePriority(of id: ShortcutActionID) -> Bool {
    fixedReason(for: id) == nil && catalog.contains { $0.id == id }
  }

  /// Why the command has no choice; nil when it has one.
  func fixedReason(for id: ShortcutActionID) -> String? {
    if ShortcutCommands.alwaysArktFirst.contains(id) { return ShortcutPriority.fixedReason }
    guard littleArktHotKeyIsOn, id == ShortcutCommands.newLittleArktWindow, binding(for: id) == Self.littleArktHotKey
    else { return nil }
    return ShortcutPriority.systemWideReason        // macOS takes the key before any window
  }

  /// Website first runs the command when the page leaves the key, which an engine may tell only for one with Command.
  public func canPreferWebsite(_ id: ShortcutActionID) -> Bool {
    pagesReturnAllKeys || binding(for: id)?.modifiers.contains(.command) ?? true
  }

  /// What a command has without a choice: a recorded or reserved key goes to Arkt first, any other to the page.
  private func ownPriority(of id: ShortcutActionID) -> ShortcutPriority {
    if case .binding? = overrides[id] { return .arkt }
    let key = catalog.first { $0.id == id }?.defaultBinding
    return key.map(ReservedKeys.arkt.contains) == true ? .arkt : .website
  }

  /// Whether the user changed the command's key or who gets it first.
  func isChanged(_ id: ShortcutActionID) -> Bool { overrides[id] != nil || priorities[id] != nil }

  /// Whether Reset All has anything to reset.
  var hasChanges: Bool { !overrides.isEmpty || !priorities.isEmpty }

  /// True the first time.
  func noteUsedByPage(_ id: ShortcutActionID) -> Bool { usedByPage.insert(id).inserted }

  /// nil, or what the command has anyway, takes the choice back.
  public func setPriority(_ priority: ShortcutPriority?, for id: ShortcutActionID) {
    guard canChangePriority(of: id), priority != .website || canPreferWebsite(id) else { return }
    priorities[id] = priority == ownPriority(of: id) ? nil : priority
    foreignPriorities[id.rawValue] = nil
    persist()
  }

  public func binding(for id: ShortcutActionID) -> ShortcutBinding? {
    guard let definition = catalog.first(where: { $0.id == id }) else { return nil }
    guard blockedOverrides[id] == nil else { return nil }
    switch overrides[id] {
    case .binding(let binding): return binding
    case .cleared: return nil
    case nil: return definition.defaultBinding
    }
  }

  /// Whether the keyboard layout types a key only with Shift.
  var needsShift: @MainActor (String) -> Bool = { KeyboardLayout.needsShift($0) }

  /// `binding(for:)` as a menu item holds it. The recorder stores Cmd-Shift-1 as "!" with Shift; the engine looks for
  /// "!" without it, or "1" with it (#1068). The first keeps the character the user typed; the second needs a US
  /// layout. Left alone: a key the layout also types without Shift, and one that `canonical` does not know, which would
  /// then share its form with another binding ("1" on a French layout: Cmd-Shift-1 and Cmd-1).
  ///
  /// The keypad's "*" with Command also runs a command on Cmd-Shift-8 this way (and its "+" one on Cmd-Shift-=, once
  /// Zoom In has moved). It takes no other command's key: `canonical` treats both as one shortcut.
  ///
  /// The menu bar keeps the form of the layout at launch or at the last shortcut change: nothing applies it again when
  /// the layout changes (#1025).
  func menuBinding(for id: ShortcutActionID) -> ShortcutBinding? {
    guard let binding = binding(for: id) else { return nil }
    guard binding.modifiers.contains(.shift), binding.canonical.key != binding.key, needsShift(binding.key) else {
      return binding
    }
    return ShortcutBinding(key: binding.key, modifiers: binding.modifiers.subtracting(.shift))
  }

  public func setBinding(_ binding: ShortcutBinding?, for id: ShortcutActionID) {
    guard let definition = catalog.first(where: { $0.id == id }) else { return }
    store(binding, for: definition)
    persist()
  }

  private func store(_ binding: ShortcutBinding?, for definition: ShortcutDefinition) {
    if binding?.canonical == definition.defaultBinding?.canonical {
      overrides.removeValue(forKey: definition.id)
    } else if let binding {
      overrides[definition.id] = .binding(binding)
    } else {
      overrides[definition.id] = .cleared
    }
  }

  /// Clears every command whose saved or default key matches, Unavailable ones included: one left behind would become
  /// active on the key as soon as its owner lost it.
  private func clearCommands(where matches: (ShortcutBinding) -> Bool, except id: ShortcutActionID? = nil) {
    for definition in catalog where definition.id != id {
      let held: ShortcutBinding? = switch overrides[definition.id] {
      case .binding(let binding): binding
      case .cleared: nil
      case nil: definition.defaultBinding
      }
      if let held, matches(held) { store(nil, for: definition) }
    }
  }

  /// The titles of the Unavailable commands saved on a matching key: Use clears them too, so the notice names them.
  func unavailableCommands(where matches: (ShortcutBinding) -> Bool, except id: ShortcutActionID? = nil) -> [String] {
    catalog.filter { definition in
      guard definition.id != id, blockedOverrides[definition.id] != nil,
            case .binding(let binding)? = overrides[definition.id] else { return false }
      return matches(binding)
    }.map(\.title)
  }

  /// Gives a key, in any of its `forms`, up to an extension command. The result puts it back (`restore`).
  func release(_ forms: [ShortcutBinding]) -> [ShortcutActionID: ShortcutOverride] {
    let before = overrides
    clearCommands(where: forms.contains)
    if overrides != before { persist() }
    return before
  }

  func restore(_ saved: [ShortcutActionID: ShortcutOverride]) {
    guard overrides != saved else { return }
    overrides = saved
    persist()
  }

  public func reset(_ id: ShortcutActionID) {
    guard let definition = catalog.first(where: { $0.id == id }) else { return }
    if let binding = definition.defaultBinding {
      let conflicts = catalog.filter { $0.id != id && self.binding(for: $0.id)?.canonical == binding.canonical }.map(\.id)
      let protected = protectedOwners(of: binding, for: id)
      let extensions = extensionOwners?(binding) ?? []
      if !conflicts.isEmpty || !protected.isEmpty || !extensions.isEmpty {
        beginRecording(id)
        resetsPriority = true
        pendingBinding = binding
        conflictingActions = conflicts
        protectedConflicts = protected
        extensionConflicts = extensions
        return
      }
    }
    overrides.removeValue(forKey: id)
    priorities[id] = nil
    foreignPriorities[id.rawValue] = nil
    if recordingAction == id { cancelRecording() }
    persist()
  }

  /// The changed commands whose default an extension command uses now, with those extension commands.
  var extensionHeldDefaults: [(definition: ShortcutDefinition, owners: [ProtectedConflict])] {
    catalog.compactMap { definition in
      guard overrides[definition.id] != nil, let binding = definition.defaultBinding,
            let owners = extensionOwners?(binding), !owners.isEmpty else { return nil }
      return (definition, owners)
    }
  }

  /// Extensions keep their keys: a command whose default one of them uses keeps its own saved shortcut, which is
  /// Unavailable when it is another command's default. Returns those commands (`extensionHeldDefaults`).
  @discardableResult
  func resetAll() -> [(definition: ShortcutDefinition, owners: [ProtectedConflict])] {
    let kept = extensionHeldDefaults
    let ids = Set(kept.map(\.definition.id))
    overrides = overrides.filter { ids.contains($0.key) }
    foreignOverrides.removeAll()
    priorities.removeAll()
    foreignPriorities.removeAll()
    cancelRecording()
    persist()
    return kept
  }

  public func beginRecording(_ id: ShortcutActionID) {
    cancelRecording()
    guard catalog.contains(where: { $0.id == id }) else { return }
    recordingAction = id
  }

  public func cancelRecording() {
    recordingAction = nil
    resetsPriority = false
    pendingBinding = nil
    conflictingActions = []
    protectedConflicts = []
    extensionConflicts = []
    rejection = nil
  }

  public func record(event: NSEvent) {
    guard event.type == .keyDown, let id = recordingAction else { return }
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    let code = Int(event.keyCode)
    if code == kVK_Escape && flags.isEmpty { cancelRecording(); return }
    if (code == kVK_Delete || code == kVK_ForwardDelete) && flags.isEmpty {
      setBinding(nil, for: id)
      cancelRecording()
      return
    }
    guard let key = event.charactersIgnoringModifiers, !key.isEmpty else { return }
    if let reason = Self.rejection(keyCode: code, key: key, flags: flags) {
      rejection = reason
      return
    }
    rejection = nil
    let binding = ShortcutBinding(key: key.lowercased(), modifiers: event.modifierFlags)
    let conflicts = catalog.filter { $0.id != id && self.binding(for: $0.id)?.canonical == binding.canonical }.map(\.id)
    let protected = protectedOwners(of: binding, for: id)
    let extensions = extensionOwners?(binding) ?? []
    if conflicts.isEmpty && protected.isEmpty && extensions.isEmpty {
      setBinding(binding, for: id)
      cancelRecording()
    } else {
      pendingBinding = binding
      conflictingActions = conflicts
      protectedConflicts = protected
      extensionConflicts = extensions
    }
  }

  public func keepExisting() { cancelRecording() }

  public func useRecordedShortcut() {
    guard let id = recordingAction, let binding = pendingBinding else { return }
    // A dynamic menu owner may have appeared while the notice was open.
    protectedConflicts = protectedOwners(of: binding, for: id)
    guard protectedConflicts.isEmpty else { return }
    // Extension commands holding it now (one may have taken it while the notice was open) lose it; if the engine
    // refuses, Use changes nothing and the notice stays.
    let holders = extensionOwners?(binding) ?? []
    if !holders.isEmpty, releaseExtensionOwners?(binding) != true {
      extensionConflicts = holders
      return
    }
    // Read again, so changes made while the notice is open cannot create duplicates.
    clearCommands(where: { $0.canonical == binding.canonical }, except: id)
    if resetsPriority { priorities[id] = nil }
    setBinding(binding, for: id)
    cancelRecording()
  }

  /// The recorder's key rules (maintainer decision 2026-11-16, #828): an edited binding goes to the menu before the
  /// focused view (`ShortcutCatalog.reserves`), so it must never take typing or text editing from a field or a page.
  /// It needs Command or Control, bare F1 ... F20 aside; Return, Tab and Escape stay theirs with any modifier; Cmd or
  /// Opt with an arrow or Delete, and Ctrl with an Emacs editing letter, stay the text system's.
  static func rejection(keyCode: Int, key: String, flags: NSEvent.ModifierFlags) -> Rejection? {
    if [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape].contains(keyCode) { return .confirmOrFocusKey }
    let unshifted = flags.subtracting(.shift)
    let arrows = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Delete, kVK_ForwardDelete]
    if arrows.contains(keyCode), unshifted == .command || unshifted == .option { return .textEditing }
    if unshifted == .control, key.count == 1, "abdefhklnoptvy".contains(key.lowercased()) { return .textEditing }
    if flags.contains(.command) || flags.contains(.control) { return nil }
    let functionKeys = UInt32(NSF1FunctionKey)...UInt32(NSF20FunctionKey)
    if key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first, functionKeys.contains(scalar.value) {
      return nil
    }
    return .needsCommandOrControl
  }

  /// The recorder's rules applied to a stored binding, its key mapped back to the key code the rules check.
  static func rejection(for binding: ShortcutBinding) -> Rejection? {
    func scalar(_ value: Int) -> String { String(UnicodeScalar(UInt32(value))!) }
    let codes: [String: Int] = [
      "\r": kVK_Return, "\u{3}": kVK_ANSI_KeypadEnter, "\t": kVK_Tab, "\u{1b}": kVK_Escape, "\u{7f}": kVK_Delete,
      "\u{8}": kVK_Delete, scalar(NSDeleteFunctionKey): kVK_ForwardDelete, scalar(NSLeftArrowFunctionKey): kVK_LeftArrow,
      scalar(NSRightArrowFunctionKey): kVK_RightArrow, scalar(NSUpArrowFunctionKey): kVK_UpArrow,
      scalar(NSDownArrowFunctionKey): kVK_DownArrow,
    ]
    return rejection(keyCode: codes[binding.key] ?? -1, key: binding.key, flags: binding.modifiers)
  }

  /// Follows the setting. New Little Arkt Window may share the key; every other command loses it while it is on.
  public func setLittleArktHotKey(isOn: Bool) {
    guard isOn != littleArktHotKeyIsOn else { return }
    littleArktHotKeyIsOn = isOn
    refreshBlockedOverrides()
    notify()
  }

  /// Who holds `binding` and cannot lose it to `id`.
  private func protectedOwners(of binding: ShortcutBinding, for id: ShortcutActionID) -> [ProtectedConflict] {
    let hotKey = Self.littleArktHotKey
    guard littleArktHotKeyIsOn, id != ShortcutCommands.newLittleArktWindow, binding == hotKey else {
      return protectedOwners?(binding) ?? []
    }
    return [ProtectedConflict(title: "the system-wide Little Arkt shortcut", binding: hotKey,
                              remedy: "Turn it off in General, Links, or keep the existing shortcut and try another.")]
  }

  private func notify() {
    for callback in Array(observers.values) { callback() }
  }

  private func persist() {
    // A key back at its default may make the saved choice what the command has anyway: nothing to keep then.
    for (id, priority) in priorities where overrides[id] == nil && priority == ownPriority(of: id) {
      priorities[id] = nil
    }
    refreshBlockedOverrides()
    var stored = foreignOverrides
    for (id, value) in overrides {
      switch value {
      case .binding(let binding):
        stored[id.rawValue] = StoredOverride(key: binding.key, modifiers: binding.modifiers.rawValue)
      case .cleared:
        stored[id.rawValue] = StoredOverride(key: nil, modifiers: nil)
      }
    }
    if stored.isEmpty { defaults.removeObject(forKey: Self.defaultsKey) }
    else if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.defaultsKey) }
    let chosen = priorities.reduce(into: foreignPriorities) { $0[$1.key.rawValue] = $1.value.rawValue }
    if chosen.isEmpty { defaults.removeObject(forKey: Self.prioritiesKey) }
    else { defaults.set(chosen, forKey: Self.prioritiesKey) }
    notify()
  }

  private func refreshBlockedOverrides() {
    var blocked: [ShortcutActionID: [ProtectedConflict]] = [:]
    // Of two commands saved on one key, the first in the menu has it.
    var holders: [ShortcutBinding: String] = [:]
    for definition in catalog {
      let id = definition.id
      guard case .binding(let binding) = overrides[id] else { continue }
      // A key saved before the recorder's rules (or by hand) that the rules refuse stays stored but never applies.
      var owners = Self.rejection(for: binding) != nil
        ? [ProtectedConflict(title: "text editing", binding: binding)] : protectedOwners(of: binding, for: id)
      // Another command's untouched default: saved before that command could be changed (#946), or its default is new.
      // Recording takes the key from its owner, which leaves the owner an override.
      owners += catalog.filter {
        $0.id != id && overrides[$0.id] == nil && $0.defaultBinding?.canonical == binding.canonical
      }.map { ProtectedConflict(title: $0.title, binding: binding) }
      if owners.isEmpty, let holder = holders[binding.canonical] {
        owners = [ProtectedConflict(title: holder, binding: binding)]
      }
      if owners.isEmpty { holders[binding.canonical] = definition.title } else { blocked[id] = owners }
    }
    blockedOverrides = blocked
  }
}
