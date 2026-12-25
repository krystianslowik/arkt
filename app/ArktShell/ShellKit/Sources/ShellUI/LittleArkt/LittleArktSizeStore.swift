import CoreGraphics
import Foundation

/// The last size the user gave a Little Arkt window (BH-142, #353), kept across launches: new windows open at it.
/// Window state, like `SidebarWindowStateStore`, so Reset all settings leaves it alone. The stored size is never below
/// the minimum when it is read; `LittleArktLayout.placement` fits it to the display.
@MainActor
public final class LittleArktSizeStore {
  public static let widthDefaultsKey = "littleArktWindowWidth"
  public static let heightDefaultsKey = "littleArktWindowHeight"

  private let defaults: UserDefaults?

  /// Reads and writes `defaults`.
  public init(defaults: UserDefaults) { self.defaults = defaults }
  private init(store: UserDefaults?) { self.defaults = store }

  /// Never touches user defaults (tests and the smoke).
  public static func ephemeral() -> LittleArktSizeStore { LittleArktSizeStore(store: nil) }

  /// The stored size; nil when the user never resized a window, or the values are not a size.
  public func load() -> CGSize? {
    guard let defaults, let width = defaults.object(forKey: Self.widthDefaultsKey) as? Double,
          let height = defaults.object(forKey: Self.heightDefaultsKey) as? Double,
          width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
    let minimum = LittleArktLayout.minimumSize
    return CGSize(width: max(width, minimum.width), height: max(height, minimum.height))
  }

  public func save(_ size: CGSize) {
    defaults?.set(Double(size.width), forKey: Self.widthDefaultsKey)
    defaults?.set(Double(size.height), forKey: Self.heightDefaultsKey)
  }
}
