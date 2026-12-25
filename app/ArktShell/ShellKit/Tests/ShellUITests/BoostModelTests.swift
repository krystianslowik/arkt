import CoreGraphics
import EngineAPI
import EngineAPITestSupport
import Foundation
import Testing
@testable import ShellUI

@MainActor
struct BoostModelTests {
  static let site = "fieldguide.example"

  private func center(_ boosts: [SiteBoost] = [], scripts: Bool = true) throws -> (BoostsCenter, InMemoryBoosts) {
    let engine = InMemoryEngine()
    engine.offersBoosts = true
    engine.inMemoryBoosts.runsScripts = scripts
    return (try #require(BoostsCenter(engine: engine, boosts: boosts)), engine.inMemoryBoosts)
  }

  private func boost(_ site: String = site, _ edit: (inout SiteBoost) -> Void) -> SiteBoost {
    var boost = SiteBoost(site: site)
    edit(&boost)
    return boost
  }

  // MARK: Style

  @Test func aSiteIsShownByTheRuleForHosts() {
    #expect(SiteBoost.shown("fieldguide.example") == "fieldguide.example")
    #expect(SiteBoost.shown("localhost:3000") == "localhost:3000")
    #expect(SiteBoost.shown("xn--mnchen-3ya.example:8080") == "m\u{FC}nchen.example:8080")
    #expect(SiteBoost.shown("xn--80ak6aa92e.com") == "xn--80ak6aa92e.com", "a look-alike stays encoded")
    #expect(SiteBoost.shown("[::1]:80") == "[::1]:80")
  }

  @Test func aPageColorHasALightAndADarkValue() {
    let css = BoostStyle.css(of: boost { $0.pageColor = .paper })
    #expect(css.contains("background: rgb(244 236 218 / 1.0) !important"))
    #expect(css.contains("@media (prefers-color-scheme: dark)"))
    #expect(css.contains("background: rgb(43 38 32 / 1.0) !important"))
    #expect(css.contains("rgb(32 35 33 / 0.64)"))
  }

  @Test func nightIsDarkInBoth() {
    let css = BoostStyle.css(of: boost { $0.pageColor = .night })
    #expect(!css.contains("@media"))
    #expect(css.contains("color-scheme: dark"))
    #expect(css.contains("color: rgb(250 249 245 / 1.0) !important"))
  }

  @Test func theUsersCSSComesLast() {
    let css = BoostStyle.css(of: boost {
      $0.font = .serif
      $0.hidden = [.init(selector: "div.signup", name: "Newsletter banner")]
      $0.css = "p { hyphens: auto"
    })
    #expect(css.hasSuffix("div.signup\n{ display: none !important; }\np { hyphens: auto"))
    #expect(css.contains("Georgia"))
  }

  @Test(arguments: ["div.signup", "#a > li:nth-child(2)", "[data-x=\"a ) b\"]", ".md\\:flex", "a, b"])
  func aSelectorIsHidden(_ selector: String) { #expect(BoostStyle.isSelector(selector)) }

  @Test(arguments: ["", " ", "a { color: red } b", "a} body", "@import url(x)", "a/* b", "a;b", "a\nb", "[x=\"a", "a)",
                    ":not(a", "a\\", "</style>"])
  func whatIsNoSelectorIsNot(_ text: String) throws {
    #expect(!BoostStyle.isSelector(text))
    let (center, _) = try center()
    #expect(!center.hide(BoostElement(selector: text, name: "x", frame: .zero), on: Self.site))
    #expect(center.boosts.isEmpty)
  }

  @Test func aNameFromANewerBuildIsKeptAndDoesNothing() {
    let boost = boost { $0.pageColorName = "coral" }
    #expect(BoostStyle.css(of: boost).isEmpty)
    #expect(!boost.isEmpty)
  }

  // MARK: Center

  @Test func anEngineWithoutBoostsHasNoCenter() {
    #expect(BoostsCenter(engine: InMemoryEngine(), boosts: []) == nil)
  }

  @Test func storedBoostsApplyFromTheStartAndNothingIsStored() throws {
    let (center, engine) = try center([boost("b.example") { $0.css = "b {}" }, boost("a.example") { $0.css = "a {}" },
                                       boost("c.example") { $0.css = "c {}"; $0.isOn = false }])
    #expect(engine.applied.map(\.site) == ["a.example", "b.example"])
    #expect(center.boosts.map(\.site) == ["a.example", "b.example", "c.example"])
  }

  @Test func turningOffKeepsEverything() throws {
    let (center, engine) = try center([boost { $0.css = "a {}"; $0.script = "run()" }])
    var stored: [SiteBoost?] = []
    center.onChange = { stored.append($1) }
    center.setOn(false, for: Self.site)
    #expect(engine.applied.isEmpty)
    #expect(center.boost(of: Self.site)?.css == "a {}")
    #expect(stored.count == 1 && stored.first??.script == "run()")
    center.setOn(true, for: Self.site)
    #expect(engine.applied == [BoostContent(site: Self.site, css: "a {}", script: "run()")])
  }

  @Test func aTypedScriptWaitsForTheUser() throws {
    let (center, engine) = try center([boost { $0.script = "old()" }])
    center.change(Self.site) { $0.typeScript("new()") }
    #expect(engine.applied.map(\.script) == ["old()"])
    #expect(engine.applyCount == 1)
    center.runScript(of: Self.site)
    #expect(engine.applied.map(\.script) == ["new()"])
    #expect(center.boost(of: Self.site)?.scriptDraft == nil)
  }

  @Test func anEngineWithoutScriptsGetsNone() throws {
    let (_, engine) = try center([boost { $0.script = "run()"; $0.css = "a {}" }], scripts: false)
    #expect(engine.applied == [BoostContent(site: Self.site, css: "a {}")])
  }

  @Test func theLastChangeTakenBackLeavesNoBoost() throws {
    let (center, engine) = try center()
    var stored: [SiteBoost?] = []
    center.onChange = { stored.append($1) }
    center.change(Self.site) { $0.pageColor = .sage }
    center.change(Self.site) { $0.pageColor = nil }
    #expect(center.boosts.isEmpty && engine.applied.isEmpty)
    #expect(stored.count == 2 && stored.last! == nil)
    center.change(Self.site) { _ in }
    #expect(stored.count == 2)
  }

  @Test func hidingTwiceListsOnce() throws {
    let (center, _) = try center()
    let banner = BoostElement(selector: "div.signup", name: "Newsletter banner", frame: .zero)
    center.hide(banner, on: Self.site)
    center.hide(banner, on: Self.site)
    #expect(center.boost(of: Self.site)?.hidden == [.init(selector: "div.signup", name: "Newsletter banner")])
    center.show("div.signup", on: Self.site)
    #expect(center.boosts.isEmpty)
  }

  @Test func anObserverHearsUntilItIsReleased() throws {
    let (center, _) = try center()
    var heard: [String] = []
    var observation: BoostsCenter.Observation? = center.observe { heard.append($0) }
    center.change(Self.site) { $0.font = .mono }
    observation = nil
    _ = observation
    center.remove(Self.site)
    #expect(heard == [Self.site])
  }

  @Test func theSummaryNamesEachChange() {
    #expect(boost { $0.pageColor = .paper; $0.font = .serif; $0.css = "a {}"
      $0.hidden = [.init(selector: "a", name: "a"), .init(selector: "b", name: "b")] }.summary
      == "Paper, Serif, 2 hidden, CSS")
    #expect(boost { $0.typeScript("run()") }.summary == "JavaScript not run yet")
  }
}
