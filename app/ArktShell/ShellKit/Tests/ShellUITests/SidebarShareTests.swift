import AppKit
import Foundation
import Testing
@testable import ShellUI

/// Share in the sidebar menus (#362, BH-095, BH-126): which links a row shares and when its item is enabled.
@MainActor
struct SidebarShareTests {
  private let sidebar = StubSidebar()
  private let work: SpaceID

  init() {
    work = sidebar.addSpace(title: "Work")
  }

  private func url(_ text: String) throws -> URL { try #require(URL(string: text)) }

  private func share(_ title: String, _ ids: [NodeID], pages: [NodeID: URL] = [:]) throws -> SidebarMenuEntry {
    var context = SidebarMenuContext(spaces: [(work, "Work")])
    context.pageURLs = pages
    let menu = SidebarContextMenu.entries(for: .rows(ids), in: sidebar, context: context)
    return try #require(menu.first { $0.title == title }, "no item \(title)")
  }

  // MARK: Which links

  @Test(arguments: ["https://example.com/a", "http://example.com", "HTTPS://EXAMPLE.COM/A", "http://localhost:3000/"])
  func webLinksAreShared(_ text: String) throws {
    #expect(SidebarShare.isShareable(try url(text)))
  }

  @Test(arguments: ["about:blank", "file:///tmp/a.html", "chrome://settings", "chrome-extension://abc/page.html",
                    "data:text/html,hi", "javascript:void(0)", "blob:https://example.com/1", "mailto:a@example.com",
                    "view-source:https://example.com/", "https:///path"])
  func otherLinksAreNot(_ text: String) throws {
    #expect(!SidebarShare.isShareable(try url(text)))
  }

  /// A folder's links in sidebar order, nested folders and split panes included; other links are left out.
  @Test func aFolderSharesEveryTabInOrder() throws {
    let folder = sidebar.addFolder(title: "F", in: .pinned(work))
    sidebar.addTab(url: try url("https://example.com/1"), title: "1", in: .folder(folder))
    let inner = sidebar.addFolder(title: "Inner", in: .folder(folder))
    sidebar.addTab(url: try url("https://example.com/2"), title: "2", in: .folder(inner))
    sidebar.addTab(url: try url("about:blank"), title: "blank", in: .folder(inner))
    let split = sidebar.addSplit(in: .folder(folder))
    sidebar.addTab(url: try url("https://example.com/3"), title: "3", in: .split(split))
    sidebar.addTab(url: try url("https://example.com/4"), title: "4", in: .split(split))

    #expect(SidebarShare.links(of: [folder], in: sidebar) { _ in nil }.map(\.absoluteString)
            == (1...4).map { "https://example.com/\($0)" })
  }

  /// The page's address wins over the saved one, as Copy Link has it, also when it is not a link to share.
  @Test func theOpenPageDecidesTheLink() throws {
    let moved = sidebar.addTab(url: try url("https://example.com/saved"), title: "M", in: .pinned(work))
    let local = sidebar.addTab(url: try url("https://example.com/local"), title: "L", in: .pinned(work))
    let pages = [moved: try url("https://example.com/now"), local: try url("file:///tmp/a.html")]
    #expect(SidebarShare.links(of: [moved, local], in: sidebar) { pages[$0] } == [try url("https://example.com/now")])
  }

  // MARK: The items

  @Test func aFolderShareIsEnabledWithALink() throws {
    let folder = sidebar.addFolder(title: "F", in: .pinned(work))
    let tab = sidebar.addTab(url: try url("about:blank"), title: "T", in: .folder(folder))
    let item = try share("Share", [folder], pages: [tab: try url("https://example.com/")])
    #expect(item.isEnabled)
    #expect(item.action == .share([folder]))
  }

  @Test func shareSplitViewSharesTheSplitAndAPaneSharesItself() throws {
    let split = sidebar.addSplit(in: .today(work))
    let left = sidebar.addTab(url: try url("https://example.com/l"), title: "L", in: .split(split))
    let right = sidebar.addTab(url: try url("about:blank"), title: "R", in: .split(split))
    #expect(try share("Share Split View", [split]).isEnabled)
    #expect(try share("Share Split View", [split]).action == .share([split]))
    #expect(try share("Share", [left]).isEnabled)
    #expect(try share("Share", [left]).action == .share([left]))
    #expect(try !share("Share", [right]).isEnabled, "this pane has no link")
  }

  @Test func shareIsDisabledWithNothingToShare() throws {
    let empty = sidebar.addFolder(title: "Empty", in: .pinned(work))
    #expect(try !share("Share", [empty]).isEnabled)
    let folder = sidebar.addFolder(title: "F", in: .pinned(work))
    let tab = sidebar.addTab(url: try url("https://example.com/"), title: "T", in: .folder(folder))
    #expect(try !share("Share", [folder], pages: [tab: try url("file:///tmp/a.html")]).isEnabled,
            "the open page decides, not the saved link")
  }

  @Test func aTabSharesItselfFromEverySection() throws {
    let link = try url("https://example.com/")
    for location in [SidebarLocation.today(work), .pinned(work)] {
      let tab = sidebar.addTab(url: link, title: "T", in: location)
      #expect(try share("Share", [tab]).isEnabled)
      #expect(try share("Share", [tab]).action == .share([tab]))
      #expect(try !share("Share", [tab], pages: [tab: try url("file:///tmp/a.html")]).isEnabled)
    }
  }

  @Test func aFavoriteTileSharesItsTabOrItsWholeSplit() throws {
    let link = try url("https://example.com/")
    let tab = sidebar.addTab(url: link, title: "T", in: .favorites(profile: "default"))
    let split = sidebar.addSplit(in: .favorites(profile: "default"))
    let pane = sidebar.addTab(url: link, title: "L", in: .split(split))
    func item(_ title: String, _ id: NodeID, _ pages: [NodeID: URL] = [:]) throws -> SidebarMenuEntry {
      var context = SidebarMenuContext()
      context.pageURLs = pages
      let menu = SidebarContextMenu.entries(for: .favorite(id), in: sidebar, context: context)
      return try #require(menu.first { $0.title == title }, "no item \(title)")
    }
    #expect(try item("Share", tab).action == .share([tab]))
    #expect(try item("Share", tab).isEnabled)
    #expect(try item("Share Split View", split).action == .share([split]))
    #expect(try item("Share Split View", split).isEnabled)
    let local = try url("file:///tmp/a.html")
    #expect(try !item("Share", tab, [tab: local]).isEnabled)
    #expect(try !item("Share Split View", split, [pane: local]).isEnabled)
  }

  /// A selection shares the links it has, and one web link is enough to enable the item.
  @Test func aSelectionSharesTheLinksItHas() throws {
    let web = sidebar.addTab(url: try url("https://example.com/1"), title: "1", in: .today(work))
    let blank = sidebar.addTab(url: try url("about:blank"), title: "B", in: .today(work))
    let other = sidebar.addTab(url: try url("about:blank"), title: "C", in: .today(work))
    #expect(try share("Share", [web, blank]).isEnabled)
    #expect(try share("Share", [web, blank]).action == .share([web, blank]))
    #expect(try !share("Share", [blank, other]).isEnabled)
  }

  /// A folder selected together with a tab in it shares that tab once; two tabs with one address stay two links.
  @Test func aTabIsSharedOnce() throws {
    let link = try url("https://example.com/")
    let folder = sidebar.addFolder(title: "F", in: .pinned(work))
    let tab = sidebar.addTab(url: link, title: "1", in: .folder(folder))
    let twin = sidebar.addTab(url: link, title: "2", in: .pinned(work))
    #expect(SidebarShare.links(of: [folder, tab, twin], in: sidebar) { _ in nil } == [link, link])
  }

  // MARK: The picker's lifetime

  /// The share sheet's picker is held while it is open, and a chosen service keeps it, because it runs afterwards.
  /// Dismissing the sheet lets go of it. The pickers here are made and never shown.
  @Test func anOpenPickerIsHeldUntilItIsDismissed() throws {
    weak var shown: NSSharingServicePicker?
    let system = SystemSharePicker { picker, _ in shown = picker }
    let request = SidebarShareRequest(links: [try url("https://example.com/")], view: NSView(), rect: .zero)

    autoreleasepool { system.show(request) }
    #expect(shown != nil, "held while open")

    let service = NSSharingService(title: "Test", image: NSImage(), alternateImage: nil) {}
    try autoreleasepool { system.sharingServicePicker(try #require(shown), didChoose: service) }
    #expect(shown != nil, "the chosen service has not run yet")

    try autoreleasepool { system.sharingServicePicker(try #require(shown), didChoose: nil) }
    #expect(shown == nil, "dismissed")
  }

  /// A late dismissal of the sheet before does not let go of the open one.
  @Test func anEarlierPickersDismissalKeepsTheOpenOne() throws {
    var pickers: [NSSharingServicePicker] = []
    let system = SystemSharePicker { picker, _ in pickers.append(picker) }
    let request = SidebarShareRequest(links: [try url("https://example.com/")], view: NSView(), rect: .zero)
    autoreleasepool {
      system.show(request)
      system.show(request)
      system.sharingServicePicker(pickers[0], didChoose: nil)
    }
    weak var open = pickers[1]
    autoreleasepool { pickers.removeAll() }
    #expect(open != nil)
  }
}
