import ArcImport
@testable import CoreBridge
import EngineAPI
import Foundation
import ShellUI
import Testing

/// The From list around the flows (#654).
@MainActor
struct BrowserDataImportPickerTests {
  static func profile(_ browser: OtherBrowser, _ name: String) -> BrowserProfile {
    BrowserProfile(browser: browser, name: name,
                   directory: URL(fileURLWithPath: "/nonexistent/\(browser.rawValue)/\(name)"))
  }

  /// A list of the browser with Spaces, one other and Safari, each over a script.
  @MainActor final class Rig {
    let engine = RecordingImportEngine()
    let reading = ScriptedReading()
    let importer = FakeProfileImporter()
    var outcomes: [BrowserDataImportOutcome] = []
    private(set) var picker: BrowserDataImportPicker!
    static let sources = [
      BrowserDataSource(id: "chrome", title: "Google Chrome"), BrowserDataSources.sidebarBrowser,
      BrowserDataSources.safari,
    ]

    init(preferred: String? = "chrome", _ sources: [BrowserDataSource] = Rig.sources) {
      let choices = sources.map { source in
        BrowserDataImportPicker.Choice(source) { [unowned self] in self.flow(source) }
      }
      picker = BrowserDataImportPicker(locale: Locale(identifier: "en_US")) {
        .init(choices, preferred: preferred)
      }
      picker.onFinish = { [unowned self] in self.outcomes.append($0) }
    }

    private func flow(_ source: BrowserDataSource) -> any BrowserDataImportSource {
      if source.id == BrowserDataSources.sidebarBrowser.id {
        return BrowserDataImportModel(coordinator: importer, root: URL(fileURLWithPath: "/nonexistent"), spaces: nil)
      }
      return OtherBrowserImportModel(
        engine: engine,
        subject: source.kind == .safari ? .safari : .profile(BrowserDataImportPickerTests.profile(.chrome, "A")),
        read: reading.read)
    }

    var state: BrowserDataImportState { picker.state }
  }

  @Test func thePreferredBrowserIsShownAtOnce() async {
    let rig = Rig()
    rig.picker.start()
    #expect(rig.state.phase == .counting)
    #expect(!rig.state.showsSources)
    #expect(await settle { rig.state.phase == .consent })
    #expect(rig.state.sourceID == "chrome")
    #expect(rig.state.sources == Rig.sources)
    #expect(rig.state.showsSources)
  }

  @Test func anotherChoiceReplacesTheFlowAndALateAnswerOfTheOldOneIsIgnored() async {
    let rig = Rig()
    rig.picker.start()
    #expect(await settle { rig.state.phase == .consent })
    rig.picker.chooseSource("safari")
    #expect(rig.state.phase == .file)
    #expect(rig.state.sourceID == "safari")
    let before = rig.state
    await rig.reading.answer(.success(OtherBrowserImportModelTests.found()))
    for _ in 0..<50 { await Task.yield() }
    #expect(rig.state == before)
    #expect(rig.outcomes.isEmpty)
  }

  /// One coordinator serves the browser with Spaces: choosing it again must wait until its first run is over.
  @Test func theBrowserWithSpacesStartsAgainOnlyWhenItsOldRunIsOver() async {
    let rig = Rig(preferred: BrowserDataSources.sidebarBrowser.id)
    rig.picker.start()
    #expect(await settle { rig.importer.runs == 1 })
    rig.picker.chooseSource("chrome")
    #expect(rig.importer.cancels == 1)
    rig.picker.chooseSource(BrowserDataSources.sidebarBrowser.id)
    for _ in 0..<50 { await Task.yield() }
    #expect(rig.importer.runs == 1)
    rig.importer.finish(BrowserDataImportModelTests.summary([:], cancelled: true))
    #expect(await settle { rig.importer.runs == 2 })
    #expect(rig.outcomes.isEmpty)
  }

  @Test func theListIsGoneOnceTheImportRuns() async {
    let rig = Rig()
    rig.picker.start()
    #expect(await settle { rig.state.phase == .consent })
    rig.picker.beginImport()
    #expect(!rig.state.showsSources)
    rig.picker.chooseSource("safari")
    #expect(rig.state.sourceID == "chrome")
    await rig.reading.answer(.success(OtherBrowserImportModelTests.found()))
    #expect(await settle { rig.state.phase == .result })
    rig.picker.finish()
    #expect(rig.state.phase == .dismissed)
    #expect(rig.outcomes.map(\.importedAnything) == [true])
  }

  @Test func aCancelBeforeTheListIsThereCloses() {
    let rig = Rig()
    rig.picker.start()
    rig.picker.cancel()
    #expect(rig.state.phase == .dismissed)
    #expect(rig.outcomes.count == 1)
  }

  // MARK: The list

  @Test func aProfileIsNamedOnlyWhereThereAreSeveral() {
    let list = BrowserDataSources.list(
      [Self.profile(.chrome, "Personal"), Self.profile(.chrome, "Work"), Self.profile(.edge, "Profile 1")],
      hasSidebarBrowser: true, offersBookmarks: true)
    #expect(list.map(\.title) == [
      "Google Chrome, Personal", "Google Chrome, Work", "Microsoft Edge", "Arc", "Safari", "Bookmarks file",
    ])
    #expect(list.map(\.menuTitle).suffix(2) == ["Safari...", "Bookmarks file..."])
    #expect(Set(list.map(\.id)).count == list.count)
    let shipped = BrowserDataSources.list([], hasSidebarBrowser: false)
    #expect(shipped == [BrowserDataSources.safari], "no bookmarks file while bookmarks are not offered")
  }

  @Test func theDefaultBrowserIsPreferred() {
    let list = BrowserDataSources.list(
      [Self.profile(.chrome, "A"), Self.profile(.firefox, "B")], hasSidebarBrowser: true)
    func preferred(_ bundle: String?) -> String? {
      BrowserDataSources.preferred(in: list, defaultBrowser: bundle).flatMap { id in list.first { $0.id == id }?.title }
    }
    #expect(preferred("org.mozilla.firefox") == "Firefox")
    #expect(preferred("com.apple.safari") == "Safari")
    #expect(preferred("dev.example.other") == "Arc")
    #expect(preferred(nil) == "Arc")
    #expect(BrowserDataSources.preferred(in: Array(list.prefix(2)), defaultBrowser: nil) == list[0].id)
  }
}
