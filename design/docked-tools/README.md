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
- **Little Arkt, Peek and popup windows** never dock. The tools open in their own window there.

## Split View

![Split View, one pane with tools](screens/tools-split-light.png)

![Split View, tools in both panes](screens/tools-split-bottom-light.png)

- Each pane is a card of its own and can have its own tools, on its own side.
- The gap between the panes stays the way to resize them. The line inside a card is the tools' and moves only them.
- The focus ring of the pane goes around page and tools together.
- The tools need at least 250 of width at the side, or 72 of height at the bottom. A pane with tools at the side therefore stops at
  490 when one drags the gap: 250 for the tools and 240, the smallest pane, for the page. (1) When the split has no room for
  that, the pane stops at 240 as today.

## Too little room

| Smallest window, right | Smallest window, bottom |
|---|---|
| ![Right in the smallest window](screens/tools-small-light.png) | ![Bottom in the smallest window](screens/tools-small-bottom-light.png) |

- In the smallest window (640 by 420) the page keeps 140 beside the tools. That is little, but it is still a page.
- **Arkt never changes the side or undocks by itself**, and the smallest window stays as it is. (1) Hiding the sidebar gives 240
  more.
- In a pane narrower than 490 the tools keep their 250 and the page gets the rest, in the smallest pane nothing. The tools then fill the card, and
  their menu, where one can move them, stays in reach.

## What lies over the page

![A question beside the tools](screens/tools-messages-light.png)

Everything that belongs to the page keeps to the page's part of the card, never over the tools: permission questions, cards and
sheets (#1235), the find bar, the status line, the link address, toasts, and the
dim under a sheet. "The page's edge" in those designs means the page's part. If that part is narrower than 200, they use the whole card
and lie over the tools. (1)

- **Page in full screen** (a video): the tools are not shown and come back afterwards. (1)
- **Window in full screen**: as in a normal window.
- **Device mode** draws its own frame around the page. Arkt adds nothing. With the tools in their own window its bar can stay in
  the card; then the card looks as Chromium lays it out.
- **A crashed page**: "This page quit unexpectedly" stands in the page's part.

## VoiceOver and keyboard

- The tools are a group "Developer Tools", next to the page's group. F6 goes from the page to the tools and on.
- Keys pressed in the tools go to the tools first. Cmd-W closes the tab, as in the page.
- Increase Contrast: the card's 1 pt edge goes around both; the line between them stays Chromium's.

## To check in the engine

Nothing here was tried. Docking needs one small patch, which is the user's decision in January.

- which part of the full screen case is the engine's: the layout of the page, or hiding the tools;
- the page gets exactly the rectangle the tools leave free, while one drags the line and while the window is resized;
- at a width of 0 for the page, the tools stay usable;
- F6 can leave the tools.

This takes the place of "Docked DevTools" in the table of [`design/extensions`](../extensions/README.md), which lists it as a known gap.
