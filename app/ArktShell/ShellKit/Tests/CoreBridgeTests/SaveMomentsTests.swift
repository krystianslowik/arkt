import AppKit
import Testing
@testable import CoreBridge

@MainActor
struct SaveMomentsTests {
  @Test func savesInTheBackgroundAndBeforeSleepUntilItGoes() {
    let (app, workspace) = (NotificationCenter(), NotificationCenter())
    var calls: [String] = []
    var moments: SaveMoments? = SaveMoments(
      app: app, workspace: workspace, onBackground: { calls.append("background") }, onSleep: { calls.append("sleep") })
    app.post(name: NSApplication.didResignActiveNotification, object: nil)
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    #expect(calls == ["background", "sleep"])
    withExtendedLifetime(moments) {}
    moments = nil
    app.post(name: NSApplication.didResignActiveNotification, object: nil)
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    #expect(calls.count == 2)
  }
}
