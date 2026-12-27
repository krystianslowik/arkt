import Foundation

/// The browsers whose bookmarks and history Arkt can read from their own folders (#654). Safari is not one of them: it
/// hands its data over in a file (`SafariExport`).
public enum OtherBrowser: String, CaseIterable, Sendable {
  case chrome, chromeCanary, chromium, edge, edgeBeta, brave, vivaldi, opera, operaGX, firefox

  public var name: String {
    switch self {
    case .chrome: "Google Chrome"
    case .chromeCanary: "Google Chrome Canary"
    case .chromium: "Chromium"
    case .edge: "Microsoft Edge"
    case .edgeBeta: "Microsoft Edge Beta"
    case .brave: "Brave"
    case .vivaldi: "Vivaldi"
    case .opera: "Opera"
    case .operaGX: "Opera GX"
    case .firefox: "Firefox"
    }
  }

  /// The browser's folder in `~/Library/Application Support`.
  var folder: String {
    switch self {
    case .chrome: "Google/Chrome"
    case .chromeCanary: "Google/Chrome Canary"
    case .chromium: "Chromium"
    case .edge: "Microsoft Edge"
    case .edgeBeta: "Microsoft Edge Beta"
    case .brave: "BraveSoftware/Brave-Browser"
    case .vivaldi: "Vivaldi"
    case .opera: "com.operasoftware.Opera"
    case .operaGX: "com.operasoftware.OperaGX"
    case .firefox: "Firefox"
    }
  }
}

/// One profile of an installed browser.
public struct BrowserProfile: Sendable, Equatable {
  public let browser: OtherBrowser
  /// The name the user gave it, else its folder's name.
  public let name: String
  /// The browser's own folder. Only `BrowserProfileCopy` reads it, and only to copy.
  public let directory: URL

  public init(browser: OtherBrowser, name: String, directory: URL) {
    self.browser = browser
    self.name = name
    self.directory = directory
  }
}

/// Why bookmarks or history could not be read. Single bad items are never this: they are counted.
public enum BrowserReadProblem: Error, Sendable, Equatable {
  /// The browser never saved any.
  case missing
  /// The file kept changing while it was copied: the browser is writing it. Quitting the browser helps.
  case keptChanging
  /// The file's own permissions or macOS do not let Arkt read it. Quitting the browser does not help.
  case noPermission
  /// The file could not be copied or opened for another reason, such as a full disk.
  case couldNotCopy
  /// The file was opened, and reading it failed, such as on a disk that went away.
  case couldNotRead
  /// The file is not what its name says, or part of it is broken.
  case damaged
  /// The browser keeps it encrypted.
  case encrypted
  /// A version this reader does not know, usually from a newer browser.
  case unknownFormat
  /// Bigger than any real file of its kind.
  case tooLarge

  init(_ error: any Error) {
    self =
      switch error {
      case let problem as BrowserReadProblem: problem
      case ChromiumReadError.tableMissing, ChromiumReadError.missingColumns: .unknownFormat
      default: .damaged
      }
  }

  /// Why a file could not be opened.
  init(opening error: any Error) { self = ArcProfileSnapshot.isRefusal(error) ? .noPermission : .couldNotCopy }
}

/// Finds the installed browsers' profiles. Reads names only; it opens no history and no bookmarks.
public enum BrowserFinder {
  /// `~/Library/Application Support`.
  public static func defaultRoot() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support", isDirectory: true)
  }

  /// Whether one of the browsers keeps a folder under `root`. It opens nothing.
  public static func hasBrowser(in root: URL) -> Bool {
    OtherBrowser.allCases.contains {
      var isFolder: ObjCBool = false
      return FileManager.default.fileExists(atPath: root.appendingPathComponent($0.folder).path, isDirectory: &isFolder)
        && isFolder.boolValue
    }
  }

  /// Every profile under `root`, by browser in the order of `OtherBrowser`, then by folder name (Firefox: in the order
  /// of its list). `scratchParent` takes the short-lived copies of the databases that hold Firefox's profile names.
  public static func profiles(
    in root: URL, scratchParent: URL = FileManager.default.temporaryDirectory
  ) -> [BrowserProfile] {
    OtherBrowser.allCases.flatMap { browser in
      let folder = root.appendingPathComponent(browser.folder, isDirectory: true)
      return browser == .firefox
        ? FirefoxProfiles.find(in: folder, scratchParent: scratchParent) : chromiumProfiles(of: browser, in: folder)
    }
  }

  /// Chromium's own helper profiles, which nobody browses in.
  private static let helpers: Set = ["Guest Profile", "System Profile"]
  static let maxNamesFileSize = 64 << 20

  private static func chromiumProfiles(of browser: OtherBrowser, in folder: URL) -> [BrowserProfile] {
    let state = try? JSONSerialization.jsonObject(
      with: LimitedFile.read(folder.appendingPathComponent("Local State"), limit: maxNamesFileSize))
    let names = ((state as? [String: Any])?["profile"] as? [String: Any])?["info_cache"] as? [String: Any] ?? [:]
    var profiles = ArcProfileSnapshot.profileDirectories(in: folder)
      .filter { !helpers.contains($0.lastPathComponent) }
      .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
      .map { directory in
        let id = directory.lastPathComponent
        return BrowserProfile(
          browser: browser, name: filled((names[id] as? [String: Any])?["name"] as? String) ?? id, directory: directory)
      }
    // Older versions of Opera have one profile, right in the browser's folder.
    if browser == .opera || browser == .operaGX,
      ["Preferences", "History"].contains(where: {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
      })
    {
      profiles.insert(BrowserProfile(browser: browser, name: browser.name, directory: folder), at: 0)
    }
    return profiles
  }

  static func filled(_ name: String?) -> String? {
    let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
    return name?.isEmpty == false ? name : nil
  }
}

/// Opens a file; tests replace it.
typealias FileOpening = @Sendable (URL) throws -> FileHandle

/// Reads whole files that must fit in memory.
enum LimitedFile {
  static func read(_ url: URL, limit: Int, open: FileOpening = FileHandle.init(forReadingFrom:)) throws -> Data {
    let handle: FileHandle
    do { handle = try open(url) } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      throw BrowserReadProblem.missing
    } catch { throw BrowserReadProblem(opening: error) }
    defer { try? handle.close() }
    let data: Data
    do { data = try handle.read(upToCount: limit + 1) ?? Data() } catch { throw BrowserReadProblem.couldNotRead }
    guard data.count <= limit else { throw BrowserReadProblem.tooLarge }
    return data
  }
}

/// What of an address may come over.
enum ImportedAddress {
  /// `address` without a user name and password in it, by the rule of the saved tab histories (#612). Nil for one that
  /// is not a page Arkt can open: the browsers' own pages, extensions, scripts, or no address at all.
  static func cleaned(_ address: String) -> String? {
    guard let url = URL(string: address), let scheme = url.scheme?.lowercased() else { return nil }
    switch scheme {
    case "http", "https": guard url.host?.isEmpty == false else { return nil }
    case "file": break
    default: return nil
    }
    guard url.user != nil || url.password != nil else { return address }
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
    parts.user = nil
    parts.password = nil
    return parts.string
  }
}
