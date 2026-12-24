import CoreTestSupport
import Persistence
import SidebarModel
import Testing

/// The app never passes a `sleep`, most tests always do, so nothing here ran the default one until it crashed (#1121).
@MainActor
struct DefaultSleepTests {
  @Test func theAutosaverFlushesAgainAndAgain() async {
    let store = RecordingStore()
    let saver = SidebarAutosaver(store: store, flushTimeout: .seconds(60))
    let sidebars = (0..<100).map { TestSidebars.make("\($0)") }
    for sidebar in sidebars {
      saver.scheduleSave(sidebar)
      #expect(await saver.flush())
    }
    #expect(store.saved == sidebars)
  }
}
