extension AXID {
  /// Capture (#646): the dimmed page, its frame, the dock and the full page panel.
  public enum Capture {
    public static let root = "capture.root"
    /// The selected area. Value: "400 by 190 points".
    public static let area = "capture.area"
    public static let dock = "capture.dock"
    public static let fullPage = "capture.dock.fullPage"
    public static let cancel = "capture.dock.cancel"
    public static let capture = "capture.dock.capture"
    public static let panel = "capture.fullPage.panel"
    public static let progress = "capture.fullPage.progress"
    public static let stop = "capture.fullPage.stop"
  }
}
