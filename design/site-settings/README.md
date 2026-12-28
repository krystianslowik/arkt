# Sites in Settings

What each site may do, in one list: see it, change it, reset it, without opening the site
([#133](https://github.com/krystianslowik/arkt/issues/133), [#629](https://github.com/krystianslowik/arkt/issues/629)).

**Proposal: A is drawn, not picked yet.** The maintainer has decided neither between A and B nor on the details. Choices of the
designer are marked (1).

- **A, recommended: a tab of its own**, "Sites", between Privacy and Advanced. The list can get long, and here it has its own
  place.
- **B: a part of Privacy and Security** (`sites-privacy`). One tab less, but the list stands below everything else there.

The look is [`look-2027`](../look-2027/README.md). Prototype: [`look-2027/prototype.html`](../look-2027/prototype.html), states
`#<state>[&dark]`. Screens: `screens/<state>-<light|dark>.png`. All sites are invented.

## Two groups

1. **When a site has no setting of its own**: Location, Camera, Microphone and Notifications (Ask), Pop-ups and redirects
   (Block), each with a pop-up button. The group comes with [#616](https://github.com/krystianslowik/arkt/issues/616), because
   it needs the engine settings from there. Until then it is left out, not shown disabled.
2. **Sites with their own settings**: a filter by permission, a search, and one row for each site, in alphabetical order of the
   names without "http://".

The tab stays hidden until the engine can change a site that is not open in a tab.

## A site

- **Closed**: letter or icon, name, and one line that says what differs: "Camera and microphone allowed, location blocked".
- **Open**: a click opens the row in place. It shows only the permissions the site has a setting for, each with Allow, Ask and
  Block. A choice applies at once. A permission put back to its default stays in the open row until the row closes, so it can be
  taken back.
- **The name** is the address without "https://". "http://" and a port are always shown, because each is a site of its own:
  "localhost:3000", "http://printer.example:8080". When two sites in the list have the same host, both show how they start:
  "http://localhost:3000" and "https://localhost:8080".
- **A long name** loses its start when closed, because the end says whose site it is, and the port stays with it. Only whole
  labels go, so that "...google.com" never stands for "not-google.com". "http://" stays before the dots:
  "http://...nobody-moved.to-https.tram.example:8443" (`sites`). The open row shows all of it, on more lines if needed
  (`sites-long`). VoiceOver always reads the whole name.
- **Auto Picture in Picture** comes after the permissions, only for a site where it differs from the default.
- **Permissions without a row of their own** (`sites-other`): the closed row says "Other permissions". The open one has a line
  "Other permissions" with "This site has permissions that Arkt can't show here yet. Reset Site removes them."
- **The last line of an open site**, below the button: "Open pages may need a reload."
- **No row for cookies and site data** until the engine can clear one site.

### Location blocked for a week

Chromium blocks a question for a week after it was ignored several times. The user did not choose that, so it is not shown as
Block.

| Where | Text |
|---|---|
| closed row | "Location blocked for a week" |
| below Location in the open row | "Blocked for a week after several unanswered questions" |
| pop-up button | "Paused"; in its menu none of Allow, Ask and Block has a check mark |

## Reset Site...

The only button in an open row. It has the name and the question of the site panel
([#651](https://github.com/krystianslowik/arkt/issues/651)), as a sheet on the Settings window: "Reset settings for
fieldguide.example?", "Permissions go back to their defaults. Cookies and site data stay." The focus starts on Cancel, and
Return resets nothing. A long name loses its start here too.

When the site stays in the list after a reset, the reason stands beside the button: "A wider setting still applies, such as one
for the whole domain."

There is no button that resets all sites at once (1).

## Nothing to show

| When | What |
|---|---|
| the search or the filter finds nothing | "No results", as in the Library. The window keeps its height |
| no site has settings of its own | "No site has its own settings yet.", without the filter and the search |

## Screens

- `sites`, `sites-open`, `sites-long`: the list, an open site, a long name opened
- `sites-other`: permissions without a row, and a site that stays after a reset
- `sites-paused`: location blocked for a week, and Auto Picture in Picture
- `sites-question`: Reset Site...
- `sites-search`, `sites-no-match`, `sites-empty`
- `sites-privacy`: direction B
