import Foundation

/// The ZIP that Safari writes with File > Export Browsing Data (#654), as Apple describes it in "Importing data
/// exported from Safari": one page of bookmarks, and one history file for each profile.
///
/// Only those are read, straight from the archive into memory. The passwords are never unpacked. Safari translates the
/// file names, so a JSON file with an unknown name is told by the kind it states in its first bytes; the payment cards
/// and extensions are known by their English names and by that kind.
public struct SafariExport: Sendable {
  private let archive: ZipFile
  private let bookmarksFile: ZipFile.Entry?
  private let historyFiles: [ZipFile.Entry]

  static let maxFileSize = 256 << 20
  /// How far into a JSON file its kind is looked for. In small steps, so that little of a file is read that turns out
  /// to hold something else, such as payment cards.
  private static let headSizes = [128, 256, 512, 1024, 4096]

  /// The names of the history files without `.json`, one per profile, in the archive's order.
  public var histories: [String] { historyFiles.map { ($0.fileName as NSString).deletingPathExtension } }

  /// Throws `BrowserReadProblem`: `unknownFormat` when the file is not a ZIP or holds neither bookmarks nor history.
  public init(file: URL) throws {
    var histories: [ZipFile.Entry] = []
    do {
      let archive = try ZipFile(url: file)
      func files(_ type: String) -> [ZipFile.Entry] {
        archive.entries.filter { ($0.fileName as NSString).pathExtension.lowercased() == type }
      }
      for entry in files("json") {
        let name = entry.fileName.lowercased()
        if name.hasPrefix("paymentcards") || name.hasPrefix("extensions") { continue }
        var kind = name.hasPrefix("history") ? "history" : nil
        for size in Self.headSizes where kind == nil {
          kind = Self.kind(in: try archive.beginning(of: entry, count: size))
        }
        if kind == "history" { histories.append(entry) }
      }
      self.archive = archive
      bookmarksFile = files("html").first
    } catch {
      throw BrowserReadProblem(error)
    }
    historyFiles = histories
    guard bookmarksFile != nil || !historyFiles.isEmpty else { throw BrowserReadProblem.unknownFormat }
  }

  /// The value of `data_type` in the first bytes of a JSON file.
  static func kind(in head: Data) -> String? {
    let text = String(decoding: head, as: UTF8.self)
    guard let key = text.range(of: "\"data_type\"") else { return nil }
    let parts = text[key.upperBound...].split(separator: "\"", maxSplits: 2, omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].trimmingCharacters(in: .whitespacesAndNewlines) == ":" else { return nil }
    return String(parts[1])
  }

  // MARK: Reading

  /// The bookmarks and the Reading List, which is a folder among them. All are under the root `other`: the file does
  /// not say which folder is the Favorites bar.
  public func bookmarks() throws -> BookmarksReader.Result {
    guard let bookmarksFile else { throw BrowserReadProblem.missing }
    do {
      return try BookmarksPage.read(archive.contents(of: bookmarksFile, limit: Self.maxFileSize)).cleaned()
    } catch { throw BrowserReadProblem(error) }
  }

  private struct Document: Decodable {
    struct Metadata: Decodable { let data_type: String? }
    struct Item: Decodable, Sendable {
      let url: String
      let title: String?
      let time_usec: Int64
      let visits_count: Int?
      let latest_visit_was_load_failure: Bool?
    }
    let metadata: Metadata?
    let history: [ArcLossy<Item>]
  }

  /// Hands over the addresses of `histories[index]` visited since `oldest`, newest first. Safari exports only the
  /// latest visit of an address and how many there were, so every entry has one visit. Throws `BrowserReadProblem`, or
  /// what `handle` throws.
  @discardableResult
  public func history(
    _ index: Int, since oldest: Date, limits: HistoryReader.Limits = .init(), handle: ([HistoryEntry]) throws -> Void
  ) throws -> RecentHistory.Summary {
    guard historyFiles.indices.contains(index) else { throw BrowserReadProblem.missing }
    let document: Document
    do {
      let data = try archive.contents(of: historyFiles[index], limit: Self.maxFileSize)
      document = try JSONDecoder().decode(Document.self, from: data)
    } catch { throw BrowserReadProblem(error) }
    guard document.metadata?.data_type ?? "history" == "history" else { throw BrowserReadProblem.unknownFormat }

    var summary = RecentHistory.Summary()
    var entries: [HistoryEntry] = []
    for item in document.history {
      guard let item = item.value, item.time_usec > 0, item.latest_visit_was_load_failure != true,
        let address = ImportedAddress.cleaned(item.url)
      else {
        summary.skipped += 1
        continue
      }
      let time = Date(timeIntervalSince1970: Double(item.time_usec) / 1_000_000)
      guard time >= oldest else {
        summary.tooOld += 1
        continue
      }
      entries.append(
        HistoryEntry(
          url: address, title: item.title ?? "", visitCount: max(1, item.visits_count ?? 1), typedCount: 0,
          lastVisit: time, visits: [HistoryVisit(time: time, transition: .link)]))
    }
    entries.sort { ($0.lastVisit ?? .distantPast) > ($1.lastVisit ?? .distantPast) }
    summary.addresses = entries.count
    summary.visits = entries.count
    let size = min(limits.batchSize, limits.maxVisitsPerBatch)
    for start in stride(from: 0, to: entries.count, by: size) {
      try handle(Array(entries[start..<min(start + size, entries.count)]))
    }
    return summary
  }
}
