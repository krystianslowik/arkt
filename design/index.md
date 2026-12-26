# The redesign at a glance

Every part of the 2027 redesign in one place: what was picked, where it is written down, and whether it is built. For
builders and for anyone new. Start with [`look-2027`](look-2027/README.md): it holds the measures and rules for all of it, and
where an older design disagrees, it is right.

**State of 2026-12-26.** The pull requests and issues linked here are always newer than this page. Whoever merges one of them
changes its row.

- **Built**: merged into `main`. **In review**: the code is in an open pull request. **Not built**: only drawn.
- A letter is the maintainer's pick from two or three drawn versions. "One drawing" means there was no question: the designer
  drew the one version that fits the rules, and the maintainer can still change it.

## The look

Drawn in [#1200](https://github.com/krystianslowik/arkt/pull/1200), all picked on 2026-12-25.

| Part | Pick | Built |
|---|---|---|
| 1. Icon buttons | A: soft square, no fill at rest | built, [#1212](https://github.com/krystianslowik/arkt/pull/1212) |
| 2. Popovers | A: solid panel with a tail | in review, [#1217](https://github.com/krystianslowik/arkt/pull/1217) |
| 3. Text buttons and pickers | B: soft rectangles, no pills | built, #1212; the first run's larger ones (40), #1218 |
| 4. Messages over the page | A: one card, the rest wait | in review, #1217: permission questions. The engine's infobars need a new engine build ([#1189](https://github.com/krystianslowik/arkt/issues/1189)) |
| 5. Settings that do not work yet | A: one "Coming later" line | built, [#1218](https://github.com/krystianslowik/arkt/pull/1218) |
| 6. Pages without a page | B: the Space's color, large title at the bottom | built, #1218 |
| 6. Large symbols on them | C: an outline that fades ([#1201](https://github.com/krystianslowik/arkt/pull/1201)) | built, #1218 |
| 7. Command bar and Little Arkt lookup | A: one panel for both; new measures in [#1206](https://github.com/krystianslowik/arkt/pull/1206) | built, #1218 |
| 8. Archive | A: a section of the Library | built, [#1215](https://github.com/krystianslowik/arkt/pull/1215) |
| Main button | graphite, ivory in dark; mustard is for the logo and highlights | built, #1212 and #1218 |
| Corners and padding | B, the middle one of three measured sets | built, #1212 |
| Order of buttons | the action last, Cancel right before it, everywhere | built, #1212 |

## Surfaces

| Surface | Pick | Design | Built |
|---|---|---|---|
| Menu commands in the command bar ([#561](https://github.com/krystianslowik/arkt/issues/561)) | B: a group in the normal command bar, and "Search Menus..." | [`command-bar`](command-bar/README.md), [#1207](https://github.com/krystianslowik/arkt/pull/1207) | in review, [#1221](https://github.com/krystianslowik/arkt/pull/1221) |
| Profiles ([#611](https://github.com/krystianslowik/arkt/issues/611)) | A, A, A: details open in the list; a used profile cannot be deleted; moving a tab to another profile always asks | [`profiles`](profiles/README.md), [#1211](https://github.com/krystianslowik/arkt/pull/1211) | only the model, [#1213](https://github.com/krystianslowik/arkt/pull/1213). Stays hidden until the engine separates profiles ([#101](https://github.com/krystianslowik/arkt/issues/101)) |
| About window ([#71](https://github.com/krystianslowik/arkt/issues/71)) | B: the wide layout | [`about`](about/README.md), [#1224](https://github.com/krystianslowik/arkt/pull/1224) | in review, [#1226](https://github.com/krystianslowik/arkt/pull/1226), without the motions |
| Logo motions | 1 Fold, 2 Close, 4 Line, 6 Press | [`logo-motion`](logo-motion/README.md), [#1214](https://github.com/krystianslowik/arkt/pull/1214) | not built |
| First page after setup ([#1050](https://github.com/krystianslowik/arkt/issues/1050)) | B: the setup steps that were skipped | [`first-page`](first-page/README.md), [#1235](https://github.com/krystianslowik/arkt/pull/1235) | being built |
| Clear browsing data ([#637](https://github.com/krystianslowik/arkt/issues/637)) | A with B's summary line (2026-11-05); missing states: one drawing | [`clear-browsing-data`](clear-browsing-data/README.md), [#1230](https://github.com/krystianslowik/arkt/pull/1230) | in review as a draft, [#1234](https://github.com/krystianslowik/arkt/pull/1234). Hidden until the engine can clear |
| Data of one site ([#651](https://github.com/krystianslowik/arkt/issues/651)) | one drawing | [`site-control-center`](site-control-center/README.md), #1230 | being built |
| Extensions pinned by a policy ([#917](https://github.com/krystianslowik/arkt/issues/917)) | one drawing | [`extensions`](extensions/README.md), #1230 | not built |
| Full screen hint and Esc ([#613](https://github.com/krystianslowik/arkt/issues/613)) | one drawing | [`full-screen`](full-screen/README.md), [#1235](https://github.com/krystianslowik/arkt/pull/1235) | not built |
| Quitting ([#928](https://github.com/krystianslowik/arkt/issues/928), [#975](https://github.com/krystianslowik/arkt/issues/975)) | one drawing: one question at most | [`quitting`](quitting/README.md), [#1235](https://github.com/krystianslowik/arkt/pull/1235) | not built in this form |
| What a page asks for: passwords, devices, signing in, paying ([#122](https://github.com/krystianslowik/arkt/issues/122), [#632](https://github.com/krystianslowik/arkt/issues/632)) | one drawing: a card when the page goes on, a sheet when it waits | [`page-prompts`](page-prompts/README.md), [#1235](https://github.com/krystianslowik/arkt/pull/1235) | not built |
| Docked Developer Tools ([#996](https://github.com/krystianslowik/arkt/issues/996)) | one drawing: one card for page and tools | [`docked-tools`](docked-tools/README.md), [#1236](https://github.com/krystianslowik/arkt/pull/1236) | not built |
| Link cards ([#650](https://github.com/krystianslowik/arkt/issues/650)) | one drawing: only what is already open or known | [`previews`](previews/README.md), #1236 | not built |
| Unread counts on Favorites ([#338](https://github.com/krystianslowik/arkt/issues/338)) | one drawing | [`favorite-unread`](favorite-unread/README.md), #1236 | not built |
| Command bar from right to left ([#1001](https://github.com/krystianslowik/arkt/issues/1001)) | one drawing | [`command-bar`](command-bar/README.md), "Right to left", #1236 | built, [#1246](https://github.com/krystianslowik/arkt/pull/1246) |
| Search engine in Settings ([#562](https://github.com/krystianslowik/arkt/issues/562)) | one drawing | [`command-bar`](command-bar/README.md), "Search engine", #1236 | not built |
| Share in the menu bar ([#1171](https://github.com/krystianslowik/arkt/issues/1171)) | text only | [`tab-context-menus`](tab-context-menus/tab-context-menus.md), 3.9, #1236 | built, [#1246](https://github.com/krystianslowik/arkt/pull/1246) |
| Menu of a Space ([#304](https://github.com/krystianslowik/arkt/issues/304)) | the row on top: 4 + 5 of five layouts; the commands: B of three | [`space-menu`](space-menu/README.md), #1236 | not built. The row with icon and themes is tried on its own first |
| Web icons ([#75](https://github.com/krystianslowik/arkt/issues/75)) | from the existing mark | [`brand`](brand/README.md), "Web icons", #1236 | files ready for the site |

## Not decided

Waiting for the maintainer. Build nothing of it.

| Surface | Question | Recommended |
|---|---|---|
| Logo at app start, after an import, on the welcome page | points 2, 3 and 4 in [`logo-places`](logo-places/README.md) | A, C, A |
| Import from other browsers ([#654](https://github.com/krystianslowik/arkt/issues/654)) | choosing the browser, bookmarks, passwords, the name | A for each |
| Camera and microphone in use ([#117](https://github.com/krystianslowik/arkt/issues/117)) | where Arkt shows it | A |
| Sites in Settings ([#133](https://github.com/krystianslowik/arkt/issues/133), [#629](https://github.com/krystianslowik/arkt/issues/629)) | how the list is built; drawn in [`site-settings`](site-settings/README.md), #1236 | A |
| Media controls ([#117](https://github.com/krystianslowik/arkt/issues/117)), loading sign in Little Arkt and Peek ([#1173](https://github.com/krystianslowik/arkt/issues/1173)) | one question each | A for each |
| Choosing what to share | our tabs with the Mac's own picker for windows and screens (A), or everything in our list (B) | A. First step in January, before anything is built on it: try the Mac's picker without the Screen Recording permission |
| Translating a page ([#652](https://github.com/krystianslowik/arkt/issues/652)) | a sign in the address field (A), or a card that asks (B) | A |
| Casting a tab ([#653](https://github.com/krystianslowik/arkt/issues/653)) | now or later; one drawing | now, the tab only, after a try with a real device |

## Everything older

Surfaces without a row here keep their own folder in `design/` or their page in [`docs/design/`](../docs/design). Their layout and
texts hold; buttons, corners and colors come from `look-2027`. Most of them say at the top what was replaced.
