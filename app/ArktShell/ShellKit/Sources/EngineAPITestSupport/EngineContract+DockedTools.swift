import AppKit
import EngineAPI

// MARK: - Rule 39 (#996): docked Developer Tools

extension EngineContract {
  private static func service(_ engine: any EngineClient) throws -> any EngineDockedTools {
    guard let service = engine.dockedTools else { throw ContractNotApplicable(driver: "dockedTools") }
    return service
  }

  private static func changes(_ recorder: EventRecorder, _ id: TabID) -> Int {
    recorder.events(for: id).filter { $0 == .dockedToolsChanged(id) }.count
  }

  /// The tools measure the page's rectangle in their mounted view and send it after the event: puts `tools.view` into
  /// the visible card of `host`, large enough for every side, and waits for a rectangle that leaves them their side.
  private static func waitForThePagesPlace(_ tools: any DockedTools, in host: any EngineWindowHosting) async throws {
    let size = CGSize(width: 900, height: 600)
    var page = CGRect.null
    do {
      try await waitUntil(timeout: eventTimeout) {
        // Again each time: a host that shows its page anew takes the tools out.
        if tools.view.superview !== host.cardView { host.cardView.addSubview(tools.view) }
        if tools.view.frame.size != size {
          tools.view.autoresizingMask = []
          tools.view.frame = CGRect(origin: .zero, size: size)
        }
        page = tools.layout(in: size).page
        return leavesTheToolsTheirSide(page, of: size, at: tools.side)
      }
    } catch {
      throw ContractViolation(description: "tools at \(tools.side) leave the page \(page) of \(size)")
    }
  }

  /// The tools' page measures the rectangle, and its own zoom may round it: an edge may be a point off.
  static func leavesTheToolsTheirSide(_ page: CGRect, of size: CGSize, at side: DockedToolsSide) -> Bool {
    let area = CGRect(origin: .zero, size: size)
    guard area.insetBy(dx: -1, dy: -1).contains(page), !page.isEmpty else { return false }
    return switch side {
    case .right: page.minX <= 1 && page.maxX < size.width - 1
    case .left: page.minX > 1 && page.maxX >= size.width - 1
    case .bottom: page.minY <= 1 && page.maxY < size.height - 1
    case .deviceBarOnly: true
    }
  }

  /// Docked tools belong to one tab, keep their view while they change sides, leave the page a rectangle inside them,
  /// and leave the shell's views before their end is announced (rule 39).
  public static func dockedToolsFollowTheirTab(_ h: EngineHarness) async throws {
    let dock = try driver(h.dockTools, "dockTools")
    let engine = h.makeEngine()
    let service = try service(engine)
    let windowHost = h.makeWindowHost()
    let window = engine.createWindow(host: windowHost)
    let id = engine.createTab(url: try h.pageURL("Inspected"), in: window)
    try await h.settle(engine, id)
    let other = engine.createTab(url: try h.pageURL("Other"), in: window)
    try await h.settle(engine, other)
    let recorder = EventRecorder(engine)
    try require(service.dockedTools(of: id) == nil, "a tab starts without docked tools")
    try require(!service.hasOpenTools(id), "a tab starts without tools")

    var view: NSView?
    for side in [DockedToolsSide.right, .left, .bottom] {
      let before = changes(recorder, id)
      try await dock(engine, id, side)
      try await wait("tools docked at \(side)") { service.dockedTools(of: id)?.side == side }
      try await wait("the announcement of tools at \(side)") { changes(recorder, id) > before }
      let tools = try requireValue(service.dockedTools(of: id), "docked tools")
      try require(view == nil || view === tools.view, "the tools keep their view when they change sides")
      view = tools.view
      try await waitForThePagesPlace(tools, in: windowHost)
    }
    try require(service.dockedTools(of: other) == nil, "another tab has no tools of its own")
    try require(changes(recorder, other) == 0, "another tab hears nothing")
    try require(service.hasOpenTools(id) && !service.hasOpenTools(other), "only the inspected tab has open tools")

    let host = NSView()
    if let view { host.addSubview(view) }
    let before = changes(recorder, id)
    service.setDockingAllowed(false, in: id)
    try await wait("the end of the docked tools") {
      service.dockedTools(of: id) == nil && changes(recorder, id) > before
    }
    try require(host.subviews.isEmpty, "the engine takes the tools' view out of the shell's")
    try await wait("the tools in their own window") { service.hasOpenTools(id) }
    service.setDockingAllowed(true, in: id)
    try require(service.dockedTools(of: id) == nil, "allowing it docks nothing by itself")
  }

  /// A moved tab takes its tools along or closes them, and a closed tab has none (rule 39).
  public static func dockedToolsMoveAndCloseWithTheirTab(_ h: EngineHarness) async throws {
    let dock = try driver(h.dockTools, "dockTools")
    let engine = h.makeEngine()
    let service = try service(engine)
    let window = engine.createWindow(host: h.makeWindowHost())
    let id = engine.createTab(url: try h.pageURL("Moving"), in: window)
    try await h.settle(engine, id)
    let second = engine.createWindow(host: h.makeWindowHost())
    let resident = engine.createTab(url: try h.pageURL("Resident"), in: second)
    try await h.settle(engine, resident)
    try await dock(engine, id, .right)
    try await wait("docked tools") { service.dockedTools(of: id) != nil }
    let view = try requireValue(service.dockedTools(of: id), "docked tools").view
    let recorder = EventRecorder(engine)

    engine.moveTab(id, to: second)
    try await wait("the move") { engine.snapshot(of: id)?.window == second }
    if let tools = service.dockedTools(of: id) {
      try require(tools.view === view, "moved tools keep their view")
    } else {
      try await wait("the announcement of closed tools") { changes(recorder, id) > 0 }
      try require(view.superview == nil, "closed tools leave the shell's views")
      try await dock(engine, id, .right)
      try await wait("tools docked again") { service.dockedTools(of: id) != nil }
    }
    try require(service.dockedTools(of: resident) == nil, "the other tab of the window has none")

    let host = NSView()
    let last = try requireValue(service.dockedTools(of: id), "docked tools").view
    host.addSubview(last)
    engine.closeTab(id, mode: .skipUnloadHandlers)
    try await wait("a closed tab without tools") { service.dockedTools(of: id) == nil && !service.hasOpenTools(id) }
    try require(host.subviews.isEmpty, "the tools of a closed tab leave the shell's views")
    try require(recorder.events(for: id).last == .tabClosed(id, reason: .client), "nothing follows the tab's close")
  }
}
