extension AXID {
  /// The previews of pinned sites and Favorites (#650, BH-030).
  public enum SitePreview {
    /// The card, labelled "Mail preview" or "Calendar preview"; absent while closed.
    public static let card = "sitePreview"
    /// The header, a button that opens the tab.
    public static let header = "sitePreview.header"
    /// One mail or event, a button. Selected: the highlighted row.
    public static let row = "sitePreview.row"
  }
}
