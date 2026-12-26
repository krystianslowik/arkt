import EngineAPI
import Foundation

/// The list of one open Folder Preview (BH-093): every tab under the folder in sidebar order (nested folders' tabs
/// and split panes included [I]), filtered by the search text. Typing highlights the first match; the arrows move
/// the highlight within the matches. Pure: the controller and the view read it.
struct FolderPreviewSession {
  struct Item: Equatable, Sendable {
    var node: NodeID
    /// The title as saved, matched by the search.
    var title: String
    var url: URL
    /// The URL's host as the engine gives it, matched by the search as well as the title.
    var host: String
    /// The host as the address bar writes it (`HostDisplay`, #732), matched too, so a host typed in Unicode finds it.
    var shownHost: String
    /// The title as the rows show it (`HostDisplay.title(_:for:)`): one saved as the raw host is written by the rule.
    var shownTitle: String

    init(node: NodeID, title: String, url: URL, host: String, shownHost: String? = nil, shownTitle: String? = nil) {
      self.node = node
      self.title = title
      self.url = url
      self.host = host
      self.shownHost = shownHost ?? host
      self.shownTitle = shownTitle ?? title
    }
  }

  let folder: NodeID
  let items: [Item]
  /// A folder with this many tabs is searched off the main thread, so typing in it never waits on the filter [I].
  static let offMainThreshold = 256

  /// The search text; a new value highlights its first match.
  var query: String {
    get { appliedQuery }
    set {
      guard newValue != appliedQuery else { return }
      apply(query: newValue, matches: Self.filter(items, by: newValue))
    }
  }
  private var appliedQuery = ""
  private(set) var matches: [Item]
  /// Index into `matches`.
  private(set) var highlighted: Int?

  var highlightedNode: NodeID? { highlighted.map { matches[$0].node } }

  @MainActor
  init(folder: NodeID, in source: any SidebarSource) {
    self.folder = folder
    var tabs: [Item] = []
    Self.collectTabs(under: folder, in: source, into: &tabs, depth: 0)
    items = tabs
    matches = tabs
    highlighted = tabs.isEmpty ? nil : 0
  }

  /// Whether typing searches off the main thread (`matches(of:in:)`, then `apply(query:matches:)`).
  var searchesOffMain: Bool { items.count >= Self.offMainThreshold }

  /// The items matching `query`, filtered on the concurrent pool.
  @concurrent static func matches(of query: String, in items: [Item]) async -> [Item] {
    filter(items, by: query)
  }

  /// Takes the matches of `query` found elsewhere and highlights the first.
  mutating func apply(query: String, matches: [Item]) {
    appliedQuery = query
    self.matches = matches
    highlighted = matches.isEmpty ? nil : 0
  }

  /// Moves the highlight by `step` matches, stopping at either end.
  mutating func move(by step: Int) {
    guard let current = highlighted, !matches.isEmpty else { return }
    highlighted = min(max(current + step, 0), matches.count - 1)
  }

  /// Highlights match `index` (the pointer over a row).
  mutating func highlight(_ index: Int) {
    guard matches.indices.contains(index) else { return }
    highlighted = index
  }

  private static func filter(_ items: [Item], by query: String) -> [Item] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return items }
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let name = SearchText.fold(needle)
    return items.filter { SearchText.fold($0.title).contains(name)
      || $0.host.range(of: needle, options: options) != nil
      // The shown host folds case, not diacritics: "paypal" must not find "pàypal-login.net" (#732).
      || ($0.shownHost != $0.host && $0.shownHost.range(of: needle, options: .caseInsensitive) != nil) }
  }

  @MainActor
  private static func collectTabs(under container: NodeID, in source: any SidebarSource, into tabs: inout [Item],
                                  depth: Int) {
    guard depth < 64, let location = source.node(container)?.childLocation else { return }
    for child in source.children(of: location) {
      if case .tab(let id, let url, let title)? = source.node(child) {
        let host = url.host() ?? "" // not shown
        tabs.append(Item(node: id, title: title, url: url, host: host, shownHost: HostDisplay.host(of: url) ?? "",
                         shownTitle: HostDisplay.title(title, for: url)))
      } else {
        collectTabs(under: child, in: source, into: &tabs, depth: depth + 1)
      }
    }
  }
}
