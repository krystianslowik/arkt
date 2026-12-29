import AppKit
import EngineAPITestSupport
import Testing

@testable import ShellUI

/// The Boosts list's search, and long site names where Boosts show one (#645).
@MainActor
struct BoostsTextTests {
  private static let long = "accounts.login.very-long-subdomain.another-long-label.eastern.example"

  private func center(_ sites: [String]) throws -> BoostsCenter {
    let engine = InMemoryEngine()
    engine.offersBoosts = true
    let boosts = sites.map { site in
      var boost = SiteBoost(site: site)
      boost.font = .serif
      return boost
    }
    return try #require(BoostsCenter(engine: engine, boosts: boosts))
  }

  private func found(_ query: String, in section: BoostsSectionController) -> [String] {
    section.setSearchText(query)
    return section.visible.map(\.site)
  }

  @Test func aChangeIsFoundWithoutItsAccents() throws {
    let section = try BoostsSectionController(center: center(["atlas.example"]))
    #expect(found("s\u{E8}rif", in: section) == ["atlas.example"])
    #expect(found("\u{FF33}\u{FF25}\u{FF32}\u{FF29}\u{FF26}", in: section) == ["atlas.example"], "full width")
  }

  /// A host ignores case only: a look-alike is not found by its plain name (#732).
  @Test func aHostIsFoundAsItIsShownAndNotByItsPlainName() throws {
    let lookalike = "xn--odz-gwa.example"                       // "\u{142}odz.example"
    let section = try BoostsSectionController(center: center([lookalike]))
    #expect(SiteBoost(site: lookalike).shownSite == "\u{142}odz.example", "fixture: shown decoded")
    #expect(found("\u{141}ODZ", in: section) == [lookalike])
    #expect(found("xn--odz", in: section) == [lookalike], "as the engine names it")
    #expect(found("lodz", in: section).isEmpty)
    #expect(found("\u{E9}xample", in: section).isEmpty, "a typed accent is not dropped either")
  }

  private func shortened(_ label: NSTextField, from full: String) {
    #expect(label.stringValue != full)
    #expect(label.stringValue.hasSuffix("eastern.example") || label.stringValue.hasSuffix("eastern.example:8443"),
            "the domain stays: \(label.stringValue)")
    #expect(label.stringValue.hasPrefix("\u{2026}"), "\(label.stringValue)")
    #expect(label.toolTip == full)
    #expect(label.baseWritingDirection == .leftToRight)
  }

  @Test func aRowKeepsTheDomainOfALongSite() {
    var boost = SiteBoost(site: Self.long + ":8443")
    boost.font = .serif
    let row = BoostRowView(boost)
    row.frame = NSRect(x: 0, y: 0, width: 360, height: BoostRowView.height)
    row.layoutSubtreeIfNeeded()
    shortened(row.siteLabel, from: Self.long + ":8443")
    row.setFrameSize(NSSize(width: 900, height: BoostRowView.height))
    row.layoutSubtreeIfNeeded()
    #expect(row.siteLabel.stringValue == Self.long + ":8443", "a wide row has room for all of it")
  }

  @Test func thePanelKeepsTheDomainOfALongSite() {
    let view = BoostPanelView(frame: NSRect(x: 0, y: 0, width: BoostMetrics.panelWidth, height: 400))
    view.reload(BoostPanelModel(site: Self.long, boost: nil, needsReload: false))
    view.layoutSubtreeIfNeeded()
    shortened(view.siteLabel, from: Self.long)
    #expect(view.siteLabel.cell?.accessibilityValue() as? String == Self.long, "VoiceOver says all of it")
  }

  @Test func theCodePaneKeepsTheDomainOfALongSite() throws {
    let pane = try BoostCodePane(site: Self.long, center: center([]))
    pane.frame = NSRect(x: 0, y: 0, width: BoostCodePane.width, height: 500)
    pane.layoutSubtreeIfNeeded()
    shortened(pane.siteLabel, from: Self.long)
  }
}
