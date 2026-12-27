import AppKit
import EngineAPI

/// View > Developer's three commands on a site (#630), for a browser window and Little Arkt. They act on the tab the
/// engine has active in the window, as Reload does: with a Peek open, the Peek's page.
@MainActor
struct DeveloperCommands {
  let engine: any EngineClient
  let window: EngineWindowID?
  /// Private windows are on the normal profile until #557, and Blank ones stay there: a clear would sign the user out
  /// everywhere, so the two clears are off in them.
  var isPrivate = false

  private var tab: TabID? { window.flatMap { engine.latestActiveTab(in: $0) } }

  /// Whether `item` is enabled; nil for any other item. The clears need a website, the inspector any page.
  func validate(_ item: NSMenuItem) -> Bool? {
    switch item.action {
    case #selector(ShellWindowController.clearSiteCookiesAndReload(_:)),
         #selector(ShellWindowController.clearSiteCacheAndReload(_:)):
      guard engine.developerCommands != nil, !isPrivate, let tab,
            let scheme = engine.snapshot(of: tab)?.url?.scheme else {
        return false
      }
      return ["http", "https"].contains(scheme.lowercased())
    case #selector(ShellWindowController.openNetworkInspector(_:)):
      return engine.developerCommands != nil && tab != nil
    default:
      return nil
    }
  }

  /// The reload is what the user sees; a clear that did nothing beeps. The task ends with the engine's answer.
  @discardableResult
  func clearCookies() -> Task<Void, Never>? { clear { await $0.clearSiteCookiesAndReload($1) } }

  @discardableResult
  func clearCache() -> Task<Void, Never>? { clear { await $0.clearSiteCacheAndReload($1) } }

  func openNetworkInspector() {
    guard let tab else { return }
    engine.developerCommands?.openNetworkInspector(tab)
  }

  private func clear(_ run: @escaping @MainActor (any EngineDeveloperCommands, TabID) async -> Bool)
    -> Task<Void, Never>? {
    guard let commands = engine.developerCommands, !isPrivate, let tab else { return nil }
    return Task { if await !run(commands, tab) { NSSound.beep() } }
  }
}

extension ShellWindowController {
  var developerCommands: DeveloperCommands {
    DeveloperCommands(engine: engine, window: engineWindow, isPrivate: isPrivateWindow)
  }

  @objc public func clearSiteCookiesAndReload(_ sender: Any?) { developerCommands.clearCookies() }
  @objc public func clearSiteCacheAndReload(_ sender: Any?) { developerCommands.clearCache() }
  @objc public func openNetworkInspector(_ sender: Any?) { developerCommands.openNetworkInspector() }
}

extension LittleArktWindowController {
  var developerCommands: DeveloperCommands {
    DeveloperCommands(engine: engine, window: engineWindow, isPrivate: isPrivate)
  }

  @objc public func clearSiteCookiesAndReload(_ sender: Any?) { developerCommands.clearCookies() }
  @objc public func clearSiteCacheAndReload(_ sender: Any?) { developerCommands.clearCache() }
  @objc public func openNetworkInspector(_ sender: Any?) { developerCommands.openNetworkInspector() }
}
