import Foundation

/// The lines of the About window, from the app's Info.plist. A line without its value is left out.
public struct AboutInfo: Equatable, Sendable {
  /// "Version 0.1.0 (2)".
  public var version: String?
  /// "Chromium 142.0.7444.0"; nil in a build without the engine.
  public var chromium: String?

  public init(infoDictionary info: [String: Any]) {
    func value(_ key: String) -> String? {
      guard let text = info[key] as? String, !text.isEmpty else { return nil }
      return text
    }
    let build = value("CFBundleVersion")
    version = value("CFBundleShortVersionString").map { "Version " + $0 + (build.map { " (\($0))" } ?? "") }
      ?? build.map { "Build " + $0 }
    chromium = value("ArktEngineFrameworkVersion").map { "Chromium " + $0 }
  }
}
