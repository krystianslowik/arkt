import Foundation
import Testing

/// No function has an async closure literal in a default argument (#1121). Swift compiles such a closure into the
/// library and into every file that leaves the argument out. The copies can need frames of different sizes, and the
/// linker can take the code from one and the size from another (swiftlang/swift#92017), so the closure writes past its
/// frame. That is the likely cause of the crash in #1121. An optional parameter with the closure in the body has one
/// copy: `sleep ?? { ... }`.
struct DefaultArgumentTests {
  /// app/, derived from app/ArktShell/ShellKit/Tests/IsolationTests/DefaultArgumentTests.swift
  private static let app = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  /// Names of the closure types in `source` that are async, such as `ToastSleep`.
  private static func asyncTypes(in source: String) -> Set<String> {
    Set(source.matches(of: #/typealias\s+(\w+)\s*=([^=]*?)->/#).filter { $0.output.2.contains(/\basync\b/) }
      .map { String($0.output.1) })
  }

  /// The parameters of every function and initializer in `source`, each as written.
  private static func parameters(in source: String) -> [String] {
    source.matches(of: #/\b(?:func\s+[^\s(<]+|init[?!]?)\s*(?:<[^>(]*>)?\s*\(/#).flatMap { match -> [String] in
      var (parameters, depth) = ([""], 1)
      for character in source[match.range.upperBound...] {
        if "([{".contains(character) { depth += 1 }
        if ")]}".contains(character) { depth -= 1 }
        if depth == 0 { break }
        if character == ",", depth == 1 {
          parameters.append("")
        } else {
          parameters[parameters.count - 1].append(character)
        }
      }
      return parameters
    }
  }

  /// The parameters of `source` whose default has a closure literal and is async, by its type or by an `await`.
  private static func asyncDefaults(in source: String, asyncTypes: Set<String>) -> [String] {
    parameters(in: source).filter { parameter in
      guard let equals = parameter.firstIndex(of: "="), parameter[equals...].contains("{") else { return false }
      let words = parameter[..<equals].split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init)
      return words.contains("async") || !asyncTypes.isDisjoint(with: words)
        || parameter[equals...].contains(/\bawait\b/)
    }
  }

  @Test func matcherCatchesEveryForm() {
    let types = Self.asyncTypes(in: """
      public typealias Sleep = @Sendable (Duration) async throws -> Void
      typealias Now = () -> Date
      """)
    #expect(types == ["Sleep"])
    let positives = [
      "public init(sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {",
      "public init(\n  now: @escaping Now = { Date() },\n  sleep: @escaping A.Sleep = { _ in }\n) {",
      "func save(before: @escaping @MainActor () async -> Bool = { true }) {",
      "func flush<T>(_ value: T, sleep: Unknown = { await park($0) }) async {",
      "init(services: Services = .init(open: { await park($0) }), sleep: Sleep? = nil) {",
      "init(sleep: @escaping Sleep = ({ _ in })) {",
      "init?(store: [String: (Int, Int)] = [:], sleep: @escaping Sleep={ _ in }) {",
    ]
    for sample in positives {
      #expect(Self.asyncDefaults(in: sample, asyncTypes: types).count == 1, "should match: \(sample)")
    }
    let negatives = [
      "init(now: @escaping Now = { Date() }, sleep: Sleep? = nil) { self.sleep = sleep ?? { await park($0) } }",
      "func run(sleep: @escaping Sleep) { let wait: Sleep = { await park($0) } }",
      "func run(sleep: @escaping Sleep, now: @escaping Now = { Date() }) async {",
    ]
    for sample in negatives {
      #expect(Self.asyncDefaults(in: sample, asyncTypes: types).isEmpty, "should not match: \(sample)")
    }
  }

  @Test func defaultClosuresAreBuiltInTheBody() throws {
    let sources = try ["ArktCore/Sources", "ArktShell/ShellKit/Sources", "ArktShell/App"].flatMap { folder in
      let root = Self.app.appending(path: folder)
      let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
      #expect(!files.isEmpty, "no sources in \(folder)")
      return try files.map { (name: $0.lastPathComponent, text: try String(contentsOf: $0, encoding: .utf8)) }
    }
    let types = sources.reduce(into: Set<String>()) { $0.formUnion(Self.asyncTypes(in: $1.text)) }
    #expect(types.contains("ToastSleep"), "the async closure types are not found")
    let found = sources.flatMap { source in
      Self.asyncDefaults(in: source.text, asyncTypes: types).map { "\(source.name): \($0)" }
    }
    #expect(found.isEmpty, "make the parameter optional and build the closure in the body")
  }
}
