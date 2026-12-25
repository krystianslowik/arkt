import AppKit

/// The Clear Archive confirmation (BH-087, design section 6), on the shared dialog sheet (alerts design 3.3): the count
/// in the question, a note when filters hide some of what is cleared, Cancel and a quiet red Clear Archive. Focus starts
/// on Cancel, neither button has the Return key, and Escape cancels.
///
/// With a kept copy from before an update (#1087) the sheet names it and has a checkbox, off, that deletes it too. With
/// an empty Archive it asks only about the copy.
@MainActor
final class ArchiveClearSheet {
  static let width: CGFloat = 400

  let sheet: DialogSheet
  /// False when the Archive is empty and the question is only about the kept copies.
  let clearsArchive: Bool
  /// The kept copies the sheet names.
  private let keptCopies: [ArchiveKeptCopy]
  /// Those that go: all it names, or none. Read it in `onFinish`.
  var copiesToDelete: [ArchiveKeptCopy] { !clearsArchive || sheet.isCheckboxOn ? keptCopies : [] }
  /// Called once with the choice: true for Clear Archive or Delete Copy.
  var onFinish: (@MainActor (Bool) -> Void)?

  /// The body for `count` archived items (nil when the count is unknown).
  static func body(count: Int?) -> String {
    switch count {
    case nil: "All archived items are removed from Arkt. \(warning(about: "them"))"
    case 1?: "The 1 archived item is removed from Arkt. \(warning(about: "it"))"
    case let count?: "All \(count) archived items are removed from Arkt. \(warning(about: "them"))"
    }
  }

  /// The clear takes the entries out of the backups too (#1084), but damaged ones and ones from a newer build keep
  /// them, and the sidebar in an older backup can still show the tab.
  private static func warning(about items: String) -> String {
    "This cannot be undone. Backups on this Mac may keep \(items) for a while."
  }

  static let note = "This includes items hidden by the current filters."

  /// What the kept copies are; the date is only given for one, in English like the text, in the region's order.
  static func keptNote(_ copies: [ArchiveKeptCopy], also: Bool, locale: Locale = .current) -> String {
    let kept = also ? "Arkt also kept" : "Arkt kept"
    guard copies.count == 1, let date = copies.first?.date else {
      return "\(kept) \(copies.count) copies of your data from before updates. They may hold archived items and stay "
        + "on this Mac until you delete them."
    }
    // Not the region's English itself: Germany's writes "15. January".
    let region = Locale(languageCode: .english, languageRegion: locale.region)
    let dayFirst = DateFormatter.dateFormat(fromTemplate: "dMMMM", options: 0, locale: region)?.hasPrefix("d") == true
    let english = Locale(identifier: dayFirst ? "en_GB" : "en_US")
    let style = Date.FormatStyle(locale: english, calendar: Calendar(identifier: .gregorian))   // the Mac's can differ
    let day = date.formatted(style.day().month(.wide).year())
    return "\(kept) a copy of your data from before an update, made on \(day). It may hold archived items and stays on "
      + "this Mac until you delete it."
  }

  static let unlistedNote = "Arkt could not check whether it kept a copy of your data from before an update."

  /// The toast after the choice, and whether it reports a failure. nil: that was not asked for, or not tried.
  static func result(cleared: Bool?, deleted: Bool?, copies: Int) -> (text: String, isError: Bool) {
    let one = copies == 1
    switch (cleared, deleted) {
    case (false?, _): return ("The Archive could not be cleared.", true)
    case (_, nil): return ("The Archive has been cleared.", false)
    case (nil, true?): return (one ? "The copy has been deleted." : "The copies have been deleted.", false)
    case (nil, false?): return (one ? "The copy could not be deleted." : "Not all copies could be deleted.", true)
    case (true?, true?):
      return ("The Archive has been cleared and the \(one ? "copy" : "copies") deleted.", false)
    case (true?, false?):
      let left = one ? "the copy could not" : "not all copies could"
      return ("The Archive has been cleared, but \(left) be deleted.", true)
    }
  }

  /// `keptCopies`: nil when they could not be listed; the sheet says so and deletes none.
  static func content(count: Int?, hiddenByFilters: Bool, keptCopies copies: [ArchiveKeptCopy]? = []) -> DialogContent {
    let keptCopies = copies ?? []
    let one = keptCopies.count == 1
    let lost = one ? "Tabs that are only in it are lost." : "Tabs that are only in them are lost."
    if count == 0, !keptCopies.isEmpty {
      return DialogContent(title: one ? "Delete the Kept Copy?" : "Delete the \(keptCopies.count) Kept Copies?",
                           paragraphs: [.init("\(keptNote(keptCopies, also: false)) \(lost)")],
                           primaryTitle: one ? "Delete Copy" : "Delete Copies", cancelTitle: "Cancel",
                           defaultButton: .none, isDestructive: true, width: width)
    }
    var paragraphs = [DialogContent.Paragraph(body(count: count))]
    if hiddenByFilters { paragraphs.append(.init(note, secondary: true)) }
    if !keptCopies.isEmpty { paragraphs.append(.init(keptNote(keptCopies, also: true))) }
    if copies == nil { paragraphs.append(.init(unlistedNote)) }
    let checkbox = keptCopies.isEmpty ? nil
      : DialogContent.Checkbox("Also delete \(one ? "this copy" : "them"). \(lost)")
    return DialogContent(title: "Clear the Archive?", paragraphs: paragraphs, primaryTitle: "Clear Archive",
                         cancelTitle: "Cancel", defaultButton: .none, isDestructive: true, width: width,
                         checkbox: checkbox)
  }

  init(count: Int?, hiddenByFilters: Bool, keptCopies: [ArchiveKeptCopy]? = []) {
    self.keptCopies = keptCopies ?? []
    clearsArchive = count != 0 || self.keptCopies.isEmpty
    sheet = DialogSheet(content: Self.content(count: count, hiddenByFilters: hiddenByFilters, keptCopies: keptCopies))
    sheet.view.primaryButton.setAccessibilityIdentifierWithCell(AXID.Archive.clearConfirm)
    sheet.onAnswer = { [weak self] answer in
      let callback = self?.onFinish
      self?.onFinish = nil
      callback?(answer == .primary)
    }
  }

  var window: NSWindow? { sheet.window }
  var titleField: NSTextField { sheet.view.titleField }
  var bodyField: NSTextField { sheet.view.paragraphFields[0] }
  /// The filters note; nil when no filter hides anything.
  var noteField: NSTextField? { sheet.view.paragraphFields.first { $0.stringValue == Self.note } }
  var clearButton: ArchivePillButton { sheet.view.primaryButton }
  var cancelButton: ArchivePillButton? { sheet.view.cancelButton }

  /// Shows the sheet on `parent`; `onFinish` reports the choice.
  func begin(on parent: NSWindow) { sheet.begin(on: parent) }
}
