import AppKit
import ShellUI

/// What the launch-failure alert says and what its answer means; plain values, so the alert can be built in a run-loop
/// callout. The shared Arkt alert (alerts design 3.3, 3.4): the plain app icon, Try Again (Return), Quit and Show Data
/// Folder; a newer schema offers Quit only. ShellKit's `ShellUITests` compile this file through a symlink and test it
/// (the app target has no test target), so it does not import `Persistence`.
struct LaunchFailureText: Sendable {
  let content: DialogContent
  let canRetry: Bool
  let dataFolder: URL?

  init(isNewerSchema: Bool, errorCode: String, dataFolder: URL?) {
    self.dataFolder = dataFolder
    content = isNewerSchema ? .newerSchema : .launchFailure(errorCode: errorCode)
    canRetry = !isNewerSchema
  }

  /// Shows the content with `present`, always, and reads its answer; true for Try Again. The newer schema's Quit is
  /// its primary button, so the answer alone does not mean a retry.
  @MainActor
  func asksToRetry(present: @MainActor (DialogContent) -> DialogContent.Answer) -> Bool {
    present(content) == .primary && canRetry
  }

  /// Runs the alert modally; true for Try Again. Show Data Folder reveals the folder and leaves the alert up.
  @MainActor
  func runAlert() -> Bool {
    asksToRetry { content in
      let alert = DialogAlert(content: content)
      alert.onFooterLink = { [dataFolder] in
        guard let dataFolder else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dataFolder])
      }
      return alert.runModal()
    }
  }
}
