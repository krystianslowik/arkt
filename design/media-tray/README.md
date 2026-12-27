# Media tray and device signs

Pages that play out of sight, and the signs for a camera, a microphone and a shared screen (#117; BH-183, BH-184,
BH-189). **Not picked yet:** this is layout A, built as a draft so it can be judged in the app's own views. Nothing
shows until the engine reports these states.

Pictures from the app's views, light and dark: `screens/states-light.png`, `screens/states-dark.png`. They are written
by `MediaScreenshotTests`.

## Tray

- A soft box above the sidebar's bottom bar, as wide as a tab row, corner as a tab row. Rows of 34 pt: favicon, title,
  mute, play or pause.
- A page has a row while nobody sees it and it plays or uses a device. A paused page keeps its row if it played out of
  sight. The row goes when the page is shown, closes or has nothing left to play.
- Pages that use a device come first and show their sign instead of buttons. The rest keep their order.
- Up to three rows. With more: two rows and "3 more", which lists all; "Show Less" takes them away again. A short sidebar
  shows one row and "4 more". A list that does not fit scrolls.
- A click goes to the page, also in another Space or in a hidden Peek. Mute shows under the pointer and while muted.
  A right-click has Play or Pause, Mute, and Picture in Picture.
- The notice row stands above the tray. Tab rows end above both.
- A private window has no tray: its Pages list shows every page.
- A title that is too long scrolls once under the pointer, and is in the tooltip.

## Signs

A green dot, then a camera, a microphone, a screen, each only while in use. They stand at the end of the tab row, in the
address, in the tab switcher, in a private window's Pages list and in Little Arkt. A Favorite tile has the dot alone.

- In tab rows the sign ends where the speaker does, in every row: the close button has its place after it.
- When room is short, the dot and one glyph stay: the camera, else the screen, else the microphone. The tooltip and
  VoiceOver have all of them. A row whose title would keep fewer than about seven letters has the dot alone.
- The address never cuts the site's domain for the sign. Glyphs go first, then the start of a long host. In the narrowest
  sidebar the dot sits on the corner of the lock.

## Motion

The tray fades in and out. Rows slide 0.20 s when their order changes, and a new row fades in. With Reduce Motion rows
jump and long titles do not scroll; fades stay.

## VoiceOver

The tray is a group, "Media". A row is a button named by the page's title. Its value says "playing", "paused", "muted",
"camera in use", "microphone in use" or "screen shared". Mute is also a custom action, as its button is hidden until the
pointer comes.
