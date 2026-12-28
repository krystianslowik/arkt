import EngineAPI
import Foundation

// Rule 45 (#117): what a page uses and plays.
extension EngineContract {
  public static func mediaUseIsReportedOnce(_ h: EngineHarness) async throws {
    let use = try driver(h.useMedia, "useMedia")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Call"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    try require(engine.snapshot(of: id)?.mediaUse == [], "a new page must use nothing")
    for step in [TabMediaUse.microphone, .microphone, []] {
      try await use(engine, id, step)
      try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.mediaUse == step }
    }
    let reports = recorder.events(for: id).filter { if case .mediaUseChanged = $0 { true } else { false } }
    try require(reports == [.mediaUseChanged(id, .microphone), .mediaUseChanged(id, [])],
                "each change must be reported once: \(reports)")
  }

  public static func aNewDocumentUsesAndPlaysNothing(_ h: EngineHarness) async throws {
    let use = try driver(h.useMedia, "useMedia")
    let play = try driver(h.playVideo, "playVideo")
    let engine = h.makeEngine()
    let id = engine.createTab(url: try h.pageURL("Call"))
    try await h.settle(engine, id)
    try await use(engine, id, .microphone)
    try await play(engine, id)
    try await waitUntil(timeout: .seconds(10)) {
      engine.snapshot(of: id).map { $0.mediaUse == .microphone && $0.playback.state == .playing } ?? false
    }
    engine.navigate(id, to: try h.pageURL("Next"))
    try await h.settle(engine, id)
    try await waitUntil(timeout: .seconds(10)) {
      engine.snapshot(of: id).map { $0.mediaUse.isEmpty && $0.playback.state == .none } ?? false
    }

    let crash = try driver(h.crashTab, "crashTab")
    try await use(engine, id, .camera)
    try await play(engine, id)
    try await waitUntil(timeout: .seconds(10)) {
      engine.snapshot(of: id).map { $0.mediaUse == .camera && $0.playback.state == .playing } ?? false
    }
    try await crash(engine, id)
    try await waitUntil(timeout: .seconds(10)) {
      engine.snapshot(of: id).map { $0.crash != nil && $0.mediaUse.isEmpty && $0.playback == .none } ?? false
    }
  }

  public static func playerFollowsItsCommands(_ h: EngineHarness) async throws {
    let play = try driver(h.playVideo, "playVideo")
    let engine = h.makeEngine()
    guard let media = engine.media else { throw ContractNotApplicable(driver: "media") }
    let id = engine.createTab(url: try h.pageURL("Video"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    media.setPlaying(id, true)
    media.setPictureInPicture(id, true)
    try await Task.sleep(for: .milliseconds(100))
    try require(engine.snapshot(of: id)?.playback == TabPlayback.none, "a page without a player must ignore commands")
    try await play(engine, id)
    func reach(_ state: TabPlayback.State, _ window: TabPlayback.PictureInPicture) async throws {
      let expected = TabPlayback(state: state, pictureInPicture: window)
      try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.playback == expected }
      try require(recorder.events(for: id).contains(.playbackChanged(id, expected)), "not reported: \(expected)")
    }
    try await reach(.playing, .available)
    media.setPlaying(id, false)
    try await reach(.paused, .available)
    media.setPlaying(id, true)
    try await reach(.playing, .available)
    engine.setMuted(id, muted: true)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.isMuted == true }
    try await Task.sleep(for: .milliseconds(100))
    try require(engine.snapshot(of: id)?.playback.state == .playing, "a muted page still plays")
    media.setPlaying(id, false)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.playback.state == .paused }
    media.setPlaying(id, true)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.playback.state == .playing }
    engine.setMuted(id, muted: false)
    try await reach(.playing, .available)
    media.setPictureInPicture(id, true)
    try await reach(.playing, .active)
    media.setPictureInPicture(id, false)
    try await waitUntil(timeout: .seconds(10)) { engine.snapshot(of: id)?.playback.pictureInPicture == .available }
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }
}
