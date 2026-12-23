import AppKit
import QuartzCore

/// The display links that move something on the main thread right now, anywhere in the app. Work that can wait for a
/// quiet moment asks `isRunning` first (#1027). The links are held weakly: one that is invalidated and let go leaves by
/// itself, so an animation that ends in an unusual way cannot leave the app looking busy.
///
/// Every display link that moves something is tracked. Not tracked: the command bar's and the tab switcher's, which
/// end with the first frame that shows the panel, and the frame pacer's, which only measures a motion tracked here.
@MainActor
public enum MainThreadMotion {
  /// Each link and the time it was tracked from.
  private static let links = NSMapTable<CADisplayLink, NSNumber>.weakToStrongObjects()
  /// A link without a frame for this long moves nothing: its window is closed, covered or on a sleeping display. Such a
  /// link need not be paused, and would otherwise count for as long as it lives.
  static let silence: CFTimeInterval = 1

  public static func track(_ link: CADisplayLink) {
    links.setObject(NSNumber(value: CACurrentMediaTime()), forKey: link)
  }

  public static var isRunning: Bool { isRunning(at: CACurrentMediaTime()) }

  static func isRunning(at now: CFTimeInterval) -> Bool {
    links.keyEnumerator().allObjects.contains { key in
      guard let link = key as? CADisplayLink, !link.isPaused else { return false }
      return now - max(link.timestamp, links.object(forKey: link)?.doubleValue ?? 0) < silence
    }
  }
}
