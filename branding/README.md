# Jester branding

Jester's mark is a three-pointed jester's cap with bells: a harlequin split of
crimson `#D62839` and plum `#2B1640` on a marigold `#FFC233` ground. Its wide,
three-horned silhouette and warm palette keep it distinct from Wardrobe's navy
hanger mark at every size.

| Source | Used for |
| --- | --- |
| [icon.svg](icon.svg) | favicon (`app/icon.png`), Apple touch icon (`app/apple-icon.png`), PWA icons (`public/icons/icon-{192,512}.png`), iOS AppIcon, Firefox extension icons (`extension/firefox/icons/icon-{48,96,128}.png`) |
| [icon-maskable.svg](icon-maskable.svg) | maskable PWA icon (`public/icons/icon-maskable-512.png`), mark scaled to 80% to stay in the safe zone |
| `components/brand-mark.tsx` | header mark, drawn inline from the same geometry (a test keeps them in sync) |

After editing an SVG, re-render every PNG with `python3 branding/render-icons.py`
(needs `rsvg-convert`, from Homebrew `librsvg`). The script writes opaque 8-bit
sRGB PNGs, as the iOS AppIcon requires; `--check` only verifies the committed
files' sizes and format.
