# Profiles

Settings > Spaces and Profiles with its profiles, and the questions that profiles bring (#611). A profile is one set of
Favorites, history, cookies, passwords and extensions. Every Space uses exactly one; a profile can serve several Spaces
(BH-034, BH-178).

The look is [`design/look-2027`](../look-2027/README.md); the pane around it is
[`docs/design/settings.md`](../../docs/design/settings.md). Prototype:
[`design/look-2027/prototype.html`](../look-2027/prototype.html), states `#profiles-<state>[&dark]`. Screens:
`screens/<state>-<light|dark>.png`, 2x. All names are invented.

**Hidden until it is true.** The engine has one profile today, so all Spaces share their sign-ins and cookies.
Everything here is built and tested, but Settings keeps "Coming later: profiles" and shows none of these rows until
every Space really opens in its own profile (#610, #101). None of the questions appears before that either, also not
outside Settings. This is the rule "only rows that work" of the 2027 look. Until then the pane is `settings-spaces`
there.

## Picked

The maintainer picked these on 2026-12-25, each from two versions:

- The details of a profile open in the list, as for extensions, not on a page of their own.
- A profile that a Space uses cannot be deleted (BH-178). Arkt does not move its Spaces to Default by itself.
- Moving a tab to a Space with another profile always asks, without "Don't ask again", because the page reloads and
  typed text is lost. The Little Arkt sheet keeps its checkbox: opening a page in a Space is what that window is for, so
  it is asked far more often.

## States

| State | What it shows |
|---|---|
| `pane` | three Spaces, three profiles, each Space with its picker |
| `one` | only Default: no pickers, and "Archive Today tabs after" stays in Archive |
| `detail` | a profile in use, open |
| `unused` | a profile that no Space uses, open: it can be deleted |
| `default` | Default, open |
| `new`, `name-taken` | naming a new profile; a name that exists |
| `twelve` | twelve profiles at the window's largest height on a 1280 x 800 screen, scrolled to the end |
| `long` | long names, a profile with four Spaces |
| `delete` | before a profile is deleted |
| `move`, `move-many` | a tab, or twelve, go to a Space with another profile |
| `archive` | the archive time: only this profile, or all |
| `space` | a Space gets another profile |

## What a profile is in the app

- **A profile has a fixed id; the name is only a label**, for Default too. Spaces, Favorites, archive times and the
  Archive refer to the id. So a new name loses nothing, and a new profile called "Old client" gets nothing from a
  deleted one with that name.
- **A normal window shows the Spaces of all profiles**, in the order of the sidebar, and so does "Move To". The Favorites above them
  change with the Space. Today a window lists only the Spaces of its own profile; built on that, a Space with a new
  profile would vanish from its window. With one profile nothing changes.

## The pane

Order: Spaces, Archive, Profiles, then the "Coming later" line. The window's title is "Spaces and Profiles", the tab's
label "Spaces".

| Part | With one profile | With two or more |
|---|---|---|
| Space row | swatch 24, name, counts | the same, and a picker with all profiles |
| Archive | Archive Today tabs after, Archive Little Arkt windows after | Archive Little Arkt windows after; the other row is in each profile |
| Profiles | Default, New Profile | all, New Profile last |

- Profiles are listed with Default first, then in the order they were made. The picker's menu has the same order.
- A row's second line is "Used by Personal and Reading". From six Spaces on it names five "and 3 more". Without a Space:
  "Not used by a Space".
- A picker is at most 208 wide; a longer name ends in "...". The full name is in its tooltip and for VoiceOver.

**Monogram**: 24 square, corner 6, the first letter in white 12 bold. Its color belongs to the profile and stays when
the name changes. A new profile takes the color used least, the first in this list on a tie. White has at least 5.2:1 on
each, light and dark alike:

`#5F6E50` `#4A6A98` `#85607A` `#5A6B7C` `#8A6638` `#8C5A50` `#3F7272` `#6A62A0`

Today the app takes one of five colors from the name, and four of them are below 4.5:1.

## An open profile

The row grows into one block, as an extension's does ([`design/extension-details`](../extension-details/README.md)). One
is open at a time; it opens and closes at once, without motion. A click on the row, except on the name field, closes it.

| Part | Value |
|---|---|
| Block | fill step 0, corner 8 (12 of the group minus 4), 4 from the group's edge |
| First line | 44 high; monogram, then the name as a field: 28 high, corner 8, 320 wide, also for a new profile. The line "Used by ..." is not repeated |
| Lines below | 36 high, from the name's edge; label 176 wide in `secondaryText`, 12, then the value |
| Spaces | each with its swatch at 16 and its name, at most 240 wide, 16 apart; they wrap. "None" without a Space. Not controls: a Space changes its profile in its own row |
| Archive Today tabs after | picker with the seven times |
| Delete Profile... | quiet red button, its text at the name's edge. Off at 42 % while something uses the profile, with the reason beside it: see the list below |

- **When Delete is off**: while anything still uses the profile, so that nothing open is lost. One reason at a time, in
  this order:
  - a Space: "Used by Work. Give that Space another profile first." or "Used by 4 Spaces. Give them another profile first."
  - a Little Arkt window: "Open in a Little Arkt window. Close it first."
  - a running download: "A download is still running. Wait for it or cancel it first."

  Delete Profile in the question checks all three again, as a window or download can start meanwhile. If one did, nothing is
  deleted, the question closes and the reason stands beside the button.
- **Default** has no delete button but the line "The default profile can't be deleted. New Spaces start with it." It can
  be renamed.
- **Name**: Return, or leaving the field, saves it; Escape puts the old one back. Spaces at the ends are cut. An empty
  name or one that exists, ignoring case, is not saved: the reason stands below the field in `destructiveText`, and
  leaving the field puts the old name back. Closing the row, the pane or the window is leaving the field. There is no
  longest name; it is cut only where it is shown.

## New Profile

A click on New Profile opens a block in its place with "New Profile" in the field, selected ("New Profile 2" when that
exists). Nothing is made before **Create** or Return. Cancel or Escape removes the block, and so does closing the window
or opening another profile. With an empty or taken name Create is off. The new profile stands closed in the list, and
the focus is on its row. It starts with the archive time Default has at that moment, and with no Favorites.

## The questions

Dialogs of the 2027 look: Cancel, then the action at the right. While a question is open nothing has changed yet, and
Escape or Cancel leaves everything as it was. The text speaks of reloading and of lost text only when at least one of the
pages is open. Names stand in the title and text, where they wrap, never on a button.

### A tab moves to a Space with another profile (`move`, BH-042)

Asked for every way a user moves a tab to a Space: a drag, "Move To", the Library. Not asked when a move is undone: the
page reloads once more. A page that asks before it closes does so then too; when the user stays on it, or it waits for an
answer already, nothing moves and the move can still be undone. Not asked either when an item comes
back from the Archive, also when its Space is gone and it goes to another one: it has no open page. The tab stays where
it is until the answer. Several tabs, a split or a folder with tabs are one question, with the number of tabs. An empty
folder does not ask. A tab without an open page asks too, because it will open with other sign-ins.

### A Space gets another profile (`space`)

Asked when the Space has any tab, pinned or in Today, open or not, for the same reason as above; an empty Space changes
at once, except in the case below. The picker already shows the new profile; Cancel puts the old one back. Favorites do
not move: the Space shows those of its new profile (BH-045).

**From the menu of a Space** (its name, its dot, its column on the Spaces board): Profile, below Rename, opens a list of
the profiles with a mark at the Space's own. It is there only with more than one profile. The question is the same one,
on the window with the menu, for the board that of the Library. When the change fails, a message there says why.

**Questions in several windows.** Each window has its own, and it waits for its own answer. When a change elsewhere makes
one untrue, it closes: with a message when its Space keeps the profile, without one when the Space already has another.

**The last Space of a profile.** Without a Space nothing shows the profile's Favorites, so their open pages close. When
one is open, the question is asked even for an empty Space, and its text ends with "Open pages of the Default profile's
Favorites close, and text you typed in them is lost." (the old profile's name). Deleting the last Space of a profile
closes them too, and the question before deleting a Space gets the same sentence. The Favorites themselves stay with the
profile.

### Archive time (`archive`, BH-083)

Asked when the time changes and at least one other profile has another time than the new one. **Only This Profile** is
the action and has Return, so that a mistake changes the least. All Profiles sets every profile, Default too. "Only"
means only: a change to Default does not reach other profiles, also not those that never had a time of their own: before
it changes, the time each of them has now is written down for it. Nothing is archived sooner because of a profile the
user did not change.

### Deleting (`delete`)

Red action without Return, Cancel has the focus. The profile's Favorites go to the Archive; restored, they go to the end
of Default's, also when Default already has 12, as a restore does today. A folder counts as one. Without Favorites that
sentence is left out. The profile's archive time goes too, and websites that Little Arkt remembered for it (BH-135) use
Default again.

## Extensions and sites of a profile (#610)

Proposed; nothing of it shows with one profile, or while the engine offers only Default.

- **Settings > Extensions, Extension Shortcuts and Sites** have a "Profile" row with a pop-up (as wide as a Space's
  picker, at most 208 pt) over what it changes. One choice for the three: it starts at the profile of the Space in front
  each time Settings opens and stays until it closes. Manage Extension... opens on the window's profile. The default
  permissions above the list of sites are for all profiles, so they stay over the row.
- A profile that is not open yet opens when it is chosen; one that is deleted gives way to Default. One that does not
  open says so, with **Try Again** below; the keyboard then moves to the pop-up, and VoiceOver hears how it ended.
- **Saved passwords** open in the profile of the Space in front of the window used last, and the row names it.
- **Little Arkt in the Archive**: a page keeps its profile. Restored, it goes to the current Space when that has the
  profile, else to the first one that has. A page of a deleted profile, and one from before profiles, is Default's;
  without a Space of its profile it goes to the current one.
- **The rows of a deleted Space in the Archive** follow the same rule, also after a restart, except that Undo leaves
  them in the Archive when no Space has their profile. A row archived before Arkt kept profiles does not say which it
  had: once Arkt has been restarted after its Space was deleted, it goes to the current Space.
- **A window the engine asks for** in a profile that is not open does not open, instead of opening in Default.
  The window used last says "The Work profile didn't open", once for several at once and never in a private window.
- **An extension's own pages.** Options and the Web Store's report page open in a Space of the profile, which comes to
  the front first, also when it is empty. While no Space has the profile, both are off and say so.
- The Web Store and the page to review permissions open in a Space of the chosen profile. Without such a Space the
  button is off, and its row says why.
- **The sidebar's extensions menu and the command bar** show those of the Space in front.
- **Install message**: in the window used last that shows the profile, else in the window used last, which then names it.
- **At launch** the profile of every Space opens in the background.

## Words

The notes below say what Spaces and profiles are (picked 2026-12-28, with the onboarding step in
[`docs/design/onboarding.md`](../../docs/design/onboarding.md) 6.3b). The app as drawn:
[one profile](screens/notes-one-light.png) ([dark](screens/notes-one-dark.png)) and
[New Profile](screens/notes-new-light.png) ([dark](screens/notes-new-dark.png)). The older screens beside them show
the earlier sentences.

| Place | Text |
|---|---|
| Heading in a Space's Profile submenu | Websites see you as |
| Note under Spaces, engine without profiles | A Space is a set of tabs. All your Spaces share your sign-ins. Change a Space's name, icon and theme from its header in the sidebar. |
| Note under Spaces | Spaces with the same profile share sign-ins. Change a Space's name, icon and theme from its header in the sidebar. |
| Same, one profile | A Space is a set of tabs. Yours all use one profile. Change a Space's name, icon and theme from its header in the sidebar. |
| Same, one profile and one Space | A Space is a set of tabs. Yours uses one profile. Change a Space's name, icon and theme from its header in the sidebar. |
| Note under Profiles | A profile is who you are to websites: sign-ins, history, extensions and Favorites. |
| Same, one profile | The same, then: One is enough, unless you have a second account. |
| Under the name of a new profile | For a second account, such as work mail. It starts empty: no sign-ins, extensions or Favorites. |
| Name taken | Another profile is called “Work”. |
| Name empty | A profile needs a name. |
| Move, one tab | **Move this tab to Personal?** Personal uses the Default profile. The page reloads there, with the Default profile's sign-ins and cookies. Text you typed in it is lost. Back and forward start again. Cancel, **Move** |
| Move, several | **Move 12 tabs to Personal?** Personal uses the Default profile. The pages reload there, with that profile's sign-ins and cookies. Text you typed in them is lost. Back and forward start again. Cancel, **Move** |
| Space | **Use the Work profile in Reading?** Its pages reload with the Work profile's sign-ins and cookies. Text you typed in them is lost. Back and forward start again. Reading then shows the Work profile's Favorites. Cancel, **Use Profile** |
| Same, no page open | Its tabs open with the Work profile's sign-ins and cookies. Reading then shows the Work profile's Favorites. |
| Added, last Space of a profile with an open Favorite | Open pages of the Default profile's Favorites close, and text you typed in them is lost. |
| Move, no page open | **Move this tab to Personal?** Personal uses the Default profile. The page opens there with the Default profile's sign-ins and cookies. (Several: "The pages open there with that profile's ...") Cancel, **Move** |
| Chosen profile opens | Opening the Work profile... |
| It does not open | The Work profile didn’t open. **Try Again** |
| Saved passwords | Opens the Work profile’s list in a tab. macOS asks before a password is shown. |
| No Space has it, Extensions | No Space uses the Work profile yet. |
| Extension added, no window shows the profile | “Notes” added in Work |
| App shortcut that an extension of another profile has | ... is already used by Open Mail (Mail) in Work. |
| Import, before it starts | What you import goes into the Default profile. |
| Incognito window without a page | Open a page and it shows up here. Incognito windows use the Default profile. |
| Archive time | **Use 24 hours for every profile?** You changed it for Work. All Profiles changes the other 2 as well. All Profiles, Cancel, **Only This Profile** |
| Same, with Never | **Turn off archiving for every profile?** |
| Same, one other profile | You changed it for Work. All Profiles changes the other one as well. |
| Delete | **Delete the profile "Old client"?** Its history, cookies, passwords and extensions are removed from this Mac. This cannot be undone. New paragraph: Its 4 Favorites move to the Archive. (One: "Its Favorite moves to the Archive.") Cancel, **Delete Profile** |

## Keyboard and VoiceOver

- Tab goes through a Space's picker, the profile rows and New Profile. In an open profile: the row, name, archive time,
  Delete Profile. Space opens and closes a row.
- A row reads "Work, profile, used by Work, collapsed"; its block is the group "Work details". The monogram is not read.
- A picker reads "Profile for Reading, Default". The delete button, while off, has its reason as help.
- A name that cannot be used is announced when Return is pressed. After a question the focus returns to the control that
  asked; after a deletion it goes to the next profile, or to New Profile.
- Increase Contrast: the block and the name field get the 1 pt `increasedContrastEdge`.

## Not here

- The question before a page from Little Arkt opens in another profile: `docs/design/little-arkt.md` (BH-135, BH-136).
- Choosing the profile from a Space's header in the sidebar (BH-038).
- Choosing a profile for an import or an Incognito window: both use Default until they can do more, and say so.
