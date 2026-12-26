import CoreGraphics
import EngineAPI
import Foundation
import ImageIO

/// A finished capture (#646): the PNG and the small picture its toast shows.
struct CaptureImage: Sendable {
  /// The toast's picture, in points.
  static let thumbnailSize = CGSize(width: 28, height: 20)

  let png: Data
  let thumbnail: CGImage?

  /// The part of `page` that `frame` stands for, or all of it for nil. `pageSize` is the page's size in points. The PNG
  /// says how many pixels a point has, so it opens at the page's size; a whole page that says so already is kept as it
  /// is. Nil for bytes that are not an image.
  @concurrent
  static func make(from page: PageImage, frame: CGRect?, pageSize: CGSize) async -> CaptureImage? {
    guard let whole = await LittleArktSnapshot.decode(page)?.image else { return nil }
    var part = whole
    if let frame {
      guard let pixels = CaptureGeometry.pixels(of: frame, page: pageSize,
                                                image: CGSize(width: whole.width, height: whole.height)),
            let cropped = whole.cropping(to: pixels) else { return nil }
      part = cropped
    }
    let density = page.scale * 72
    if frame == nil, page.format == .png, says(density, page.data) {
      return CaptureImage(png: page.data, thumbnail: thumbnail(of: whole))
    }
    let data = NSMutableData()
    guard let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(file, part, [kCGImagePropertyDPIWidth: density,
                                            kCGImagePropertyDPIHeight: density] as CFDictionary)
    guard CGImageDestinationFinalize(file) else { return nil }
    return CaptureImage(png: data as Data, thumbnail: thumbnail(of: part))
  }

  /// Whether the image file `data` has `density` dots per inch.
  private static func says(_ density: Double, _ data: Data) -> Bool {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let own = properties[kCGImagePropertyDPIWidth] as? Double else { return false }
    return abs(own - density) < 0.5
  }

  /// Fills `thumbnailSize` at 2x; a tall or wide image shows its top or its middle.
  private static func thumbnail(of image: CGImage) -> CGImage? {
    let size = CGSize(width: thumbnailSize.width * 2, height: thumbnailSize.height * 2)
    let scale = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
    let drawn = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: (size.width - drawn.width) / 2, y: size.height - drawn.height,
                                   width: drawn.width, height: drawn.height))
    return context.makeImage()
  }
}

/// The folder captures are saved to (#646). A file's name has the time and nothing of the page, so a capture of a
/// private page does not say where it is from.
public struct CaptureFolder: Sendable {
  public var url: URL

  public init(url: URL) { self.url = url }

  /// Writes `png` as "Capture 2026-12-26 at 14.05.09.png", with a number after it when there is one already. Makes the
  /// folder when it is not there. The file is written under a hidden name first, so it is never there in part.
  @concurrent
  func save(_ png: Data, at date: Date, timeZone: TimeZone = .current) async throws -> URL {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let name = Self.name(at: date, timeZone: timeZone)
    let unfinished = url.appending(path: ".\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: unfinished) }
    try png.write(to: unfinished)
    for number in 1...99 {
      let file = url.appending(path: number == 1 ? "\(name).png" : "\(name) \(number).png")
      do {
        try FileManager.default.moveItem(at: unfinished, to: file)
        return file
      } catch CocoaError.fileWriteFileExists {
        continue
      }
    }
    throw CocoaError(.fileWriteFileExists)
  }

  static func name(at date: Date, timeZone: TimeZone) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = timeZone
    format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    return "Capture \(format.string(from: date))"
  }
}
