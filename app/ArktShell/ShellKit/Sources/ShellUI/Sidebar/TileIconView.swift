import AppKit

/// A Favorite tile's icon. A bitmap drawn for exactly this size (a letter tile, a custom icon) is shown by a layer, so
/// the one of the other flavor is one layer property in a Space switch's frame, not a layout and display pass per
/// tile (#275). Any other image, such as a favicon that needs scaling, is `NSImageView`'s to draw.
@MainActor
final class TileIconView: NSImageView {
  private let bitmap = CALayer()
  /// The image shown by `bitmap`; `NSImageView` then holds none.
  private var exactImage: NSImage?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(bitmap)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override var image: NSImage? {
    get { exactImage ?? super.image }
    set {
      exactImage = isExact(newValue) ? newValue : nil
      let scaled = exactImage == nil ? newValue : nil
      if super.image !== scaled { super.image = scaled }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      bitmap.contents = exactImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
      CATransaction.commit()
    }
  }

  /// One pixel of the image per pixel of the icon.
  private func isExact(_ image: NSImage?) -> Bool {
    let side = SidebarMetrics.favoriteFaviconSize
    guard let image, image.size == NSSize(width: side, height: side), image.representations.count == 1,
          let pixels = image.representations.first as? NSBitmapImageRep else { return false }
    let expected = Int((side * shellBackingScale).rounded(.up))
    return pixels.pixelsWide == expected && pixels.pixelsHigh == expected
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    bitmap.frame = bounds
    CATransaction.commit()
  }
}
