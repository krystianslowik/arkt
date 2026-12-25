// Peek identifiers (#313). Kept beside `AXID.swift` while two open branches edit that file; no imports, like it.
extension AXID {
  /// The Peek over the content area (`PeekOverlayView`).
  public enum Peek {
    public static let card = "peek.card"
    /// The Toolbar strip at the top of the card (#347); its buttons and address keep their `AXID.Toolbar` names.
    public static let toolbar = "peek.toolbar"
    public static let close = "peek.close"
    public static let expand = "peek.expand"
    public static let split = "peek.split"
  }
}
