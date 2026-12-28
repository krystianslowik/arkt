import AppKit
import Foundation
import Testing
@testable import ShellUI

/// The commands of the menu of a Space (#1271, design/space-menu): titles, order, separators (""), keys and the enabled
/// rules. Built as values, so no window is needed.
@MainActor
struct SpaceMenuTests {
  private let space = UUID()

  /// A Space in the middle of three, with pinned and Today tabs, where everything can be done.
  private var full: SpaceMenuState {
    var state = SpaceMenuState()
    state.hasPinned = true
    state.hasTabs = true
    state.canResetPinned = true
    state.canClearToday = true
    state.canMoveLeft = true
    state.canMoveRight = true
    state.canDelete = true
    return state
  }

  private func titles(_ state: SpaceMenuState) -> [String] {
    SpaceMenu.entries(for: space, state: state).filter { !$0.isAlternate }.map(\.title)
  }

  private func disabled(_ state: SpaceMenuState) -> [String] {
    SpaceMenu.entries(for: space, state: state)
      .filter { !$0.isSeparator && !$0.isAlternate && !$0.isEnabled }.map(\.title)
  }

  @Test func itemsAndOrder() {
    #expect(titles(full) == ["New Tab", "New Folder", "New Space", "", "Rename", "", "Collapse Pinned",
                             "Reset Pinned Tabs", "Clear Today Tabs", "Copy All Links", "", "Move Left", "Move Right",
                             "", "Delete Space..."])
    #expect(disabled(full).isEmpty)
  }

  /// The profiles in a submenu, with a mark at the Space's own; without any to choose there is no item.
  @Test func profileListsTheProfiles() throws {
    var state = full
    state.profiles = [SpaceMenuProfile(id: "default", name: "Default", isCurrent: false),
                      SpaceMenuProfile(id: "w", name: "Work", isCurrent: true)]
    #expect(Array(titles(state)[3...6]) == ["", "Rename", "Profile", ""])
    #expect(disabled(state).isEmpty)
    let choices = try #require(SpaceMenu.entries(for: space, state: state).first { $0.title == "Profile" }?.submenu)
    #expect(choices.map(\.title) == ["Websites see you as", "Default", "Work"])
    #expect(choices.map(\.isHeader) == [true, false, false])
    #expect(choices.map(\.isSelected) == [false, false, true])
    #expect(choices.map(\.action) == [nil, .space(.setProfile("default"), space), .space(.setProfile("w"), space)])
    state.canChangeProfile = false
    #expect(disabled(state) == ["Profile"])
  }

  @Test func theBoardLeavesCollapsePinnedOut() {
    var state = full
    state.isPinnedCollapsed = nil
    #expect(titles(state) == titles(full).filter { $0 != "Collapse Pinned" })
  }

  @Test func aCollapsedSectionExpands() throws {
    var state = full
    state.isPinnedCollapsed = true
    let item = try #require(SpaceMenu.entries(for: space, state: state).first { $0.title == "Expand Pinned" })
    #expect(item.action == .space(.setPinnedCollapsed(false), space))
  }

  /// Each rule switches its own item and no other.
  @Test func whatMakesNoSenseIsOff() {
    let rules: [(WritableKeyPath<SpaceMenuState, Bool>, [String])] = [
      (\.hasPinned, ["Collapse Pinned"]), (\.canResetPinned, ["Reset Pinned Tabs"]),
      (\.canClearToday, ["Clear Today Tabs"]), (\.hasTabs, ["Copy All Links"]), (\.canMoveLeft, ["Move Left"]),
      (\.canMoveRight, ["Move Right"]), (\.canDelete, ["Delete Space..."]),
    ]
    for (rule, off) in rules {
      var state = full
      state[keyPath: rule] = false
      #expect(disabled(state) == off)
    }
  }

  @Test func onlyTheCurrentSpaceShowsKeys() {
    var state = full
    #expect(SpaceMenu.entries(for: space, state: state).allSatisfy { $0.command == nil })
    state.isCurrent = true
    let keys = SpaceMenu.entries(for: space, state: state).filter { $0.command != nil }
    #expect(keys.map(\.title) == ["New Tab", "Clear Today Tabs"])
    #expect(keys.map(\.command) == [ShortcutCommands.newTab, ShortcutCommands.clearTodayTabs])
  }

  @Test func optionCopiesMarkdown() throws {
    let entries = SpaceMenu.entries(for: space, state: full)
    let index = try #require(entries.firstIndex { $0.title == "Copy All Links" })
    let alternate = entries[index + 1]
    #expect(alternate.title == "Copy All as Markdown Links")
    #expect(alternate.isAlternate)
    #expect(alternate.modifiers == .option)
    #expect(alternate.action == .space(.copyAllLinks(markdown: true), space))
  }
}
