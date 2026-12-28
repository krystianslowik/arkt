import Foundation

/// The heading of one day in the Archive list (#1199): "Today", "Yesterday" or the weekday, then the date, with its
/// year when that is another one.
struct ArchiveDay: Equatable, Sendable {
  var title: String
  var date: String

  /// What VoiceOver reads.
  var label: String { "\(title), \(date)" }

  /// The day in the middle of a sentence: "today", "yesterday" or the weekday, which keeps its capital.
  var inSentence: String { ["Today", "Yesterday"].contains(title) ? title.lowercased() : title }

  init(title: String, date: String) {
    self.title = title
    self.date = date
  }

  init(of moment: Date, now: Date, calendar: Calendar) {
    let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
    if calendar.isDate(moment, inSameDayAs: now) {
      title = "Today"
    } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
              calendar.isDate(moment, inSameDayAs: yesterday) {
      title = "Yesterday"
    } else {
      title = moment.formatted(style.weekday(.wide))
    }
    let isThisYear = calendar.isDate(moment, equalTo: now, toGranularity: .year)
    date = moment.formatted(isThisYear ? style.day().month(.wide) : style.day().month(.wide).year())
  }
}

extension ArchiveListEntry {
  /// The table's lines for `rows`, newest first: a heading before the first item of each day, then its items, each with
  /// the tabs that matched inside it.
  static func lines(for rows: [ArchiveRow], now: Date, calendar: Calendar) -> [ArchiveListEntry] {
    var lines: [ArchiveListEntry] = []
    lines.reserveCapacity(rows.count + 16)
    var day: DateInterval?
    for (index, row) in rows.enumerated() {
      // Half open: `DateInterval.contains` takes the next midnight in.
      if day.map({ row.archivedAt < $0.start || row.archivedAt >= $0.end }) ?? true {
        day = calendar.dateInterval(of: .day, for: row.archivedAt)
        lines.append(.day(ArchiveDay(of: row.archivedAt, now: now, calendar: calendar)))
      }
      lines.append(.item(index))
      for child in row.matchedChildren.indices { lines.append(.child(item: index, child: child)) }
    }
    return lines
  }
}
