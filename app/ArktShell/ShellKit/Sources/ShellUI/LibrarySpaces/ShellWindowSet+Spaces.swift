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
    section.browserWindows = { [weak self] in (self?.controllers ?? []).filter { !$0.isPrivateWindow } }
    section.browserWindow = { [weak self] in self?.primaryRegular }
    section.openBrowserWindow = { [weak self] in self?.openWindow(opensFirstTab: false) }
    spacesSection = section
    return section
  }
}
