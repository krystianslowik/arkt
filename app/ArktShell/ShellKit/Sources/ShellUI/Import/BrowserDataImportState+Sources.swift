import Foundation

// Where an import comes from (#654): the From list, the step that asks for a file, and what a row says about data that
// could not be read. design/browser-data-import/README.md, "Other browsers".

/// One entry of the From list. The browsers' own names stand only here.
public struct BrowserDataSource: Equatable, Sendable, Identifiable {
  public enum Kind: Sendable { case browser, safari, bookmarksFile }

  public var id: String
  /// "Google Chrome", or "Google Chrome, Work" when it has several profiles.
  public var title: String
  public var kind: Kind
  /// Finds the browser's icon; nil: a plain symbol.
  public var bundleIdentifier: String?

  public init(id: String, title: String, kind: Kind = .browser, bundleIdentifier: String? = nil) {
    self.id = id; self.title = title; self.kind = kind; self.bundleIdentifier = bundleIdentifier
  }

  /// Safari and a bookmarks page come in a file the user chooses.
  var asksForFile: Bool { kind != .browser }
  /// In the menu, an entry that asks for a file ends in dots.
  public var menuTitle: String { asksForFile ? title + "..." : title }
}

/// What the row of one kind says about the reading.
public enum BrowserDataRowNote: Equatable, Sendable {
  /// The browser is writing the file; quitting it helps.
  case quitBrowser(String)
  /// macOS does not let Arkt read the file.
  case refused
  case unreadable
  /// The browser keeps it encrypted; its own export is the way out.
  case encrypted
  /// Something was read, not all.
  case partly
  /// The history of so many profiles, more than one.
  case profiles(Int)

  public var text: String {
    switch self {
    case .quitBrowser(let name): "Couldn't be read. Quit \(name) and try again."
    case .refused: "macOS didn't let Arkt read this."
    case .unreadable: "Couldn't be read."
    case .encrypted: "Encrypted by the browser. Export them there, then pick Bookmarks file in the list."
    case .partly: "Some couldn't be read."
    case .profiles(let count): "From \(count) profiles"
    }
  }

  /// Reading once more can help.
  var offersTryAgain: Bool {
    switch self {
    case .quitBrowser, .unreadable: true
    default: false
    }
  }

  /// Nothing was read.
  public var isFailure: Bool {
    switch self {
    case .partly, .profiles: false
    default: true
    }
  }
}

/// The step that asks for a file: Safari's export, or a page of bookmarks.
public struct BrowserDataFileStep: Equatable, Sendable {
  public enum Problem: Equatable, Sendable { case wrongFile, damaged, tooLarge, refused, couldNotOpen, couldNotRead }

  public var kind: BrowserDataSource.Kind
  /// Safari's step names bookmarks only when they come over.
  public var offersBookmarks: Bool
  public var problem: Problem?

  public init(kind: BrowserDataSource.Kind, offersBookmarks: Bool = true, problem: Problem? = nil) {
    self.kind = kind; self.offersBookmarks = offersBookmarks; self.problem = problem
  }

  public var title: String { kind == .safari ? "Import from Safari" : "Import a bookmarks file" }
  public var subtitle: String {
    kind == .safari ? "macOS keeps other apps out of Safari's files. Safari can save them for you."
      : "Any browser can export its bookmarks to a file."
  }
  public var steps: [String] {
    kind == .safari
      ? ["1. In Safari, choose File > Export Browsing Data to File.",
         "2. Choose \(offersBookmarks ? "Bookmarks and History" : "History"), and save the file.",
         "3. Drop the file here, or choose it."]
      : ["1. In the other browser, export the bookmarks to an HTML file.", "2. Drop the file here, or choose it."]
  }
  public var dropTitle: String { kind == .safari ? "Drop the file from Safari here" : "Drop the bookmarks file here" }
  public var problemText: String? {
    switch problem {
    case nil: nil
    case .wrongFile:
      if kind != .safari { "This isn't a bookmarks file." } else {
        "This isn't a file from Safari's export, "
          + "or it has no \(offersBookmarks ? "bookmarks and no history" : "history")."
      }
    case .damaged: "The file is damaged."
    case .tooLarge: "The file is too large."
    case .refused: "macOS didn't let Arkt read the file."
    case .couldNotOpen: "The file couldn't be opened."
    case .couldNotRead: "The file couldn't be read."
    }
  }
  /// What stays true of the file after the import.
  public var warning: String? {
    kind == .safari ? "The file is not encrypted. Delete it when the import is done." : nil
  }
  /// The file types the panel offers and a drop takes.
  public var fileExtensions: [String] { kind == .safari ? ["zip"] : ["html", "htm"] }
}

extension BrowserDataImportState {
  public var source: BrowserDataSource? { sources.first { $0.id == sourceID } }

  /// The From list shows while nothing has started, and only when there is a choice.
  public var showsSources: Bool {
    switch phase {
    case .counting, .consent, .file: sources.count > 1 && sourceID != nil
    case .progress, .result, .dismissed: false
    }
  }

  func rowTitle(_ kind: BrowserDataKind) -> String {
    kinds != nil && kind == .history ? "History, last 90 days" : kind.title
  }
}
