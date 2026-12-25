import AppKit
import Testing
@testable import ShellUI

/// The shared values of the controls (#1196, design/look-2027/README.md, "Shared values"). They were picked by looking;
/// a change here is a visible change of every control and needs screenshots.
@MainActor
struct ControlStyleTests {
  @Test func sizesArePinned() {
    let small = ControlStyle.small, normal = ControlStyle.normal, large = ControlStyle.large
    #expect([small.height, normal.height, large.height] == [24, 28, 32])
    #expect([small.corner, normal.corner, large.corner] == [6, 8, 10])
    #expect([small.padding, normal.padding, large.padding] == [10, 12, 14])
    #expect([small.fontSize, normal.fontSize, large.fontSize] == [12, 13, 14])
    #expect([small.icon, normal.icon, large.icon] == [12, 14, 16])
    #expect([small.minWidth, normal.minWidth, large.minWidth] == [48, 64, 72])
    #expect(ControlStyle.toolbarButton == CGSize(width: 32, height: 24))
    #expect(ControlStyle.toolbar.corner == 6)
  }

  @Test func ruleOfTheCorner() {
    #expect(ControlStyle.corner(height: 34) == 11)
    #expect(ControlStyle.corner(height: 36) == 12)
    #expect(ControlStyle.corner(height: 40) == 14)
    #expect(ControlStyle.corner(height: 16) == ControlStyle.smallestCorner)
  }

  /// A control centered in a larger one: the outer corner minus the gap is the inner corner.
  @Test func nestedCornersRunParallel() {
    let gap = (ControlStyle.barHeight - ControlStyle.normal.height) / 2
    #expect(ControlStyle.barCorner - gap == ControlStyle.normal.corner)
    #expect(gap == ControlStyle.barButtonPadding)
  }

  /// The ring of a button of 28 ends at the edge of its 36 bar.
  @Test func barRingEndsAtTheBar() {
    #expect(ControlStyle.barRingGap + ControlStyle.ringWidth == ControlStyle.barButtonPadding)
    #expect(ControlStyle.ringWidth == 3)
    #expect(ControlStyle.ringGap == 2)
  }

  @Test func textButtonTakesItsSizeFromTheTable() {
    for size in [ControlStyle.small, .init(height: 28, fontSize: 13, icon: 14, iconToText: 6, minWidth: 64)] {
      let short = ArchivePillButton(style: .neutral, title: "OK", metrics: size)
      #expect(short.intrinsicContentSize == NSSize(width: size.minWidth, height: size.height))
      let title = "Show in Finder and Close"
      let long = ArchivePillButton(style: .neutral, title: title, metrics: size)
      let font = NSFont.systemFont(ofSize: size.fontSize, weight: .semibold)
      let text = (title as NSString).size(withAttributes: [.font: font]).width
      #expect(abs(long.intrinsicContentSize.width - (text + 2 * size.padding)) <= 1)
    }
  }

  /// A shortcut field holds a value, like a picker; Set Shortcut beside it is an action.
  @Test func aShortcutFieldHasThePickersWeight() {
    #expect(ShortcutRecorderButton().titleFont == PickerFace.font(.normal))
    let set = ArchivePillButton(style: .neutral, title: "Set Shortcut")
    #expect(set.titleFont == .systemFont(ofSize: 13, weight: .semibold))
  }

  @Test func pressedShowsAtOnceAndOffFades() {
    let button = ArchivePillButton(style: .neutral, title: "Open")
    let rest = button.displayedFill
    button.isHighlighted = true
    #expect(button.displayedFill == ShellTokens.controlFill3.resolve(button.archiveFlavor))
    button.isHighlighted = false
    #expect(button.displayedFill == rest)
  }

  /// One main button in both flavors is the inverse of its surface, and no button is mustard.
  @Test func noButtonIsMustard() {
    for flavor in [ThemeFlavor.light, .dark] {
      let accents = [BrandTokens.accent, BrandTokens.accentHighlight, BrandTokens.accentPressed]
        .map { $0.resolve(flavor) }
      for style in [ArchivePillButton.Style.primary, .neutral, .destructive, .plate, .quiet, .quietDestructive] {
        for state in 0..<4 {
          let fill = ControlStyle.fill(style, hovering: state == 1, pressing: state == 2, enabled: state != 3)
          if let fill = fill?.resolve(flavor) { #expect(!accents.contains(fill)) }
        }
      }
    }
  }

  static let panels = [AlertTokens.dialogSurface, BrandTokens.surfaceBrand]

  /// Text on each step of a panel, light and dark: at least 4.5:1, the main button's shape at least 3:1.
  @Test func contrastOnPanels() {
    for flavor in [ThemeFlavor.light, .dark] {
      for panel in Self.panels.map({ $0.resolve(flavor) }) {
        for style in [ArchivePillButton.Style.primary, .neutral, .destructive, .quiet, .quietDestructive] {
          for (hovering, pressing) in [(false, false), (true, false), (true, true)] {
            let fill = ControlStyle.fill(style, hovering: hovering, pressing: pressing, enabled: true)?.resolve(flavor)
            let under = fill.map { BrandTokens.composite($0, over: panel) } ?? panel
            let text = BrandTokens.composite(
              ControlStyle.text(style, hovering: hovering, pressing: pressing, enabled: true).resolve(flavor),
              over: under)
            let ratio = Contrast.ratio(text, under)
            #expect(ratio >= 4.5, "\(style) \(flavor) hovering \(hovering) pressing \(pressing): \(ratio)")
            if style == .primary { #expect(Contrast.ratio(under, panel) >= 3) }
          }
        }
        for step in [ShellTokens.controlFill0, ShellTokens.controlFill1, ShellTokens.controlFill2] {
          let under = BrandTokens.composite(step.resolve(flavor), over: panel)
          let glyph = BrandTokens.composite(ShellTokens.controlIcon.resolve(flavor), over: under)
          #expect(Contrast.ratio(glyph, under) >= 3)
        }
      }
    }
  }
}

/// The main button and the icon buttons over a Space's color (#1196).
@MainActor
struct ControlsOverThemesTests {
  @Test func theMainButtonStandsOutOverEveryShippedTheme() {
    for flavor in [ThemeFlavor.light, .dark] {
      for fill in [ShellTokens.mainButton, ShellTokens.mainButtonHovered, ShellTokens.mainButtonPressed] {
        let fill = fill.resolve(flavor)
        #expect(ShellContrastProbe.worstCase(fill, flavor: flavor, layers: [nil]) >= 3)
        #expect(Contrast.ratio(ShellTokens.mainButtonText.resolve(flavor), fill) >= 4.5)
      }
    }
  }

  /// The banner's Restart: a surface of its own, so its text never meets the Space's color.
  @Test func theBannersPlateIsOpaque() {
    for flavor in [ThemeFlavor.light, .dark] {
      let plate = ShellTokens.controlPlate.resolve(flavor)
      #expect(plate.alpha == 1)
      for step in [nil, ShellTokens.controlFill1, ShellTokens.controlFill2] {
        let under = step.map { BrandTokens.composite($0.resolve(flavor), over: plate) } ?? plate
        #expect(Contrast.ratio(BrandTokens.composite(ShellTokens.primaryText.resolve(flavor), over: under), under) >= 4.5)
      }
    }
  }
}

/// The shared button group (#1196): one order whatever the caller writes.
@MainActor
struct ButtonGroupTests {
  let action = ArchivePillButton(style: .primary, title: "Import")
  let cancel = ArchivePillButton(style: .neutral, title: "Cancel")
  let extra = ArchivePillButton(style: .neutral, title: "Show Data Folder")

  private func placed(_ group: ButtonGroup, at edge: ButtonGroup.Edge = .trailing, width: CGFloat = 400) -> [NSRect] {
    group.placeRow(in: NSRect(x: 10, y: 0, width: width, height: 40), at: edge)
    return group.row.map(\.frame)
  }

  @Test func rowEndsWithCancelThenAction() {
    #expect(ButtonGroup(action: action).row == [action])
    #expect(ButtonGroup(cancel: cancel, action: action).row == [cancel, action])
    #expect(ButtonGroup(extra: [extra], cancel: cancel, action: action).row == [extra, cancel, action])
  }

  @Test func stackStartsWithTheAction() {
    let group = ButtonGroup(extra: [extra], cancel: cancel, action: action)
    #expect(group.stack == [action, extra, cancel])
    group.placeStack(in: NSRect(x: 0, y: 5, width: 200, height: 200))
    #expect(group.stack.map(\.frame.minY) == [5, 41, 77])
    #expect(group.stack.allSatisfy { $0.frame.width == 200 })
    #expect(group.stackHeight == 100)
  }

  @Test func rowIsSpacedAndWhole() {
    let frames = placed(ButtonGroup(extra: [extra], cancel: cancel, action: action))
    #expect(frames[2].maxX == 410)
    #expect(frames[1].minX - frames[0].maxX == ControlStyle.gap)
    #expect(frames[2].minX - frames[1].maxX == ControlStyle.gap)
    #expect(frames.allSatisfy { $0.midY == 20 })
    #expect(zip(frames, [extra, cancel, action]).allSatisfy { $0.width >= $1.intrinsicContentSize.width })
  }

  @Test func edges() {
    let group = ButtonGroup(cancel: cancel, action: action)
    #expect(placed(group, at: .leading)[0].minX == 10)
    let centered = placed(group, at: .center)
    #expect(abs((centered[0].minX + centered[1].maxX) / 2 - 210) <= 0.5)
  }

  @Test func rightToLeftMirrorsTheRow() {
    for button in [action, cancel, extra] { button.userInterfaceLayoutDirection = .rightToLeft }
    let group = ButtonGroup(extra: [extra], cancel: cancel, action: action)
    let frames = placed(group)
    #expect(group.row == [extra, cancel, action])
    #expect(frames[2].minX == 10)
    #expect(frames[1].minX - frames[2].maxX == ControlStyle.gap)
    #expect(frames[0].minX - frames[1].maxX == ControlStyle.gap)
  }

  @Test func hiddenButtonsLeaveNoGap() {
    cancel.isHidden = true
    let group = ButtonGroup(extra: [extra], cancel: cancel, action: action)
    let frames = placed(group)
    #expect(group.row == [extra, action])
    #expect(frames[1].minX - frames[0].maxX == ControlStyle.gap)
  }
}
