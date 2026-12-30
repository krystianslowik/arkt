import Foundation

/// A newer version the installer found (#126).
public struct UpdateOffer: Equatable, Sendable {
  /// As users read it: "0.3".
  public var version: String
  /// What tells which of two versions is newer: "7".
  public var build: String
  public var archiveBytes: Int64
  /// Fixes a serious security problem.
  public var isCritical: Bool
  /// The installer would ask the user first: only a notice, or a major new version.
  public var needsUser: Bool
  /// The feed that names it is signed by us.
  public var isTrusted: Bool

  /// `build`: nil when the version itself says which is newer.
  public init(version: String, build: String? = nil, archiveBytes: Int64 = 0, isCritical: Bool = false, needsUser: Bool = false,
              isTrusted: Bool = true) {
    self.version = version
    self.build = build ?? version
    self.archiveBytes = archiveBytes
    self.isCritical = isCritical
    self.needsUser = needsUser
    self.isTrusted = isTrusted
  }
}

/// Why a check or an installation ended without a new version.
public enum UpdateFailure: Equatable, Sendable {
  case offline
  case checkFailed
  /// A signature did not match, or the version is older than this one.
  case unverified
  case installFailed
  /// macOS would ask for an administrator's password.
  case needsAdministrator

  /// The error a check ended with; its cause can lie deeper.
  public init(_ error: NSError) {
    let causes = Array(sequence(first: error) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }.prefix(8))
    // A bad signature is never the outer error: 1000 is around it for the feed, 4005 for the archive.
    if causes.contains(where: { $0.domain == "SUSparkleErrorDomain" && [3001, 3002].contains($0.code) }) {
      self = .unverified
      return
    }
    let isConnection = causes.contains { $0.domain == NSURLErrorDomain && Self.connection.contains($0.code) }
    self.init(installerCode: error.domain == "SUSparkleErrorDomain" ? error.code : 0, isConnection: isConnection)
  }

  private static let connection: Set<Int> = [
    NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
    NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed, NSURLErrorInternationalRoamingOff,
    NSURLErrorDataNotAllowed,
  ]

  /// Sparkle's error (`SUErrors.h`), as its bare code; `isConnection`: a lost connection caused it.
  init(installerCode code: Int, isConnection: Bool) {
    self = switch code {
    case 3001, 3002, 4006, 4009: .unverified
    case 4001, 4008, 4012: .needsAdministrator
    case 3000, 4000..<5000: .installFailed
    default: isConnection ? .offline : .checkFailed
    }
  }
}

/// What the updater does now, or how its last check ended.
public enum UpdateStatus: Equatable, Sendable {
  case idle
  case checking
  case downloading(version: String)
  /// Verified and unpacked; it installs when Arkt ends.
  case ready(version: String, isCritical: Bool)
  /// `version` waits as in `ready`, and a security update came out after it. That one can only follow a restart.
  case readyBeforeSecurityUpdate(version: String)
  /// It waits since before this start. It installs when Arkt ends, but a Restart would show the installer's own window.
  case readyAtQuit(version: String, isCritical: Bool)
  case failed(UpdateFailure)
  case needsSpace(version: String, missing: Int64)
  /// Only the user can install it, from the download page. `isLocked`: this account may not replace Arkt.
  case byHand(version: String, isLocked: Bool)
  /// This macOS is too old for it. `version` is nil when the installer does not name it.
  case needsNewerMacOS(version: String?)
  /// Arkt runs from a disk image or another place that cannot change.
  case misplaced

  public var isBusy: Bool {
    switch self {
    case .checking, .downloading: true
    default: false
    }
  }

  /// An update waits for Arkt to end.
  var isReady: Bool {
    if case .readyAtQuit = self { true } else { canRestart }
  }

  var canRestart: Bool {
    switch self {
    case .ready, .readyBeforeSecurityUpdate: true
    default: false
    }
  }

  /// Still true when a later check could not run.
  var outlivesAFailedCheck: Bool {
    switch self {
    case .needsSpace, .byHand, .needsNewerMacOS: true
    default: false
    }
  }
}
