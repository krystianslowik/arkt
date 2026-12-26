import AppKit
import EngineAPI
import Testing
@testable import ShellUI

/// Every place where a site's name tells people whom they trust keeps the registrable domain whole when the name is too
/// long (`SiteText`). Views without a window, laid out by hand.
@MainActor
struct SiteNamePlacesTests {
  /// A long host, the domain that must stay, and what names no one: the start a tail or middle cut would leave.
  struct Site: CustomTestStringConvertible, Sendable {
    let host: String
    let domain: String
    var testDescription: String { domain }
    var url: URL { URL(string: "https://\(host)/notices/2026/a-long-path-to-a-page-about-the-winter?from=inbox")! }
  }

  nonisolated private static let padding =
    "accounts.google.com.sign-in.and.confirm.that-it-is-really-you.before-the-end"
  nonisolated static let sites = [
    Site(host: "\(padding).example.com", domain: "example.com"),
    Site(host: "\(padding).example.co.uk", domain: "example.co.uk"),
    Site(host: "\(padding).b\u{00FC}cher.example", domain: "b\u{00FC}cher.example"),
    Site(host: "\(padding).\u{05D0}\u{05D1}\u{05D2}.example", domain: "\u{05D0}\u{05D1}\u{05D2}.example"),
  ]

  /// The text a one-line field shows, once it is clear that the field has room for all of it.
  private func shown(_ field: NSTextField) -> String {
    let text = field.attributedStringValue
    #expect(ceil(text.size().width) + 4 <= field.frame.width + 0.5, "\(text.string) needs no further cut")
    #expect(field.cell?.expansionFrame(withFrame: field.bounds, in: field).isEmpty == true, "\(text.string) is cut")
    return text.string
  }

  // MARK: One line

  @Test(arguments: sites)
  func `the sidebar address field`(site: Site) {
    let bar = URLBarView(style: .host)
    bar.frame = NSRect(x: 0, y: 0, width: 220, height: SidebarMetrics.urlBarHeight)
    bar.url = site.url
    bar.layoutSubtreeIfNeeded()
    #expect(shown(bar.label).hasPrefix("\u{2026}") && shown(bar.label).hasSuffix("." + site.domain)
      || shown(bar.label) == "\u{2026}" + site.domain)
    #expect(bar.label.baseWritingDirection == .leftToRight)
    #expect(bar.accessibilityValue() as? String == site.host, "VoiceOver reads the whole host")
    #expect(bar.toolTip == AddressText.full(site.url) && bar.toolTip?.contains(site.host) == true)
    // The other flavor's label is drawn ahead and must say the same.
    for case let field as NSTextField in bar.subviews { #expect(field.stringValue == bar.label.stringValue) }
  }

  @Test(arguments: sites)
  func `the Toolbar, also in Peek`(site: Site) {
    let bar = URLBarView(style: .full)
    bar.url = site.url
    for width in [300, 760] as [CGFloat] {
      bar.frame = NSRect(x: 0, y: 0, width: width, height: 28)
      bar.layoutSubtreeIfNeeded()
      #expect(shown(bar.label).contains(site.domain + "/"), "the path goes first: \(bar.label.stringValue)")
    }
    #expect(shown(bar.label).hasPrefix("https://accounts."), "with room the whole host is back")
    #expect(bar.accessibilityValue() as? String == AddressText.full(site.url))
    #expect(bar.toolTip == AddressText.full(site.url))
  }

  @Test func `the address bars keep the domain beside the site glyph`() {
    for style in [URLBarView.Style.host, .full] {
      let bar = URLBarView(style: style)
      bar.frame = NSRect(x: 0, y: 0, width: 220, height: 28)
      bar.siteGlyph.isHidden = false
      bar.url = Self.sites[0].url
      bar.layoutSubtreeIfNeeded()
      #expect(shown(bar.label).contains("example.com"))
      #expect(bar.label.frame.minX >= bar.siteGlyph.frame.maxX)
    }
  }

  @Test func `an address without a site loses its end in the sidebar field`() {
    let bar = URLBarView(style: .host)
    bar.frame = NSRect(x: 0, y: 0, width: 180, height: SidebarMetrics.urlBarHeight)
    bar.url = URL(string: "data:text/html,please-sign-in-again-at-accounts.google.com")
    bar.layoutSubtreeIfNeeded()
    #expect(shown(bar.label).hasPrefix("data:text/html,") && shown(bar.label).hasSuffix("\u{2026}"))
  }

  @Test(arguments: sites)
  func `Little Arkt's top bar`(site: Site) {
    let bar = LittleArktTopBar(frame: NSRect(x: 0, y: 0, width: 480, height: 40))
    bar.configure(host: site.host, fullURL: site.url.absoluteString, secure: true, openLabel: "Open in Studio",
                  openHelp: "", accent: true, swatch: [])
    bar.layoutSubtreeIfNeeded()
    #expect(shown(bar.hostLabel).hasPrefix("\u{2026}") && shown(bar.hostLabel).hasSuffix(site.domain))
    #expect(bar.hostLabel.accessibilityValue() == site.host && bar.hostLabel.toolTip == site.url.absoluteString)
    #expect(bar.hostLabel.baseWritingDirection == .leftToRight)
  }

  @Test(arguments: sites)
  func `the link status pill`(site: Site) {
    let pill = StatusPillView(frame: NSRect(x: 0, y: 0, width: 240, height: StatusPillGeometry.height))
    for address in ["https://\(site.host)/path", "http://bank.example@\(site.host)/path"] {
      pill.setText(StatusPillText(prefix: address.hasPrefix("http:") ? "http://bank.example@" : "", host: site.host,
                                  rest: "/path"))
      pill.layoutSubtreeIfNeeded()
      #expect(shown(pill.hostLabel).hasPrefix("\u{2026}") && shown(pill.hostLabel).hasSuffix(site.domain))
      #expect(pill.hostLabel.baseWritingDirection == .leftToRight)
      // Its colors follow the appearance without bringing the long text back.
      pill.appearance = NSAppearance(named: .darkAqua)
      pill.viewDidChangeEffectiveAppearance()
      #expect(shown(pill.hostLabel).hasSuffix(site.domain))
    }
    pill.setText(StatusPillText(prefix: "", host: site.host, rest: "/path"))
    let wanted = pill.preferredWidth(maxWidth: 2_000)
    pill.layoutSubtreeIfNeeded()
    #expect(shown(pill.hostLabel) != site.host)
    #expect(pill.preferredWidth(maxWidth: 2_000) == wanted, "a wider card brings the whole host back")
    pill.setText(StatusPillText(URL(string: "https://example.org/a")!))
    pill.layoutSubtreeIfNeeded()
    #expect(shown(pill.hostLabel) == "example.org", "the next link starts from its own text")
  }

  @Test(arguments: sites)
  func `a finished download in the Library`(site: Site) {
    for state in [DownloadState.complete, .interrupted(.networkFailed)] {
      let item = DownloadItem(url: site.url, filename: "Survey.zip", totalBytes: 1_000, receivedBytes: 1_000,
                              state: state, dangerType: .notDangerous, bytesPerSecond: 0)
      let row = DownloadRowView(style: .library, item: item)
      row.frame = NSRect(x: 0, y: 0, width: 420, height: row.rowHeight)
      row.layoutSubtreeIfNeeded()
      #expect(shown(row.statusField).contains("\u{2026}") && shown(row.statusField).hasSuffix(site.domain))
    }
  }

  // MARK: Questions

  private func question(origin: String) -> QuestionCardView {
    let card = QuestionCardView(request: PermissionRequest(
      id: PermissionRequestID(), tab: TabID(), origin: origin, kinds: [.camera], title: "\(origin) wants to",
      items: ["Use your camera"], allowTitle: "Allow", allowThisTimeTitle: nil, blockTitle: "Block"))
    _ = card.layoutContent(width: MessageMetrics.cardWidth)
    return card
  }

  @Test(arguments: sites)
  func `a permission question`(site: Site) {
    let card = question(origin: site.host)
    #expect(card.titleField.stringValue.hasPrefix("\u{2026}"))
    #expect(card.titleField.stringValue.hasSuffix("\(site.domain) wants to"), "\(card.titleField.stringValue)")
    #expect(card.titleField.maximumNumberOfLines == 2)
    card.titleField.maximumNumberOfLines = 0  // With the limit the cell never asks for more than two lines.
    let needed = card.titleField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: card.titleField.frame.width,
                                                                  height: 10_000)).height ?? .infinity
    #expect(needed <= card.titleField.frame.height + 0.5, "nothing is cut after that")
    #expect(card.titleField.toolTip == "\(site.host) wants to" && card.accessibilityLabel() == "\(site.host) wants to")
  }

  @Test func `a permission question from a port keeps the domain and the port`() {
    #expect(question(origin: "\(Self.sites[0].host):8443").titleField.stringValue
      .hasSuffix("example.com:8443 wants to"))
    #expect(question(origin: "example.com").titleField.stringValue == "example.com wants to")
  }

  // MARK: Text that wraps

  /// The field wraps without a line limit and is tall enough for all of `text`.
  private func expectWhole(_ field: NSTextField?, _ text: String) throws {
    let field = try #require(field)
    #expect(field.stringValue.contains(text) && field.maximumNumberOfLines == 0)
    let bounds = NSRect(x: 0, y: 0, width: field.frame.width, height: 10_000)
    let needed = try #require(field.cell).cellSize(forBounds: bounds).height
    #expect(field.frame.width > 0 && field.frame.height + 0.5 >= needed)
  }

  @Test(arguments: sites)
  func `a page's dialog, a blocked file and a page that quit name the whole host`(site: Site) throws {
    let dialog = DialogSheetView(content: .javaScriptDialog(JavaScriptDialog(
      id: DialogID(), tab: TabID(), kind: .confirm, title: "\(site.host) says", message: "Continue?",
      defaultPromptText: nil, acceptTitle: "OK", cancelTitle: "Cancel")))
    dialog.layoutSubtreeIfNeeded()
    try expectWhole(dialog.titleField, site.host)

    let item = DownloadItem(url: site.url, filename: "Survey.zip", totalBytes: 1_000, receivedBytes: 1_000,
                            state: .complete, dangerType: .dangerousFile, bytesPerSecond: 0)
    let sheet = DialogSheetView(content: DownloadDangerSheet.content(for: item, folderName: "Downloads"))
    sheet.layoutSubtreeIfNeeded()
    try expectWhole(sheet.subtitleField, site.host)

    let notice = PageNoticeView(.crashed(host: site.host), theme: nil)
    notice.frame = NSRect(x: 0, y: 0, width: 420, height: 600)
    notice.layoutSubtreeIfNeeded()
    try expectWhole(notice.sentenceLabel, site.host)
  }
}
