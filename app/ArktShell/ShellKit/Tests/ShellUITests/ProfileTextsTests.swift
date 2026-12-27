import Testing
@testable import ShellUI

/// The sentences about profiles in Settings (#611, design/profiles/README.md).
@MainActor
struct ProfileTextsTests {
  private func use(_ spaces: [String], littleArkt: Bool = false, downloading: Bool = false) -> ProfileUse {
    var use = ProfileUse(profile(), spaces: [])
    (use.spaces, use.isInLittleArkt, use.isDownloading) = (spaces, littleArkt, downloading)
    return use
  }

  private func profile(favorites: Int = 0) -> SettingsProfile {
    SettingsProfile(id: "old", name: "Old client", color: 0, archiveAfter: "12 hours", favorites: favorites)
  }

  @Test func theUseLineNamesFiveSpacesAtMost() {
    #expect(use([]).line == "Not used by a Space")
    #expect(use(["Work"]).line == "Used by Work")
    #expect(use(["Personal", "Reading"]).line == "Used by Personal and Reading")
    #expect(use(["A", "B", "C", "D", "E"]).line == "Used by A, B, C, D and E")
    #expect(use(["A", "B", "C", "D", "E", "F", "G", "H"]).line == "Used by A, B, C, D, E and 3 more")
  }

  @Test func oneReasonAtATimeSpacesFirst() {
    #expect(use(["Work"], littleArkt: true).reasonToKeep == "Used by Work. Give that Space another profile first.")
    #expect(use(["A", "B", "C", "D"]).reasonToKeep == "Used by 4 Spaces. Give them another profile first.")
    #expect(use([], littleArkt: true, downloading: true).reasonToKeep
      == "Open in a Little Arkt window. Close it first.")
    #expect(use([], downloading: true).reasonToKeep == "A download is still running. Wait for it or cancel it first.")
    #expect(use([]).reasonToKeep == nil)
  }

  @Test func theDeleteQuestionCountsTheFavoritesAndReturnPressesNothing() {
    let texts = [0, 1, 4].map { ProfileDialogs.delete(profile(favorites: $0)).paragraphs.dropFirst().map(\.text) }
    #expect(texts == [[], ["Its Favorite moves to the Archive."], ["Its 4 Favorites move to the Archive."]])
    let content = ProfileDialogs.delete(profile())
    #expect(content.title == "Delete the profile \u{201C}Old client\u{201D}?")
    #expect(content.defaultButton == .none)
    #expect(content.isDestructive)
  }

  @Test func theArchiveQuestion() {
    let two = ProfileDialogs.archiveTime("24 hours", of: "Work", others: 2)
    #expect(two.title == "Use 24 hours for every profile?")
    #expect(two.paragraphs.map(\.text) == ["You changed it for Work. All Profiles changes the other 2 as well."])
    #expect([two.primaryTitle, two.secondaryTitle, two.cancelTitle] == ["Only This Profile", "All Profiles", "Cancel"])
    let never = ProfileDialogs.archiveTime("Never", of: "Work", others: 1)
    #expect(never.title == "Turn off archiving for every profile?")
    #expect(never.paragraphs.map(\.text) == ["You changed it for Work. All Profiles changes the other one as well."])
  }

  @Test func theQuestionBeforeASpaceChanges() {
    var question = SpaceProfileQuestion(space: "Reading", profile: "Work", tabs: 3, hasOpenPage: true)
    #expect(question.title == "Use the Work profile in Reading?")
    #expect(question.text == "Its pages reload with the Work profile's sign-ins and cookies. Text you typed in them is "
      + "lost. Back and forward start again. Reading then shows the Work profile's Favorites.")
    question.hasOpenPage = false
    #expect(question.text == "Its tabs open with the Work profile's sign-ins and cookies. "
      + "Reading then shows the Work profile's Favorites.")
    question.tabs = 0
    question.closesFavoritesOf = "Default"
    #expect(question.text == "Reading then shows the Work profile's Favorites. "
      + "Open pages of the Default profile's Favorites close, and text you typed in them is lost.")
  }
}
