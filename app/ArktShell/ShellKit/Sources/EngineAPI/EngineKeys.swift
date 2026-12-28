import AppKit

// MARK: - Shortcuts a page took or left (#441)

extension EngineClient {
  public var reportsPageKeys: Bool { false }
}

extension EngineWindowHosting {
  public func keyDownUsedByPage(_ event: NSEvent, in tab: TabID?) {}
}

extension NSEvent {
  /// A key down an engine reports with `reportsPageKeys`: one with Command or Control, or F1 to F20. Typing is never
  /// reported.
  public var isPageShortcut: Bool {
    guard type == .keyDown else { return false }
    if !modifierFlags.isDisjoint(with: [.command, .control]) { return true }
    guard let scalar = charactersIgnoringModifiers?.unicodeScalars.first else { return false }
    return (NSF1FunctionKey...NSF20FunctionKey).contains(Int(scalar.value))
  }
}
