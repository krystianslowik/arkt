import AppKit

/// Reports an undo or redo in a text field to the field's delegate as `controlTextDidChange`. AppKit changes the text
/// without that call, so results would stay those of the old text (#1067). Keep it as long as the field; typing does
/// not reach it.
@MainActor
final class FieldUndoReporter: NSObject {
  private weak var field: NSTextField?

  init(_ field: NSTextField) {
    self.field = field
    super.init()
    for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
      NotificationCenter.default.addObserver(self, selector: #selector(undoneOrRedone(_:)), name: name, object: nil)
    }
  }

  /// Every undo manager reports here: only the one of the field being edited counts.
  @objc private func undoneOrRedone(_ notification: Notification) {
    guard let field, let manager = field.currentEditor()?.undoManager,
          manager === notification.object as? UndoManager else { return }
    field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
  }
}
