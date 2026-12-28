import Foundation
import XCTest

/// Waits on accessibility state, never on time (plan, Rules: "No sleeps"). `until` looks once at the start, then is
/// an `XCTNSPredicateExpectation` evaluated by `XCTWaiter`, and fails the test with the element's description when it
/// times out. `stays` is the one fixed wait, for something that must not happen.
@MainActor
enum Waits {
  /// The default timeout in seconds before scaling.
  static let defaultTimeout: TimeInterval = 10

  /// `ARKT_UITEST_TIMEOUT_SCALE` from the runner's environment (CI passes it as
  /// `TEST_RUNNER_ARKT_UITEST_TIMEOUT_SCALE=3`); 1 when unset or not a positive number.
  static var scale: Double {
    guard let raw = ProcessInfo.processInfo.environment["ARKT_UITEST_TIMEOUT_SCALE"],
          let value = Double(raw), value > 0 else { return 1 }
    return value
  }

  static func scaled(_ timeout: TimeInterval?) -> TimeInterval {
    (timeout ?? defaultTimeout) * scale
  }

  /// The test that launched the app; set by `ArktUITestCase`.
  static weak var test: XCTestCase?

  /// Waits until `condition` holds. Returns whether it did; on timeout also records a failure naming `what`.
  ///
  /// Once the test has failed this returns false at once. With Xcode 26.6 `continueAfterFailure = false` does not stop
  /// an `async` test: its body runs on with every click ignored, and each later wait used up its timeout (#799).
  /// Asserts after that point see a stale app; only the first failure counts.
  ///
  /// The look at the start saves the second an `XCTNSPredicateExpectation` lets pass before its own first look, more
  /// than half of the suite's time (#181). So a wait that holds at once gives the app no time to do something wrong: a
  /// check that something did not happen needs `stays` before it.
  @discardableResult
  static func until(
    _ what: @autoclosure () -> String,
    timeout: TimeInterval? = nil,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @escaping @MainActor () -> Bool
  ) -> Bool {
    if let run = test?.testRun, run.totalFailureCount > 0 { return false }
    if condition() { return true }
    let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
    let limit = scaled(timeout)
    let result = XCTWaiter().wait(for: [expectation], timeout: limit)
    guard result == .completed else {
      XCTFail("timed out after \(limit) s waiting for \(what())", file: file, line: line)
      return false
    }
    return true
  }

  /// Watches that `condition` still holds after a second, for checks that something did not happen (no tab added, no
  /// second request, a control that stays disabled). An absence has no event to wait for, so an inverted expectation
  /// runs out before each of the two looks, after one second and once `duration` has passed.
  ///
  /// The looks are not inside a waiter: one whose time runs out interrupts the query it is in, which fails the test
  /// with "Failed to resolve remote element ... Interrupted by waiter" although nothing changed. Reading the labels of
  /// seven rows takes most of a second in CI.
  @discardableResult
  static func stays(
    _ what: @autoclosure () -> String,
    for duration: TimeInterval = 1.5,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @escaping @MainActor () -> Bool
  ) -> Bool {
    if let run = test?.testRun, run.totalFailureCount > 0 { return false }
    for pause in [1, duration - 1] {
      let nothing = XCTestExpectation(description: "nothing")
      nothing.isInverted = true
      _ = XCTWaiter().wait(for: [nothing], timeout: pause)
      guard condition() else {
        XCTFail("did not stay: \(what())", file: file, line: line)
        return false
      }
    }
    return true
  }
}

// MARK: - Helpers for test cases

@MainActor
extension XCTestCase {
  @discardableResult
  func waitFor(
    _ element: XCUIElement, timeout: TimeInterval? = nil, file: StaticString = #filePath, line: UInt = #line
  ) -> Bool {
    Waits.until("\(element) to exist", timeout: timeout, file: file, line: line) { element.exists }
  }

  @discardableResult
  func waitFor(
    _ element: XCUIElement, value: String, timeout: TimeInterval? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) -> Bool {
    Waits.until("\(element) value \(value)", timeout: timeout, file: file, line: line) {
      element.exists && (element.value as? String) == value
    }
  }

  @discardableResult
  func waitFor(
    _ element: XCUIElement, label: String, timeout: TimeInterval? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) -> Bool {
    Waits.until("\(element) label \(label)", timeout: timeout, file: file, line: line) {
      element.exists && element.label == label
    }
  }

  @discardableResult
  func waitForEnabled(
    _ element: XCUIElement, _ enabled: Bool = true, timeout: TimeInterval? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) -> Bool {
    Waits.until("\(element) isEnabled \(enabled)", timeout: timeout, file: file, line: line) {
      element.exists && element.isEnabled == enabled
    }
  }

  /// Waits for an enabled button that shows `title`. A titled button publishes its text as the accessibility title;
  /// `label` is empty out of process unless the app sets one (#799). A timeout reports what the button showed.
  @discardableResult
  func waitForEnabled(
    _ button: XCUIElement, title: String, timeout: TimeInterval? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) -> Bool {
    var seen = "absent"
    return Waits.until("\(button) enabled with title \(title) (saw \(seen))", timeout: timeout, file: file, line: line) {
      // One read: the button can leave between separate ones, which would fail the test.
      guard button.exists, let shown = try? button.snapshot() else {
        seen = "absent"
        return false
      }
      seen = "title \"\(shown.title)\", label \"\(shown.label)\", enabled \(shown.isEnabled)"
      return shown.isEnabled && shown.title == title
    }
  }

  @discardableResult
  func waitForSelected(
    _ element: XCUIElement, _ selected: Bool = true, timeout: TimeInterval? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) -> Bool {
    Waits.until("\(element) isSelected \(selected)", timeout: timeout, file: file, line: line) {
      element.exists && element.isSelected == selected
    }
  }

  @discardableResult
  func waitUntilGone(
    _ element: XCUIElement, timeout: TimeInterval? = nil, file: StaticString = #filePath, line: UInt = #line
  ) -> Bool {
    Waits.until("\(element) to disappear", timeout: timeout, file: file, line: line) { !element.exists }
  }

  @discardableResult
  func waitFor(
    _ app: XCUIApplication, _ state: XCUIApplication.State, timeout: TimeInterval? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) -> Bool {
    Waits.until("app state \(state.rawValue)", timeout: timeout, file: file, line: line) { app.state == state }
  }
}
