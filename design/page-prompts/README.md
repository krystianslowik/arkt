# What a page asks for

The questions and sheets that a page can bring up and that Chromium would draw itself: saving a password, choosing a device,
signing in, a certificate, a passkey, paying, opening another app. For batches E3a and E3b of
[the engine connector plan](../../docs/plans/2026-11-07-engine-connector-design.md) (#265, #133, #632, #122, #114).

The look is [`design/look-2027`](../look-2027/README.md), groups 3 and 4. Prototype:
[`design/look-2027/prototype.html`](../look-2027/prototype.html), states `#prompt-*`, `#sheet-*` and `#settings-passwords`, each
also with `&dark`. Screens: [`screens/`](screens). All names, accounts and devices are made up; the code for the phone is a pattern
without content. The points marked with (1) are the designer's choice.

| Card: the page goes on | Sheet: the page waits |
|---|---|
| ![Save a password, light](screens/prompt-password-light.png) | ![Sign in, light](screens/sheet-login-light.png) |
| ![Save a password, dark](screens/prompt-password-dark.png) | ![Sign in, dark](screens/sheet-login-dark.png) |

## Two places, both decided before

| | Card | Sheet |
|---|---|---|
| For | what the page can go on without: permissions, saving a password, devices, a sign-in offer that comes by itself, a full disk | what the page waits for: signing in, a certificate, a passkey, paying, opening an app |
| Where | 12 from the page's top and leading edges, in the pane that asked (look-2027, group 4) | hangs from the page's top edge, 12 from its leading edge, the page dimmed (except "not responding"), as the page's own dialogs do today (#693) |
| Size | 320 wide, padding 16 | 420 wide, padding 20, lower corners 16 |
| In a narrow page | the page's width minus 24 | the same |
| Several at once | the queue of group 4 | one per tab, above the cards; a second one waits (1) |

- **The site comes first, always.** The top line names who asks, 12 medium in normal text. It wraps and is never cut, so the end of
  a long name can be read. Arkt writes this line; the page has no influence on it.
- **The port is shown** when it is not the usual one ("router.example:8443"), because another port is another site.
- **No host to show**: an extension's page is its name with "Extension" ("Clipper, Extension"), a local file is "A file on this Mac",
  anything else (a page made from data, a closed-off frame) is "This page". The line is never empty. (1)
- **A frame of another site** names both in the sheets: "tiles.example, on a page of fieldguide.example". The site that asks stands
  first. (1) Devices and permission questions show the name the engine gives. For devices that is the page's, not the frame's.
- **Text from the page** (a shop's item names, a sign-in service's name) never stands in the top line or on a button. Arkt's own
  sentence is around it where there is one. The message a server sends with an HTTP sign-in is not shown. (1)
- **It belongs to its tab.** In a tab that is not in front it waits until one goes there. Navigating away or closing the tab
  cancels it. While the page is in full screen, cards wait; a sheet ends full screen first, so that the address is in sight. (1)
- **The offer to save or update a password stays when the page changes**, because a sign-in is usually followed by a redirect. It
  still names the site where the password was typed, also when the page goes on to another site. Closing the tab ends it.
- **Input protection**: every button and every row is off for the first 0.5 s on screen, as in permission questions.
- **Escape** cancels when the card or sheet has the keyboard. The page gets the same answer as for a dismissal in Chromium.
- **Return** works only where there is a main button. Where a page could profit from a quick Return (paying, opening an app, a
  certificate, a device, an account offer, saving a password), there is no main button and no Return.
- **Focus**: a card never takes the keyboard. A sheet with fields takes it only in the tab and pane in front, and not while
  one types in the page, the sidebar, the command bar or the find bar. (1) For the first 0.5 s it drops all keys, Return included, so
  that nothing meant for another field lands in it.
- **Order of buttons**: as everywhere, the action last, Cancel left of it, anything else at the leading edge.

## Cards

| State | Top line | Title | Content | Buttons |
|---|---|---|---|---|
| `prompt-password` | the site | Save this password? | User name, Password | Never for This Site (leading), Save; close button |
| `prompt-password-update` | the site | Update the saved password? | User name with a menu when several are saved, New password | Update; close button |
| `prompt-device` | the site "wants to connect to" | A USB device | list | Cancel, Connect |
| `prompt-device-searching` | as above | A Bluetooth device | "Looking for devices..." | Cancel, Connect (off) |
| `prompt-device-blocked` | as above | A Bluetooth device | "macOS blocks Bluetooth for Arkt", how to allow it | Cancel, Open System Settings |
| `prompt-account` | the site | Sign in with accounts.example? | accounts, what is shared | Continue (off until one is chosen); close button |
| `prompt-macos` | "meet.example can't use your camera" | macOS blocks the camera for Arkt | Turn on Arkt under Camera in System Settings, then try again. | Not Now, Open System Settings |
| `prompt-disk` | the site | This Mac is almost full | This site keeps 3.8 GB on it. | Site Data...; close button |

**Permission questions** stay as they are in look-2027, group 4. Three things are added:

- **Permission element** (`<permission>`, `<geolocation>`): a click on it opens the same card, in the same place, not at the
  element and without the dim. Until the engine hook exists, Chromium's own view stays (#265).
- **macOS says no** (`prompt-macos`, #133): shown after Allow for camera, microphone and location, when macOS blocks Arkt. Once per
  tab and kind; after that the page info says it. Notifications are left out, because the engine cannot open the right pane of
  System Settings for them.
- **Pointer and keyboard lock** ask nothing at our Chromium version. The hint is in the design of #613.

**Saving a password** (#632)

![Update, dark](screens/prompt-password-update-dark.png)

- The user name can be edited. The password is dots only, always twelve, whatever its length, and has no button to show it. (1) Showing it
  is for the password page, where macOS asks first.
- Without a user name the field is empty with "No user name" in it. (1)
- The close button means "not now": the engine may ask again next time. "Never for This Site" is for good and can be undone on
  the password page.
- The card goes when it was answered, when the tab leaves the site, or when the engine ends it. No toast afterwards: the card
  going away is the answer. (1)
- When the tab changes, the engine may close the card and bring it back. A changed user name is then lost and the engine's stands
  there again. That is accepted: the user sees the name before saving. (1)
- In private windows the card does not come: Chromium never offers to save there.
- **Filling**: Chromium's own list under the field comes first; it is not drawn by Arkt.
- **Addresses and cards**: not asked, a recorded gap (#632). When they come, they take this card with other fields.

**Devices**

- USB, serial, HID and Bluetooth share this card; the title names the kind. Rows are 32 high, five at most, then the list scrolls. (1)
- Nothing is chosen at first, and Connect is off until a row is. New devices are added at the
  end, so that no row moves under the pointer.
- A device without a name shows "Unknown device" and its numbers. After a search without result: "No devices found" and Search
  Again in the list's place.
- Without Bluetooth nothing can be connected, so Open System Settings stands in the place of Connect, without Return. The card
  stays open and searches again when the engine says that Bluetooth is there. (1)
  - Bluetooth off: "Bluetooth is off". The button opens Bluetooth in System Settings.
  - macOS doesn't allow it (`prompt-device-blocked`): "macOS blocks Bluetooth for Arkt", below it "Turn on Arkt under Privacy &
    Security > Bluetooth in System Settings, then try again." The button opens that list.

![macOS blocks Bluetooth, light](screens/prompt-device-blocked-light.png)

**Almost full disk**: Site Data... opens the data sheet of this site (design of #651). Once per site and launch. (1)

## Sheets

| State | Top line | Title | Content | Buttons |
|---|---|---|---|---|
| `sheet-login` | the site | Sign in to continue | User name, Password | Cancel, **Sign In** |
| `sheet-open-app` | the site "wants to" | Open Field Notes | This link opens in another app on this Mac. Checkbox | Cancel, Open |
| `sheet-certificate` | the site "wants to know who you are" | Choose a certificate | list: name, issuer, end date | Show Certificate (leading), Cancel, Continue |
| `sheet-passkey` | the site | Sign in with a passkey | accounts; other ways | Cancel, **Continue** |
| `sheet-passkey-phone` | the site | Sign in with your phone | code to scan | Other Ways (leading), Cancel |
| `sheet-passkey-key` | the site | Use your security key | Connect the key and touch it. | Other Ways (leading), Cancel |
| `sheet-passkey-error` | the site | This key has no passkey for the site | Try another key, or sign in another way. | Other Ways (leading), Cancel, **Try Again** |
| `sheet-account` | the site | Sign in with accounts.example | accounts, what is shared | Cancel, **Continue** |
| `sheet-payment` | the site | Pay EUR 24.00 | how, where to, what for | Cancel, Pay |
| `sheet-hung` | the site | This page is not responding | Wait for it, or reload it. Text you typed on it would be lost. | Wait, Reload (red) |

**Bold** is the main button and the answer of Return.

**Signing in (HTTP)**

![Not a secure connection](screens/sheet-login-insecure-light.png)

- When the page itself asks, it is empty while the sheet is open, also when one came from another site: otherwise the old page
  would stand under a question of the new one. The address field already names the site that asks. When a picture or frame
  inside a loaded page asks, the page stays (`sheet-frame`).
- Cancel shows the error page that the server sends, not an empty page. For a picture or frame, the page just goes on.
- On a connection without encryption a red line says so. Sign In stays possible: routers and devices at home need it.
- A wrong password: the same sheet again, the user name kept, the password empty, with "That didn't work. Try again." in red
  above the fields. (1)
- For a proxy the top line is "The proxy proxy.example". (1)
- A saved password is filled in when the engine offers one.

**Opening another app** (#114)

![Open another app](screens/sheet-open-app-light.png)

- The app's name comes from macOS, not from the page. An app without a name does not open.
- The checkbox starts off. It counts for this site and this kind of link. On a page without encryption there is none
  (`sheet-open-app-http`), since the engine may not remember the answer there.
- What was allowed for good is listed in the page info and can be taken back there. (1)
- Cancel leaves the page as it was. After Open the sheet goes at once.

**Certificate**: the first row is not chosen beforehand, and Continue is off until one is. (1) Cancel goes on
without a certificate (read in Chromium's source). "Show Certificate" opens the system's view of it.

**Passkeys**

- When macOS shows its own sheet (Touch ID, iCloud Keychain), Arkt shows none behind it.
- With exactly one passkey on this Mac the sheet still comes, so that the site is named before Touch ID asks. (1)
- Creating one uses the same sheet: "Create a passkey", the account, the same ways.
- The code for the phone is dark on white in both appearances, 148 square with 14 of white around it, or phones cannot read it.
- Other errors: "The time ran out", "This key is already registered", each with a sentence on what to do next.

**Sign-in service (FedCM)**: the sheet is only for a sign-in the user started on the page. An offer that comes by itself is a card
(`prompt-account`), because the page does not wait for it and many sites send one on every visit: no dim, no keyboard, no main button, no
Return. In both, the sentence on what is shared stands before Continue and comes from the engine. A saved account for the site ("account
chooser", #632) uses the sheet without that sentence.

**The site's links**: when the site gives its privacy policy and terms, the engine's sentence is followed by "See this site's
privacy policy and terms of service." With one of them it names only that one, with none it is left out, and also when nothing new is
shared. They are the links of the site one signs in to, not of the service.

- Arkt writes this sentence and gets only the two addresses, https only. It has the color of the text around it, and the links are
  underlined. (1)
- A click opens the page in a new tab in front, private from a private window. The card or sheet waits in its own tab, with the
  chosen account, and starts its 0.5 s of protection again when one comes back. A click answers nothing. From Little Arkt the
  page opens in a main window, from a private one in a new private window. (1)
- With the keyboard the links come between the list and the buttons, and Return on a link opens it. VoiceOver reads "privacy
  policy, link" and "terms of service, link".

![An offer that comes by itself](screens/prompt-account-light.png)

**Paying**

![Paying](screens/sheet-payment-light.png)

- Only the rows the shop asks for. Change opens a menu with what is saved and "Add...", which turns the sheet into a small form
  with Cancel and Done. (1)
- Something missing: the row says "Choose..." and Pay is off.
- The amount is in the title and in the total, both from the same value. While the shop works out a new price, Pay is off.
- Whenever the price or a row changes, the 0.5 s of input protection start again, so that a click meant for the old amount does not
  pay the new one.
- Paying with a passkey (secure payment confirmation): the same sheet without delivery rows; after Pay macOS asks for Touch ID.

**Not responding**: comes when the engine reports it, goes by itself when the page answers again. Reload ends the page and loads
it again. (1) The page is not dimmed, so that one sees when it comes back. (1)

![Other tabs are affected](screens/sheet-hung-shared-light.png)

Other tabs can run in the same process and end with it. They are reloaded too. Then the text says "Text you typed on these pages
would be lost.", and a second sentence names the other tabs by title, three at most: "This also reloads: Release checklist,
Weekend recipes, Atlas of mosses and 2 more." A tab of a private window is never named there; it is "A private page".

![In a split view](screens/sheet-split-light.png)

A sheet taller than the page scrolls between its title and its buttons. While there is more below, the last 12 points of the
scrolling part fade out, as in the page info panel, so no line looks cut off.

## Settings

![Passwords in Settings](screens/settings-passwords-light.png)

One row in Privacy: "Saved passwords", "Opens the list in a tab. macOS asks before a password is shown.", Open. It opens Chromium's
password page, as decided in #632. A list of our own, for later, is drawn in [`design/passwords`](../passwords/README.md). The list of sites and user names itself is visible without being asked.

## Motion and VoiceOver

- Card: as in look-2027, group 4. Sheet and dim: as the page's dialogs today. Between the steps of a passkey the content
  crossfades in 0.12 s and the height follows in 0.16 s. Reduce Motion: opacity only, the height at once.
- Each is a dialog; its name is the top line and the title: "fieldguide.example. Save this password?" A card is announced
  without moving the focus; F6 goes into it. Lists read as a list with the chosen row. "Waiting for the key" and errors are announced.
- The password field never reads its length.
- Increase Contrast: 1 pt edge on card, sheet, fields and lists.

## Not drawn here

| What | Why |
|---|---|
| Choosing what to share (tab, window, screen) | needs its own design: Arkt's list or the system's picker |
| Bluetooth pairing codes | with Web Bluetooth, off until then |
| Card checks, account upsells, enterprise, web apps | switched off in the plan |
| Ask before HTTP | off until its hook is there (#846), then an ordinary sheet: Go Back as the main button, Continue left of it at the leading edge |
| Password leak warning | needs keys our build does not have |

## For the engine

Nothing here was tried in the engine. To check in a build:

- a sheet gets the asking site and, for a frame, the page's site as separate values;
- the password question of the pane that is not active reaches the right pane;
- the empty page behind an HTTP sign-in;
- Cancel in an HTTP sign-in shows the server's own error page;
- for a page that does not respond, ending it and loading it again in one step, and the list of tabs that share
  its process;
- whether a sign-in offer comes by itself or was started by the user, as a separate value;
- the list of apps allowed for good, with taking one back.
