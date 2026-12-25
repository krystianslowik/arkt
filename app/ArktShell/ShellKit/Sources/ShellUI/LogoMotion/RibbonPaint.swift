import AppKit

/// Each surface of the mark painted past its outline, so a fold that opens shows no edge: the fill, the lights and the
/// rims of its group in `arkt-mark.svg`, over the whole canvas.
struct RibbonPaint: Sendable {
  let side: Int
  /// One slice for each of `Ribbon.Surface`, 4 bytes for a pixel (BGRA, sRGB), from the top left.
  let slices: [[UInt8]]

  static let artwork = Bundle.module.url(forResource: "arkt-mark", withExtension: "svg")

  /// Nil when the artwork is not the one the ribbon is made for.
  init?(artwork: URL? = Self.artwork, side: Int) {
    guard side > 0, let artwork, let document = try? XMLDocument(contentsOf: artwork),
          let lights = try? document.nodes(forXPath: "//*[local-name()='radialGradient']"), !lights.isEmpty
    else { return nil }
    let definitions = lights.map(\.xmlString).joined()
    var slices: [[UInt8]] = []
    for surface in Ribbon.Surface.allCases {
      guard let group = try? document.nodes(forXPath: "/*/*[local-name()='g'][@id='\(surface.rawValue)']").first,
            let fills = try? group.nodes(forXPath: "*[local-name()='use']/@fill").compactMap(\.stringValue),
            let rims = try? group.nodes(forXPath: ".//*[local-name()='path']").map(\.xmlString), !fills.isEmpty,
            let pixels = Self.draw("""
              <svg xmlns="http://www.w3.org/2000/svg" width="\(side)" height="\(side)" viewBox="0 0 456 456">\
              <defs>\(definitions)</defs>\
              \(fills.map { "<rect width=\"456\" height=\"456\" fill=\"\($0)\"/>" }.joined())\
              <g fill="none" stroke-linecap="round">\(rims.joined())</g></svg>
              """, side: side)
      else { return nil }
      slices.append(pixels)
    }
    self.side = side
    self.slices = slices
  }

  private static func draw(_ source: String, side: Int) -> [UInt8]? {
    guard let image = NSImage(data: Data(source.utf8)), let space = CGColorSpace(name: CGColorSpace.sRGB) else {
      return nil
    }
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes in
      guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                    bytesPerRow: side * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    return drawn ? pixels : nil
  }
}
