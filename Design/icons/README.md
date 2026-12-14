# Moco icons

Original artwork for the Moco app.

## The app icon

`app-icon/moco-icon.svg` is the icon: the letter M drawn as one motion path in the axis colours
(slide blue, pan teal, tilt orange) with a keyframe at its turning point. `app-icon/final/` holds it
at 1024, 512, 256, 128, 64, 32 and 16 px, and `app-icon/AppIcon.icns` is built from those.
A copy of the `.icns` at `Sources/MocoApp/Resources/AppIcon.icns` is a package resource that
`MocoApp.swift` sets as the Dock icon at launch. After changing the SVG, rebuild both:

```bash
cd Design/icons/app-icon
swiftc -O ../tools/render.swift -o /tmp/moco-render
for n in 1024 512 256 128 64 32 16; do /tmp/moco-render png moco-icon.svg final/moco-icon_$n.png $n; done
I=/tmp/AppIcon.iconset; rm -rf $I; mkdir $I
for n in 16 32 128 256 512; do cp final/moco-icon_$n.png $I/icon_${n}x${n}.png; done
cp final/moco-icon_32.png $I/icon_16x16@2x.png;     cp final/moco-icon_64.png $I/icon_32x32@2x.png
cp final/moco-icon_256.png $I/icon_128x128@2x.png;  cp final/moco-icon_512.png $I/icon_256x256@2x.png
cp final/moco-icon_1024.png $I/icon_512x512@2x.png
iconutil -c icns $I -o AppIcon.icns && cp AppIcon.icns ../../../Sources/MocoApp/Resources/AppIcon.icns
```

## In-app symbols (`symbols/`)

Sixteen template images on a 24 pt grid with a 1.6 pt round stroke, black on clear so the app can tint
them: the three axes, keyframe (empty and set), zero point, calibrate, rig kinds, picture sources and
the four curve types. They are not used in the views yet. `svg/` is the source, `pdf/` the vector PDF for use as a template image, and
`symbol-sheet-light.png` / `symbol-sheet-dark.png` show them at 64 pt and 16 pt.

## How the PNGs and PDFs are made

`tools/render.swift` draws the SVGs with AppKit's own SVG support (macOS 13 or later), so no extra
tools are needed. AppKit's SVG reader has no filters, which is why the shadows are stacked translucent
shapes and not blurs.

```bash
cd Design/icons
swiftc -O tools/render.swift -o /tmp/moco-render

# symbols: PDF per SVG, then the sheets (label@colour:file, colour optional)
for f in symbols/svg/*.svg; do /tmp/moco-render pdf $f symbols/pdf/$(basename $f .svg).pdf; done
/tmp/moco-render grid symbols/symbol-sheet-light.png 8 64 light "slide@blue:symbols/svg/axis-slide.svg" …
```
