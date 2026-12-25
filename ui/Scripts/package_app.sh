#!/bin/sh
# Stages Warm-up.app for local use. Bundle layout and LSUIElement setup adapted from Nameplate's
# Scripts/package_app.sh (MIT, Peter Steinberger, revision 2d6efa0354065d7dee875a0d2e9e5a57f715d8d4).
# Removed: Sparkle framework and feed, URL scheme, upstream signing identity. The command line helper
# (warmctl, F0b) goes to Contents/Helpers/ and is signed with the same identity, CodexBar's way.
# The stable-identity switch, staging and debug-symbol checks follow the pattern of CodexBar's
# packaging scripts (MIT, Peter Steinberger); no code was copied.
#
# Usage: package_app.sh [--adhoc] [--profiling] /ABSOLUTE/OUT
# Signs with the local "Warm-up Dev" certificate and stops if it is missing; there is no silent ad-hoc
# fall back. --adhoc is for CI only: it never replaces an existing Warm-up.app and its result must not
# be installed. The bundle is built, signed and checked in a temporary folder next to OUT; the old app
# in OUT is replaced only after every step succeeded. It never installs, launches, or touches the
# engine, LaunchAgent, preferences or keychain items.
# --profiling makes "Warm-up (Profiling).app" instead: the get-task-allow entitlement (so Instruments can
# attach) and its own bundle identifier, signed with the same identity. It is never installed as the
# daily app and never shipped, and it never touches a Warm-up.app or its symbols in OUT.
set -eu
ADHOC=0
PROFILING=0
while [ $# -gt 0 ]; do
    case "$1" in
        --adhoc) ADHOC=1; shift ;;
        --profiling) PROFILING=1; shift ;;
        *) break ;;
    esac
done
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
OUT=${1:-"$ROOT/.build/stage"}
case "$OUT" in /*) ;; *) echo "output must be absolute" >&2; exit 2 ;; esac
BUNDLE_ID=local.warmup.menu
VERSION=0.7.13
BUILD=30
HELPER=warmctl
APP_NAME=Warm-up.app
DISPLAY_NAME=Warm-up
if [ "$PROFILING" = 1 ]; then
    BUNDLE_ID=local.warmup.menu.profiling
    APP_NAME="Warm-up (Profiling).app"
    DISPLAY_NAME="Warm-up (Profiling)"
fi
# Test hooks: the identity name (failure-path checks only) and a build number for the identity check.
IDENTITY=${WARMUP_SIGN_IDENTITY:-"Warm-up Dev"}
if [ -n "${WARMUP_SIGN_IDENTITY:-}" ]; then
    echo "Signing identity overridden to \"$IDENTITY\" (for the failure-path checks only): do not keep this build." >&2
fi
if [ -n "${WARMUP_BUILD_NUMBER:-}" ]; then
    BUILD=$WARMUP_BUILD_NUMBER
    echo "Build number $BUILD: check build, do not keep." >&2
fi
APP="$OUT/$APP_NAME"
DSYM="$OUT/$APP_NAME.dSYM"

if [ "$ADHOC" = 1 ]; then
    if [ -e "$APP" ] || [ -e "$DSYM" ]; then
        echo "An ad-hoc build must go to an empty folder: $OUT already holds $APP_NAME or its symbols, left unchanged." >&2
        exit 3
    fi
    SIGN_AS=-
else
    # The certificate's own fingerprint, so a second one with the same name can never sign by accident.
    SIGN_AS=$(security find-identity -v -p codesigning | grep -F "\"$IDENTITY\"" | awk '{print $2}' | sort -u)
    if [ -z "$SIGN_AS" ]; then
        echo "No \"$IDENTITY\" code-signing certificate in your keychain; create it as the README's \"Signing certificate\" section shows, then run this again. A new self-signed certificate stays hidden from this check until it is trusted: in Keychain Access open the certificate, then Trust, and set Code Signing to \"Always Trust\". Nothing was built or changed." >&2
        exit 4
    fi
    if [ "$(printf '%s\n' "$SIGN_AS" | wc -l)" -ne 1 ]; then
        echo "More than one \"$IDENTITY\" certificate is in your keychain, so it is not clear which one to use. Remove or rename the others in Keychain Access, then run this again. Nothing was built or changed." >&2
        exit 4
    fi
fi

# The output folder under its one real name, so "out", "out/" and a link to it are the same folder.
real_out() {
    if [ -d "$OUT" ]; then (cd "$OUT" && pwd -P)
    elif [ -d "$(dirname "$OUT")" ]; then printf '%s/%s\n' "$(cd "$(dirname "$OUT")" && pwd -P)" "$(basename "$OUT")"
    else printf '%s\n' "$OUT"; fi
}
OUT_REAL=$(real_out)

# A run cut off by a power loss or a forced quit cannot clean up: the old app then waits in its staging
# folder. Say so before anything else is built.
# Each staging folder says in "for" which output folder it belongs to; one of another folder is not ours.
for left in "$(dirname "$OUT")"/.Warm-up-stage.*/old/*; do
    if [ -e "$left" ]; then
        owner="$(dirname "$(dirname "$left")")/for"
        if [ ! -f "$owner" ]; then
            echo "An earlier run was cut off and kept an old copy here: $left. It does not say which folder it came from. Move it back to the folder where it is missing, or delete that staging folder, then run this again. Nothing was built or changed." >&2
            exit 9
        fi
        [ "$(cat "$owner")" = "$OUT_REAL" ] || continue
        echo "An earlier run was cut off and kept the old copy here: $left. Move it back to $OUT if it is missing there, or delete that staging folder, then run this again. Nothing was built or changed." >&2
        exit 9
    fi
done

cd "$ROOT"
swift build -c release --product WarmupMenu
swift build -c release --product "$HELPER"
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/WarmupMenu"
# Core's resource bundle (the String Catalog) goes to Contents/Resources. The app finds it there as its
# main bundle's resources; the helper is its own main bundle, so CatalogText.candidates also looks in the
# enclosing app's Contents/Resources (D80).
CORE_BUNDLE="$BIN_DIR/WarmupMenu_WarmupCore.bundle"
if [ ! -d "$CORE_BUNDLE" ]; then
    echo "Core's resource bundle is missing from the build ($CORE_BUNDLE); nothing in $OUT was changed." >&2
    exit 8
fi

mkdir -p "$OUT"
OUT_REAL=$(real_out)
STAGE=$(mktemp -d "$(dirname "$OUT")/.Warm-up-stage.XXXXXX")
printf '%s\n' "$OUT_REAL" > "$STAGE/for"
OLD="$STAGE/old"
SWAPPED=0 NEW_APP_IN=0 NEW_DSYM_IN=0
# On any exit before the swap finished: only what this run moved into OUT is removed, then whatever
# was set aside goes back. If anything cannot be put back, the staging folder is kept and named.
# A second Ctrl-C must not stop the putting back, so signals are ignored here.
cleanup() {
    trap '' INT TERM HUP
    set +e
    restored=1
    if [ "$SWAPPED" = 0 ]; then
        [ "$NEW_DSYM_IN" = 1 ] && rm -rf "$DSYM"
        [ "$NEW_APP_IN" = 1 ] && rm -rf "$APP"
        for item in "$APP_NAME" "$APP_NAME.dSYM"; do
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
trap 'trap "" INT TERM HUP; exit 130' INT TERM HUP
NEW="$STAGE/$APP_NAME"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources" "$NEW/Contents/Helpers"
cat > "$NEW/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${DISPLAY_NAME}</string>
    <key>CFBundleDisplayName</key><string>${DISPLAY_NAME}</string>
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
cp "$ROOT/NOTICE.md" "$ROOT/LICENSES/Nameplate-MIT.txt" "$ROOT/LICENSES/swift-argument-parser.txt" "$ROOT/Resources/AppIcon.icns" "$NEW/Contents/Resources/"
cp -R "$CORE_BUNDLE" "$NEW/Contents/Resources/"
cp "$BIN_DIR/$HELPER" "$NEW/Contents/Helpers/$HELPER"
chmod 755 "$NEW/Contents/Helpers/$HELPER"

# Debug symbols: they must carry DWARF and match the executable's UUID.
dsymutil "$BIN" -o "$STAGE/$APP_NAME.dSYM"
if ! dwarfdump --debug-info "$STAGE/$APP_NAME.dSYM" | grep -q DW_TAG_compile_unit; then
    echo "The debug symbols carry no DWARF; nothing in $OUT was changed." >&2
    exit 5
fi

# The helper first, with the same identity, then the app that seals it.
codesign --force --sign "$SIGN_AS" --options runtime --identifier "$BUNDLE_ID.$HELPER" "$NEW/Contents/Helpers/$HELPER"
if [ "$PROFILING" = 1 ]; then
    ENTITLEMENTS="$STAGE/profiling.entitlements"
    cat > "$ENTITLEMENTS" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.get-task-allow</key><true/>
</dict>
</plist>
ENT
    codesign --force --sign "$SIGN_AS" --options runtime --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" "$NEW"
else
    codesign --force --sign "$SIGN_AS" --options runtime --identifier "$BUNDLE_ID" "$NEW"
fi
codesign --verify --strict --verbose=1 "$NEW"

EXE_UUID=$(dwarfdump --uuid "$NEW/Contents/MacOS/WarmupMenu" | awk '{print $2}' | sort)
DSYM_UUID=$(dwarfdump --uuid "$STAGE/$APP_NAME.dSYM" | awk '{print $2}' | sort)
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
if [ -e "$APP" ]; then mv "$APP" "$OLD/$APP_NAME" || swap_failed; fi
if [ -e "$DSYM" ]; then mv "$DSYM" "$OLD/$APP_NAME.dSYM" || swap_failed; fi
# Each flag is set before its move: OUT holds nothing of ours at that path until the move, so a
# cleanup after a failed or interrupted move removes nothing old.
NEW_APP_IN=1
mv "$NEW" "$APP" || swap_failed
NEW_DSYM_IN=1
mv "$STAGE/$APP_NAME.dSYM" "$DSYM" || swap_failed
SWAPPED=1
rm -rf "$OLD" || echo "The old app could not be removed from $OLD; the new one is in place." >&2

# Report lines; a missing line is not an error once the new app is in place.
codesign -dvvv "$APP" 2>&1 | grep -E '^(Authority|TeamIdentifier|CDHash)=' || true
shasum -a 256 "$APP/Contents/MacOS/WarmupMenu"
echo "dSYM UUID: $DSYM_UUID"
if [ "$PROFILING" = 1 ]; then
    echo "Profiling build ($APP_NAME, get-task-allow): for Instruments only. Never install it as the daily app and never ship it."
fi
if [ "$ADHOC" = 1 ]; then
    echo "Ad-hoc build for CI: it must not be installed." >&2
else
    security find-certificate -c "$IDENTITY" -Z | grep -E '^SHA-256 hash:' || true
fi
