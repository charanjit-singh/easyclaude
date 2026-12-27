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
| Item | `detail` | Text on the right |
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

Turn either off in the **Extensions** menu. To replace one, add your own with the same name.
