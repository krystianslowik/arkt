import AppKit
import EngineAPI

/// Clear browsing data as a window sheet (#637; design/clear-browsing-data/README.md), from Settings > Privacy and
/// Security and from the Library's History. Nothing has Return: Clear Data is destructive. Escape cancels, except
/// while the engine clears, which cannot be taken back. The sheet closes when everything checked is gone; what could
/// not be removed keeps it open.
@MainActor
public final class ClearBrowsingDataSheet: NSWindowController {
  static let width: CGFloat = 440

  let model: ClearBrowsingDataModel
  let content: ClearBrowsingDataView
  private let root = ImportSheetRootView()
  private var displayObserver: (any NSObjectProtocol)?
  private var keepAlive: ClearBrowsingDataSheet?
  private var lastSummary: String?
  private var lastPhase = ClearBrowsingDataState.Phase.choosing
  /// What VoiceOver is told; tests read it.
  var announce: AXAnnouncement.Poster = { AXAnnouncement.post($0, priority: $1) }

  /// The way in for Settings and the Library; nil while the engine cannot clear.
  public static func action(for clearing: (any EngineDataClearing)?,
                                   profileName: String? = nil) -> ClearBrowsingDataAction? {
    guard let clearing else { return nil }
    return { window, onCleared in
      let sheet = ClearBrowsingDataSheet(model: ClearBrowsingDataModel(clearing: clearing), profileName: profileName)
      sheet.model.onCleared = onCleared
      sheet.begin(on: window)
    }
  }

  init(model: ClearBrowsingDataModel, profileName: String? = nil, reduceMotion: Bool? = nil) {
    self.model = model
    content = ClearBrowsingDataView(state: model.state, profileName: profileName, reduceMotion: reduceMotion)
    let height = content.layoutContent(width: Self.width)
    let window = DialogWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: height),
                              styleMask: [.titled], backing: .buffered, defer: true)
    super.init(window: window)
    root.wantsLayer = true
    root.frame = NSRect(x: 0, y: 0, width: Self.width, height: height)
    content.frame = root.bounds
    content.autoresizingMask = [.width, .height]
    root.addSubview(content)
    window.contentView = root
    window.setAccessibilityLabel(ClearBrowsingDataState.title)
    window.setAccessibilityIdentifier(AXID.ClearBrowsingData.sheet)
    window.initialFirstResponder = content.rangePopUp
    window.onEscape = { [weak self] in
      self?.cancel(nil)
      return true
    }
    content.rangePopUp.onChange = { [weak self] title in
      guard let range = ClearingRange.allCases.first(where: { $0.title == title }) else { return }
      self?.model.choose(range)
    }
    for row in content.rows {
      row.checkbox.onToggle = { [weak self, kind = row.kind] isOn in self?.model.set(kind, isOn: isOn) }
    }
    for (button, action) in [(content.cancelButton, #selector(cancel(_:))),
                             (content.clearButton, #selector(clear(_:)))] {
      button.target = self
      button.action = action
    }
    root.onStyleChange = { [weak self] in self?.restyle() }
    model.onChange = { [weak self] in self?.modelChanged() }
    displayObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.restyle() } }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  isolated deinit {
    if let displayObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayObserver) }
  }

  /// Shows the sheet on `parent`, unless that has a sheet already, and counts. It keeps itself alive until it closes.
  func begin(on parent: NSWindow) {
    guard let window, parent.attachedSheet == nil else { return }
    keepAlive = self
    // However the sheet ends (its window may go away under it), it lets go of itself.
    parent.beginSheet(window) { [weak self] _ in self?.keepAlive = nil }
    window.makeFirstResponder(content.rangePopUp)
    model.start()
  }

  @objc private func clear(_ sender: Any?) { model.clear() }

  @objc private func cancel(_ sender: Any?) {
    guard !model.state.isClearing else { return }
    close(sender)
  }

  private func close(_ sender: Any?) {
    guard let window else { return }
    model.onChange = nil
    window.sheetParent?.endSheet(window)
    window.orderOut(sender)
  }

  private func modelChanged() {
    let state = model.state
    defer { lastPhase = state.phase }
    if state.phase == .done {
      announce("Browsing data cleared", .medium)
      close(nil)
      return
    }
    content.show(state, animated: true)
    resize()
    speak(state)
    if case .failed = state.phase, state.phase != lastPhase { window?.makeFirstResponder(content.cancelButton) }
  }

  /// The summary is a live region: its new text is told politely, once the engine has counted. Clearing and a failure
  /// are told as they happen.
  private func speak(_ state: ClearBrowsingDataState) {
    if state.phase != lastPhase, state.isClearing {
      announce(ClearBrowsingDataState.clearingText, .medium)
      return
    }
    guard !state.isClearing else { return }
    var isCounted = state.estimate != nil
    if case .failed = state.phase { isCounted = true }
    let summary = state.summary.text
    guard isCounted, summary != lastSummary else { return }
    lastSummary = summary
    announce(summary, .medium)
  }

  private func restyle() {
    content.restyle()
    resize()
  }

  private func resize() {
    guard let window else { return }
    let height = content.layoutContent(width: Self.width)
    guard abs(window.contentRect(forFrameRect: window.frame).height - height) > 0.5 else { return }
    window.setContentSize(NSSize(width: Self.width, height: height))
  }
}
