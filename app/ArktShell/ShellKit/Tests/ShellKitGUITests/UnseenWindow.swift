import AppKit
import XCTest

/// Pictures of real windows that nobody sees being taken: the window stands below the desktop picture, where the window
/// server still draws it whole. Its sheets and child windows follow it there.
extension NSWindow {
  /// Before the window is ordered in.
  func stayUnderTheDesktop() {
    level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
  }

  /// The window with its sheets and child windows, without the shadow around it.
  func writePicture(to file: URL) throws {
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    tool.arguments = ["-x", "-o", "-l", String(windowNumber), file.path]
    try tool.run()
    tool.waitUntilExit()
    XCTAssertEqual(tool.terminationStatus, 0)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "no picture \(file.lastPathComponent)")
  }
}
