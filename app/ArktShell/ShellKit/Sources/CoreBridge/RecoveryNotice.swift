import ShellUI

/// What launch recovery did, as far as the user needs to know (decision 4: recovery is never silent). CoreBridge
/// cannot see `Persistence.OpenOutcome`; the app maps it in one switch. Texts carry no file names or paths, and fit the
/// three lines of a persistent toast.
///
/// `copyFailed`: in the same start, data was converted to a newer format without a copy from before (#126).
public enum RecoveryNotice: Hashable, Sendable, CaseIterable {
  /// A backup was restored. `liveFileWasDamaged` is false when the live file was missing.
  case restoredFromBackup(liveFileWasDamaged: Bool, copyFailed: Bool = false)
  /// No backup was usable; Arkt started empty. `liveFileWasDamaged` is false when the live file was missing.
  case recreatedEmpty(liveFileWasDamaged: Bool, copyFailed: Bool = false)
  /// The data opened normally, and was converted without a copy from before.
  case updatedWithoutCopy

  public static let allCases: [RecoveryNotice] = [true, false].flatMap { wasDamaged in
    [false, true].flatMap { copyFailed in
      [.restoredFromBackup(liveFileWasDamaged: wasDamaged, copyFailed: copyFailed),
       .recreatedEmpty(liveFileWasDamaged: wasDamaged, copyFailed: copyFailed)]
    }
  } + [.updatedWithoutCopy]

  public static let showFilesTitle = "Show Files"

  /// A persistent toast with a "Show Files" action that reveals Arkt's data folder.
  public var toast: Toast {
    Toast(text: text, kind: .persistent, actionTitle: Self.showFilesTitle)
  }

  private var text: String {
    switch self {
    case .restoredFromBackup(liveFileWasDamaged: true, copyFailed: false):
      "Arkt couldn't read its saved sidebar and restored it from a backup. Recent changes may be missing."
    case .restoredFromBackup(liveFileWasDamaged: false, copyFailed: false):
      "Arkt's saved sidebar was missing and was restored from a backup."
    case .restoredFromBackup(liveFileWasDamaged: true, copyFailed: true):
      """
      Arkt restored a backup, so recent changes may be missing. It couldn't keep a copy of the old version. \
      Check your free disk space.
      """
    case .restoredFromBackup(liveFileWasDamaged: false, copyFailed: true):
      """
      Arkt restored its missing sidebar from a backup but couldn't keep a copy of the old version. \
      Check your free disk space.
      """
    case .recreatedEmpty(liveFileWasDamaged: true, copyFailed: false):
      "Arkt couldn't read its saved sidebar and no backup could be used. The damaged file was kept aside."
    case .recreatedEmpty(liveFileWasDamaged: false, copyFailed: false):
      "Arkt's saved sidebar was missing and no backup could be used. The backups were kept."
    case .recreatedEmpty(liveFileWasDamaged: true, copyFailed: true):
      """
      Arkt couldn't read its saved sidebar or a backup, and couldn't keep a copy of the old version. \
      The damaged file was kept aside.
      """
    case .recreatedEmpty(liveFileWasDamaged: false, copyFailed: true):
      """
      Arkt couldn't read its saved sidebar or a backup, and couldn't keep a copy of the old version. \
      The backups were kept.
      """
    case .updatedWithoutCopy:
      "Arkt updated your data but couldn't keep a copy of the old version. Check that your disk has free space."
    }
  }
}
