import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// Where a page's prompts stand among its messages (#122).
@MainActor
struct PagePromptCardQueueTests {
  private let prompt = PagePrompt(tab: TabID(), site: .unnamed,
                                  request: .savePassword(SavePasswordPrompt(isUpdate: false, userName: "robin")))

  @Test func aQuestionComesFirstThenWhatMacOSBlocksThenWhatThePageAsks() {
    var queue = MessageQueue()
    queue.prompts = [prompt]
    queue.systemBlocks = [MessageQueue.SystemBlock(kind: .camera, origin: "meet.example", page: nil)]
    queue.question = PermissionRequest(id: PermissionRequestID(), tab: prompt.tab, origin: "meet.example",
                                       kinds: [.microphone], title: "", items: [], allowTitle: "Allow",
                                       allowThisTimeTitle: nil, blockTitle: "Block")
    let first = queue.question.map { MessageQueue.Card.ID.question($0.id) }
    #expect(queue.cards.map(\.id) == [first, .systemBlock(.camera), .prompt(prompt.id)])
    #expect(queue.countText == "1 of 3" && !queue.isEmpty)
    queue.question = nil
    queue.systemBlocks = []
    #expect(queue.countText == nil && !queue.isEmpty)
    queue.prompts = []
    #expect(queue.isEmpty)
  }

  @Test func aSiteIsToldOnceThatTheDiskIsFull() {
    let notices = FullDiskNotices()
    func full(_ host: String) -> PagePrompt {
      PagePrompt(tab: TabID(), site: .origin(URL(string: "https://\(host)")!), request: .lowDisk(bytes: 1))
    }
    #expect(!notices.wasTold(full("maps.example")))
    #expect(!notices.wasTold(full("maps.example")), "asking tells nobody")
    notices.tell(full("maps.example"))
    notices.tell(prompt)
    #expect(notices.wasTold(full("maps.example")))
    #expect(!notices.wasTold(full("fieldguide.example")))
    #expect(!notices.wasTold(prompt), "anything else always shows")
  }
}
