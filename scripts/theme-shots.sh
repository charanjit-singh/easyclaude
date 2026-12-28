#!/bin/zsh
# Take pictures of the app, with invented agents, in a window kept behind everything else.
#   ./scripts/theme-shots.sh [theme ...]     saves to assets/raw/theme-<name>.jpg
#   ./scripts/theme-shots.sh scenes          saves the window, search, usage and reply pictures
set -euo pipefail
cd "${0:A:h}/.."
TMP=$(mktemp -d)
trap 'rm -rf $TMP' EXIT
swift build -c release | tail -1
# The app itself, with a different ending: show one agent, print the window number, quit.
sed '/^let app = NSApplication.shared/,$d' Sources/EasyClaude/main.swift > $TMP/main.swift
cat >> $TMP/main.swift <<'E'
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let store = Store(), extensions = ExtensionHost()
let main = MainController(store: store, extensions: extensions), window = main.window!
// macOS says a covered window can't be seen, and the terminal then stops drawing.
let visible: @convention(block) (AnyObject) -> UInt = { _ in NSWindow.OcclusionState.visible.rawValue }
class_replaceMethod(NSWindow.self, #selector(getter: NSWindow.occlusionState), imp_implementationWithBlock(visible), "Q@:")
func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
window.setFrameAutosaveName("")
let scene = UserDefaults.standard.string(forKey: "scene") ?? ""
let size = ["window": NSSize(width: 1240, height: 700), "": NSSize(width: 1160, height: 740)][scene] ?? NSSize(width: 1060, height: 700)
window.setFrame(NSRect(origin: NSPoint(x: 60, y: 60), size: size), display: true)
window.order(.below, relativeTo: 0)
store.start(); extensions.start(); wait(2.5)
extensions.closePanel()
main.open(.agent("a1")); window.order(.below, relativeTo: 0); wait(1.5)
switch scene {
case "window": extensions.toggle(panel: "changes")
case "usage": extensions.toggle(panel: "usage")
case "search": main.showPalette()
case "reply": main.showReply("a1")
default: break
}
wait(2)
print(window.windowNumber); fflush(stdout)
wait(3); exit(0)
E
B=$(swift build -c release --show-bin-path)
swiftc -O -I $B/Modules -o $TMP/theme-shots ${(@)$(ls Sources/EasyClaude/*.swift):#*/main.swift} $TMP/main.swift $B/SwiftTerm.build/*.o
export EASYCLAUDE_CLI=$PWD/scripts/demo-claude EASYCLAUDE_EXTENSIONS=$PWD/scripts/demo-extensions EASYCLAUDE_THEMES=$PWD/themes
shoot() {
  $TMP/theme-shots -theme $1 2>/dev/null | while read -r id; do screencapture -x -o -l$id $TMP/$1.png; done
  sips -s format jpeg -s formatOptions 85 $TMP/$1.png --out assets/raw/theme-$1.jpg >/dev/null
  echo "saved assets/raw/theme-$1.jpg"
}
if [[ ${1:-} == scenes ]]; then
  for s in window search usage reply; do
    $TMP/theme-shots -theme glass -scene $s -pins '("a1","a3")' -collapsedGroups '()' 2>/dev/null |
      while read -r id; do screencapture -x -o -l$id assets/raw/$s.png; echo "saved assets/raw/$s.png"; done &
  done
  wait; exit
fi
names=("$@"); (( $# )) || names=(glass themes/*.json(:t:r))
# A few at a time, to go easy on the Mac.
for i in {1..$#names..4}; do for n in $names[i,i+3]; do shoot $n & done; wait; done
