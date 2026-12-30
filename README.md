<div align="center">

<img src="assets/icon.png" width="112" alt="EasyClaude icon">

# EasyClaude

### Run a whole team of Claude Code agents from your Touch Bar.

A small native Mac app: every agent on one sheet of glass, the real Claude Code beside them,
<br>and a Touch Bar that tells you who needs you, whatever app you're in.

![macOS 13+](https://img.shields.io/badge/macOS-13%2B-111?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-native-F05138?logo=swift&logoColor=white)
![Apple silicon and Intel](https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-555)
![MIT](https://img.shields.io/badge/license-MIT-3b82f6)

### Install

Paste this into Claude Code and it does the rest:

</div>

```text
Install EasyClaude on this Mac by following
https://github.com/charanjit-singh/easyclaude/blob/main/INSTALL.md
```

<div align="center">

or **[download the app](https://github.com/charanjit-singh/easyclaude/releases/latest/download/EasyClaude.zip)** · [all install options](#install-options) · [shortcuts](#shortcuts) · [how it works](#how-it-works)

<br>

<img src="assets/hero.png" width="100%" alt="EasyClaude with agents on the left, a session in the middle and its changed files on the right, above a Touch Bar with one button per agent">

<sub>Screenshots use invented demo agents.</sub>

</div>

---

## Install options

You need macOS 13 or later and [Claude Code](https://code.claude.com/docs). To check that yours is recent enough, run
`claude agents --json`. If it doesn't print a list, run `claude update`.

### Download it yourself

1. Download **[EasyClaude.zip](https://github.com/charanjit-singh/easyclaude/releases/latest/download/EasyClaude.zip)** and double-click it to unzip.
2. Drag **EasyClaude** into your **Applications** folder.
3. Open it, and click **Open** if macOS asks whether you're sure.
4. If Claude asks whether you trust the folder, that's Claude Code's usual question. Choose **Yes** to see your agents.

To update, download it again and replace the old app.

### Build from source

Needs Xcode. This installs to your Applications folder:

```sh
git clone https://github.com/charanjit-singh/easyclaude.git
cd easyclaude
./build.sh
open -a EasyClaude
```

## Stop checking on your agents

With several agents running, most of your time goes on finding the one that's stuck.
EasyClaude makes that the one thing you never have to look for.

### It taps you on the shoulder

An agent starts waiting while you're in your browser? The Touch Bar turns orange. One tap takes you to it.

<img src="assets/touchbar-alert.png" width="100%" alt="Touch Bar alert reading: payments-api needs you, Jump">

### Every agent, one tap away

Orange needs you, blue is working, green is done. **Next** walks you through everyone who's waiting.

<img src="assets/touchbar-agents.png" width="100%" alt="Touch Bar with a coloured button for each agent">

### Go anywhere by name

<kbd>⌘</kbd> <kbd>K</kbd> finds agents, terminals and commands. A few letters are enough: `dkm` finds `dark-mode`.

<img src="assets/search.png" width="100%" alt="Search window listing agents and commands with their shortcuts">

### Answer without opening

Press **⌘R** to go through every agent that's waiting. You see its question, pick an answer or type your own, and the next one appears. Claude's suggested reply is one press of **Tab** away. If you left a half-typed message in a session, EasyClaude leaves it alone and tells you.

<img src="assets/reply.png" width="100%" alt="A card with an agent's question, three numbered answers and a field to type a reply">

## A panel for everything else

Small icons at the foot of the sidebar open a panel on the right: the files a session changed, your limits, your accounts, a
timer. Each is an [extension](docs/EXTENSIONS.md), a script that prints what to show, so you can add your own.

## Make it yours

![EasyClaude in six themes: Windows 95, Windows XP, Synthwave, Hacker, Cosy Night and Bubblegum](assets/themes.png)

Ten themes come with the app, from Liquid Glass to Windows 95 with its grey bevels and chunky progress bars. **View > Theme > Use a Picture…** turns any photo into a theme, and a theme is just a small file, so you can [make your own](docs/THEMES.md). Yours can even move: add a short looping film and turn on **View > Theme > Allow Motion**. It's off by default, and rests in other apps, on battery and with Reduce Motion.

## Reply with a flick

Hold <kbd>⌥</kbd>, move towards a choice, let go. The wheel offers Claude's own answers when it asks something, and handy next
steps when it's working or done. [Make it yours](docs/EXTENSIONS.md#the-quick-wheel).

<img src="assets/wheel.png" width="100%" alt="A round menu with six replies, one of them highlighted by an orange drop">

### See your limits before you hit them

Your 5-hour and weekly usage, and when each resets. A ring at the foot of the sidebar shows the one that's closer.

<img src="assets/usage.png" width="100%" alt="Usage panel: 5 hours at 42%, week at 71%">

### Answer without hunting for keys

Pick an option, change mode or interrupt.

<img src="assets/touchbar-keys.png" width="100%" alt="Touch Bar with keys 1 to 4, arrows, return, mode and interrupt">

### And someone to keep you company

Leave the Touch Bar alone and the buttons fade. A little buddy wanders in, says something kind, and wanders off again. It
cheers when an agent finishes. Touch the bar to get your buttons back, or turn it off with **Agents > Touch Bar Buddy**.

<img src="assets/buddy.gif" width="100%" alt="A small orange pixel critter runs along the Touch Bar, waves, sips tea and cheers">

## What you get

| | |
|---|---|
| **Live sidebar** | Agents sorted into Pinned, Needs you, Working and Done. Click a heading to fold it away |
| **Pinning** | Keep the agents you care about on top, in the sidebar and on the Touch Bar |
| **The real Claude Code** | Your own `claude` in a real terminal, with your settings, plugins and login |
| **Agents that outlive the window** | Close a pane or quit the app and background agents keep running |
| **Claude updates** | When a new Claude is out, **Update Claude** appears at the top right. A session still on the old version then shows **Restart to update**. Sleeping agents stay asleep |
| **An account per session** | With several accounts in cswap, <kbd>⌘</kbd> <kbd>N</kbd> asks which one to use, or picks the one with most left. All agents stay in one list, and right-clicking one moves it to another account and back. Needs cswap 1.8 or later, connected in the Accounts panel |
| **New Claude** | Starts as a real background agent in the folder you pick. If the folder is new to Claude, it asks whether you trust it first |
| **Terminals that stay** | Open a shell in any folder, name it, and keep it running after you quit |
| **Usage at a glance** | Your 5-hour and weekly limits, in the sidebar and on the Touch Bar |
| **Rename** | Click the pencil beside an agent or a terminal. For agents, it renames the real Claude session |
| **Several accounts** | Add and switch Claude accounts with [cswap](https://pypi.org/project/claude-swap/), if you use it |
| **Changes** | The files a session has changed, and what changed in each |
| **Pomodoro** | 25 minutes of focus, then a 5 minute break |
| **Extensions** | Draw your own panel with [a small script](docs/EXTENSIONS.md): lists, buttons, charts, diffs and more. It can also show an alert, as a card or across the screen. There's a [water and stretch reminders example](docs/examples/reminders) to copy |
| **Full-width Touch Bar** | Uses the whole strip, and dims when you're not using it |

No Touch Bar? The sidebar, shortcuts and Dock badge work on any Mac.

## Shortcuts

| Keys | Action |
|---|---|
| Hold <kbd>⌥</kbd> | Quick wheel, in a Claude session. With several accounts, also shows which one each agent uses |
| <kbd>⌘</kbd> <kbd>K</kbd> | Search agents and commands |
| <kbd>⌘</kbd> <kbd>J</kbd> | Next agent that needs you |
| <kbd>⌘</kbd> <kbd>R</kbd> | Reply to everyone who's waiting, one at a time |
| <kbd>⌘</kbd> <kbd>1</kbd> to <kbd>9</kbd> | Go to that agent. Hold <kbd>⌘</kbd> to see the numbers |
| <kbd>⌘</kbd> <kbd>[</kbd> and <kbd>⌘</kbd> <kbd>]</kbd> | Previous and next in the sidebar |
| <kbd>⌘</kbd> <kbd>0</kbd> | Agent view |
| <kbd>⌘</kbd> <kbd>D</kbd> | Pin or unpin |
| <kbd>⌘</kbd> <kbd>E</kbd> | Archive what's open, or take it out again. It keeps running |
| <kbd>⌘</kbd> <kbd>N</kbd> | New Claude in a folder |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>N</kbd> | New Claude, choosing the account again |
| <kbd>⌘</kbd> <kbd>T</kbd> | New shell |
| <kbd>⌘</kbd> <kbd>W</kbd> | Detach from an agent, or end a terminal (it asks first). You go back to where you were |
| <kbd>⌘</kbd> <kbd>B</kbd> | Show or hide the sidebar |
| <kbd>⌘</kbd> <kbd>I</kbd> | Show or hide the panel |
| <kbd>⇧</kbd> <kbd>return</kbd> | New line in Claude's prompt |

## Permission prompts

Claude asks before it acts, as usual. If you want new sessions to start with
`--dangerously-skip-permissions`, turn on **Agents > Skip Permission Prompts**. It's off by default. Only use it
where you trust the project, because Claude will then run commands and edit files without asking.

## How it works

About 6200 lines of Swift and a small C helper, with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) as the terminal.

- The sidebar reads `claude agents --json` every few seconds.
- Terminals run in a small helper, so they can carry on after you quit. They end when you restart the Mac.
- Opening an agent runs `claude attach <id>`, so closing the pane only detaches.
- EasyClaude itself has no accounts or analytics. Its only network request looks up the newest Claude version, a few times a day. Claude Code, cswap and any extensions you add may connect on their own.
- Covering the full Touch Bar relies on a private macOS call. If Apple removes it, the app uses the normal, narrower area.

**Brightness and volume buttons missing after a crash?** Run `killall ControlStrip`, then switch to EasyClaude and back.

## Hacking on it

Run the app with invented agents instead of your own:

```sh
swift build -c release
EASYCLAUDE_CLI="$PWD/scripts/demo-claude" EASYCLAUDE_EXTENSIONS="$PWD/scripts/demo-extensions" EASYCLAUDE_THEMES="$PWD/themes" .build/release/EasyClaude
```

Issues and pull requests are welcome. If you change how something looks, run `./scripts/screenshots.sh` to retake the
pictures on this page, `./scripts/theme-shots.sh` for the themes, or `./scripts/compose.sh` to change only crops and backgrounds. They all use the demo agents,
so your own sessions stay private.

## License

[MIT](LICENSE). EasyClaude is an independent project and isn't affiliated with or endorsed by Anthropic.
Claude is a trademark of Anthropic. Windows is a trademark of Microsoft; the themes are original tributes that use none of its artwork.
