import AppKit
import ShellUI

/// The target of the main menu's app-level items (week-3 results, W3-8 step 3): New Window, Settings, Import Browser
/// Data, Show Archive, Clear Archive and Welcome to Arkt. Explicit, so the items never reach the end of the responder chain, which in the Engine build is
/// Chromium's `AppController`. Enabled from the session: nothing is enabled before the data folder loaded.
@MainActor
final class AppCommands: NSObject {
  weak var composition: AppComposition?
  /// Edit > Undo's target (menu targets are weak): Cmd-Z reopens a closed tab or Peek unless text is being edited
  /// (#346, KB-011).
  let undoRouter = ReopenUndoRouter()
  /// File > Reopen Closed Tab's target: the key window's reopen, else the last closed Little Arkt window (#355).
  private(set) lazy var reopenRouter = ReopenClosedRouter { [weak self] in self?.session?.windows }

  private var session: AppSession? { composition?.session }

  /// File > New Window (Cmd-N, KB-005): a window on the same Spaces, without a page until the user picks one.
  @objc func newWindow(_ sender: Any?) { session?.windows.openNewWindow() }

  /// File > New Blank Window (Ctrl-Cmd-N, KB-006, BH-170): the same window, with no sidebar items.
  @objc func newBlankWindow(_ sender: Any?) {
    session?.windows.openWindow(opensFirstTab: false, kind: .blank)
  }

  /// File > New Incognito Window (Cmd-Shift-N, KB-007, BH-174): the same window, labeled only in the sidebar.
  /// A visit from it is not written to the shared sidebar.
  @objc func newIncognitoWindow(_ sender: Any?) {
    session?.windows.openWindow(opensFirstTab: false, kind: .incognito)
  }

  /// File > New Little Arkt Window (Cmd-Opt-N, KB-044): the quick lookup bar; Return opens the result in a new Little
  /// Arkt window. The same bar as the system-wide hotkey (KB-045).
  @objc func newLittleArktWindow(_ sender: Any?) { session?.showLittleArktLookup() }

  /// Arkt > About Arkt (#71): our window, not the system panel. It keeps the system's selector, because a shortcut that
  /// someone gave the item is stored under that name.
  @objc func orderFrontStandardAboutPanel(_ sender: Any?) { aboutWindow.show() }

  private lazy var aboutWindow = AboutWindowController(
    info: AboutInfo(infoDictionary: Bundle.main.infoDictionary ?? [:]),
    canOpenWebsite: { [weak self] in self?.session != nil },
    openWebsite: { [weak self] url in self?.session?.openInBrowserTab(url) })

  /// Arkt > Check for Updates... (#126), only in a build with an updater: Settings > General says what it finds.
  @objc func checkForUpdates(_ sender: Any?) { session?.checkForUpdates() }

  /// Arkt > Settings... (Cmd-, KB-066): opens the Settings window, or brings it forward (#307).
  @objc func showSettings(_ sender: Any?) { session?.showSettings() }

  /// File > Import from Arc... (E4c).
  @objc func importFromArc(_ sender: Any?) { session?.importFromArc() }

  /// Window > Show Archive (E5c, unbound by default, KB-043).
  @objc func showArchive(_ sender: Any?) { session?.showArchive() }

  /// Window > Show Library (Cmd-Shift-L, KB-065, #132): the Library on the section used last.
  @objc func showLibrary(_ sender: Any?) { session?.showLibrary() }

  /// Window > Clear Archive... (BH-087, unbound, KB-043): shows the Archive and asks there.
  @objc func clearArchive(_ sender: Any?) { session?.clearArchive() }

  /// Help > Welcome to Arkt (onboarding spec, section 12): the first run again over the frontmost window.
  @objc func showWelcome(_ sender: Any?) { session?.showWelcome() }

  /// Arkt > Quit Arkt (Cmd-Q, KB-069). The development build asks in `AppDelegate.applicationShouldTerminate`. In the
  /// Engine build Chromium's `AppController` answers `terminate:`, so the composition asks before it calls it (#560).
  @objc func quit(_ sender: Any?) {
    #if ARKT_CHROMIUM_ENGINE
    guard let composition else { return NSApp.terminate(sender) }
    composition.requestQuit()
    #else
    NSApp.terminate(sender)
    #endif
  }
}

/// The Window menu's Little Arkt section (#356): rebuilt each time the menu opens, from the open Little Arkt windows.
extension AppCommands: NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    session?.windows.littleArktMenus.updateWindowMenu(menu)
  }
}

extension AppCommands: NSMenuItemValidation {
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    // Before the data folder loads, and after it failed.
    if [#selector(quit(_:)), #selector(orderFrontStandardAboutPanel(_:))].contains(menuItem.action) { return true }
    guard let session else { return false }
    switch menuItem.action {
    case #selector(importFromArc(_:)):
      session.refreshArcImportAvailability()           // off main, for the empty state and the first page
      return session.canImportFromArc
    case #selector(showSettings(_:)):
      return true
    case #selector(showWelcome(_:)):
      return session.canShowWelcome
    case #selector(showLibrary(_:)), #selector(showArchive(_:)):
      return session.hasLibrary
    case #selector(clearArchive(_:)):
      session.refreshCanClearArchive()                 // off main; applies from the next validation
      return session.hasLibrary && session.canClearArchive
    default:
      return true
    }
  }
}
