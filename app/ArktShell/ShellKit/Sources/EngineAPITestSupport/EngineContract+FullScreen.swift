import EngineAPI
import Foundation

// MARK: - Rule 33 (#613, #626): full screen

extension EngineContract {
  public static func fullScreenIsReportedAndLeftOnce(_ h: EngineHarness) async throws {
    let engine = h.makeEngine()
    guard let fullScreen = engine.fullScreen else { throw ContractNotApplicable(driver: "fullScreen") }
    guard let enterFullScreen = h.enterFullScreen else { throw ContractNotApplicable(driver: "enterFullScreen") }
    let window = engine.createWindow(host: h.makeWindowHost())
    let other = engine.createWindow(host: h.makeWindowHost())
    let url = try h.pageURL("FullScreen")
    let id = engine.createTab(url: url, in: window)
    try await h.settle(engine, id)

    let recorder = EventRecorder(engine)
    let reported = { (window: EngineWindowID) in
      recorder.windowEvents.compactMap { event -> ExclusiveAccess?? in
        if case .exclusiveAccessChanged(window, let access) = event { .some(access) } else { nil }
      }
    }
    let ends = { reported(window).filter { $0 == nil }.count }
    try await enterFullScreen(engine, id)
    try await wait("the page's full screen") { reported(window).contains { $0?.kind == .page } }
    let access = try requireValue(reported(window).last { $0?.kind == .page } ?? nil, "the page's access")
    try require(access.tab == id, "the access names the tab that asked, got \(String(describing: access.tab))")
    try require(access.host == url.host(), "the access names the site, got \(String(describing: access.host))")
    try require(ends() == 0, "nothing ended yet: \(reported(window))")

    // The shell calls it from a key monitor, before the page gets that key: leaving inside the call would send the key
    // to a window that is out already.
    fullScreen.exitFullScreen(in: window)
    try require(ends() == 0, "the call returns before anything is left")
    try await wait("the end of the full screen") { reported(window).last == .some(nil) }

    // Out of full screen, or in a window the engine does not have, there is nothing to leave.
    let changes = {
      recorder.windowEvents.filter { if case .exclusiveAccessChanged = $0 { true } else { false } }
    }
    let mark = changes().count
    fullScreen.exitFullScreen(in: window)
    fullScreen.exitFullScreen(in: other)
    fullScreen.exitFullScreen(in: EngineWindowID())
    try await Task.sleep(for: .milliseconds(50))
    try require(changes().count == mark,
                "a window that is not in full screen reports nothing: \(changes().dropFirst(mark))")
    try require(reported(other).isEmpty, "another window's access did not change")
  }
}
