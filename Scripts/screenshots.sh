#!/bin/zsh
# Retakes the pictures in docs/ from made-up shelves: nothing of anyone's own is in them, and nothing is shown
# on screen while they are taken. Build first (Scripts/build.sh release). Usage: Scripts/screenshots.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Dotshelf.app/Contents/MacOS/Dotshelf"
[ -x "$APP" ] || { echo "Build the app first: Scripts/build.sh release" >&2; exit 1; }
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$ROOT/docs"

# shot <file name> <demo> [VAR=value ...]
shot() {
  local name="$1" demo="$2"; shift 2
  rm -f "$SCRATCH/shelves.json"
  env DOTSHELF_HOME="$SCRATCH" DOTSHELF_SCALE=2 DOTSHELF_STILL=1 DOTSHELF_SUMMON=off DOTSHELF_MENU=off \
    DOTSHELF_HOTKEYS=off DOTSHELF_NOTCH=off DOTSHELF_DEMO="$demo" DOTSHELF_CAPTURE="$ROOT/docs/$name.png" "$@" "$APP" \
    | grep -q CAPTURE || { echo "✗ $name" >&2; exit 1; }
  echo "✓ docs/$name.png"
}

shot shelf pile
shot shelf-grid grid
shot shelf-empty empty
shot shelf-drop hover-empty
shot shelf-one one
shot notch-lip notch-lip
shot notch-open notch-open
shot notch-drop notch-hover
shot tab tab-held
# The windows that are not shelves. Each has its own switch for where its picture goes.
window() {
  local name="$1"; shift
  env DOTSHELF_HOME="$SCRATCH" DOTSHELF_SCALE=2 DOTSHELF_STILL=1 DOTSHELF_SUMMON=off DOTSHELF_MENU=off \
    DOTSHELF_HOTKEYS=off DOTSHELF_NOTCH=off "$@" "$APP" >/dev/null 2>&1 || true
  [ -s "$ROOT/docs/$name.png" ] || { echo "✗ $name" >&2; exit 1; }
  echo "✓ docs/$name.png"
}
window welcome DOTSHELF_CAPTURE_WELCOME="$ROOT/docs/welcome.png"
window settings DOTSHELF_CAPTURE_SETTINGS="$ROOT/docs/settings.png" DOTSHELF_SETTINGS_TAB=summon DOTSHELF_APPEARANCE=dark DOTSHELF_PAD=shake
window settings-general DOTSHELF_CAPTURE_SETTINGS="$ROOT/docs/settings-general.png" DOTSHELF_SETTINGS_TAB=general DOTSHELF_APPEARANCE=dark
window update DOTSHELF_CAPTURE_UPDATE="$ROOT/docs/update.png"

# The same shelves with nothing behind them, for pages that bring their own background.
shot bare-shelf pile DOTSHELF_BACKDROP=none
shot bare-grid grid DOTSHELF_BACKDROP=none
shot bare-empty empty DOTSHELF_BACKDROP=none
shot bare-drop hover-empty DOTSHELF_BACKDROP=none
