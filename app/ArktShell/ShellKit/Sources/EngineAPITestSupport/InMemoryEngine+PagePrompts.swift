import EngineAPI
import Foundation

/// The page prompts of an `InMemoryEngine`.
public struct InMemoryPagePrompts {
  /// Test hook: false for an engine that draws its own prompts, whose `pagePrompts` is nil.
  public var isOffered = true
  /// In the order they were raised.
  public fileprivate(set) var open: [PagePrompt] = []
  /// Answers that ended a prompt, in order; `.dismiss` for one that did not fit.
  public fileprivate(set) var answers: [(id: PagePromptID, answer: PagePromptAnswer)] = []
  public fileprivate(set) var shownCertificates: [ClientCertificate.ID] = []
  public fileprivate(set) var openedSettings: [PermissionKind] = []
  public fileprivate(set) var openedBluetoothSettings = 0
  public fileprivate(set) var openedBluetoothPrivacySettings = 0
  /// What macOS answers for each kind. Test hook.
  public var system: [(kind: PermissionKind, permission: SystemPermission)] = []
  public var passwordPage: URL? = URL(string: "arkt-test://passwords")
}

// Page prompts (#122, contract rule 31).
extension InMemoryEngine: EnginePagePrompts {
  public var pagePrompts: (any EnginePagePrompts)? { promptState.isOffered ? self : nil }
  public var passwordPage: URL? { promptState.passwordPage }

  /// Test driver: the page asks for something; `site` nil is the page's own. Nil for an unknown or closing tab, and
  /// for an engine that draws its own prompts.
  @discardableResult
  public func raisePagePrompt(in tab: TabID, _ request: PagePrompt.Request, site: PromptSite? = nil,
                              pageSite: PromptSite? = nil) -> PagePromptID? {
    guard promptState.isOffered, let current = snapshots[tab], !current.isClosing else { return nil }
    let prompt = PagePrompt(tab: tab, site: site ?? Self.site(of: current.url), pageSite: pageSite, request: request)
    promptState.open.append(prompt)
    hub.emit(.pagePromptRequested(prompt))
    return prompt.id
  }

  private static func site(of url: URL?) -> PromptSite {
    guard let url, let scheme = url.scheme, let host = url.host() else { return .unnamed }
    var parts = URLComponents()
    (parts.scheme, parts.host, parts.port) = (scheme, host, url.port)
    return parts.url.map(PromptSite.origin) ?? .unnamed
  }

  /// Test driver: an open prompt gets other values.
  public func changePagePrompt(_ id: PagePromptID, to request: PagePrompt.Request) {
    guard let index = promptState.open.firstIndex(where: { $0.id == id }) else { return }
    promptState.open[index].request = request
    hub.emit(.pagePromptChanged(promptState.open[index]))
  }

  /// Test driver: the engine ends a prompt on its own.
  public func endPagePrompt(_ id: PagePromptID) {
    guard let index = promptState.open.firstIndex(where: { $0.id == id }) else { return }
    let prompt = promptState.open.remove(at: index)
    hub.emit(.pagePromptEnded(prompt.tab, id))
  }

  func endPagePrompts(of tab: TabID) {
    for prompt in promptState.open where prompt.tab == tab { endPagePrompt(prompt.id) }
  }

  /// A navigation started. The offer to save a password stays: a sign-in is followed by one.
  func endPagePromptsOfPage(in tab: TabID) {
    for prompt in promptState.open where prompt.tab == tab {
      if case .savePassword = prompt.request { continue }
      endPagePrompt(prompt.id)
    }
  }

  public func respond(toPagePrompt id: PagePromptID, _ answer: PagePromptAnswer) {
    guard let prompt = promptState.open.first(where: { $0.id == id }) else { return }
    promptState.answers.append((id, answer.fits(prompt.request) ? answer : .dismiss))
    endPagePrompt(id)
  }

  public func searchDevicesAgain(_ id: PagePromptID) {
    guard case .device(var device)? = promptState.open.first(where: { $0.id == id })?.request else { return }
    device.state = .searching
    changePagePrompt(id, to: .device(device))
  }

  public func showCertificate(_ certificate: ClientCertificate.ID, of id: PagePromptID) {
    guard case .certificate(let list)? = promptState.open.first(where: { $0.id == id })?.request,
          list.contains(where: { $0.id == certificate }) else { return }
    promptState.shownCertificates.append(certificate)
  }

  public func systemPermission(for kind: PermissionKind) -> SystemPermission? {
    promptState.system.first { $0.kind == kind }?.permission
  }

  public func openSystemSettings(for kind: PermissionKind) { promptState.openedSettings.append(kind) }
  public func openBluetoothSettings() { promptState.openedBluetoothSettings += 1 }
  public func openBluetoothPrivacySettings() { promptState.openedBluetoothPrivacySettings += 1 }
}
