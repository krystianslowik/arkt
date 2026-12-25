import EngineAPI
import Foundation

/// Where downloads go (BH-182): ask for each file, or save straight to a folder. A nil folder is the engine's default
/// (Downloads).
public struct DownloadLocationSetting: Equatable, Sendable {
  public var asksWhereToSave: Bool
  public var folder: URL?

  public init(asksWhereToSave: Bool = false, folder: URL? = nil) {
    self.asksWhereToSave = asksWhereToSave
    self.folder = folder
  }

  /// The engine's preference for this setting.
  public func preference(defaultFolder: URL) -> DownloadSavePreference {
    asksWhereToSave ? .ask : .folder(folder ?? defaultFolder)
  }

  /// "Downloads", "Desktop" or the folder's own name: what the Library footer and the Settings pop-up call the place.
  public func placeName(defaultFolder: URL) -> String {
    asksWhereToSave ? "Ask Where to Save" : (folder ?? defaultFolder).lastPathComponent
  }
}

/// The sections of the Library window's rail (KB-065, #1199, #635, #645): Archive, Downloads, History,
/// Spaces and Boosts.
public enum LibrarySection: String, CaseIterable, Sendable {
  case archive, downloads, history, spaces, boosts

  public var title: String {
    switch self {
    case .archive: "Archive"
    case .downloads: "Downloads"
    case .history: "History"
    case .spaces: "Spaces"
    case .boosts: "Boosts"
    }
  }

  public var symbolName: String {
    switch self {
    case .archive: "archivebox"
    case .downloads: "arrow.down.to.line"
    case .history: "clock.arrow.circlepath"
    case .spaces: "rectangle.split.3x1"
    case .boosts: "paintbrush"
    }
  }
}
