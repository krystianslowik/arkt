import Foundation

/// Where this copy of Arkt lives, and whether an update can replace it there.
public struct UpdateSite: Sendable {
  private let bundle: URL

  public init(_ bundle: URL) { self.bundle = bundle }

  /// The size of the whole app: the installer keeps the old and the new one side by side for a moment. Walks its files.
  @concurrent
  func appBytes() async -> Int64 {
    let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
    guard let files = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: Array(keys)) else { return 0 }
    return Self.sum(files, keys)
  }

  private static func sum(_ files: FileManager.DirectoryEnumerator, _ keys: Set<URLResourceKey>) -> Int64 {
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

  /// The free space where Arkt is and where the download goes. macOS counts what it could clear, which takes a while.
  @concurrent
  func freeBytes() async -> [Int64] {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    return [bundle, caches].compactMap(\.self).compactMap { folder in
      (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
        .volumeAvailableCapacityForImportantUsage
    }
  }

  /// The bytes that are missing to download and install an archive; 0: enough. It takes the archive, one and a half times the app, and 1 GB left over. A disk that does not say is not in the way.
  static func missingSpace(archiveBytes: Int64, appBytes: Int64, free: [Int64]) -> Int64 {
    guard let least = free.min() else { return 0 }
    return max(0, archiveBytes + appBytes * 3 / 2 + 1_000_000_000 - least)
  }
}
