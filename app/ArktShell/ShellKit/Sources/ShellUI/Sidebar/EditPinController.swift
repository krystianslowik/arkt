import AppKit
import Motion

/// Runs one Edit Pin popover (#363, design/edit-pin): the form (`EditPinForm`), the view, the keyboard and the
/// writes to the source. Save (or Return in a field) stores a changed name as the node's custom title and a changed
/// address as its pinned URL; the page is not navigated, so Back to Pinned URL then goes to the new address.
/// Escape, Cancel, a click outside and the window resigning key close it without storing anything.
@MainActor
final class EditPinController: NSObject, NSTextFieldDelegate {
  /// What the popover points at, in the host view's coordinates.
  enum Anchor: Equatable {
    /// A pinned row: the popover stands beside it, the tail at its trailing end. When it does not fit there (a wide
    /// sidebar in a small window), it opens below the row, or above it near the window's bottom.
    case row(NSRect)
    /// A Favorite tile: the popover opens below it, or above.
    case tile(NSRect)
  }

  let nodeID: NodeID
  let view: EditPinView
  private(set) var form: EditPinForm
  private let source: any SidebarSource
  private let focus: EditPinFocus
  private let undoReporters: [FieldUndoReporter]
  var reducesMotion: @MainActor () -> Bool
  var announce: AXAnnouncement.Poster
  /// Runs once the popover has closed.
  var onClose: (() -> Void)?
  private var outsideClickMonitor: Any?
  private var resignKeyObserver: (any NSObjectProtocol)?
  /// The responder that had the keyboard before the popover opened; it gets it back on close (#696).
  private var keyboardReturn = KeyboardReturn(from: nil)
  private(set) var isClosed = false

  /// Nil when `nodeID` is not a tab.
  init?(nodeID: NodeID, kind: EditPinKind, focus: EditPinFocus, currentPage: URL?, source: any SidebarSource,
        reducesMotion: @escaping @MainActor () -> Bool, announce: @escaping AXAnnouncement.Poster) {
    guard case .tab(_, let url, let title)? = source.node(nodeID) else { return nil }
    self.nodeID = nodeID
    self.source = source
    self.focus = focus
    self.reducesMotion = reducesMotion
    self.announce = announce
    form = EditPinForm(kind: kind, name: title, url: url, currentPage: currentPage ?? url)
    view = EditPinView(nodeID: nodeID, title: form.title)
    undoReporters = [view.nameField, view.urlField].map { FieldUndoReporter($0) }
    super.init()
    view.nameField.stringValue = form.name
    view.urlField.stringValue = form.urlText
    view.nameField.delegate = self
    view.urlField.delegate = self
    view.onCancel = { [weak self] in self?.cancel() }
    for (button, action) in [(view.saveButton, #selector(savePressed(_:))),
                             (view.cancelButton, #selector(cancelPressed(_:))),
                             (view.useCurrentPageButton, #selector(useCurrentPagePressed(_:)))] {
      button.target = self
      button.action = action
    }
  }

  // MARK: Open and close

  /// Adds the popover to `host` pointing at `anchor`, focuses the field the menu item named with its text selected,
  /// and starts watching for clicks outside and the window resigning key.
  func show(in host: NSView, anchor: Anchor) {
    if let window = host.window { OpenPopover.willOpen(self, in: window) { [weak self] in self?.cancel() } }
    place(in: host, anchor: anchor)
    host.addSubview(view, positioned: .above, relativeTo: nil)
    OpenPopover.didOpen(self, view: view) { [weak view] in view?.tail }
    view.layoutSubtreeIfNeeded()
    keyboardReturn = KeyboardReturn(from: host.window)
    let field = focus == .name ? view.nameField : view.urlField
    if host.window?.makeFirstResponder(field) == true { field.currentEditor()?.selectAll(nil) }
    PopoverMotion.open(view, from: view.tail.tip(size: view.bounds.size), reduceMotion: reducesMotion())
    outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
      [weak self] event in
      MainActor.assumeIsolated { self?.handleOutsideClick(event) }
      return event
    }
    resignKeyObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: host.window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.cancel() }
    }
  }

  private func place(in host: NSView, anchor: Anchor) {
    switch anchor {
    case .row(let row): view.tail = view.placeAsPopover(at: row, in: host, sides: [.trailing, .below, .above])
    case .tile(let tile):
      view.tail = view.placeAsPopover(at: tile, in: host, sides: [.below, .above], lead: view.frame.width / 2)
    }
  }

  func handleOutsideClick(_ event: NSEvent) {
    guard !isClosed, let host = view.superview else { return }
    guard event.window === host.window else { return cancel() }
    if view.frame.contains(host.convert(event.locationInWindow, from: nil)) { return }
    cancel()
  }

  /// Closes without storing anything.
  func cancel() { close(animated: true) }

  /// Closes the popover (a fade when `animated`) and gives the keyboard back to the responder that had it
  /// before the popover opened, unless that one is inside `leaving` (the page of the Space the sidebar leaves).
  func close(animated: Bool, leaving: NSView? = nil) {
    guard !isClosed else { return }
    isClosed = true
    if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
    outsideClickMonitor = nil
    if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
    resignKeyObserver = nil
    view.nameField.delegate = nil
    view.urlField.delegate = nil
    let window = view.window
    // A field's editing session belongs to the field editor, whose delegate is the field.
    let responder = window?.firstResponder
    if let owner = ((responder as? NSText)?.delegate as? NSView) ?? (responder as? NSView),
       owner.isDescendant(of: view), let window {
      keyboardReturn.give(in: window, leaving: leaving)
    }
    OpenPopover.didClose(self)
    defer { onClose?() }
    guard animated else {
      view.removeFromSuperview()
      return
    }
    PopoverMotion.close(view) { [view] in view.removeFromSuperview() }
  }

  private static func fade(duration: CFTimeInterval, curve: MotionCurve) -> CABasicAnimation {
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = duration
    fade.timingFunction = curve.timingFunction
    return fade
  }

  // MARK: Actions

  @objc private func savePressed(_ sender: Any?) { save() }
  @objc private func cancelPressed(_ sender: Any?) { cancel() }

  @objc private func useCurrentPagePressed(_ sender: Any?) {
    form.useCurrentPage()
    view.urlField.stringValue = form.urlText
    showError(false)
  }

  /// Save or Return: stores what changed and closes, or shows the invalid address line and stays open.
  func save() {
    guard !isClosed else { return }
    form.edit(name: view.nameField.stringValue)
    let typed = view.urlField.stringValue
    if typed != form.urlText { form.edit(urlText: typed) }
    switch form.submit() {
    case .invalid:
      showError(true)
      if let window = view.window, view.urlField.currentEditor() == nil { window.makeFirstResponder(view.urlField) }
      view.urlField.currentEditor()?.selectAll(nil)
    case .save(let name, let url):
      if let url { source.updateTab(nodeID, url: url, title: nil) }
      if let name { source.renameNode(nodeID, to: name) }
      close(animated: true)
    }
  }

  /// Shows or hides the invalid address line. Appearing, the popover grows by the line (0.15 s, at once with Reduce
  /// Motion) and the line fades in over 0.15 s, announced to VoiceOver. It leaves at once on the next edit.
  private func showError(_ shown: Bool) {
    guard view.errorLine.isHidden == shown else { return }
    let height = EditPinMetrics.height(showingError: shown)
    var frame = view.frame
    // The edge with the tail stays put.
    let keepsTop = view.tail.edge != .bottom
    if let host = view.superview, host.isFlipped != keepsTop { frame.origin.y = frame.maxY - height }
    frame.size.height = height
    view.setErrorShown(shown)
    if shown, let duration = EditPinMotion.errorResizeDuration(reducesMotion: reducesMotion()) {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = duration
        context.timingFunction = MotionCurve.strongEaseOut.timingFunction
        context.allowsImplicitAnimation = true
        view.animator().frame = frame
      }
    } else {
      view.frame = frame
    }
    view.layoutSubtreeIfNeeded()
    guard shown else { return }
    view.errorLine.layer?.add(Self.fade(duration: EditPinMotion.errorDuration, curve: .strongEaseOut),
                              forKey: EditPinMotion.errorFadeKey)
    announce(EditPinForm.invalidAddressMessage, .high)
  }

  // MARK: NSTextFieldDelegate

  func controlTextDidChange(_ notification: Notification) {
    guard let field = notification.object as? NSTextField else { return }
    if field === view.urlField {
      form.edit(urlText: field.stringValue)
      showError(false)
    } else {
      form.edit(name: field.stringValue)
    }
  }

  /// Return saves and Escape cancels from inside a field, where the window's key handling does not see them.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    switch commandSelector {
    case #selector(NSResponder.insertNewline(_:)):
      save()
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      cancel()
      return true
    default:
      return false
    }
  }

  /// The source changed: the node going away closes the popover.
  func sourceDidChange() {
    if !isClosed, source.node(nodeID) == nil { close(animated: false) }
  }
}
