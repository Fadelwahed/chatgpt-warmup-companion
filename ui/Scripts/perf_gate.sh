#!/bin/sh
# Perf gate (F0b D1). Run on the Mac only, never in CI (D42). It builds the release command once, then:
#  1. runs `warmctl status` and `warmctl status --json` 10 times each against a fixture snapshot in a
#     temporary home, timed from launch to exit; every run must finish under the command budget, and a
#     sandbox profile that forbids starting any child process makes a spawn fail the run;
#  2. times the core functions StatusCLI.render, GlanceBuilder.make and WeekSummary.make on
#     Tests/WarmupCoreTests/Fixtures/perf-large.json (median of 10 under the core budget).
# The budgets are written once, here. It exits non-zero on any miss. It never launches the app, never
# reads the real home's Warm-up files and never starts the engine.
# Usage: Scripts/perf_gate.sh
set -eu
COMMAND_BUDGET_SECONDS=0.3  # every run (TEST-AND-RELEASE 3b), no margin
CORE_BUDGET_MS=50           # median of 10 runs, each function (D68)
RUNS=10

UI=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$UI"
swift build -c release --product warmctl
BIN="$(swift build -c release --show-bin-path)/warmctl"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/warmup-perf.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
FAKE_HOME="$WORK/home"
FOLDER="$FAKE_HOME/Library/Application Support/local.warmup.menu"
mkdir -p "$FOLDER"
chmod 700 "$FOLDER"
cp "$UI/Tests/WarmupCoreTests/Fixtures/perf-large.json" "$FOLDER/status-snapshot.json"
cat > "$FOLDER/engine-binding.json" <<'JSON'
{"capabilityVersion":1,"engineBuild":"sha256:0000000000000000000000000000000000000000000000000000000000000000","installationId":"install_ui_fixture_01","nodePath":"/nonexistent/node","schemaVersion":1,"scriptPath":"/nonexistent/warmup.mjs"}
JSON
chmod 600 "$FOLDER/status-snapshot.json" "$FOLDER/engine-binding.json"

# The child-process guard: any fork or spawn under this profile fails.
PROFILE='(version 1) (allow default) (deny process-fork)'
# Two commands, so the shell must fork (a lone command is exec'd in place and proves nothing).
if sandbox-exec -p "$PROFILE" /bin/sh -c '/usr/bin/true; /usr/bin/true' >/dev/null 2>&1; then
    echo "FAIL the child-process guard let a child start; nothing was timed." >&2
    exit 1
fi
echo "guard: a child process is refused (checked)"

now() { perl -MTime::HiRes=time -e 'printf "%.6f\n", time'; }
FAILS=0
for args in "status" "status --json"; do
    i=1
    while [ "$i" -le "$RUNS" ]; do
        start=$(now)
        # $args is split on purpose: two fixed words at most.
        # shellcheck disable=SC2086
        if HOME="$FAKE_HOME" PATH=/usr/bin:/bin sandbox-exec -p "$PROFILE" "$BIN" $args >"$WORK/out" 2>"$WORK/err"; then rc=0; else rc=$?; fi
        end=$(now)
        elapsed=$(perl -e "printf '%.3f', $end - $start")
        ok=1
        [ "$rc" -eq 0 ] || ok=0
        [ ! -s "$WORK/err" ] || ok=0
        case "$args" in
            *--json*) grep -q '"source":"snapshot"' "$WORK/out" || ok=0 ;;
            *) head -1 "$WORK/out" | grep -q '^as of ' || ok=0 ;;
        esac
        if perl -e "exit($elapsed < $COMMAND_BUDGET_SECONDS ? 0 : 1)"; then :; else ok=0; fi
        if [ "$ok" = 1 ]; then
            echo "PASS warmctl $args run $i: ${elapsed}s"
        else
            echo "FAIL warmctl $args run $i: ${elapsed}s, exit $rc (budget ${COMMAND_BUDGET_SECONDS}s)"
            sed 's/^/  stderr: /' "$WORK/err"
            FAILS=$((FAILS + 1))
        fi
        i=$((i + 1))
    done
done

if WARMUP_PERF_GATE=1 WARMUP_PERF_BUDGET_MS=$CORE_BUDGET_MS swift test --filter PerfGate >"$WORK/core.log" 2>&1; then
    core=0
else
    core=$?
fi
grep '^PERF ' "$WORK/core.log" || true
if [ "$core" -ne 0 ] || ! grep -q 'PerfGate.*passed\|Suite PerfGate passed' "$WORK/core.log" || [ "$(grep -c '^PERF ' "$WORK/core.log")" -ne 3 ]; then
    echo "FAIL core functions (exit $core)"
    tail -20 "$WORK/core.log"
    FAILS=$((FAILS + 1))
else
    echo "PASS core functions (median of $RUNS under ${CORE_BUDGET_MS} ms each)"
fi

echo "$FAILS failed"
[ "$FAILS" -eq 0 ]
