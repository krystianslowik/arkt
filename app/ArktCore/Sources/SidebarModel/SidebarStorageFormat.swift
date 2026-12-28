import Foundation

/// Arkt's on-disk sidebar format.
///
/// Version 1 is nested: each Space carries its pinned and Today trees, and Favorites are listed per profile, so a
/// file cannot express a parent link that disagrees with child order. Decoding rebuilds the sidebar through
/// `addSpace(_:)` and `insert(_:in:at:)`, which enforce every model invariant and keep ids.
/// Deterministic: arrays follow model order, favorites are sorted by profile and keys are sorted. Dates are Double
/// seconds since 2001-01-01 (Swift's default, also Arc's), written in shortest round-trip form.
///
/// Version policy: a document is written as `currentVersion`. A newer version (written by a later Arkt) or an
/// unknown one throws `SidebarDocumentError.unsupportedVersion` and is never read on a best-effort basis, so an older
/// build cannot silently drop data it does not understand. Any new field, even an optional one, requires a version
/// bump; a new version gets a new frozen fixture and an explicit migration from the older versions.
///
/// Version 2 adds `Space.icon` (`SpaceIcon`'s tagged shape). Version 1 is the same document without that field:
/// decoding it leaves every icon nil and is the whole migration. Nothing else is rewritten. An `icon` key inside a
/// version 1 document is not part of version 1 and is ignored, never read as a version 2 icon.
///
/// Version 3 adds `SpaceTheme.noiseFactor` and `SpaceTheme.opacity`, both always written. Versions 1 and 2 decode
/// their themes through the older shape (`SpaceThemeV2`): `noiseFactor` takes `SpaceTheme.defaultNoiseFactor` (0.5
/// with a texture, 0 without) and `opacity` 1, so every stored theme draws as it did. Those keys inside an older
/// document are ignored.
///
/// Version 4 adds an optional node custom icon. Versions 1 through 3 decode nodes through the old shape,
/// ignoring any icon key and migrating every override to nil.
///
/// Version 5 adds `SplitItem.title` (#787), written only when a split has a name. Versions 1 to 4 have no split
/// titles: decoding them leaves every split unnamed, and a split `title` key inside one is ignored.
///
/// Version 6 adds four optional theme fields that an import sets (#624): `SpaceTheme.intensity`, `isVibrant`,
/// `translucencyStyle` and `contentAppearance`, each written only when set. Versions 3 to 5 decode their themes
/// through the older shape (`SpaceThemeV5`): the fields stay nil and nothing else changes. Those keys inside an older
/// document are ignored.
///
/// Version 7 adds `profiles` (#611): the id, name and color number of every profile, in order. Versions 1 to 6 only
/// name a profile's id in each Space and in `favorites`. The migration gives them the Default profile, and any other id
/// they name an entry of its own, named after the id; no Space or Favorite changes. A `profiles` key inside an older
/// document is ignored. A version 7 document is read the same way where its list lacks an entry. A second entry with
/// the same id is skipped, a name that is there twice gets a number, and a missing name or an unknown color is filled
/// in: none of these is a reason to refuse the sidebar.
///
/// Version 8 adds `Space.keptTheme` (#1271), written only when a Space has one. Versions 1 to 7 have none: decoding
/// them leaves it nil, and a `keptTheme` key inside one is ignored.
///
/// Equality: two stored documents hold the same sidebar when their decoded values are equal. Byte equality is only a
/// fast path (the encoding is deterministic for a given build), never the definition.
///
/// Nesting: `JSONDecoder`'s own nesting limit bounds the recursion while parsing and decoding a file; the model's
/// `Sidebar.maximumNestingDepth`, enforced by `insert`, bounds how deep the decoded tree may be, and is reported as
/// `.invalidTree(.nestingTooDeep(id))`.
public enum SidebarStorageFormat {
  public static let currentVersion = 8

  /// Documents this build reads. Version 1 migrates by leaving `Space.icon` nil (the field did not exist); versions
  /// 1 and 2 give themes the version 3 defaults; versions 1 to 4 leave splits unnamed; versions 1 to 5
  /// leave the imported theme fields nil; versions 1 to 6 get their profile list; versions 1 to
  /// 7 have no kept theme. `SidebarStorageFormat` versions only
  /// the sidebar document; archived
  /// `NodeSnapshot`s carry no Space data and are versioned on their own (`ArchiveStore.snapshotFormatVersion`).
  public static let readableVersions: Set<Int> = [1, 2, 3, 4, 5, 6, 7, 8]

  /// Same value as `Sidebar.maximumNestingDepth`, the model invariant that decoding enforces through `insert`.
  public static let maximumNestingDepth = Sidebar.maximumNestingDepth

  /// A fresh encoder with the canonical settings. Not stored: `JSONEncoder` is not `Sendable`.
  public static func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .deferredToDate
    return encoder
  }

  public static func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .deferredToDate
    return decoder
  }

  public static func encode(_ sidebar: Sidebar) throws -> Data { try makeEncoder().encode(sidebar) }
  public static func decode(_ data: Data) throws -> Sidebar { try makeDecoder().decode(Sidebar.self, from: data) }
}

public enum SidebarDocumentError: Error, Hashable, Sendable {
  /// Written by a newer (or unknown) format. Never guessed at.
  case unsupportedVersion(Int)
  /// The same profile appears twice in `favorites`.
  case duplicateFavoritesProfile(String)
  /// The tree breaks a model rule (duplicate id, a folder in a split, children under a tab, ...).
  case invalidTree(SidebarError)
}

private struct LegacyNode: Decodable {
  var id: NodeID
  var kind: NodeKind
  var createdAt: Date
  var children: [LegacyNode]

  var snapshot: NodeSnapshot {
    NodeSnapshot(id: id, kind: kind, createdAt: createdAt, children: children.map(\.snapshot))
  }
}

private struct SpaceEntry: Codable {
  var space: Space
  var pinned: [NodeSnapshot]
  var today: [NodeSnapshot]
}

/// A Space theme as versions 1 and 2 store it: no `noiseFactor`, no `opacity`. Read only.
private struct SpaceThemeV2: Decodable {
  var baseColors: [RGBA]
  var overlayColors: [RGBA]
  var texture: String?
  var isDark: Bool

  /// The migration: the defaults the theme drew with before the fields were stored.
  var theme: SpaceTheme {
    SpaceTheme(baseColors: baseColors, overlayColors: overlayColors, texture: texture, isDark: isDark)
  }
}

/// A version 1 Space entry. Read only; this build writes `currentVersion`.
private struct SpaceEntryV1: Decodable {
  struct SpaceV1: Decodable {
    var id: SpaceID
    var title: String
    var profile: String
    var theme: SpaceThemeV2?
  }

  var space: SpaceV1
  var pinned: [LegacyNode]
  var today: [LegacyNode]

  var entry: SpaceEntry {
    SpaceEntry(
      space: Space(id: space.id, title: space.title, profile: space.profile, theme: space.theme?.theme, icon: nil),
      pinned: pinned.map(\.snapshot), today: today.map(\.snapshot))
  }
}

/// A version 2 Space entry: the icon, and the older theme shape. Read only.
private struct SpaceEntryV2: Decodable {
  struct SpaceV2: Decodable {
    var id: SpaceID
    var title: String
    var profile: String
    var theme: SpaceThemeV2?
    var icon: SpaceIcon?
  }

  var space: SpaceV2
  var pinned: [LegacyNode]
  var today: [LegacyNode]

  var entry: SpaceEntry {
    SpaceEntry(
      space: Space(id: space.id, title: space.title, profile: space.profile, theme: space.theme?.theme,
                   icon: space.icon),
      pinned: pinned.map(\.snapshot), today: today.map(\.snapshot))
  }
}

/// A Space theme as versions 3 to 5 store it: without the imported fields of version 6. Read only.
private struct SpaceThemeV5: Decodable {
  var baseColors: [RGBA]
  var overlayColors: [RGBA]
  var texture: String?
  var noiseFactor: Double
  var opacity: Double
  var isDark: Bool

  /// The migration: the imported fields stay nil.
  var theme: SpaceTheme {
    SpaceTheme(baseColors: baseColors, overlayColors: overlayColors, texture: texture, noiseFactor: noiseFactor,
               opacity: opacity, isDark: isDark)
  }
}

/// A Space as versions 3 to 5 store it. Read only.
private struct SpaceV5: Decodable {
  var id: SpaceID
  var title: String
  var profile: String
  var theme: SpaceThemeV5?
  var icon: SpaceIcon?

  var space: Space { Space(id: id, title: title, profile: profile, theme: theme?.theme, icon: icon) }
}

/// A version 3 Space entry: nodes without icons. Read only.
private struct SpaceEntryV3: Decodable {
  var space: SpaceV5
  var pinned: [LegacyNode]
  var today: [LegacyNode]

  var entry: SpaceEntry {
    SpaceEntry(space: space.space, pinned: pinned.map(\.snapshot), today: today.map(\.snapshot))
  }
}

/// A version 4 or 5 Space entry. Read only.
private struct SpaceEntryV5: Decodable {
  var space: SpaceV5
  var pinned: [NodeSnapshot]
  var today: [NodeSnapshot]

  var entry: SpaceEntry { SpaceEntry(space: space.space, pinned: pinned, today: today) }
}

/// A version 6 or 7 Space entry: no kept theme. Read only.
private struct SpaceEntryV7: Decodable {
  struct SpaceV7: Decodable {
    var id: SpaceID
    var title: String
    var profile: String
    var theme: SpaceTheme?
    var icon: SpaceIcon?
  }

  var space: SpaceV7
  var pinned: [NodeSnapshot]
  var today: [NodeSnapshot]

  var entry: SpaceEntry {
    SpaceEntry(
      space: Space(id: space.id, title: space.title, profile: space.profile, theme: space.theme, icon: space.icon),
      pinned: pinned, today: today)
  }
}

private struct FavoritesEntryLegacy: Decodable {
  var profile: String
  var items: [LegacyNode]
  var entry: FavoritesEntry { FavoritesEntry(profile: profile, items: items.map(\.snapshot)) }
}

/// An entry of `profiles`. Always written in full; a missing name or color is not a reason to refuse it.
private struct ProfileEntry: Codable {
  var id: ProfileID
  var name: String?
  var color: Int?
}

private struct FavoritesEntry: Codable {
  var profile: String
  var items: [NodeSnapshot]
}

extension Sidebar: Codable {
  private enum CodingKeys: String, CodingKey { case version, profiles, spaces, favorites }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let version = try container.decode(Int.self, forKey: .version)
    guard SidebarStorageFormat.readableVersions.contains(version) else {
      throw SidebarDocumentError.unsupportedVersion(version)
    }
    // Older Spaces decode through their own shapes: an `icon` key in a version 1 document, or a theme's
    // `noiseFactor` or `opacity` in a version 1 or 2 document, or its version 6 fields in a version 3 to 5 document,
    // or a `keptTheme` in a version 1 to 7 document, is never read, whatever it holds.
    let spaces: [SpaceEntry] = switch version {
    case 1: try container.decode([SpaceEntryV1].self, forKey: .spaces).map(\.entry)
    case 2: try container.decode([SpaceEntryV2].self, forKey: .spaces).map(\.entry)
    case 3: try container.decode([SpaceEntryV3].self, forKey: .spaces).map(\.entry)
    case 4, 5: try container.decode([SpaceEntryV5].self, forKey: .spaces).map(\.entry)
    case 6, 7: try container.decode([SpaceEntryV7].self, forKey: .spaces).map(\.entry)
    default: try container.decode([SpaceEntry].self, forKey: .spaces)
    }
    let favorites = version < 4
      ? try container.decode([FavoritesEntryLegacy].self, forKey: .favorites).map(\.entry)
      : try container.decode([FavoritesEntry].self, forKey: .favorites)
    // Split titles arrived in version 5: an older document's trees are read without them. Version 4 node icons
    // survive the strip, which clears only split titles.
    let readsSplitTitles = version >= 5
    func tree(_ snapshot: NodeSnapshot) -> NodeSnapshot {
      readsSplitTitles ? snapshot : snapshot.withoutSplitTitles()
    }
    var sidebar = Sidebar()
    if version >= 7 {
      let stored = try container.decode([ProfileEntry].self, forKey: .profiles)
      let own = stored.first { $0.id == Profile.defaultID }
      sidebar.profiles = []
      sidebar.addProfile(id: Profile.defaultID, name: own?.name ?? Profile.default.name, color: own?.color)
      for entry in stored { sidebar.addProfile(id: entry.id, name: entry.name ?? entry.id, color: entry.color) }
    }
    var profiles: Set<String> = []
    do {
      for entry in spaces {
        try sidebar.addSpace(entry.space)
        for snapshot in entry.pinned { try sidebar.insert(tree(snapshot), in: .pinned(entry.space.id)) }
        for snapshot in entry.today { try sidebar.insert(tree(snapshot), in: .today(entry.space.id)) }
      }
      for entry in favorites {
        guard profiles.insert(entry.profile).inserted else {
          throw SidebarDocumentError.duplicateFavoritesProfile(entry.profile)
        }
        for snapshot in entry.items {
          try sidebar.insert(tree(snapshot), in: .favorites(profile: entry.profile))
        }
      }
    } catch let error as SidebarError {
      throw SidebarDocumentError.invalidTree(error)
    }
    self = sidebar
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(SidebarStorageFormat.currentVersion, forKey: .version)
    try container.encode(
      profiles.map { ProfileEntry(id: $0.id, name: $0.name, color: $0.color) }, forKey: .profiles)
    let spaceEntries = spaceOrder.compactMap { id in
      spaces[id].map { SpaceEntry(space: $0, pinned: trees(in: .pinned(id)), today: trees(in: .today(id))) }
    }
    try container.encode(spaceEntries, forKey: .spaces)
    let favoritesProfiles = Set(childOrder.keys.compactMap { location -> String? in
      if case .favorites(let profile) = location { return profile }
      return nil
    }).sorted()
    try container.encode(
      favoritesProfiles.map { FavoritesEntry(profile: $0, items: trees(in: .favorites(profile: $0))) },
      forKey: .favorites)
  }

  /// As they are written: the tabs in the model keep a user name and password in their address, the file has neither.
  private func trees(in location: Location) -> [NodeSnapshot] {
    children(of: location).compactMap { snapshot(of: $0)?.withoutUsersAndPasswords() }
  }
}
