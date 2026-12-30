import Foundation
import ShellUI

/// The updater of this build (#126), or none: only Distribution links Sparkle, and only a build with a public key and
/// a feed address offers updates. Any other makes no request and shows no menu item and no Settings group.
@MainActor
enum AppUpdates {
  #if ARKT_CHROMIUM_ENGINE && !ARKT_TEST_SWITCHES
  /// The build writes these keys together, or none of them (project.yml).
  static let isOffered = ["SUFeedURL", "SUPublicEDKey"].allSatisfy {
    (Bundle.main.object(forInfoDictionaryKey: $0) as? String)?.isEmpty == false
  }

  static func make() -> UpdateCenter? {
    guard isOffered else { return nil }
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    return UpdateCenter(driver: SparkleUpdateDriver(), site: UpdateSite(Bundle.main.bundleURL), version: version,
                        build: build, defaults: AppEnvironment.userDefaults)
  }
  #else
  static let isOffered = false
  static func make() -> UpdateCenter? { nil }
  #endif
}
