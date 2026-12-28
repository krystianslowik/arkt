import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// Which pages the media tray lists, in which order, and how many rows it draws (#117, BH-184).
@Suite struct MediaTrayRuleTests {
  private let a = TabID(), b = TabID(), c = TabID()

  private func page(_ tab: TabID, shown: Bool = false, use: TabMediaUse = [], _ state: TabPlayback.State = .none)
    -> MediaTray.Page { MediaTray.Page(tab: tab, isShown: shown, use: use, state: state) }

  @Test func aPageHasARowWhileItPlaysOutOfSight() {
    var tray = MediaTray()
    #expect(tray.update([page(a, shown: true, .playing)]) == [])
    #expect(tray.update([page(a, .playing)]) == [a])
    #expect(tray.update([page(a, .paused)]) == [a], "it can go on from the tray")
    #expect(tray.update([page(a, shown: true, .paused)]) == [])
    #expect(tray.update([page(a, .paused)]) == [], "paused in sight, so nothing plays out of sight")
  }

  @Test func aPageThatEndedOrClosedHasNoRow() {
    var tray = MediaTray()
    #expect(tray.update([page(a, .playing), page(b, .playing)]) == [a, b])
    #expect(tray.update([page(a, .none), page(b, .playing)]) == [b])
    #expect(tray.update([page(a, .paused)]) == [], "a new player that never played here; the other page closed")
  }

  @Test func aPageWithoutATitleGoesByItsAddress() throws {
    let url = try #require(URL(string: "https://example.com/call"))
    #expect(MediaTrayRowContent.shownTitle("Call", at: url) == "Call")
    #expect(MediaTrayRowContent.shownTitle("", at: url) == "example.com")
    #expect(MediaTrayRowContent.shownTitle("", at: nil) == "Untitled")
  }

  @Test func recordingComesFirstThenTheOrderOfAppearance() {
    var tray = MediaTray()
    #expect(tray.update([page(a, .playing)]) == [a])
    #expect(tray.update([page(b, .playing), page(a, .playing), page(c, use: .microphone)]) == [c, a, b])
    #expect(tray.update([page(b, .playing), page(a, .playing)]) == [a, b])
  }

  /// A call whose player was only ever paused leaves with the microphone.
  @Test func aPausedPlayerAloneKeepsNoRowAfterACall() {
    var tray = MediaTray()
    #expect(tray.update([page(a, use: .microphone, .paused)]) == [a])
    #expect(tray.update([page(a, .paused)]) == [])
  }

  @Test func upToThreeRowsThenTwoAndTheRest() {
    let room: CGFloat = 500
    #expect(MediaTrayLayout(count: 0, expanded: false, room: room).height == 0)
    #expect(MediaTrayLayout(count: 1, expanded: false, room: room).height == 34)
    let three = MediaTrayLayout(count: 3, expanded: false, room: room)
    #expect(three.pages == 3 && three.more == nil && three.height == 102)
    let five = MediaTrayLayout(count: 5, expanded: false, room: room)
    #expect(five.pages == 2 && five.more == 3 && five.height == 102)
    let all = MediaTrayLayout(count: 5, expanded: true, room: room)
    #expect(all.pages == 5 && all.visiblePages == 5 && all.more == nil && all.height == 204)
  }

  @Test func aShortSidebarKeepsItsTabRows() {
    let small = MediaTrayLayout(count: 3, expanded: false, room: 220)
    #expect(small.pages == 1 && small.more == 2 && small.height == 68)
    let expanded = MediaTrayLayout(count: 40, expanded: true, room: 220)
    #expect(expanded.pages == 40 && expanded.visiblePages == 2, "the rest scroll")
    #expect(MediaTrayLayout(count: 2, expanded: true, room: 220).isExpanded == false, "all fit without it")
    #expect(MediaTrayLayout(count: 5, expanded: true, room: 0).visiblePages >= 1)
  }
}
