#!/bin/zsh
# Build the README pictures from the raw captures in assets/raw. Edit scripts/scenes.html to change crops or backgrounds.
set -euo pipefail
cd "${0:A:h}/.."
TMP=$(mktemp -d)
trap 'rm -rf $TMP' EXIT
render() {
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --disable-gpu --hide-scrollbars \
    --user-data-dir=$TMP/$1 --force-device-scale-factor=1.5 --window-size=1200,$3 \
    --screenshot=$PWD/assets/$2.png "file://$PWD/scripts/scenes.html#$1" >/dev/null 2>&1
  echo "saved assets/$2.png"
}
render hero hero 800 & render search search 602 & render usage usage 400 & render wheel wheel 620 & wait
render themes themes 1010 & render reply reply 763 & wait
render alert touchbar-alert 260 & render agents touchbar-agents 260 & render keys touchbar-keys 260 & wait
