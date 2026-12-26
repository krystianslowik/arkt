# Saved passwords

A place to see, edit and delete saved passwords (#632). **For later:** the maintainer decided on 2026-12-25 that Settings
opens Chromium's password page first and that our own list can follow. Until it is built, the row is the one in
[`design/page-prompts`](../page-prompts/README.md) ("Open"). Saving and updating a password is drawn there too.

The look is [`design/look-2027`](../look-2027/README.md). Prototype:
[`design/look-2027/prototype.html`](../look-2027/prototype.html), states `#passwords-<state>[&dark]`. Screens:
`screens/passwords-<state>-<light|dark>.png`. Every name, site and password is made up. Nothing here is approved yet;
what was chosen while drawing is marked (1).

## Recommendation

**A page inside Settings > Privacy, locked as a whole.** (1)

- People look for passwords in Settings, and #632 asks for it there. The Library holds what one goes back to often and
  shows it at once; a locked section would be the odd one in it.
- A page of its own, not rows in the Privacy pane: a list can have hundreds of entries and needs a search. An entry opens
  in the list, as profiles and extensions do.
- The list is locked too, not only the passwords. Which sites someone uses, and under which name, is private as well.
  Chromium's page shows the list without asking.

## States

| State | What it shows |
|---|---|
| `row` | the row in Privacy once the list is built |
| `locked` | before macOS was asked, after Cancel, and when it locks again |
| `list` | unlocked |
| `search`, `no-results` | matches in the site and the user name |
| `entry` | one entry open, the password hidden |
| `shown` | the password after a click on the eye |
| `edit` | user name and password as fields |
| `delete` | the question before one is deleted |
| `empty` | nothing saved |
| `private` | the list while a private window is open |
| `unreadable` | macOS refuses the key |
| `long` | 1,284 passwords, long names, several names for one site, more than one profile |

## Behavior

- **Unlock.** Show... opens the page and macOS asks at once, for Touch ID or the login password. Cancel leaves the locked page
  with Unlock.... (1) The question is the system's own; Arkt never sees the login password. A Mac without a login password
  cannot unlock it: the sentence then says "Set a login password for this Mac to see them." (1)
- **Lock again** when Settings closes, the Mac sleeps or its screen locks, and after 5 minutes without a key or a click in the
  page. (1) An open entry closes and typed changes are dropped.
- **Locked means not there.** No count, no search, no names in the window, for VoiceOver or in the row. The names are not read
  from the engine before the unlock.
- **List**: by site, then by user name. Rows 44, site 13 medium, user name 12. Long sites lose their middle, long user names their
  end. The count stands below.
- **An entry** has the user name, the password as 12 dots whatever its length, and when it was last used. The eye shows the
  password until the entry closes. One entry is open at a time.
- **Copy** marks a password as confidential on the clipboard, so that clipboard managers can leave it out, and removes it after
  60 seconds if it is still there. (1)
- **Edit** shows the password, because it is being typed. Save is the main button. Escape is Cancel. "This changes what Arkt fills
  in, not the password on the site." An empty password cannot be saved.
- **Delete Password...** asks, has no Return, and cannot be undone.
- **Private windows** never save new passwords. Whether they fill in saved ones is to be checked. The line stands below the list only while such a window is
  open. (1) Settings itself is the same for every window.
- **Profiles**: each has its own passwords. With two or more, a picker beside the search chooses one; with one profile there is none.
- **Empty** needs no unlock. It offers the import, as a normal button.

Motion: an entry opens as a profile does. Locked and unlocked crossfade in 0.15 s, also with Reduce Motion.

VoiceOver: the dots read "Password, hidden". A shown password is read only when one goes to it, never announced. The two icon
buttons are "Show password" and "Copy password".

## Not drawn

Adding a password by hand, export, notes, passkeys, checking for leaked passwords, and the list that opens under a sign-in field.

## To check in an engine build

- reading, changing and deleting saved entries from the app, for one profile, without Chromium's page;
- whether they are left unread until the unlock;
- that a change here and one from the save card do not overwrite each other;
- whether filling works in a private window. Not tried, so the drawing says nothing about it.
