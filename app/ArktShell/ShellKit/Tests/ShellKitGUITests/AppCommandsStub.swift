import AppKit
@testable import ShellUI

/// Stands in for the app target's `AppCommands` (the app-level menu target) so the real `App/MainMenu.swift` (linked
/// into them as `MainMenu.swift`) compiles in the test targets; only its action selectors are needed.
@MainActor
final class AppCommands: NSObject {
  @objc func newWindow(_ sender: Any?) {}
  @objc func newBlankWindow(_ sender: Any?) {}
  @objc func newIncognitoWindow(_ sender: Any?) {}
  @objc func newLittleArktWindow(_ sender: Any?) {}
  @objc func orderFrontStandardAboutPanel(_ sender: Any?) {}
  @objc func checkForUpdates(_ sender: Any?) {}
  @objc func showSettings(_ sender: Any?) {}
  @objc func importFromArc(_ sender: Any?) {}
  @objc func showArchive(_ sender: Any?) {}
  @objc func showLibrary(_ sender: Any?) {}
  @objc func clearArchive(_ sender: Any?) {}
  @objc func showWelcome(_ sender: Any?) {}
  @objc func quit(_ sender: Any?) { quits += 1 }
  private(set) var quits = 0
  let undoRouter = ReopenUndoRouter()
  let reopenRouter = ReopenClosedRouter(windows: { nil })
}

/// The real Window menu takes the commands object as its delegate (the Little Arkt section, #356).
extension AppCommands: NSMenuDelegate {}
