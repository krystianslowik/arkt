import EngineAPI
import Foundation

/// What waits over one page (#1197, design/look-2027/README.md, "Messages over the page"): one card at a time, and the
/// status lines, which never wait.
struct MessageQueue: Equatable {
  enum Card: Equatable {
    case question(PermissionRequest)
    /// What a page asks for and goes on without (#122).
    case prompt(PagePrompt)
    case systemBlock(SystemBlock)
    case message(Infobar)

    enum ID: Hashable {
      case question(PermissionRequestID)
      case prompt(PagePromptID)
      case systemBlock(PermissionKind)
      case message(InfobarID)
    }

    var id: ID {
      switch self {
      case .question(let request): .question(request.id)
      case .prompt(let prompt): .prompt(prompt.id)
      case .systemBlock(let block): .systemBlock(block.kind)
      case .message(let infobar): .message(infobar.id)
      }
    }
  }

  /// macOS keeps Arkt from using what the user just allowed a site (#133).
  struct SystemBlock: Equatable {
    var kind: PermissionKind
    /// The site as the engine named it in its question.
    var origin: String
    /// The page it was asked on; the card goes when the tab leaves its site.
    var page: URL?
  }

  /// The engine asks one question per tab at a time; a new one means the old one is gone.
  var question: PermissionRequest?
  var systemBlocks: [SystemBlock] = []
  /// In the order they came.
  var prompts: [PagePrompt] = []
  /// In the order they came.
  private(set) var infobars: [Infobar] = []

  /// Takes the engine's whole list. A message that came first stays first, wherever the engine lists a later one.
  mutating func setInfobars(_ list: [Infobar]) {
    let known = infobars.compactMap { old in list.first { $0.id == old.id } }
    infobars = known + list.filter { new in !known.contains { $0.id == new.id } }
  }

  /// Must stay in sight: debugging, automation, and whatever the engine does not let one close (tab sharing).
  static func isStatus(_ infobar: Infobar) -> Bool {
    !infobar.isCloseable || infobar.kind == .debugger || infobar.kind == .automation
  }

  var statusLines: [Infobar] { infobars.filter(Self.isStatus) }

  /// The first is on screen. A question answers something just done on the page, so it goes before every message;
  /// what macOS says to the answer and what else the page asks come next.
  var cards: [Card] {
    [question.map(Card.question)].compactMap { $0 } + systemBlocks.map(Card.systemBlock) + prompts.map(Card.prompt)
      + infobars.filter { !Self.isStatus($0) }.map(Card.message)
  }

  var isEmpty: Bool { question == nil && systemBlocks.isEmpty && prompts.isEmpty && infobars.isEmpty }

  /// "1 of 3"; nil while nothing waits behind the card.
  var countText: String? {
    let count = cards.count
    return count > 1 ? "1 of \(count)" : nil
  }
}
