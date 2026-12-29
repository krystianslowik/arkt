# Arkt brand

The Arkt mark, wordmark, color tokens and ready-made social images. Open `brand-guide.html` in a browser for a
visual overview.

## Files

| Path | What it is |
|---|---|
| `brand-guide.html` | Visual palette, marks and composition notes |
| `tokens/brand-tokens.json` | Brand colors, spacing scale and source artwork facts |
| `logos/01-mustard-on-white.png` | App icon, mustard on porcelain (456 x 456) |
| `logos/02-mustard-on-graphite.png` | App icon, mustard on graphite (456 x 456) |
| `logos/03-ivory-on-mustard.png` | App icon, ivory on mustard (456 x 456) |
| `logos/04-graphite-on-mustard.png` | App icon, graphite on mustard (456 x 456) |
| `logos/wordmark-{graphite,ivory,mustard}.png` | Lowercase `arkt` wordmark on a transparent background (180 x 76) |
| `social/github-social-{light,dark}.png` | Repository social preview (1280 x 640) |
| `social/readme-header-{light,dark}.png` | README header (1600 x 480) |
| `social/social-card.png` | Open Graph card (1200 x 630) |
| `social/logo-lockup-horizontal-{light,dark}.png` | Icon and wordmark side by side (820 x 290) |
| `social/logo-lockup-stacked-{light,dark}.png` | Icon above wordmark (530 x 640) |
| `vector/macOS/<finish>.svg` | Vector app icon master per finish, 1024 x 1024 on the macOS grid (about 824 px tile) |
| `vector/arkt-mark.svg` | The mustard mark alone, without a tile, transparent, on a 456 x 456 canvas. Used on the app's welcome page |
| `vector/tile/<finish>.svg` | The icon tile cropped tight, transparent corners |
| `vector/backdrop/<finish>.svg` | The same crop on an opaque background |
| `vector/wordmarks/arkt-{graphite,ivory,mustard}.svg` | Outlined `arkt` wordmark, redrawn 2026-12-25 |
| `vector/dock-preview.png`, `vector/reference-review.jpg` | The four finishes with small sizes; vector against the raster originals |

## Colors

| Token | Hex | Use |
|---|---|---|
| Mustard | `#E9B520` | The mark and highlights. Not a button |
| Mustard highlight | `#F3CA3D` | Fold highlight |
| Mustard shade | `#DCA319` | Fold shade |
| Fold shadow | `#A96E12` | Belongs to the artwork; decorative only |
| Porcelain | `#FAF9F5` | Light surface; the main button in dark mode, with graphite text |
| Graphite | `#202321` | Dark surface; text on mustard; the main button in light mode, with porcelain text |

**The main button is graphite, and ivory in dark mode. Mustard is for the logo and highlights.** The maintainer picked this
on 2026-12-25: "graphite wins". Each surface has one main button. It replaces "one mustard button per surface": as a
button, mustard reached 1.5 to 1 on a light panel and vanished on a mustard Space. The action is always the last
button on the right, with cancel directly left of it. Exact states and order:
[`design/look-2027`](../look-2027/README.md), "Shared values". Highlights are a search match, the "Little Arkt" tag and the
check marks of the first run. The website and the social graphics are not part of this.

Mustard is a fill color, not a text color: it does not reach readable contrast as text on porcelain or white. Put
graphite text on mustard, and use mustard text only on graphite.

## Type

The brand has one family: **Avenir Next**, the face of arkt.dev. Decided with the first-run design (#303).

| Surface | Type |
|---|---|
| Hero and moment surfaces: the website, first run and onboarding, About, Help > Welcome to Arkt, social graphics | Avenir Next at the website's scale: headlines DemiBold (600) from 54 to 132 at a line height of 0.92 and -0.055 em tracking, copy Regular (400) at 18 to 20, labels DemiBold 12 uppercase at +0.16 em, buttons DemiBold 15 |
| Everyday browser chrome: sidebar, tab rows, toolbar, command bar, menus, settings, alerts | The system font, as Arc does. Unchanged |

On the Mac, Avenir Next ships with macOS in `/System/Library/Fonts`, so the app uses it by PostScript name
(`AvenirNext-Regular`, `AvenirNext-Medium`, `AvenirNext-DemiBold`) and falls back to the system font if it is
missing. It is a Monotype face licensed to Apple: **never bundle or redistribute it**. Text in exported graphics is
outlined, so they carry no font dependency. Tracking is set per size, never one value for every size. The full
type scale for the first run is in [`docs/design/onboarding.md`](../../docs/design/onboarding.md), section 3.

## Usage rules

- Write the name in lowercase: `arkt`. Use the supplied wordmark for lockups instead of typesetting it.
- Scale the mark proportionally. Do not redraw, recolor, rotate, outline or add gradients, bevels or shadows to it.
- Keep clear space of at least a quarter of the icon width around an isolated icon.
- One focal point per composition, generous empty space, porcelain or graphite as the main field. The app's welcome page
  is the one exception: the mark stands on its sand color there (`design/look-2027`, group 6).
- Descriptor copy: "A native macOS browser." Keep feature, performance and release claims out of graphics until they
  are true.

## Source fidelity

`vector/` holds the vector masters, rebuilt from the raster originals (see `vector/README.md`). Each surface of the
mark is a named path with its own paint group; there are no embedded rasters. Use them for anything larger than
456 px. The PNGs in `logos/` and `social/` are the earlier raster artwork (icon 456 x 456 with the plate baked in,
wordmark 180 x 76) and stay for the existing graphics. The vector wordmark was redrawn from that 180 px original; its
small corner radii are an interpretation. A monochrome silhouette is not included yet.

## App icon

The app uses mustard on white. `app/ArktShell/App/Assets.xcassets/AppIcon.appiconset` holds the ten macOS sizes
(16 to 512 pt, 1x and 2x), rendered from `vector/macOS/mustard-on-white.svg`. The small sizes are Lanczos reductions
of the 1024 px render; there is no separately drawn small-size variant yet. To regenerate them (or switch the finish),
run this from the repository root in zsh, with `rsvg-convert` (librsvg) and `magick` (ImageMagick) installed:

    S=design/brand/vector/macOS/mustard-on-white.svg
    I=app/ArktShell/App/Assets.xcassets/AppIcon.appiconset
    T=$(mktemp -d) && rsvg-convert -w 1024 -h 1024 $S -o $T/master.png
    for pt in 16 32 128 256 512; do
      magick $T/master.png -filter Lanczos -resize ${pt}x${pt} -strip $I/icon_${pt}x${pt}.png
      magick $T/master.png -filter Lanczos -resize $((pt*2))x$((pt*2)) -strip $I/icon_${pt}x${pt}@2x.png
    done
    rm -rf $T

The file names match `Contents.json`, so it needs no edit.

The engine's icon is made from these ten files. After changing them, rebuild it too: `engine/README.md`, "Icons (#74)".

## License

The MIT license in the repository root covers the source code only. Terms for the Arkt name, mark and wordmark are
not published yet; until they are, do not use them for forks or redistributed builds.
