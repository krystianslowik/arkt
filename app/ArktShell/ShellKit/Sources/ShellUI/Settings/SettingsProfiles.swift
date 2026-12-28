import AppKit

/// A profile as Settings > Spaces and Profiles lists it (#611).
public struct SettingsProfile: Equatable, Sendable, Identifiable {
  public var id: String
  public var name: String
  /// The number of its color (`SettingsProfileMonogram.colors`).
  public var color: Int
  /// "Archive Today tabs after", as the pop-up's title.
  public var archiveAfter: String
  /// How many Favorites it has; a folder counts as one.
  public var favorites: Int
  /// A Little Arkt window shows a page of it.
  public var isInLittleArkt: Bool
  /// A download of it is still running.
  public var isDownloading: Bool

  public init(id: String, name: String, color: Int, archiveAfter: String, favorites: Int = 0,
              isInLittleArkt: Bool = false, isDownloading: Bool = false) {
    self.id = id; self.name = name; self.color = color; self.archiveAfter = archiveAfter
    self.favorites = favorites; self.isInLittleArkt = isInLittleArkt; self.isDownloading = isDownloading
  }

  /// The profile that cannot be deleted.
  public static let defaultID = "default"
  public var isDefault: Bool { id == Self.defaultID }
}

/// Why a name cannot be used.
public enum ProfileNameProblem: Equatable, Sendable {
  case empty
  /// Another profile has it, ignoring case; its own spelling.
  case taken(String)

  var text: String {
    switch self {
    case .empty: "A profile needs a name."
    case .taken(let name): "Another profile is called \u{201C}\(name)\u{201D}."
    }
  }
}

/// The profiles behind the pane; the app answers from the sidebar, the archive times and the engine.
@MainActor
public protocol SettingsProfiles: AnyObject {
  /// The engine keeps profiles apart. While false the pane shows nothing about them.
  var isOffered: Bool { get }
  /// Default first, then in the order they were made.
  var profiles: [SettingsProfile] { get }
  /// Why `name` cannot be the name of profile `id`, or of a new one (nil); nil: it can.
  func nameProblem(_ name: String, for id: String?) -> ProfileNameProblem?
  /// Makes a profile without Spaces or Favorites and returns its id; nil for a name that cannot be used.
  func add(name: String) -> String?
  func rename(_ id: String, to name: String)
  /// Sets the archive time of `id`, or of every profile (BH-083).
  func setArchiveAfter(_ title: String, of id: String, everyProfile: Bool)
  /// Gives a Space another profile, after the question on `window` when there is something to ask. `done` is called
  /// once, with the text of a failure.
  func setProfile(of space: SpaceID, to id: String, on window: NSWindow?,
                  done: @escaping @MainActor (_ failure: String?) -> Void)
  /// Deletes `id` with its data; its Favorites go to the Archive. It leaves `profiles` before this returns. The task
  /// answers false when it could not be deleted; it is back then.
  func delete(_ id: String) -> Task<Bool, Never>
  /// Hears changes made elsewhere (a Space, a download) until the answer is released.
  func observe(_ handler: @escaping @MainActor () -> Void) -> SidebarObservation
}

// MARK: - Words (design/profiles/README.md)

/// The pane's sentences about a profile and the Spaces that use it.
struct ProfileUse: Equatable {
  /// The names of the Spaces, in sidebar order.
  var spaces: [String]
  var isInLittleArkt = false
  var isDownloading = false

  init(_ profile: SettingsProfile, spaces: [SettingsSpaceSummary]) {
    self.spaces = spaces.filter { $0.profile == profile.id }.map(\.title)
    (isInLittleArkt, isDownloading) = (profile.isInLittleArkt, profile.isDownloading)
  }

  /// "Used by Personal and Reading"; from six Spaces on five names "and 3 more".
  var line: String {
    guard let last = spaces.last else { return "Not used by a Space" }
    if spaces.count == 1 { return "Used by \(last)" }
    if spaces.count > 5 { return "Used by \(spaces.prefix(5).joined(separator: ", ")) and \(spaces.count - 5) more" }
    return "Used by \(spaces.dropLast().joined(separator: ", ")) and \(last)"
  }

  /// Why the profile cannot be deleted now, one reason at a time; nil: it can.
  var reasonToKeep: String? {
    if spaces.count == 1 { return "Used by \(spaces[0]). Give that Space another profile first." }
    if !spaces.isEmpty { return "Used by \(spaces.count) Spaces. Give them another profile first." }
    if isInLittleArkt { return "Open in a Little Arkt window. Close it first." }
    return isDownloading ? "A download is still running. Wait for it or cancel it first." : nil
  }
}

@MainActor
enum ProfileDialogs {
  /// Before a profile is deleted. Return presses nothing.
  static func delete(_ profile: SettingsProfile) -> DialogContent {
    var paragraphs = [DialogContent.Paragraph(
      "Its history, cookies, passwords and extensions are removed from this Mac. This cannot be undone.")]
    if profile.favorites == 1 {
      paragraphs.append(.init("Its Favorite moves to the Archive."))
    } else if profile.favorites > 1 {
      paragraphs.append(.init("Its \(profile.favorites) Favorites move to the Archive."))
    }
    return DialogContent(title: "Delete the profile \u{201C}\(profile.name)\u{201D}?", paragraphs: paragraphs,
                         primaryTitle: "Delete Profile", cancelTitle: "Cancel", defaultButton: .none,
                         isDestructive: true, primaryHelp: "Deletes the profile")
  }

  static func notDeleted(_ name: String) -> DialogContent {
    DialogContent(title: "The profile \u{201C}\(name)\u{201D} wasn't deleted",
                  paragraphs: [.init("Close the windows that use it, then try again.")], primaryTitle: "OK")
  }

  static func failure(_ text: String) -> DialogContent { DialogContent(title: text, primaryTitle: "OK") }

  static let everyProfile = "All Profiles", onlyThis = "Only This Profile"

  /// Before the archive time changes, when another profile has another time (BH-083). Return changes the least.
  /// `others`: how many profiles there are besides `name`.
  static func archiveTime(_ time: String, of name: String, others: Int) -> DialogContent {
    let title = time == "Never" ? "Turn off archiving for every profile?" : "Use \(time) for every profile?"
    let rest = others == 1 ? "the other one" : "the other \(others)"
    return DialogContent(title: title,
                         paragraphs: [.init("You changed it for \(name). All Profiles changes \(rest) as well.")],
                         primaryTitle: onlyThis, secondaryTitle: everyProfile, cancelTitle: "Cancel",
                         width: SettingsWindowController.resetSettingsWidth)        // three buttons in a row
  }
}
