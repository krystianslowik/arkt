// Clear browsing data sheet identifiers (#637). Kept beside `AXID.swift`; no imports, like it.
extension AXID {
  /// The Clear browsing data sheet (`ClearBrowsingDataSheet`).
  public enum ClearBrowsingData {
    public static let sheet = "clearBrowsingData.sheet"
    public static let range = "clearBrowsingData.range"
    /// A kind's checkbox, by its `ClearableData` name.
    public static func kind(_ name: String) -> String { "clearBrowsingData.kind.\(name)" }
    /// What Clear Data removes, or what could not be removed.
    public static let summary = "clearBrowsingData.summary"
    /// "Clearing..." while it clears.
    public static let progress = "clearBrowsingData.progress"
    public static let cancel = "clearBrowsingData.cancel"
    public static let clear = "clearBrowsingData.clear"
  }
}
