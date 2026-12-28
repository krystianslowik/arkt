import ArcImport
import EngineAPI
import Foundation
import ShellUI

/// The import with a From list (#654): one flow of the chosen source at a time, and the list around it. The browser
/// with Spaces keeps its own model, unchanged.
@MainActor
public final class BrowserDataImportPicker: BrowserDataImportSource {
  /// One entry and the flow behind it.
  public struct Choice {
    public var source: BrowserDataSource
    /// A new flow; called each time the entry is chosen.
    public var make: @MainActor () -> any BrowserDataImportSource

    public init(_ source: BrowserDataSource, make: @escaping @MainActor () -> any BrowserDataImportSource) {
      self.source = source
      self.make = make
    }
  }

  public struct Choices {
    public var all: [Choice]
    /// The entry chosen at first; nil: the first one.
    public var preferred: BrowserDataSource.ID?

    public init(_ all: [Choice], preferred: BrowserDataSource.ID? = nil) {
      self.all = all
      self.preferred = preferred
    }
  }

  public private(set) var state: BrowserDataImportState {
    didSet { if state != oldValue { onChange?() } }
  }
  public var onChange: (@MainActor () -> Void)?
  public var onFinish: (@MainActor (BrowserDataImportOutcome) -> Void)?

  private let find: @MainActor () async -> Choices
  private let locale: Locale
  private var choices: [Choice] = []
  private var flow: (any BrowserDataImportSource)?
  /// A flow that was left and still winds down. The next one of that kind waits for it.
  private var leaving: Task<Void, Never>?
  private var finding: Task<Void, Never>?

  /// `find` looks for the browsers on this Mac; the sheet is open while it runs.
  public init(locale: Locale = .current, find: @escaping @MainActor () async -> Choices) {
    self.find = find
    self.locale = locale
    var state = BrowserDataImportState()
    state.locale = locale
    // What most sources have, until one is shown.
    state.kinds = BrowserDataSources.offersBookmarks ? [.bookmarks, .history] : [.history]
    self.state = state
  }

  // MARK: - Actions

  public func start() {
    guard finding == nil, state.phase == .counting else { return }
    finding = Task { [weak self, find] in
      let found = await find()
      guard let self, self.state.phase != .dismissed else { return }
      self.choices = found.all
      let first = found.all.first { $0.source.id == found.preferred } ?? found.all.first
      if let first { self.show(first) } else {
        self.state.result = BrowserDataImportResult(couldNotRead: true)
        self.state.phase = .result
      }
    }
  }

  public func chooseSource(_ id: BrowserDataSource.ID) {
    guard state.showsSources, id != state.sourceID, let choice = choices.first(where: { $0.source.id == id }) else {
      return
    }
    show(choice)
  }

  private func show(_ choice: Choice) {
    leave()
    let next = choice.make()
    flow = next
    next.onChange = { [weak self, weak next] in
      guard let self, let next, next === self.flow else { return }
      self.follow(next, choice.source)
    }
    next.onFinish = { [weak self, weak next] outcome in
      guard let self, let next, next === self.flow else { return }
      self.follow(next, choice.source)
      self.onFinish?(outcome)
    }
    follow(next, choice.source)
    if let leaving {
      Task { [weak self] in
        await leaving.value
        if let self, next === self.flow { next.start() }
      }
    } else { next.start() }
  }

  /// Drops the flow of the source shown before. It reports nothing any more.
  private func leave() {
    guard let old = flow else { return }
    flow = nil
    old.cancel()
    guard let old = old as? BrowserDataImportModel else { return }
    leaving = Task { [previous = leaving] in
      await previous?.value
      await old.ended()
    }
  }

  private func follow(_ flow: any BrowserDataImportSource, _ source: BrowserDataSource) {
    var state = flow.state
    state.sources = choices.map(\.source)
    state.sourceID = source.id
    self.state = state
  }

  public func cancel() {
    if let flow { flow.cancel() } else if state.phase == .counting {
      finding?.cancel()
      state.phase = .dismissed
      onFinish?(BrowserDataImportOutcome(importedAnything: false))
    }
  }

  public func finish() {
    if let flow { flow.finish() } else if state.phase == .result {
      state.phase = .dismissed
      onFinish?(BrowserDataImportOutcome(importedAnything: false, attempted: true))
    }
  }

  public func setSelected(_ kind: BrowserDataKind, _ isOn: Bool) { flow?.setSelected(kind, isOn) }
  public func beginImport() { flow?.beginImport() }
  public func retry() { flow?.retry() }
  public func chooseFile(_ url: URL) { flow?.chooseFile(url) }
  public func readAgain() { flow?.readAgain() }
}

/// The From list of this Mac.
public enum BrowserDataSources {
  /// Whether bookmarks are offered. Off until the command bar can find them (#639): nobody imports what they can't
  /// see. Turning it on brings back the Bookmarks row, the first run's count and the bookmarks file.
  public static let offersBookmarks = false

  /// Whether the first run reads the history (and bookmarks) of a browser without Spaces to show numbers before the
  /// user chose Import. Off: the step names the browser, and reading starts after the click. The sheet from the File
  /// menu counts at once either way; it was opened for that.
  public static let countsBeforeImport = false

  /// The browser with Spaces. Its name stands only in this list.
  public static let sidebarBrowser = BrowserDataSource(
    id: "sidebar-browser", title: "Arc", bundleIdentifier: "company.thebrowser.Browser")
  public static let safari = BrowserDataSource(
    id: "safari", title: "Safari", kind: .safari, bundleIdentifier: "com.apple.Safari")
  public static let bookmarksFile = BrowserDataSource(
    id: "bookmarks-file", title: "Bookmarks file", kind: .bookmarksFile)

  /// The list in its order: the browsers that were found, the one with Spaces, then what hands over a file.
  public static func list(
    _ profiles: [BrowserProfile], hasSidebarBrowser: Bool, offersBookmarks: Bool = BrowserDataSources.offersBookmarks
  ) -> [BrowserDataSource] {
    let counts = Dictionary(grouping: profiles, by: \.browser).mapValues(\.count)
    let browsers = profiles.map { profile in
      BrowserDataSource(
        id: id(of: profile),
        title: counts[profile.browser] == 1 ? profile.browser.name : "\(profile.browser.name), \(profile.name)",
        bundleIdentifier: profile.browser.bundleIdentifier)
    }
    return browsers + (hasSidebarBrowser ? [sidebarBrowser] : []) + [safari]
      + (offersBookmarks ? [bookmarksFile] : [])
  }

  public static func id(of profile: BrowserProfile) -> BrowserDataSource.ID {
    "\(profile.browser.rawValue):\(profile.directory.path)"
  }

  /// The entry shown at first: the default browser, else the one with Spaces, else the first.
  public static func preferred(
    in sources: [BrowserDataSource], defaultBrowser: String?
  ) -> BrowserDataSource.ID? {
    let bundle = defaultBrowser?.lowercased()
    return (sources.first { bundle != nil && $0.bundleIdentifier?.lowercased() == bundle }
      ?? sources.first { $0.id == sidebarBrowser.id } ?? sources.first)?.id
  }
}

extension OtherBrowser {
  public var bundleIdentifier: String {
    switch self {
    case .chrome: "com.google.Chrome"
    case .chromeCanary: "com.google.Chrome.canary"
    case .chromium: "org.chromium.Chromium"
    case .edge: "com.microsoft.edgemac"
    case .edgeBeta: "com.microsoft.edgemac.Beta"
    case .brave: "com.brave.Browser"
    case .vivaldi: "com.vivaldi.Vivaldi"
    case .opera: "com.operasoftware.Opera"
    case .operaGX: "com.operasoftware.OperaGX"
    case .firefox: "org.mozilla.firefox"
    }
  }
}
