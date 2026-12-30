import Foundation

/// Where this copy of Arkt lives, and whether an update can replace it there.
public struct UpdateSite: Sendable {
  private let bundle: URL
  /// Of the whole app; the installer keeps the old and the new one side by side for a moment.
  private let appBytes: Int64

  /// Walks the app's files, off the main actor.
  @concurrent
  public static func measure(_ bundle: URL) async -> UpdateSite {
    UpdateSite(bundle: bundle, appBytes: size(of: bundle))
  }

  private static func size(of folder: URL) -> Int64 {
    let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
    guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
    var bytes: Int64 = 0
    for case let file as URL in files {
      bytes += Int64((try? file.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
    }
    return bytes
  }

  /// A disk image, another read-only disk, or the hidden copy macOS runs of a download that was never moved.
  public var isMisplaced: Bool {
    let isReadOnly = (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly
    return Self.isMisplaced(path: bundle.path, isReadOnly: isReadOnly ?? false)
  }

  static func isMisplaced(path: String, isReadOnly: Bool) -> Bool {
    isReadOnly || path.contains("/AppTranslocation/")
  }

  /// Without an administrator's password. The installer looks again and more closely.
  public var isReplaceable: Bool {
    let files = FileManager.default
    return files.isWritableFile(atPath: bundle.path)
      && files.isWritableFile(atPath: bundle.deletingLastPathComponent().path)
  }

  /// The bytes that are missing to download and install an archive; 0: enough.
  public func missingSpace(archiveBytes: Int64) -> Int64 {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    let free = [bundle, caches].compactMap(\.self).compactMap { folder in
      (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
        .volumeAvailableCapacityForImportantUsage
    }
    return Self.missingSpace(archiveBytes: archiveBytes, appBytes: appBytes, free: free)
  }

  /// The archive, one and a half times the app, and 1 GB left over. A disk that does not say is not in the way.
  static func missingSpace(archiveBytes: Int64, appBytes: Int64, free: [Int64]) -> Int64 {
    guard let least = free.min() else { return 0 }
    return max(0, archiveBytes + appBytes * 3 / 2 + 1_000_000_000 - least)
  }
}
