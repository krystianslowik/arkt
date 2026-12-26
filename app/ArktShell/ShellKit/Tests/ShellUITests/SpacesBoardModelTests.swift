import CoreGraphics
import Foundation
import Testing
@testable import ShellUI

/// What the Library's board shows and where a drop on it lands (#635, design/library-spaces).
@MainActor
struct SpacesBoardModelTests {
  private let source = StubSidebar()
  private let work: SpaceID
  private let home: SpaceID
  private let empty: SpaceID

  init() {
    work = source.addSpace(title: "Work")
    home = source.addSpace(title: "Home")
    empty = source.addSpace(title: "Empty")
  }

  private func tab(_ title: String, _ location: SidebarLocation, host: String = "a.example") -> NodeID {
    source.addTab(url: URL(string: "https://\(host)/\(title.count)")!, title: title, in: location)
  }

  private func split(_ titles: [String], _ location: SidebarLocation) -> (id: NodeID, panes: [NodeID]) {
    let id = source.addSplit(in: location)
    return (id, titles.map { tab($0, .split(id)) })
  }

  private func column(_ space: SpaceID, _ model: SpacesBoardModel) throws -> SpacesColumn {
    try #require(model.column(space))
  }

  // MARK: Columns

  @Test func oneColumnForEachSpaceInSidebarOrder() {
    source.moveSpace(empty, to: 0)
    #expect(SpacesBoardModel(source: source).columns().map(\.title) == ["Empty", "Work", "Home"])
  }

  @Test func pinnedComesBeforeTodayAndAnEmptyGroupIsNotDrawn() throws {
    let a = tab("a", .today(work)), b = tab("b", .pinned(work)), c = tab("c", .today(home))
    let model = SpacesBoardModel(source: source)
    #expect(try column(work, model).lines
      == [.heading(.pinned), .row(b, level: 0), .heading(.today), .row(a, level: 0)])
    #expect(try column(home, model).lines == [.heading(.today), .row(c, level: 0)])
    #expect(try column(empty, model).lines.isEmpty)
    #expect(try column(empty, model).accessibilityLabel == "Empty, 0 tabs")
    #expect(try column(home, model).accessibilityLabel == "Home, 1 tab")
  }

  @Test func aFolderIsClosedUntilOpenedAndItsTabsCount() throws {
    let folder = source.addFolder(title: "Trips", in: .pinned(work))
    let inside = tab("Lisbon", .folder(folder))
    let pair = split(["x", "y"], .folder(folder))
    var model = SpacesBoardModel(source: source)
    #expect(try column(work, model).lines == [.heading(.pinned), .row(folder, level: 0)])
    #expect(try column(work, model).tabCount == 3)
    model.openFolders = [folder]
    #expect(try column(work, model).lines
      == [.heading(.pinned), .row(folder, level: 0), .row(inside, level: 1), .row(pair.id, level: 1)])
    #expect(try column(work, model).tabCount == 3)
  }

  @Test func aSplitIsOneRowWithTheTitlesOfItsTabs() throws {
    let pair = split(["Map", "Guide"], .today(work))
    let model = SpacesBoardModel(source: source)
    #expect(try column(work, model).lines == [.heading(.today), .row(pair.id, level: 0)])
    #expect(try column(work, model).tabCount == 2)
    #expect(model.title(of: pair.id) == "Map | Guide")
    #expect(model.accessibilityLabel(of: pair.id) == "Map | Guide, Split View")
    source.renameNode(pair.id, to: "Trip")
    #expect(model.title(of: pair.id) == "Trip")
  }

  /// #1262: "lodz" finds the title, and no host, also where the host stands for a missing title.
  @Test func theSearchFoldsTitlesAndNotHosts() throws {
    let titled = tab("\u{141}\u{F3}d\u{17A}", .today(work))
    let untitled = tab("", .today(work), host: "\u{142}odz.example")
    _ = tab("Map", .today(work), host: "p\u{E0}ypal.example")
    var model = SpacesBoardModel(source: source)
    model.query = "lodz"
    #expect(try column(work, model).lines == [.heading(.today), .row(titled, level: 0)])
    model.query = "\u{142}odz.ex"
    #expect(try column(work, model).lines == [.heading(.today), .row(untitled, level: 0)])
    model.query = "paypal"
    #expect(model.columns().allSatisfy { $0.lines.isEmpty })
    // A Split View without a name shows the host of its untitled tab.
    let pair = source.addSplit(in: .today(home))
    _ = tab("", .split(pair), host: "stra\u{DF}e.example")
    _ = tab("Guide", .split(pair))
    model.query = "strasse"
    #expect(try column(home, model).lines.isEmpty)
    for query in ["Stra\u{DF}e", "guide"] {
      model.query = query
      #expect(try column(home, model).lines == [.heading(.today), .row(pair, level: 0)], "\(query)")
    }
    source.renameNode(pair, to: "Stra\u{DF}en")
    model.query = "strasse"
    #expect(try column(home, model).lines == [.heading(.today), .row(pair, level: 0)])
  }

  @Test func rowsSayWhetherTheyArePinned() {
    let folder = source.addFolder(title: "Trips", in: .pinned(work))
    let inside = tab("Lisbon", .folder(folder)), today = tab("News", .today(work))
    let model = SpacesBoardModel(source: source)
    #expect(model.accessibilityLabel(of: inside) == "Lisbon, pinned")
    #expect(model.accessibilityLabel(of: today) == "News")
    #expect(model.accessibilityLabel(of: folder) == "Trips, folder, 1 tab, pinned")
  }

  // MARK: Search

  @Test func theSearchFiltersEveryColumnByTitleAndSite() throws {
    let cafe = tab("Caf\u{e9} list", .today(work)), site = tab("Untitled", .pinned(home), host: "cafe.example")
    _ = tab("Other", .today(work))
    let model = SpacesBoardModel(source: source, query: " cafe ")
    #expect(try column(work, model).lines == [.heading(.today), .row(cafe, level: 0)])
    #expect(try column(home, model).lines == [.heading(.pinned), .row(site, level: 0)])
    #expect(try column(work, model).tabCount == 1)
  }

  @Test func aSearchOpensTheFolderAroundWhatItFinds() throws {
    let folder = source.addFolder(title: "Trips", in: .today(work))
    let lisbon = tab("Lisbon", .folder(folder))
    _ = tab("Porto", .folder(folder))
    #expect(try column(work, SpacesBoardModel(source: source, query: "lis")).lines
      == [.heading(.today), .row(folder, level: 0), .row(lisbon, level: 1)])
    let byName = try column(work, SpacesBoardModel(source: source, query: "trips"))
    #expect(byName.lines == [.heading(.today), .row(folder, level: 0)])
    #expect(byName.tabCount == 2)
    #expect(try column(work, SpacesBoardModel(source: source, query: "lis")).heldFolders == [folder])
    #expect(byName.shownFolders.isEmpty)
  }

  /// A folder in one that is found by its name shows as closed: its rows are not there.
  @Test func aFolderInAFoundFolderIsClosed() throws {
    let outer = source.addFolder(title: "Trips", in: .today(work))
    let inner = source.addFolder(title: "Lisbon", in: .folder(outer))
    _ = tab("Hotel", .folder(inner))
    let model = SpacesBoardModel(source: source, query: "trips", openFolders: [outer])
    let found = try column(work, model)
    #expect(found.lines == [.heading(.today), .row(outer, level: 0), .row(inner, level: 1)])
    #expect(found.shownFolders == [outer])
    #expect(found.heldFolders.isEmpty)
  }

  @Test func aSplitIsFoundByOneOfItsTabs() throws {
    let pair = split(["Map", "Guide"], .today(work))
    source.renameNode(pair.id, to: "Trip")
    #expect(try column(work, SpacesBoardModel(source: source, query: "guide")).nodes == [pair.id])
  }

  // MARK: Drops

  private func drop(_ dragged: [NodeID], _ space: SpaceID, line: Int?, below: Bool = false, _ fraction: CGFloat = 0.5,
                    open: Set<NodeID> = []) throws -> SpacesBoardModel.Drop? {
    let model = SpacesBoardModel(source: source, openFolders: open)
    return model.drop(of: model.drag(of: dragged), in: try column(space, model), over: line, below: below,
                      fraction: fraction)
  }

  @Test func onAnEmptySpaceOrAHeaderRowsKeepTheirSection() throws {
    let a = tab("a", .pinned(work))
    let whole = SpacesBoardModel.Drop(place: .space(empty), mark: .column(lines: []))
    #expect(try drop([a], empty, line: nil, below: true) == whole)
    #expect(try drop([a], empty, line: nil) == whole)
    _ = tab("b", .pinned(home))
    #expect(try drop([a], home, line: nil, below: true) == .init(place: .space(home), mark: .column(lines: [2])),
            "below a column with only Pinned")
  }

  @Test func betweenTwoRowsItLandsThere() throws {
    let dragged = tab("a", .pinned(work))
    _ = tab("b", .today(home)); _ = tab("c", .today(home))
    // Lines: Today, b, c.
    #expect(try drop([dragged], home, line: 1, 0.2)
      == .init(place: .at(.today(home), index: 0), mark: .line(before: 1, level: 0)))
    #expect(try drop([dragged], home, line: 1, 0.8)
      == .init(place: .at(.today(home), index: 1), mark: .line(before: 2, level: 0)))
    #expect(try drop([dragged], home, line: nil, below: true)
      == .init(place: .at(.today(home), index: 2), mark: .line(before: 3, level: 0)))
  }

  /// The upper half of "Today" is the end of Pinned, also where no Pinned group is drawn: a tab can be pinned there.
  @Test func theHeadingsDivideTheTwoGroups() throws {
    let dragged = tab("a", .today(work))
    _ = tab("b", .today(home))
    #expect(try drop([dragged], home, line: 0, 0.2)
      == .init(place: .at(.pinned(home), index: 0), mark: .line(before: 0, level: 0)))
    #expect(try drop([dragged], home, line: 0, 0.8)
      == .init(place: .at(.today(home), index: 0), mark: .line(before: 1, level: 0)))
    _ = tab("p", .pinned(home))
    // Lines: Pinned, p, Today, b.
    #expect(try drop([dragged], home, line: 0, 0.8)
      == .init(place: .at(.pinned(home), index: 0), mark: .line(before: 1, level: 0)))
    #expect(try drop([dragged], home, line: 2, 0.2)
      == .init(place: .at(.pinned(home), index: 1), mark: .line(before: 2, level: 0)))
  }

  @Test func aFolderTakesWhatIsDroppedOnItsMiddle() throws {
    let dragged = tab("a", .today(work))
    let folder = source.addFolder(title: "Trips", in: .today(home))
    _ = tab("Lisbon", .folder(folder)); _ = tab("b", .today(home))
    #expect(try drop([dragged], home, line: 1, 0.5)
      == .init(place: .at(.folder(folder), index: 1), mark: .folder(line: 1)))
    #expect(try drop([dragged], home, line: 1, 0.9)
      == .init(place: .at(.today(home), index: 1), mark: .line(before: 2, level: 0)), "closed: after it")
    #expect(try drop([dragged], home, line: 1, 0.9, open: [folder])
      == .init(place: .at(.folder(folder), index: 0), mark: .line(before: 2, level: 1)), "open: first inside")
    #expect(try drop([dragged], home, line: 2, 0.9, open: [folder])
      == .init(place: .at(.folder(folder), index: 1), mark: .line(before: 3, level: 1)))
  }

  @Test func aFolderNeverLandsInItself() throws {
    let folder = source.addFolder(title: "Trips", in: .today(home))
    _ = tab("Lisbon", .folder(folder))
    #expect(try drop([folder], home, line: 2, 0.5, open: [folder]) == nil)
    #expect(try drop([folder], home, line: 1, 0.5)?.mark == .line(before: 2, level: 0), "beside itself: no change")
  }

  /// Rows that keep their sections: a line in each section they go to.
  @Test func onAHeaderItShowsWhereEachSectionLands() throws {
    let pinned = tab("a", .pinned(work)), today = tab("b", .today(work))
    _ = tab("p", .pinned(home)); _ = tab("t", .today(home))
    // Lines: Pinned, p, Today, t.
    #expect(try drop([pinned], home, line: nil) == .init(place: .space(home), mark: .column(lines: [2])))
    #expect(try drop([today], home, line: nil) == .init(place: .space(home), mark: .column(lines: [3])))
    #expect(try drop([pinned, today], home, line: nil) == .init(place: .space(home), mark: .column(lines: [2, 3])))
  }

  @Test func inItsOwnSpaceTheHeaderIsNoTargetAndTheRoomBelowIsToday() throws {
    let a = tab("a", .pinned(work))
    #expect(try drop([a], work, line: nil) == nil)
    #expect(try drop([a], work, line: nil, below: true)
      == .init(place: .at(.today(work), index: 0), mark: .line(before: 2, level: 0)))
  }

  @Test func aSpaceWithAnotherProfileIsNoTarget() throws {
    let a = tab("a", .today(work))
    let other = source.addSpace(title: "Other", profile: "other", theme: StubSidebar.defaultTheme)
    _ = tab("o", .today(other))
    #expect(try drop([a], other, line: nil) == nil)
    #expect(try drop([a], other, line: 1) == nil)
  }
}
