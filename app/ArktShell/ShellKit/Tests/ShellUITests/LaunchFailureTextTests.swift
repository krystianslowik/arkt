import Foundation
import ShellUI
import Testing

// `LaunchFailureText` is the app target's file (`App/LaunchFailureText.swift`), compiled here through the symlink next
// to this file: the app has no test target.

/// What a failed launch asks, and when the app may start over (#1007).
@MainActor
struct LaunchFailureTextTests {
  private static func ask(isNewerSchema: Bool, answer: DialogContent.Answer) -> (shown: [DialogContent], retries: Bool) {
    var shown: [DialogContent] = []
    let text = LaunchFailureText(isNewerSchema: isNewerSchema, errorCode: "SQLiteError 11", dataFolder: nil)
    let retries = text.asksToRetry { content in
      shown.append(content)
      return answer
    }
    return (shown, retries)
  }

  /// The alert is shown once. Its only button, Quit, is the primary one, so `.primary` must not mean Try Again here.
  @Test(arguments: [DialogContent.Answer.primary, .cancel])
  func newerDataShowsItsAlertAndNeverRetries(answer: DialogContent.Answer) {
    let (shown, retries) = Self.ask(isNewerSchema: true, answer: answer)
    #expect(shown == [.newerSchema])
    #expect(!retries)
  }

  @Test(arguments: [DialogContent.Answer.primary, .cancel])
  func otherFailuresRetryOnlyOnTryAgain(answer: DialogContent.Answer) {
    let (shown, retries) = Self.ask(isNewerSchema: false, answer: answer)
    #expect(shown == [.launchFailure(errorCode: "SQLiteError 11")])
    #expect(retries == (answer == .primary))
  }
}
