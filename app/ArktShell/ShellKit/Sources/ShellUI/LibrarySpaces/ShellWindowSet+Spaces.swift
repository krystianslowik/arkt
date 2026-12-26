import AppKit

extension ShellWindowSet {
  /// The Library's board of Spaces (#635) over this set's sidebar and windows.
  public func makeSpacesSection() -> SpacesSectionController {
    let mover = SpacesMover(source: sidebar) { [weak self] in self?.controllers ?? [] }
    let section = SpacesSectionController(source: sidebar, mover: mover)
    section.profileMover = profileMover
    section.onShowTab = { [weak self] node in self?.showInRegularWindow(node) }
    section.openFavicon = { [weak self] node in
      self?.controllers.lazy.compactMap { $0.sidebarController.favicons[node] }.first
    }
    return section
  }
}
