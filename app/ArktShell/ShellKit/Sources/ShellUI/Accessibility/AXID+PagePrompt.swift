extension AXID {
  /// What a page asks for (`PagePromptView`), as a sheet or a card. Its buttons are the dialog's (`AXID.Dialog`).
  public enum PagePrompt {
    /// Label: who asks and the title.
    public static let root = "pagePrompt"
    public static let userName = "pagePrompt.userName"
    public static let password = "pagePrompt.password"
    public static let list = "pagePrompt.list"
    public static let leading = "pagePrompt.leading"
    public static let close = "pagePrompt.close"
    public static func row(_ index: Int) -> String { "pagePrompt.row.\(index)" }
  }
}
