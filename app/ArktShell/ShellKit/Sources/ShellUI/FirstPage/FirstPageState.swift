/// The setup steps the first page offers and how far each one is (#1050, design/first-page/README.md). The rows are
/// decided once, when setup ends; browser data found later adds the only other one.
struct FirstPageState: Equatable {
  /// In the order of the rows.
  enum Step: Int, CaseIterable { case importData, defaultBrowser, extensions }

  enum Phase { case offered, asking, done }

  struct Row: Equatable {
    let step: Step
    fileprivate(set) var phase = Phase.offered
  }

  enum Event {
    /// Setup's check for browser data ended after setup did.
    case dataFound
    /// Everything or a part came over.
    case importFinished
    case promptOpened
    /// The macOS prompt closed; `isDefault` is the real setting afterwards.
    case promptClosed(isDefault: Bool)
    case defaultChecked(isDefault: Bool)
  }

  private(set) var rows: [Row]

  init(steps: Set<Step>) {
    rows = Step.allCases.filter(steps.contains).map { Row(step: $0) }
  }

  func phase(of step: Step) -> Phase? { rows.first { $0.step == step }?.phase }

  /// There were steps to do, and all of them are done.
  var isFinished: Bool { !rows.isEmpty && rows.allSatisfy { $0.phase == .done } }

  /// The one way a row changes. Returns false, changing nothing, for an event that means nothing now.
  @discardableResult
  mutating func send(_ event: Event) -> Bool {
    let before = self
    switch (event, phase(of: .defaultBrowser)) {
    case (.dataFound, _):
      if !rows.isEmpty, phase(of: .importData) == nil { rows.insert(Row(step: .importData), at: 0) }
    case (.importFinished, _): set(.importData, .done)
    case (.promptOpened, .offered): set(.defaultBrowser, .asking)
    case (.promptClosed(let isDefault), .asking): set(.defaultBrowser, isDefault ? .done : .offered)
    case (.defaultChecked(true), _): set(.defaultBrowser, .done)
    case (.defaultChecked(false), .done): set(.defaultBrowser, .offered)
    case (.promptOpened, _), (.promptClosed, _), (.defaultChecked, _): break
    }
    return self != before
  }

  private mutating func set(_ step: Step, _ phase: Phase) {
    guard let index = rows.firstIndex(where: { $0.step == step }) else { return }
    rows[index].phase = phase
  }
}
