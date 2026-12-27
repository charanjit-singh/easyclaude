# Extensions

An extension is a script that prints JSON. EasyClaude runs it every minute and shows the result at the bottom of the
sidebar.

## Make one

1. Choose **Extensions > Open Extensions Folder**.
2. Save this there as `disk`:

   ```sh
   #!/bin/bash
   used=$(df -k / | awk 'NR==2 {printf "%.0f", ($2-$4)*100/$2}')
   echo "{\"items\": [{\"type\": \"meter\", \"label\": \"Disk\", \"value\": $used}]}"
   ```

3. Run `chmod +x ~/.config/easyclaude/extensions/disk`.
4. Choose **Extensions > Reload Extensions**.

You now have a disk space meter. Any language works, as long as the file can be run.

## What you can show

```json
{
  "touchBar": "71%",
  "items": [
    { "type": "text", "label": "Branch", "detail": "main" },
    { "type": "meter", "label": "Disk", "value": 71 },
    { "type": "menu", "label": "Server", "options": [
      { "title": "Restart", "action": "restart", "confirm": "Restart the server?" },
      { "title": "Show Logs", "terminal": ["tail", "-f", "/tmp/server.log"] }
    ] }
  ]
}
```

- **`action`** runs your script again as `disk action restart`.
- **`terminal`** runs a command in a new terminal pane.
- **`confirm`** asks before doing either.

Everything in a menu also shows up in <kbd>⌘</kbd> <kbd>K</kbd> search.

<details>
<summary>All the options</summary>

| Where | Key | Meaning |
|---|---|---|
| Top level | `touchBar` | Short text for the Touch Bar. All extensions share about 32 characters |
| Top level | `refresh` | Seconds between runs. Default 60, minimum 5 |
| Top level | `settings` | `true` adds **Edit … Settings** to the menu, which runs your script as `action settings` |
| Item | `detail` | Text on the right |
| Menu | `value` | 0 to 100. Adds a progress bar under it |
| Menu option | `detail` | Extra text after the title |
| Menu option | `active` | `true` adds a tick |
| Menu option | `disabled` | `true` greys it out |
| Menu option | `options` | Makes it a submenu |
| Menu option | `"title": "-"` | A dividing line |

An empty `items` list hides the extension. A run that takes over 20 seconds or prints invalid JSON shows an error in the
sidebar.

</details>

Extensions run as you, with no sandbox, so read one before you install it.

## Built in

**`usage`** shows your 5-hour and weekly limits. It reads them from cswap. Without cswap, add this near the top of your
[status line](https://code.claude.com/docs/en/statusline) script, in place of `input=$(cat)`:

```sh
input=$(cat)
mkdir -p ~/.cache/easyclaude && printf '%s' "$input" > ~/.cache/easyclaude/statusline.json
```

**`cswap`** switches and adds Claude accounts. It appears once [cswap](https://pypi.org/project/claude-swap/) is installed.

**`pomodoro`** is a timer: 25 minutes of focus, then a 5 minute break, with a bar that runs out. Click it to start or stop.

**`wheel`** is the quick wheel described below.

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
