import Foundation
import Testing

/// No test opens a settings suite or writes the process's own defaults. A suite leaves a file in ~/Library/Preferences
/// for good, because `removePersistentDomain` empties the file and does not delete it. Tests use `MemoryDefaults`.
struct TestDefaultsLintTests {
  /// app/, derived from this file's location: app/ArktShell/ShellKit/Tests/IsolationTests/TestDefaultsLintTests.swift
  static let app = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  static let scanned = ["ArktCore/Tests", "ArktCore/Sources/CoreTestSupport", "ArktShell/ShellKit/Tests",
                        "ArktShell/ShellKit/Sources/EngineAPITestSupport", "ArktShell/UITests"]
  /// This file's samples, and the UI tests' sandbox, which clears the suite that the app under test wrote.
  static let exempt = ["TestDefaultsLintTests.swift", "Sandbox.swift"]

  /// The process's own defaults may be read directly, never written, kept or handed over.
  static let reads = "(object|string|bool|integer|double|float|array|stringArray|dictionary|data|url"
    + "|dictionaryRepresentation|persistentDomain)"
  static let patterns = [
    #"\b((NS)?UserDefaults|init)\s*\(\s*suiteName\s*:(?!\s*nil\b)"#,
    #"\.(removePersistentDomain|setPersistentDomain|addSuite)\s*\("#,
    #"\bCFPreferencesSet\w+"#,
    #"\b(NS)?UserDefaults\s*(\.\s*(standard|init\s*\(\s*\))|\(\s*\))(?!\w|\s*\.\s*"# + reads + #"\s*\()"#,
    #"(?i:defaults)\s*(:\s*UserDefaults\s*=|:|=)\s*\.standard\b"#,
  ]

  static func reachesTheDisk(_ source: String) -> Bool {
    patterns.contains { source.range(of: $0, options: .regularExpression) != nil }
  }

  @Test func theMatcherKnowsEveryForm() {
    for sample in ["UserDefaults(suiteName: name)", "UserDefaults.init(suiteName: name)!",
                   "UserDefaults(\n  suiteName: name)", "NSUserDefaults(suiteName: name)",
                   "let d: UserDefaults? = .init(suiteName: name)",
                   "UserDefaults().removePersistentDomain(forName: name)",
                   "defaults.setPersistentDomain([:], forName: name)", "defaults.addSuite(named: name)",
                   "CFPreferencesSetAppValue(key, value, name)", "UserDefaults.standard.set(1, forKey: key)",
                   "UserDefaults().set(1, forKey: key)", "UserDefaults.standard\n  .removeObject(forKey: key)",
                   "UserDefaults.init().set(1, forKey: key)", "UserDefaults.standard.register(defaults: [:])",
                   "private var defaults = UserDefaults.standard", "AppSettings(defaults: UserDefaults())",
                   "AppSettings(defaults: .standard)", "let defaults: UserDefaults = .standard"] {
      #expect(Self.reachesTheDisk(sample), "should match: \(sample)")
    }
    for sample in ["MemoryDefaults()", "MemoryDefaults(domain: name)", "UserDefaults.standard.string(forKey: key)",
                   "UserDefaults.standard.dictionaryRepresentation().keys", "func suiteNameIsReadWhenSet() {",
                   "super.init(suiteName: nil)!", "defaults.persistentDomain(forName: name)",
                   "defaults.set(1, forKey: key)", "FileManager.default"] {
      #expect(!Self.reachesTheDisk(sample), "should not match: \(sample)")
    }
  }

  @Test func noTestWritesRealDefaults() throws {
    var read = 0
    for folder in Self.scanned {
      let files = try #require(FileManager.default.enumerator(at: Self.app.appending(path: folder),
                                                              includingPropertiesForKeys: nil))
      for case let file as URL in files
      where file.pathExtension == "swift" && !Self.exempt.contains(file.lastPathComponent) {
        read += 1
        #expect(!Self.reachesTheDisk(try String(contentsOf: file, encoding: .utf8)),
                "\(folder)/\(file.lastPathComponent): use MemoryDefaults(), real defaults are written to a file")
      }
    }
    #expect(read > 300, "the folders are read")
  }
}
