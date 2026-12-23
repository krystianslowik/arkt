import AppKit

/// A favicon cache that never drops an image, for tests that expect a cached one back. `NSCache` keeps nothing while
/// the system is under memory pressure: it also refuses new entries, so such a test failed on a busy machine (#979).
/// The main actor is its only user; the lock is there because NSCache is thread-safe.
final class KeepingImageCache: NSCache<NSData, NSImage>, @unchecked Sendable {
  private let lock = NSLock()
  private var images: [NSData: NSImage] = [:]

  override func object(forKey key: NSData) -> NSImage? { lock.withLock { images[key] } }

  override func setObject(_ obj: NSImage, forKey key: NSData) { lock.withLock { images[key] = obj } }

  override func setObject(_ obj: NSImage, forKey key: NSData, cost g: Int) { setObject(obj, forKey: key) }
}
