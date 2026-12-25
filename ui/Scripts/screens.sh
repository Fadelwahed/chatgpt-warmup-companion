#!/bin/sh
# Throwaway check, never merged: opens the real app on GitHub's Mac and photographs Help.
set -u
SRC=$(cd "$(dirname "$0")/.." && pwd -P)
W=$(mktemp -d "${TMPDIR:-/tmp}/screens.XXXXXX")
mkdir "$W/ui" "$W/out" && (cd "$SRC" && tar --exclude .build -cf - .) | tar -xf - -C "$W/ui"
sh "$W/ui/Scripts/package_app.sh" --adhoc "$W/out" > "$W/package.log" 2>&1 || { tail -20 "$W/package.log"; echo "SCREENS package failed"; exit 0; }
APP="$W/out/Warm-up.app"
echo "SCREENS version $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
"$APP/Contents/Helpers/warmctl" version | head -2
"$APP/Contents/Helpers/warmctl" doctor | grep -i strings
shot() {
    screencapture -x -o "$W/$1.png" || { echo "SCREENS $1 capture failed"; return; }
    sips -s format jpeg -s formatOptions 60 --resampleWidth 1400 "$W/$1.png" --out "$W/$1.jpg" >/dev/null
    echo "SHOT-BEGIN $1"; base64 -b 120 -i "$W/$1.jpg"; echo "SHOT-END $1"
}
ui() { osascript -e "tell application \"System Events\" to tell process \"WarmupMenu\" to $1" 2>&1; }
run() { # name, appearance
    defaults delete -g AppleInterfaceStyle 2>/dev/null
    osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $2"
    open "$APP"; sleep 6; open "$APP"; sleep 3
    ui 'set frontmost to true'
    if [ "$1" = light ]; then
        ui 'keystroke "?" using command down'; sleep 2
        echo "SCREENS after Command-?: $(ui 'get name of windows')"
        shot shortcut
        ui 'key code 53'; sleep 1
        echo "SCREENS Help menu: $(ui 'get name of menu items of menu 1 of menu bar item "Help" of menu bar 1')"
    fi
    ui 'click menu item "Warm-up Help" of menu 1 of menu bar item "Help" of menu bar 1'; sleep 2
    echo "SCREENS windows after menu: $(ui 'get name of windows')"
    ui 'perform action "AXRaise" of (first window whose name is "Warm-up Help")'; sleep 1
    shot "$1"
    [ "$1" = light ] || return 0
    ui 'get value of static texts of scroll area 1 of group 1 of (first window whose name is "Warm-up Help")' | sed 's/^/SCREENS reading order: /'
    echo "SCREENS elements: $(ui 'get entire contents of (first window whose name is "Warm-up Help")')"
    ui 'set size of (first window whose name is "Warm-up Help") to {100, 100}'; sleep 1
    echo "SCREENS smallest: $(ui 'get size of (first window whose name is "Warm-up Help")')"
    shot smallest
}
run light false; osascript -e 'tell application "Warm-up" to quit' ; pkill -x WarmupMenu; sleep 2
run dark true
kill "$(pgrep -x WarmupMenu)" 2>/dev/null
exit 0
