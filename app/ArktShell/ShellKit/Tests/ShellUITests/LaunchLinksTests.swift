import Foundation
import Testing
import ShellUI

/// #1040: macOS delivers the links that start the app before its launch window can exist.
@MainActor
struct LaunchLinksTests {
  private func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

  @Test func linksBeforeTheLaunchWindowWaitForItInOrder() {
    let links = LaunchLinks()
    var opened: [URL] = []
    links.receive([url("1"), url("2")]) { opened += $0 }
    links.receive([url("3")]) { opened += $0 }

    #expect(opened.isEmpty)
    #expect(links.takeForLaunch() == [url("1"), url("2"), url("3")])
  }

  @Test func linksAfterItOpenAtOnceAndOnlyOnce() {
    let links = LaunchLinks()
    var opened: [[URL]] = []
    links.receive([url("early")]) { opened.append($0) }
    _ = links.takeForLaunch()

    links.receive([url("late")]) { opened.append($0) }
    links.receive([url("later")]) { opened.append($0) }

    #expect(opened == [[url("late")], [url("later")]])
    #expect(links.takeForLaunch().isEmpty)
  }
}
