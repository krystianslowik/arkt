import EngineAPI

extension PagePrompt {
  /// The page waits for the answer, so it hangs from the page's top edge with the page dimmed; anything else is a card
  /// the page goes on without.
  var isSheet: Bool {
    switch request {
    case .signIn, .openApp, .certificate, .unresponsive: true
    case .account(let account): account.startedByUser
    case .savePassword, .device, .lowDisk: false
    }
  }

  /// One sees a page that does not respond come back, so it is not dimmed.
  var dimsPage: Bool { if case .unresponsive = request { false } else { isSheet } }

  /// The page itself asks to sign in, not a picture or frame in it: what is still loaded can be another site's page,
  /// which must not stand under this site's question.
  var hidesPage: Bool { if case .signIn(let signIn) = request { signIn.isForPage } else { false } }

  /// A private window never offers to keep a password. Chromium does not ask there; if an engine does, the shell
  /// answers `.dismiss` and shows nothing.
  func isShown(inPrivateWindow isPrivate: Bool) -> Bool {
    if isPrivate, case .savePassword = request { false } else { true }
  }
}

/// The open prompts of one page, each kind of place in the order they came. One sheet is up at a time and the next
/// waits behind it.
struct PagePromptQueue: Equatable {
  private(set) var prompts: [PagePrompt] = []

  var isEmpty: Bool { prompts.isEmpty }
  var sheet: PagePrompt? { prompts.first(where: \.isSheet) }
  var cards: [PagePrompt] { prompts.filter { !$0.isSheet } }

  subscript(id: PagePromptID) -> PagePrompt? { prompts.first { $0.id == id } }

  mutating func add(_ prompt: PagePrompt) {
    guard self[prompt.id] == nil else { return change(prompt) }
    prompts.append(prompt)
  }

  /// A prompt keeps its place when its values change. One that is not open any more stays gone.
  mutating func change(_ prompt: PagePrompt) {
    guard let index = prompts.firstIndex(where: { $0.id == prompt.id }) else { return }
    prompts[index] = prompt
  }

  @discardableResult
  mutating func remove(_ id: PagePromptID) -> PagePrompt? {
    prompts.firstIndex { $0.id == id }.map { prompts.remove(at: $0) }
  }
}

/// A site says only once per launch that this Mac is almost full.
@MainActor
final class FullDiskNotices {
  static let shared = FullDiskNotices()
  /// Private windows count apart, so a normal one never shows by its silence what a private one opened.
  private var sites: [Bool: Set<String>] = [:]

  func wasTold(_ prompt: PagePrompt, isPrivate: Bool) -> Bool {
    guard case .lowDisk = prompt.request else { return false }
    return sites[isPrivate]?.contains(PromptText.name(of: prompt.site)) == true
  }

  /// The page of `prompt` is on screen with it.
  func tell(_ prompt: PagePrompt, isPrivate: Bool) {
    guard case .lowDisk = prompt.request else { return }
    sites[isPrivate, default: []].insert(PromptText.name(of: prompt.site))
  }
}
