import EngineAPI
import Foundation

/// The post-install toast (#594, `design/extensions`, `toast-pin`): after an extension installs, "<name> added" on the
/// window the user is in, with one quiet action, Pin. New extensions are not pinned (#590). It replaces Chromium's
/// post-install text, so nothing here names the engine or the Window menu.
///
/// `.installed` may arrive after the `.extensionActionsChanged` that lists the extension's action (and its pin), so
/// the pin state is read when `.installed` arrives: an extension the engine already pinned gets no Pin action. Pin on
/// an extension pinned meanwhile (from the panel) is a no-op in the engine.
@MainActor
final class ExtensionInstallToasts {
  /// The longest name shown, in characters, ellipsis included; the rest is cut so "added" always shows.
  static let nameLimit = 40
  static let pinTitle = "Pin"

  /// Where a message shows; `profile`: the name it carries, when that window shows another profile (#610).
  struct Place {
    var presenter: ToastPresenter
    var profile: String?
  }

  private var observation: EngineObservation?

  /// `presenter` is the window the toast goes to (the one most recently main); nil: none is open and no toast shows.
  convenience init(extensions: any EngineExtensions, presenter: @escaping @MainActor () -> ToastPresenter?) {
    self.init(following: extensions, place: { presenter().map { Place(presenter: $0) } })
  }

  init(following extensions: any EngineExtensions, place: @escaping @MainActor () -> Place?) {
    observation = extensions.observeExtensions { [weak extensions] event in
      // A browser import's installs have the import's own summary: no toast each, and the summary stays up.
      guard case .installed(let info) = event, info.source == .user, let extensions,
            let place = place() else { return }
      let presenter = place.presenter
      let isPinned = extensions.pinnedExtensionIDs.contains(info.id)
      let toast = Self.toast(for: info, isPinned: isPinned, profile: place.profile)
      if isPinned {
        presenter.show(toast)
      } else {
        presenter.show(toast) { [weak extensions] in extensions?.setExtensionPinned(info.id, pinned: true) }
      }
    }
  }

  /// "<name> added" in curly quotes, the name cut to `nameLimit`; VoiceOver hears the whole name without quotes.
  /// "... added in Work" with a `profile`.
  static func toast(for info: InstalledExtension, isPinned: Bool, profile: String? = nil) -> Toast {
    let added = profile.map { "added in \($0)" } ?? "added"
    let name = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let actionTitle = isPinned ? nil : pinTitle
    guard !name.isEmpty else { return Toast(text: "Extension \(added)", actionTitle: actionTitle) }
    let shown = name.count > nameLimit
      ? name.prefix(nameLimit - 1).trimmingCharacters(in: .whitespaces) + "\u{2026}"
      : name
    return Toast(text: "\u{201C}\(shown)\u{201D} \(added)", actionTitle: actionTitle, announcement: "\(name) \(added)")
  }
}
