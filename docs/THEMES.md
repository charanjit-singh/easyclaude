# Themes

Pick one in **View > Theme**, or press **⌘K** and type its name.

## Use your own picture

**View > Theme > Use a Picture…** makes a theme from any photo. EasyClaude keeps its own copy, so you can move or delete the original.

## Make a theme

A theme is a JSON file in `~/.config/easyclaude/themes` (**View > Theme > Open Themes Folder**). Only `name` is required. Save this as `sunset.json`, with a picture called `sunset.jpg` beside it:

```json
{
  "name": "Sunset",
  "image": "sunset.jpg",
  "titleBar": "#2b103999",
  "sidebar": ["#2b1039cc", "#7a2e4ccc"],
  "text": "#ffe9d6",
  "selection": "#ff8a5c",
  "terminal": { "background": "#1a0a22c0", "text": "#fff1e6" }
}
```

Choose it from the menu. After an edit, choose it again to see the change. If the file has a mistake, the menu says what it is.

**Colours** are `"#rrggbb"`. Add two more digits to let the picture show through: `"#000000b8"` is black at about 70%. Where the table says *fill*, you can also give a list of colours for a top-to-bottom gradient.

| Key | What it does |
|---|---|
| `style` | `flat` (default), `bevel` for grey 3D edges, `glossy` for shiny buttons, or `glass` for the blurred desktop |
| `background` | Fill behind everything |
| `image` | Picture behind everything: a file beside the theme, or a full path. PNG, JPEG, HEIC and more; GIFs don't move |
| `movie` | A video that takes the place of `image` while **View > Theme > Allow Motion** is on. MP4 or MOV, shown without sound at up to 15 frames a second, in a loop. It rests while you're in another app or on battery |
| `titleBar`, `sidebar` | Fills |
| `text`, `font` | Sidebar text colour, and any font on your Mac |
| `selection`, `selectionText` | The highlighted row: a fill, and its text colour |
| `button`, `buttonText` | The buttons at the bottom: a fill, and their text colour |
| `progress` | Colour of progress bars |
| `corners` | How round things are, from `0` |
| `windowButtons` | `95` or `xp` for old Windows buttons |
| `terminal` | The session: `background`, `text`, `cursor`, `font`, `scanlines` (`true` for an old tube screen), `blur` and `contrast` (see below) and `colors` (the 16 terminal colours) |

## Readable text over a picture

The picture is softened behind the session only, and faint words are brightened. If text is still hard to read, change these inside `terminal`:

- `blur`: how soft the picture gets, in points. `5` unless you change it; `0` keeps it sharp.
- `contrast`: how much every word must stand out, from `1` (leave colours alone) to `21`. `9` with a picture, `1` without.
- `background`: the last two digits set how dark the shade is, from `00` (none) to `ff` (solid).

## Good to know

- **The Touch Bar follows your theme.** It uses `button`, `selection`, `text`, `font` and a strip of the picture.
- **Keep `terminal.background` dark.** Claude picks its own colours for a dark screen, and they are hard to read on a light one.
- **Want Claude to use your theme's `colors` too?** Type `/theme` in Claude and choose the dark option that uses ANSI colours only.

To share a theme with everyone, open a pull request that adds it to [`themes/`](../themes). Only include pictures you made or have the right to share.
