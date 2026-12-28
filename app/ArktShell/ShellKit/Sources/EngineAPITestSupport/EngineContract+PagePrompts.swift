import EngineAPI

// MARK: - Rule 31 (#122)

extension EngineContract {
  private static func requested(_ recorder: EventRecorder, _ id: TabID) -> [PagePrompt] {
    recorder.events(for: id).compactMap { if case .pagePromptRequested(let prompt) = $0 { prompt } else { nil } }
  }

  private static func ended(_ recorder: EventRecorder, _ id: TabID) -> [PagePromptID] {
    recorder.events(for: id).compactMap { if case .pagePromptEnded(_, let prompt) = $0 { prompt } else { nil } }
  }

  /// A settled page of an engine with page prompts, which asked for `requests`.
  private static func asking(_ h: EngineHarness, _ requests: [PagePrompt.Request]) async throws
    -> (engine: any EngineClient, prompts: any EnginePagePrompts, tab: TabID, recorder: EventRecorder) {
    let raise = try driver(h.raisePagePrompt, "raisePagePrompt")
    let engine = h.makeEngine()
    guard let prompts = engine.pagePrompts else { throw ContractNotApplicable(driver: "pagePrompts") }
    let id = engine.createTab(url: try h.pageURL("Prompt"))
    try await h.settle(engine, id)
    let recorder = EventRecorder(engine)
    for (index, request) in requests.enumerated() {
      try await raise(engine, id, request)
      try await waitUntil(timeout: .seconds(10)) { requested(recorder, id).count == index + 1 }
    }
    return (engine, prompts, id, recorder)
  }

  private static let signIn = PagePrompt.Request.signIn(SignInPrompt(isSecure: true))
  private static let openApp = PagePrompt.Request.openApp(
    OpenAppPrompt(appName: "Field Notes", scheme: "fieldnotes", mayRemember: false))

  public static func pagePromptIsReportedAnsweredAndEndedOnce(_ h: EngineHarness) async throws {
    let (engine, prompts, id, recorder) = try await asking(h, [signIn, openApp])
    let open = requested(recorder, id)
    try require(open.allSatisfy { $0.tab == id && $0.site != .unnamed } && open[0].id != open[1].id,
                "each prompt names its tab and its site: \(open)")
    prompts.respond(toPagePrompt: open[0].id, .dismiss)
    prompts.respond(toPagePrompt: open[0].id, .dismiss)
    try await waitUntil(timeout: .seconds(10)) { !ended(recorder, id).isEmpty }
    guard case .openApp(let app) = open[1].request, !app.mayRemember else {
      throw ContractViolation(description: "the answer below must not fit, or an app opens: \(open[1])")
    }
    // Events arrive in order: another end of the first would come before the end of the second.
    prompts.respond(toPagePrompt: open[1].id, .openApp(remember: true))     // may not be remembered: ends it too
    try await waitUntil(timeout: .seconds(10)) { ended(recorder, id).contains(open[1].id) }
    try require(ended(recorder, id) == open.map(\.id), "each prompt must end once: \(recorder.events(for: id))")
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }

  public static func pendingPagePromptEndsBeforeItsTabCloses(_ h: EngineHarness) async throws {
    let (engine, prompts, id, recorder) = try await asking(h, [signIn])
    let prompt = try requireValue(requested(recorder, id).first, "prompt")
    engine.closeTab(id, mode: .skipUnloadHandlers)
    try await waitUntil(timeout: .seconds(10)) {
      recorder.events(for: id).contains { if case .tabClosed = $0 { true } else { false } }
    }
    let tail = Array(recorder.events(for: id).suffix(2))
    try require(tail == [.pagePromptEnded(id, prompt.id), .tabClosed(id, reason: .client)],
                "the prompt must end before the tab closes: \(tail)")
    prompts.respond(toPagePrompt: prompt.id, .dismiss)      // over: nothing happens
  }

  public static func navigationEndsItsPagePrompts(_ h: EngineHarness) async throws {
    let (engine, _, id, recorder) = try await asking(h, [signIn, openApp])
    let open = requested(recorder, id).map(\.id)
    engine.navigate(id, to: try h.pageURL("Elsewhere"))
    try await waitUntil(timeout: .seconds(10)) { ended(recorder, id).count >= open.count }
    try await h.settle(engine, id)
    try require(Set(ended(recorder, id)) == Set(open) && ended(recorder, id).count == open.count,
                "a navigation must end each prompt once: \(recorder.events(for: id))")
    engine.closeTab(id, mode: .skipUnloadHandlers)
  }
}
