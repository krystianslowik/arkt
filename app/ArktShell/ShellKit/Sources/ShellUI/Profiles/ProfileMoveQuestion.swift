/// The question before tabs move to a Space with another profile (#101, #611; design/profiles/README.md, "Words"). A
/// page cannot change its profile, so it opens again there. Asked every time, without "Don't ask again".
struct ProfileMoveQuestion: Equatable {
  /// How many tabs change their profile.
  var tabs: Int
  /// The Space they go to; "Favorites" for its profile's.
  var destination: String
  var profile: String
  /// One of the tabs has an open page: only then is there text to lose.
  var hasOpenPage: Bool

  var title: String { tabs == 1 ? "Move this tab to \(destination)?" : "Move \(tabs) tabs to \(destination)?" }

  var text: String {
    let uses = "\(destination) \(destination == Self.favorites ? "use" : "uses") the \(profile) profile."
    return switch (tabs == 1, hasOpenPage) {
    case (true, true):
      "\(uses) The page reloads there, with the \(profile) profile's sign-ins and cookies. "
        + "Text you typed in it is lost. Back and forward start again."
    case (true, false): "\(uses) The page opens there with the \(profile) profile's sign-ins and cookies."
    case (false, true):
      "\(uses) The pages reload there, with that profile's sign-ins and cookies. Text you typed in them is lost. "
        + "Back and forward start again."
    case (false, false): "\(uses) The pages open there with that profile's sign-ins and cookies."
    }
  }

  var content: DialogContent {
    DialogContent(title: title, paragraphs: [.init(text)], primaryTitle: "Move", cancelTitle: "Cancel")
  }

  static let favorites = "Favorites"
}

/// The question before a Space gets another profile (#611). Its Favorites stay with the old one.
struct SpaceProfileQuestion: Equatable {
  var space: String
  var profile: String
  /// How many tabs the Space has, open or not.
  var tabs: Int
  /// One of them has an open page: only then is there text to lose.
  var hasOpenPage: Bool
  /// The old profile's name, when this is its last Space and a Favorite of it has an open page, which closes.
  var closesFavoritesOf: String?

  var title: String { "Use the \(profile) profile in \(space)?" }

  var text: String {
    var parts: [String] = []
    if hasOpenPage {
      parts.append("Its pages reload with the \(profile) profile's sign-ins and cookies. "
        + "Text you typed in them is lost. Back and forward start again.")
    } else if tabs > 0 {
      parts.append("Its tabs open with the \(profile) profile's sign-ins and cookies.")
    }
    parts.append("\(space) then shows the \(profile) profile's Favorites.")
    if let closesFavoritesOf {
      parts.append("Open pages of the \(closesFavoritesOf) profile's Favorites close, "
        + "and text you typed in them is lost.")
    }
    return parts.joined(separator: " ")
  }

  var content: DialogContent {
    DialogContent(title: title, paragraphs: [.init(text)], primaryTitle: "Use Profile", cancelTitle: "Cancel")
  }
}
