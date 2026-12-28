import Foundation

/// Reads the recent visits of a browser's history database (#654), the most recently visited address first.
///
/// Chromium and Firefox both keep one table of addresses and one of visits. Columns are looked up by name, so a newer
/// version with more columns still reads, and one without a needed column is `unknownFormat`.
public enum RecentHistory {
  public struct Summary: Sendable, Equatable {
    public var addresses = 0
    public var visits = 0
    /// Visits before the window.
    public var tooOld = 0
    /// Visits without a usable time (none, or in the future) or address, and those that are not pages, such as
    /// downloads and parts of a page.
    public var skipped = 0

    public init(addresses: Int = 0, visits: Int = 0, tooOld: Int = 0, skipped: Int = 0) {
      self.addresses = addresses; self.visits = visits; self.tooOld = tooOld; self.skipped = skipped
    }
  }

  struct Schema: Sendable {
    let addresses: String
    let visits: String
    /// The column of `visits` that names the address, and those with the time and the kind.
    let address: String
    let time: String
    let kind: String
    /// The columns of `addresses` that say how often the user typed it and, if it matters, that it is hidden.
    let typed: String
    let hidden: String?
    /// Microseconds from the start of the time scale to 1970.
    let epoch: Int64
    /// Nil for a visit that is not a page.
    let transition: @Sendable (Int64) -> HistoryTransition?

    static let chromium = Schema(
      addresses: "urls", visits: "visits", address: "url", time: "visit_time", kind: "transition",
      typed: "typed_count", hidden: nil, epoch: WebKitTime.unixEpochOffsetSeconds * 1_000_000,
      transition: { HistoryTransition(webKitValue: Int32(truncatingIfNeeded: $0)) })

    /// Hidden addresses are the start of a redirect or a part of a page; Firefox does not show them either.
    static let firefox = Schema(
      addresses: "moz_places", visits: "moz_historyvisits", address: "place_id", time: "visit_date", kind: "visit_type",
      typed: "typed", hidden: "hidden", epoch: 0,
      transition: { kind in
        switch kind {
        case 2: .typed
        case 3: .autoBookmark
        case 4, 7, 8: nil                                   // embedded, a download, in a frame
        case 9: .reload
        default: .link
        }
      })
  }

  static func read(
    from url: URL, schema: Schema, since oldest: Date, limits: HistoryReader.Limits,
    handle: ([HistoryEntry]) throws -> Void
  ) throws -> Summary {
    var summary = Summary()
    var rows: Rows
    do { rows = try open(url, schema: schema, since: oldest, summary: &summary) } catch {
      throw BrowserReadProblem(error)
    }

    var batch: [HistoryEntry] = []
    var batchVisits = 0
    while true {
      let entry: HistoryEntry?
      do { entry = try rows.nextEntry() } catch { throw BrowserReadProblem(error) }
      if let entry {
        batch.append(entry)
        batchVisits += entry.visits.count
        summary.addresses += 1
        summary.visits += entry.visits.count
      }
      if !batch.isEmpty, entry == nil || batch.count >= limits.batchSize || batchVisits >= limits.maxVisitsPerBatch {
        try handle(batch)
        batch.removeAll(keepingCapacity: true)
        batchVisits = 0
      }
      if entry == nil { break }
    }
    summary.skipped -= summary.visits
    return summary
  }

  /// The rows of the window. Sets `tooOld`, and puts every other visit into `skipped`.
  private static func open(
    _ url: URL, schema: Schema, since oldest: Date, summary: inout Summary
  ) throws -> Rows {
    let database = try ChromiumDatabase(url: url)
    let addressColumns = try database.columns(of: schema.addresses)
    let visitColumns = try database.columns(of: schema.visits)
    for (table, needed, present) in [
      (schema.addresses, ["id", "url"], addressColumns), (schema.visits, [schema.address, schema.time], visitColumns),
    ] where !present.isSuperset(of: needed) {
      throw ChromiumReadError.missingColumns(table: table, columns: needed.filter { !present.contains($0) })
    }
    let start = Int64((oldest.timeIntervalSince1970 * 1_000_000).rounded(.up)) + schema.epoch
    let end = Int64(ImportedDate.latest.timeIntervalSince1970 * 1_000_000) + schema.epoch

    var counts = try database.query(
      "SELECT COUNT(*), COALESCE(SUM(\(schema.time) > 0 AND \(schema.time) < ?1), 0) FROM \(schema.visits)",
      columns: ["all", "old"], values: [start])
    _ = try counts.next()
    summary.tooOld = Int(clamping: counts.int("old") ?? 0)
    summary.skipped = Int(clamping: counts.int("all") ?? 0) - summary.tooOld

    func column(_ name: String?, _ table: String, _ present: Set<String>) -> String {
      name.map { present.contains($0) ? "\(table).\($0)" : "NULL" } ?? "NULL"
    }
    let cursor = try database.query(
      """
      WITH recent AS (
        SELECT \(schema.address) AS id, MAX(\(schema.time)) AS newest FROM \(schema.visits)
        WHERE \(schema.time) BETWEEN ?1 AND ?2 GROUP BY \(schema.address))
      SELECT recent.id, a.url, \(column("title", "a", addressColumns)), \(column("visit_count", "a", addressColumns)),
        \(column(schema.typed, "a", addressColumns)), \(column(schema.hidden, "a", addressColumns)),
        v.\(schema.time), \(column(schema.kind, "v", visitColumns))
      FROM recent JOIN \(schema.addresses) a ON a.id = recent.id
      JOIN \(schema.visits) v ON v.\(schema.address) = recent.id AND v.\(schema.time) BETWEEN ?1 AND ?2
      ORDER BY recent.newest DESC, recent.id, v.\(schema.time)
      """,
      columns: ["id", "url", "title", "count", "typed", "hidden", "time", "kind"], values: [start, end])
    return Rows(cursor: cursor, schema: schema)
  }

  /// Groups the rows, one per visit, into entries.
  private struct Rows: ~Copyable {
    private var cursor: ChromiumCursor
    private let schema: Schema
    private var hasRow = false
    private var started = false

    init(cursor: consuming ChromiumCursor, schema: Schema) {
      self.cursor = cursor
      self.schema = schema
    }

    /// The next address with at least one usable visit; nil at the end.
    mutating func nextEntry() throws -> HistoryEntry? {
      if !started {
        started = true
        hasRow = try cursor.next()
      }
      while hasRow {
        let id = cursor.int("id")
        let address = (cursor.int("hidden") ?? 0) == 0 ? cursor.text("url").flatMap(ImportedAddress.cleaned) : nil
        let title = cursor.text("title") ?? ""
        let count = cursor.int("count"), typed = cursor.int("typed")
        var visits: [HistoryVisit] = []
        repeat {
          if address != nil, let time = cursor.int("time"),
            let transition = schema.transition(cursor.int("kind") ?? 0)
          {
            let date = Date(timeIntervalSince1970: Double(time - schema.epoch) / 1_000_000)
            visits.append(HistoryVisit(time: date, transition: transition))
          }
          hasRow = try cursor.next()
        } while hasRow && cursor.int("id") == id
        if let address, !visits.isEmpty {
          return HistoryEntry(
            url: address, title: title, visitCount: count.map { Int(clamping: $0) } ?? visits.count,
            typedCount: typed.map { Int(clamping: $0) } ?? 0, lastVisit: visits.last?.time, visits: visits)
        }
      }
      return nil
    }
  }
}

/// Which dates of another browser are believed.
enum ImportedDate {
  /// A day from now, for a clock or a time zone that is a little off. What lies later is a mistake, and as a visit it
  /// would outlive every cleanup by age.
  static var latest: Date { Date(timeIntervalSinceNow: 86_400) }

  /// Nil for a date in the future or none at all.
  static func checked(_ date: Date?) -> Date? {
    guard let date, date.timeIntervalSince1970.isFinite, date <= latest else { return nil }
    return date
  }
}
