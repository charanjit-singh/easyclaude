# Extensions

An extension is a script that prints JSON. It gets an icon at the bottom of the sidebar, and EasyClaude draws what it
prints in the panel on the right, in your theme.

## Make one

1. Choose **Extensions > Open Extensions Folder**.
2. Save this there as `disk`:

   ```sh
   #!/bin/bash
   used=$(df -k / | awk 'NR==2 {printf "%.0f", ($2-$4)*100/$2}')
   echo "{\"icon\": \"internaldrive\", \"status\": \"$used%\",
     \"items\": [{\"type\": \"meter\", \"label\": \"Disk\", \"value\": $used}]}"
   ```

3. Run `chmod +x ~/.config/easyclaude/extensions/disk`.
4. Choose **Extensions > Reload Extensions**.

Click the new icon to open it. Any language works, as long as the file can be run.

Three examples to copy from: [`gallery`](examples/gallery) shows every block, [`notes`](examples/notes) is a small
to-do list for each session, and [`reminders`](examples/reminders) reminds you to drink water, and of anything else you type.

## What you can print

| Key | Meaning |
|---|---|
| `title`, `icon` | Its name, and any [SF Symbol](https://developer.apple.com/sf-symbols/) |
| `status` | A few characters beside the icon, such as `71%` |
| `value` | 0 to 100. Replaces the icon with a ring |
| `items` | The blocks to show in the panel. Without any, the extension is hidden |
| `footer` | Blocks that stay at the bottom of the panel |
| `touchBar` | Short text for the Touch Bar. All extensions share about 32 characters |
| `alert` | Something to tell you now, even in another app. See [Alerts](#alerts) |
| `refresh` | Seconds between runs. Default 60, minimum 5 |

## Blocks

| `type` | Shows | Uses |
|---|---|---|
| `text` or `row` | A line, with text on the right and a smaller line below | `label`, `detail`, `note`, `icon`, `color` |
| `heading`, `divider` | A small title, or a line | `label` |
| `markdown` | A paragraph with bold, links and so on | `text` |
| `list` | Choices, with a tick beside the active one | `options` |
| `buttons` | Buttons side by side. `"active": true` makes one stand out | `options` |
| `menu` | A pop-up menu | `label`, `detail`, `options`, `value` for a bar |
| `input` | A text field | `label`, `action` |
| `toggle` | A switch | `label`, `active`, `action` |
| `meter` | A progress bar | `label`, `value`, `detail` |
| `chart` | Small bars | `label`, `values`, `detail`, `color` |
| `code` | Code, or a coloured diff with `"language": "diff"` | `text` |
| `image` | A picture on this Mac | `path`, `label` |
| `group` | Blocks that fold away | `label`, `items`, `collapsed` |

Colours are `red`, `orange`, `yellow`, `green`, `blue`, `purple`, `pink`, `gray`, or a code like `#ff8800`.

## What a click does

Add one of these to a `row`, or to anything in `options`, where the text goes in `title`:

- **`action`** runs your script again as `disk action <name>`. An `input` adds what was typed, and a `toggle` adds `on` or
  `off`. If something goes wrong, print why and exit with 1.
- **`page`** opens another page in the panel, with a back button. Your script runs as `disk panel <page>` and prints its
  `items`.
- **`terminal`** runs a command in a new terminal, such as `["tail", "-f", "/tmp/server.log"]`.
- **`send`** types a message to the session you're looking at and submits it.

Add **`confirm`** with a question to ask first. Options can also have `detail`, `icon`, `disabled`, and `options` of their own
for a submenu. `{"title": "-"}` is a dividing line. Options also show up in <kbd>⌘</kbd> <kbd>K</kbd> search.

## Alerts

Print an `alert` for as long as it's true, and EasyClaude shows it over whatever app you're in:

```json
"alert": {
  "id": "water-3", "title": "Time for some water", "text": "3 of 8 glasses so far today",
  "icon": "drop.fill", "color": "blue", "value": 37, "style": "screen",
  "buttons": [{ "title": "I Drank It", "action": "drank" }, { "title": "In 10 Min", "action": "later" }],
  "dismiss": "skip"
}
```

- **`id`**: each one is shown once. Use a new `id` to show it again.
- **`style`**: `card`, a small card in the corner, or `screen` to fill the screen.
- **`buttons`**: up to three, which work like any other option. **`value`** draws a ring around the icon.
- **`dismiss`**: an action to run when it's closed with the cross or <kbd>esc</kbd>, which always work.

Alerts wait while you're away from the Mac. One that's on screen closes after a minute without a key press or mouse
movement, and shows again when you're back. Also, `screen` waits for a pause in your typing. While the microphone is in use,
such as in a call, `screen` becomes a card. They need EasyClaude to be open.

## Know the session

Set `"session": true` and your script runs again whenever you switch sessions. `$EASYCLAUDE_AGENT` is the session's id and
`$EASYCLAUDE_FOLDER` the folder it started in. Both are empty in agent view.
`$EASYCLAUDE_CONFIG` is the Claude folder of the account the open agent uses.

## Slow scripts

Set `"lazy": true` and print only the title, icon and status. EasyClaude then runs `disk panel` for the `items`, and only
while the panel is open. A run that takes over 20 seconds is stopped.

Extensions run as you, with no sandbox, so read one before you install it.

## Built in

**`usage`** shows your 5-hour and weekly limits. It reads them from cswap once you've connected it. Without cswap, add this near the top of your
[status line](https://code.claude.com/docs/en/statusline) script, in place of `input=$(cat)`:

```sh
input=$(cat)
mkdir -p ~/.cache/easyclaude && printf '%s' "$input" > ~/.cache/easyclaude/statusline.json
```

**`cswap`** switches and adds Claude accounts. It appears once [cswap](https://pypi.org/project/claude-swap/) is installed, and does
nothing until you click **Connect cswap**. macOS may then ask for your password, because cswap reads the logins Claude saved in
your keychain. Choose **Always Allow** so it only asks once.
Switching by itself near a limit needs cswap 1.8 or later.

**`changes`** lists the uncommitted files where the session is working. Click one to see what changed, or ask Claude to commit.

**`pomodoro`** is a timer: 25 minutes of focus, then a 5 minute break, with a bar that runs out. Click it to start or stop.

**`wheel`** is the quick wheel described below.

`settings` set to `true` adds **Edit … Settings** to the menu, which runs your script as `action settings`.

Turn any of them off in the **Extensions** menu. To replace one, add your own with the same name.

## The quick wheel

In a Claude session, hold <kbd>⌥</kbd>, move towards a choice and let go. Let go in the middle to cancel. You can also use
the handle on the edge of the window, or press a number while the wheel is open.

To change it, choose **Extensions > Edit Wheel Settings…** and save. Your changes show up within 10 seconds.

```json
{
  "hold": "option",
  "side": "right",
  "size": 1,
  "answers": true,
  "needsYou": [{ "title": "You decide", "send": "Go with whatever you recommend." }],
  "working": [{ "title": "Stop", "key": "escape" }],
  "done": [{ "title": "Open Folder", "terminal": ["open", "/Users/Shared"] }]
}
```

- **`hold`**: `option`, `control` or `off`. **`side`**: `right` or `left`. **`size`**: 0.7 to 1.3.
- **`answers`** adds Claude's own numbered answers when it asks you something.
- **`needsYou`**, **`working`** and **`done`** are the choices for each kind of session. The wheel fits eight.
- **`send`** types that message and submits it. **`"key": "escape"`** interrupts Claude. `action`, `terminal` and `confirm` work
  as they do in menus.

Your own extension can provide a wheel too: print the same thing under `"wheel"`.
