# Get your data back after an update

Use this when Arkt starts with an empty sidebar right after an update, and says that no backup could be used.

Your tabs and Archive from before the update are still on your Mac. Arkt never deletes this copy, and Clear Archive does
not change it.

The steps replace what is in Arkt now with the state from before the update. What you have added since then is not
merged; step 3 keeps it in a file of its own.

1. Install a version that can read the copy: a newer one whose release notes say that this is fixed, or the one you had
   before the update.
2. Quit Arkt normally. Open `~/Library/Application Support/Arkt` in Finder (Go > Go to Folder). If there is a file
   `Arkt.sqlite-journal`, open Arkt and quit it again. If the file is still there, stop and report a bug.
3. Move `Arkt.sqlite` to a safe place outside this folder.
4. Look into `Backups/BeforeUpdate/Kept`. Copy the newest file from there (the name holds the date and time in UTC) into
   the `Arkt` folder, and name it `Arkt.sqlite`. Copy it, do not move it.
5. If there is no `Kept` folder, copy the newest file whose name starts with `Arkt.sqlite.corrupt-` instead, and name it
   `Arkt.sqlite`. That works when the update could not read your sidebar and had not changed the file yet.
6. Open Arkt.

If the sidebar is empty again, nothing is lost: the copy is still in its folder. Report a bug at
<https://github.com/krystianslowik/arkt/issues>, and do not attach the file: it holds your tabs and Archive.

When everything is back, you can delete the file in `Kept` yourself. It still holds the Archive entries from before the
update, also after Clear Archive.
