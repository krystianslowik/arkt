import Foundation
import Testing
import SidebarModel

struct SidebarStorageFormatTests {
  static func fixtureData() throws -> Data {
    let url = try #require(Bundle.module.url(forResource: "sidebar-v1", withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
  }

  /// The fixture as a mutable JSON tree, changed by `change`, re-serialized.
  static func mutatedFixture(_ change: (inout [String: Any]) throws -> Void) throws -> Data {
    var json = try #require(try JSONSerialization.jsonObject(with: fixtureData()) as? [String: Any])
    try change(&json)
    return try JSONSerialization.data(withJSONObject: json)
  }

  static func roundTrip(_ sidebar: Sidebar) throws -> Sidebar {
    try SidebarStorageFormat.decode(SidebarStorageFormat.encode(sidebar))
  }

  /// A rich sidebar built through the public API, including a move, two favorites profiles and a theme.
  static func richSidebar() throws -> Sidebar {
    var sidebar = Sidebar()
    let theme = SpaceTheme(baseColors: [RGBA(red: 0.1, green: 0.2, blue: 0.3)], texture: "grain", isDark: true)
    let work = sidebar.addSpace(title: "Work", theme: theme)
    let home = sidebar.addSpace(title: "Home", profile: "personal")
    let folder = try sidebar.addFolder(title: "Docs", in: .pinned(work))
    let inner = try sidebar.addFolder(title: "Inner", in: .folder(folder))
    try sidebar.addTab(url: URL(string: "https://example.com/1")!, title: "One", customTitle: "Uno", in: .folder(inner))
    let split = try sidebar.addSplit(orientation: .vertical, widthFactors: [0.3, 0.7], in: .today(work))
    try sidebar.addTab(url: URL(string: "https://example.com/2")!, title: "Two", in: .split(split))
    try sidebar.addTab(url: URL(string: "https://example.com/3")!, title: "Three", in: .split(split))
    let moved = try sidebar.addTab(
      url: URL(string: "https://example.com/4")!, title: "Four", lastActiveAt: Date(timeIntervalSinceReferenceDate: 783_000_050.75), in: .today(home))
    try sidebar.move(moved, to: .pinned(home), at: 0)
    try sidebar.addTab(url: URL(string: "https://example.com/m")!, title: "Mail", in: .favorites(profile: "default"))
    try sidebar.addTab(url: URL(string: "https://example.com/p")!, title: "Pay", in: .favorites(profile: "personal"))
    return sidebar
  }

  @Test func roundTripPreservesEverything() throws {
    let sidebar = try Self.richSidebar()
    #expect(try Self.roundTrip(sidebar) == sidebar)
  }

  @Test func roundTripKeepsFractionalDatesExactly() throws {
    var sidebar = Sidebar()
    let space = sidebar.addSpace(title: "S")
    let created = Date(timeIntervalSinceReferenceDate: 783_000_000.123_456_7)
    let active = Date(timeIntervalSinceReferenceDate: 1.0 / 3.0)
    try sidebar.addTab(
      url: URL(string: "https://example.com")!, title: "T", lastActiveAt: active, in: .today(space), createdAt: created)
    #expect(try Self.roundTrip(sidebar) == sidebar)
  }

  @Test func splitBuiltByOperationsRoundTrips() throws {
    var sidebar = Sidebar()
    let space = sidebar.addSpace(title: "S")
    let tabs = try (0..<3).map {
      try sidebar.addTab(url: URL(string: "https://example.com/\($0)")!, title: "T\($0)", in: .today(space))
    }
    let split = try sidebar.createSplit(of: [tabs[1], tabs[0]], orientation: .vertical)
    try sidebar.addPane(tabs[2], to: split)
    try sidebar.setSplitWidthFactors(split, [1, 2, 1])
    #expect(sidebar.children(of: .split(split)) == [tabs[1], tabs[0], tabs[2]])
    #expect(try Self.roundTrip(sidebar) == sidebar)
  }

  @Test func emptySidebarRoundTrips() throws {
    #expect(try Self.roundTrip(Sidebar()) == Sidebar())
  }

  @Test func encodingIsDeterministic() throws {
    let sidebar = try Self.richSidebar()
    let first = try SidebarStorageFormat.encode(sidebar)
    #expect(try SidebarStorageFormat.encode(sidebar) == first)
    #expect(try SidebarStorageFormat.encode(SidebarStorageFormat.decode(first)) == first)
  }

  static func fixtureData(version name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
  }

  /// `json` with every Space theme given the version 3 fields as the migration fills them: `noiseFactor` 0.5 with a
  /// texture and 0 without, `opacity` 1.
  static func addingMigratedThemeFields(_ json: [String: Any]) throws -> [String: Any] {
    var json = json
    var spaces = try #require(json["spaces"] as? [[String: Any]])
    for index in spaces.indices {
      var space = try #require(spaces[index]["space"] as? [String: Any])
      guard var theme = space["theme"] as? [String: Any] else { continue }
      theme["noiseFactor"] = theme["texture"] == nil ? 0 : 0.5
      theme["opacity"] = 1
      space["theme"] = theme
      spaces[index]["space"] = space
    }
    json["spaces"] = spaces
    return json
  }

  /// Version 1 has no Space icon and no theme `noiseFactor` or `opacity`. Reading it is the migration: every icon
  /// stays nil, themes take the version 3 defaults, and writing it back stores the current version. Compared as JSON values,
  /// not bytes.
  @Test func reencodingVersion1FixtureMigratesToTheCurrentVersion() throws {
    let fixture = try Self.fixtureData()
    let sidebar = try SidebarStorageFormat.decode(fixture)
    #expect(sidebar.spaces.values.allSatisfy { $0.icon == nil })
    let reencoded = try SidebarStorageFormat.encode(sidebar)
    var expected = try Self.addingMigratedThemeFields(
      try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any]))
    expected["version"] = SidebarStorageFormat.currentVersion
    expected["profiles"] = Self.migratedProfiles
    let actual = try #require(try JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
    #expect(SidebarStorageFormat.currentVersion == 8)
    #expect(actual == (expected as NSDictionary))
  }

  /// Version 2 themes have no `noiseFactor` or `opacity`. The migration keeps them as they drew: a textured theme at
  /// the 0.5 the bridge used to supply, an untextured one at 0, both fully opaque. Icons are kept.
  @Test func reencodingVersion2FixtureMigratesToTheCurrentVersion() throws {
    let fixture = try Self.fixtureData(version: "sidebar-v2")
    let sidebar = try SidebarStorageFormat.decode(fixture)
    let alpha = try #require(UUID(uuidString: "D1000000-0000-4000-8000-0000000000A1"))
    #expect(sidebar.spaces[alpha]?.icon == .symbol("star"))
    #expect(sidebar.spaces[alpha]?.theme?.noiseFactor == 0.5)
    #expect(sidebar.spaces[alpha]?.theme?.opacity == 1)
    let beta = try #require(UUID(uuidString: "D1000000-0000-4000-8000-0000000000B1"))
    #expect(sidebar.spaces[beta]?.icon == .emoji("\u{1F680}"))
    let reencoded = try SidebarStorageFormat.encode(sidebar)
    var expected = try Self.addingMigratedThemeFields(
      try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any]))
    expected["version"] = SidebarStorageFormat.currentVersion
    expected["profiles"] = Self.migratedProfiles
    let actual = try #require(try JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
    #expect(actual == (expected as NSDictionary))
  }

  /// Version 3 has no split title or node icon. Reading it is the migration: every split stays unnamed, and writing it
  /// back stores the current version with nothing else changed, including a theme's `noiseFactor` and `opacity`.
  @Test func reencodingVersion3FixtureMigratesToTheCurrentVersion() throws {
    let fixture = try Self.fixtureData(version: "sidebar-v3")
    let sidebar = try SidebarStorageFormat.decode(fixture)
    let alpha = try #require(UUID(uuidString: "D1000000-0000-4000-8000-0000000000A1"))
    let theme = try #require(sidebar.spaces[alpha]?.theme)
    #expect(theme.noiseFactor == 0.35)
    #expect(theme.opacity == 0.8)
    #expect(sidebar.spaces[alpha]?.icon == .symbol("star"))
    let reencoded = try SidebarStorageFormat.encode(sidebar)
    var expected = try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
    expected["version"] = SidebarStorageFormat.currentVersion
    expected["profiles"] = Self.migratedProfiles
    let actual = try #require(try JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
    #expect(actual == (expected as NSDictionary))
  }

  /// Version 4 (#339) has node icons and no split title. Reading the frozen v4 fixture keeps its icons, and writing it
  /// back stores the current version with nothing else changed.
  @Test func reencodingVersion4FixtureMigratesToTheCurrentVersion() throws {
    let fixture = try Self.fixtureData(version: "sidebar-v4")
    let sidebar = try SidebarStorageFormat.decode(fixture)
    let folder = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000101"))
    #expect(sidebar.nodes[folder]?.customIcon == .symbol("star"))
    let reencoded = try SidebarStorageFormat.encode(sidebar)
    var expected = try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
    expected["version"] = SidebarStorageFormat.currentVersion
    expected["profiles"] = Self.migratedProfiles
    let actual = try #require(try JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
    #expect(actual == (expected as NSDictionary))
  }

  /// Version 5 (#787) has split titles and none of the four theme fields of version 6 (#624). Reading the frozen v5
  /// fixture leaves them unset, and writing it back stores the current version with nothing else changed.
  @Test func reencodingVersion5FixtureMigratesToTheCurrentVersion() throws {
    let fixture = try Self.fixtureData(version: "sidebar-v5")
    let sidebar = try SidebarStorageFormat.decode(fixture)
    let alpha = try #require(UUID(uuidString: "D1000000-0000-4000-8000-0000000000A1"))
    let theme = try #require(sidebar.spaces[alpha]?.theme)
    #expect(theme == SpaceTheme(baseColors: [RGBA(red: 0.2, green: 0.4, blue: 0.6)], texture: "grain",
                                noiseFactor: 0.35, opacity: 0.8, isDark: true))
    #expect(theme.intensity == nil && theme.isVibrant == nil)
    #expect(theme.translucencyStyle == nil && theme.contentAppearance == nil)
    let split = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000103"))
    guard case .split(let item)? = sidebar.nodes[split]?.kind else { Issue.record("not a split"); return }
    #expect(item.title == "Research")
    let folder = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000101"))
    #expect(sidebar.nodes[folder]?.customIcon == .symbol("star"))
    let reencoded = try SidebarStorageFormat.encode(sidebar)
    var expected = try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
    expected["version"] = SidebarStorageFormat.currentVersion
    expected["profiles"] = Self.migratedProfiles
    let actual = try #require(try JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
    #expect(actual == (expected as NSDictionary))
  }

  /// Golden test: decoding and re-encoding the frozen v8 fixture reproduces it (compared as JSON values, not bytes): one
  /// Space has a kept theme next to its own (#1271), the other has none and gets no key.
  @Test func reencodingVersion8FixtureReproducesIt() throws {
    let fixture = try Self.fixtureData(version: "sidebar-v8")
    let sidebar = try SidebarStorageFormat.decode(fixture)
    let spaces = sidebar.spaceOrder.compactMap { sidebar.spaces[$0] }
    #expect(spaces.map { $0.keptTheme?.texture } == ["sand", nil])
    #expect(spaces.first?.theme?.texture == "grain")
    let reencoded = try SidebarStorageFormat.encode(sidebar)
    let expected = try #require(try JSONSerialization.jsonObject(with: fixture) as? NSDictionary)
    let actual = try #require(try JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
    #expect(actual == expected)
  }

  /// A `keptTheme` key is not part of versions 1 to 7: a document that holds one reads as if it were not there,
  /// whatever its type.
  @Test(arguments: 1...7, [false, true])
  func olderDocumentsIgnoreAKeptTheme(version: Int, wrongType: Bool) throws {
    func document(_ kept: Any?) throws -> Sidebar {
      var json = try #require(
        try JSONSerialization.jsonObject(with: Self.fixtureData(version: "sidebar-v8")) as? [String: Any])
      json["version"] = version
      var spaces = try #require(json["spaces"] as? [[String: Any]])
      var space = try #require(spaces[0]["space"] as? [String: Any])
      space["keptTheme"] = kept
      spaces[0]["space"] = space
      json["spaces"] = spaces
      return try SidebarStorageFormat.decode(try JSONSerialization.data(withJSONObject: json))
    }
    let theme = try #require(try document(nil).spaces.values.compactMap(\.theme).first)
    let kept: Any = wrongType
      ? [1] : try JSONSerialization.jsonObject(with: SidebarStorageFormat.makeEncoder().encode(theme))
    #expect(try document(kept) == document(nil))
    #expect(try document(kept).spaces.values.allSatisfy { $0.keptTheme == nil })
  }

  /// Version 7 has no kept theme: decoding and writing it back changes the version only, with a renamed Default profile
  /// and one that nothing uses (#611).
  @Test func reencodingVersion7FixtureMigratesToTheCurrentVersion() throws {
    let fixture = try Self.fixtureData(version: "sidebar-v7")
    let sidebar = try SidebarStorageFormat.decode(fixture)
    #expect(sidebar.profiles.map(\.name) == ["Home", "Work", "Unused"])
    #expect(sidebar.profiles.map(\.color) == [0, 5, 1])
    let last = try #require(sidebar.spaceOrder.last)
    #expect(sidebar.spaces[last]?.profile == sidebar.profiles[1].id)
    #expect(sidebar.children(of: .favorites(profile: sidebar.profiles[1].id)).count == 1)
    let reencoded = try SidebarStorageFormat.encode(sidebar)
    var expected = try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
    expected["version"] = SidebarStorageFormat.currentVersion
    let actual = try #require(try JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
    #expect(SidebarStorageFormat.currentVersion == 8)
    #expect(actual == (expected as NSDictionary))
  }

  /// The profiles the migration to version 7 gives the frozen documents: the Default profile, and "work", which their
  /// second Space names.
  static var migratedProfiles: [[String: Any]] {
    [["id": "default", "name": "Default", "color": 0], ["id": "work", "name": "work", "color": 1]]
  }

  /// An older document that names other profiles keeps every reference and gets an entry for each (#611). Its own
  /// `profiles` key is not part of its version and is ignored, whatever it holds.
  @Test(arguments: 1...6)
  func olderDocumentsKeepTheirProfileReferences(version: Int) throws {
    var json = try #require(
      try JSONSerialization.jsonObject(with: Self.fixtureData(version: "sidebar-v\(version)")) as? [String: Any])
    var spaces = try #require(json["spaces"] as? [[String: Any]])
    var space = try #require(spaces[0]["space"] as? [String: Any])
    space["profile"] = "work"
    spaces[0]["space"] = space
    json["spaces"] = spaces
    var favorites = try #require(json["favorites"] as? [[String: Any]])
    favorites[0]["profile"] = "personal"
    json["favorites"] = favorites
    json["profiles"] = "ignored"
    let sidebar = try SidebarStorageFormat.decode(try JSONSerialization.data(withJSONObject: json))
    #expect(sidebar.profiles == [
      .default, Profile(id: "work", name: "work", color: 1), Profile(id: "personal", name: "personal", color: 2),
    ])
    #expect(sidebar.spaces[sidebar.spaceOrder[0]]?.profile == "work")
    #expect(!sidebar.children(of: .favorites(profile: "personal")).isEmpty)
    #expect(try Self.roundTrip(sidebar) == sidebar)
  }

  private static func mutatedV7(_ profiles: Any) throws -> Data {
    var json = try #require(
      try JSONSerialization.jsonObject(with: fixtureData(version: "sidebar-v7")) as? [String: Any])
    json["profiles"] = profiles
    return try JSONSerialization.data(withJSONObject: json)
  }

  /// A list that lacks entries never costs the user the sidebar.
  @Test func aVersion7DocumentWithoutAnEntryStillLoads() throws {
    let complete = try SidebarStorageFormat.decode(Self.fixtureData(version: "sidebar-v7"))
    let sidebar = try SidebarStorageFormat.decode(Self.mutatedV7([] as [Any]))
    #expect(sidebar.profiles.first == .default)
    #expect(Set(sidebar.profiles.map(\.id)) == Set(complete.profiles.prefix(2).map(\.id)))
    #expect(sidebar.spaces == complete.spaces)
    #expect(sidebar.nodes == complete.nodes)
    #expect(sidebar.childOrder == complete.childOrder)
  }

  /// The model never writes such a list; reading one puts it right instead of refusing the sidebar.
  @Test func aVersion7ListIsPutRight() throws {
    let odd: [[String: Any]] = [
      ["id": "a", "name": "Work", "color": 99], ["id": "b", "name": " work ", "color": 3],
      ["id": "c", "name": "", "color": 3], ["id": "a", "name": "Second", "color": 3], ["id": "d"],
      ["id": "default", "name": "Home", "color": 99],
    ]
    let sidebar = try SidebarStorageFormat.decode(Self.mutatedV7(odd))
    #expect(sidebar.profiles.prefix(5) == [
      Profile(id: "default", name: "Home", color: 0), Profile(id: "a", name: "Work", color: 1),
      Profile(id: "b", name: "work 2", color: 3), Profile(id: "c", name: "Profile", color: 3),
      Profile(id: "d", name: "d", color: 2),
    ])
  }

  /// Version 6 has no profile list: decoding adds it and changes nothing else, including the four imported theme fields
  /// (#624) next to a split's title and node icons.
  @Test func reencodingVersion6FixtureMigratesToTheCurrentVersion() throws {
    let fixture = try Self.fixtureData(version: "sidebar-v6")
    let sidebar = try SidebarStorageFormat.decode(fixture)
    let alpha = try #require(UUID(uuidString: "D1000000-0000-4000-8000-0000000000A1"))
    let theme = try #require(sidebar.spaces[alpha]?.theme)
    #expect(theme.intensity == 0.6)
    #expect(theme.isVibrant == true)
    #expect(theme.translucencyStyle == "light")
    #expect(theme.contentAppearance == "dark")
    let reencoded = try SidebarStorageFormat.encode(sidebar)
    var expected = try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
    expected["version"] = SidebarStorageFormat.currentVersion
    expected["profiles"] = Self.migratedProfiles
    let actual = try #require(try JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
    #expect(SidebarStorageFormat.currentVersion == 8)
    #expect(actual == (expected as NSDictionary))
  }

  /// The version 6 theme keys are not part of versions 3 to 5: an older document that holds them, whatever their
  /// type, reads as if they were not there.
  @Test(arguments: [3, 4, 5], [false, true])
  func olderDocumentsIgnoreTheVersion6ThemeKeys(version: Int, wrongTypes: Bool) throws {
    func document(_ change: (inout [String: Any]) -> Void) throws -> Sidebar {
      var json = try #require(
        try JSONSerialization.jsonObject(with: Self.fixtureData(version: "sidebar-v6")) as? [String: Any])
      json["version"] = version
      var spaces = try #require(json["spaces"] as? [[String: Any]])
      var space = try #require(spaces[0]["space"] as? [String: Any])
      var theme = try #require(space["theme"] as? [String: Any])
      change(&theme)
      space["theme"] = theme
      spaces[0]["space"] = space
      json["spaces"] = spaces
      return try SidebarStorageFormat.decode(try JSONSerialization.data(withJSONObject: json))
    }
    let keys = ["intensity", "isVibrant", "translucencyStyle", "contentAppearance"]
    let plain = try document { theme in for key in keys { theme[key] = nil } }
    let withKeys = try document { theme in if wrongTypes { for key in keys { theme[key] = [1] } } }
    #expect(withKeys == plain)
    #expect(plain.spaces.values.contains { $0.theme?.noiseFactor == 0.35 && $0.theme?.opacity == 0.8 })
  }

  /// A split `title` key is not part of versions 1 to 4: an older document that holds one is read without it. A version
  /// 4 document keeps its node icons.
  @Test(arguments: [1, 2, 3, 4])
  func olderDocumentsIgnoreASplitTitle(version: Int) throws {
    var json = try #require(
      try JSONSerialization.jsonObject(with: Self.fixtureData(version: "sidebar-v5")) as? [String: Any])
    json["version"] = version   // the older Space shapes ignore the newer Space keys, so only the split matters
    let sidebar = try SidebarStorageFormat.decode(try JSONSerialization.data(withJSONObject: json))
    let split = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000103"))
    guard case .split(let item)? = sidebar.nodes[split]?.kind else { Issue.record("not a split"); return }
    #expect(item.title == nil)
    let folder = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000101"))
    #expect(sidebar.nodes[folder]?.customIcon == (version == 4 ? SpaceIcon.symbol("star") : nil))
  }

  /// Version 3 always writes both theme fields, so a version 3 theme without them is not a version 3 document.
  @Test(arguments: ["noiseFactor", "opacity"])
  func version3ThemeWithoutANewFieldFailsToDecode(field: String) throws {
    var json = try #require(
      try JSONSerialization.jsonObject(with: Self.fixtureData(version: "sidebar-v3")) as? [String: Any])
    var spaces = try #require(json["spaces"] as? [[String: Any]])
    var space = try #require(spaces[0]["space"] as? [String: Any])
    var theme = try #require(space["theme"] as? [String: Any])
    theme[field] = nil
    space["theme"] = theme
    spaces[0]["space"] = space
    json["spaces"] = spaces
    let data = try JSONSerialization.data(withJSONObject: json)
    #expect(throws: DecodingError.self) { try SidebarStorageFormat.decode(data) }
  }

  /// A `noiseFactor` or `opacity` key inside a version 2 theme is not part of version 2 and is ignored.
  @Test func version2DocumentIgnoresTheVersion3ThemeKeys() throws {
    var json = try #require(
      try JSONSerialization.jsonObject(with: Self.fixtureData(version: "sidebar-v3")) as? [String: Any])
    json["version"] = 2
    let sidebar = try SidebarStorageFormat.decode(try JSONSerialization.data(withJSONObject: json))
    let plain = try SidebarStorageFormat.decode(Self.fixtureData(version: "sidebar-v2"))
    #expect(sidebar == plain)
  }

  /// The theme initializer's defaults are the migration's: 0.5 with a texture, 0 without, opacity 1.
  @Test func spaceThemeDefaultsMatchTheMigration() {
    #expect(SpaceTheme(baseColors: [], texture: "sand").noiseFactor == 0.5)
    #expect(SpaceTheme(baseColors: []).noiseFactor == 0)
    #expect(SpaceTheme(baseColors: []).opacity == 1)
    let custom = SpaceTheme(baseColors: [], texture: nil, noiseFactor: 0.4, opacity: 0.8)
    #expect(custom.noiseFactor == 0.4 && custom.opacity == 0.8)
  }

  /// A theme's new fields round-trip through the current format.
  @Test func noiseFactorAndOpacityRoundTrip() throws {
    var sidebar = Sidebar()
    let theme = SpaceTheme(baseColors: [RGBA(red: 0.1, green: 0.2, blue: 0.3)], texture: "tweed", noiseFactor: 0.25,
                           opacity: 0.6, isDark: false)
    let id = sidebar.addSpace(title: "Studio", theme: theme)
    #expect(try Self.roundTrip(sidebar).spaces[id]?.theme == theme)
  }

  /// The stored icon shape is explicit and tagged, like `NodeKind`: one key names the case, one holds its value.
  @Test func spaceIconEncodesAsATaggedObject() throws {
    func object(_ icon: SpaceIcon) throws -> NSDictionary {
      let data = try SidebarStorageFormat.makeEncoder().encode(icon)
      return try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }
    #expect(try object(.symbol("star")) == (["type": "symbol", "symbol": "star"] as NSDictionary))
    #expect(try object(.emoji("\u{1F680}")) == (["type": "emoji", "emoji": "\u{1F680}"] as NSDictionary))
    for icon in [SpaceIcon.symbol("star"), .emoji("\u{1F468}\u{200D}\u{1F4BB}")] {
      let data = try SidebarStorageFormat.makeEncoder().encode(icon)
      #expect(try SidebarStorageFormat.makeDecoder().decode(SpaceIcon.self, from: data) == icon)
    }
    let unknown = Data(#"{"type":"sticker","sticker":"x"}"#.utf8)
    #expect(throws: DecodingError.self) { try SidebarStorageFormat.makeDecoder().decode(SpaceIcon.self, from: unknown) }
  }

  /// A version 1 document has no icon field. An `icon` key in one is not read, whether it holds a version 2 icon
  /// or anything else.
  @Test(arguments: [0, 1])
  func version1DocumentIgnoresAnIconKey(variant: Int) throws {
    let icon: Any = if variant == 0 { ["type": "symbol", "symbol": "star"] as [String: String] } else { 42 }
    let data = try Self.mutatedFixture { json in
      var spaces = try #require(json["spaces"] as? [[String: Any]])
      var space = try #require(spaces[0]["space"] as? [String: Any])
      space["icon"] = icon
      spaces[0]["space"] = space
      json["spaces"] = spaces
    }
    let sidebar = try SidebarStorageFormat.decode(data)
    let withoutKey = try SidebarStorageFormat.decode(Self.fixtureData())
    #expect(sidebar == withoutKey)
    #expect(sidebar.spaces.values.allSatisfy { $0.icon == nil })
  }

  @Test func decodesVersion1Fixture() throws {
    let sidebar = try SidebarStorageFormat.decode(Self.fixtureData())
    let alpha = try #require(UUID(uuidString: "D1000000-0000-4000-8000-0000000000A1"))
    let folder = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000101"))
    let split = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000103"))
    let beta = try #require(UUID(uuidString: "D1000000-0000-4000-8000-0000000000B1"))
    #expect(sidebar.spaceOrder == [alpha, beta])
    #expect(sidebar.spaces[alpha]?.theme?.texture == "grain")
    #expect(sidebar.children(of: .pinned(alpha)) == [folder, split])
    #expect(sidebar.children(of: .split(split)).count == 2)
    #expect(sidebar.nodes[split]?.kind == .split(SplitItem(orientation: .horizontal, widthFactors: [0.5, 0.5])))
    let todayTab = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000106"))
    #expect(sidebar.nodes[todayTab]?.kind == .tab(TabItem(
      url: URL(string: "https://example.com/d")!, title: "D",
      lastActiveAt: Date(timeIntervalSinceReferenceDate: 783_000_100.25))))
    #expect(sidebar.children(of: .favorites(profile: "default")).count == 1)
    let renamed = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000102"))
    #expect(sidebar.nodes[renamed]?.parent == .folder(folder))
    #expect(sidebar.nodes[renamed]?.kind == .tab(TabItem(
      url: URL(string: "https://example.com/a")!, title: "A", customTitle: "Renamed A")))
    #expect(sidebar.nodes[renamed]?.createdAt == Date(timeIntervalSinceReferenceDate: 783_000_001.5))
  }

  @Test func rejectsDuplicateNodeIDAcrossSections() throws {
    let duplicate = "D1000000-0000-4000-8000-000000000107"
    let data = try Self.mutatedFixture { json in
      var spaces = try #require(json["spaces"] as? [[String: Any]])
      var today = try #require(spaces[0]["today"] as? [[String: Any]])
      today[0]["id"] = duplicate
      spaces[0]["today"] = today
      json["spaces"] = spaces
    }
    let id = try #require(UUID(uuidString: duplicate))
    #expect(throws: SidebarDocumentError.invalidTree(.duplicateID(id))) { try SidebarStorageFormat.decode(data) }
  }

  @Test func rejectsDuplicateSpaceID() throws {
    let data = try Self.mutatedFixture { json in
      var spaces = try #require(json["spaces"] as? [[String: Any]])
      var beta = try #require(spaces[1]["space"] as? [String: Any])
      beta["id"] = "D1000000-0000-4000-8000-0000000000A1"
      spaces[1]["space"] = beta
      json["spaces"] = spaces
    }
    let id = try #require(UUID(uuidString: "D1000000-0000-4000-8000-0000000000A1"))
    #expect(throws: SidebarDocumentError.invalidTree(.duplicateID(id))) { try SidebarStorageFormat.decode(data) }
  }

  @Test func rejectsFolderInsideSplit() throws {
    let data = try Self.mutatedFixture { json in
      var spaces = try #require(json["spaces"] as? [[String: Any]])
      var pinned = try #require(spaces[0]["pinned"] as? [[String: Any]])
      var children = try #require(pinned[1]["children"] as? [[String: Any]])
      children[0]["kind"] = ["type": "folder", "folder": ["title": "Nope"]]
      pinned[1]["children"] = children
      spaces[0]["pinned"] = pinned
      json["spaces"] = spaces
    }
    let split = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000103"))
    #expect(throws: SidebarDocumentError.invalidTree(.invalidDestination(.split(split)))) {
      try SidebarStorageFormat.decode(data)
    }
  }

  @Test func rejectsChildrenUnderATab() throws {
    let data = try Self.mutatedFixture { json in
      var spaces = try #require(json["spaces"] as? [[String: Any]])
      var today = try #require(spaces[0]["today"] as? [[String: Any]])
      today[0]["children"] = [[
        "id": "D1000000-0000-4000-8000-000000000199", "createdAt": 0, "children": [],
        "kind": ["type": "tab", "tab": ["url": "https://example.com/x", "title": "X"]],
      ]]
      spaces[0]["today"] = today
      json["spaces"] = spaces
    }
    let tab = try #require(UUID(uuidString: "D1000000-0000-4000-8000-000000000106"))
    #expect(throws: SidebarDocumentError.invalidTree(.invalidDestination(.folder(tab)))) {
      try SidebarStorageFormat.decode(data)
    }
  }

  @Test func rejectsDuplicateFavoritesProfile() throws {
    let data = try Self.mutatedFixture { json in
      json["favorites"] = [["profile": "default", "items": []], ["profile": "default", "items": []]]
    }
    #expect(throws: SidebarDocumentError.duplicateFavoritesProfile("default")) {
      try SidebarStorageFormat.decode(data)
    }
  }

  @Test func rejectsUnknownNodeType() throws {
    let data = try Self.mutatedFixture { json in
      var favorites = try #require(json["favorites"] as? [[String: Any]])
      var items = try #require(favorites[0]["items"] as? [[String: Any]])
      items[0]["kind"] = ["type": "easel", "easel": [:]]
      favorites[0]["items"] = items
      json["favorites"] = favorites
    }
    #expect(throws: DecodingError.self) { try SidebarStorageFormat.decode(data) }
  }

  @Test func rejectsUnsupportedVersion() throws {
    for version in [SidebarStorageFormat.currentVersion + 1, 0, -1] {
      let data = try Self.mutatedFixture { $0["version"] = version }
      #expect(throws: SidebarDocumentError.unsupportedVersion(version)) { try SidebarStorageFormat.decode(data) }
    }
  }

  /// A favorites tree of `depth` nested folders (the root counts as 1), as fixture JSON.
  static func nestedFolders(depth: Int) throws -> (Data, ids: [String]) {
    let ids = (0..<depth).map { String(format: "D1000000-0000-4000-8000-%012d", 500 + $0) }
    var node: [String: Any]? = nil
    for id in ids.reversed() {
      node = [
        "id": id, "createdAt": 0, "children": node.map { [$0] } ?? [],
        "kind": ["type": "folder", "folder": ["title": "F"]],
      ]
    }
    let root = try #require(node)
    let data = try mutatedFixture { $0["favorites"] = [["profile": "deep", "items": [root]]] }
    return (data, ids)
  }

  @Test func acceptsFoldersAtMaximumDepth() throws {
    let withoutFavorites = try SidebarStorageFormat.decode(Self.mutatedFixture { $0["favorites"] = [] as [Any] })
    let (data, _) = try Self.nestedFolders(depth: SidebarStorageFormat.maximumNestingDepth)
    let sidebar = try SidebarStorageFormat.decode(data)
    #expect(sidebar.nodes.count == withoutFavorites.nodes.count + SidebarStorageFormat.maximumNestingDepth)
  }

  @Test func rejectsFoldersDeeperThanMaximum() throws {
    let (data, ids) = try Self.nestedFolders(depth: SidebarStorageFormat.maximumNestingDepth + 1)
    let tooDeep = try #require(UUID(uuidString: ids[SidebarStorageFormat.maximumNestingDepth]))
    #expect(throws: SidebarDocumentError.invalidTree(.nestingTooDeep(tooDeep))) { try SidebarStorageFormat.decode(data) }
  }

  @Test func pathologicallyDeepFileThrowsInsteadOfCrashing() throws {
    let depth = 5_000
    let open = #"{"id":"D1000000-0000-4000-8000-000000000999","createdAt":0,"kind":{"type":"folder","folder":{"title":"F"}},"children":["#
    let json = #"{"version":1,"spaces":[],"favorites":[{"profile":"p","items":["#
      + String(repeating: open, count: depth) + String(repeating: "]}", count: depth) + "]}]}"
    #expect(throws: (any Error).self) { try SidebarStorageFormat.decode(Data(json.utf8)) }
  }

  /// Property: any sidebar the model accepted encodes and decodes back equal, including one grown to the depth cap.
  @Test(arguments: [1, 2, 3, 42, 2026] as [UInt64])
  func everyAcceptedSidebarRoundTrips(seed: UInt64) throws {
    let sidebar = Self.randomSidebar(seed: seed)
    #expect(sidebar.nodes.count > 50)
    #expect(try Self.roundTrip(sidebar) == sidebar)
    let bytes = try SidebarStorageFormat.encode(sidebar)
    #expect(try SidebarStorageFormat.encode(SidebarStorageFormat.decode(bytes)) == bytes)
  }

  /// SplitMix64, so every seed builds the same sidebar on every run.
  struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  /// Random inserts, moves and removes (each may be refused by the model), then a folder chain grown in one
  /// Space until the model refuses it. Ids are minted from a counter so the result depends only on `seed`.
  static func randomSidebar(seed: UInt64) -> Sidebar {
    var rng = SeededGenerator(state: seed)
    var sidebar = Sidebar()
    var counter = 0
    func nextID() -> UUID {
      counter += 1
      return UUID(uuidString: String(format: "E0000000-0000-4000-8000-%012d", counter))!
    }
    for (index, profile) in ["default", "default", "work"].enumerated() {
      try? sidebar.addSpace(Space(id: nextID(), title: "S\(index)", profile: profile))
    }
    let base = 783_000_000.0
    for step in 0..<400 {
      let nodeIDs = sidebar.nodes.keys.sorted { $0.uuidString < $1.uuidString }
      var locations: [Location] = sidebar.spaceOrder.flatMap { [Location.pinned($0), .today($0)] }
      locations += [.favorites(profile: "default"), .favorites(profile: "work")]
      for id in nodeIDs {
        switch sidebar.nodes[id]?.kind {
        case .folder?: locations.append(.folder(id))
        case .split?: locations.append(.split(id))
        default: break
        }
      }
      let location = locations[Int.random(in: 0..<locations.count, using: &rng)]
      let index = Int.random(in: -1...6, using: &rng)
      let createdAt = Date(timeIntervalSinceReferenceDate: base + Double(step) * 0.37)
      let kind: NodeKind
      switch Int.random(in: 0..<10, using: &rng) {
      case 0..<4:
        let active: Date? = Bool.random(using: &rng) ? Date(timeIntervalSinceReferenceDate: base + Double(step) / 3) : nil
        kind = .tab(TabItem(
          url: URL(string: "https://example.com/\(step)")!, title: "T\(step)",
          customTitle: Bool.random(using: &rng) ? "C\(step)" : nil, lastActiveAt: active))
      case 4..<6:
        kind = .folder(FolderItem(title: "F\(step)"))
      case 6:
        kind = .split(SplitItem(orientation: Bool.random(using: &rng) ? .horizontal : .vertical, widthFactors: [0.4, 0.6]))
      case 7..<9:
        if let id = nodeIDs.randomElement(using: &rng) { try? sidebar.move(id, to: location, at: index) }
        continue
      default:
        if step % 3 == 0, let id = nodeIDs.randomElement(using: &rng) { sidebar.remove(id) }
        continue
      }
      try? sidebar.insert(NodeSnapshot(id: nextID(), kind: kind, createdAt: createdAt), in: location, at: index)
    }
    var location = Location.today(sidebar.spaceOrder[0])
    var chain = 0
    for _ in 0..<100 {
      let folder = NodeSnapshot(
        id: nextID(), kind: .folder(FolderItem(title: "Deep")), createdAt: Date(timeIntervalSinceReferenceDate: base))
      guard (try? sidebar.insert(folder, in: location)) != nil else { break }
      location = .folder(folder.id)
      chain += 1
    }
    precondition(chain == Sidebar.maximumNestingDepth, "the model must stop the chain exactly at the cap")
    return sidebar
  }
}
