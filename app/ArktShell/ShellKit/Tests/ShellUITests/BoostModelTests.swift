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
    let css = BoostStyle.generatedCSS(of: boost { $0.pageColor = .paper })
    #expect(css.contains("background: rgb(244 236 218 / 1.0) !important"))
    #expect(css.contains("@media (prefers-color-scheme: dark)"))
    #expect(css.contains("background: rgb(56 53 46 / 1.0) !important"))
    #expect(css.contains("rgb(32 35 33 / 0.68)"))
  }

  @Test func nightIsDarkInBoth() {
    let css = BoostStyle.generatedCSS(of: boost { $0.pageColor = .night })
    #expect(!css.contains("@media"))
    #expect(css.contains("color-scheme: dark"))
    #expect(css.contains("color: rgb(250 249 245 / 1.0) !important"))
  }

  /// At user level a declaration without `!important` loses to anything the page says.
  @Test func everyDeclarationOfTheShellIsImportant() {
    for color in [nil] + BoostPageColor.allCases.map(Optional.some) {
      for font in [nil] + BoostFont.allCases.map(Optional.some) {
        let css = BoostStyle.generatedCSS(of: boost {
          $0.pageColor = color
          $0.font = font
          $0.hidden = [.init(selector: "#a", name: "A"), .init(selector: "div.b", name: "B")]
        })
        // Between a "{" and the "}" that follows it; what "@media" opens has another "{" first.
        let blocks = css.split(separator: "{").dropFirst().filter { $0.contains("}") }.compactMap {
          $0.split(separator: "}").first
        }
        let declarations = blocks.flatMap { $0.split(separator: ";") }.filter { !String($0).isBlank }
        #expect(declarations.count >= 2)
        for declaration in declarations {
          #expect(declaration.hasSuffix("!important"), "\(declaration)")
        }
      }
    }
  }

  @Test func theUsersCSSIsASheetOfItsOwn() {
    let content = BoostStyle.content(of: boost {
      $0.font = .serif
      $0.hidden = [.init(selector: "div.signup", name: "Newsletter banner")]
      $0.css = "p { hyphens: auto"
    }, runsScripts: true)
    #expect(content.css == "p { hyphens: auto")
    #expect(content.generatedCSS.hasSuffix("div.signup\n{ display: none !important; }"))
    #expect(content.generatedCSS.contains("Georgia"))
  }

  @Test(arguments: ["div.signup", "#a > li:nth-child(2)", "[data-x=\"a ) b\"]", ".md\\:flex", "a, b",
                    "main > :not(:is(.a, .b)):where(p)", "a:NOT(.b)"])
  func aSelectorIsHidden(_ selector: String) { #expect(BoostStyle.isSelector(selector)) }

  @Test(arguments: ["", " ", "a { color: red } b", "a} body", "@import url(x)", "a/* b", "a;b", "a\nb", "[x=\"a", "a)",
                    ":not(a", "a\\", "</style>", "a:is(url(x\"b)(c\"d))", "URL(x)", "\\75 rl(x)",
                    "a:u\\72l(x)", "a(b)",
                    "a{\u{301}", "a}\u{301}", "a;\u{301}", "a/*\u{301}", "a/\u{301}*b/*",
                    "a:is(\u{301}b", "[x=\"\u{301}a]",
                    "a\u{2028}b"])
  func whatIsNoSelectorIsNot(_ text: String) throws {
    #expect(!BoostStyle.isSelector(text))
    let (center, _) = try center()
    #expect(!center.hide(BoostElement(selector: text, name: "x", frame: .zero), on: Self.site))
    #expect(center.boosts.isEmpty)
  }

  @Test func aNameFromANewerBuildIsKeptAndDoesNothing() {
    let boost = boost { $0.pageColorName = "coral" }
    #expect(BoostStyle.generatedCSS(of: boost).isEmpty)
    #expect(!boost.isEmpty)
  }

  @Test func aSelectorsLengthIsCountedInScalars() {
    #expect(BoostStyle.isSelector(String(repeating: "a", count: 2_000)))
    #expect(!BoostStyle.isSelector("a" + String(repeating: "\u{301}", count: 2_000)))
  }

  @Test func whatAPageNamesIsCleaned() throws {
    func name(_ text: String) -> String? { BoostElement(selector: "a", name: text, frame: .zero).cleaned?.name }
    #expect(name("Newsletter banner") == "Newsletter banner")
    #expect(name(" a\n\tb\u{202E}c\u{0} \u{2066}d ") == "a bc d")
    #expect(name("\u{202E}\n") == "Element")
    let long = try #require(name(String(repeating: "x", count: 5_000)))
    #expect(long.count == 100 && long.hasSuffix("\u{2026}"))
    let marks = try #require(name("a" + String(repeating: "\u{301}", count: 1_000_000)))
    #expect(marks.unicodeScalars.count <= 401 && marks.hasSuffix("\u{2026}"))
    #expect(name("\u{1F468}\u{200D}\u{1F469}") == "\u{1F468}\u{200D}\u{1F469}", "a joined character stays whole")
    for bad in [CGFloat.nan, .infinity] {
      for frame in [CGRect(x: bad, y: 0, width: 1, height: 1), CGRect(x: 0, y: 0, width: 1, height: bad)] {
        #expect(BoostElement(selector: "a", name: "a", frame: frame).cleaned == nil)
      }
    }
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
    let (center, engine) = try center([boost { $0.css = "a {}"; $0.script = "run()"; $0.scriptSchemes = ["https"] }])
    var stored: [SiteBoost?] = []
    center.onChange = { stored.append($1) }
    center.setOn(false, for: Self.site)
    #expect(engine.applied.isEmpty)
    #expect(center.boost(of: Self.site)?.css == "a {}")
    #expect(stored.count == 1 && stored.first??.script == "run()")
    center.setOn(true, for: Self.site)
    #expect(engine.applied == [BoostContent(site: Self.site, css: "a {}", script: "run()",
                                             scriptSchemes: ["https"])])
  }

  @Test func aTypedScriptWaitsForTheUser() throws {
    let (center, engine) = try center([boost { $0.script = "old()"; $0.scriptSchemes = ["https", "http"] }])
    center.change(Self.site) { $0.typeScript("new()") }
    #expect(engine.applied.map(\.script) == ["old()"])
    #expect(engine.applyCount == 1)
    center.runScript(of: Self.site, on: "https")
    #expect(engine.applied.map(\.script) == ["new()"])
    #expect(engine.applied.first?.scriptSchemes == ["https"], "a new text runs only where it was let run")
    #expect(center.boost(of: Self.site)?.scriptDraft == nil)
  }

  @Test func theSameScriptIsLetRunOnEachSchemeByItself() throws {
    let (center, engine) = try center([boost { $0.script = "run()"; $0.scriptSchemes = ["https"] }])
    #expect(center.boost(of: Self.site)?.scriptWaits(on: "http") == true)
    #expect(center.boost(of: Self.site)?.scriptWaits(on: "https") == false)
    center.runScript(of: Self.site, on: "http")
    #expect(engine.applied.first?.scriptSchemes == ["http", "https"])
  }

  /// What a page has now, to tell whether it needs a reload.
  @Test func aScriptRunsOnTheSchemesItWasLetRunOnWhileTheBoostIsOn() {
    var some = boost { $0.script = "run()"; $0.scriptSchemes = ["https"] }
    #expect(some.runningScript(on: "https") == "run()")
    #expect(some.runningScript(on: "http") == "")
    some.isOn = false
    #expect(some.runningScript(on: "https") == "")
  }

  @Test func aScriptThatWasLetRunNowhereDoesNotRun() throws {
    let (_, engine) = try center([boost { $0.script = "run()" }])
    #expect(engine.applied.isEmpty)
  }

  @Test(arguments: ["", " \n"])
  func anEmptiedScriptStopsAtOnce(_ text: String) throws {
    let (center, engine) = try center([boost { $0.css = "a {}"; $0.script = "run()"; $0.scriptSchemes = ["https"] }])
    center.change(Self.site) { $0.typeScript(text) }
    #expect(engine.applied == [BoostContent(site: Self.site, css: "a {}")])
    #expect(center.boost(of: Self.site)?.script == "")
    center.change(Self.site) { $0.typeScript("run()") }
    #expect(engine.applied.first?.script == "", "typed again it waits again")
  }

  @Test func turningOnToHideLeavesTheScriptWaiting() throws {
    let (center, engine) = try center([boost {
      $0.css = "a {}"; $0.script = "run()"; $0.scriptDraft = "run(1)"; $0.scriptSchemes = ["https"]; $0.isOn = false
    }])
    center.turnOnToHide(on: Self.site)
    #expect(engine.applied == [BoostContent(site: Self.site, css: "a {}")])
    let kept = try #require(center.boost(of: Self.site))
    #expect(kept.isOn && kept.script == "run()" && kept.scriptDraft == "run(1)", "no code is lost")
    #expect(kept.summary == "CSS, JavaScript not run yet")
  }

  @Test func turningOnToHideChangesNothingOnABoostThatIsOn() throws {
    let (center, engine) = try center([boost { $0.script = "run()"; $0.scriptSchemes = ["https"] }])
    center.turnOnToHide(on: Self.site)
    #expect(engine.applied.first?.script == "run()")
  }

  @Test func anEngineWithoutScriptsGetsNone() throws {
    let both = boost { $0.script = "run()"; $0.scriptSchemes = ["https"]; $0.css = "a {}" }
    let (_, engine) = try center([both], scripts: false)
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
      == "Paper color, serif font, 2 hidden, CSS")
    #expect(boost { $0.pageColor = .night }.summary == "Night color")
    #expect(boost { $0.font = .mono; $0.hidden = [.init(selector: "a", name: "a")] }.summary == "Mono font, 1 hidden")
    #expect(boost { $0.script = "run()"; $0.scriptSchemes = ["https"] }.summary == "JavaScript")
    #expect(boost { $0.typeScript("run()") }.summary == "JavaScript not run yet")
  }
}
