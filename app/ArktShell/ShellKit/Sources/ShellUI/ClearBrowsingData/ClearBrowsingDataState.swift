import EngineAPI
import Foundation

/// The sheet's Time range pop-up.
enum ClearingRange: String, CaseIterable {
  case lastHour, today, sevenDays, fourWeeks, allTime

  var title: String {
    switch self {
    case .lastHour: "Last hour"
    case .today: "Today"
    case .sevenDays: "7 days"
    case .fourWeeks: "4 weeks"
    case .allTime: "All time"
    }
  }

  /// Where the range starts at `now`; nil: no start.
  func start(now: Date, calendar: Calendar) -> Date? {
    switch self {
    case .lastHour: now.addingTimeInterval(-3_600)
    case .today: calendar.startOfDay(for: now)
    case .sevenDays: calendar.date(byAdding: .day, value: -7, to: now)
    case .fourWeeks: calendar.date(byAdding: .day, value: -28, to: now)
    case .allTime: nil
    }
  }
}

extension ClearableData {
  var title: String {
    switch self {
    case .history: "History"
    case .cookies: "Cookies and site data"
    case .cache: "Cached images and files"
    case .downloads: "Downloads list"
    }
  }

  /// Inside a sentence, without a count.
  var phrase: String {
    switch self {
    case .history: "history"
    case .cookies: "cookies"
    case .cache: "cached files"
    case .downloads: "the downloads list"
    }
  }
}

/// What the Clear browsing data sheet shows (design/clear-browsing-data/README.md): the choices, what each removes in
/// plain words, and what the buttons do. Values only.
struct ClearBrowsingDataState: Equatable {
  enum Phase: Equatable {
    case choosing
    case clearing
    /// These could not be removed; `restRemoved`: this try removed the others.
    case failed(Set<ClearableData>, restRemoved: Bool)
    /// The sheet closes.
    case done
  }

  struct Cost: Equatable {
    var text: String
    var isWarning = false
  }

  static let title = "Clear browsing data"
  static let keepNote = "Your Spaces, sidebar tabs and Archive stay as they are."
  static let clearingText = "Clearing..."
  static let longWaitText = "Still clearing. You can close this, but keep Arkt open."
  static let clearHelp = "Removes the checked data. This cannot be undone."

  var phase = Phase.choosing
  /// The engine takes long: the sheet can close, and the clearing goes on.
  var isLongWait = false
  private(set) var range = ClearingRange.lastHour
  private(set) var selection: Set<ClearableData> = [.history, .cache]
  /// The engine's counts for `range`; nil while it counts.
  var estimate: ClearableDataEstimate?
  /// Something is gone already, so leaving is no longer a cancel.
  var hasCleared = false
  var locale = Locale.current
  private var choseCookies = false

  // MARK: Choices

  /// Cookies follow the range (on for All time, off below it) until the user sets them.
  mutating func choose(_ range: ClearingRange) {
    guard range != self.range else { return }
    self.range = range
    estimate = nil
    phase = .choosing
    guard !choseCookies else { return }
    if range == .allTime { selection.insert(.cookies) } else { selection.remove(.cookies) }
  }

  mutating func set(_ kind: ClearableData, isOn: Bool) {
    if kind == .cookies { choseCookies = true }
    if isOn { selection.insert(kind) } else { selection.remove(kind) }
    phase = .choosing
  }

  /// The engine answered: closes the sheet, or keeps what failed checked and counts again.
  mutating func finish(failed: Set<ClearableData>) {
    let failed = failed.intersection(selection)
    let restRemoved = failed != selection
    if restRemoved { hasCleared = true }
    isLongWait = false
    guard !failed.isEmpty else {
      phase = .done
      return
    }
    phase = .failed(failed, restRemoved: restRemoved)
    selection = failed
    estimate = nil
  }

  /// Shows a clearing that runs already, with its choices in place of the sheet's own.
  mutating func follow(_ running: BrowsingDataClearer.Request) {
    selection = running.kinds
    range = running.range
    estimate = nil
    phase = .clearing
    isLongWait = true
  }

  // MARK: Words

  static func failure(_ kinds: Set<ClearableData>) -> String {
    "Could not remove \(list(ClearableData.allCases.filter(kinds.contains).map(\.phrase)))."
  }

  /// Beside the spinner while it clears.
  var progress: String { isLongWait ? Self.longWaitText : Self.clearingText }

  func cost(_ kind: ClearableData) -> Cost {
    if kind == .cookies, range == .allTime, estimate?.isEmpty(.cookies) != true {
      return Cost(text: "Signs you out of most sites", isWarning: true)
    }
    if kind == .downloads {
      return Cost(text: estimate?.isEmpty(.downloads) == true ? "The list is empty" : "The files stay in your folder")
    }
    // Nothing counts while it clears.
    guard let estimate = estimate ?? (isClearing ? ClearableDataEstimate() : nil) else {
      return Cost(text: "Counting...")
    }
    switch kind {
    case .history:
      guard let pages = estimate.pages else { return Cost(text: "The pages you visited") }
      if pages == 0 { return Cost(text: "No pages") }
      return Cost(text: Self.count(pages, "page", locale)
        + (estimate.includesImportedPages ? ", including imported history" : ""))
    case .cookies:
      guard let sites = estimate.sites else { return Cost(text: "Keeps you signed in elsewhere") }
      if sites == 0 { return Cost(text: "No sites") }
      return Cost(text: "From \(Self.count(sites, "site", locale)). Keeps you signed in elsewhere")
    case .cache:
      guard let bytes = estimate.cacheBytes else { return Cost(text: "Pages load slower the first time") }
      return Cost(text: bytes == 0 ? "No files" : DownloadsFormat.size(bytes, locale: locale))
    case .downloads:
      return Cost(text: "")
    }
  }

  /// The line under the kinds: the total of what is checked, or what could not be removed.
  var summary: Cost {
    if case .failed(let kinds, let restRemoved) = phase {
      return Cost(text: Self.failure(kinds) + (restRemoved ? " The rest was removed." : ""), isWarning: true)
    }
    if selection.isEmpty { return Cost(text: "Nothing selected.") }
    let parts = ClearableData.allCases.filter(selection.contains).compactMap(part)
    if parts.isEmpty {
      return Cost(text: range == .allTime ? "Nothing to remove." : "Nothing to remove in this time range.")
    }
    return Cost(text: "Removes \(Self.list(parts)).")
  }

  /// `kind` in the summary; nil when there is none of it.
  private func part(_ kind: ClearableData) -> String? {
    guard let estimate else { return kind.phrase }
    if estimate.isEmpty(kind) { return nil }
    switch kind {
    case .history: return estimate.pages.map { Self.count($0, "page", locale) } ?? kind.phrase
    case .cookies: return estimate.sites.map { "cookies from " + Self.count($0, "site", locale) } ?? kind.phrase
    case .cache:
      return estimate.cacheBytes.map { DownloadsFormat.size($0, locale: locale) + " of cached files" } ?? kind.phrase
    case .downloads: return kind.phrase
    }
  }

  static func count(_ value: Int, _ noun: String, _ locale: Locale) -> String {
    "\(value.formatted(.number.locale(locale))) \(noun)\(value == 1 ? "" : "s")"
  }

  /// "a", "a and b", "a, b and c".
  static func list(_ parts: [String]) -> String {
    guard parts.count > 1, let last = parts.last else { return parts.first ?? "" }
    return parts.dropLast().joined(separator: ", ") + " and " + last
  }

  // MARK: Buttons

  var isClearing: Bool { phase == .clearing }
  /// Closing never stops a clearing, so it waits until the user has waited long.
  var canClose: Bool { !isClearing || isLongWait }

  /// Something is checked, and the engine did not say there is none of it. What failed can be tried again whatever
  /// the count says.
  var canClear: Bool {
    switch phase {
    case .choosing: selection.contains { estimate?.isEmpty($0) != true }
    case .failed: true
    case .clearing, .done: false
    }
  }

  var clearTitle: String { if case .failed = phase { "Try Again" } else { "Clear Data" } }
  var cancelTitle: String { hasCleared || isLongWait ? "Close" : "Cancel" }
}
