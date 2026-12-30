import Foundation
import Testing

/// No test opens a settings suite: each one leaves a file in ~/Library/Preferences for good, because
/// `removePersistentDomain` empties the file and does not delete it. Tests use `MemoryDefaults`.
struct TestDefaultsLintTests {
  /// app/, derived from this file's location: app/ArktShell/ShellKit/Tests/IsolationTests/TestDefaultsLintTests.swift
  static let app = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  static let scanned = ["ArktCore/Tests", "ArktCore/Sources/CoreTestSupport", "ArktShell/ShellKit/Tests",
                        "ArktShell/ShellKit/Sources/EngineAPITestSupport", "ArktShell/UITests"]
  /// This file's samples, and the UI tests' sandbox, which clears the suite that the app under test wrote.
  static let exempt = ["TestDefaultsLintTests.swift", "Sandbox.swift"]

  static let pattern = #"\b(UserDefaults|init)\s*\(\s*suiteName\s*:(?!\s*nil\b)"#
    + #"|\.(removePersistentDomain|setPersistentDomain|addSuite)\s*\(|\bCFPreferencesSet\w+"#

  static func opensASuite(_ source: String) -> Bool {
    source.range(of: pattern, options: .regularExpression) != nil
  }

  @Test func theMatcherKnowsEveryForm() {
    for sample in ["UserDefaults(suiteName: name)", "UserDefaults.init(suiteName: name)!",
                   "UserDefaults(\n  suiteName: name)",
                   "let d: UserDefaults? = .init(suiteName: name)",
                   "UserDefaults().removePersistentDomain(forName: name)",
                   "defaults.setPersistentDomain([:], forName: name)", "defaults.addSuite(named: name)",
                   "CFPreferencesSetAppValue(key, value, name)"] {
      #expect(Self.opensASuite(sample), "should match: \(sample)")
    }
    for sample in ["MemoryDefaults()", "UserDefaults.standard.string(forKey: key)",
                   "func suiteNameIsReadWhenSet() {",
                   "super.init(suiteName: nil)!", "defaults.persistentDomain(forName: name)"] {
      #expect(!Self.opensASuite(sample), "should not match: \(sample)")
    }
  }

  @Test func noTestOpensASuite() throws {
    var read = 0
    for folder in Self.scanned {
      let files = try #require(FileManager.default.enumerator(at: Self.app.appending(path: folder),
                                                              includingPropertiesForKeys: nil))
      for case let file as URL in files
      where file.pathExtension == "swift" && !Self.exempt.contains(file.lastPathComponent) {
        read += 1
        #expect(!Self.opensASuite(try String(contentsOf: file, encoding: .utf8)),
                "\(folder)/\(file.lastPathComponent): use MemoryDefaults(), a suite leaves a file behind")
      }
    }
    #expect(read > 300, "the folders are read")
  }
}
