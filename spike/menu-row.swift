import AppKit
// Which way do keys reach a view in a menu item while the menu is open?
setvbuf(stdout, nil, _IONBF, 0)
@MainActor final class Log { static var t0 = Date(); static func p(_ s: String) { print(String(format: "%6.2f  ", Date().timeIntervalSince(t0)) + s) } }

@MainActor final class Row: NSView {
  var takesFocus = false
  override var acceptsFirstResponder: Bool { takesFocus }
  override func viewDidMoveToWindow() {
    guard let window else { return Log.p("row: left its window") }
    let ok = takesFocus ? window.makeFirstResponder(self) : false
    Log.p("row: in \(type(of: window)) canBecomeKey=\(window.canBecomeKey) first=\(ok)")
  }
  override func keyDown(with e: NSEvent) { Log.p("row.keyDown \(e.keyCode)") ; if pass { super.keyDown(with: e) } }
  var pass = true
  override func performKeyEquivalent(with e: NSEvent) -> Bool { Log.p("row.performKeyEquivalent \(e.keyCode)"); return false }
  override func draw(_ r: NSRect) { (enclosingMenuItem?.isHighlighted == true ? NSColor.systemBlue : .systemGray).setFill(); bounds.fill() }
}
@MainActor final class Menu: NSMenu, NSMenuDelegate {
  var swallow: Set<UInt16> = []
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    let s = swallow.contains(e.keyCode); Log.p("menu.performKeyEquivalent \(e.keyCode) -> \(s)"); return s ? true : super.performKeyEquivalent(with: e)
  }
  func menu(_ m: NSMenu, willHighlight i: NSMenuItem?) { Log.p("willHighlight \(i.map { $0.view != nil ? "ROW" : $0.title } ?? "nil")") }
  func menuWillOpen(_ m: NSMenu) { Log.p("open") }
  func menuDidClose(_ m: NSMenu) { Log.p("close") }
  func menuHasKeyEquivalent(_ m: NSMenu, for e: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { Log.p("menuHasKeyEquivalent \(e.keyCode)"); return false }
}
@MainActor final class Target: NSObject { @objc func hit(_ s: NSMenuItem) { Log.p("ACTION \(s.title)") } }
@MainActor let target = Target()
let chars: [UInt16: Int] = [125: NSDownArrowFunctionKey, 126: NSUpArrowFunctionKey, 124: NSRightArrowFunctionKey, 123: NSLeftArrowFunctionKey, 36: 13, 53: 27, 49: 32]
@MainActor func post(_ code: UInt16, _ how: String) {
  Log.p("-- key \(code) by \(how)")
  if how == "cg" {
    for d in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: d)?.post(tap: .cghidEventTap) }
  } else {
    let c = String(UnicodeScalar(chars[code]!)!)
    let arrows: NSEvent.ModifierFlags = (123...126).contains(code) ? [.function, .numericPad] : []
    for t in [NSEvent.EventType.keyDown, .keyUp] {
      NSApp.postEvent(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: arrows, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!, atStart: false)
    }
  }
}
@MainActor func run(_ name: String, how: String, focus: Bool, swallow: Set<UInt16>, hiddenItems: Bool, keys: [UInt16]) {
  print("\n=== \(name) (\(how))"); Log.t0 = Date()
  let menu = Menu(title: "t"); menu.delegate = menu; menu.swallow = swallow; menu.autoenablesItems = false
  let item = NSMenuItem(title: "Row", action: #selector(Target.hit(_:)), keyEquivalent: ""); item.target = target
  let row = Row(frame: NSRect(x: 0, y: 0, width: 272, height: 34)); row.takesFocus = focus; item.view = row; menu.addItem(item)
  for t in ["One", "Two", "Sub"] {
    let i = NSMenuItem(title: t, action: #selector(Target.hit(_:)), keyEquivalent: ""); i.target = target; menu.addItem(i)
    if t == "Sub" { let s = NSMenu(title: "s"); s.addItem(withTitle: "Inner", action: nil, keyEquivalent: ""); i.submenu = s }
  }
  if hiddenItems {
    for k in [NSLeftArrowFunctionKey, NSRightArrowFunctionKey] {
      let i = NSMenuItem(title: k == NSLeftArrowFunctionKey ? "LEFT" : "RIGHT", action: #selector(Target.hit(_:)), keyEquivalent: String(UnicodeScalar(k)!))
      i.keyEquivalentModifierMask = []; i.target = target; i.isHidden = true; i.allowsKeyEquivalentWhenHidden = true; menu.addItem(i)
    }
  }
  var step = 0
  let timer = Timer(timeInterval: 0.35, repeats: true) { t in
    MainActor.assumeIsolated {
      if step < keys.count { post(keys[step], how) }
      else if step == keys.count { Log.p("highlighted=\(menu.highlightedItem?.title ?? "nil") windows=\(NSApp.windows.map { "\(type(of: $0)) key=\($0.isKeyWindow)" })") }
      else { Log.p("cancelTracking"); menu.cancelTrackingWithoutAnimation(); if step > keys.count + 3 { t.invalidate() } }
      step += 1
    }
  }
  RunLoop.main.add(timer, forMode: .common)
  let r = menu.popUp(positioning: nil, at: NSPoint(x: 300, y: 600), in: nil)
  Log.p("popUp returned \(r)"); timer.invalidate()
}
let app = NSApplication.shared; app.setActivationPolicy(.regular)
print(ProcessInfo.processInfo.operatingSystemVersionString)
DispatchQueue.main.async {
  let w = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
  w.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
  DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
    let walk: [UInt16] = [125, 124, 124, 123, 125, 126, 36]
    for how in ["app", "cg"] {
      run("plain", how: how, focus: false, swallow: [], hiddenItems: false, keys: walk)
      run("first responder", how: how, focus: true, swallow: [], hiddenItems: false, keys: walk)
      run("menu swallows left/right", how: how, focus: false, swallow: [123, 124], hiddenItems: false, keys: walk)
      run("hidden items", how: how, focus: false, swallow: [], hiddenItems: true, keys: walk)
      run("escape", how: how, focus: true, swallow: [123, 124], hiddenItems: false, keys: [125, 53])
    }
    exit(0)
  }
}
app.run()
