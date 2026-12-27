import EngineAPI

// Media (#117): what a page uses and plays. The page's own side is a test driver; the commands follow `EngineMedia`.
extension InMemoryEngine: EngineMedia {
  public var media: (any EngineMedia)? { offersMedia ? self : nil }

  public func setPlaying(_ id: TabID, _ isPlaying: Bool) {
    guard var playback = snapshots[id]?.playback, playback.state != .none else { return }
    playback.state = isPlaying ? .playing : .paused
    setPlayback(id, playback)
  }

  public func setPictureInPicture(_ id: TabID, _ isActive: Bool) {
    guard var playback = snapshots[id]?.playback, playback.pictureInPicture != .unavailable else { return }
    playback.pictureInPicture = isActive ? .active : .available
    setPlayback(id, playback)
  }

  // MARK: Test drivers

  /// Test hook: the page uses exactly `use` now.
  public func setMediaUse(_ id: TabID, _ use: TabMediaUse) {
    guard let current = snapshots[id], current.mediaUse != use else { return }
    snapshots[id]?.mediaUse = use
    hub.emit(.mediaUseChanged(id, use))
  }

  /// Test hook, and the commands' common path: the page's player is in this state now.
  public func setPlayback(_ id: TabID, _ playback: TabPlayback) {
    guard let current = snapshots[id], current.playback != playback else { return }
    snapshots[id]?.playback = playback
    hub.emit(.playbackChanged(id, playback))
  }

  /// A new document and a crashed page use and play nothing.
  func endMedia(_ id: TabID) {
    setMediaUse(id, [])
    setPlayback(id, .none)
  }
}
