<div align="center">

<img src="assets/icon.png" width="112" alt="EasyClaude icon">

# EasyClaude

### Run a whole team of Claude Code agents from your Touch Bar.

A small native Mac app: every agent in a sidebar, the real Claude Code in the main pane,
<br>and a Touch Bar that tells you who needs you, whatever app you're in.

![macOS 13+](https://img.shields.io/badge/macOS-13%2B-111?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-native-F05138?logo=swift&logoColor=white)
![Apple silicon and Intel](https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-555)
![MIT](https://img.shields.io/badge/license-MIT-3b82f6)

**[Download](https://github.com/charanjit-singh/easyclaude/releases/latest/download/EasyClaude.zip)** · **[Install](#install)** · **[Shortcuts](#shortcuts)** · **[How it works](#how-it-works)**

<br>

<img src="assets/hero.png" width="100%" alt="EasyClaude window with an agent sidebar, and the Touch Bar showing one button per agent">

<sub>Screenshots use invented demo agents.</sub>

</div>

---

## Stop checking on your agents

With several agents running, most of your time goes on finding the one that's stuck.
EasyClaude makes that the one thing you never have to look for.

### It taps you on the shoulder

An agent starts waiting while you're in your browser? The Touch Bar turns orange. One tap takes you to it.

<img src="assets/touchbar-alert.png" width="100%" alt="Touch Bar alert reading: payments-api needs you, Jump">

### Every agent, one tap away

Orange needs you, blue is working, green is done. **Next** walks you through everyone who's waiting.

<img src="assets/touchbar-agents.png" width="100%" alt="Touch Bar with a coloured button for each agent">

### Answer without hunting for keys

Pick an option, change mode or interrupt.

<img src="assets/touchbar-keys.png" width="100%" alt="Touch Bar with keys 1 to 4, arrows, return, mode and interrupt">

## What you get

| | |
|---|---|
| **Live sidebar** | Agents sorted into Pinned, Needs you, Working and Done |
| **Pinning** | Keep the agents you care about on top, in the sidebar and on the Touch Bar |
| **The real Claude Code** | Your own `claude` in a real terminal, with your settings, plugins and login |
| **Agents that outlive the window** | Close a pane or quit the app and background agents keep running |
| **Shells too** | Open a terminal or a new Claude in any project folder |
| **Full-width Touch Bar** | Uses the whole strip, and dims when you're not using it |

No Touch Bar? The sidebar, shortcuts and Dock badge work on any Mac.

## Install

You need macOS 13 or later and [Claude Code](https://code.claude.com/docs). To check that yours is recent enough, run
`claude agents --json`. If it doesn't print a list, run `claude update`.

### Let Claude Code install it

Paste this into Claude Code:

```text
Install EasyClaude on this Mac by following https://github.com/charanjit-singh/easyclaude/blob/main/INSTALL.md
```

It checks your Mac, downloads the app, verifies Apple's notarization, installs it and opens it.

### Download it yourself

1. Download **[EasyClaude.zip](https://github.com/charanjit-singh/easyclaude/releases/latest/download/EasyClaude.zip)** and double-click it to unzip.
2. Drag **EasyClaude** into your **Applications** folder.
3. Open it, and click **Open** if macOS asks whether you're sure.
4. If Claude asks whether you trust the folder, that's Claude Code's usual question. Choose **Yes** to see your agents.

To update, download it again and replace the old app.

### Build from source

Needs Xcode. This installs to `~/Applications`:

```sh
git clone https://github.com/charanjit-singh/easyclaude.git
cd easyclaude
./build.sh
open ~/Applications/EasyClaude.app
```

## Shortcuts

| Keys | Action |
|---|---|
| <kbd>⌘</kbd> <kbd>J</kbd> | Next agent that needs you |
| <kbd>⌘</kbd> <kbd>1</kbd> to <kbd>9</kbd> | Go to that agent |
| <kbd>⌘</kbd> <kbd>0</kbd> | Agent view |
| <kbd>⌘</kbd> <kbd>D</kbd> | Pin or unpin |
| <kbd>⌘</kbd> <kbd>N</kbd> | New Claude in a folder |
| <kbd>⌘</kbd> <kbd>T</kbd> | New shell |
| <kbd>⌘</kbd> <kbd>W</kbd> | Detach from an agent, or kill a terminal |
| <kbd>⌘</kbd> <kbd>B</kbd> | Show or hide the sidebar |
| <kbd>⇧</kbd> <kbd>return</kbd> | New line in Claude's prompt |

## Permission prompts

Claude asks before it acts, as usual. If you want new sessions to start with
`--dangerously-skip-permissions`, turn on **Agents > Skip Permission Prompts**. It's off by default. Only use it
where you trust the project, because Claude will then run commands and edit files without asking.

## How it works

About a thousand lines of Swift, with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) as the terminal.

- The sidebar reads `claude agents --json` every few seconds.
- Opening an agent runs `claude attach <id>`, so closing the pane only detaches.
- EasyClaude itself has no accounts, analytics or network requests. Claude Code connects as it always does.
- Covering the full Touch Bar relies on a private macOS call. If Apple removes it, the app uses the normal, narrower area.

**Brightness and volume buttons missing after a crash?** Run `killall ControlStrip`, then switch to EasyClaude and back.

## Hacking on it

Run the app with invented agents instead of your own:

```sh
swift build -c release
EASYCLAUDE_CLI="$PWD/scripts/demo-claude" .build/release/EasyClaude
```

Issues and pull requests are welcome. Please use the demo agents for screenshots, so you don't share your own sessions.

## License

[MIT](LICENSE). EasyClaude is an independent project and isn't affiliated with or endorsed by Anthropic.
Claude is a trademark of Anthropic.
