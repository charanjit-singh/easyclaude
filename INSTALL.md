# Installing EasyClaude with Claude Code

These steps are written for Claude Code to follow. If you're a person, the
[README](README.md#install-options) is quicker, or paste this into Claude Code:

> Install EasyClaude on this Mac by following https://github.com/charanjit-singh/easyclaude/blob/main/INSTALL.md

## Ground rules

- Stop and tell the user if a check fails. Don't work around macOS security: no `xattr`, no `spctl --add`, no `sudo`.
- Don't turn on Skip Permission Prompts, add a login item, or change Claude Code settings unless the user asks.
- If EasyClaude is already running, ask before quitting it. Shells opened inside it will end; background agents won't.

## 1. Check the Mac

```sh
sw_vers -productVersion        # needs 13.0 or later
claude agents --json           # needs to print a JSON list; [] is fine
```

If `claude agents` is an unknown command, ask the user whether to run `claude update`, then check again.

## 2. Download and verify

```sh
DIR=$(mktemp -d)
curl -fL -o "$DIR/EasyClaude.zip" https://github.com/charanjit-singh/easyclaude/releases/latest/download/EasyClaude.zip
ditto -x -k "$DIR/EasyClaude.zip" "$DIR"
codesign --verify --strict "$DIR/EasyClaude.app"
codesign -dv "$DIR/EasyClaude.app" 2>&1 | grep TeamIdentifier    # must be X376992QA6
spctl --assess --type execute -v "$DIR/EasyClaude.app"           # must say: accepted, Notarized Developer ID
```

Only continue if all three checks pass.

## 3. Install

If `~/Applications/EasyClaude.app` exists, this is an update: move the old copy to the Trash first.

```sh
mkdir -p ~/Applications
[ -d ~/Applications/EasyClaude.app ] && mv ~/Applications/EasyClaude.app ~/.Trash/"EasyClaude $(date +%Y%m%d-%H%M%S).app"
ditto "$DIR/EasyClaude.app" ~/Applications/EasyClaude.app
open ~/Applications/EasyClaude.app
```

## 4. Confirm

```sh
pgrep -x EasyClaude            # prints a process id
```

Then tell the user:

- Claude may ask whether to trust the home folder. That's Claude Code's own question, and it's theirs to answer.
- <kbd>⌘</kbd> <kbd>J</kbd> jumps to the next agent that needs them, and the sidebar lists every agent.
- To open EasyClaude at login, they can add it in System Settings > General > Login Items.

## Building from source instead

Use this if the user prefers it. It needs Xcode.

```sh
git clone https://github.com/charanjit-singh/easyclaude.git
cd easyclaude && ./build.sh    # installs to ~/Applications
open ~/Applications/EasyClaude.app
```

## Uninstalling

Quit EasyClaude, then:

```sh
mv ~/Applications/EasyClaude.app ~/.Trash/
defaults delete com.cjsingh.easyclaude
```

Claude Code and its agents are not affected.
