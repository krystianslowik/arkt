import AppKit
import XCTest
@testable import ShellUI

/// Settings > General > Updates (#126), on the real update center and a fake updater.
@MainActor
final class UpdatesSettingsTests: XCTestCase {
  private var controllers: [SettingsWindowController] = []
  private var suites: [String] = []

  override func tearDown() async throws {
    for controller in controllers { controller.window?.close() }
    controllers = []
    for name in suites { UserDefaults().removePersistentDomain(forName: name) }
    suites = []
  }

  private func make(_ updates: UpdateCenter?, configure: (inout SettingsServices) -> Void = { _ in }) throws
    -> SettingsWindowController {
    let name = "dev.arkt.tests.updatesettings.\(UUID().uuidString)"
    suites.append(name)
    var services = SettingsServices()
    services.updates = updates
    configure(&services)
    let controller = SettingsWindowController(settings: AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: name))),
                                              services: services)
    controllers.append(controller)
    controller.show(pane: .general)
    return controller
  }

  private func texts(_ controller: SettingsWindowController) -> [String?] {
    let row = controller.updatesRow
    return [row?.shownLabel, row?.captionText, (row?.trailing.first as? ArchivePillButton)?.title]
  }

  func testWithoutAnUpdaterThereIsNoGroup() throws {
    let controller = try make(nil)
    XCTAssertNil(controller.updatesRow)
    XCTAssertNil(controller.updatesSwitch)
    XCTAssertEqual(SettingsWindowController.comingLater(in: .general),
                   "choosing what opens at launch, and automatic updates.")
    XCTAssertEqual(SettingsWindowController.comingLater(in: .general, hasUpdates: true), "choosing what opens at launch.")
  }

  func testTheSwitchIsTheUpdatersAndResetTurnsItOn() throws {
    let bench = UpdateBench()
    let controller = try make(bench.center)
    let control = try XCTUnwrap(controller.updatesSwitch)
    XCTAssertEqual(control.state, .on)
    XCTAssertEqual(control.enclosingSettingsRow?.labelText, "Update Arkt automatically")
    control.onChange?(false)
    XCTAssertFalse(bench.driver.checksAutomatically)
    controller.resetSettings()
    XCTAssertTrue(bench.driver.checksAutomatically)
    XCTAssertEqual(control.state, .on)
  }

  func testTheRowFollowsACheckInPlace() throws {
    let bench = UpdateBench()
    let controller = try make(bench.center)
    let row = try XCTUnwrap(controller.updatesRow), button = try XCTUnwrap(controller.updatesButton)
    button.performClick(nil)
    XCTAssertEqual(bench.driver.checks, 1)
    bench.driver.delegate?.checkBegan()
    XCTAssertEqual(texts(controller), ["Checking for updates...", "Version 0.2", "Check for Updates"])
    XCTAssertFalse(button.isEnabled)
    XCTAssertEqual(button.layer?.opacity, Float(SettingsTokens.disabledControlAlpha))
    XCTAssertTrue(sequence(first: button as NSView, next: \.superview).allSatisfy { $0.alphaValue == 1 || $0 === button },
                  "dimmed once")
    bench.driver.delegate?.foundNothingNewer()
    bench.driver.delegate?.checkEnded(nil)
    XCTAssertEqual(texts(controller), ["Arkt is up to date.", "Version 0.2. Last checked today at 09:41.",
                                       "Check for Updates"])
    XCTAssertTrue(button.isEnabled)
    XCTAssertEqual(button.accessibilityHelp(), "Version 0.2. Last checked today at 09:41.")
    XCTAssertTrue(controller.updatesRow === row && controller.updatesButton === button)
    bench.now += 24 * 60 * 60
    controller.refreshLiveRows()
    XCTAssertEqual(row.captionText, "Version 0.2. Last checked yesterday at 09:41.")
  }

  func testTheRowGrowsWithItsTextAndCutsNothing() throws {
    let bench = UpdateBench()
    bench.isReplaceable = false
    let controller = try make(bench.center)
    bench.driver.deliver(UpdateOffer(version: "2027.12.31-beta.12 (20271231)"))
    let row = try XCTUnwrap(controller.updatesRow)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(row.labelFits)
    XCTAssertEqual(row.frame.height, row.fittingHeight(width: row.frame.width))
    for view in row.subviews { XCTAssertTrue(row.bounds.insetBy(dx: -1, dy: -1).contains(view.frame), "\(view)") }
  }

  func testRestartAndTheDownloadPage() throws {
    let bench = UpdateBench()
    var restarts: [NSWindow] = [], opened: [URL] = []
    let controller = try make(bench.center) { services in
      services.restartToUpdate = { restarts.append($0) }
      services.openInBrowser = { opened.append($0) }
    }
    let button = try XCTUnwrap(controller.updatesButton)
    bench.driver.deliver(UpdateOffer(version: "0.3"))
    XCTAssertEqual(texts(controller).last, "Restart")
    XCTAssertEqual(button.accessibilityLabel(), "Restart")
    button.performClick(nil)
    XCTAssertTrue(restarts == [controller.window])
    XCTAssertEqual(bench.driver.installs, 0, "Arkt quits first")

    bench.driver.delegate?.checkEnded(.installFailed)
    bench.isReplaceable = false
    bench.driver.deliver(UpdateOffer(version: "0.3"))
    button.performClick(nil)
    XCTAssertEqual(opened, [UpdateCenter.downloadPage])
  }

  func testAPlaceThatCannotBeUpdatedHasNoButton() throws {
    let bench = UpdateBench(isMisplaced: true)
    let controller = try make(bench.center)
    XCTAssertEqual(texts(controller), ["Move Arkt to Applications to get updates.",
                                       "Arkt can\u{2019}t update itself where it is now.", nil])
    XCTAssertNil(controller.updatesButton?.superview)
    bench.center.check()
    XCTAssertEqual(bench.driver.checks, 0)
  }
}
