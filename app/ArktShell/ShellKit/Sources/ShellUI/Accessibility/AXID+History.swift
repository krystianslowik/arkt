extension AXID {
  /// The Library's History (#631).
  public enum History {
    public static let table = "history.table"
    /// A day's heading in the table. Label: "Today, 25 December".
    public static let day = "history.day"
    /// "Delete Day..." on a day's heading. Label: "Delete Today".
    public static let deleteDay = "history.deleteDay"
    /// Label: "<title>, <host>, <time>".
    public static let row = "history.row"
    /// Open on the selected row.
    public static let open = "history.open"
    public static let search = "history.search"
    /// The Show pop-up. Label: "Show"; value: "All history".
    public static let source = "history.source"
    /// The profile picker beside the search field. Label: "Profile: Work".
    public static let profile = "history.profile"
    /// "3 results", beside the pop-up.
    public static let results = "history.results"
    public static let clearData = "history.clearData"
    /// "12,486 visits", or "3 of 12,486 selected".
    public static let footer = "history.footer"
    public static let tryAgain = "history.tryAgain"
    /// The sheet's Delete Day button.
    public static let deleteDayConfirm = "history.deleteDayConfirm"
  }
}
