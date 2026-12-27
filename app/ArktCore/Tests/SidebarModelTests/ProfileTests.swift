import Foundation
import Testing
import SidebarModel

/// Profiles and the profile of a Space (#611, BH-034, BH-178).
struct ProfileTests {
  private static let url = URL(string: "https://example.com")!

  @Test func aNewSidebarHasTheDefaultProfile() {
    var sidebar = Sidebar()
    #expect(sidebar.profiles == [Profile(id: "default", name: "Default", color: 0)])
    let space = sidebar.addSpace(title: "Space")
    #expect(sidebar.spaces[space]?.profile == Profile.defaultID)
    #expect(sidebar.profiles.count == 1)
  }

  @Test func oneProfileServesSeveralSpaces() throws {
    var sidebar = Sidebar()
    let a = sidebar.addSpace(title: "A"), b = sidebar.addSpace(title: "B")
    let work = try sidebar.addProfile(name: "  Work ")
    #expect(sidebar.profiles.map(\.name) == ["Default", "Work"])
    try sidebar.setProfile(a, to: work)
    try sidebar.setProfile(b, to: work)
    #expect(sidebar.spaces.values.allSatisfy { $0.profile == work })
  }

  @Test func aRenameTouchesOnlyTheName() throws {
    var sidebar = Sidebar()
    let space = sidebar.addSpace(title: "A")
    let tab = try sidebar.addTab(url: Self.url, title: "T", in: .favorites(profile: Profile.defaultID))
    let before = sidebar
    try sidebar.renameProfile(Profile.defaultID, to: "Home")
    #expect(sidebar.profiles == [Profile(id: "default", name: "Home", color: 0)])
    #expect(sidebar.spaces[space] == before.spaces[space])
    #expect(sidebar.children(of: .favorites(profile: Profile.defaultID)) == [tab])
  }

  @Test func anEmptyNameOrAnUnknownProfileIsRefused() throws {
    var sidebar = Sidebar()
    let space = sidebar.addSpace(title: "A")
    let before = sidebar
    #expect(throws: ProfileError.emptyName) { try sidebar.addProfile(name: " \n") }
    #expect(throws: ProfileError.emptyName) { try sidebar.renameProfile(Profile.defaultID, to: "") }
    #expect(throws: ProfileError.unknownProfile("x")) { try sidebar.renameProfile("x", to: "X") }
    #expect(throws: ProfileError.unknownProfile("x")) { try sidebar.removeProfile("x") }
    #expect(throws: ProfileError.unknownProfile("x")) { try sidebar.setProfile(space, to: "x") }
    #expect(sidebar == before)
  }

  /// No two names alike, ignoring case and spaces at the ends. A profile can change the case of its own name.
  @Test func aTakenNameIsRefused() throws {
    var sidebar = Sidebar()
    let work = try sidebar.addProfile(name: "Work")
    let before = sidebar
    #expect(throws: ProfileError.nameTaken(by: work)) { try sidebar.addProfile(name: " WORK ") }
    #expect(throws: ProfileError.nameTaken(by: Profile.defaultID)) { try sidebar.renameProfile(work, to: "default") }
    #expect(sidebar == before)
    try sidebar.renameProfile(work, to: "work")
    #expect(sidebar.profile(work)?.name == "work")
  }

  /// Names from old data or an import are never refused.
  @Test func aTakenNameFromAnImportGetsANumber() {
    var sidebar = Sidebar()
    for (id, name) in [("1", "Work"), ("2", "work"), ("3", "Work"), ("4", " "), ("5", "Default"), ("1", "Other")] {
      sidebar.addProfile(id: id, name: name)
    }
    #expect(sidebar.profiles.map(\.name) == ["Default", "Work", "work 2", "Work 3", "Profile", "Default 2"])
  }

  /// The least used color, the lowest number first; a rename keeps it.
  @Test func aNewProfileTakesTheLeastUsedColor() throws {
    var sidebar = Sidebar()
    var ids: [ProfileID] = []
    for index in 1...9 { ids.append(try sidebar.addProfile(name: "\(index)")) }
    #expect(sidebar.profiles.map(\.color) == [0, 1, 2, 3, 4, 5, 6, 7, 0, 1])
    try sidebar.renameProfile(ids[2], to: "New")
    #expect(sidebar.profile(ids[2])?.color == 3)
    try sidebar.removeProfile(ids[4])
    let next = try sidebar.addProfile(name: "Next")
    #expect(sidebar.profile(next)?.color == 5)
  }

  /// BH-178, and `Sidebar` never deletes Favorites along with a profile.
  @Test func onlyAnUnusedProfileCanBeDeleted() throws {
    var sidebar = Sidebar()
    #expect(throws: ProfileError.isDefault) { try sidebar.removeProfile(Profile.defaultID) }
    let work = try sidebar.addProfile(name: "Work")
    let a = sidebar.addSpace(title: "A", profile: work), b = sidebar.addSpace(title: "B", profile: work)
    let favorite = try sidebar.addTab(url: Self.url, title: "T", in: .favorites(profile: work))
    let before = sidebar
    #expect(throws: ProfileError.usedBySpaces([a, b])) { try sidebar.removeProfile(work) }
    #expect(sidebar == before)
    sidebar.removeSpace(a)
    try sidebar.setProfile(b, to: Profile.defaultID)
    #expect(throws: ProfileError.hasFavorites(1)) { try sidebar.removeProfile(work) }
    #expect(sidebar.children(of: .favorites(profile: work)) == [favorite])
    try sidebar.move(favorite, to: .favorites(profile: Profile.defaultID), at: 0)
    try sidebar.removeProfile(work)
    #expect(sidebar.profiles == [.default])
  }

  /// #129, #611: a crash report carries none of these. "Default" is a word of many symbols, not the user's.
  @Test func theNamesACrashReportMustNotCarry() throws {
    var sidebar = Sidebar()
    let work = try sidebar.addProfile(name: "Client X")
    sidebar.addSpace(title: "Home")
    sidebar.addSpace(title: "Office", profile: work)
    #expect(Set(sidebar.namesToRedact) == ["Home", "Office", "Client X", work])
    try sidebar.renameProfile(Profile.defaultID, to: "Jo")
    #expect(Set(sidebar.namesToRedact) == ["Home", "Office", "Client X", work, "Jo"])
  }

  /// Callers that name a profile without adding it first, such as a document before version 7, lose nothing.
  @Test func aNamedProfileAlwaysHasAnEntry() throws {
    var sidebar = Sidebar()
    sidebar.addSpace(title: "A", profile: "a")
    try sidebar.addSpace(Space(title: "B", profile: "b"))
    let tab = try sidebar.addTab(url: Self.url, title: "T", in: .favorites(profile: "c"))
    try sidebar.move(tab, to: .favorites(profile: "d"), at: 0)
    try sidebar.insert(
      NodeSnapshot(kind: .folder(FolderItem(title: "F")), createdAt: Date(timeIntervalSinceReferenceDate: 0)),
      in: .favorites(profile: "e"))
    #expect(sidebar.profiles.map(\.id) == ["default", "a", "b", "c", "d", "e"])
  }
}
