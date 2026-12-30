import CoreBridge
import ShellUI
import Testing

struct RecoveryNoticeTests {
  static let allCases = RecoveryNotice.allCases

  @Test func restoredFromBackupIsPersistentWithShowFiles() {
    let toast = RecoveryNotice.restoredFromBackup(liveFileWasDamaged: true).toast
    #expect(toast.isPersistent && toast.actionTitle == "Show Files")
    #expect(
      toast.text
        == "Arkt couldn't read its saved sidebar and restored it from a backup. Recent changes may be missing.")
  }

  @Test func restoredWhenLiveFileMissing() {
    let toast = RecoveryNotice.restoredFromBackup(liveFileWasDamaged: false).toast
    #expect(toast.text == "Arkt's saved sidebar was missing and was restored from a backup.")
  }

  @Test func recreatedEmpty() {
    let toast = RecoveryNotice.recreatedEmpty(liveFileWasDamaged: true).toast
    #expect(
      toast.text
        == "Arkt couldn't read its saved sidebar and no backup could be used. The damaged file was kept aside.")
  }

  @Test func recreatedEmptyWhenLiveFileMissing() {
    let toast = RecoveryNotice.recreatedEmpty(liveFileWasDamaged: false).toast
    #expect(toast.text == "Arkt's saved sidebar was missing and no backup could be used. The backups were kept.")
  }

  /// #126: the data was converted, and the copy from before that failed.
  @Test func updatedWithoutACopy() {
    #expect(
      RecoveryNotice.updatedWithoutCopy.toast.text
        == "Arkt updated your data but couldn't keep a copy of the old version. Check that your disk has free space.")
  }

  /// Both in one start: one toast says both.
  @Test func recoveredWithoutACopy() {
    #expect(
      RecoveryNotice.restoredFromBackup(liveFileWasDamaged: true, copyFailed: true).toast.text
        == "Arkt restored a backup, so recent changes may be missing. It couldn't keep a copy of the old version. "
        + "Check your free disk space.")
    #expect(
      RecoveryNotice.restoredFromBackup(liveFileWasDamaged: false, copyFailed: true).toast.text
        == "Arkt restored its missing sidebar from a backup but couldn't keep a copy of the old version. "
        + "Check your free disk space.")
    for wasDamaged in [true, false] {
      #expect(
        RecoveryNotice.recreatedEmpty(liveFileWasDamaged: wasDamaged, copyFailed: true).toast.text
          == "Arkt couldn't read its saved sidebar or a backup, and couldn't keep a copy of the old version. "
          + (wasDamaged ? "The damaged file was kept aside." : "The backups were kept."))
    }
  }

  @Test func everyCaseHasItsOwnText() {
    #expect(Set(Self.allCases.map(\.toast.text)).count == 9)
  }

  @Test func everyNoticeIsPersistentWithShowFiles() {
    for notice in Self.allCases {
      #expect(notice.toast.isPersistent)
      #expect(notice.toast.actionTitle == "Show Files")
    }
  }

  @Test func noFileNamesOrPathsInText() {
    for notice in Self.allCases {
      #expect(!notice.toast.text.contains("/"))
      #expect(!notice.toast.text.contains(".sqlite"))
      #expect(!notice.toast.text.contains(/\bArc\b/))
    }
  }
}
