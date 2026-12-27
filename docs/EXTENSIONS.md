# Extensions

An extension is any executable file that prints JSON. EasyClaude runs it on a timer and shows the result at the
bottom of the sidebar, in the Touch Bar, and in <kbd>⌘</kbd> <kbd>K</kbd> search.

Two come with the app:

| Extension | Shows |
|---|---|
| `usage` | How much of your 5-hour and weekly Claude limits you've used, and when they reset |
| `cswap` | Your [cswap](https://pypi.org/project/claude-swap/) accounts, with a menu to switch between them. Hidden if you have fewer than two |

Turn any of them on or off in the **Extensions** menu.

## Write one

Put an executable file in `~/.config/easyclaude/extensions` (**Extensions > Open Extensions Folder**), then choose
**Extensions > Reload Extensions**. A file with the same name as a bundled extension replaces it.

This one shows free disk space:

```sh
#!/bin/bash
used=$(df -k / | awk 'NR==2 {printf "%.0f", ($2-$4)*100/$2}')
echo "{\"refresh\": 300, \"items\": [{\"type\": \"meter\", \"label\": \"Disk\", \"value\": $used}]}"
```

```sh
chmod +x ~/.config/easyclaude/extensions/disk
```

## Output

| Key | Meaning |
|---|---|
| `items` | What to show in the sidebar, in order. An empty list hides the extension |
| `touchBar` | Short text for the Touch Bar. All extensions share about 32 characters |
| `refresh` | Seconds until the next run. Default 60, minimum 5 |

Each item has a `type` and a `label`, and can have a `detail` shown on the right:

| `type` | Extra keys |
|---|---|
| `text` | None |
| `meter` | `value` from 0 to 100. Turns orange at 70 and red at 90 |
| `menu` | `options`: a list of choices, described below |

Each option in a menu has a `title`, and can have:

| Key | Meaning |
|---|---|
| `detail` | Extra text after the title |
| `active` | `true` puts a tick beside it |
| `disabled` | `true` greys it out |
| `action` | When chosen, your file runs again as `your-extension action <this text>`, then refreshes |
| `confirm` | A question to ask before running the action |

If a run fails, takes over 20 seconds or prints invalid JSON, the sidebar says so.

## Usage without cswap

Claude Code gives usage numbers to your [status line](https://code.claude.com/docs/en/statusline) script. Save a copy
and the `usage` extension will read it. Near the top of a Bash status line script that reads its input with `cat`:

```sh
input=$(cat)
mkdir -p ~/.cache/easyclaude && printf '%s' "$input" > ~/.cache/easyclaude/statusline.json
```

## Safety

Extensions are ordinary programs that run as you, with no sandbox. Read one before you install it.
