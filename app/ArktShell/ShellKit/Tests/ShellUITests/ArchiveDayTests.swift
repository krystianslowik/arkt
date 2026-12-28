import Foundation
import Testing
@testable import ShellUI

/// The days of the Archive list (#1199): which items stand under which heading, and how it reads.
struct ArchiveDayTests {
  private static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)   // Monday 9 July 2029, 16:00 GMT

  private static func calendar(_ zone: String = "GMT", locale: String = "en_US") throws -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    calendar.locale = Locale(identifier: locale)
    return calendar
  }

  private static func row(_ date: Date, children: Int = 0) -> ArchiveRow {
    ArchiveRow(id: UUID(), title: "", origin: "", detail: "", reason: "", archivedAt: date,
               matchedChildren: (0..<children).map { ArchiveChildRow(id: UUID(), title: "\($0)", url: nil) })
  }

  private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 7, year: Int = 2029,
                         in calendar: Calendar) throws -> Date {
    try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
  }

  private static func days(_ lines: [ArchiveListEntry]) -> [ArchiveDay] {
    lines.compactMap { if case .day(let day) = $0 { day } else { nil } }
  }

  @Test(arguments: [
    (0.0, "Today", "July 9"), (57_599, "Today", "July 9"), (57_601, "Yesterday", "July 8"),
    (172_800, "Saturday", "July 7"), (864_000, "Friday", "June 29"), (34_560_000, "Sunday", "June 4, 2028"),
    (-86_400, "Tuesday", "July 10"),
  ])
  func aHeadingNamesTheDayThenTheDate(_ ago: TimeInterval, _ title: String, _ date: String) throws {
    let day = ArchiveDay(of: Self.now.addingTimeInterval(-ago), now: Self.now, calendar: try Self.calendar())
    #expect(day == ArchiveDay(title: title, date: date))
    #expect(day.label == "\(title), \(date)")
  }

  @Test(arguments: [(0.0, "today"), (57_601, "yesterday"), (172_800, "Saturday")])
  func inASentenceOnlyAWeekdayKeepsItsCapital(_ ago: TimeInterval, _ text: String) throws {
    let day = ArchiveDay(of: Self.now.addingTimeInterval(-ago), now: Self.now, calendar: try Self.calendar())
    #expect(day.inSentence == text)
  }

  @Test func theDateIsWrittenAsTheLocaleDoes() throws {
    let british = ArchiveDay(of: Self.now, now: Self.now, calendar: try Self.calendar(locale: "en_GB"))
    #expect(british.date == "9 July")
    let old = Self.now.addingTimeInterval(-34_560_000)
    #expect(ArchiveDay(of: old, now: Self.now, calendar: try Self.calendar(locale: "en_GB")).date == "4 June 2028")
  }

  @Test func everyDayGetsOneHeadingBeforeItsFirstItem() throws {
    let calendar = try Self.calendar()
    let rows = [try Self.at(9, 15, in: calendar), try Self.at(9, 0, in: calendar), try Self.at(8, 23, 59, in: calendar),
                try Self.at(5, 12, in: calendar)].map { Self.row($0) }
    let lines = ArchiveListEntry.lines(for: rows, now: Self.now, calendar: calendar)
    #expect(lines == [.day(ArchiveDay(title: "Today", date: "July 9")), .item(0), .item(1),
                      .day(ArchiveDay(title: "Yesterday", date: "July 8")), .item(2),
                      .day(ArchiveDay(title: "Thursday", date: "July 5")), .item(3)])
    #expect(ArchiveListEntry.lines(for: [], now: Self.now, calendar: calendar).isEmpty)
  }

  /// Midnight itself starts the new day, whichever side of it was seen first.
  @Test func midnightBelongsToTheDayItStarts() throws {
    let calendar = try Self.calendar()
    let midnight = try Self.at(9, 0, in: calendar)
    let rows = [Self.row(midnight), Self.row(midnight.addingTimeInterval(-1))]
    #expect(Self.days(ArchiveListEntry.lines(for: rows, now: Self.now, calendar: calendar)).map(\.title)
      == ["Today", "Yesterday"])
  }

  /// The same moments in another time zone fall on other days.
  @Test func theTimeZoneDecidesTheDay() throws {
    let gmt = try Self.calendar(), auckland = try Self.calendar("Pacific/Auckland")
    let rows = [Self.row(try Self.at(9, 13, in: gmt)), Self.row(try Self.at(9, 1, in: gmt))]
    #expect(Self.days(ArchiveListEntry.lines(for: rows, now: Self.now, calendar: gmt)).map(\.label)
      == ["Today, July 9"])
    #expect(Self.days(ArchiveListEntry.lines(for: rows, now: Self.now, calendar: auckland)).map(\.label)
      == ["Today, July 10", "Yesterday, July 9"])
  }

  /// A day of 25 hours is one day.
  @Test func theDayTheClocksGoBackHasOneHeading() throws {
    let warsaw = try Self.calendar("Europe/Warsaw")
    let start = try Self.at(28, 0, month: 10, in: warsaw)
    let rows = [24.5, 12, 0].map { Self.row(start.addingTimeInterval($0 * 3600)) }
    #expect(Self.days(ArchiveListEntry.lines(for: rows, now: start.addingTimeInterval(80_000), calendar: warsaw)).count
      == 1)
  }

  @Test func tabsUnderAFolderFollowIt() throws {
    let rows = [Self.row(Self.now, children: 2), Self.row(Self.now)]
    #expect(Array(ArchiveListEntry.lines(for: rows, now: Self.now, calendar: try Self.calendar()).dropFirst())
      == [.item(0), .child(item: 0, child: 0), .child(item: 0, child: 1), .item(1)])
  }
}
