import Foundation

// Media (#117, BH-183 to BH-189): what a page uses (camera, microphone, a shared screen), what it plays, and its
// Picture in Picture window. The states are in the snapshot and start empty, so an engine that has none of this
// reports nothing and the shell shows nothing.

/// What a tab's page uses now (BH-189). A page that muted itself still uses the microphone.
public struct TabMediaUse: OptionSet, Hashable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let camera = TabMediaUse(rawValue: 1 << 0)
  public static let microphone = TabMediaUse(rawValue: 1 << 1)
  /// A screen, a window or a tab that the page records or shares.
  public static let screen = TabMediaUse(rawValue: 1 << 2)
}

/// The page's main player (BH-184): the one a media key would act on. Muting the page changes
/// nothing here. `TabSnapshot.isAudible` says whether sound comes out; this says whether there is something to
/// pause or to go on with.
public struct TabPlayback: Hashable, Sendable {
  public enum State: Hashable, Sendable {
    /// Nothing that can be paused or continued.
    case none
    case playing
    case paused
  }

  public enum PictureInPicture: Hashable, Sendable {
    /// No video that can move into its own window.
    case unavailable
    case available
    /// The video is in its own window.
    case active
  }

  public var state: State
  public var pictureInPicture: PictureInPicture

  public init(state: State = .none, pictureInPicture: PictureInPicture = .unavailable) {
    self.state = state
    self.pictureInPicture = pictureInPicture
  }

  public static let none = TabPlayback()
}

/// Commands for a page's player (contract rule 45). Each change is reported with `.playbackChanged`; a call that the
/// page's state does not allow, and one for an unknown or closed tab, does nothing.
@MainActor
public protocol EngineMedia: AnyObject {
  /// Continues (true) or pauses (false) the page's player, as a media key does.
  func setPlaying(_ id: TabID, _ isPlaying: Bool)
  /// Moves the page's video into its own window, or back into the page. Entering counts as the user's own action: a
  /// page may refuse it otherwise.
  func setPictureInPicture(_ id: TabID, _ isActive: Bool)
}

extension TabSnapshot {
  /// Whether closing the page unasked would cut off a sound, a call, a recording or a video: it plays sound (BH-076),
  /// uses the camera, the microphone or a shared screen, or has its video in its own window (#117).
  public var isPlayingOrRecording: Bool { isAudible || !mediaUse.isEmpty || playback.pictureInPicture == .active }
}

extension EngineClient {
  public var media: (any EngineMedia)? { nil }
}
