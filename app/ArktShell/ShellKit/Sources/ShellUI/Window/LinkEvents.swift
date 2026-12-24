import AppKit
import ApplicationServices

/// What to do with one "open this URL" Apple event (#353): the shell takes it, or it goes on untouched to the handler
/// that was there before (AppKit's, which hands it to Chromium).
enum LinkEventDecision: Equatable {
  case take([URL])
  case passOn

  /// Takes an event only when every address in it is one the shell opens itself. An event is never split: anything
  /// else in it (a file, another scheme, text that is no address) sends the whole event on, so nothing is opened twice
  /// and nothing is lost. Before the shell is ready and once a quit started every event is Chromium's, as without this.
  @MainActor
  static func decide(addresses: [String?], shell: LinkEvents.Shell,
                     takes: @MainActor (URL) -> Bool) -> LinkEventDecision {
    guard shell == .ready else { return .passOn }
    let urls = addresses.compactMap { $0.flatMap { URL(string: $0) } }
    guard !urls.isEmpty, urls.count == addresses.count, urls.allSatisfy(takes) else { return .passOn }
    return .take(urls)
  }

  /// The addresses in a get-URL event: one, or a list. Nil for an item that is no text.
  static func addresses(in event: NSAppleEventDescriptor) -> [String?] {
    guard let direct = event.paramDescriptor(forKeyword: keyDirectObject) else { return [] }
    guard direct.descriptorType == typeAEList else { return [direct.stringValue] }
    guard direct.numberOfItems > 0 else { return [] }
    return (1...direct.numberOfItems).map { direct.atIndex($0)?.stringValue }
  }
}

/// Stands in front of the app's handler for get-URL events (#353; the Chromium build). With a browser window open,
/// Chromium adds a link from another app to it as a tab and never asks the shell for a window, so the shell has to see
/// the event first. Every event it does not take reaches the earlier handler as it came, inside the same event.
@MainActor
public final class LinkEvents {
  /// Whether the shell can open a window for a link at all.
  public enum Shell: Equatable, Sendable {
    case notReady, ready, quitting
  }

  private let shell: @MainActor () -> Shell
  /// Whether the shell opens this address itself (the setting, the scheme).
  private let takes: @MainActor (URL) -> Bool
  private let open: @MainActor ([URL]) -> Void
  private var earlier: (handler: AEEventHandlerUPP, context: UnsafeMutableRawPointer?)?

  private static let eventClass = AEEventClass(kInternetEventClass)
  private static let eventID = AEEventID(kAEGetURL)

  public init(shell: @escaping @MainActor () -> Shell, takes: @escaping @MainActor (URL) -> Bool,
              open: @escaping @MainActor ([URL]) -> Void) {
    self.shell = shell
    self.takes = takes
    self.open = open
  }

  /// Call once the app has launched and the shell can open windows; events before that are Chromium's, which queues
  /// them. False, and nothing changed, when there is no handler to pass events on to. The object must stay alive until
  /// `uninstall()`.
  @discardableResult
  public func install() -> Bool {
    guard earlier == nil else { return true }
    var handler: AEEventHandlerUPP?
    var context: UnsafeMutableRawPointer?
    guard AEGetEventHandler(Self.eventClass, Self.eventID, &handler, &context, false) == noErr,
          let handler else { return false }
    let status = AEInstallEventHandler(Self.eventClass, Self.eventID, linkEventHandler,
                                       Unmanaged.passUnretained(self).toOpaque(), false)
    guard status == noErr else { return false }
    earlier = (handler, context)
    return true
  }

  /// Puts the earlier handler back.
  public func uninstall() {
    guard let earlier else { return }
    AEInstallEventHandler(Self.eventClass, Self.eventID, earlier.handler, earlier.context, false)
    self.earlier = nil
  }

  fileprivate func handle(_ event: UnsafePointer<AppleEvent>, reply: UnsafeMutablePointer<AppleEvent>) -> OSErr {
    var copy = AppleEvent()
    if AEDuplicateDesc(event, &copy) == noErr {
      let descriptor = NSAppleEventDescriptor(aeDescNoCopy: &copy)       // owns the copy
      if case .take(let urls) = LinkEventDecision.decide(addresses: LinkEventDecision.addresses(in: descriptor),
                                                         shell: shell(), takes: takes) {
        open(urls)
        return OSErr(noErr)
      }
    }
    guard let earlier else { return OSErr(errAEEventNotHandled) }
    return earlier.handler(event, reply, earlier.context)
  }
}

/// Apple events are dispatched on the main thread. The pointers cross into the main actor as numbers; they are valid
/// until this returns.
private let linkEventHandler: AEEventHandlerUPP = { event, reply, context in
  let event = UInt(bitPattern: event), reply = UInt(bitPattern: reply), context = UInt(bitPattern: context)
  return MainActor.assumeIsolated {
    guard let event = UnsafePointer<AppleEvent>(bitPattern: event),
          let reply = UnsafeMutablePointer<AppleEvent>(bitPattern: reply),
          let context = UnsafeRawPointer(bitPattern: context) else { return OSErr(errAEEventNotHandled) }
    return Unmanaged<LinkEvents>.fromOpaque(context).takeUnretainedValue().handle(event, reply: reply)
  }
}
