import EngineAPI

/// What a restart to update would stop or close for good (#722, #126).
public struct RestartLoss: Equatable, Sendable {
  /// A site that uses the camera, the microphone or a shared screen; nil: a page without one.
  public struct Site: Equatable, Sendable {
    public var host: String?
    public var use: TabMediaUse

    public init(host: String?, use: TabMediaUse) {
      self.host = host
      self.use = use
    }
  }

  public var downloads: Int
  /// The windows with a page: an empty one loses nothing.
  public var incognitoWindows: Int
  public var blankWindows: Int
  /// One entry per site.
  public var sites: [Site]

  public init(downloads: Int = 0, incognitoWindows: Int = 0, blankWindows: Int = 0, sites: [Site] = []) {
    self.downloads = downloads
    self.incognitoWindows = incognitoWindows
    self.blankWindows = blankWindows
    self.sites = sites
  }

  public var isEmpty: Bool { self == RestartLoss() }

  /// One line for each thing.
  var lines: [String] {
    var lines: [String] = []
    if downloads > 0 { lines.append(DialogContent.downloads(downloads)) }
    if incognitoWindows > 0 { lines.append(Self.windows(incognitoWindows, "Incognito window")) }
    if blankWindows > 0 { lines.append(Self.windows(blankWindows, "Blank Window")) }
    return lines + sites.map { "\($0.use.things) on \($0.host ?? "a page")" }
  }

  static func windows(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }
}

extension TabMediaUse {
  /// "Camera and microphone", "Microphone and screen sharing".
  fileprivate var things: String {
    let words = [contains(.camera) ? "camera" : nil, contains(.microphone) ? "microphone" : nil,
                 contains(.screen) ? "screen sharing" : nil].compactMap(\.self)
    let text = words.count > 2 ? "\(words[0]), \(words[1]) and \(words[2])" : words.joined(separator: " and ")
    return text.prefix(1).uppercased() + text.dropFirst()
  }

  /// "is using your camera and microphone", "is sharing your screen".
  fileprivate var doing: String {
    let devices = [contains(.camera) ? "camera" : nil, contains(.microphone) ? "microphone" : nil].compactMap(\.self)
    let parts = [devices.isEmpty ? nil : "using your \(devices.joined(separator: " and "))",
                 contains(.screen) ? "sharing your screen" : nil].compactMap(\.self)
    return "is " + parts.joined(separator: " and ")
  }

  fileprivate var stopping: String {
    if contains(.camera) { return "Stop the camera" }
    return contains(.microphone) ? "Stop the microphone" : "Stop sharing your screen"
  }
}

/// Restart to update, in the banner and in Settings (#722, #126, design/restart-downloads): one question for all that
/// would be lost. Return and Escape both cancel.
extension DialogContent {
  private static let installs = "Arkt restarts to install the update."

  public static func restart(losing loss: RestartLoss) -> DialogContent {
    if loss == RestartLoss(downloads: loss.downloads) {
      return restart("Stop \(downloads(loss.downloads)) and restart?",
                     "\(installs) Downloads that haven't finished will stop.",
                     help: "Stops the downloads and restarts Arkt")
    }
    let incognito = loss == RestartLoss(incognitoWindows: loss.incognitoWindows)
    if incognito || loss == RestartLoss(blankWindows: loss.blankWindows) {
      let count = loss.incognitoWindows + loss.blankWindows
      return restart("Close \(loss.lines[0]) and restart?",
                     "\(installs) \(count == 1 ? "Its" : "Their") tabs don\u{2019}t come back.",
                     help: "Closes the \(count == 1 ? "window" : "windows") and restarts Arkt")
    }
    if loss.sites.count == 1, let site = loss.sites.first, loss == RestartLoss(sites: [site]) {
      return restart("\(site.use.stopping) and restart?", "\(installs) \(site.host ?? "A page") \(site.use.doing).",
                     help: "Restarts Arkt")
    }
    return restart("Restart Arkt now?", "\(installs) This will stop:", lines: loss.lines, help: "Restarts Arkt")
  }

  private static func restart(_ title: String, _ body: String, lines: [String] = [], help: String) -> DialogContent {
    DialogContent(title: title, icon: .symbol(SidebarBannerView.updateSymbol), paragraphs: [.init(body)],
                  listItems: lines, primaryTitle: "Restart", cancelTitle: "Cancel", defaultButton: .cancel,
                  isDestructive: true, primaryHelp: help)
  }

  /// Restart while the latest changes cannot be saved (#928).
  public static func restartUnsaved(losing loss: RestartLoss) -> DialogContent {
    let isDownloadsOnly = loss == RestartLoss(downloads: loss.downloads)
    return DialogContent(title: "Your latest changes aren't saved. Restart anyway?",
                         icon: .symbol(SidebarBannerView.updateSymbol),
                         paragraphs: isDownloadsOnly ? stoppingToo(loss.downloads) : [.init("This will stop too:")],
                         listItems: isDownloadsOnly ? [] : loss.lines, primaryTitle: "Restart Anyway",
                         cancelTitle: "Cancel", defaultButton: .cancel, isDestructive: true)
  }
}
