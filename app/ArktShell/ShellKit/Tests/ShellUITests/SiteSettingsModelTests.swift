import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing
@testable import ShellUI

/// Settings' list of sites as data (#133, #629), on InMemoryEngine: the words, the search and the permission, an open
/// site that keeps what was put back, and the two resets.
@MainActor
struct SiteSettingsModelTests {
  private static let guide = "https://fieldguide.example"
  private static let meet = "https://meet.example"
  private static let news = "https://news.example"

  private func engine() -> InMemoryEngine {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: Self.guide)
    engine.setPermission(.microphone, to: .allow, forOrigin: Self.guide)
    engine.setPermission(.location, to: .block, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .allow, forOrigin: Self.meet)
    engine.setPermission(.microphone, to: .allow, forOrigin: Self.meet)
    engine.setPermission(.notifications, to: .allow, forOrigin: Self.meet)
    engine.setPermission(.notifications, to: .block, forOrigin: Self.news)
    return engine
  }

  private func permission(_ kind: SitePermissionKind, _ title: String, _ setting: PermissionSetting,
                          isDefault: Bool = false) -> SitePermission {
    SitePermission(kind: kind, title: title, setting: setting, isDefault: isDefault)
  }

  // MARK: Words

  @Test func theListNamesEachSiteAndWhatItMayDo() {
    let model = SiteSettingsModel(engine: engine())
    #expect(model.sites.map(\.name) == ["fieldguide.example", "meet.example", "news.example"])
    #expect(model.sites.map(\.summary) == ["Camera and microphone allowed, location blocked",
                                          "Camera, microphone and notifications allowed", "Notifications blocked"])
    #expect(model.sites.map(\.letter) == ["F", "M", "N"])
    #expect(model.openOrigin == nil)
  }

  @Test func theSummaryKeepsNamesAndLeavesDefaultsOut() {
    #expect(SiteSettingsModel.summary([
      permission(.usbDevices, "USB devices", .block), permission(.javascript, "JavaScript", .block),
      permission(.popups, "Pop-ups and redirects", .allow), permission(.sound, "Sound", .allow, isDefault: true),
    ]) == "Pop-ups and redirects allowed, USB devices and JavaScript blocked")
    #expect(SiteSettingsModel.summary([permission(.notifications, "Notifications", .ask)])
      == "Notifications set to ask")
    #expect(SiteSettingsModel.summary([permission(.camera, "Camera", .ask, isDefault: true)])
      == "Uses your general settings")
  }

  @Test func twoAddressesOfOneHostAreToldApart() {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: "http://fieldguide.example")
    engine.setPermission(.camera, to: .block, forOrigin: "https://fieldguide.example")
    engine.setPermission(.camera, to: .block, forOrigin: "https://www.alpha.example")
    let model = SiteSettingsModel(engine: engine)
    #expect(Set(model.sites.map(\.name)) == ["http://fieldguide.example", "https://fieldguide.example",
                                             "www.alpha.example"])
    #expect(Set(model.sites.map(\.letter)) == ["F", "A"], "the tile leaves out the scheme and www.")
  }

  /// The list writes a host as the address bar does (#697): a look-alike in its encoded form.
  @Test func aHostFollowsTheSharedDisplayRule() {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: "https://xn--mnchen-3ya.de")
    engine.setPermission(.camera, to: .allow, forOrigin: "https://xn--80ak6aa92e.com")
    let model = SiteSettingsModel(engine: engine)
    #expect(Set(model.sites.map(\.name)) == ["m\u{00FC}nchen.de", "xn--80ak6aa92e.com"])
    model.query = "m\u{00FC}nchen"
    #expect(model.shownSites.map(\.origin) == ["https://xn--mnchen-3ya.de"])
    model.query = "xn--mnchen"
    #expect(model.shownSites.count == 1, "the engine's form is found too")
  }

  // MARK: Search and permission

  @Test func searchAndPermissionNarrowTheListTogether() {
    let model = SiteSettingsModel(engine: engine())
    #expect(model.filters.map(\.title) == ["Location", "Camera", "Microphone", "Notifications"])
    model.setFilter(.notifications)
    #expect(model.shownSites.map(\.name) == ["meet.example", "news.example"])
    model.query = " NEWS "
    #expect(model.shownSites.map(\.name) == ["news.example"])
    model.query = "nothing"
    #expect(model.shownSites.isEmpty)
    #expect(!model.isEmpty, "the sites are only hidden")
    model.query = "   "
    model.setFilter(nil)
    #expect(model.shownSites.count == 3)
  }

  @Test func aPermissionNoSiteHasAnyMoreIsNoFilter() {
    let model = SiteSettingsModel(engine: engine())
    model.setFilter(.location)
    model.reset(Self.guide)
    #expect(model.filter == nil)
    #expect(model.shownSites.map(\.name) == ["meet.example", "news.example"])
  }

  // MARK: The open site

  @Test func oneSiteIsOpenAtATime() {
    let model = SiteSettingsModel(engine: engine())
    model.toggle(Self.guide)
    #expect(model.openOrigin == Self.guide)
    model.toggle(Self.meet)
    #expect(model.openOrigin == Self.meet)
    model.toggle(Self.meet)
    #expect(model.openOrigin == nil)
  }

  @Test func aChangeReachesTheEngineAtOnce() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    model.set(.camera, to: .block)
    #expect(engine.sitesWithPermissions().first?.permissions.first { $0.kind == .camera }?.setting == .block)
    #expect(model.sites.first?.summary == "Microphone allowed, location and camera blocked")
  }

  /// A permission put back to the default stays in the open site, in its place, so the choice can be taken back.
  @Test func aPermissionPutBackStaysUntilTheSiteCloses() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    let kinds = model.sites.first?.permissions.map(\.kind)
    model.set(.camera, to: .ask)
    #expect(engine.sitesWithPermissions().first?.permissions.map(\.kind) == [.location, .microphone])
    #expect(model.sites.first?.permissions.map(\.kind) == kinds, "no row moves")
    #expect(model.sites.first?.permissions.first { $0.kind == .camera }?.setting == .ask)
    model.set(.camera, to: .allow)
    #expect(engine.sitesWithPermissions().first?.permissions.count == 3, "and back again")
    model.set(.camera, to: .ask)
    model.toggle(Self.guide)
    #expect(model.sites.first?.permissions.map(\.kind) == [.location, .microphone])
  }

  @Test func aSiteWithEverythingPutBackStaysInItsPlaceUntilItCloses() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.news)
    model.set(.notifications, to: .ask)
    #expect(engine.sitesWithPermissions().count == 2)
    #expect(model.sites.map(\.name) == ["fieldguide.example", "meet.example", "news.example"])
    #expect(model.sites.last?.canReset == false)
    model.toggle(Self.guide)
    #expect(model.sites.map(\.name) == ["fieldguide.example", "meet.example"])
  }

  @Test func theFirstSiteWithEverythingPutBackStaysFirst() {
    let engine = InMemoryEngine()
    engine.setPermission(.camera, to: .allow, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .allow, forOrigin: Self.meet)
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    model.set(.camera, to: .ask)
    #expect(model.sites.map(\.name) == ["fieldguide.example", "meet.example"])
  }

  /// A page's own panel changes a site while Settings is open.
  @Test func changesFromElsewhereAreReadOnRefresh() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    engine.setPermission(.sound, to: .block, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .ask, forOrigin: Self.guide)
    engine.setPermission(.camera, to: .allow, forOrigin: "https://alpha.example")
    model.refresh()
    #expect(model.sites.map(\.name).first == "alpha.example")
    #expect(model.sites[1].permissions.map(\.kind) == [.location, .microphone, .sound], "what is new comes last")
    #expect(model.openOrigin == Self.guide)
    engine.resetPermissions(forOrigin: Self.guide)
    model.refresh()
    #expect(model.openOrigin == nil, "the open site was reset elsewhere")
    #expect(!model.sites.contains { $0.origin == Self.guide })
  }

  // MARK: Reset

  @Test func resetTakesOneSiteOffTheList() {
    let engine = engine()
    let model = SiteSettingsModel(engine: engine)
    model.toggle(Self.guide)
    model.set(.camera, to: .ask)
    model.reset(Self.guide)
    #expect(model.sites.map(\.name) == ["meet.example", "news.example"])
    #expect(model.openOrigin == nil)
    #expect(engine.sitesWithPermissions().count == 2)
  }

  /// All sites, also those a search hides; what a site keeps on the Mac stays.
  @Test func resetAllTakesEverySiteWhateverTheSearchShows() {
    let engine = engine()
    engine.setSiteData(SiteData(cookies: 14, bytes: 2_400_000), forOrigin: Self.guide)
    let tab = engine.createTab(url: URL(string: "\(Self.guide)/"))
    let model = SiteSettingsModel(engine: engine)
    model.query = "news"
    #expect(model.resettableCount == 3)
    model.resetAll()
    #expect(model.isEmpty)
    #expect(engine.sitesWithPermissions().isEmpty)
    #expect(engine.pageInfo(of: tab)?.siteData?.cookies == 14)
  }

  @Test func theQuestionCountsTheSites() {
    let locale = Locale(identifier: "en_US")
    #expect(SiteSettingsModel.resetAllText(count: 1, locale: locale)
      == "1 site goes back to your general settings. Cookies and site data stay.")
    #expect(SiteSettingsModel.resetAllText(count: 1_200, locale: locale)
      == "1,200 sites go back to your general settings. Cookies and site data stay.")
  }
}
