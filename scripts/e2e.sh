#!/bin/zsh
# Drives the built app against a fixture home and checks what each Clean did on disk.
# Needs build/Tidy.app and Accessibility access for the terminal, so System Events can press buttons.
set -uo pipefail
cd "$(dirname "$0")/.."
app=build/Tidy.app/Contents/MacOS/Tidy
home=$(mktemp -d /tmp/tidy-e2e.XXXXXX)
shots=${SHOTS:-/tmp/tidy-e2e-shots}
tag=tidy-e2e-$RANDOM$RANDOM
mkdir -p "$shots"
failures=0
mkdir -p build
[[ build/window-id -nt scripts/support/window-id.swift ]] || swiftc -O scripts/support/window-id.swift -o build/window-id

check() { if eval "$2"; then echo "ok: $1"; else echo "FAIL: $1"; failures=$((failures + 1)); fi; }
wait_for() { python3 -c "import time; time.sleep($1)"; }
git_() { git -c user.name=Tidy -c user.email=tidy@example.com "$@" >/dev/null 2>&1; }
backdate() { touch -t "$(date -v-60d +%Y%m%d%H%M)" "$@"; }

run_module() {
    local module=$1 scan_wait=$2
    $app -TidyHome "$home" -TidyModule "$module" -TidyAutoScan YES -look midnight >/dev/null 2>&1 &
    pid=$!
    wait_for "$scan_wait"
    screencapture -x -o -l "$(build/window-id Tidy)" "$shots/$module-review.png"
}

finish_module() {
    local module=$1 label=$2
    osascript -l JavaScript scripts/support/click.js "$label" >/dev/null || echo "FAIL: could not click $label in $module"
    wait_for 4
    screencapture -x -o -l "$(build/window-id Tidy)" "$shots/$module-done.png"
    kill $pid
    wait_for 1
}

# Fixture
mkdir -p "$home/Library/Caches/com.acme.app" "$home/Library/Logs" "$home/Documents" "$home/Desktop" "$home/Dev/app/node_modules/left-pad"
dd if=/dev/urandom of="$home/Library/Caches/com.acme.app/blob" bs=1m count=5 2>/dev/null
echo log > "$home/Library/Logs/acme.log"
dd if=/dev/urandom of="$home/Documents/$tag.bin" bs=1m count=3 2>/dev/null
cp "$home/Documents/$tag.bin" "$home/Desktop/$tag.bin"
touch -t 202001010000 "$home/Documents/$tag.bin"
echo '{}' > "$home/Dev/app/package.json"
dd if=/dev/urandom of="$home/Dev/app/node_modules/left-pad/index.js" bs=1m count=2 2>/dev/null
git_ -C "$home/Dev/app" init -b main
git_ -C "$home/Dev/app" add package.json
git_ -C "$home/Dev/app" commit -m init
git_ -C "$home/Dev/app" worktree add -b old "$home/Dev/app-old"
git_ -C "$home/Dev/app" worktree add -b busy "$home/Dev/app-busy"
echo wip > "$home/Dev/app-busy/notes.txt"
backdate "$home/Dev/app/.git/worktrees/app-old/index" "$home/Dev/app/.git/worktrees/app-busy/index" "$home/Dev/app-old" "$home/Dev/app-busy" "$home/Dev/app/.git/index" "$home/Dev/app"

run_module junk 6
finish_module junk clean
check "System Junk deleted the cache folder" '[[ ! -e "$home/Library/Caches/com.acme.app" ]]'
check "System Junk deleted the log" '[[ ! -e "$home/Library/Logs/acme.log" ]]'
check "System Junk kept the Caches folder itself" '[[ -d "$home/Library/Caches" ]]'

run_module developer 8
finish_module developer clean
check "Developer removed the idle clean worktree" '[[ ! -e "$home/Dev/app-old" ]]'
check "git no longer lists the removed worktree" '! git -C "$home/Dev/app" worktree list | grep -q app-old'
check "Developer kept the worktree with uncommitted work" '[[ -f "$home/Dev/app-busy/notes.txt" ]]'
check "Developer deleted the idle project node_modules" '[[ ! -e "$home/Dev/app/node_modules" ]]'
check "Developer kept the project itself" '[[ -f "$home/Dev/app/package.json" ]]'

run_module duplicates 6
finish_module duplicates clean
check "Duplicates kept the oldest copy" '[[ -f "$home/Documents/$tag.bin" ]]'
check "Duplicates moved the newer copy out" '[[ ! -e "$home/Desktop/$tag.bin" ]]'
check "The newer copy is in the Trash" '[[ -f "$HOME/.Trash/$tag.bin" ]]'
rm -f "$HOME/.Trash/$tag.bin"

rm -rf "$home"
echo "screenshots in $shots"
exit $failures
