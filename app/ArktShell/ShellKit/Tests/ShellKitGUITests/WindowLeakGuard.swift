import AppKit
import EngineAPITestSupport
import XCTest
@testable import ShellUI

/// Fails a GUI test run when a test class finishes with windows it opened still alive (#805).
///
/// XCTest keeps every test case object until the whole run ends. A class that stores its window controller in an
/// instance property and only calls `close()` in `tearDown` keeps one hidden window, with its whole view tree, per
/// test. In a long GUI batch those windows pile up (the pacing batch of #671 reached 101 windows and 27,653 views),
/// and every later test runs in that heavier process. Close the windows and clear the properties that hold them in
/// `tearDown`.
///
/// The guard compares `NSApp.windows` when a class starts with the list when it finishes. A finished class's run takes
/// no more issues, so the failure is recorded on the next test that starts (the next class's first test, or
/// `ZzzWindowLeakGuardEndTests` after the last class) and names the class that leaked. `AAWindowLeakGuardTests`
/// installs it and runs first. A full GUI run (`--filter ShellKitGUITests`) selects both; a filter that leaves out
/// `AAWindowLeakGuardTests` runs unguarded.
@MainActor
final class WindowLeakGuard {
  /// Windows the system opens on its own (the text input window); never a test's leak.
  static let systemWindowTypes: Set<String> = ["TUINSWindow"]

  /// `SPRoundedWindow` is a class of macOS's SafariPlatformSupport. One was left hidden after tests with password
  /// fields (#122). Only that class and only while hidden: a class of ours has its module in `className`.
  static func isHiddenPasswordWindow(className: String, isVisible: Bool) -> Bool {
    className == "SPRoundedWindow" && !isVisible
  }

  /// Test classes whose windows outlive the test although `tearDown` closes them and clears its properties: something
  /// outside the test still holds them. Each entry names the issue that tracks its fix. Keep it short.
  static let knownLeakyClasses: [String: Int] = [:]

  private let record: (String) -> Void
  private let printsLeaks: Bool
  private let allowlist: [String: Int]
  private var openAtStart: [String: Set<ObjectIdentifier>] = [:]

  /// `record` receives the failure message for a class that left windows open. `printsLeaks` prints a
  /// `window.leak class=... windows=N kinds=[...]` line for every leak, allowed classes included. `allowlist` names
  /// the classes whose leaks are reported but do not fail, each with its tracking issue.
  init(printsLeaks: Bool = false, allowlist: [String: Int] = WindowLeakGuard.knownLeakyClasses,
       record: @escaping (String) -> Void) {
    self.printsLeaks = printsLeaks
    self.allowlist = allowlist
    self.record = record
  }

  func classWillStart(_ name: String, windows: [NSWindow] = NSApp?.windows ?? []) {
    openAtStart[name] = Set(windows.map(ObjectIdentifier.init))
  }

  func classDidFinish(_ name: String, windows: [NSWindow] = NSApp?.windows ?? []) {
    // A class whose start the guard did not see (it ran before the guard was installed) is not judged.
    guard let before = openAtStart.removeValue(forKey: name) else { return }
    let left = Self.leftOpen(before: before, after: windows)
    guard !left.isEmpty else {
      if printsLeaks, let issue = allowlist[name] {
        print("window.leak allowlisted class=\(name) left no windows this run; remove it from knownLeakyClasses (#\(issue))")
      }
      return
    }
    if printsLeaks { print("window.leak class=\(name) windows=\(left.count) kinds=[\(Self.kinds(left))]") }
    guard allowlist[name] == nil else { return }
    record("\(name) left \(left.count) window(s) open after its last test: \(Self.kinds(left)). "
      + "Close them and clear the properties that hold them in tearDown (#805).")
  }

  /// The windows in `after` that were not open in `before`, except windows the system owns.
  static func leftOpen(before: Set<ObjectIdentifier>, after: [NSWindow]) -> [NSWindow] {
    after.filter {
      !before.contains(ObjectIdentifier($0)) && !systemWindowTypes.contains("\(type(of: $0))")
        && !isHiddenPasswordWindow(className: $0.className, isVisible: $0.isVisible)
    }
  }

  /// `NSWindow(hidden)x2,NSWindowx1`: windows counted by class and visibility, sorted.
  static func kinds(_ windows: [NSWindow]) -> String {
    var counts: [String: Int] = [:]
    for window in windows { counts["\(type(of: window))\(window.isVisible ? "" : "(hidden)")", default: 0] += 1 }
    return counts.sorted { $0.key < $1.key }.map { "\($0.key)x\($0.value)" }.joined(separator: ",")
  }
}

/// Runs `open`, which opens and closes a menu for real, and returns once every window that came with it is gone
/// (#1143, #1162): AppKit autoreleases a menu's windows, and now and then its own work on the main thread holds them for
/// a few more turns. Without this the leak guard can count them. Not for an `async` test, which would keep that work
/// from running (#873).
@MainActor
func untilMenuWindowsGo<Result>(file: StaticString = #filePath, line: UInt = #line,
                                _ open: () throws -> Result) rethrows -> Result {
  let before = autoreleasepool { Set(NSApp.windows.map(ObjectIdentifier.init)) }
  let result = try autoreleasepool { try open() }
  waitUntil("the menu's windows to go", file: file, line: line) {
    autoreleasepool { WindowLeakGuard.leftOpen(before: before, after: NSApp.windows).isEmpty }
  }
  return result
}

/// Feeds each test class's suite to the guard and records its failures on the next test that starts. XCTest calls
/// observers on the main thread.
@MainActor
final class WindowLeakObserver: NSObject, @preconcurrency XCTestObservation {
  private static var installed = false
  private var pending: [String] = []
  private lazy var leakGuard = WindowLeakGuard(printsLeaks: true) { [unowned self] in pending.append($0) }

  /// Adds the observer once per process.
  static func install() {
    guard !installed else { return }
    installed = true
    XCTestObservationCenter.shared.addTestObserver(WindowLeakObserver())
  }

  static var isInstalled: Bool { installed }

  func testSuiteWillStart(_ testSuite: XCTestSuite) {
    if let name = Self.className(of: testSuite) { leakGuard.classWillStart(name) }
  }

  func testSuiteDidFinish(_ testSuite: XCTestSuite) {
    if let name = Self.className(of: testSuite) { leakGuard.classDidFinish(name) }
  }

  /// A leak that no later test could take (a filter without `ZzzWindowLeakGuardEndTests`) is printed, not lost.
  func testBundleDidFinish(_ testBundle: Bundle) {
    for message in pending { print("window.leak unrecorded (no test ran after the class): \(message)") }
    pending.removeAll()
  }

  func testCaseWillStart(_ testCase: XCTestCase) {
    let messages = pending
    pending.removeAll()
    for message in messages { testCase.record(XCTIssue(type: .assertionFailure, compactDescription: message)) }
  }

  /// The test class name when `suite` holds the tests of one class (`SpacePagerTests`), else nil.
  private static func className(of suite: XCTestSuite) -> String? {
    guard let first = suite.tests.first as? XCTestCase,
          suite.tests.allSatisfy({ type(of: $0) == type(of: first) }) else { return nil }
    return String(describing: type(of: first))
  }
}

extension ShellWindowSet {
  /// Closes the set's windows and, on an `InMemoryEngine`, its engine windows. The engine keeps each window's host and
  /// the host keeps the engine, so without the engine-side close the windows outlive the test (#805).
  func closeAllForTesting() {
    if let engine = engine as? InMemoryEngine {
      for id in engine.windowIDs { engine.closeWindow(id) }
    }
    for little in littleArkts { little.window.close() }
    for controller in controllers { controller.close() }
  }
}
