import EngineAPI
import Foundation
import Testing
@testable import ShellUI

/// The words of page prompts (#122, design/page-prompts).
struct PagePromptContentTests {
  private let site = PromptSite.origin(URL(string: "https://fieldguide.example")!)

  private func content(_ request: PagePrompt.Request, site: PromptSite? = nil, page: PromptSite? = nil,
                       titles: [TabID: String] = [:]) -> PagePromptContent {
    PagePromptContent(PagePrompt(tab: TabID(), site: site ?? self.site, pageSite: page, request: request),
                      locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!) { titles[$0] }
  }

  // MARK: Who asks

  @Test(arguments: [
    ("https://fieldguide.example", "fieldguide.example"), ("https://fieldguide.example:443", "fieldguide.example"),
    ("https://router.example:8443", "router.example:8443"), ("http://router.example:80", "router.example"),
    ("http://router.example:443", "router.example:443"), ("http://[::1]:8080", "[::1]:8080"),
  ])
  func aSiteShowsAnUnusualPort(origin: String, name: String) throws {
    #expect(PromptText.name(of: .origin(try #require(URL(string: origin)))) == name)
  }

  @Test func anAskerWithoutAHostStillHasAName() {
    #expect(PromptText.name(of: .extension(name: "Clipper")) == "Clipper, Extension")
    #expect(PromptText.name(of: .extension(name: "\u{202E}\n")) == "An extension")
    #expect(PromptText.name(of: .localFile) == "A file on this Mac")
    #expect(PromptText.name(of: .unnamed) == "This page")
    #expect(PromptText.name(of: .origin(URL(string: "data:text/html,hi")!)) == "This page")
    #expect(PromptText.name(of: .proxy("proxy.example")) == "The proxy proxy.example")
  }

  @Test func aLongHostIsNotCut() throws {
    let host = Array(repeating: "station", count: 25).joined(separator: ".") + ".example"
    #expect(PromptText.name(of: .origin(try #require(URL(string: "https://\(host)")))) == host)
  }

  @Test func aLookalikeHostStaysEncoded() throws {
    let url = try #require(URL(string: "https://xn--pple-43d.example"))
    #expect(PromptText.name(of: .origin(url)) == "xn--pple-43d.example")
  }

  @Test func aFrameOfAnotherSiteNamesBoth() {
    let tiles = PromptSite.origin(URL(string: "https://tiles.example")!)
    let request = PagePrompt.Request.signIn(SignInPrompt(isSecure: true))
    #expect(content(request, site: tiles, page: site).topLine == "tiles.example, on a page of fieldguide.example")
    #expect(content(request, site: site, page: site).topLine == "fieldguide.example")
  }

  // MARK: Texts from elsewhere

  @Test func aForeignTextStaysOnOneLineWithoutHiddenCharacters() {
    #expect(PromptText.clean("  Field\n\tNotes\u{2028}2  ") == "Field Notes 2")
    #expect(PromptText.clean("a\u{202E}b\u{2066}c\u{200B}d\u{FEFF}e\u{0007}") == "abcde")
    #expect(PromptText.clean("\u{200D}\u{202E}") == "")
  }

  /// Letters and marks that draw nothing leave no blank row behind.
  @Test func aNameThatOnlyLooksEmptyIsEmpty() {
    for blank in ["\u{3164}", "\u{115F}\u{1160}", "\u{2800}\u{2800}", "\u{FFA0}", "\u{0301}", "\u{034F} \u{FE0F}"] {
      #expect(PromptText.clean(blank) == "", "\(blank.unicodeScalars.map(\.value))")
    }
    let device = PagePrompt.Request.device(
      DevicePrompt(kind: .usb, devices: [PromptDevice(id: "1", name: "\u{3164}")], state: .finished))
    #expect(content(device).rows.map(\.title) == ["Unknown device"])
  }

  @Test func aNameWrittenRightToLeftTurnsNothingAroundIt() {
    let app = "\u{05D9}\u{05D5}\u{05DE}\u{05DF}"
    let link = content(.openApp(OpenAppPrompt(appName: app, scheme: "notes", mayRemember: false)))
    #expect(link.title == "Open \u{2068}\(app)\u{2069}")
    #expect(PromptText.name(of: .extension(name: app)) == "\u{2068}\(app)\u{2069}, Extension")
    #expect(PromptText.isolated("Field Notes") == "Field Notes")
  }

  @Test func onlyWhatMovesAButtonCounts() {
    func devices(_ ids: Range<Int>) -> PagePromptContent {
      content(.device(DevicePrompt(kind: .usb, devices: ids.map { PromptDevice(id: "\($0)", name: "\($0)") },
                                   state: .searching)))
    }
    func account(name: String) -> PagePromptContent {
      let account = SignInAccount(id: "1", name: name, email: "robin@mail.example")
      return content(.account(AccountPrompt(service: nil, accounts: [account], disclosure: nil, startedByUser: false)))
    }
    func devices(_ count: Int) -> PagePromptContent { devices(0..<count) }
    #expect(devices(2).changesButtons(from: devices(1), rowsShown: 5))
    #expect(!devices(9).changesButtons(from: devices(5), rowsShown: 5))
    #expect(devices(1..<3).changesButtons(from: devices(0..<2), rowsShown: 5), "another device stands there")
    #expect(account(name: "Robin").changesButtons(from: account(name: ""), rowsShown: 5), "a second line")
    let new = content(.savePassword(SavePasswordPrompt(isUpdate: false, userName: "r")))
    let update = content(.savePassword(SavePasswordPrompt(isUpdate: true, userName: "r")))
    #expect(update.changesButtons(from: new, rowsShown: 5) && !new.changesButtons(from: new, rowsShown: 5))
  }

  @Test func theSitesLinksFollowWhatIsShared() {
    let privacy = URL(string: "https://fieldguide.example/privacy")!
    let terms = URL(string: "https://fieldguide.example/terms")!
    func shared(_ text: String?, _ privacy: URL?, _ terms: URL?) -> PagePromptContent.Sentence? {
      content(.account(AccountPrompt(service: nil, accounts: [], disclosure: text, privacyPolicy: privacy,
                                     termsOfService: terms, startedByUser: true))).sentences.first
    }
    func plain(_ sentence: PagePromptContent.Sentence?) -> String? { sentence?.text.replacing("\u{00A0}", with: " ") }
    let both = shared("It is shared.", privacy, terms)
    #expect(plain(both) == "It is shared. See this site's privacy policy and terms of service.")
    #expect(both?.links.map(\.url) == [privacy, terms])
    #expect(both?.links.map(\.title) == ["privacy policy", "terms of service"])
    let text = (both?.text ?? "") as NSString
    let marked = both?.links.map { text.substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)) }
    #expect(marked == ["privacy\u{00A0}policy", "terms\u{00A0}of\u{00A0}service"])
    #expect(plain(shared("It is shared.", privacy, nil)) == "It is shared. See this site's privacy policy.")
    #expect(plain(shared("It is shared.", nil, terms)) == "It is shared. See this site's terms of service.")
    #expect(shared("It is shared.", nil, nil)?.text == "It is shared." && shared(nil, privacy, terms) == nil)
    for text in ["http://fieldguide.example/", "javascript:alert(1)", "file:///private", "https:"] {
      #expect(shared("It is shared.", URL(string: text), nil)?.links.isEmpty == true, "\(text)")
    }
  }

  @Test func joinersThatBelongToTheTextStay() {
    let family = "\u{1F469}\u{200D}\u{1F467}"
    let persian = "\u{0645}\u{06CC}\u{200C}\u{0631}\u{0648}\u{0645}"
    #expect(PromptText.clean(family) == family)
    #expect(PromptText.clean(persian) == persian)
  }

  @Test func aLongTextIsCut() {
    let cut = PromptText.clean(String(repeating: "a", count: 100_000), limit: 40)
    #expect(cut.count == 40 && cut.hasSuffix("\u{2026}"))
    #expect(PromptText.clean(String(repeating: "a", count: 40), limit: 40).count == 40)
  }

  @Test func aPileOfMarksIsCut() {
    let pile = PromptText.clean("a" + String(repeating: "\u{0301}", count: 500) + "b")
    #expect(pile.unicodeScalars.count == 6)
  }

  // MARK: Sheets

  @Test func signInWarnsWithoutEncryptionAndAfterAWrongPassword() {
    let plain = content(.signIn(SignInPrompt(isSecure: true)))
    #expect(plain.title == "Sign in to continue" && plain.sentences.isEmpty)
    #expect(plain.confirm == .init(title: "Sign In", style: .main) && plain.cancel == "Cancel")
    let bad = content(.signIn(SignInPrompt(isSecure: false, failedBefore: true)))
    #expect(bad.sentences.map(\.style) == [.alert, .alert])
    #expect(bad.sentences.first?.text == "That didn't work. Try again.")
  }

  @Test func openingAnAppOffersToRememberOnlyWhereTheEngineMay() {
    let mail = PromptSite.origin(URL(string: "https://mail.example")!)
    let may = content(.openApp(OpenAppPrompt(appName: "Field Notes", scheme: "fieldnotes", mayRemember: true)),
                      site: mail)
    #expect(may.topLine == "mail.example wants to" && may.title == "Open Field Notes")
    #expect(may.checkbox == "Always let mail.example open links in Field Notes")
    #expect(may.confirm?.style == .plain)
    let not = content(.openApp(OpenAppPrompt(appName: "Field Notes", scheme: "fieldnotes", mayRemember: false)))
    #expect(not.checkbox == nil)
  }

  @Test func aCertificateNamesItsIssuerAndEnd() {
    let list = [
      ClientCertificate(id: "1", name: "Robin Moss", issuer: "Example Station CA",
                        expires: Date(timeIntervalSince1970: 1_836_648_000)),
      ClientCertificate(id: "2", name: "", issuer: "", expires: nil),
    ]
    let rows = content(.certificate(list)).rows
    #expect(rows[0] == .init(id: "1", title: "Robin Moss", detail: "Issued by Example Station CA, until 14 Mar 2028"))
    #expect(rows[1] == .init(id: "2", title: "Unnamed certificate", detail: nil))
  }

  @Test func aPageThatHangsNamesThreeOfTheTabsItTakesAlong() {
    #expect(content(.unresponsive(UnresponsivePrompt())).sentences.map(\.text)
      == ["Wait for it, or reload it. Text you typed on it would be lost."])
    let tabs = (0..<5).map { _ in TabID() }
    let titles = [tabs[0]: "Release checklist", tabs[2]: "Atlas of mosses", tabs[3]: "D", tabs[4]: "E"]
    let shared = content(.unresponsive(UnresponsivePrompt(alsoReloads: tabs)), titles: titles)
    #expect(shared.sentences.map(\.text) == [
      "Wait for it, or reload it. Text you typed on these pages would be lost.",
      "This also reloads: Release checklist, A private page, Atlas of mosses and 2 more.",
    ])
    #expect(shared.confirm?.style == .destructive && shared.cancel == "Wait")
    let one = content(.unresponsive(UnresponsivePrompt(alsoReloads: [tabs[0]])), titles: titles)
    #expect(one.sentences.last?.text == "This also reloads: Release checklist.")
    let three = content(.unresponsive(UnresponsivePrompt(alsoReloads: [tabs[0], tabs[2], tabs[3]])), titles: titles)
    #expect(three.sentences.last?.text == "This also reloads: Release checklist, Atlas of mosses and D.")
  }

  @Test func aSignInOfferHasNoMainButton() {
    let service = PromptSite.origin(URL(string: "https://accounts.example")!)
    func account(started: Bool) -> PagePrompt.Request {
      .account(AccountPrompt(service: service, accounts: [SignInAccount(id: "1", name: "", email: "r@mail.example")],
                             disclosure: "Shares\nyour name.", startedByUser: started))
    }
    let offer = content(account(started: false))
    #expect(offer.title == "Sign in with accounts.example?" && offer.confirm?.style == .plain && offer.cancel == nil)
    #expect(offer.rows == [.init(id: "1", title: "r@mail.example", detail: nil)])
    #expect(offer.sentences == [.init(text: "Shares your name.", style: .secondary)])
    let sheet = content(account(started: true))
    #expect(sheet.title == "Sign in with accounts.example" && sheet.confirm?.style == .main && sheet.cancel == "Cancel")
  }

  // MARK: Cards

  @Test func anUpdatedPasswordHasNoNever() {
    let new = content(.savePassword(SavePasswordPrompt(isUpdate: false, userName: "robin")))
    #expect(new.title == "Save this password?" && new.leading == "Never for This Site" && new.confirm?.title == "Save")
    let update = content(.savePassword(SavePasswordPrompt(isUpdate: true, userName: "robin")))
    #expect(update.title == "Update the saved password?" && update.leading == nil && update.confirm?.title == "Update")
  }

  @Test func aDeviceListSaysWhyItIsEmpty() {
    func device(_ devices: [PromptDevice], _ state: DevicePrompt.State) -> PagePromptContent {
      content(.device(DevicePrompt(kind: .bluetooth, devices: devices, state: state)))
    }
    #expect(device([], .searching).emptyList == "Looking for devices..." && device([], .searching).leading == nil)
    #expect(device([], .finished).emptyList == "No devices found" && device([], .finished).leading == "Search Again")
    let nameless = PromptDevice(id: "1", name: " ", numbers: "2341:0043")
    #expect(device([nameless], .finished).rows.map(\.title) == ["Unknown device (2341:0043)"])
    #expect(device([nameless], .finished).leading == nil)
    let off = device([nameless], .bluetoothOff)
    #expect(off.rows.isEmpty && off.emptyList == "Bluetooth is off" && off.leading == nil)
    let blocked = device([nameless], .bluetoothBlocked)
    #expect(blocked.rows.isEmpty && blocked.emptyList == "macOS blocks Bluetooth for Arkt")
    #expect([off, blocked].allSatisfy { $0.confirm == .init(title: "Open System Settings") && $0.cancel == "Cancel" })
    #expect(blocked.spokenStop?.hasSuffix("then try again.") == true && off.spokenStop == "Bluetooth is off")
    #expect(device([], .searching).spokenStop == nil && blocked.changesButtons(from: off, rowsShown: 5))
  }

  @Test func macOSBlocksOnlyWhatHasAPane() {
    let camera = PagePromptContent(systemBlocks: .camera, for: "fieldguide.example")
    #expect(camera?.topLine == "fieldguide.example can't use your camera")
    #expect(camera?.title == "macOS blocks the camera for Arkt")
    #expect(PagePromptContent(systemBlocks: .notifications, for: "fieldguide.example") == nil)
    #expect(PagePromptContent(systemBlocks: .microphone, for: "")?.topLine == "This page can't use your microphone")
  }

  @Test func aFullDiskNamesWhatTheSiteKeeps() {
    #expect(content(.lowDisk(bytes: 3_800_000_000)).sentences.map(\.text) == ["This site keeps 3.8 GB on it."])
  }
}

/// The open prompts of one page.
struct PagePromptQueueTests {
  private let tab = TabID()

  private func prompt(_ request: PagePrompt.Request) -> PagePrompt {
    PagePrompt(tab: tab, site: .unnamed, request: request)
  }

  @Test func oneSheetAtATimeAndCardsBesideIt() {
    let card = prompt(.savePassword(SavePasswordPrompt(isUpdate: false, userName: "")))
    let first = prompt(.signIn(SignInPrompt(isSecure: true)))
    let second = prompt(.unresponsive(UnresponsivePrompt()))
    var queue = PagePromptQueue()
    for each in [card, first, second] { queue.add(each) }
    #expect(queue.sheet == first && queue.cards == [card])
    queue.remove(first.id)
    #expect(queue.sheet == second)
  }

  @Test func aChangeKeepsThePlaceAndBringsNothingBack() {
    var first = prompt(.device(DevicePrompt(kind: .usb, devices: [], state: .searching)))
    let second = prompt(.lowDisk(bytes: 1))
    var queue = PagePromptQueue()
    queue.add(first)
    queue.add(second)
    first.request = .device(DevicePrompt(kind: .usb, devices: [], state: .finished))
    queue.change(first)
    #expect(queue.cards == [first, second])
    queue.remove(first.id)
    queue.change(first)
    #expect(queue.cards == [second])
  }

  @Test func onlyASignInTheUserStartedIsASheet() {
    for started in [true, false] {
      let account = AccountPrompt(service: nil, accounts: [], disclosure: nil, startedByUser: started)
      #expect(prompt(.account(account)).isSheet == started)
    }
  }

  @Test func aPrivateWindowNeverOffersToSaveAPassword() {
    for isUpdate in [true, false] {
      let save = prompt(.savePassword(SavePasswordPrompt(isUpdate: isUpdate, userName: "")))
      #expect(!save.isShown(inPrivateWindow: true) && save.isShown(inPrivateWindow: false))
    }
    #expect(prompt(.signIn(SignInPrompt(isSecure: true))).isShown(inPrivateWindow: true))
  }
}

/// The fields of a sign-in sheet.
struct SignInFormTests {
  private let saved = SignInPrompt(isSecure: true, userName: "robin-name", hasSavedPassword: true)

  @Test func theSavedPasswordIsAnsweredWithoutBeingKnown() {
    let form = SignInForm(saved)
    #expect(form.showsSavedPassword && form.answer.fits(.signIn(saved)))
    #expect(form.answer == .signIn(SignInCredentials(userName: "robin-name", password: .saved)))
  }

  @Test func typingReplacesTheSavedPassword() {
    var form = SignInForm(saved)
    form.setPassword("m")
    #expect(!form.showsSavedPassword)
    #expect(form.answer == .signIn(SignInCredentials(userName: "robin-name", password: .typed("m"))))
  }

  @Test func anotherUserNameDropsOnlyTheSavedPassword() {
    var form = SignInForm(saved)
    form.setUserName("robin-name")
    #expect(form.showsSavedPassword)
    form.setUserName("moss")
    #expect(form.password == .typed(""))
    form.setPassword("typed")
    form.setUserName("robin-name")
    #expect(form.password == .typed("typed"))
  }

  @Test func closingClearsThePasswordAndKeepsTheName() {
    var form = SignInForm(saved)
    form.setPassword("moss-secret")
    form.clearPassword()
    #expect(form.password == .typed("") && form.userName == "robin-name")
  }

  @Test func theFormPrintsNeitherField() {
    var form = SignInForm(saved)
    form.setPassword("moss-secret")
    var dumped = ""
    dump(form, to: &dumped)
    for text in ["\(form)", String(reflecting: form), dumped] {
      #expect(!text.contains("robin-name") && !text.contains("moss-secret"), "\(text)")
    }
  }
}
