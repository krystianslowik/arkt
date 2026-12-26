import AppKit

/// Asks before a day's history is deleted (design/library-history, Delete), on the shared dialog sheet: Cancel has the
/// Return key, Delete Day is a quiet red button that never has it.
@MainActor
final class HistoryDeleteDaySheet {
  let sheet: DialogSheet
  /// Called once with the choice: true for Delete Day.
  var onFinish: (@MainActor (Bool) -> Void)?

  static let note = "Pages that the current search or filter hides stay."

  /// `count` nil: it could not be counted. `isFiltered`: only the pages of the day that the list shows go.
  static func content(day: String, date: String, count: Int?, isFiltered: Bool) -> DialogContent {
    let pages = switch count {
    case nil where isFiltered: "The pages visited on \(date) that match the search or filter are"
    case nil: "Every page visited on \(date) is"
    case 1?: "1 page visited on \(date) is"
    case let count?: "\(HistoryText.pages(count)) visited on \(date) are"
    }
    var paragraphs = [DialogContent.Paragraph(
      "\(pages) removed from History. Your Spaces, sidebar tabs and Archive stay as they are.")]
    if isFiltered { paragraphs.append(.init(note, secondary: true)) }
    return DialogContent(title: "Delete \(day)\u{2019}s history?", paragraphs: paragraphs, primaryTitle: "Delete Day",
                         cancelTitle: "Cancel", defaultButton: .cancel, isDestructive: true, width: 400)
  }

  init(content: DialogContent) {
    sheet = DialogSheet(content: content)
    sheet.view.primaryButton.setAccessibilityIdentifierWithCell(AXID.History.deleteDayConfirm)
    sheet.onAnswer = { [weak self] answer in
      let callback = self?.onFinish
      self?.onFinish = nil
      callback?(answer == .primary)
    }
  }

  func begin(on parent: NSWindow) { sheet.begin(on: parent) }
}
