import Foundation

/// The second row of Settings > General > Updates: what the updater does, in words, and the one thing to do about it.
public struct UpdateRow: Equatable, Sendable {
  public enum Action: Equatable, Sendable {
    case check
    case restart
    case openDownloadPage

    var title: String {
      switch self {
      case .check: "Check for Updates"
      case .restart: "Restart"
      case .openDownloadPage: "Open Download Page"
      }
    }
  }

  public var label: String
  public var caption: String
  public var action: Action?
  public var isEnabled = true

  /// `version`: this copy's. `lastChecked`: when a check last had an answer. `isCurrent`: it was that there is nothing
  /// newer, and it is recent.
  init(_ status: UpdateStatus, version: String, lastChecked: Date?, isCurrent: Bool, dates: UpdateDates) {
    let checked = lastChecked.map(dates.lastChecked) ?? "Not checked yet."
    action = .check
    switch status {
    case .idle:
      label = isCurrent ? "Arkt is up to date." : "Arkt \(version)"
      caption = isCurrent ? "Version \(version). \(checked)" : checked
    case .checking:
      label = "Checking for updates..."
      caption = "Version \(version)"
      isEnabled = false
    case .downloading(let new):
      label = "Downloading Arkt \(new)..."
      caption = "You can keep browsing."
      isEnabled = false
    case .ready(let new, isCritical: false):
      label = "Arkt \(new) is ready."
      caption = "It installs when you restart or quit Arkt."
      action = .restart
    case .ready(let new, isCritical: true):
      label = "Security update \(new) is ready."
      caption = "It fixes a serious security problem. Restart Arkt soon."
      action = .restart
    case .readyBeforeSecurityUpdate(let new):
      label = "A security update is available."
      caption = "Restart Arkt to get it. Arkt \(new) installs first."
      action = .restart
    case .readyAtQuit(let new, let isCritical):
      label = "\(isCritical ? "Security update" : "Arkt") \(new) is ready."
      caption = "It installs when you quit Arkt."
      action = nil
    case .needsNewerMacOS(let new):
      label = "\(new.map { "Arkt \($0)" } ?? "A newer Arkt") needs a newer macOS."
      caption = "Update macOS to get it."
    case .failed(.offline):
      label = "Can\u{2019}t check for updates."
      caption = "Check your internet connection."
    case .failed(.checkFailed):
      label = "Can\u{2019}t check for updates."
      caption = "Try again later."
    case .failed(.unverified):
      label = "The update wasn\u{2019}t installed."
      caption = "Arkt couldn\u{2019}t verify where it came from."
    case .failed(.installFailed), .failed(.needsAdministrator):
      label = "The update wasn\u{2019}t installed."
      caption = "Try again later."
    case .needsSpace(let new, let missing):
      label = "Not enough space for Arkt \(new)."
      caption = "Free up \(dates.gigabytes(missing)) on this disk."
    case .byHand(let new, let isLocked):
      label = "Arkt \(new) is available."
      caption = (isLocked ? "This account can\u{2019}t replace Arkt. " : "") + "Install it from the download page."
      action = .openDownloadPage
    case .misplaced:
      label = "Move Arkt to Applications to get updates."
      caption = "Arkt can\u{2019}t update itself where it is now."
      action = nil
    }
  }

  /// What VoiceOver says when a check the user asked for has its answer.
  var spokenText: String { "\(label) \(caption)" }
}

/// Dates and sizes in English like the text around them, in the region's order and the user's clock.
struct UpdateDates {
  var now: Date = .now
  var locale: Locale = .autoupdatingCurrent
  var timeZone: TimeZone = .autoupdatingCurrent

  private var english: Locale {
    var parts = Locale.Components(locale: locale)             // keeps a 12 or 24 hour clock the user chose
    parts.languageComponents = .init(languageCode: .english, script: nil, region: locale.region)
    return Locale(components: parts)
  }

  /// "Last checked today at 09:41.", "Last checked on 12 December."
  func lastChecked(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)            // the Mac's can differ
    calendar.timeZone = timeZone
    let time = date.formatted(Date.FormatStyle(locale: english, calendar: calendar, timeZone: timeZone).hour().minute())
    if calendar.isDate(date, inSameDayAs: now) { return "Last checked today at \(time)." }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
      return "Last checked yesterday at \(time)."
    }
    // Not the region's English itself: Germany's writes "15. January".
    let dayFirst = DateFormatter.dateFormat(fromTemplate: "dMMMM", options: 0, locale: english)?.hasPrefix("d") == true
    let style = Date.FormatStyle(locale: Locale(identifier: dayFirst ? "en_GB" : "en_US"), calendar: calendar,
                                 timeZone: timeZone).day().month(.wide)
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    return "Last checked on \(date.formatted(sameYear ? style : style.year()))."
  }

  /// Rounded up: freeing what it says is enough.
  func gigabytes(_ bytes: Int64) -> String {
    let tenths = max(1, (Double(bytes) / 100_000_000).rounded(.up))
    return (tenths / 10).formatted(.number.precision(.fractionLength(1)).locale(english)) + " GB"
  }
}
