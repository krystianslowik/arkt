import AppKit
import EngineAPI
import Motion

/// The page info panel's measures (#582): `design/extensions` `surf-pageinfo`, laid out as the Site Control Center
/// direction A (`design/site-control-center`, #651) that grows from it, so its extra rows slot in without a new panel.
enum PageInfoMetrics {
  static let width: CGFloat = 330
  static let minWidth: CGFloat = 260
  static let maxHeight: CGFloat = 552
  /// Header: host 15 semibold, connection line 12, 8 below.
  static let headerTop = PopoverMetrics.padding + PopoverMetrics.titleTop
  static let headerBottom: CGFloat = 8
  static let sideInset = PopoverMetrics.textInset
  static let headerHeight = headerTop + PopoverMetrics.titleHeight + 16 + headerBottom
  /// Rows: 32 pt, 16 pt glyph, a small picker.
  static let rowHeight = PopoverMetrics.rowHeight
  /// A row with a note under its title ("Turned off in macOS", #786): the 17 pt title, 1 pt, the 14 pt note line.
  static let notedRowHeight = PopoverMetrics.tallRowHeight
  static let glyph: CGFloat = 16
  static let glyphGap: CGFloat = 10
  static let hairlineBlock = PopoverMetrics.hairlineBlock
  static let sectionTitleHeight: CGFloat = 20
  static let footerHeight = PopoverMetrics.footerHeight + PopoverMetrics.padding
  static let readOnlyNoteHeight: CGFloat = 22
  static let noteBottom: CGFloat = 14
  /// Reset Site's question, over the dimmed panel (#651).
  static let questionWidth: CGFloat = 290
  static let questionTop: CGFloat = 70
  static let questionMargin: CGFloat = 8
  static let questionFade: CFTimeInterval = 0.15
  static let questionHostLimit = 80
  /// The scrolling list's faded bottom edge.
  static let fade: CGFloat = 12
}

/// What the page info panel shows for one page, as data (#582). Nil for a page of the browser itself: its address
/// pill is inert and nothing opens.
struct PageInfoModel: Equatable {
  enum State: Equatable {
    /// A site: the data row, the permissions and the footer.
    case site
    /// A local file: the header and one note.
    case localFile
  }

  /// One permission row: its glyph, the engine's title and a pop-up of the settings it offers. When macOS itself denies
  /// Arkt the permission, a note under the title says so (#786); the pop-up keeps the site's stored setting.
  struct Row: Equatable {
    struct Option: Equatable {
      var setting: PermissionSetting
      var title: String
    }
    var kind: SitePermissionKind
    var title: String
    var symbol: String
    var setting: PermissionSetting
    var options: [Option]
    /// Why macOS keeps the permission from every site: Arkt's own access denied (#786) or Location Services off for
    /// the whole Mac (#856). Nil otherwise, including while macOS has not decided (it still asks on first use).
    var systemBlock: SystemPermissionBlock?
    /// "Turned off in macOS" or "Location Services off", under the title; nil without a block.
    var systemNote: String? { systemBlock?.note }
    /// A policy or an extension decides the setting (#781): the pop-up shows it and is off.
    var isManaged: Bool
    /// The engine blocks it for a week (`SitePermission.isBlockedAfterUnansweredQuestions`): the pop-up says "Paused".
    var isPaused: Bool
    /// The one line under the title. macOS comes first: it keeps the permission off whatever the setting is.
    var note: String? {
      systemNote ?? (isManaged ? PageInfoModel.managedNote : isPaused ? PageInfoModel.pausedShortNote : nil)
    }
    /// The whole text of a note that is shortened for the panel.
    var noteHelp: String? { systemBlock == nil && isPaused ? PageInfoModel.pausedNote : nil }
    /// VoiceOver reads the pop-up as "Location, turned off in macOS, Allow, pop-up button".
    var accessibilityLabel: String {
      [title, systemBlock?.spokenNote, isManaged ? PageInfoModel.managedNote.lowercased() : nil,
       noteHelp?.lowercased()].compactMap { $0 }.joined(separator: ", ")
    }
    var height: CGFloat { note == nil ? PageInfoMetrics.rowHeight : PageInfoMetrics.notedRowHeight }

    init(_ permission: SitePermission, deniedInMacOS: SystemPermissionBlock? = nil) {
      kind = permission.kind
      title = permission.title
      symbol = PageInfoModel.symbol(for: permission.kind)
      setting = permission.setting
      options = permission.options.map { Option(setting: $0, title: PageInfoModel.title(of: $0)) }
      systemBlock = deniedInMacOS
      isManaged = permission.isManaged
      isPaused = permission.isBlockedAfterUnansweredQuestions && !permission.isManaged
    }
  }

  var tab: TabID
  var origin: String
  var host: String
  var state: State
  var connectionText: String
  var connectionSymbol: String
  /// The security state in a word or two, for VoiceOver on the address pill ("Not secure, example.com"). Nil for a
  /// secure page and a local file: VoiceOver then reads the address alone.
  var siteDescription: String?
  /// Anything but a secure connection: the line keeps the primary text color with a warning glyph (never red).
  var connectionIsWarning: Bool
  var note: String?
  var siteDataText: String
  var rows: [Row]
  /// Whether Auto Picture in Picture is on for the site (#651); nil without a row for it.
  var autoPictureInPicture: Bool?
  /// Anything Reset Site would change.
  var canResetSite: Bool
  /// A private window (Incognito, Blank): its settings are not the normal profile's and cannot be changed here yet
  /// (#557), so the pop-ups, the switch and Reset Site are off and `readOnlyNote` says why.
  var isReadOnly: Bool

  var accessibilityLabel: String { "Site controls for \(host)" }
  var readOnlyNote: String? { isReadOnly ? "Site settings can't be changed in this window." : nil }

  /// `deniedInMacOS`: the permissions macOS keeps from every site, and why (`SystemPermissions.blockedKinds()`); their
  /// rows get the note. Empty by default, so the address pill's reads never ask macOS.
  init?(_ info: PageInfo, locale: Locale = .current, isReadOnly: Bool = false,
        deniedInMacOS: [SitePermissionKind: SystemPermissionBlock] = [:]) {
    tab = info.tab
    origin = info.origin
    // The engine's host in either form, written as the address bar writes it (#697); a local file's name as it is.
    host = info.connection == .localFile ? info.host : HostDisplay.text(forHost: info.host)
    connectionIsWarning = true
    note = nil
    siteDataText = ""
    rows = []
    autoPictureInPicture = nil
    canResetSite = false
    self.isReadOnly = isReadOnly
    connectionSymbol = "exclamationmark.triangle"
    switch info.connection {
    case .internalPage:
      return nil
    case .localFile:
      state = .localFile
      connectionText = "Local file on this Mac"
      connectionSymbol = "doc"
      siteDescription = nil
      connectionIsWarning = false
      note = "Local files have no site settings."
      return
    case .secure:
      connectionText = "Connection is secure"
      connectionSymbol = "lock"
      siteDescription = nil
      connectionIsWarning = false
    case .notSecure:
      connectionText = "Not secure: this site has no encrypted connection"
      siteDescription = "Not secure"
    case .notFullySecure:
      connectionText = "Not fully secure: parts of this page are not encrypted"
      siteDescription = "Not fully secure"
    case .certificateError:
      connectionText = "Not secure: this site's connection is not private"
      siteDescription = "Not secure"
    case .flagged:
      connectionText = "Dangerous: this site may try to steal your information"
      siteDescription = "Dangerous"
    }
    state = .site
    siteDataText = info.siteData.map { Self.siteDataText($0, locale: locale) } ?? ""
    rows = info.permissions.map { Row($0, deniedInMacOS: deniedInMacOS[$0.kind]) }
    autoPictureInPicture = info.autoPictureInPicture?.isOn
    canResetSite = !isReadOnly
      && (info.permissions.contains(where: \.hasSomethingToReset) || info.autoPictureInPicture?.isDefault == false)
  }

  /// The address pill's glyph and its spoken security state for a page: nil for a page of the browser itself, whose
  /// pill stays inert.
  static func pill(for info: PageInfo?) -> (symbol: String, description: String?)? {
    guard let info, let model = PageInfoModel(info) else { return nil }
    return (model.connectionSymbol, model.siteDescription)
  }

  // MARK: Words

  static func title(of setting: PermissionSetting) -> String {
    switch setting {
    case .allow: "Allow"
    case .ask: "Ask"
    case .block: "Block"
    }
  }

  /// A permission the engine blocks for a week: the pop-up's word, never one of its choices, and the reason. The
  /// panel's row has no room for all of it.
  static let pausedTitle = "Paused"
  static let managedNote = "Set by a policy or an extension"
  static let pausedNote = "Blocked for a week after several unanswered questions"
  static let pausedShortNote = "Blocked for a week"

  /// What Reset Site does, here and in Settings (#629). It promises only what is shown there, and says what stays: a
  /// reset does not reach a setting for a whole domain.
  static func resetText(hasAutoPictureInPicture: Bool) -> String {
    let what = hasAutoPictureInPicture ? "The permissions and Auto Picture in Picture" : "The permissions"
    return "\(what) shown here go back to their defaults. Cookies, site data and any settings for the whole "
      + "domain stay."
  }

  /// What Reset Site asks (#651). Return presses nothing, Escape cancels.
  var resetQuestion: DialogContent {
    let text = Self.resetText(hasAutoPictureInPicture: autoPictureInPicture != nil)
    return DialogContent(title: "Reset settings for \(Self.shortened(host))?",
                         paragraphs: [.init(text, secondary: true)],
                         primaryTitle: "Reset Site", cancelTitle: "Cancel", isDestructive: true,
                         width: PageInfoMetrics.questionWidth)
  }

  /// A very long host by the shell's rule for site names, as the header shows it: the question has to fit in the panel.
  static func shortened(_ host: String) -> String {
    SiteText(hostOrAddress: host).fitted { $0.count <= PageInfoMetrics.questionHostLimit }
  }

  /// "14 cookies, 2.4 MB"; either part alone when the other is zero; "None" when both are.
  static func siteDataText(_ data: SiteData, locale: Locale = .current) -> String {
    var parts: [String] = []
    if data.cookies > 0 {
      let count = data.cookies.formatted(.number.locale(locale))
      parts.append(data.cookies == 1 ? "1 cookie" : "\(count) cookies")
    }
    if data.bytes > 0 {
      parts.append(data.bytes.formatted(.byteCount(style: .file).locale(locale)))
    }
    return parts.isEmpty ? "None" : parts.joined(separator: ", ")
  }

  static func symbol(for kind: SitePermissionKind) -> String {
    switch kind {
    case .location: "location"
    case .camera: "video"
    case .microphone: "mic"
    case .notifications: "bell"
    case .popups: "macwindow"
    case .sound: "speaker.wave.2"
    case .javascript: "chevron.left.forwardslash.chevron.right"
    case .images: "photo"
    case .automaticDownloads: "arrow.down.to.line"
    case .clipboard: "clipboard"
    case .midiDevices: "pianokeys"
    case .motionSensors: "gyroscope"
    case .usbDevices: "cable.connector"
    case .serialPorts: "cable.connector.horizontal"
    case .hidDevices: "gamecontroller"
    case .bluetoothDevices: "antenna.radiowaves.left.and.right"
    case .fileEditing: "pencil"
    case .windowManagement: "macwindow.on.rectangle"
    case .localFonts: "textformat"
    case .idleDetection: "clock"
    case .backgroundSync: "arrow.triangle.2.circlepath"
    case .insecureContent: "exclamationmark.shield"
    }
  }

  // MARK: Size

  /// The design's 330 pt, narrower in a narrow window, never under 260.
  static func panelWidth(available: CGFloat) -> CGFloat {
    min(PageInfoMetrics.width, max(PageInfoMetrics.minWidth, available))
  }

  /// The content's height up to 552 pt; past it, or past the room the window leaves, the list scrolls.
  static func panelHeight(content: CGFloat) -> CGFloat { min(content, PageInfoMetrics.maxHeight) }

  /// The content's height with a one-line connection; the view adds what a wrapped line takes.
  var contentHeight: CGFloat {
    let m = PageInfoMetrics.self
    switch state {
    case .localFile:
      return m.headerHeight + 2 * 16 + m.noteBottom
    case .site:
      let list = rows.reduce(0) { $0 + $1.height }
      let readOnly = isReadOnly && !rows.isEmpty ? m.readOnlyNoteHeight : 0
      let permissions = rows.isEmpty ? 0 : m.hairlineBlock + m.sectionTitleHeight + readOnly + list
      let siteRows = autoPictureInPicture == nil ? 1 : 2
      return m.headerHeight + m.hairlineBlock + CGFloat(siteRows) * m.rowHeight + permissions + m.hairlineBlock
        + m.footerHeight
    }
  }
}
