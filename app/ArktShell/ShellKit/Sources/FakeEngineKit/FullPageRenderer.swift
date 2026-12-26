import CoreGraphics
import EngineAPI
import Foundation

/// Draws a page's one-page PDF into an image part by part, off the main actor (#646, `FakeEngine.captureFullPage`).
actor FullPageRenderer {
  /// The tallest image it makes; a longer page is drawn at a smaller scale.
  static let maxPixelHeight = 30_000.0

  nonisolated let count: Int
  private let page: CGPDFPage
  private let context: CGContext
  private let scale: Double
  /// A part's height in pixels.
  private let part: Double

  /// Reads the PDF and makes the image's memory off the main actor.
  @concurrent
  static func make(pdf: Data, scale: Double, partHeight: Double) async -> FullPageRenderer? {
    FullPageRenderer(pdf: pdf, scale: scale, partHeight: partHeight)
  }

  private init?(pdf: Data, scale: Double, partHeight: Double) {
    guard let provider = CGDataProvider(data: pdf as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else {
      return nil
    }
    let size = page.getBoxRect(.mediaBox).size
    guard size.width > 0, size.height > 0, partHeight > 0 else { return nil }
    let scale = min(scale, Self.maxPixelHeight / size.height)
    let (width, height) = (Int((size.width * scale).rounded()), Int((size.height * scale).rounded()))
    guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    (self.page, self.context, self.scale) = (page, context, scale)
    part = partHeight * scale
    count = max(1, Int((size.height / partHeight).rounded(.up)))
  }

  /// Draws part `number` (from 1, at the top).
  func draw(part number: Int) {
    let top = Double(context.height) - Double(number - 1) * part
    let box = page.getBoxRect(.mediaBox)
    context.saveGState()
    context.clip(to: CGRect(x: 0, y: top - part, width: Double(context.width), height: part))
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: -box.minX, y: -box.minY)
    context.drawPDFPage(page)
    context.restoreGState()
  }

  func image() async -> PageImage? {
    guard let image = context.makeImage() else { return nil }
    return await PageImageEncoder.encode(image, scale: scale, .fullFrame)
  }
}
