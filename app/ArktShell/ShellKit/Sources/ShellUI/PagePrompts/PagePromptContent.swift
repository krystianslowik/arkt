import EngineAPI
import Foundation

/// What a page prompt says (design/page-prompts), before anything is drawn. The words are Arkt's; what comes from
/// elsewhere went through `PromptText`. The fields for a user name and a password are not in it: they hold the exact
/// text, from the prompt itself.
struct PagePromptContent: Equatable, PrivatelyDescribed {
  struct Sentence: Equatable {
    enum Style: Equatable { case normal, secondary, alert }
    /// A part of the text that opens a page.
    struct Link: Equatable {
      var title: String
      var url: URL
      /// In UTF-16 units of the sentence.
      var range: Range<Int>
    }
    var text: String
    var style: Style = .normal
    var links: [Link] = []
  }

  /// One of a list to choose from.
  struct Row: Equatable, Identifiable {
    var id: String
    var title: String
    var detail: String?
  }

  /// The button that goes on. Only a main one looks like it and takes Return: not where a page could gain from a quick
  /// Return.
  struct Confirm: Equatable {
    enum Style: Equatable { case main, plain, destructive }
    var title: String
    var style: Style = .plain
  }

  /// Who asks, and for some what for ("mail.example wants to").
  var topLine: String
  var title: String
  var sentences: [Sentence] = []
  var rows: [Row] = []
  /// Stands in the list's place while it has no rows.
  var emptyList: String?
  /// What to do about it, below.
  var emptyDetail: String?
  /// Nothing can be chosen until something changes in System Settings, which the confirming button opens.
  var needsSettings = false
  var checkbox: String?
  /// Nil: only the close button answers.
  var confirm: Confirm?
  /// Nil: the close button cancels.
  var cancel: String?
  /// The button at the leading edge.
  var leading: String?

  var safeDescription: String { "prompt content" }

  /// Whether going from `old` to this can move a button or change what it does, so a press meant for before must not
  /// count. Rows past those that show at once only scroll.
  func changesButtons(from old: PagePromptContent, rowsShown: Int) -> Bool {
    var (new, old) = (self, old)
    let place = { (row: Row) in "\(row.detail == nil) \(row.id)" }      // a detail makes its row taller
    guard new.rows.prefix(rowsShown).map(place) == old.rows.prefix(rowsShown).map(place) else { return true }
    (new.rows, old.rows) = ([], [])
    return new != old
  }

  /// What VoiceOver calls the card or sheet.
  var spokenName: String { "\(topLine). \(title)" }

  /// What VoiceOver says as soon as nothing can be chosen any more.
  var spokenStop: String? {
    needsSettings ? [emptyList, emptyDetail].compactMap { $0 }.joined(separator: ". ") : nil
  }

  /// `tabTitle` names another tab that a reload takes along; a tab of a private window has no name there.
  init(_ prompt: PagePrompt, locale: Locale = .current, timeZone: TimeZone = .current,
       tabTitle: (TabID) -> String?) {
    let asker = PromptText.asker(prompt)
    switch prompt.request {
    case .signIn(let signIn):
      self.init(topLine: asker, title: "Sign in to continue", confirm: Confirm(title: "Sign In", style: .main),
                cancel: "Cancel")
      if signIn.failedBefore { sentences.append(Sentence(text: "That didn't work. Try again.", style: .alert)) }
      if !signIn.isSecure {
        sentences.append(Sentence(text: "The connection is not secure. Others on the network could read the password.",
                                  style: .alert))
      }
    case .openApp(let link):
      let app = PromptText.isolated(PromptText.clean(link.appName))
      self.init(topLine: "\(asker) wants to", title: "Open \(app.isEmpty ? "another app" : app)",
                sentences: [Sentence(text: "This link opens in another app on this Mac.")],
                confirm: Confirm(title: "Open"), cancel: "Cancel")
      if link.mayRemember {
        checkbox = "Always let \(PromptText.name(of: prompt.site)) open links in \(app.isEmpty ? "this app" : app)"
      }
    case .certificate(let list):
      self.init(topLine: "\(asker) wants to know who you are", title: "Choose a certificate",
                rows: list.map { Self.row($0, locale: locale, timeZone: timeZone) },
                confirm: Confirm(title: "Continue"), cancel: "Cancel", leading: "Show Certificate")
    case .unresponsive(let page):
      let others = page.alsoReloads
      self.init(topLine: asker, title: "This page is not responding",
                sentences: [Sentence(text: "Wait for it, or reload it. Text you typed on "
                  + (others.isEmpty ? "it would be lost." : "these pages would be lost."))],
                confirm: Confirm(title: "Reload", style: .destructive), cancel: "Wait")
      if !others.isEmpty { sentences.append(Sentence(text: Self.alsoReloads(others.map(tabTitle)))) }
    case .account(let account):
      let service = account.service.map(PromptText.name)
      self.init(topLine: asker,
                title: service.map { "Sign in with \($0)" } ?? "Sign in with a saved account",
                rows: account.accounts.map {
                  let (name, email) = (PromptText.clean($0.name), PromptText.clean($0.email))
                  return Row(id: $0.id, title: name.isEmpty ? email : name, detail: name.isEmpty ? nil : email)
                },
                confirm: Confirm(title: "Continue", style: account.startedByUser ? .main : .plain),
                cancel: account.startedByUser ? "Cancel" : nil)
      if !account.startedByUser { title += "?" }
      if let text = account.disclosure.map({ PromptText.clean($0, limit: PromptText.sentenceLimit) }), !text.isEmpty {
        sentences.append(Self.disclosure(text, privacyPolicy: account.privacyPolicy, terms: account.termsOfService))
      }
    case .savePassword(let password):
      self.init(topLine: asker, title: password.isUpdate ? "Update the saved password?" : "Save this password?",
                confirm: Confirm(title: password.isUpdate ? "Update" : "Save"),
                leading: password.isUpdate ? nil : "Never for This Site")
    case .device(let device):
      self.init(topLine: "\(asker) wants to connect to", title: Self.title(of: device.kind),
                rows: device.state.canConnect ? device.devices.map(Self.row) : [],
                confirm: Confirm(title: device.state.canConnect ? "Connect" : "Open System Settings"), cancel: "Cancel")
      needsSettings = !device.state.canConnect
      switch device.state {
      case .searching: emptyList = "Looking for devices..."
      case .finished:
        emptyList = "No devices found"
        if rows.isEmpty { leading = "Search Again" }
      case .bluetoothOff:
        emptyList = "Bluetooth is off"
      case .bluetoothBlocked:
        emptyList = "macOS blocks Bluetooth for Arkt"
        emptyDetail = "Turn on Arkt under Privacy & Security > Bluetooth in System Settings, then try again."
      }
    case .lowDisk(let bytes):
      let size = max(bytes, 0).formatted(.byteCount(style: .file).locale(locale))
      self.init(topLine: asker, title: "This Mac is almost full",
                sentences: [Sentence(text: "This site keeps \(size) on it.")])
    }
  }

  /// macOS keeps Arkt from using what the user just allowed `origin`, the site as the engine names it (#133). Nil for a
  /// kind without a pane of its own.
  init?(systemBlocks kind: PermissionKind, for origin: String) {
    let (what, block, pane): (String, String, String)
    switch kind {
    case .camera: (what, block, pane) = ("your camera", "the camera", "Camera")
    case .microphone: (what, block, pane) = ("your microphone", "the microphone", "Microphone")
    case .geolocation: (what, block, pane) = ("your location", "location", "Location Services")
    case .notifications, .other: return nil
    }
    let site = PromptText.isolated(PromptText.clean(origin, limit: PromptText.hostLimit))
    self.init(topLine: "\(site.isEmpty ? "This page" : site) can't use \(what)",
              title: "macOS blocks \(block) for Arkt",
              sentences: [Sentence(text: "Turn on Arkt under \(pane) in System Settings, then try again.")],
              confirm: Confirm(title: "Open System Settings"), cancel: "Not Now")
  }

  private init(topLine: String, title: String, sentences: [Sentence] = [], rows: [Row] = [],
               confirm: Confirm? = nil, cancel: String? = nil, leading: String? = nil) {
    self.topLine = topLine
    self.title = title
    self.sentences = sentences
    self.rows = rows
    self.confirm = confirm
    self.cancel = cancel
    self.leading = leading
  }

  /// The engine's sentence and, when the site gives them, Arkt's own with the site's links.
  private static func disclosure(_ text: String, privacyPolicy: URL?, terms: URL?) -> Sentence {
    var sentence = Sentence(text: text, style: .secondary)
    let links = [("privacy policy", privacyPolicy), ("terms of service", terms)].compactMap { title, url in
      url.flatMap { $0.scheme?.lowercased() == "https" && $0.host()?.isEmpty == false ? (title, $0) : nil }
    }
    guard !links.isEmpty else { return sentence }
    sentence.text += " See this site's "
    for (index, (title, url)) in links.enumerated() {
      if index > 0 { sentence.text += " and " }
      let start = sentence.text.utf16.count
      sentence.text += title.replacing(" ", with: "\u{00A0}")               // a link stays on one line
      sentence.links.append(Sentence.Link(title: title, url: url, range: start..<sentence.text.utf16.count))
    }
    sentence.text += "."
    return sentence
  }

  private static func row(_ certificate: ClientCertificate, locale: Locale, timeZone: TimeZone) -> Row {
    let name = PromptText.clean(certificate.name)
    var details: [String] = []
    let issuer = PromptText.isolated(PromptText.clean(certificate.issuer))
    if !issuer.isEmpty { details.append("Issued by \(issuer)") }
    if let expires = certificate.expires {
      var style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)
      style.timeZone = timeZone
      details.append("\(details.isEmpty ? "Until" : "until") \(expires.formatted(style))")
    }
    return Row(id: certificate.id, title: name.isEmpty ? "Unnamed certificate" : name,
               detail: details.isEmpty ? nil : details.joined(separator: ", "))
  }

  private static func row(_ device: PromptDevice) -> Row {
    let name = PromptText.clean(device.name ?? "")
    let numbers = PromptText.clean(device.numbers ?? "", limit: 24)
    return Row(id: device.id,
               title: !name.isEmpty ? name : numbers.isEmpty ? "Unknown device" : "Unknown device (\(numbers))")
  }

  private static func title(of kind: DevicePrompt.Kind) -> String {
    switch kind {
    case .usb: "A USB device"
    case .serial: "A serial device"
    case .hid: "An input device"
    case .bluetooth: "A Bluetooth device"
    }
  }

  /// "This also reloads: A, B, C and 2 more."
  private static func alsoReloads(_ titles: [String?]) -> String {
    let names = titles.prefix(3).map { title in
      let title = PromptText.clean(title ?? "A private page", limit: 40)
      return title.isEmpty ? "Untitled page" : PromptText.isolated(title)
    }
    let more = titles.count - names.count
    let list = more > 0 ? "\(names.joined(separator: ", ")) and \(more) more" : names.formatted(
      .list(type: .and).locale(Locale(identifier: "en_GB")))
    return "This also reloads: \(list)."
  }
}

extension DevicePrompt.State {
  /// False while Bluetooth is off or macOS keeps Arkt from it.
  var canConnect: Bool { self != .bluetoothOff && self != .bluetoothBlocked }
}
