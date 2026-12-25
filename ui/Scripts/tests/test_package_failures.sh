#!/bin/sh
# Failure-path checks for Scripts/package_app.sh. Each runs in a temporary OUT; a dummy Warm-up.app
# (and its .dSYM) must come through every failure byte for byte unchanged. `security` is replaced
# by a stub on PATH, so no check reads or changes the login keychain; the forced signing failure
# also stubs `codesign`. Usage: Scripts/tests/test_package_failures.sh
set -u
UI=$(cd "$(dirname "$0")/../.." && pwd -P)
SCRIPT="$UI/Scripts/package_app.sh"
BASE=$(mktemp -d "${TMPDIR:-/tmp}/warmup-package-test.XXXXXX")
trap 'chmod -R u+w "$BASE" 2>/dev/null; rm -rf "$BASE"' EXIT
FAILS=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILS=$((FAILS + 1)); }

# Stubs: `security` lists one valid "Warm-up Dev" identity and logs every call; `codesign` fails.
STUBS="$BASE/stubs"
FAILSIGN="$BASE/failsign"
mkdir -p "$STUBS" "$FAILSIGN"
cat > "$STUBS/security" <<'STUB'
#!/bin/sh
echo "security $*" >> "$WARMUP_TEST_LOG"
if [ "$1" = find-identity ]; then
    echo '  1) 0000000000000000000000000000000000000000 "Warm-up Dev"'
    echo '     1 valid identities found'
    exit 0
fi
exit 1
STUB
cat > "$FAILSIGN/codesign" <<'STUB'
#!/bin/sh
echo "codesign stub: forced failure" >&2
exit 1
STUB
chmod 755 "$STUBS/security" "$FAILSIGN/codesign"
export WARMUP_TEST_LOG="$BASE/security.log"
: > "$WARMUP_TEST_LOG"

# A temporary OUT holding a dummy app and dSYM, plus a pristine copy to compare with.
new_out() {
    out="$BASE/$1/out"
    mkdir -p "$out/Warm-up.app/Contents/MacOS" "$out/Warm-up.app.dSYM"
    printf 'dummy plist %s\n' "$1" > "$out/Warm-up.app/Contents/Info.plist"
    printf 'dummy executable\n' > "$out/Warm-up.app/Contents/MacOS/WarmupMenu"
    printf 'dummy symbols\n' > "$out/Warm-up.app.dSYM/symbols"
    cp -Rp "$out" "$BASE/$1/pristine"
    echo "$out"
}
# Same contents, same file modes, and nothing else (no staging folder) left next to OUT.
modes() { (cd "$1" && find . -exec stat -f '%Sp %N' {} + | sort); }
unchanged() {
    diff -r "$BASE/$1/pristine" "$BASE/$1/out" >/dev/null \
        && [ "$(modes "$BASE/$1/pristine")" = "$(modes "$BASE/$1/out")" ] \
        && [ -z "$(ls -A "$BASE/$1" | grep -v -e '^out$' -e '^pristine$')" ]
}

# 1. An identity name that does not exist: stops before building; dummy unchanged.
OUT=$(new_out missing)
WARMUP_SIGN_IDENTITY="No Such Identity" PATH="$STUBS:$PATH" sh "$SCRIPT" "$OUT" > "$BASE/missing.log" 2>&1
rc=$?
if [ $rc -ne 0 ] && unchanged missing && grep -q 'Nothing was built or changed' "$BASE/missing.log" \
    && grep -q 'Code Signing to "Always Trust"' "$BASE/missing.log"; then
    pass "missing identity (exit $rc, dummy unchanged)"
else fail "missing identity (exit $rc)"; cat "$BASE/missing.log"; fi

# 2. --adhoc into an OUT that already holds Warm-up.app: refuses; dummy unchanged.
OUT=$(new_out adhoc-existing)
PATH="$STUBS:$PATH" sh "$SCRIPT" --adhoc "$OUT" > "$BASE/adhoc-existing.log" 2>&1
rc=$?
if [ $rc -ne 0 ] && unchanged adhoc-existing && grep -q 'must go to an empty folder' "$BASE/adhoc-existing.log"; then
    pass "--adhoc over an existing app (exit $rc, dummy unchanged)"
else fail "--adhoc over an existing app (exit $rc)"; cat "$BASE/adhoc-existing.log"; fi

# 3. A forced signing failure: exits non-zero; dummy unchanged; no staging folder left behind.
OUT=$(new_out signfail)
PATH="$FAILSIGN:$STUBS:$PATH" sh "$SCRIPT" "$OUT" > "$BASE/signfail.log" 2>&1
rc=$?
if [ $rc -ne 0 ] && unchanged signfail && grep -q 'forced failure' "$BASE/signfail.log"; then
    pass "forced signing failure (exit $rc, dummy unchanged)"
else fail "forced signing failure (exit $rc)"; cat "$BASE/signfail.log"; fi

# 4. The new app cannot be moved into OUT: exits non-zero; the old pair is put back unchanged. Signing
# is redirected to ad hoc by a `codesign` stub, so the keychain is not used.
SWAPFAIL="$BASE/swapfail-stubs"
mkdir -p "$SWAPFAIL"
cat > "$SWAPFAIL/codesign" <<'STUB'
#!/bin/sh
skip=0
for a in "$@"; do
    if [ "$skip" = 1 ]; then set -- "$@" -; skip=0; shift; continue; fi
    if [ "$a" = --sign ]; then skip=1; fi
    set -- "$@" "$a"; shift
done
exec /usr/bin/codesign "$@"
STUB
cat > "$SWAPFAIL/mv" <<'STUB'
#!/bin/sh
case "$1" in */.Warm-up-stage.*/Warm-up.app) case "$1" in */old/*) ;; *) echo "mv stub: forced failure" >&2; exit 1 ;; esac ;; esac
exec /bin/mv "$@"
STUB
chmod 755 "$SWAPFAIL/codesign" "$SWAPFAIL/mv"
mkdir -p "$BASE/swapfail-codesign"
cp "$SWAPFAIL/codesign" "$BASE/swapfail-codesign/codesign"
OUT=$(new_out swapfail)
PATH="$SWAPFAIL:$STUBS:$PATH" sh "$SCRIPT" "$OUT" > "$BASE/swapfail.log" 2>&1
rc=$?
if [ $rc -ne 0 ] && unchanged swapfail && grep -q 'the old one is put back' "$BASE/swapfail.log"; then
    pass "failed swap (exit $rc, old pair put back unchanged)"
else fail "failed swap (exit $rc)"; cat "$BASE/swapfail.log"; fi

# 5. The old dSYM cannot be moved aside (its folder is read-only): exits non-zero; the old app is
# put back and nothing is lost. Signing is redirected to ad hoc as in check 4.
OUT=$(new_out lockeddsym)
chmod 555 "$OUT/Warm-up.app.dSYM" "$BASE/lockeddsym/pristine/Warm-up.app.dSYM"
PATH="$BASE/swapfail-codesign:$STUBS:$PATH" sh "$SCRIPT" "$OUT" > "$BASE/lockeddsym.log" 2>&1
rc=$?
if [ $rc -ne 0 ] && unchanged lockeddsym && grep -q 'the old one is put back' "$BASE/lockeddsym.log"; then
    pass "old dSYM cannot be moved aside (exit $rc, old pair unchanged)"
else fail "old dSYM cannot be moved aside (exit $rc)"; cat "$BASE/lockeddsym.log"; fi

# 6. --adhoc into an OUT that holds only old symbols: refuses; they stay unchanged.
OUT="$BASE/adhoc-dsym/out"
mkdir -p "$OUT/Warm-up.app.dSYM"
printf 'dummy symbols\n' > "$OUT/Warm-up.app.dSYM/symbols"
cp -Rp "$OUT" "$BASE/adhoc-dsym/pristine"
PATH="$STUBS:$PATH" sh "$SCRIPT" --adhoc "$OUT" > "$BASE/adhoc-dsym.log" 2>&1
rc=$?
if [ $rc -ne 0 ] && unchanged adhoc-dsym; then
    pass "--adhoc over lone old symbols (exit $rc, unchanged)"
else fail "--adhoc over lone old symbols (exit $rc)"; cat "$BASE/adhoc-dsym.log"; fi

# 7. --adhoc into an empty OUT: exit 0, warning, an ad-hoc signed bundle with matching dSYM; the
# keychain tool is never called in ad-hoc mode.
: > "$WARMUP_TEST_LOG"
OUT="$BASE/adhoc-empty/out"
mkdir -p "$OUT"
PATH="$STUBS:$PATH" sh "$SCRIPT" --adhoc "$OUT" > "$BASE/adhoc-empty.log" 2>&1
rc=$?
if [ $rc -eq 0 ] && grep -q 'must not be installed' "$BASE/adhoc-empty.log" \
    && codesign -dv "$OUT/Warm-up.app" 2>&1 | grep -q '^Signature=adhoc' \
    && [ "$(dwarfdump --uuid "$OUT/Warm-up.app/Contents/MacOS/WarmupMenu" | awk '{print $2}')" = \
        "$(dwarfdump --uuid "$OUT/Warm-up.app.dSYM" | awk '{print $2}')" ] \
    && [ ! -s "$WARMUP_TEST_LOG" ] && [ -z "$(ls -A "$BASE/adhoc-empty" | grep -v '^out$')" ]; then
    pass "--adhoc into an empty folder (exit 0, ad-hoc signed, dSYM UUID matches, no keychain call)"
else fail "--adhoc into an empty folder (exit $rc)"; cat "$BASE/adhoc-empty.log" "$WARMUP_TEST_LOG"; fi

# 8. The helper and the licences are inside the ad-hoc app from check 7, the helper is signed, and the
# whole bundle passes a strict deep check.
APP="$BASE/adhoc-empty/out/Warm-up.app"
if [ -x "$APP/Contents/Helpers/warmctl" ] \
    && codesign -dv "$APP/Contents/Helpers/warmctl" 2>&1 | grep -q '^Signature=adhoc' \
    && codesign -dv "$APP/Contents/Helpers/warmctl" 2>&1 | grep -q '^Identifier=local.warmup.menu.warmctl$' \
    && codesign --verify --strict --deep "$APP" 2>/dev/null \
    && [ -f "$APP/Contents/Resources/swift-argument-parser.txt" ] && [ -f "$APP/Contents/Resources/Nameplate-MIT.txt" ] \
    && [ -d "$APP/Contents/Resources/WarmupMenu_WarmupCore.bundle" ]; then
    pass "helper inside the app and signed; licences and Core's resource bundle present"
else fail "helper inside the app and signed"; codesign -dv "$APP/Contents/Helpers/warmctl" 2>&1; ls -R "$APP/Contents" | head -40; fi

# 9. A --profiling build staged into a folder holding a daily Warm-up.app and its dSYM leaves both
# byte for byte unchanged, and makes the profiling app beside them. Signing is redirected to ad hoc
# as in check 4, so the keychain is not used.
OUT=$(new_out profiling)
PATH="$BASE/swapfail-codesign:$STUBS:$PATH" sh "$SCRIPT" --profiling "$OUT" > "$BASE/profiling.log" 2>&1
rc=$?
PROF="$OUT/Warm-up (Profiling).app"
pair_same() {
    for item in Warm-up.app Warm-up.app.dSYM; do
        diff -r "$BASE/profiling/pristine/$item" "$OUT/$item" >/dev/null || return 1
        [ "$(modes "$BASE/profiling/pristine/$item")" = "$(modes "$OUT/$item")" ] || return 1
    done
}
if [ $rc -eq 0 ] && pair_same && [ -d "$PROF" ] && [ -d "$OUT/Warm-up (Profiling).app.dSYM" ] \
    && codesign -d --entitlements - "$PROF" 2>/dev/null | grep -q 'get-task-allow' \
    && [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PROF/Contents/Info.plist")" = local.warmup.menu.profiling ] \
    && grep -q 'Never install it as the daily app' "$BASE/profiling.log" \
    && [ -z "$(ls -A "$BASE/profiling" | grep -v -e '^out$' -e '^pristine$')" ]; then
    pass "--profiling beside a daily app (exit 0, daily pair unchanged, get-task-allow, own identifier)"
else fail "--profiling beside a daily app (exit $rc)"; cat "$BASE/profiling.log"; fi

# 10. Two certificates with the same name: stops before building; dummy unchanged.
TWO="$BASE/two-identities"
mkdir -p "$TWO"
cat > "$TWO/security" <<'STUB'
#!/bin/sh
echo '  1) 0000000000000000000000000000000000000000 "Warm-up Dev"'
echo '  2) 1111111111111111111111111111111111111111 "Warm-up Dev"'
echo '     2 valid identities found'
STUB
chmod 755 "$TWO/security"
OUT=$(new_out twins)
PATH="$TWO:$PATH" sh "$SCRIPT" "$OUT" > "$BASE/twins.log" 2>&1
rc=$?
if [ $rc -eq 4 ] && unchanged twins && grep -q 'More than one' "$BASE/twins.log"; then
    pass "two certificates with one name (exit $rc, dummy unchanged)"
else fail "two certificates with one name (exit $rc)"; cat "$BASE/twins.log"; fi

# 11. What a power loss in the middle of the swap leaves: the old app only in the staging folder. The next
# run stops before building, names the place, and changes nothing.
OUT=$(new_out cutoff)
STAGED="$BASE/cutoff/.Warm-up-stage.abc123/old"
mkdir -p "$STAGED"
mv "$OUT/Warm-up.app" "$STAGED/Warm-up.app"
PATH="$STUBS:$PATH" sh "$SCRIPT" "$OUT" > "$BASE/cutoff.log" 2>&1
rc=$?
if [ $rc -eq 9 ] && grep -qF "$STAGED/Warm-up.app" "$BASE/cutoff.log" && [ ! -e "$OUT/Warm-up.app" ] \
    && diff -r "$BASE/cutoff/pristine/Warm-up.app" "$STAGED/Warm-up.app" >/dev/null; then
    pass "a run after a cut-off swap (exit $rc, names the old copy, nothing changed)"
else fail "a run after a cut-off swap (exit $rc)"; cat "$BASE/cutoff.log"; fi

# 12. A stop signal in the middle of the swap, and a second one while the old pair is being put back: the
# old pair still comes back unchanged. Signing is redirected to ad hoc as in check 4.
SIGNALS="$BASE/signal-stubs"
mkdir -p "$SIGNALS"
cp "$SWAPFAIL/codesign" "$SIGNALS/codesign"
cat > "$SIGNALS/mv" <<'STUB'
#!/bin/sh
case "$1" in
    */.Warm-up-stage.*/old/*) echo "second signal" >&2; kill -TERM "$PPID" ;;
    */.Warm-up-stage.*/Warm-up.app) echo "first signal" >&2; kill -TERM "$PPID" ;;
esac
exec /bin/mv "$@"
STUB
chmod 755 "$SIGNALS/mv"
OUT=$(new_out signals)
PATH="$SIGNALS:$STUBS:$PATH" sh "$SCRIPT" "$OUT" > "$BASE/signals.log" 2>&1
rc=$?
if [ $rc -eq 130 ] && unchanged signals && grep -q 'second signal' "$BASE/signals.log"; then
    pass "stopped twice during the swap (exit $rc, old pair put back unchanged)"
else fail "stopped twice during the swap (exit $rc)"; cat "$BASE/signals.log"; fi

# 13. Two output folders side by side, and only the first one's run was cut off, by a forced stop in the middle
# of the swap. A run for the second folder is not told anything about it; a run for the first folder, also
# with a slash at the end, stops and names both the copy and the right folder. The stub stops the script
# with a signal that it cannot catch, just as the new app would go in.
KILLS="$BASE/kill-stubs"
mkdir -p "$KILLS"
cp "$SWAPFAIL/codesign" "$KILLS/codesign"
cat > "$KILLS/mv" <<'STUB'
#!/bin/sh
case "$1" in */old/*) ;; */.Warm-up-stage.*/Warm-up.app) kill -KILL "$PPID"; exit 1 ;; esac
exec /bin/mv "$@"
STUB
chmod 755 "$KILLS/mv"
OUT=$(new_out pair)
SECOND="$BASE/pair/second"
mkdir -p "$SECOND"
PATH="$KILLS:$STUBS:$PATH" sh "$SCRIPT" "$OUT" > "$BASE/pair-cut.log" 2>&1
KEPT=$(ls -d "$BASE"/pair/.Warm-up-stage.*/old/Warm-up.app 2>/dev/null)
PATH="$FAILSIGN:$STUBS:$PATH" sh "$SCRIPT" "$SECOND" > "$BASE/pair-second.log" 2>&1
second=$?
PATH="$STUBS:$PATH" sh "$SCRIPT" "$OUT/" > "$BASE/pair-first.log" 2>&1
first=$?
if [ -n "$KEPT" ] && [ $first -eq 9 ] && grep -qF "$KEPT" "$BASE/pair-first.log" \
    && grep -qF "Move it back to $OUT" "$BASE/pair-first.log" && [ $second -ne 9 ] \
    && grep -q 'forced failure' "$BASE/pair-second.log" && ! grep -q 'cut off' "$BASE/pair-second.log"; then
    pass "a cut-off run beside another output folder (exit $first for its own folder only)"
else fail "a cut-off run beside another output folder (exit $first and $second)"; cat "$BASE"/pair-*.log; fi

echo "$FAILS failed"
[ "$FAILS" -eq 0 ]
