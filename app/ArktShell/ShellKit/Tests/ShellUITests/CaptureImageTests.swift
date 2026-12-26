import CoreGraphics
import EngineAPI
import Foundation
import ImageIO
import Testing
@testable import ShellUI

/// The picture a capture makes and the file it writes (#646).
struct CaptureImageTests {
  /// 400 x 200 pixels at 2x: the left half red, the right half blue.
  private func page() async throws -> PageImage {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    context.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
    let image = try #require(context.makeImage())
    return try #require(await PageImageEncoder.encode(image, scale: 2, .fullFrame))
  }

  private func read(_ png: Data) throws -> (image: CGImage, properties: [CFString: Any]) {
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    #expect(CGImageSourceGetType(source) as String? == "public.png")
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    return (try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), try #require(properties))
  }

  private func isBlue(_ image: CGImage) throws -> Bool {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    return pixel[2] > 180 && pixel[0] < 80
  }

  @Test func aFrameIsCutOutAtTheImagesPixels() async throws {
    let frame = CGRect(x: 110, y: 10, width: 80, height: 40)
    let picture = try #require(await CaptureImage.make(from: page(), frame: frame,
                                                       pageSize: CGSize(width: 200, height: 100)))
    let (image, properties) = try read(picture.png)
    #expect((image.width, image.height) == (160, 80))
    #expect(try isBlue(image))
    let density = try #require(properties[kCGImagePropertyDPIWidth] as? Double)
    #expect(abs(density - 144) < 0.5, "it opens at the size it had on the page")
    #expect(picture.thumbnail?.width == 56 && picture.thumbnail?.height == 40)
  }

  @Test func withoutAFrameItIsTheWholePage() async throws {
    let picture = try #require(await CaptureImage.make(from: page(), frame: nil, pageSize: .zero))
    #expect(try read(picture.png).image.width == 400)
  }

  @Test func aWholePageThatSaysItsDensityIsKeptAsItIs() async throws {
    let page = try await page()
    let marked = try #require(await CaptureImage.make(from: page, frame: nil, pageSize: .zero)).png
    #expect(marked != page.data, "it did not say it")
    let same = PageImage(data: marked, pixelWidth: 400, pixelHeight: 200, scale: 2, format: .png)
    #expect(try #require(await CaptureImage.make(from: same, frame: nil, pageSize: .zero)).png == marked)
    let other = PageImage(data: marked, pixelWidth: 400, pixelHeight: 200, scale: 1, format: .png)
    #expect(try #require(await CaptureImage.make(from: other, frame: nil, pageSize: .zero)).png != marked)
  }

  @Test func bytesThatAreNoImageAndAFrameOffThePageGiveNothing() async throws {
    let broken = PageImage(data: Data([1, 2, 3]), pixelWidth: 1, pixelHeight: 1, scale: 1, format: .png)
    #expect(await CaptureImage.make(from: broken, frame: nil, pageSize: .zero) == nil)
    #expect(await CaptureImage.make(from: try page(), frame: CGRect(x: 500, y: 0, width: 10, height: 10),
                                    pageSize: CGSize(width: 200, height: 100)) == nil)
  }

  @Test func filesAreNamedByTheTimeAndNeverReplaced() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "capture-\(UUID())/Captures")
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let captures = CaptureFolder(url: folder)
    let date = Date(timeIntervalSince1970: 1_798_293_909)
    let utc = try #require(TimeZone(identifier: "UTC"))
    let first = try await captures.save(Data([1]), at: date, timeZone: utc)
    let second = try await captures.save(Data([2]), at: date, timeZone: utc)
    #expect(first.lastPathComponent == "Capture 2026-12-26 at 14.05.09.png")
    #expect(second.lastPathComponent == "Capture 2026-12-26 at 14.05.09 2.png")
    #expect(try Data(contentsOf: first) == Data([1]))
    #expect(try Data(contentsOf: second) == Data([2]))
    let all = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(Set(all) == [first.lastPathComponent, second.lastPathComponent], "nothing unfinished stays")
  }

  @Test func aFolderThatCannotBeMadeThrows() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "capture-file-\(UUID())")
    try Data().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    await #expect(throws: (any Error).self) {
      _ = try await CaptureFolder(url: file.appending(path: "Captures")).save(Data([1]), at: Date())
    }
  }
}
