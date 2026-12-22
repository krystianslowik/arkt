# Chrome colors: fixed alphas or a per-theme palette (#624)

A comparison only. Nothing here changes what Arkt draws; changing chrome colors is a separate design decision.

**Today.** Hover, focus and title colors are black, white or ink at a fixed alpha (`ShellTokens`), laid over the theme
that `ThemeContrast` has already adjusted for readable text. **The alternative.** Each theme carries its own opaque hover, focus and
title color, as the imported file's `semanticColorPalette` does.

## Method

Three synthetic themes, resolved with `ThemeContrast.drawn` in the appearance named below. Alpha and Beta are the two
themes of the synthetic import fixture; Gamma is made up here to have a dark one. Textures are left out.

- Title is `secondaryText`, hover `sidebarItemHovered`, focus `focusRing`, each composited over the drawn theme.
- The palette colors are **assumed**: the theme's middle color mixed toward near-black (light) or porcelain (dark) by
  85 % for title, 15 % for hover and 70 % for focus. The repo does not record how the source derives its palette, and
  the fixture's palettes are gray placeholders, so these columns show the kind of difference, not real imported colors.
- Contrast is WCAG 2.x against the theme behind it, lowest to highest over the start, middle and end of the gradient.

## Result

| Theme (drawn background) | Role | Fixed alpha: color, contrast | Palette: color, contrast |
|---|---|---|---|
| Alpha, light: `#7094ED` to `#ED82A6` | title | `#263251` to `#512C38`, 4.30 to 4.72 | `#2B2630`, 5.05 to 5.90 |
| | hover | `#6687D7` to `#D77797`, 1.19 to 1.20 | `#9F81B0`, 1.15 to 1.34 |
| | focus | `#2C3440` to `#3F3135`, 4.28 to 4.90 | `#44394B`, 3.70 to 4.32 |
| Beta, light: `#1AB366` | title | `#093D23`, 4.51 | `#132A20`, 5.53 |
| | hover | `#18A25D`, 1.20 | `#189A5A`, 1.31 |
| | focus | `#1F392B`, 4.58 | `#14422D`, 4.13 |
| Gamma, dark: `#1F245C` | title | `#C9CAD8`, 8.88 | `#D9D9DE`, 10.23 |
| | hover | `#404474`, 1.57 | `#404473`, 1.56 |
| | focus | `#D9D9DE`, 10.23 | `#B8B9C7`, 7.40 |

## What it shows

- **One color or two or more.** On a one-color theme the two approaches can be tuned to match (Gamma's hover is the same
  to within one step). On a gradient they cannot: a fixed alpha follows the color behind it, so its hover contrast
  stays at 1.19 to 1.20 along Alpha, while one palette color varies from 1.15 to 1.34 and has a purple cast at both
  ends.
- **Readability.** `ThemeContrast` targets 4.5:1 for `primaryText` only, and draws its strongest mix when no mix
  reaches that. The title color, `secondaryText`, falls to 4.30 at Alpha's blue end today. A palette would need its own
  check for every color, in both appearances and with Increase Contrast.
- **Edited themes.** A palette from a file describes the imported colors. After an edit in the theme creator, and for
  the presets, Arkt would have to derive one itself.

The palettes are not imported. If the design changes, that needs its own issue, with the source's derivation
established first.
