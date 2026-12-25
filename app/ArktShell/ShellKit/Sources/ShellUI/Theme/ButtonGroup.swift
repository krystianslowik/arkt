import AppKit

/// Places the text buttons that belong together (#1196, design/look-2027/README.md, "Order of buttons"): the action is
/// always last, Cancel directly before it, everything else before both. In a stack the action is on top and Cancel at
/// the bottom. A caller says what each button is, never where it goes; right to left mirrors the row.
@MainActor
struct ButtonGroup {
  enum Role: CaseIterable {
    /// A second way on, or a link.
    case extra
    /// Leaves things as they are: Cancel, Dismiss, Stay, Block, Keep.
    case cancel
    /// What the question or the surface is about, also when it is red.
    case action
  }

  enum Edge { case leading, center, trailing }

  private let members: [(role: Role, button: NSButton)]

  init(extra: [NSButton?] = [], cancel: NSButton? = nil, action: NSButton? = nil) {
    let all = extra.map { (Role.extra, $0) } + [(.cancel, cancel), (.action, action)]
    members = all.compactMap { role, button in button.map { (role, $0) } }
  }

  private func shown(_ role: Role) -> [NSButton] {
    members.filter { $0.role == role && !$0.button.isHidden }.map(\.button)
  }

  /// Leading to trailing; also Tab's order.
  var row: [NSButton] { shown(.extra) + shown(.cancel) + shown(.action) }
  /// Top to bottom; also Tab's order.
  var stack: [NSButton] { shown(.action) + shown(.extra) + shown(.cancel) }

  static func width(of button: NSButton) -> CGFloat { ceil(button.intrinsicContentSize.width) }

  /// The row's width with every label whole.
  var rowWidth: CGFloat {
    let buttons = row
    return buttons.reduce(0) { $0 + Self.width(of: $1) } + CGFloat(max(0, buttons.count - 1)) * ControlStyle.gap
  }

  /// The stack's height.
  var stackHeight: CGFloat {
    let buttons = stack
    return buttons.reduce(0) { $0 + $1.intrinsicContentSize.height }
      + CGFloat(max(0, buttons.count - 1)) * ControlStyle.gap
  }

  /// Lays the row out at `edge` of `rect`, on the middle of its height.
  func placeRow(in rect: NSRect, at edge: Edge) {
    let buttons = row
    guard let first = buttons.first else { return }
    let mirrored = first.userInterfaceLayoutDirection == .rightToLeft
    var x = switch edge {
    case .center: rect.midX - rowWidth / 2
    case .leading: mirrored ? rect.maxX - rowWidth : rect.minX
    case .trailing: mirrored ? rect.minX : rect.maxX - rowWidth
    }
    x.round()
    for button in mirrored ? buttons.reversed() : buttons {
      let width = Self.width(of: button), height = button.intrinsicContentSize.height
      button.frame = NSRect(x: x, y: (rect.midY - height / 2).rounded(), width: width, height: height)
      x += width + ControlStyle.gap
    }
  }

  /// Lays the stack out at full width from the top of `rect`, in a flipped view.
  func placeStack(in rect: NSRect) {
    var y = rect.minY
    for button in stack {
      let height = button.intrinsicContentSize.height
      button.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: height)
      y += height + ControlStyle.gap
    }
  }
}
