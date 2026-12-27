#!/bin/zsh
# Draw the theme backgrounds in scripts/scenery.html and save them to themes/.
set -euo pipefail
cd "${0:A:h}/.."
TMP=$(mktemp -d)
trap 'rm -rf $TMP' EXIT
draw() {
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --disable-gpu --hide-scrollbars \
    --user-data-dir=$TMP/$1 --window-size=1920,1200 --screenshot=$TMP/$1.png "file://$PWD/scripts/scenery.html#$1" >/dev/null 2>&1
  sips -s format jpeg -s formatOptions 82 $TMP/$1.png --out themes/$1.jpg >/dev/null
}
draw hills & draw synthwave & draw cosy-night & wait
