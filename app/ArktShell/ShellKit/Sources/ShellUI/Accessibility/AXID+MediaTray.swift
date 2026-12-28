// The media tray (#117). Kept beside `AXID.swift` like the other late groups; no imports, like it.
extension AXID {
  public enum MediaTray {
    /// The group "Media" above the sidebar's bottom bar, there while a page out of sight plays or records.
    public static let root = "sidebar.mediaTray"
    /// A page's row; its label is the page title.
    public static let row = "sidebar.mediaTray.row"
    /// "3 more" or "Show Less".
    public static let more = "sidebar.mediaTray.more"
  }
}
