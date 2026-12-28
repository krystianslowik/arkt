import ArcImport
import Foundation

/// The core's rule for user names and passwords in addresses, for the shell UI, which sees no core module. The rule is
/// `URL.withoutUserAndPassword` of `SidebarModel`, which comes with `ArcImport`.
public enum AddressLogin {
  /// `url` without them; nil when the rest is no address.
  public static func removed(from url: URL) -> URL? { url.withoutUserAndPassword }
}
