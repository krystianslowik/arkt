import CoreGraphics
import EngineAPI
import Testing
@testable import ShellUI

/// Which card is up and what waits (#1197): the question first, then messages in the order they came; status lines
/// never wait.
struct MessageQueueTests {
  private let tab = TabID()

  private func infobar(_ message: String, kind: InfobarKind = .other, closeable: Bool = true) -> Infobar {
    Infobar(id: InfobarID(), tab: tab, kind: kind, message: message, closeLabel: closeable ? "Close" : nil)
  }

  private func question() -> PermissionRequest {
    PermissionRequest(id: PermissionRequestID(), tab: tab, origin: "example.com", kinds: [.camera],
                      title: "example.com wants to", items: ["Use your camera"], allowTitle: "Allow",
                      allowThisTimeTitle: nil, blockTitle: "Block")
  }

  @Test func aQuestionTakesThePlaceOfAMessageAndTheMessageComesBack() {
    let one = infobar("One"), two = infobar("Two"), ask = question()
    var queue = MessageQueue()
    #expect(queue.isEmpty && queue.countText == nil)
    queue.setInfobars([one])
    #expect(queue.cards == [.message(one)] && queue.countText == nil)
    queue.setInfobars([one, two])
    #expect(queue.countText == "1 of 2")
    queue.question = ask
    #expect(queue.cards == [.question(ask), .message(one), .message(two)])
    #expect(queue.countText == "1 of 3")
    queue.question = nil
    #expect(queue.cards.first == .message(one))
  }

  @Test func aMessageNeverTakesThePlaceOfAnother() {
    let one = infobar("One"), two = infobar("Two")
    var queue = MessageQueue()
    queue.setInfobars([one])
    queue.setInfobars([two, one])                      // the engine lists the new one first
    #expect(queue.cards == [.message(one), .message(two)])
    queue.setInfobars([two])                           // the engine ends the one on screen
    #expect(queue.cards == [.message(two)])
  }

  @Test func aMessageKeepsItsPlaceWhenItsWordsChange() {
    var one = infobar("One")
    let two = infobar("Two")
    var queue = MessageQueue()
    queue.setInfobars([one, two])
    one.message = "One, again"
    queue.setInfobars([one, two])
    #expect(queue.cards == [.message(one), .message(two)])
  }

  @Test func whatMustStayInSightIsAStatusLine() {
    let sharing = infobar("Sharing this tab", closeable: false)
    let debugging = infobar("Debugging", kind: .debugger), automation = infobar("Automated", kind: .automation)
    let reload = infobar("Reload", kind: .reload)
    var queue = MessageQueue()
    queue.setInfobars([reload, sharing, debugging, automation])
    #expect(queue.statusLines == [sharing, debugging, automation])
    #expect(queue.cards == [.message(reload)] && queue.countText == nil, "a status line is not counted")
  }

  /// The find bar keeps its place; the card goes below it where both do not fit side by side.
  @Test(arguments: [(480, 44), (535, 44), (655, 44), (727, 44), (728, 0), (980, 0)])
  func theCardGoesBelowTheFindBarInANarrowPage(width: Int, inset: Int) {
    #expect(MessageMetrics.findBarInset(pageWidth: CGFloat(width)) == CGFloat(inset))
    let bar = FindBarLayout.frame(in: CGRect(x: 0, y: 0, width: width, height: 600))
    let status = MessageMetrics.statusWidth(pageWidth: CGFloat(width), findBar: true)
    #expect(status <= 560 && status <= CGFloat(width) - 24)
    if inset == 0 {
      #expect(12 + max(status, 320) + 12 <= bar.minX, "beside it")
    } else {
      #expect(CGFloat(12 + inset) == 600 - bar.minY + 8, "8 below it")
    }
  }
}
