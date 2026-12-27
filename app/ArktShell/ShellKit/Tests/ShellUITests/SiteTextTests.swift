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

  @Test func `a domain too wide on its own never shows the end of its label`() {
    let host = String(repeating: "a", count: 40) + "google.com"
    for site in [SiteText(host: host), SiteText(host: "www.\(host)"), SiteText(address: "https://\(host)/path")] {
      #expect(cut(site, to: 21) == String(repeating: "a", count: 16) + "….com")
    }
    let site = SiteText(hostOrAddress: "accounts-sign-in-to-continue-with-your-google.com:8443")
    #expect(cut(site, to: 24) == "accounts-sign-….com:8443")
    for room in 0..<50 { #expect(!cut(site, to: room).contains("google"), "room for \(room)") }
    #expect(cut(SiteText(host: "a-very-long-name.example.com."), to: 11) == "examp….com.")
  }

  /// Settings' list of sites: "http://" says which site it is, so only the user info goes.
  @Test func `with keepsScheme the scheme stays to the end`() {
    func short(_ address: String, _ room: Int) -> String {
      SiteText(hostOrAddress: address).fitted(keepsScheme: true) { $0.count <= room }
    }
    #expect(short("http://a.b.tram.example:8443", 40) == "http://a.b.tram.example:8443")
    #expect(short("http://bank.example.long.tram.example:8443", 34) == "http://…long.tram.example:8443")
    #expect(short("http://user@tram.example:8443", 26) == "http://…tram.example:8443")
    #expect(short("http://tram.example/path", 20) == "http://tram.example")
    #expect(short("http://accounts-sign-in-to-google.com:8443", 31) == "http://accounts-sign-….com:8443")
    #expect(short("bank.example.not-google.com", 16) == "…not-google.com")
    #expect(short("bank.example.not-google.com", 11) == "not-go….com", "the start of the label, never its end")
    #expect(short("http://[::1]:3000", 40) == "http://[::1]:3000")
    let name = String(repeating: "a", count: 57) + "google"
    for address in [name, "\(name):8443", "http://\(name)", "http://\(name):8443"] {
      for room in 0..<70 {
        let shown = short(address, room)
        #expect(shown == address || !shown.contains("google"), "\(address) in \(room)")
        #expect(shown.count <= max(room, 1))
      }
    }
  }

  /// At any width, what stands after the last ellipsis is the site's own domain with whole labels before it, or only
  /// the ending of a cut domain (".com"). It never reads as another domain.
  @Test(arguments: [
    ("accounts-sign-in-to-continue-with-your-google.com", "accounts-sign-in-to-continue-with-your-google.com", ".com"),
    ("www.accounts-sign-in-to-continue-with-your-google.co.uk", "accounts-sign-in-to-continue-with-your-google.co.uk",
     ".co.uk"),
    ("accounts.google.com.sign-in.and.confirm.that-it-is-really-you.example.com", "example.com", ".com"),
    ("google.com.a-name-of-a-page-that-is-far-too-long-for-a-pill.github.io", "github.io", ".io"),
    ("google.com.b\u{00FC}cher-und-karten-mit-google.example",
     "b\u{00FC}cher-und-karten-mit-google.example", ".example"),
    ("\u{05D0}\u{05D1}\u{05D2}.google.com.\u{05D3}\u{05D5}\u{05D2}-google.com",
     "\u{05D3}\u{05D5}\u{05D2}-google.com", ".com"),
  ])
  func `no width shows another site's domain`(host: String, domain: String, suffix: String) {
    for port in ["", ":8443"] {
      let sites = [SiteText(host: host, port: port),
                   SiteText(address: "https://google.com@\(host)\(port)/google.com/a?b=google.com")]
      for site in sites {
        for width in stride(from: 0, through: 700, by: 7) as StrideThrough<CGFloat> {
          let shown = site.fitted(width: width, font: .systemFont(ofSize: 13, weight: .medium))
          guard !shown.contains(host) else { continue }
          let name = shown.hasSuffix("/\u{2026}") ? shown.dropLast(2) : shown[...]
          let end = name.split(separator: "\u{2026}", omittingEmptySubsequences: false).last ?? ""
          let isWhole = (host + port).hasSuffix("." + end) && ("." + end).hasSuffix("." + domain + port)
            || end == domain + port
          #expect(end.isEmpty || end == suffix + port || isWhole, "\(shown) at \(width)")
        }
      }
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
    #expect(cut(SiteText(hostOrAddress: "a.bad.cafe.de:8443"), to: 14) == "…cafe.de:8443", "hex letters, but no IPv6")
    #expect(cut(SiteText(hostOrAddress: "2001:db8::1428:57ab"), to: 10) == "2001:db8:…")
  }

  @Test func `international and right-to-left hosts are cut at the same labels`() {
    #expect(cut(SiteText(host: "sklep.zażółć.example.pl"), to: 20) == "…zażółć.example.pl")
    let hebrew = "\u{05D0}\u{05D1}\u{05D2}"
    let domain = "\u{05D3}\u{05D5}\u{05D2}\u{05DE}\u{05D4}.\u{05E7}\u{05D5}\u{05DD}"
    #expect(cut(SiteText(host: "google.com.\(hebrew).\(domain)"), to: 14) == "…\(hebrew).\(domain)")
    #expect(cut(SiteText(host: "google.com.\(hebrew).\(domain)"), to: 10) == "…\(domain)")
    #expect(cut(SiteText(host: "xn--a.xn--bcher-kva.example."), to: 24) == "…xn--bcher-kva.example.")
  }

  @Test func `what follows a right-to-left host stays on its right`() {
    let host = "\u{05D0}\u{05D1}\u{05D2}.\u{05E7}\u{05D5}\u{05DD}"
    #expect(SiteText(hostOrAddress: "\(host):8443").text == "\(host)\u{200E}:8443")
    #expect(SiteText(address: "https://\(host)/2026").text == "https://\(host)\u{200E}/2026")
    #expect(cut("https://www.\(host)/2026/winter", to: 12) == "…\(host)\u{200E}/…")
    #expect(SiteText(host: host).text == host)
    #expect(SiteText(hostOrAddress: "\(host).example:8443").text == "\(host).example:8443")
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
