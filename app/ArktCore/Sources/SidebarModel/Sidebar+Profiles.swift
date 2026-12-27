import Foundation

/// What Spaces, Favorites, archive entries and archive thresholds store to name a profile. It never changes, so a
/// rename touches none of them.
public typealias ProfileID = String

/// A browser profile (BH-034, BH-178, BH-179): one or more Spaces use it, and it owns their Favorites and their archive
/// threshold.
///
/// Nothing in the app may show profiles while the engine has only one: a profile that does not keep cookies apart would
/// promise what it does not do (#611, #101).
public struct Profile: Hashable, Sendable, Identifiable {
  public static let defaultID: ProfileID = "default"
  public static let `default` = Profile(id: defaultID, name: "Default", color: 0)
  /// How many colors there are. Which ones is the shell's choice.
  public static let colorCount = 8

  public let id: ProfileID
  public internal(set) var name: String
  /// The number of its color, `0..<colorCount`. Given once, so it stays when the profile is renamed.
  public internal(set) var color: Int

  public init(id: ProfileID, name: String, color: Int) {
    self.id = id
    self.name = name
    self.color = color
  }
}

public enum ProfileError: Error, Hashable, Sendable {
  case unknownProfile(ProfileID)
  /// The name is empty or only spaces.
  case emptyName
  /// This other profile has the name already, ignoring case and spaces at the ends.
  case nameTaken(by: ProfileID)
  /// The Default profile cannot be deleted (BH-178).
  case isDefault
  /// Spaces still use the profile (BH-178). Carries them in sidebar order.
  case usedBySpaces([SpaceID])
  /// The profile still has this many Favorites. `Archiver.removeProfile` archives them first.
  case hasFavorites(Int)
}

extension Sidebar {
  public func profile(_ id: ProfileID) -> Profile? { profiles.first { $0.id == id } }

  public func hasProfile(_ id: ProfileID) -> Bool { profile(id) != nil }

  /// Adds a profile without Spaces or Favorites, in the least used color. The name is trimmed.
  @discardableResult
  public mutating func addProfile(name: String) throws -> ProfileID {
    let profile = Profile(id: UUID().uuidString, name: try checkedName(name, for: nil), color: leastUsedColor)
    profiles.append(profile)
    return profile.id
  }

  /// The Default profile can be renamed too; its id stays.
  public mutating func renameProfile(_ id: ProfileID, to name: String) throws {
    guard let index = profiles.firstIndex(where: { $0.id == id }) else { throw ProfileError.unknownProfile(id) }
    profiles[index].name = try checkedName(name, for: id)
  }

  /// Throws the reason why profile `id` cannot be deleted, other than its Favorites (BH-178).
  public func checkRemovable(_ id: ProfileID) throws {
    guard hasProfile(id) else { throw ProfileError.unknownProfile(id) }
    guard id != Profile.defaultID else { throw ProfileError.isDefault }
    let users = spaceOrder.filter { spaces[$0]?.profile == id }
    guard users.isEmpty else { throw ProfileError.usedBySpaces(users) }
  }

  /// Deletes a profile without Spaces or Favorites. The sidebar is unchanged on throw. `Archiver.removeProfile` also
  /// takes one with Favorites.
  public mutating func removeProfile(_ id: ProfileID) throws {
    try checkRemovable(id)
    let favorites = children(of: .favorites(profile: id)).count
    guard favorites == 0 else { throw ProfileError.hasFavorites(favorites) }
    profiles.removeAll { $0.id == id }
  }

  /// Adds a profile that old data or an import names; an entry with this id stays as it is. Never refused, which would
  /// lose its Spaces or Favorites: a name that is taken gets a number, an empty one becomes "Profile". A missing or
  /// unknown `color` becomes the least used one.
  public mutating func addProfile(id: ProfileID, name: String, color: Int? = nil) {
    guard !hasProfile(id) else { return }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let base = trimmed.isEmpty ? "Profile" : trimmed
    var distinct = base
    var number = 1
    while holder(ofName: distinct) != nil {
      number += 1
      distinct = "\(base) \(number)"
    }
    let known = color.flatMap { (0..<Profile.colorCount).contains($0) ? $0 : nil }
    profiles.append(Profile(id: id, name: distinct, color: known ?? leastUsedColor))
  }

  /// What a crash report must not say (#129, #611): the names of the Spaces and the profiles, and the profiles' ids.
  /// Not Default's id, nor its name until the user changes it: they are no user's text, and taking them out would tear
  /// up ordinary words.
  public var namesToRedact: [String] {
    let named = profiles.filter { $0.name != Profile.default.name || $0.id != Profile.defaultID }
    let ids = (profiles.map(\.id) + spaces.values.map(\.profile)).filter { $0 != Profile.defaultID }
    return spaces.values.map(\.title) + named.map(\.name) + ids
  }

  /// The lowest number first.
  private var leastUsedColor: Int {
    let uses = Dictionary(grouping: profiles, by: \.color).mapValues(\.count)
    return (0..<Profile.colorCount).min { (uses[$0, default: 0], $0) < (uses[$1, default: 0], $1) } ?? 0
  }

  private func holder(ofName name: String) -> ProfileID? {
    profiles.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }?.id
  }

  private func checkedName(_ name: String, for id: ProfileID?) throws -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw ProfileError.emptyName }
    if let holder = holder(ofName: trimmed), holder != id { throw ProfileError.nameTaken(by: holder) }
    return trimmed
  }
}
