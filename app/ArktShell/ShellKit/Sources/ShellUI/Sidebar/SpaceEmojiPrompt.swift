import AppKit

/// "Emoji..." on the Space header's Icon menu (D1 on #279): a sheet with one text field, opened together with the
/// system Character Viewer so an emoji can be picked or typed. Set Icon is enabled only while the field holds exactly
/// one emoji (`SpaceIconInfo.validatedEmoji(_:)`); the caller still validates what it writes. The wording is [I].
@MainActor
final class SpaceEmojiPrompt: NSObject, NSTextFieldDelegate {
  static let setTitle = "Set Icon"

  let sheet: DialogSheet
  let field: NSTextField
  private let undoReporter: FieldUndoReporter

  init(current: String?) {
    let sheet = DialogSheet(content: DialogContent(
      title: "Space Emoji", paragraphs: [.init("Type one emoji, or pick one in the Character Viewer.")],
      primaryTitle: Self.setTitle, cancelTitle: "Cancel", width: 340,
      input: .init(text: current ?? "", accessibilityLabel: "Emoji", placeholder: "Emoji")))
    guard let field = sheet.view.inputView?.field else { preconditionFailure("the content has a field") }
    self.sheet = sheet
    self.field = field
    undoReporter = FieldUndoReporter(field)
    super.init()
    field.delegate = self
    updateSetButton()
  }

  /// Set Icon can be pressed.
  var canSet: Bool { sheet.view.primaryButton.isEnabled }

  func controlTextDidChange(_ notification: Notification) { updateSetButton() }

  private func updateSetButton() {
    sheet.view.primaryButton.isEnabled = SpaceIconInfo.validatedEmoji(field.stringValue) != nil
  }

  /// Shows the sheet on `window` with the Character Viewer. `answer` gets the field's text after Set Icon, nil after
  /// Cancel. The prompt keeps itself alive until the sheet ends.
  func begin(on window: NSWindow, answer: @escaping @MainActor (String?) -> Void) {
    sheet.onAnswer = { [self] response in answer(response == .primary ? field.stringValue : nil) }
    sheet.begin(on: window)
    NSApp.orderFrontCharacterPalette(field)
  }
}
