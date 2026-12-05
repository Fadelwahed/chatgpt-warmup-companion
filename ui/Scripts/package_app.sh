#!/bin/sh
# Stages Warm-up.app for local use. Bundle layout and LSUIElement setup adapted from Nameplate's
# Scripts/package_app.sh (MIT, Peter Steinberger, revision 2d6efa0354065d7dee875a0d2e9e5a57f715d8d4).
# Removed: bundled CLI helper, Sparkle framework and feed, URL scheme, upstream signing identity.
# The stable-identity switch, staging and debug-symbol checks follow the pattern of CodexBar's
# packaging scripts (MIT, Peter Steinberger); no code was copied.
#
# Usage: package_app.sh [--adhoc] /ABSOLUTE/OUT
# Signs with the local "Warm-up Dev" certificate and stops if it is missing; there is no silent ad-hoc
# fall back. --adhoc is for CI only: it never replaces an existing Warm-up.app and its result must not
# be installed. The bundle is built, signed and checked in a temporary folder next to OUT; the old app
# in OUT is replaced only after every step succeeded. It never installs, launches, or touches the
# engine, LaunchAgent, preferences or keychain items.
set -eu
ADHOC=0
if [ "${1:-}" = "--adhoc" ]; then
    ADHOC=1
    shift
fi
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
OUT=${1:-"$ROOT/.build/stage"}
case "$OUT" in /*) ;; *) echo "output must be absolute" >&2; exit 2 ;; esac
BUNDLE_ID=local.warmup.menu
VERSION=0.7.12
BUILD=29
# Test hooks: the identity name (failure-path checks only) and a build number for the identity check.
IDENTITY=${WARMUP_SIGN_IDENTITY:-"Warm-up Dev"}
if [ -n "${WARMUP_SIGN_IDENTITY:-}" ]; then
    echo "Signing identity overridden to \"$IDENTITY\" (for the failure-path checks only): do not keep this build." >&2
fi
if [ -n "${WARMUP_BUILD_NUMBER:-}" ]; then
    BUILD=$WARMUP_BUILD_NUMBER
    echo "Build number $BUILD: check build, do not keep." >&2
fi
APP="$OUT/Warm-up.app"
DSYM="$OUT/Warm-up.app.dSYM"

if [ "$ADHOC" = 1 ]; then
    if [ -e "$APP" ] || [ -e "$DSYM" ]; then
        echo "An ad-hoc build must go to an empty folder: $OUT already holds Warm-up.app or its symbols, left unchanged." >&2
        exit 3
    fi
    SIGN_AS=-
else
    if ! security find-identity -v -p codesigning | grep -F "\"$IDENTITY\"" >/dev/null; then
        echo "No \"$IDENTITY\" code-signing certificate in your keychain; create it as the README's \"Signing certificate\" section shows, then run this again. Nothing was built or changed." >&2
        exit 4
    fi
    SIGN_AS=$IDENTITY
fi

cd "$ROOT"
swift build -c release --product WarmupMenu
BIN="$(swift build -c release --show-bin-path)/WarmupMenu"

mkdir -p "$OUT"
STAGE=$(mktemp -d "$(dirname "$OUT")/.Warm-up-stage.XXXXXX")
OLD="$STAGE/old"
SWAPPED=0 NEW_APP_IN=0 NEW_DSYM_IN=0
# On any exit before the swap finished: only what this run moved into OUT is removed, then whatever
# was set aside goes back. If anything cannot be put back, the staging folder is kept and named.
cleanup() {
    set +e
    restored=1
    if [ "$SWAPPED" = 0 ]; then
        [ "$NEW_DSYM_IN" = 1 ] && rm -rf "$DSYM"
        [ "$NEW_APP_IN" = 1 ] && rm -rf "$APP"
        for item in Warm-up.app Warm-up.app.dSYM; do
            if [ -e "$OLD/$item" ] && ! { [ ! -e "$OUT/$item" ] && mv "$OLD/$item" "$OUT/$item"; }; then restored=0; fi
        done
    fi
    if [ "$restored" = 1 ]; then
        rm -rf "$STAGE"
    else
        echo "Could not put the old app back; it is kept in $OLD." >&2
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
NEW="$STAGE/Warm-up.app"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources"
cat > "$NEW/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Warm-up</string>
    <key>CFBundleDisplayName</key><string>Warm-up</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>WarmupMenu</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHumanReadableCopyright</key><string>Includes code adapted from Nameplate, MIT License, Copyright (c) 2026 Peter Steinberger.</string>
</dict>
</plist>
PLIST
plutil -lint "$NEW/Contents/Info.plist" >/dev/null
cp "$BIN" "$NEW/Contents/MacOS/WarmupMenu"
chmod 755 "$NEW/Contents/MacOS/WarmupMenu"
cp "$ROOT/NOTICE.md" "$ROOT/LICENSES/Nameplate-MIT.txt" "$ROOT/Resources/AppIcon.icns" "$NEW/Contents/Resources/"

# Debug symbols: they must carry DWARF and match the executable's UUID.
dsymutil "$BIN" -o "$STAGE/Warm-up.app.dSYM"
if ! dwarfdump --debug-info "$STAGE/Warm-up.app.dSYM" | grep -q DW_TAG_compile_unit; then
    echo "The debug symbols carry no DWARF; nothing in $OUT was changed." >&2
    exit 5
fi

codesign --force --sign "$SIGN_AS" --options runtime --identifier "$BUNDLE_ID" "$NEW"
codesign --verify --strict --verbose=1 "$NEW"

EXE_UUID=$(dwarfdump --uuid "$NEW/Contents/MacOS/WarmupMenu" | awk '{print $2}' | sort)
DSYM_UUID=$(dwarfdump --uuid "$STAGE/Warm-up.app.dSYM" | awk '{print $2}' | sort)
if [ -z "$EXE_UUID" ] || [ "$EXE_UUID" != "$DSYM_UUID" ]; then
    echo "The debug symbols do not match the executable ($EXE_UUID vs $DSYM_UUID); nothing in $OUT was changed." >&2
    exit 6
fi

# Swap: the old app and its symbols are moved aside, the new pair moved in, the old pair removed last.
mkdir "$OLD"
swap_failed() {
    echo "Could not swap the new app into $OUT; the old one is put back." >&2
    exit 7  # cleanup removes only what was moved in and moves the old pair back
}
if [ -e "$APP" ]; then mv "$APP" "$OLD/Warm-up.app" || swap_failed; fi
if [ -e "$DSYM" ]; then mv "$DSYM" "$OLD/Warm-up.app.dSYM" || swap_failed; fi
# Each flag is set before its move: OUT holds nothing of ours at that path until the move, so a
# cleanup after a failed or interrupted move removes nothing old.
NEW_APP_IN=1
mv "$NEW" "$APP" || swap_failed
NEW_DSYM_IN=1
mv "$STAGE/Warm-up.app.dSYM" "$DSYM" || swap_failed
SWAPPED=1
rm -rf "$OLD" || echo "The old app could not be removed from $OLD; the new one is in place." >&2

# Report lines; a missing line is not an error once the new app is in place.
codesign -dvvv "$APP" 2>&1 | grep -E '^(Authority|TeamIdentifier|CDHash)=' || true
shasum -a 256 "$APP/Contents/MacOS/WarmupMenu"
echo "dSYM UUID: $DSYM_UUID"
if [ "$ADHOC" = 1 ]; then
    echo "Ad-hoc build for CI: it must not be installed." >&2
else
    security find-certificate -c "$IDENTITY" -Z | grep -E '^SHA-256 hash:' || true
fi
