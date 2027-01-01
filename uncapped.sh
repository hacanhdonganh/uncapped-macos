#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DYLIB="${UNCAPPED_DYLIB:-$HERE/build/uncapped.dylib}"
[[ -z "${UNCAPPED_DYLIB:-}" && -f "$HERE/uncapped.dylib" ]] && DYLIB="$HERE/uncapped.dylib"
SRC_APP="/Applications/Roblox.app"
STAGE_DIR="$HOME/Library/Application Support/uncapped"
STAGED_APP="$STAGE_DIR/Roblox.app"
STAMP="$STAGE_DIR/.staged-version"
PENDING_APP="$HOME/Library/Roblox/UnzippedBundle/RobloxPlayer.app"
INSTALL_INFO="$HOME/Library/Roblox/RobloxPlayerInstaller/InstallerInfo.log"
SETTINGS="$HOME/Library/Roblox/GlobalBasicSettings_13.xml"
FPS_FILE="$HOME/.uncapped-fps"
[[ "${UNCAPPED_FPS:-}" =~ ^[1-9][0-9]*$ ]] && echo "$UNCAPPED_FPS" > "$FPS_FILE"
FPS="${UNCAPPED_FPS:-$(cat "$FPS_FILE" 2>/dev/null || echo 300)}"

SIGN_ID="${UNCAPPED_SIGN_ID:-$(cat "$HOME/.uncapped-sign-id" 2>/dev/null || true)}"
[[ -n "$SIGN_ID" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -q "$SIGN_ID" || SIGN_ID="-"

say()  {
    if [[ -t 1 ]]; then printf '\033[1;32m[uncapped]\033[0m %s\n' "$*"
    else printf '%s [uncapped] %s\n' "$(date '+%F %T')" "$*"; fi
}
fail() {
    say "$*"
    if [[ ! -t 1 ]]; then
        /usr/bin/osascript -e "display dialog \"$*\" with title \"Uncapped\" buttons {\"OK\"} default button 1 with icon caution" >/dev/null 2>&1 || true
    fi
    exit 1
}

set_cap() {
    [[ -f "$SETTINGS" ]] || { say "No Roblox settings file yet (launch Roblox normally once). Skipping cap edit."; return; }
    [[ -f "$SETTINGS.uncapped-backup" ]] || cp "$SETTINGS" "$SETTINGS.uncapped-backup"
    sed -i '' "s#<int name=\"FramerateCap\">[0-9-]*</int>#<int name=\"FramerateCap\">$1</int>#" "$SETTINGS"
    say "Roblox frame cap set to $1"
}

quit_roblox() {
    if pgrep -x RobloxPlayer >/dev/null; then
        say "Closing running Roblox"
        pkill -x RobloxPlayer || true
        for _ in {1..20}; do pgrep -x RobloxPlayer >/dev/null || break; sleep 0.25; done
        pkill -9 -x RobloxPlayer 2>/dev/null || true
        sleep 0.5
    fi
}

if [[ "${1:-}" == "--restore" ]]; then
    quit_roblox
    set_cap 240
    rm -rf "$STAGE_DIR"
    say "Restored. Your normal Roblox app was never modified."
    exit 0
fi

[[ "$(uname)" == "Darwin" ]] || fail "This only runs on macOS."
[[ -d "$SRC_APP" ]] || fail "Roblox not found at $SRC_APP. Install it from roblox.com first."

if [[ ! -f "$DYLIB" ]]; then
    if xcrun --find clang >/dev/null 2>&1; then
        say "Building (first run only)"
        make -C "$HERE" >/dev/null
    else
        say "Apple's command line tools are needed to build. Starting the installer..."
        xcode-select --install 2>/dev/null || true
        fail "Run this again once the install finishes. (Or download a release, which includes a prebuilt build.)"
    fi
fi
xattr -c "$DYLIB" 2>/dev/null || true

if [[ "${1:-}" != "--prepare-web" ]]; then
    quit_roblox
fi

build_of() {
    [[ -f "$1/Contents/Info.plist" ]] || return 0
    /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$1/Contents/Info.plist" 2>/dev/null || true
}

wanted_build() {
    local json
    json="$(curl -fsS -m 4 https://clientsettingscdn.roblox.com/v2/client-version/MacPlayer 2>/dev/null)" || return 0
    sed -nE 's/.*"version" *: *"[0-9.]*\.([0-9]+)".*/\1/p' <<< "$json"
}

pending_build() {
    [[ -d "$PENDING_APP" ]] || return 0
    codesign -v -R='anchor apple generic and certificate leaf[subject.OU] = "2CFABCH843"' "$PENDING_APP" 2>/dev/null || return 0
    build_of "$PENDING_APP"
}

swap_waiting() { [[ "$(tail -n 1 "$INSTALL_INFO" 2>/dev/null)" == *" SUCCESS "*" version-"* ]]; }

stage_from() {
    local new="$STAGE_DIR/Roblox.new.app"
    say "Preparing Roblox $(build_of "$1") from $1"
    [[ -t 1 ]] || /usr/bin/osascript -e 'display notification "Preparing Roblox, this takes a moment after each update." with title "Uncapped"' >/dev/null 2>&1 || true
    mkdir -p "$STAGE_DIR"
    rm -rf "$new"
    if ! { ditto "$1" "$new" && xattr -cr "$new" && codesign --force --deep --sign "$SIGN_ID" "$new" 2>/dev/null; }; then
        rm -rf "$new"
        fail "Could not prepare Roblox. Check free disk space and try again."
    fi
    rm -rf "$STAGED_APP"
    mv "$new" "$STAGED_APP"
    build_of "$STAGED_APP" > "$STAMP"
}

installed="$(build_of "$SRC_APP")"
staged="$(build_of "$STAGED_APP")"
pending="$(pending_build)"
wanted="$(wanted_build)"
if [[ -z "$wanted" ]] && swap_waiting; then wanted="$pending"; fi
say "Builds: wanted ${wanted:-unknown}, staged ${staged:-none}, downloaded ${pending:-none}, installed ${installed:-none}"

if [[ -n "$staged" && ( -z "$wanted" || "$staged" == "$wanted" ) ]]; then
    :
elif [[ -n "$wanted" && "$pending" == "$wanted" ]]; then
    stage_from "$PENDING_APP"
elif [[ -z "$staged" || "$installed" == "$wanted" ]]; then
    stage_from "$SRC_APP"
else
    say "Build $wanted is not downloaded yet; Roblox fetches it while you play and the next launch uses it"
fi

sig="$(codesign -dv "$STAGED_APP" 2>&1 || true)"
if [[ "$sig" == *"runtime"* || "$(cat "$STAMP" 2>/dev/null)" != "$(build_of "$STAGED_APP")" ]]; then
    say "Signing Roblox $(build_of "$STAGED_APP") again"
    xattr -cr "$STAGED_APP"
    codesign --force --deep --sign "$SIGN_ID" "$STAGED_APP" 2>/dev/null || fail "Could not sign Roblox."
    build_of "$STAGED_APP" > "$STAMP"
fi

if swap_waiting; then
    printf '%s SUCCESS %s Install success\n' "$(date +%s)" "$$" > "$INSTALL_INFO"
    say "Marked Roblox's waiting update as installed"
fi

if [[ -f "$SETTINGS" ]] && grep -q '<int name="FramerateCap">-1</int>' "$SETTINGS"; then
    set_cap "$FPS"
fi

if [[ "${1:-}" == "--prepare-web" ]]; then
    say "Ready for web launch (target $FPS fps)"
    exit 0
fi

say "Launching Roblox (target $FPS fps)"
(
    trap '' HUP
    DYLD_INSERT_LIBRARIES="$DYLIB" UNCAPPED_FPS="$FPS" \
        exec "$STAGED_APP/Contents/MacOS/RobloxPlayer" "$@" >/dev/null 2>&1 </dev/null
) &
disown
say "Done. You can close this window."
