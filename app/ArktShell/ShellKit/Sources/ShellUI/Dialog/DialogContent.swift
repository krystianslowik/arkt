import Foundation
import Motion
import QuartzCore

/// What a dialog says and asks (docs/design/alerts-sheets-toasts.md, section 3.1): the shell's twin of the engine's
/// `ArktDialogSheetContent`, so Delete Space, the launch alerts and later confirmations share one look with the
/// engine's prompts. One content model, three hosts (`DialogSheet`, `DialogPanel`, `DialogAlert`).
///
/// The checkbox is for the extension remove sheet's Report abuse (#720). The text field and the
/// capped, scrolling body are for a page's `prompt()` and long `alert()` messages (#400); stacked buttons, a neutral
/// primary, Escape dismissing and the input protection are for a site's permission request (#400).
public struct DialogContent: Equatable, Sendable {
  public enum Icon: Equatable, Sendable {
    case none
    /// The plain app icon at 56 pt, no badge, its clear space kept (decision 5).
    case appIcon
    /// A Space's theme swatch (its gradient stops) with its mark: the Space Delete Space removes.
    case spaceSwatch(colors: [RGBA], isDark: Bool, mark: SpaceIconInfo?)
    /// A neutral tile with an SF Symbol: the dangerous-file sheet's warning.
    case symbol(String)
    /// An image (PNG or any format `NSImage` reads) in a rounded tile: an extension's icon (#720).
    case image(Data)
  }

  /// Where the icon sits: beside the title (32 pt, body indented under the title) or stacked above it (the app-modal
  /// alert, as in system alerts).
  public enum IconPlacement: Equatable, Sendable { case beside, stacked }

  public struct Paragraph: Equatable, Sendable {
    public var text: String
    /// Drawn in `secondaryText` (a counts line, an error code).
    public var isSecondary: Bool

    public init(_ text: String, secondary: Bool = false) {
      self.text = text
      isSecondary = secondary
    }
  }

  /// The button Return presses; `.none`: Return presses nothing.
  public enum DefaultButton: Equatable, Sendable { case none, primary, cancel }

  /// A checkbox under the body (the remove sheet's Report abuse); its state is read when the dialog is answered.
  public struct Checkbox: Equatable, Sendable {
    public var title: String
    public var isOn: Bool

    public init(_ title: String, isOn: Bool = false) {
      self.title = title
      self.isOn = isOn
    }
  }

  /// How a dialog was answered.
  public enum Answer: Equatable, Sendable { case primary, secondary, cancel }

  /// A one-line text field under the body (a page's `prompt()`); focus starts in it, with its text selected.
  public struct Input: Equatable, Sendable {
    public var text: String
    /// What VoiceOver calls the field.
    public var accessibilityLabel: String

    public init(text: String, accessibilityLabel: String) {
      self.text = text
      self.accessibilityLabel = accessibilityLabel
    }
  }

  public var title: String
  /// The most lines the title wraps to before it truncates; 0: as many as it needs.
  public var titleMaxLines: Int
  public var icon: Icon
  public var iconPlacement: IconPlacement
  public var subtitle: String?
  public var paragraphs: [Paragraph]
  public var listHeading: String?
  public var listItems: [String]
  /// A quiet text link at the footer's leading edge (Show Data Folder); it does not answer the dialog.
  public var footerLink: String?
  /// The footer link is a quiet red text link (Keep Anyway), not the neutral one.
  public var footerLinkIsDestructive: Bool
  /// The answer that continues, on the trailing edge: mustard, or a quiet red title when `isDestructive`.
  public var primaryTitle: String
  /// A third answer between cancel and primary.
  public var secondaryTitle: String?
  public var cancelTitle: String?
  public var defaultButton: DefaultButton
  /// A neutral pill with a `destructiveText` title, never the Return key.
  public var isDestructive: Bool
  /// Escape answers cancel (or dismisses when there is no cancel button).
  public var escapeAnswersCancel: Bool
  /// VoiceOver help on the primary button ("Deletes the Space").
  public var primaryHelp: String?
  public var width: CGFloat
  public var input: Input?
  public var checkbox: Checkbox?
  /// The body (all paragraphs) scrolls inside this height when it needs more; nil: it takes the height it needs.
  public var bodyMaxHeight: CGFloat?
  /// Full-width pills one above the other, primary first (a permission request: the answers carry equal weight).
  public var stackedButtons: Bool
  /// The primary is a neutral pill, not the mustard one: the dialog does not steer toward it.
  public var neutralPrimary: Bool
  /// Escape closes the dialog without an answer (`DialogPanel.onDismiss`), not as Cancel.
  public var escapeDismisses: Bool
  /// Seconds after the dialog appears in which button presses and Return are ignored; 0: none.
  public var inputProtection: TimeInterval

  public init(title: String, icon: Icon = .none, iconPlacement: IconPlacement = .beside, subtitle: String? = nil,
              paragraphs: [Paragraph] = [], listHeading: String? = nil, listItems: [String] = [],
              footerLink: String? = nil, footerLinkIsDestructive: Bool = false, primaryTitle: String, secondaryTitle: String? = nil,
              cancelTitle: String? = nil, defaultButton: DefaultButton = .primary, isDestructive: Bool = false,
              escapeAnswersCancel: Bool = true, primaryHelp: String? = nil, width: CGFloat = 420,
              input: Input? = nil, checkbox: Checkbox? = nil, titleMaxLines: Int = 0,
              bodyMaxHeight: CGFloat? = nil, stackedButtons: Bool = false,
              neutralPrimary: Bool = false, escapeDismisses: Bool = false, inputProtection: TimeInterval = 0) {
    self.title = title
    self.titleMaxLines = titleMaxLines
    self.icon = icon
    self.iconPlacement = iconPlacement
    self.subtitle = subtitle
    self.paragraphs = paragraphs
    self.listHeading = listHeading
    self.listItems = listItems
    self.footerLink = footerLink
    self.footerLinkIsDestructive = footerLinkIsDestructive
    self.primaryTitle = primaryTitle
    self.secondaryTitle = secondaryTitle
    self.cancelTitle = cancelTitle
    // A destructive primary never takes Return (section 3.2).
    self.defaultButton = isDestructive && defaultButton == .primary ? .none : defaultButton
    self.isDestructive = isDestructive
    self.escapeAnswersCancel = escapeAnswersCancel
    self.primaryHelp = primaryHelp
    self.width = width
    self.input = input
    self.checkbox = checkbox
    self.bodyMaxHeight = bodyMaxHeight
    self.stackedButtons = stackedButtons
    self.neutralPrimary = neutralPrimary
    self.escapeDismisses = escapeDismisses
    self.inputProtection = inputProtection
  }

  /// What VoiceOver speaks when the dialog appears: the title, then the list as items ("example.com wants to: Use your
  /// camera, Use your microphone"); the title alone when there is no list.
  public var announcement: String {
    listItems.isEmpty ? title : "\(title): \(listItems.joined(separator: ", "))"
  }

  /// The body as VoiceOver describes the dialog: the paragraphs in order, then the list heading and its items, which
  /// are separated by commas so they do not run into one sentence.
  public var accessibilityDescription: String {
    var parts = paragraphs.map(\.text)
    if let listHeading { parts.append(listHeading) }
    if !listItems.isEmpty { parts.append(listItems.joined(separator: ", ")) }
    return parts.joined(separator: " ")
  }
}

// MARK: - Launch alerts (section 3.4)

extension DialogContent {
  /// The launch failed: Try Again (Return), Quit, and Show Data Folder as the footer link (decision 4). `errorCode`
  /// is the error's type and code, never a path.
  public static func launchFailure(errorCode: String) -> DialogContent {
    DialogContent(title: "Arkt couldn't open its data", icon: .appIcon, iconPlacement: .stacked,
                  paragraphs: [.init("Nothing was changed. Try again, or show the data folder."),
                               .init("Error: \(errorCode)", secondary: true)],
                  footerLink: "Show Data Folder", primaryTitle: "Try Again", cancelTitle: "Quit",
                  defaultButton: .primary, escapeAnswersCancel: false)
  }

  /// The data was written by a newer Arkt: Quit only.
  public static let newerSchema = DialogContent(
    title: "This data was saved by a newer version of Arkt", icon: .appIcon, iconPlacement: .stacked,
    paragraphs: [.init("Update Arkt to open it. Nothing was changed.")], primaryTitle: "Quit",
    defaultButton: .primary, escapeAnswersCancel: false)
}

// MARK: - Crash report ask (#129)

extension DialogContent {
  /// The one-time ask on the launch after a crash, with the switch off: Send (Return) opens the report as a GitHub
  /// issue once, Always Send turns the switch on, Don't Send (Escape) deletes the report. Every answer ends the ask.
  public static let crashReportAsk = DialogContent(
    title: "Arkt quit unexpectedly. Send a report?", icon: .appIcon, iconPlacement: .stacked,
    paragraphs: [
      .init("The report has no web addresses, page titles, file paths or names. "
        + "Nothing is sent until you review it in your browser."),
      .init("You can change this in Settings, under Privacy.", secondary: true),
    ],
    primaryTitle: "Send", secondaryTitle: "Always Send", cancelTitle: "Don't Send",
    defaultButton: .primary, escapeAnswersCancel: true)
}

// MARK: - Quitting (#928, design/quitting)

extension DialogContent {
  /// A quit while "Warn before quitting" is on (#487, BH-177): Quit (Return) continues, Cancel (Escape) leaves the app
  /// running.
  public static let quitWarning = warning([.init("A window is still open.")])
  /// The same with no window open.
  public static let quitWarningWithoutWindow = warning([])

  private static func warning(_ paragraphs: [Paragraph]) -> DialogContent {
    DialogContent(title: "Quit Arkt?", icon: .appIcon, iconPlacement: .stacked, paragraphs: paragraphs,
                  primaryTitle: "Quit", cancelTitle: "Cancel", defaultButton: .primary, escapeAnswersCancel: true)
  }

  /// A quit while the latest changes cannot be saved (#1069): Quit Anyway loses them, so Return and Escape cancel.
  public static func quitUnsaved(stoppingDownloads count: Int = 0) -> DialogContent {
    DialogContent(title: "Your latest changes aren't saved. Quit anyway?", icon: .appIcon, iconPlacement: .stacked,
                  paragraphs: stoppingToo(count), primaryTitle: "Quit Anyway", cancelTitle: "Cancel",
                  defaultButton: .cancel, isDestructive: true, escapeAnswersCancel: true)
  }

  /// A quit while `count` downloads run or are paused. Quit stops them, so Return and Escape both cancel.
  public static func quit(stoppingDownloads count: Int) -> DialogContent {
    DialogContent(title: "Stop \(downloads(count)) and quit?", icon: .appIcon, iconPlacement: .stacked,
                  paragraphs: [.init("Downloads that haven't finished will stop.")],
                  primaryTitle: "Quit", cancelTitle: "Cancel", defaultButton: .cancel, isDestructive: true,
                  escapeAnswersCancel: true, primaryHelp: "Stops the downloads and quits Arkt")
  }

  /// The last Incognito window closes while `count` downloads from Incognito run or are paused (#557). Close stops
  /// them, so Return and Escape both keep the window.
  public static func closeIncognito(stoppingDownloads count: Int) -> DialogContent {
    DialogContent(title: "Stop \(downloads(count)) and close?", icon: .symbol("eyeglasses"),
                  paragraphs: [.init("This is the last Incognito window. "
                    + "Incognito downloads that haven't finished will stop.")],
                  primaryTitle: "Close", cancelTitle: "Keep", defaultButton: .cancel, isDestructive: true,
                  primaryHelp: "Stops the downloads and closes the window")
  }

  private static func downloads(_ count: Int) -> String { "\(count) \(count == 1 ? "download" : "downloads")" }

  /// The line under "aren't saved" when downloads would stop as well; none without one.
  private static func stoppingToo(_ count: Int) -> [Paragraph] {
    guard count > 0 else { return [] }
    return [.init("\(downloads(count)) that \(count == 1 ? "hasn't" : "haven't") finished will stop too.")]
  }
}

// MARK: - The update banner's Restart (#722, design/restart-downloads)

extension DialogContent {
  /// Restart while `count` downloads run or are paused. Restart stops them, so Return and Escape both cancel.
  public static func restart(stoppingDownloads count: Int) -> DialogContent {
    DialogContent(title: "Stop \(downloads(count)) and restart?", icon: .symbol(SidebarBannerView.updateSymbol),
                  paragraphs: [.init("Arkt restarts to install the update. "
                    + "Downloads that haven't finished will stop.")],
                  primaryTitle: "Restart", cancelTitle: "Cancel", defaultButton: .cancel, isDestructive: true,
                  primaryHelp: "Stops the downloads and restarts Arkt")
  }

  /// Restart while the latest changes cannot be saved (#928).
  public static func restartUnsaved(stoppingDownloads count: Int) -> DialogContent {
    DialogContent(title: "Your latest changes aren't saved. Restart anyway?",
                  icon: .symbol(SidebarBannerView.updateSymbol), paragraphs: stoppingToo(count),
                  primaryTitle: "Restart Anyway", cancelTitle: "Cancel", defaultButton: .cancel, isDestructive: true)
  }
}

// MARK: - Motion (section 7)

/// Dialog motion as data. AppKit animates the window sheet; the app-modal alert grows from its center on `firmFast`,
/// the anchored panel from its top-leading corner. Transform and opacity on the content layer only; Reduce Motion
/// keeps a 0.15 s fade.
public enum DialogMotion {
  public struct Step: Equatable, Sendable {
    public var scale: CGFloat
    /// Points down (positive) or up (negative) from the resting place, where the entrance starts.
    public var offsetY: CGFloat
    /// Nil: no transform motion.
    public var spring: SpringParameters?
    public var fadeDuration: CFTimeInterval
  }

  private static let reducedFade = Step(scale: 1, offsetY: 0, spring: nil, fadeDuration: 0.15)

  public static func alertIn(reduceMotion: Bool) -> Step {
    reduceMotion ? reducedFade
      : Step(scale: 0.96, offsetY: 0, spring: SpringPreset.firmFast.parameters, fadeDuration: 0.18)
  }

  public static func panelIn(reduceMotion: Bool) -> Step {
    reduceMotion ? reducedFade
      : Step(scale: 0.97, offsetY: -4, spring: SpringPreset.firmFast.parameters, fadeDuration: 0.16)
  }

  /// The panel's exit fade; 0 (instant) when the keyboard answered it or under Reduce Motion.
  public static func panelOut(keyboard: Bool, reduceMotion: Bool) -> CFTimeInterval {
    keyboard || reduceMotion ? 0 : 0.10
  }

  /// The layer transform that scales by `scale` about `pivot` (in the layer's bounds) and moves it `offsetY` points
  /// along its own y axis, for a layer whose anchor point is `layerAnchor`.
  public static func transform(scale: CGFloat, offsetY: CGFloat, about pivot: CGPoint, bounds: CGRect,
                               layerAnchor: CGPoint) -> CATransform3D {
    guard scale != 1 || offsetY != 0 else { return CATransform3DIdentity }
    let px = pivot.x - layerAnchor.x * bounds.width
    let py = pivot.y - layerAnchor.y * bounds.height
    var t = CATransform3DMakeTranslation(px, py + offsetY, 0)
    t = CATransform3DScale(t, scale, scale, 1)
    return CATransform3DTranslate(t, -px, -py, 0)
  }

  /// Strong ease-out (the design system's `--ease-out`).
  static var easeOut: CAMediaTimingFunction { MotionCurve.strongEaseOut.timingFunction }
}
