# Arkt macOS vector kit

Use the SVG in macOS/ for an app-icon canvas. Each master is 1024 × 1024, with an approximately 824 px tile and room for the outer shadow. The kit also shipped a matching .icns per finish; it is not checked in, because the app icon is rendered from the SVG (see "App icon" in ../README.md). Mustard on white and mustard on graphite correspond to the supplied light and dark examples.

Use tile/ for a tightly cropped icon with transparent corners. Use backdrop/ for the corresponding opaque presentation crop. The wordmarks in wordmarks/ use separate outlined letters at the supplied 180 × 76 proportions. They were redrawn on 2026-12-25 from the 180 px original with straight stems and true curves, in place of an uneven automatic trace. The original is too small to show the small corner radii, so those are an interpretation.

arkt-mark.svg is the mustard mark alone, without a tile or shadow, on a transparent 456 × 456 canvas. Its drawn part is 327 × 310 and starts at 61, 83. The welcome page of the app uses it (see ../../look-2027/README.md, group 6). It has its own simpler paint, so changes to the icon masters do not reach it.

The icon artwork was rebuilt from the supplied raster references. Each surface has a named Bézier outline in defs. The tile, lower loop, rear fold, upper return, crossbar, upper fold and front ribbon each have an editable paint group. The gradients supply the lighting and the Gaussian blurs supply the cast shadows. Changing a surface outline also updates its paint and clipping boundary.

dock-preview.png shows the four macOS masters and their small-size reductions. reference-review.jpg compares the supplied PNGs, vector renderings and padded app icons.
