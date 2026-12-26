import Archive

/// Arkt's one way to compare names in a search (`SearchFold`, #1262), for the modules that import nothing of ArktCore.
public enum SearchText {
  /// A title, a name or what the user typed, folded. Never a host or an address: they keep their letters.
  public static func fold(_ name: String) -> String { SearchFold.name(name) }
}
