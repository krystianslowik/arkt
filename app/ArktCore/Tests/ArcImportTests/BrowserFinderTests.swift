@testable import ArcImport
import Foundation
import Testing

/// Finding other browsers and their profiles (#654).
struct BrowserFinderTests {
  private func names(_ folder: OtherBrowserFolder) -> [String] {
    BrowserFinder.profiles(in: folder.root, scratchParent: folder.scratch).map { "\($0.browser.rawValue): \($0.name)" }
  }

  @Test func aMacWithoutOtherBrowsersHasNone() async throws {
    try await OtherBrowserFolder.with { #expect(names($0) == []) }
  }

  @Test func oneBrowsersFolderIsEnoughToOfferTheImport() async throws {
    try await OtherBrowserFolder.with { folder in
      #expect(!BrowserFinder.hasBrowser(in: folder.root))
      try folder.write("not a folder", to: "Vivaldi")
      #expect(!BrowserFinder.hasBrowser(in: folder.root))
      try folder.write("", to: "Firefox/profiles.ini")
      #expect(BrowserFinder.hasBrowser(in: folder.root))
    }
  }

  @Test func everyBrowserIsFoundInItsOwnFolder() async throws {
    let folders: [(OtherBrowser, String)] = [
      (.chrome, "Google/Chrome"), (.chromeCanary, "Google/Chrome Canary"), (.chromium, "Chromium"),
      (.edge, "Microsoft Edge"), (.edgeBeta, "Microsoft Edge Beta"), (.brave, "BraveSoftware/Brave-Browser"),
      (.vivaldi, "Vivaldi"), (.opera, "com.operasoftware.Opera"), (.operaGX, "com.operasoftware.OperaGX"),
    ]
    #expect(folders.count == OtherBrowser.allCases.count - 1)
    try await OtherBrowserFolder.with { folder in
      for (_, path) in folders { try folder.write("{}", to: "\(path)/Default/Preferences") }
      let found = BrowserFinder.profiles(in: folder.root, scratchParent: folder.scratch)
      #expect(found.map(\.browser) == folders.map(\.0))
      // macOS lists the temporary folder's files under /private.
      #expect(
        found.map { $0.directory.resolvingSymlinksInPath().path }
          == folders.map { folder.root.appendingPathComponent("\($0.1)/Default").resolvingSymlinksInPath().path })
    }
  }

  @Test func chromiumProfilesHaveTheirNamesAndHelpersAreLeftOut() async throws {
    try await OtherBrowserFolder.with { folder in
      for name in ["Profile 10", "Default", "Profile 2", "Guest Profile", "System Profile"] {
        try folder.write("{}", to: "Google/Chrome/\(name)/Preferences")
      }
      try folder.write("x", to: "Google/Chrome/Crashpad/settings.dat")
      try folder.write(
        #"{"profile":{"info_cache":{"Default":{"name":"Work"},"Profile 2":{"name":"  "},"Gone":{"name":"Old"}}}}"#,
        to: "Google/Chrome/Local State")
      #expect(names(folder) == ["chrome: Work", "chrome: Profile 2", "chrome: Profile 10"])
    }
  }

  @Test(arguments: ["", "not json", "[]", #"{"profile":{"info_cache":[1]}}"#])
  func damagedNamesLeaveTheFolderNames(_ state: String) async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write("{}", to: "Vivaldi/Default/Preferences")
      try folder.write(state, to: "Vivaldi/Local State")
      #expect(names(folder) == ["vivaldi: Default"])
    }
  }

  @Test func anOlderOperaHasItsProfileRightInItsFolder() async throws {
    try await OtherBrowserFolder.with { folder in
      try folder.write("{}", to: "com.operasoftware.Opera/Preferences")
      try folder.write("{}", to: "Google/Chrome/Preferences")
      #expect(names(folder) == ["opera: Opera"])
    }
  }

  @Test func firefoxProfilesComeFromItsList() async throws {
    try await OtherBrowserFolder.with { folder in
      for path in ["Firefox/Profiles/a.default", "Elsewhere/b", "Firefox/Profiles/unlisted"] {
        try folder.write("", to: "\(path)/places.sqlite")
      }
      let elsewhere = folder.root.appendingPathComponent("Elsewhere/b").path
      let list = [
        "[Install1234]", "Default=Profiles/a.default", "Name=No", "", "[Profile1]", "Name=Home", "IsRelative=1",
        "Path=Profiles/a.default", "", "[Profile0]", "Name=Away=1", "IsRelative=0", "Path=\(elsewhere)", "",
        "[Profile2]", "Name=Never opened", "IsRelative=1", "Path=Profiles/gone", "", "[Profile3]", "Name=No path", "",
        "[General]", "Version=2", "Path=Profiles/unlisted",
      ]
      for end in ["\n", "\r\n"] {
        try folder.write(list.joined(separator: end), to: "Firefox/profiles.ini")
        #expect(names(folder) == ["firefox: Home", "firefox: Away=1"])
      }
      let found = BrowserFinder.profiles(in: folder.root, scratchParent: folder.scratch)
      #expect(found.last?.directory.path == elsewhere)
    }
  }

  /// Only the first profile of a group is in `profiles.ini`, under a name the user never sees.
  @Test func firefoxGroupsAddTheirProfilesAndNames() async throws {
    try await OtherBrowserFolder.with { folder in
      for name in ["one", "two"] { try folder.write("", to: "Firefox/Profiles/\(name)/places.sqlite") }
      try folder.write(
        "[Profile0]\nName=default-release\nIsRelative=1\nPath=Profiles/one\nStoreID=abc\n", to: "Firefox/profiles.ini")
      try folder.database(
        "Firefox/Profile Groups/abc.sqlite",
        """
        CREATE TABLE Profiles (id INTEGER PRIMARY KEY, path TEXT, name TEXT, avatar TEXT);
        INSERT INTO Profiles VALUES (1, 'Profiles/one', 'Personal', ''), (2, 'Profiles/two', 'Work', ''),
          (3, 'Profiles/gone', 'Deleted', '');
        """)
      try folder.write("not a database", to: "Firefox/Profile Groups/bad.sqlite")
      let before = try folder.state()
      #expect(names(folder) == ["firefox: Personal", "firefox: Work"])
      #expect(try folder.state() == before)
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.scratch.path) == [])
    }
  }
}
