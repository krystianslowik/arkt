import Foundation

// What a page asks for beyond dialogs and permissions (#122, #265, #133, #632, #114, design/page-prompts): saving a
// password, choosing a device, signing in, a certificate, opening another app, a page that does not respond. The engine
// says what is asked and by which site, as plain values; the shell writes the words around them and draws them. An
// engine without this part keeps the default nil and reports none of its events, so its own prompts stay as they are.

/// A value that may hold what a user typed or keeps secret: printing, logging or dumping it shows only
/// `safeDescription`.
public protocol PrivatelyDescribed: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  var safeDescription: String { get }
}

extension PrivatelyDescribed {
  public var description: String { safeDescription }
  public var debugDescription: String { safeDescription }
  public var customMirror: Mirror { Mirror(self, children: [(label: String?, value: Any)]()) }
}

/// Opaque identity of one page prompt.
public struct PagePromptID: Hashable, Sendable, CustomStringConvertible {
  public let rawValue: UUID
  public init(_ rawValue: UUID = UUID()) { self.rawValue = rawValue }
  public var description: String { rawValue.uuidString }
}

/// Who asks. Always the engine's own knowledge, never a text of the page.
public enum PromptSite: Equatable, Sendable {
  /// A site's origin: scheme, host and port, nothing after them.
  case origin(URL)
  /// An extension's page, by the extension's name.
  case `extension`(name: String)
  /// A file on this Mac.
  case localFile
  /// A proxy server, as host and port.
  case proxy(String)
  /// Anything without a name: a page made from data, a closed-off frame.
  case unnamed
}

/// What the user typed to sign in.
public struct SignInCredentials: Equatable, Sendable, PrivatelyDescribed {
  public enum Password: Equatable, Sendable, PrivatelyDescribed {
    /// The one the engine has saved (`SignInPrompt.hasSavedPassword`); it never comes to the shell.
    case saved
    case typed(String)

    public var safeDescription: String { "password" }
  }

  public var userName: String
  public var password: Password

  public init(userName: String, password: Password) {
    self.userName = userName
    self.password = password
  }

  public var safeDescription: String { "credentials" }
}

/// A server or proxy asks for a user name and a password (HTTP authentication). The message the server sends with it is
/// left out on purpose: nothing vouches for it.
public struct SignInPrompt: Equatable, Sendable, PrivatelyDescribed {
  /// The page itself asks. False: a picture or a frame in a page that is loaded.
  public var isForPage: Bool
  /// The user started the load that asks: an address, a bookmark, a link. False when the page went on by itself, and
  /// when the engine cannot tell.
  public var startedByUser: Bool
  /// False: others on the network could read the password.
  public var isSecure: Bool
  /// The last answer was refused.
  public var failedBefore: Bool
  /// To start with: a saved one, or the one that was refused.
  public var userName: String
  /// The engine has the password for `userName`; `.saved` answers with it.
  public var hasSavedPassword: Bool

  public init(isForPage: Bool = true, startedByUser: Bool = false, isSecure: Bool, failedBefore: Bool = false,
              userName: String = "", hasSavedPassword: Bool = false) {
    self.isForPage = isForPage
    self.startedByUser = startedByUser
    self.isSecure = isSecure
    self.failedBefore = failedBefore
    self.userName = userName
    self.hasSavedPassword = hasSavedPassword
  }

  public var safeDescription: String { "sign-in" }
}

/// A link that opens in another app.
public struct OpenAppPrompt: Equatable, Sendable {
  /// The app's name from macOS. The engine opens nothing for a link no app is registered for, and does not ask.
  public var appName: String
  /// The kind of link ("mailto").
  public var scheme: String
  /// The answer can be kept for this site and scheme; false on a page without encryption.
  public var mayRemember: Bool

  public init(appName: String, scheme: String, mayRemember: Bool) {
    self.appName = appName
    self.scheme = scheme
    self.mayRemember = mayRemember
  }
}

/// A certificate of the user's that the site would accept.
public struct ClientCertificate: Equatable, Sendable, Identifiable, PrivatelyDescribed {
  public var id: String
  public var name: String
  public var issuer: String
  public var expires: Date?

  public init(id: String, name: String, issuer: String, expires: Date?) {
    self.id = id
    self.name = name
    self.issuer = issuer
    self.expires = expires
  }

  public var safeDescription: String { "certificate" }
}

/// A page that does not respond.
public struct UnresponsivePrompt: Equatable, Sendable {
  /// The other tabs of its process: reloading this one reloads them too.
  public var alsoReloads: [TabID]

  public init(alsoReloads: [TabID] = []) { self.alsoReloads = alsoReloads }
}

/// An account of a sign-in service, or a saved one of the site.
public struct SignInAccount: Equatable, Sendable, Identifiable, PrivatelyDescribed {
  public var id: String
  public var name: String
  public var email: String

  public init(id: String, name: String, email: String) {
    self.id = id
    self.name = name
    self.email = email
  }

  public var safeDescription: String { "account" }
}

/// Signing in with an account of another service, or with one of several saved for the site.
public struct AccountPrompt: Equatable, Sendable, PrivatelyDescribed {
  /// The service's host as the engine knows it; nil for the site's own saved accounts.
  public var service: PromptSite?
  public var accounts: [SignInAccount]
  /// What the service shares with the site, in the engine's words and without a sentence about the links below, which
  /// the shell writes; nil when it shares nothing new.
  public var disclosure: String?
  /// The privacy policy and the terms of the site one signs in to, not of the service. The shell shows only https ones.
  public var privacyPolicy: URL?
  public var termsOfService: URL?
  /// The user started it on the page, which waits for the answer. False: an offer that came by itself.
  public var startedByUser: Bool

  public init(service: PromptSite?, accounts: [SignInAccount], disclosure: String?,
              privacyPolicy: URL? = nil, termsOfService: URL? = nil, startedByUser: Bool) {
    self.service = service
    self.accounts = accounts
    self.disclosure = disclosure
    self.privacyPolicy = privacyPolicy
    self.termsOfService = termsOfService
    self.startedByUser = startedByUser
  }

  public var safeDescription: String { "\(accounts.count) accounts" }
}

/// Saving a password the user just signed in with. Nothing about the password is in it, not even its length.
public struct SavePasswordPrompt: Equatable, Sendable, PrivatelyDescribed {
  /// A saved password changes. Can turn while the prompt is open, when the user name does.
  public var isUpdate: Bool
  public var userName: String
  /// The user names saved for the site, to choose from in an update.
  public var userNames: [String]

  public init(isUpdate: Bool, userName: String, userNames: [String] = []) {
    self.isUpdate = isUpdate
    self.userName = userName
    self.userNames = userNames
  }

  public var safeDescription: String { isUpdate ? "update password" : "save password" }
}

/// A device the page may be connected to.
public struct PromptDevice: Equatable, Sendable, Identifiable, PrivatelyDescribed {
  public var id: String
  /// Nil or empty for one that tells no name.
  public var name: String?
  /// The numbers that stand in for a name ("2341:0043").
  public var numbers: String?

  public init(id: String, name: String?, numbers: String? = nil) {
    self.id = id
    self.name = name
    self.numbers = numbers
  }

  public var safeDescription: String { "device" }
}

public struct DevicePrompt: Equatable, Sendable, PrivatelyDescribed {
  public enum Kind: Equatable, Sendable, CaseIterable { case usb, serial, hid, bluetooth }
  public enum State: Equatable, Sendable {
    case searching
    case finished
    case bluetoothOff
    /// macOS does not let Arkt use Bluetooth.
    case bluetoothBlocked
  }

  public var kind: Kind
  /// In the order they were found: a new one comes last.
  public var devices: [PromptDevice]
  public var state: State

  public init(kind: Kind, devices: [PromptDevice], state: State) {
    self.kind = kind
    self.devices = devices
    self.state = state
  }

  public var safeDescription: String { "\(devices.count) devices, \(state)" }
}

/// One thing a page asks for. It prints without its content, which can hold user names.
public struct PagePrompt: Equatable, Sendable, Identifiable, PrivatelyDescribed {
  public enum Request: Equatable, Sendable, PrivatelyDescribed {
    case signIn(SignInPrompt)
    case openApp(OpenAppPrompt)
    case certificate([ClientCertificate])
    case unresponsive(UnresponsivePrompt)
    case account(AccountPrompt)
    case savePassword(SavePasswordPrompt)
    case device(DevicePrompt)
    /// The disk is almost full; the site keeps `bytes` on it.
    case lowDisk(bytes: Int64)

    public var safeDescription: String {
      switch self {
      case .signIn: "signIn"
      case .openApp: "openApp"
      case .certificate: "certificate"
      case .unresponsive: "unresponsive"
      case .account: "account"
      case .savePassword: "savePassword"
      case .device: "device"
      case .lowDisk: "lowDisk"
      }
    }
  }

  public var id: PagePromptID
  public var tab: TabID
  /// Who asks.
  public var site: PromptSite
  /// The page's site when a frame of another site asks; else nil.
  public var pageSite: PromptSite?
  public var request: Request

  public init(id: PagePromptID = PagePromptID(), tab: TabID, site: PromptSite, pageSite: PromptSite? = nil,
              request: Request) {
    self.id = id
    self.tab = tab
    self.site = site
    self.pageSite = pageSite
    self.request = request
  }

  public var safeDescription: String { "\(request) prompt \(id) of tab \(tab)" }
}

/// The user's answer to a page prompt. It prints without its content.
public enum PagePromptAnswer: Equatable, Sendable, PrivatelyDescribed {
  /// Cancel, the close button, Escape, Wait, Not Now: what Chromium does when its own prompt is dismissed.
  case dismiss
  case signIn(SignInCredentials)
  case openApp(remember: Bool)
  /// One of the certificates; `.dismiss` goes on without one.
  case certificate(ClientCertificate.ID)
  /// Ends the page that does not respond and loads it again, with the tabs in `alsoReloads`.
  case reload
  case account(SignInAccount.ID)
  /// The password under this user name, new or updated.
  case savePassword(userName: String)
  /// Never for this site. Only for a new password: an update does not take it.
  case neverSavePassword
  case device(PromptDevice.ID)

  /// Whether this answers `request`; one that does not ends the prompt as `.dismiss`.
  public func fits(_ request: PagePrompt.Request) -> Bool {
    switch (self, request) {
    case (.dismiss, _), (.reload, .unresponsive), (.savePassword, .savePassword): true
    case (.signIn(let credentials), .signIn(let prompt)):
      credentials.password != .saved || (prompt.hasSavedPassword && credentials.userName == prompt.userName)
    case (.openApp(let remember), .openApp(let prompt)): !remember || prompt.mayRemember
    case (.certificate(let id), .certificate(let list)): list.contains { $0.id == id }
    case (.account(let id), .account(let prompt)): prompt.accounts.contains { $0.id == id }
    case (.neverSavePassword, .savePassword(let prompt)): !prompt.isUpdate
    case (.device(let id), .device(let prompt)): prompt.devices.contains { $0.id == id }
    default: false
    }
  }

  public var safeDescription: String {
    switch self {
    case .dismiss: "dismiss"
    case .signIn: "signIn"
    case .openApp(let remember): "openApp(remember: \(remember))"
    case .certificate: "certificate"
    case .reload: "reload"
    case .account: "account"
    case .savePassword: "savePassword"
    case .neverSavePassword: "neverSavePassword"
    case .device: "device"
    }
  }
}

/// What macOS lets Arkt itself use.
public enum SystemPermission: Equatable, Sendable { case allowed, canAsk, blocked }

/// Page prompts (contract rule 31). They arrive as `.pagePromptRequested`, change with `.pagePromptChanged` and are
/// over with `.pagePromptEnded`.
@MainActor
public protocol EnginePagePrompts: AnyObject {
  /// Answers a prompt and ends it. An answer that does not fit it (`PagePromptAnswer.fits`), because its values changed
  /// meanwhile, ends it as `.dismiss`: the shell has let go of it. Nothing for a prompt that is over.
  func respond(toPagePrompt id: PagePromptID, _ answer: PagePromptAnswer)
  /// Looks for devices again; the prompt changes to `.searching`. Nothing for any other prompt.
  func searchDevicesAgain(_ id: PagePromptID)
  /// Opens the system's view of a certificate of the prompt.
  func showCertificate(_ certificate: ClientCertificate.ID, of id: PagePromptID)
  /// What macOS lets Arkt use of `kind`; nil when the engine cannot tell or macOS has no such switch.
  func systemPermission(for kind: PermissionKind) -> SystemPermission?
  /// Opens the pane of System Settings for `kind`.
  func openSystemSettings(for kind: PermissionKind)
  /// Opens the pane of System Settings for Bluetooth itself.
  func openBluetoothSettings()
  /// Opens the list of apps that may use Bluetooth, under Privacy & Security in System Settings.
  func openBluetoothPrivacySettings()
  /// The page that lists the saved passwords, to open in a tab; nil for an engine without one.
  var passwordPage: URL? { get }
}

extension EngineClient {
  public var pagePrompts: (any EnginePagePrompts)? { nil }
}
