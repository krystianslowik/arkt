/// Every text of the first page after setup (#1050, design/first-page/README.md).
enum FirstPageCopy {
  static let title = "Open a page, or finish setting up"
  static let sentence = "You can also do this later in Settings."
  static let finishedTitle = "Open a page"
  static let finishedSentence = "Setup is finished."
  static let asking = "macOS is asking you to confirm"
  static let done = "Done"

  static func doneAnnouncement(_ step: FirstPageState.Step) -> String { "\(step.title), done" }
}

extension FirstPageState.Step {
  var title: String {
    switch self {
    case .importData: "Import browser data"
    case .defaultBrowser: "Default browser"
    case .extensions: "Extensions"
    }
  }

  var detail: String {
    switch self {
    case .importData: "Spaces, pinned tabs and history"
    case .defaultBrowser: "Open links from other apps in Arkt"
    case .extensions: "From the Chrome Web Store"
    }
  }

  var buttonTitle: String {
    switch self {
    case .importData: "Import..."
    case .defaultBrowser: "Make Default"
    case .extensions: "Open Store"
    }
  }

  var symbol: String {
    switch self {
    case .importData: "square.and.arrow.down"
    case .defaultBrowser: "globe"
    case .extensions: "puzzlepiece.extension"
    }
  }

  var rowIdentifier: String {
    switch self {
    case .importData: AXID.FirstPage.importRow
    case .defaultBrowser: AXID.FirstPage.defaultRow
    case .extensions: AXID.FirstPage.extensionsRow
    }
  }

  var buttonIdentifier: String {
    switch self {
    case .importData: AXID.FirstPage.importButton
    case .defaultBrowser: AXID.FirstPage.defaultButton
    case .extensions: AXID.FirstPage.extensionsButton
    }
  }
}
