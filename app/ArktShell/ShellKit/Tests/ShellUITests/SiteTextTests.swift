import AppKit
import Testing
@testable import ShellUI

/// The rule for site names that are too long (`SiteText`). The room is counted in characters here, so each case says
/// exactly what goes; the places that use the rule are in `SiteNamePlacesTests`.
struct SiteTextTests {
  private func cut(_ site: SiteText, to room: Int) -> String { site.fitted { $0.count <= room } }
  private func cut(_ address: String, to room: Int) -> String { cut(SiteText(address: address), to: room) }

  @Test(arguments: [
    "https://user@login.example.com:8443/a/b?q=1#top", "http://localhost:3000/", "https://[2001:db8::1]:8080/x",
    "file:///Users/Shared/report.pdf", "about:blank", "data:text/plain,hello", "view-source:https://example.com/a", "",
  ])
  func `an address with room stays as it is`(address: String) {
    #expect(cut(address, to: 200) == address)
  }

  @Test func `the path goes first, from its middle`() {
    let address = "https://login.example.com/notices/2026/winter"
    #expect(cut(address, to: 36) == "https://login.example.com/noti…inter")
    #expect(cut(address, to: 27) == "https://login.example.com/…")
  }

  @Test func `then the scheme and user info, then labels from the start`() {
    let address = "https://bank.example@a.login.example.com/path"
    #expect(cut(address, to: 26) == "…a.login.example.com/…")
    #expect(cut(address, to: 20) == "…a.login.example.com")
    #expect(cut(address, to: 19) == "…login.example.com")
    #expect(cut(address, to: 16) == "…example.com/…")
    #expect(cut(address, to: 12) == "…example.com")
  }

  @Test func `a host alone keeps its domain and never a part of a label`() {
    let host = SiteText(host: "accounts.google.com.evil-login.example.com")
    #expect(cut(host, to: 41) == "…google.com.evil-login.example.com")
    #expect(cut(host, to: 24) == "…evil-login.example.com")
    #expect(cut(host, to: 22) == "…example.com")
  }

  @Test func `a domain too wide on its own keeps its start, so it cannot pass for its ending`() {
    let host = String(repeating: "a", count: 40) + "google.com"
    for site in [SiteText(host: host), SiteText(host: "www.\(host)"), SiteText(address: "https://\(host)/path")] {
      let shown = cut(site, to: 21)
      #expect(shown == "aaaaaaaaaa…google.com")
    }
  }

  @Test func `a country domain with a generic second level counts as three labels`() {
    #expect(cut(SiteText(host: "shop.example.co.uk"), to: 14) == "…example.co.uk")
    #expect(cut(SiteText(host: "shop.example.co.uk"), to: 13) == "exampl….co.uk")
  }

  @Test func `IP addresses, ports and single labels stay whole`() {
    #expect(cut("http://192.168.100.200:8080/admin/index", to: 22) == "…192.168.100.200:8080")
    #expect(cut(SiteText(hostOrAddress: "192.168.100.200:8080"), to: 12) == "192.16…:8080")
    #expect(cut("https://[2001:db8::1]:8080/index.html", to: 24) == "…[2001:db8::1]:8080/…")
    #expect(cut("http://localhost:3000/a/long/path", to: 18) == "…localhost:3000/…")
    #expect(cut(SiteText(hostOrAddress: "a.login.example.com:8443"), to: 20) == "…example.com:8443")
  }

  @Test func `international and right-to-left hosts are cut at the same labels`() {
    #expect(cut(SiteText(host: "sklep.zażółć.example.pl"), to: 20) == "…zażółć.example.pl")
    let hebrew = "\u{05D0}\u{05D1}\u{05D2}", domain = "\u{05D3}\u{05D5}\u{05D2}\u{05DE}\u{05D4}.\u{05E7}\u{05D5}\u{05DD}"
    #expect(cut(SiteText(host: "google.com.\(hebrew).\(domain)"), to: 14) == "…\(hebrew).\(domain)")
    #expect(cut(SiteText(host: "google.com.\(hebrew).\(domain)"), to: 10) == "…\(domain)")
    #expect(cut(SiteText(host: "xn--a.xn--bcher-kva.example."), to: 24) == "…xn--bcher-kva.example.")
  }

  @Test func `an address without a site loses its end`() {
    #expect(cut("data:text/html,sign in at accounts.google.com", to: 16) == "data:text/html,…")
    #expect(cut(SiteText(hostOrAddress: "data:text/html,https://google.com:443"), to: 12) == "data:text/h…")
    #expect(cut(SiteText(plain: "a-long-file-name.pdf"), to: 8) == "a-long-…")
    #expect(cut("file:///Users/Shared/report.pdf", to: 20) == "file:///Users…rt.pdf")
  }

  @Test func `the page inside view-source and blob is the site`() {
    #expect(cut("view-source:https://login.example.com/path", to: 20) == "…login.example.com/…")
    #expect(cut("blob:https://login.example.com/2f1c", to: 13) == "…example.com")
  }

  @Test func `no room at all leaves only the ellipsis`() {
    #expect(cut(SiteText(host: "example.com"), to: 0) == "…")
    #expect(cut("data:text/html,x", to: 0) == "…")
  }

  @Test func `a huge address is measured in a short form`() {
    let address = "https://example.com/" + String(repeating: "a", count: 2_000_000)
    #expect(SiteText(address: address).text.count < 1_100)
    #expect(SiteText(plain: address).text.count < 1_100)
  }
}
