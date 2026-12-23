import AppKit
import XCTest

/// Undo and redo in a text field as the Edit menu sends them (#1067).
@MainActor
extension NSWindow {
  /// The field editor of the field being edited.
  func editingText(file: StaticString = #filePath, line: UInt = #line) throws -> NSTextView {
    try XCTUnwrap(firstResponder as? NSTextView, "a field is being edited", file: file, line: line)
  }

  /// Types each of `parts` at the end of the text, each as its own undo step.
  func typeSteps(_ parts: [String], file: StaticString = #filePath, line: UInt = #line) throws {
    let editor = try editingText(file: file, line: line)
    for part in parts {
      editor.breakUndoCoalescing()
      endUndoStep()
      for character in part {
        editor.insertText(String(character), replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
      }
    }
    editor.breakUndoCoalescing()
    endUndoStep()
  }

  /// Sends `undo:` or `redo:` up the responder chain.
  func sendEdit(_ command: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(firstResponder?.tryToPerform(NSSelectorFromString(command), with: nil), true,
                   "\(command) is taken", file: file, line: line)
    endUndoStep()
  }

  /// The undo manager closes its open group at the end of a run loop turn.
  private func endUndoStep() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
}
