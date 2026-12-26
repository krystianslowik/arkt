import Archive

/// Arkt's one way to compare text in a search (`SearchFold`, #1262), for the modules that import nothing of ArktCore.
/// What the user typed is folded the same way as what it is compared with.
public enum SearchText {
  /// A title or another name. Never a host or an address.
  public static func fold(_ name: String) -> String { SearchFold.name(name) }
  /// An address as stored, with an encoded host.
  public static func address(_ address: String) -> String { SearchFold.address(address) }
  /// A host as it is shown.
  public static func shownHost(_ host: String) -> String { SearchFold.shownHost(host) }
}
