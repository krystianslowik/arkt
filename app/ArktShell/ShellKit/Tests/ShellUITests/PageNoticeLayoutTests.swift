import AppKit
import Testing
@testable import ShellUI

/// The frames of a page without a page (design/look-2027/README.md, group 6) at any size.
struct PageNoticeLayoutTests {
  static func layout(_ width: CGFloat, _ height: CGFloat, picture: PageNoticeLayout.Picture = .symbol,
                     titleHeight: CGFloat = 29, mirrored: Bool = false) -> PageNoticeLayout {
    .compute(size: CGSize(width: width, height: height), titleHeight: titleHeight, sentenceHeight: 16,
             buttonHeight: 28, picture: picture, mirrored: mirrored)
  }

  @Test func theTextStandsAtTheBottomWithTheDesignsGaps() {
    let placed = Self.layout(830, 620)
    #expect(placed.buttons == CGRect(x: 30, y: 564, width: 770, height: 28))
    #expect(placed.sentence == CGRect(x: 30, y: 532, width: 440, height: 16))
    #expect(placed.title == CGRect(x: 30, y: 497, width: 440, height: 29))
  }

  @Test func aNarrowCardHasSmallerSides() {
    #expect(Self.layout(480, 600).title.minX == 30)
    #expect(Self.layout(479, 600).title.minX == 24)
    #expect(Self.layout(479, 600).title.width == 431)
  }

  @Test func theSymbolReachesPastTheTopRightCorner() throws {
    let box = try #require(Self.layout(830, 620).picture)
    #expect(abs(box.width - 539.5) < 0.001 && box.width == box.height)
    #expect(abs(box.maxX - (830 + 0.2 * box.width)) < 0.001)
    #expect(abs(box.minY + 0.22 * box.height) < 0.001)
    #expect(Self.layout(1600, 1200).picture?.width == 540)
  }

  /// The design's two limits for one line of title and sentence.
  @Test func aLowOrNarrowCardHasNoPicture() {
    #expect(Self.layout(308, 800).picture != nil)
    #expect(Self.layout(307, 800).picture == nil)
    #expect(Self.layout(800, 304).picture != nil)
    #expect(Self.layout(800, 302).picture == nil)
    #expect(Self.layout(400, 800, picture: .mark).picture != nil)
    #expect(Self.layout(399, 800, picture: .mark).picture == nil)
    #expect(Self.layout(800, 388, picture: .mark).picture != nil)
    #expect(Self.layout(800, 386, picture: .mark).picture == nil)
    #expect(Self.layout(800, 800, picture: .none).picture == nil)
  }

  @Test func theMarkKeepsItsClearSpaceAndProportions() throws {
    let mark = try #require(Self.layout(830, 900, picture: .mark).picture)
    #expect(mark.width == 320)
    #expect(mark.minY == 80 && mark.maxX == 750)
    #expect(abs(mark.width / mark.height - 327.0 / 310) < 0.001)
  }

  /// However long the text is and whatever the size: nothing lies on a picture, and all of the text is on
  /// the card. Only four lines of title need more than the lowest card here.
  @Test(arguments: [PageNoticeLayout.Picture.symbol, .mark])
  func noPictureEverTouchesTheText(picture: PageNoticeLayout.Picture) {
    for width in stride(from: CGFloat(240), through: 1800, by: 13) {
      for height in stride(from: CGFloat(200), through: 1400, by: 17) {
        for lines in 1...4 {
          let placed = Self.layout(width, height, picture: picture, titleHeight: CGFloat(29 * lines))
          #expect(placed.title.maxX <= width && placed.title.minX >= 24)
          #expect(placed.title.minY >= 0 || (lines == 4 && height < 220), "\(width) x \(height), \(lines) lines")
          guard let box = placed.picture else { continue }
          #expect(box.maxY <= placed.title.minY - 24 + 0.001, "\(width) x \(height), \(lines) lines")
          #expect(box.width >= 200)
        }
      }
    }
  }

  @Test(arguments: [PageNoticeLayout.Picture.symbol, .mark])
  func rightToLeftMirrorsTheBoxAndTheText(picture: PageNoticeLayout.Picture) throws {
    let plain = Self.layout(830, 900, picture: picture)
    let mirrored = Self.layout(830, 900, picture: picture, mirrored: true)
    let box = try #require(plain.picture), other = try #require(mirrored.picture)
    #expect(abs(other.minX - (830 - box.maxX)) < 0.001 && other.size == box.size && other.minY == box.minY)
    #expect(mirrored.title.maxX == 800)
  }

  // MARK: The symbols

  /// The drawn outline, not the image's size, fills the box on its longer side and is in the middle of the other.
  @Test @MainActor func everySymbolFillsItsBox() throws {
    let kinds: [PageNoticeView.Kind] = [.crashed(host: nil), .movedAway, .emptySpace(name: "Work"),
                                        .privateWindow(.blank), .privateWindow(.incognito)]
    for kind in kinds {
      let symbol = try #require(PageNoticeView.symbol(of: kind))
      let image = try #require(PageSymbolView.image(symbol, color: .white(1), pixels: 540), "\(symbol.name)")
      let context = try #require(PageSymbolView.bitmap(540, 540))
      context.draw(image, in: CGRect(x: 0, y: 0, width: 540, height: 540))
      let box = try #require(PageSymbolView.drawnBox(context))
      #expect(max(box.width, box.height) >= 535, "\(symbol.name) \(box)")
      #expect(abs(box.midX - 270) <= 3 && abs(box.midY - 270) <= 3, "\(symbol.name) \(box)")
    }
    #expect(PageNoticeView.symbol(of: .welcome(canImport: true)) == nil)
  }

  @Test @MainActor func theMarkIsTheApprovedFile() throws {
    let artwork = try #require(ArktMarkView.artwork)
    #expect(artwork.size == NSSize(width: 456, height: 456))
  }
}
