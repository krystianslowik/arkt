import AppKit

/// One notice for the sidebar banner (#648, design/sidebar-banner): "update ready" with Restart, or a short
/// announcement whose row opens a popover. `id` is what a dismissal is stored under, so the same notice (an update's
/// version, an announcement's id) never comes back once dismissed.
public struct SidebarNotice: Equatable, Sendable, Identifiable {
  public enum Kind: Equatable, Sendable {
    case update
    /// An update that fixes a serious security problem (#126).
    case securityUpdate
    case announcement
    case saveFailure
  }

  public let id: String
  public let kind: Kind
  /// The full title: "Update ready", or the announcement's title (drawn whole in the popover).
  public let title: String
  /// The popover's body; empty for an update.
  public let body: String
  /// The row's pill (Restart) or the popover's neutral action; nil: none.
  public let actionTitle: String?

  public init(id: String, kind: Kind, title: String, body: String = "", actionTitle: String? = nil) {
    self.id = id
    self.kind = kind
    self.title = title
    self.body = body
    self.actionTitle = actionTitle
  }

  /// An update downloaded and ready to install on restart; one notice per version.
  public static func update(version: String) -> SidebarNotice {
    SidebarNotice(id: "update-\(version)", kind: .update, title: "Update ready", actionTitle: "Restart")
  }

  /// The same for a fix of a serious security problem (#126). An id of its own: a dismissed update does not hide it.
  public static func securityUpdate(version: String) -> SidebarNotice {
    SidebarNotice(id: "security-update-\(version)", kind: .securityUpdate, title: "Security update ready",
                  actionTitle: "Restart")
  }

  /// A short announcement: one truncated line in the row, the whole text in the popover.
  public static func announcement(id: String, title: String, body: String,
                                  actionTitle: String? = nil) -> SidebarNotice {
    SidebarNotice(id: "announcement-\(id)", kind: .announcement, title: title, body: body, actionTitle: actionTitle)
  }

  /// Saving keeps failing (#1069): stays until a save lands, so it cannot be dismissed.
  public static let saveFailure = SidebarNotice(id: "save-failure", kind: .saveFailure,
                                                title: "Arkt can't save your changes.",
                                                body: "Check that your disk has free space.")

  /// The row has Restart and opens nothing.
  public var isUpdate: Bool { kind == .update || kind == .securityUpdate }
  public var canDismiss: Bool { kind == .update || kind == .announcement }
  /// The row shows the whole title, on two lines where one is too short, instead of cutting it.
  var wrapsTitle: Bool { kind == .saveFailure || kind == .securityUpdate }
  /// What VoiceOver calls the popover.
  public var popoverName: String { kind == .saveFailure ? "Changes not saved" : "What's new" }
  /// What the row's label shows: "Update", "Security update", or the announcement's title (truncated by the row).
  public var rowLabel: String {
    switch kind {
    case .update: "Update"
    case .securityUpdate: "Security update"
    case .announcement, .saveFailure: title
    }
  }
  /// What VoiceOver says once when the notice first shows (design: "Update ready. Restart").
  public var spokenText: String {
    switch kind {
    case .update, .securityUpdate: [title, actionTitle].compactMap { $0 }.joined(separator: ". ")
    case .announcement: title
    case .saveFailure: "\(title) \(body)"
    }
  }
}

/// Where sidebar notices come from. The updater (#126) and the announcement feed plug in here; until then the app
/// uses `ManualSidebarNoticeSource`. `notices` is in priority order; the banner shows the first one not dismissed.
@MainActor
public protocol SidebarNoticeSource: AnyObject {
  var notices: [SidebarNotice] { get }
  /// Set by the banner's model; the source calls it whenever `notices` changes.
  var onChange: (@MainActor () -> Void)? { get set }
  /// The notice's action was chosen: Restart for an update (the updater relaunches), the popover's action for an
  /// announcement.
  func perform(_ notice: SidebarNotice)
}

/// A notice source driven by hand: tests, and the app's test driver until the updater (#126) exists.
@MainActor
public final class ManualSidebarNoticeSource: SidebarNoticeSource {
  public var notices: [SidebarNotice] { didSet { onChange?() } }
  public var onChange: (@MainActor () -> Void)?
  /// Every notice whose action was chosen, in order.
  public private(set) var performed: [SidebarNotice] = []
  /// Runs after an action is recorded (the app's driver withdraws the notice).
  public var onPerform: (@MainActor (SidebarNotice) -> Void)?

  public init(notices: [SidebarNotice] = []) {
    self.notices = notices
  }

  public func perform(_ notice: SidebarNotice) {
    performed.append(notice)
    onPerform?(notice)
  }
}

/// The ids of dismissed notices, kept in the user defaults so a dismissed notice never comes back for the same
/// version. Only the newest `limit` ids are kept. `ephemeral()` keeps them in memory (tests, the smoke), like
/// `CopyLinkEducation`.
@MainActor
public final class SidebarNoticeDismissals {
  public static let defaultsKey = "sidebarNoticeDismissedIDs"
  /// Ids kept; the oldest go first. Far more than the notices one version of the app can show.
  public static let limit = 100

  private let defaults: UserDefaults?
  private var ids: [String]

  public convenience init(defaults: UserDefaults) { self.init(store: defaults) }

  private init(store: UserDefaults?) {
    defaults = store
    ids = store?.stringArray(forKey: Self.defaultsKey) ?? []
  }

  public func contains(_ id: String) -> Bool { ids.contains(id) }

  public func insert(_ id: String) {
    guard !ids.contains(id) else { return }
    ids.append(id)
    if ids.count > Self.limit { ids.removeFirst(ids.count - Self.limit) }
    defaults?.set(ids, forKey: Self.defaultsKey)
  }

  /// Never touches user defaults.
  public static func ephemeral() -> SidebarNoticeDismissals { SidebarNoticeDismissals(store: nil) }
}

/// A model observer; cancelled on `cancel()` or when released.
@MainActor
public final class SidebarBannerObservation {
  private var onCancel: (@MainActor () -> Void)?
  init(onCancel: @escaping @MainActor () -> Void) { self.onCancel = onCancel }
  public func cancel() { onCancel?(); onCancel = nil }
  isolated deinit { onCancel?() }
}

/// The banner's state, one per app and shared by every window: the source's first notice that was not dismissed.
/// Dismissing stores the id; an announcement's action retires it too, while an update stays until the source
/// withdraws it. VoiceOver hears each notice once, however many windows show it, and only once a window shows it.
/// While saving keeps failing (`isSaveFailing`), that notice goes before the source's.
@MainActor
public final class SidebarBannerModel {
  public let source: any SidebarNoticeSource
  public let dismissals: SidebarNoticeDismissals
  public private(set) var current: SidebarNotice?
  /// Saving keeps failing (#1069). Each time it starts again VoiceOver hears the notice again.
  public var isSaveFailing = false {
    didSet {
      if !isSaveFailing { announced.remove(SidebarNotice.saveFailure.id) }
      refresh()
    }
  }
  /// Reduce Motion, read when a window shows or hides the banner (tests set it).
  public var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  /// Runs whenever the source or the dismissals changed, also when another notice stays in front (#928).
  var onRefresh: (@MainActor () -> Void)?

  private let announce: AXAnnouncement.Poster
  private var announced: Set<String> = []
  /// A window shows the banner (`windowAttached()`); until then nothing is announced.
  private var hasWindow = false
  private var observers: [Int: @MainActor (SidebarNotice?) -> Void] = [:]
  private var nextObserver = 0

  public convenience init(source: any SidebarNoticeSource, dismissals: SidebarNoticeDismissals) {
    self.init(source: source, dismissals: dismissals, announce: AXAnnouncement.post)
  }

  init(source: any SidebarNoticeSource, dismissals: SidebarNoticeDismissals,
       announce: @escaping AXAnnouncement.Poster) {
    self.source = source
    self.dismissals = dismissals
    self.announce = announce
    source.onChange = { [weak self] in self?.refresh() }
    refresh()
  }

  /// `handler` runs on every change of `current` (not now).
  public func addObserver(_ handler: @escaping @MainActor (SidebarNotice?) -> Void) -> SidebarBannerObservation {
    let key = nextObserver
    nextObserver += 1
    observers[key] = handler
    return SidebarBannerObservation { [weak self] in self?.observers[key] = nil }
  }

  /// A window now shows the banner. The first call announces the notice already showing; later notices are announced
  /// as they come.
  public func windowAttached() {
    guard !hasWindow else { return }
    hasWindow = true
    announceIfNew(current)
  }

  /// The close button or the popover's Dismiss: the notice goes and does not come back.
  public func dismiss() {
    guard let current, current.canDismiss else { return }
    dismissals.insert(current.id)
    refresh()
  }

  /// Restart, or the popover's action. An announcement is done with once its action ran.
  public func performAction() {
    if let current { perform(current) }
  }

  /// `notice`'s action, also while the save failure stands in front of it. `evenDismissed`: asked for outside the
  /// banner, where dismissing it means nothing.
  func perform(_ notice: SidebarNotice, evenDismissed: Bool = false) {
    guard evenDismissed ? source.notices.contains(notice) : isOffered(notice), notice.actionTitle != nil else { return }
    if !notice.isUpdate { dismissals.insert(notice.id) }
    source.perform(notice)
    refresh()
  }

  /// The source still has `notice` and it was not dismissed.
  func isOffered(_ notice: SidebarNotice) -> Bool {
    source.notices.contains(notice) && !dismissals.contains(notice.id)
  }

  private func refresh() {
    defer { onRefresh?() }
    let next = isSaveFailing ? .saveFailure : source.notices.first { !dismissals.contains($0.id) }
    guard next != current else { return }
    current = next
    announceIfNew(next)
    for handler in observers.values { handler(next) }
  }

  private func announceIfNew(_ notice: SidebarNotice?) {
    guard hasWindow, let notice, announced.insert(notice.id).inserted else { return }
    // A status region: polite, it never interrupts what VoiceOver is reading.
    announce(notice.spokenText, .medium)
  }
}
