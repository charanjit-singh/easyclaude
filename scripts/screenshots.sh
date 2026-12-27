#!/bin/zsh
# Retake the README pictures in assets/ using the invented demo agents, never your own.
#   ./scripts/screenshots.sh
# Needs a Mac with a Touch Bar, Google Chrome, and Accessibility + Screen Recording access for your terminal.
# Don't touch the Mac while it runs (about 30 seconds). Look at every picture before committing.
set -euo pipefail
cd "${0:A:h}/.."
TMP=$(mktemp -d)
APP=0
cleanup() {
  (( APP )) && kill -0 $APP 2>/dev/null && menu "Quit EasyClaude" EasyClaude
  rm -rf $TMP
}
trap cleanup EXIT

se() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $APP)
$1
end tell"; }
menu() { se "click menu item \"$1\" of menu \"$2\" of menu bar item \"$2\" of menu bar 1" >/dev/null; }
front() { [[ $(osascript -e 'tell application "System Events" to get unix id of first process whose frontmost is true') == $APP ]]; }
window() { screencapture -x -o -l$WINDOW $1; echo "saved $1"; }

# The Touch Bar belongs to whichever app is in front. Saving it while another app is there could
# publish real agent names, so check on both sides of the capture and give up otherwise.
touchbar() {
  for try in 1 2 3 4 5; do
    se 'set frontmost to true'; sleep 0.7
    if front && screencapture -x -b $TMP/bar.png && sleep 0.3 && front; then
      mv $TMP/bar.png $1; echo "saved $1"; return
    fi
  done
  echo "Another app kept coming to the front, so $1 was not changed." >&2
  exit 1
}

swift build -c release
export EASYCLAUDE_CLI=$PWD/scripts/demo-claude EASYCLAUDE_EXTENSIONS=$PWD/scripts/demo-extensions DEMO_ALERT_FILE=$TMP/alert
.build/release/EasyClaude -pins '("a1","a3")' -collapsedGroups '()' >/dev/null 2>&1 &
APP=$!
sleep 4
se 'set frontmost to true
delay 0.5
set size of window 1 to {1060, 700}' >/dev/null
menu "Go to Agent 1" Agents
sleep 1.5

cat > $TMP/window.swift <<'S'
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]]
func area(_ w: [String: Any]) -> Double {
    let b = w["kCGWindowBounds"] as! [String: Any]
    return (b["Width"] as! Double) * (b["Height"] as! Double)
}
let mine = all.filter { $0["kCGWindowOwnerPID"] as? Int == pid && $0["kCGWindowLayer"] as? Int == 0 }
print(mine.max { area($0) < area($1) }!["kCGWindowNumber"]!)
S
WINDOW=$(swift $TMP/window.swift $APP)

window $TMP/window.png
touchbar assets/touchbar-agents.png
menu "Search…" Agents; sleep 0.7
window assets/search.png
menu "Search…" Agents
touch $DEMO_ALERT_FILE; sleep 5
touchbar assets/touchbar-alert.png

sed "s#WINDOW#file://$TMP/window.png#; s#TOUCHBAR#file://$PWD/assets/touchbar-agents.png#" scripts/hero.html > $TMP/hero.html
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --disable-gpu --hide-scrollbars \
  --allow-file-access-from-files --user-data-dir=$TMP/chrome --force-device-scale-factor=1.5 \
  --window-size=1400,1010 --screenshot=$PWD/assets/hero.png file://$TMP/hero.html >/dev/null 2>&1
echo "saved assets/hero.png"
echo "assets/touchbar-keys.png has no agent names and needs a finger on the keyboard button, so it's left as it is."
