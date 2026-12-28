import ArcImport
import EngineAPI
import Foundation
import ShellUI

/// The import from one browser without Spaces, from Safari's exported file or from a page of bookmarks (#654):
/// bookmarks and the last 90 days of history, nothing else.
///
/// - Everything is read once, into memory, so the copy of the browser's files is gone before the user has answered.
///   Import need not wait for the reading: it goes on when the reading ends.
/// - The history comes newest first, so no watermark is kept: a run that was stopped would hide the older rest from the
///   next one. The engine leaves out a visit it already holds.
/// - Cancel stops after the batch being written, and what was written stays.
@MainActor
public final class OtherBrowserImportModel: BrowserDataImportSource {
  public enum Subject: Equatable, Sendable { case profile(BrowserProfile), safari, bookmarksFile }

  /// Reads a source off the main actor; the app's is `reading(scratchParent:)`.
  public typealias Reading = @Sendable (BrowserDataOrigin) async throws -> BrowserDataFound

  public private(set) var state: BrowserDataImportState {
    didSet { if state != oldValue { onChange?() } }
  }
  public var onChange: (@MainActor () -> Void)?
  public var onFinish: (@MainActor (BrowserDataImportOutcome) -> Void)?

  private let engine: (any EngineImporting)?
  private let subject: Subject
  private let read: Reading
  private let bookmarksPerBatch: Int
  private var origin: BrowserDataOrigin?
  private var found = BrowserDataFound()
  private var readTask: Task<Void, Never>?
  private var cancelRequested = false

  /// `engine` nil: an engine that cannot write into its profile; every type then fails.
  public init(
    engine: (any EngineImporting)?, subject: Subject, offersBookmarks: Bool = BrowserDataSources.offersBookmarks,
    bookmarksPerBatch: Int = 500, locale: Locale = .current, read: @escaping Reading
  ) {
    self.engine = engine
    self.subject = subject
    self.bookmarksPerBatch = max(1, bookmarksPerBatch)
    self.read = read
    var state = BrowserDataImportState()
    state.locale = locale
    state.kinds = subject == .bookmarksFile ? [.bookmarks] : offersBookmarks ? [.bookmarks, .history] : [.history]
    self.state = state
  }

  /// The reading of the app: visits of the last 90 days, in batches as the sidebar browser's import writes them, and
  /// bookmarks if they are offered.
  public static func reading(
    scratchParent: URL, includesBookmarks: Bool = BrowserDataSources.offersBookmarks
  ) -> Reading {
    { @concurrent origin in
      try origin.read(
        since: Date(timeIntervalSinceNow: -ImportRecording.historyRetention), scratchParent: scratchParent,
        includesBookmarks: includesBookmarks, limits: .init(batchSize: 500, maxVisitsPerBatch: 2_000))
    }
  }

  // MARK: - Actions

  public func start() {
    guard state.phase == .counting else { return }
    var state = state
    state.selection = Set(state.kinds ?? [])
    switch subject {
    case .profile(let profile):
      state.phase = .consent
      state.isReading = true
      self.state = state
      startReading(.profile(profile))
    case .safari, .bookmarksFile:
      state.file = BrowserDataFileStep(
        kind: subject == .safari ? .safari : .bookmarksFile, offersBookmarks: state.kinds?.contains(.bookmarks) == true)
      state.phase = .file
      self.state = state
    }
  }

  public func chooseFile(_ url: URL) {
    guard state.phase == .file, !state.isReading else { return }
    var state = state
    state.file?.problem = nil
    state.isReading = true
    self.state = state
    startReading(subject == .safari ? .safariExport(url) : .bookmarksPage(url))
  }

  public func readAgain() {
    guard state.phase == .consent, !state.isReading, let origin else { return }
    var state = state
    state.notes = [:]
    state.isReading = true
    self.state = state
    startReading(origin)
  }

  public func setSelected(_ kind: BrowserDataKind, _ isOn: Bool) {
    guard state.phase == .consent, state.availableKinds.contains(kind) else { return }
    if isOn { state.selection.insert(kind) } else { state.selection.remove(kind) }
  }

  public func beginImport() {
    guard state.canImport else { return }
    var state = state
    state.selection = state.effectiveSelection
    for kind in state.kinds ?? [] { state.rows[kind] = state.selection.contains(kind) ? .waiting : .skipped }
    state.phase = .progress
    self.state = state
    Task { await run(state.selection) }
  }

  public func cancel() {
    switch state.phase {
    case .counting, .file, .consent:
      cancelRequested = true
      readTask?.cancel()
      dismiss()
    case .progress:
      guard !state.isStopping else { return }
      cancelRequested = true
      state.isStopping = true
      if state.isReading { readTask?.cancel() }
    case .result, .dismissed: break
    }
  }

  public func retry() {
    guard state.phase == .result, state.result.canRetry, let origin else { return }
    let kinds = (self.state.kinds ?? []).filter { if case .notImported? = self.state.rows[$0] { true } else { false } }
    guard !kinds.isEmpty else { return }
    cancelRequested = false
    var state = state
    state.isRetry = true
    state.isStopping = false
    state.result = BrowserDataImportResult()
    for kind in kinds { state.rows[kind] = .waiting }
    state.phase = .progress
    state.isReading = true
    self.state = state
    startReading(origin)
    Task { await run(Set(kinds)) }
  }

  public func finish() {
    guard state.phase == .result else { return }
    dismiss()
  }

  // MARK: - Reading

  private func startReading(_ origin: BrowserDataOrigin) {
    self.origin = origin
    readTask = Task { [weak self, read] in
      let result: Result<BrowserDataFound, any Error>
      do { result = .success(try await read(origin)) } catch { result = .failure(error) }
      guard !Task.isCancelled else {
        self?.readingStopped()
        return
      }
      self?.readingEnded(result)
    }
  }

  private func readingStopped() {
    if state.phase != .dismissed { state.isReading = false }
  }

  private func readingEnded(_ result: Result<BrowserDataFound, any Error>) {
    guard state.phase != .dismissed else { return }
    var state = state
    state.isReading = false
    switch result {
    case .success(var found):
      if state.kinds?.contains(.bookmarks) != true { found.bookmarks = .init([]) }       // not offered, not kept
      self.found = found
      state.counts = BrowserDataCounts(items: [.bookmarks: found.bookmarks.value.count, .history: found.visits])
      state.notes[.bookmarks] = found.bookmarks.problem.map {
        found.bookmarks.value.isEmpty ? note($0, .bookmarks) : .partly
      }
      state.notes[.history] = found.history.problem.map { found.visits == 0 ? note($0, .history) : .partly }
        ?? (found.histories > 1 ? .profiles(found.histories) : nil)
      if state.phase == .file { state.phase = .consent }
    case .failure(let error):
      let problem = error as? BrowserReadProblem ?? .couldNotRead
      found = BrowserDataFound()
      if state.phase == .file {
        state.file?.problem = fileProblem(problem)
      } else {
        for kind in state.kinds ?? [] { state.notes[kind] = note(problem, kind) }
      }
    }
    self.state = state
  }

  private func note(_ problem: BrowserReadProblem, _ kind: BrowserDataKind) -> BrowserDataRowNote {
    switch problem {
    case .keptChanging:
      if case .profile(let profile) = subject { .quitBrowser(profile.browser.name) } else { .unreadable }
    case .noPermission: .refused
    case .encrypted: .encrypted
    case .missing, .couldNotCopy, .couldNotRead, .damaged, .unknownFormat, .tooLarge: .unreadable
    }
  }

  private func fileProblem(_ problem: BrowserReadProblem) -> BrowserDataFileStep.Problem {
    switch problem {
    case .noPermission: .refused
    case .couldNotCopy, .missing: .couldNotOpen
    case .couldNotRead, .keptChanging: .couldNotRead
    case .tooLarge: .tooLarge
    // A page without a list of bookmarks is some other page.
    case .damaged: subject == .bookmarksFile ? .wrongFile : .damaged
    case .unknownFormat, .encrypted: .wrongFile
    }
  }

  // MARK: - Writing

  private func run(_ kinds: Set<BrowserDataKind>) async {
    if state.isReading { await readTask?.value }
    if kinds.contains(.bookmarks) {
      let all = found.bookmarks.value
      let batches = stride(from: 0, to: all.count, by: bookmarksPerBatch).map {
        Array(all[$0..<min($0 + bookmarksPerBatch, all.count)])
      }
      await write(.bookmarks, batches, total: all.count, size: \.count) { await $0.importBookmarks($1) }
    }
    if kinds.contains(.history) {
      await write(.history, found.history.value, total: found.visits, size: { $0.reduce(0) { $0 + $1.visits.count } }) {
        await $0.importHistory($1, after: nil)
      }
    }
    var state = state
    state.result = BrowserDataImportResult(
      cancelled: cancelRequested,
      canRetry: engine != nil && state.rows.values.contains { if case .notImported = $0 { true } else { false } })
    state.isStopping = false
    state.phase = .result
    self.state = state
  }

  private func write<Item: Sendable>(
    _ kind: BrowserDataKind, _ batches: [[Item]], total: Int, size: ([Item]) -> Int,
    send: @MainActor (any EngineImporting, [Item]) async -> ImportWriteResult
  ) async {
    guard !cancelRequested else {
      state.rows[kind] = .stopped
      return
    }
    guard let engine, state.notes[kind]?.isFailure != true else {
      state.rows[kind] = .notImported(.unreadable)
      return
    }
    var counts = ImportItemCounts()
    var done = 0
    state.rows[kind] = .working(done: 0, total: total)
    for batch in batches {
      if cancelRequested { break }
      counts.add(await send(engine, batch))
      done += size(batch)
      state.rows[kind] = .working(done: done, total: total)
    }
    // Stopped before anything was written, in Arkt or refused: the type did not run (#938).
    let isUntouched = cancelRequested && total > 0 && counts == ImportItemCounts()
    state.rows[kind] = isUntouched ? .stopped : BrowserDataImportModel.status(.done(counts))
  }

  private func dismiss() {
    guard state.phase != .dismissed else { return }
    let anything = state.rows.values.contains { if case .imported = $0 { true } else { false } }
    let refused = state.rows.values.contains { if case .notImported = $0 { true } else { false } }
    let outcome = BrowserDataImportOutcome(
      importedAnything: anything, attempted: refused, isPartial: anything && state.isIncomplete)
    found = BrowserDataFound()
    state.phase = .dismissed
    onFinish?(outcome)
  }
}
