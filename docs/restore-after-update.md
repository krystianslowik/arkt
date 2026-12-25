# Get your data back after an update

Use this when, right after an update, Arkt starts with an empty sidebar and says that no backup could be used, or
shows older tabs and says that it restored a backup.

If the new version could not read your data, your tabs and Archive from before the update are still on your Mac. Arkt
does not delete this copy, and Clear Archive does not change it.

The steps replace what is in Arkt now with the state from before the update. What you have added since then is not
merged; step 3 keeps it in a file of its own.

1. Install a version that can read the copy: a newer one whose release notes say that this is fixed, or the one you
   had before the update.
2. Quit Arkt normally. Open `~/Library/Application Support/Arkt` in Finder (Go > Go to Folder). If there is a file
   `Arkt.sqlite-journal`, open Arkt and quit it again. If the file is still there, stop and report a bug.
3. Look into `Backups/BeforeUpdate/Kept`. The newest file is the copy; its name holds the date and time in UTC. If
   there is no such folder, or the newest file is not from about the time you first opened the new version, stop and
   report a bug. Do not delete anything in the `Arkt` folder until the bug is answered. Otherwise move `Arkt.sqlite` to
   a safe place outside the `Arkt` folder.
4. Copy the newest file from `Kept` into the `Arkt` folder and name it `Arkt.sqlite`. Copy it, do not move it.
5. Open Arkt.

If your tabs are still missing, nothing is lost: the copy is still in its folder. Report a bug at
<https://github.com/krystianslowik/arkt/issues>, and do not attach the file: it holds your tabs and Archive.

When everything is back, you can delete the files in `Kept` yourself. They still hold the Archive entries from before
the update, also after Clear Archive.
