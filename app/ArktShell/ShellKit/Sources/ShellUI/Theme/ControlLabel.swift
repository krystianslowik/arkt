import AppKit

/// One line of text drawn on whole device pixels, for the shared buttons, pickers and key caps (#1196). `CATextLayer`
/// and `NSTextField` choose the baseline themselves, from the font's line box, so capitals land a pixel high in one
/// size and low in another; here the baseline comes from `ControlStyle.baseline`, one for a size whatever the word.
@MainActor
final class ControlLabelLayer: CALayer {
  private struct Content: Equatable {
    var text: NSAttributedString
    var size: CGSize
    var baseline: CGFloat
    var x: CGFloat
    var scale: CGFloat
  }

  private var content: Content?

  /// The line drawn now.
  var text: NSAttributedString? { content?.text }

  /// Draws `text` in a layer of `size` with its baseline `baseline` below the top, from `x`; nil: centered between
  /// `inset` on both sides. A line that does not fit ends in an ellipsis. Text and glyphs are drawn, never animated.
  func show(_ text: NSAttributedString, in size: CGSize, x: CGFloat?, inset: CGFloat, baseline: CGFloat,
            scale: CGFloat) {
    let line = CTLineCreateWithAttributedString(text)
    let start = x ?? inset
    let room = max(0, size.width - start - inset)
    let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    let left = x ?? (inset + max(0, room - width) / 2)
    let next = Content(text: text, size: size, baseline: baseline, x: (left * scale).rounded() / scale, scale: scale)
    guard next != content else { return }
    content = next
    var drawn = line
    if width > room + 0.5, text.length > 0 {
      let dots = NSAttributedString(string: "\u{2026}", attributes: text.attributes(at: 0, effectiveRange: nil))
      drawn = CTLineCreateTruncatedLine(line, Double(room), .end, CTLineCreateWithAttributedString(dots)) ?? line
    }
    let pixelWidth = Int((size.width * scale).rounded(.up)), pixelHeight = Int((size.height * scale).rounded(.up))
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    contentsScale = scale
    contentsGravity = .resize
    frame = CGRect(x: 0, y: 0, width: CGFloat(pixelWidth) / scale, height: CGFloat(pixelHeight) / scale)
    guard pixelWidth > 0, pixelHeight > 0, let space = CGColorSpace(name: CGColorSpace.displayP3),
          let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else {
      contents = nil
      return
    }
    context.scaleBy(x: scale, y: scale)
    context.textPosition = CGPoint(x: next.x, y: CGFloat(pixelHeight) / scale - baseline)
    CTLineDraw(drawn, context)
    contents = context.makeImage()
  }
}
