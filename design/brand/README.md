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
wordmark 180 x 76) and stay for the existing graphics, except `social/social-card.png`, which is made from the vectors.
The vector wordmark was redrawn from that 180 px original; its small corner radii are an interpretation. A monochrome
silhouette is not included yet.

## Web icons

`web/` holds what the arkt.dev site needs (#75). The mark, the tile and the wordmark come from the
vector masters.

| File | Size | What |
|---|---|---|
| `favicon.svg` | any | the mark alone, cut close. Without the tile it stays readable at 16 px, on light and dark tab bars |
| `favicon.ico` | 16, 32, 48 | the same, for browsers without SVG icons |
| `apple-touch-icon.png` | 180 | the mark on porcelain, a full square without transparency; the system rounds the corners |
| `icon-192.png`, `icon-512.png` | 192, 512 | the app's tile, mustard on white, with clear corners. For a web manifest, purpose "any" |
| `og-image.png` | 1200 x 630 | the social image, the same file as `social/social-card.png`: one left edge at 78, the tile 78 from the right, text in Avenir Next |
| `og-image.html` | | the source of its front. Not for the site |

In the page: `<link rel="icon" href="/favicon.ico" sizes="32x32">`, `<link rel="icon" href="/favicon.svg" type="image/svg+xml">`,
`<link rel="apple-touch-icon" href="/apple-touch-icon.png">`,
`<meta property="og:image" content="https://arkt.dev/og-image.png">` (it needs the full address) and, for the two manifest icons,
`<link rel="manifest" href="/site.webmanifest">`. In that manifest:

    "icons": [
      { "src": "/icon-192.png", "sizes": "192x192", "type": "image/png" },
      { "src": "/icon-512.png", "sizes": "512x512", "type": "image/png" }
    ]

The rest of the hand-over is next to this folder: wordmarks in
`vector/wordmarks/`, colors in `tokens/brand-tokens.json`, the rules above.

To make the files again, run this from the repository root in zsh, with `rsvg-convert` and `magick` installed and
`CHROME` set to a Chromium program:

    V=design/brand/vector W=design/brand/web T=$(mktemp -d)
    sed 's/viewBox="0 0 456 456"/viewBox="54 68 341 341"/' $V/arkt-mark.svg > $W/favicon.svg
    rsvg-convert -w 1024 -h 1024 $W/favicon.svg -o $T/mark.png
    rsvg-convert -w 1024 -h 1024 $V/tile/mustard-on-white.svg -o $T/tile.png
    for s in 16 32 48; do magick $T/mark.png -filter Lanczos -resize ${s}x$s -strip $T/$s.png; done
    magick $T/16.png $T/32.png $T/48.png -type TrueColorAlpha -compress None $W/favicon.ico
    magick $T/mark.png -filter Lanczos -resize 124x124 -background '#FAF9F5' -gravity center -extent 180x180 -alpha remove -alpha off -strip $W/apple-touch-icon.png
    for s in 192 512; do magick $T/tile.png -filter Lanczos -resize ${s}x$s -strip $W/icon-$s.png; done
    $CHROME --headless --hide-scrollbars --allow-file-access-from-files --default-background-color=00000000 --force-device-scale-factor=4 --window-size=1200,630 --screenshot=$T/front.png file://$PWD/$W/og-image.html
    magick -size 1200x630 -depth 16 xc: -sparse-color Bilinear '0,0 #FAF9F5 1200,0 #F2F1E7 0,630 #F2F2EC 1200,630 #E5E7DF' \
      \( -size 1100x900 radial-gradient:'rgba(242,234,205,0.5)-rgba(242,234,205,0)' -bordercolor 'rgba(242,234,205,0)' -border 200 -blur 0x60 \) -geometry +100-335 -composite \
      \( $T/front.png -filter Lanczos -resize 1200x630 \) -geometry +0+0 -composite -alpha off -ordered-dither o8x8,256 -depth 8 -strip $W/og-image.png
    cp $W/og-image.png design/brand/social/social-card.png
    rm -rf $T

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

## License

The MIT license in the repository root covers the source code only. Terms for the Arkt name, mark and wordmark are
not published yet; until they are, do not use them for forks or redistributed builds.
