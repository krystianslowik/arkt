import EngineAPI
import Foundation

/// A page outside the sidebar that the shell can offer after an unclean exit.
public struct ShellRecoveryPage: Equatable, Sendable {
  public enum Kind: Equatable, Sendable { case littleArkt, peek }
  public var title: String
  public var url: URL
  public var kind: Kind
  public var sourceNode: NodeID?
  /// The Archive entry a quit made of this page (#1070): a launch offers the page only if the Archive lacks it.
  public var archiveEntry: UUID?
  /// The profile of a Little Arkt page (#101); a Peek has its row's.
  public var profile: EngineProfileID

  public init(title: String, url: URL, kind: Kind, sourceNode: NodeID? = nil, archiveEntry: UUID? = nil,
              profile: EngineProfileID = .default) {
    self.title = title
    self.url = url
    self.kind = kind
    self.sourceNode = sourceNode
    self.archiveEntry = archiveEntry
    self.profile = profile
  }
}

/// The App owns storage and makes writes ordered and durable off the main actor.
@MainActor
public protocol RecoveryPageSource: AnyObject {
  var pages: [ShellRecoveryPage] { get set }
}

/// Selects the records the restored sidebar can support, keeping the last Peek for each source. A page of
/// a deleted profile is left out: it would open with other sign-ins (#101).
@MainActor
func eligibleRecoveryPages(_ pages: [ShellRecoveryPage], sidebar: any SidebarSource) -> [ShellRecoveryPage] {
  var seen = Set<NodeID>()
  return Array(pages.reversed().filter { page in
    guard page.kind == .peek else {
      return page.profile == .default || sidebar.profileName(page.profile.rawValue) != nil
    }
    guard let node = page.sourceNode, case .tab? = sidebar.node(node), sidebar.parent(of: node) != nil else {
      return false
    }
    return seen.insert(node).inserted
  }.reversed())
}
