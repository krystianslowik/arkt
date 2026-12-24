# Extension details in Settings

What a click on a row in Settings > Extensions shows (#970). Three directions; no pick yet. Open
[`prototype.html`](prototype.html) in a browser; states by hash, `#<state>[&dark][&shot]`. All extensions are invented.

| | A. One block | B. Labelled facts | C. A page of its own |
|---|---|---|---|
| Where | the row grows; row and details share one fill | as A | the pane changes; Extensions leads back |
| Says | description, then the source | About, Version, Source, Site access | large icon, name, version, source, description |
| Long name | wraps while open, cut at the end while closed | as A | wraps |
| Actions | Options..., Keyboard Shortcuts..., Remove... at the trailing edge | as A | rows with a chevron; Remove... below them |

States: `typical`, `worst` (long name and description, no icon, loaded from a folder), `bare` (turned off, no
description, no options), `policy` (installed by an organization: no Remove). `pin-circle` is A with the filled circle
the app draws behind a pinned pin today; every other state draws the bare pin of `design/settings`.

`screens/<state>-<light|dark>.png` are 2x.
