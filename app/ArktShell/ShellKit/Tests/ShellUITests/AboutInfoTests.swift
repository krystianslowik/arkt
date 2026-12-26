import Foundation
import Testing
@testable import ShellUI

/// The About window's lines from the Info.plist (#71).
struct AboutInfoTests {
  @Test func versionBuildAndEngine() {
    let info = AboutInfo(infoDictionary: ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "2",
                                          "ArktEngineFrameworkVersion": "142.0.7444.0"])
    #expect(info.version == "Version 0.1.0 (2)")
    #expect(info.chromium == "Chromium 142.0.7444.0")
  }

  @Test func aMissingValueLeavesItsPartOut() {
    #expect(AboutInfo(infoDictionary: ["CFBundleShortVersionString": "0.1.0"]).version == "Version 0.1.0")
    #expect(AboutInfo(infoDictionary: ["CFBundleVersion": "2"]).version == "Build 2")
    let empty = AboutInfo(infoDictionary: ["ArktEngineFrameworkVersion": ""])
    #expect(empty.version == nil)
    #expect(empty.chromium == nil)
  }

  /// The module's artwork is the brand's own files.
  @Test @MainActor func theArtworkIsTheBrandsFiles() throws {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<6 { root.deleteLastPathComponent() }
    let brand = root.appendingPathComponent("design/brand/vector")
    let resources = root.appendingPathComponent("app/ArktShell/ShellKit/Sources/ShellUI/Resources")
    for (file, original) in [("arkt-graphite.svg", "wordmarks/arkt-graphite.svg"), ("arkt-mark.svg", "arkt-mark.svg")] {
      #expect(try Data(contentsOf: resources.appendingPathComponent(file))
              == Data(contentsOf: brand.appendingPathComponent(original)))
    }
    #expect(AboutView.wordmark?.size == AboutView.wordmarkArtwork)
  }

  @Test(arguments: [ThemeFlavor.light, .dark]) func everyTextIsReadable(flavor: ThemeFlavor) {
    let window = BrandTokens.surfaceBrand.resolve(flavor)
    for token in [BrandTokens.brandTextPrimary, ShellTokens.primaryText, ShellTokens.secondaryText] {
      #expect(ShellContrastProbe.ratio(token.resolve(flavor), onOpaque: window) >= Contrast.minimumText)
    }
  }
}
