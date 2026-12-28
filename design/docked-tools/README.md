# Docked Developer Tools

Where the Developer Tools stand when they are docked into the window (#996). What the engine gives is in
the brief of #1231, section 11.

The look is [`design/look-2027`](../look-2027/README.md). Prototype:
[`design/look-2027/prototype.html`](../look-2027/prototype.html), states `#tools-*`, each also with `&dark`. Screens:
[`screens/`](screens). The inside of the tools is Chromium's; the drawings show only a stand-in for it. The points marked with (1) are
the designer's choice.

| Right | Bottom |
|---|---|
| ![Docked at the right, light](screens/tools-right-light.png) | ![Docked at the bottom, light](screens/tools-bottom-light.png) |
| ![Docked at the right, dark](screens/tools-right-dark.png) | ![Docked at the bottom, dark](screens/tools-bottom-dark.png) |

## One card

The tools and their page share one page card. They belong to that page, and a card in Arkt is one tab.

- **Corners and shadow** are the card's, around both. Where page and tools meet, corners are square and there is no gap.
- **The divider is Chromium's**: a thin line that the tools draw and that one drags there. Arkt draws none, and no handle.
- The card keeps its place and size when the tools open. Only the page inside gets smaller.
- **Where**: right, bottom or left, as chosen in the tools' own menu. Side and size are remembered by Chromium.
- The tools follow light and dark by themselves. A Space's color does not reach them.

## Opening, moving, undocking

| What | How |
|---|---|
| Open and close | Cmd-Option-I or F12; the close button in the tools |
| Side, or a window of their own | the menu in the tools (three dots) |
| Between docked and the last other place | Cmd-Shift-D while the tools have the keyboard |

Arkt adds no button and no menu item for docking (1): the tools' menu has all of it, and the people who use it know it from there.

- **Undocked**, the tools have their own window, as today. The page gets the whole card back.
- Opening, closing and changing sides happen at once, without motion (1): the page has to lay itself out again, and that must not be
  drawn out. The same with Reduce Motion.
- The tools take the keyboard when they open. When they close, the page gets it.

## Each tab has its own

- Switching tabs shows the other tab's state: with tools, or without. The sidebar does not mark a tab with open tools. (1)
- Closing the tab or the window closes its docked tools.
- Clear Today and auto-archive leave a tab with open tools alone, docked or in their own window, like a tab that plays media.
  (Needs the maintainer's yes.)
- **Little Arkt, Peek and popup windows** never dock. The tools open in their own window there.

## Split View

![Split View, one pane with tools](screens/tools-split-light.png)

![Split View, tools in both panes](screens/tools-split-bottom-light.png)

- Each pane is a card of its own and can have its own tools, on its own side.
- The gap between the panes stays the way to resize them. The line inside a card is the tools' and moves only them.
- The focus ring of the pane goes around page and tools together.
- A pane with tools at the side stops at 490 when one drags the gap: room for 250 of tools and 240, the smallest pane, for the
  page. (1) How the two share it is up to the tools' line: they keep the width the user gave them, and the page shrinks first, down to
  about 150. When the split has no room for 490, the pane stops at 240 as today.
- With the tools' second area (Console) beside their panels they want about 530. The user chose that, and Arkt does nothing about it.

## Too little room

| Smallest window, right | Smallest window, bottom |
|---|---|
| ![Right in the smallest window](screens/tools-small-light.png) | ![Bottom in the smallest window](screens/tools-small-bottom-light.png) |

- In the smallest window (640 by 420) the page keeps 140 beside the tools. That is little, but it is still a page.
- **Arkt never changes the side or undocks by itself**, and the smallest window stays as it is. (1) Hiding the sidebar gives 240
  more.
- **At the side, Arkt never makes the tools' view narrower than 400**: 150 that the tools always leave for the page, and 250 for
  themselves. In a narrower card the view stays 400 wide and is cut off on the page's side. So the tools get their 250, the smallest
  window looks as drawn, and in the smallest pane (240) the tools fill the card with their menu in reach. Without this the tools
  would leave an empty strip. To be tried in the engine.
- When the engine asks to hide the page, the tools fill the card.

## What lies over the page

![A question beside the tools](screens/tools-messages-light.png)

Everything that belongs to the page keeps to the page's part of the card, never over the tools: permission questions, cards and
sheets (#1235), the find bar, the status line, the link address, toasts, and the
dim under a sheet. "The page's edge" in those designs means the page's part. If that part is narrower or lower than 240, or hidden, they use the whole card
and lie over the tools. (1) A sheet's dim then covers page and tools, but the tools' line and menu still take clicks, so that one can make
room. (1)

- **The X of a split pane**, while the Toolbar is hidden: the top trailing corner of the page's part, also when that part is under
  240. It never lies over the tools, whose own close button is in that corner. When the page's part is hidden or under 40 wide or high
  (the X is 24, with 8 around it), the pointer does not bring it up. It then waits in the card's corner: VoiceOver still finds it, and
  keyboard focus shows it. Close this Split Pane in the menu bar closes the pane too. (1)
- **Page in full screen** (a video): the tools are not shown and come back afterwards. (1)
- **Window in full screen**: as in a normal window.
- **Device mode** draws its own frame around the page. Arkt adds nothing. With the tools in their own window its bar can stay in
  the card; then the card looks as Chromium lays it out.
- **A crashed page**: "This page quit unexpectedly" stands in the page's part.

## VoiceOver and keyboard

- The tools are a group "Developer Tools", next to the page's group. F6 goes from the page to the tools and on.
- Keys pressed in the tools go to the tools first. That also decides Cmd-Shift-D, which is Show Toolbar in Arkt: in the
  tools it docks and undocks, everywhere else it shows the toolbar. Cmd-W closes the tab, as in the page.
- Increase Contrast: the card's 1 pt edge goes around both; the line between them stays Chromium's.

## To check in the engine

Nothing here was tried. Docking needs one small patch, which is the user's decision in January.

- which part of the full screen case is the engine's: the layout of the page, or hiding the tools;
- the page gets exactly the rectangle the tools leave free, while one drags the line and while the window is resized;
- at a width of 0 for the page, the tools stay usable;
- F6 can leave the tools.
- the tools' view kept at 400 and cut off in a narrow card;
- Cmd-Shift-D reaches the tools before Arkt's menu when they have the keyboard;
- docked at the left, the page can stand out of the card for a moment while the window gets smaller: the card must cut it off;
- under a dim, the tools' line and menu still take clicks.

This takes the place of "Docked DevTools" in the table of [`design/extensions`](../extensions/README.md), which lists it as a known gap.
