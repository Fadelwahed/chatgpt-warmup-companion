# Changelog

Notable changes to Warm-up: the engine (`warmup.mjs` and its modules) and the menu-bar app (`ui/`). Full release notes: app versions in [`ui/README.md`](ui/README.md), engine versions in [`docs/ENGINE-REFERENCE.md`](docs/ENGINE-REFERENCE.md).

## Unreleased

### Engine 1.3.0-offline

- `history` rows carry the stored `usage` (both windows and `observedAt`) when it is complete and in range; skipped rows never do (feature `history_usage`).
- `status.next.occurrence` is 1 or 2 when the next admission is a local minute that happens twice in a fall-back hour, and absent otherwise.
- `history --limit N` returns up to N rows, 1 to 500 (default 50); any other value is refused with `bad_limit`.
- `lastSlotOutcome.admission` (and the slot explanation's `claim.admission`) give the minute the batch was admitted, so a moved slot can be named after its date leaves the projection (feature `outcome_admission`).
- A scheduled batch whose sends failed on the network before anything was sent (`transport_before_send`, `dispatched: false`) books one later retry for those accounts 10 minutes after the admission, runnable for 20 minutes under every normal batch gate, once only and never for manual runs; an account that sent anything after its failed row (a manual run included) is left out, and with none left the retry is dropped as `retry_gate_manual_since`; it is kept inside the slot claim, so engine 1.2.6 still loads the state (`status.retryPending`, `retry` in `schedule inspect --slot`, `retry: true` history rows).

- Engine 1.2.6-offline: `schedule inspect --days N` projects up to 28 days (1 to 28); plain `schedule inspect`, previews and `status` keep 7.
- Engine 1.2.5-offline: a batch holds `caffeinate -s -i` instead of `-i`, which asks macOS to keep the Mac awake on the charger; nothing changes on battery. Whether it carries a lid-closed batch is not yet checked.
- Engine 1.2.4-offline: a scheduled send that fails on DNS or the network before anything is sent is retried up to twice; the Mac is kept awake while a batch runs.
- `scripts/schedule-wakes.sh` books a one-time macOS wake 5 seconds into each warm-up of the next 28 days (one password prompt every 4 weeks; `--days N` for 1 to 28, `--dry-run`, `--cancel`), replacing only the wakes it booked before. Its closing line says how many days were booked and through which day.
- `scripts/wake-test.sh` tests whether a booked wake with the lid closed stays awake long enough for a warm-up: four `waketest` wakes, a detached watcher, and `--report` against `pmset -g log` (`--dry-run`, `--cancel`, `--self-test`).
- `scripts/wake-test.sh --quick`: one test wake with every hold at once, about 5 minutes per run.

### Scripts

- `scripts/repin-router.sh` re-pins codex-router after it updates itself; it stops on a changed pinned file unless given a review note.
- The repo pins codex-router 85491891, the revision reviewed on 26 Nov.

### App 0.7.14

- Help starts with "What's new": what changed in this version and the one before it.
- `warmctl` knows only Warm-up's own two app names (the daily app and the one for Instruments). Another app whose name merely starts the same is no longer taken for Warm-up, so `doctor` reports it.

### App 0.7.13

- New command line tool `warmctl` (inside the app at `Contents/Helpers/warmctl`): `status` prints the app's saved status with its age (with `--fresh`, or when there is no saved status it can use, it reads live and starts the engine read-only), plus `doctor`, `version` and `reads`; `--json`, `--pretty` and `--redact` on each. `status` exits 0 when it printed a state and 69 when it could not.
- The app saves its last verified status round as `status-snapshot.json` for the command.
- Settings › Advanced › "Install command line tool" links the command into a folder on the PATH without an administrator password, never replacing anything; Remove shows whenever that link is there and takes away only that link.
- `package_app.sh` signs with the certificate's fingerprint and stops when two have the same name; it also stops when an earlier run was cut off and kept the old app aside, and a second stop signal no longer interrupts putting the old app back.
- `ui/Scripts/perf_gate.sh` (Mac only), `package_app.sh --profiling`, a Keychain guard test, a Swift 6 mode test, a String Catalog in `WarmupCore`, and GitHub CI (build, Swift tests, swift-format lint, engine suite on Node 22).
- First package dependency: apple/swift-argument-parser 1.8.2 (Apache-2.0).

### App 0.7.12

- The app is signed with a local "Warm-up Dev" certificate instead of ad hoc, so macOS should keep "Open at login" and the notification permission across installs. `ui/Scripts/package_app.sh` stops if the certificate is missing, builds and checks the new app in a temporary folder before replacing the old one, and writes a matching `Warm-up.app.dSYM`; `--adhoc` is for CI only and never replaces an existing app.
- The app needs macOS 26 or later.
- The app logs through `os.Logger` with one redaction point and signposts around engine reads, child programs and page builds; debug builds log main-thread stalls over half a second.
- `Panes.swift` is split into one file per page; nothing on screen changes.

### App 0.7.11

- Last 7 days and the weekly report mark a retried time by the retry's result, so a retry that confirmed no longer shows "Had problems".
- A time's details add one line for its later retry: when it was due and how it ended, or why it did not run.
- `test/run.mjs` gives the whole engine suite 300 s instead of 120 s.
- `scripts/repin-router.sh --self-test` also checks a `config.json` that names a missing or a relative codex-router folder (16 checks).

### App 0.7.10

- Before the start day, the "Did it help?" headline reads "Not counting yet." instead of "No warm-up with usage data seen yet."
- `scripts/repin-router.sh` reads codex-router's folder from the engine's `config.json`; it no longer reads `CODEX_ROUTER_SOURCE`.

### App 0.7.9

- The "Did it help?" start date can be set up to 31 days ahead; until then Overview says when counting starts.

### App 0.7.8

- Settings > Measurement always shows the start date with Start; "Set Start Date…" there did nothing since 0.7.0.

### App 0.7.7

- The router block names the usual cause (Update or Restart in codex-router's menu) and the fix, running repin-router, in the headline note, the alert, the missed-time advice and Help.
- Opening Schedule reads the wake marks again; a time moved for today is labelled "today only"; the start-date picker closes with Settings.

### App 0.7.6

- The wake wording says a booked wake also works with the lid closed while the Mac is plugged in (27 Nov 08:00 check).

### App 0.7.5

- Help says the schedule-wakes script books wakes for 4 weeks at a time; the wake-expiry alert and the Schedule pane's wake note say "the next 4 weeks" instead of 7 days.

### App 0.7.4

- Wake wording from the 27 Nov lid-closed test: on battery with the lid closed the Mac sleeps again within seconds.

### App 0.7.3

- A time still to come no longer says the background job was not seen running; a time-off day's detail is headed "Skipped: time off".
- `--status` docs say an opened problem does not change the exit code.
- **Accounts and VoiceOver.** With every account turned off the table lists them instead of staying blank, and the lines under the table no longer describe a row that was just hidden. VoiceOver reads a week day with the same times its cells show when a time was moved for a day.

### App 0.7.2

- **Advice that matches what happened.** A missed time's advice, Schedule's wake line and Help say a booked wake needs the lid open; with the lid closed on battery it may last only seconds. The week's cause line says "at least N while the Mac was recorded asleep". Help says where to look when the menu-bar icon is missing.
- **`--status` agrees with the window.** Sends marked reviewed in the app no longer count in `--status` and `--json` (verdict, "Sends without a result" line, `unresolvedSends`, exit code); `unresolvedSends` now means unreviewed sends. The CLI also reads the last eight days of `history`, so Today's marks and the headline match the window; if that read fails it falls back to status alone.

### App 0.7.1

- **Date pickers.** The time-off and start-date pickers show the day in words beside them ("Fri 27 Nov"); the system field itself prints digits only.

### App 0.7.0

- **Honest headline.** After a missed or unconfirmed warm-up today has been seen, the headline reads "Next 13:10 · 1 missed today" instead of returning to "All good". Health shows how many of the last 7 days' warm-ups were confirmed.
- **Wakes on Schedule.** Each upcoming time shows whether a macOS wake is booked for it, one line says how far the bookings reach, and with alerts on one notification arrives the day before they run out.
- **Why warm-ups were missed.** The week shows one cause line; a missed time says what happened, whether it still applies and what to do; a blocked headline says since when.
- **Accounts.** Each reading shows when it was taken, an old one says "last seen Tue", turned-off accounts are tucked away, and the table and `--status` agree on blocked and cooling-down accounts.
- **Wording.** "Sends without a result" is the one name in the window, menu and `--status`. Days off read "Skipped: …" in every Schedule list. Measurement says "Decision period hasn't started." until a start date is set.
- **Menu bar.** A Schedule menu with "Warm Up Now…" and "Pause/Resume Scheduling…".
- **CLI.** The `verdict` text in `--status` and `--json` follows the new wording. In `--json`, keys and values other than `verdict` are unchanged; exit codes are unchanged.

### App 0.6.10

- **Alert when Router blocks Warm-up.** With alerts on, one notification as soon as the engine reports Router compatibility blocked (for example after a codex-router update), once per blocking episode, instead of only after a warm-up is skipped.

### App 0.6.9

- **One time for each warm-up everywhere.** The Overview headline, "Needs a look", "Warming up", the sends-without-result groups, `--status`/`--json` and alerts name a time moved for one day (`--today`) at the minute it runs, as Today does. Slot labels stay the key for clicks, acknowledgements, alerts and copied diagnostics.

### App 0.6.8

- **Today shows when warm-ups run.** Overview's Today cells, the menu's Today line and `WarmupMenu --status`/`--json` show a moved time at the minute it runs (13:10, not 13:00), in that order, as Schedule already did.

## App 0.6.7 (24 November 2026)

- **Pause reminder.** With alerts on, when scheduling has been paused for a day or more, the app posts one reminder, then at most one a day, until scheduling is resumed. Nothing is resumed automatically. Each new pause starts its own day.
- **Help.** Help › Warm-up Help (Cmd-?) opens a one-page guide: what a warm-up is, the accounts-you-own rule, when warm-ups run, what the marks mean, pausing (automatic warm-ups only; Warm Up Now still works), and what the app stores. The Help window keeps the app in the Dock and Cmd-Tab while it is open.

## App 0.6.6 and engine 1.2.3-offline (24 November 2026)

- App: copied slot summaries pass an allowlist. Saved alert state is scoped to the bound engine installation. The pending-alert limit is 256 KB.
- Engine: slot ledger rows expire by the slot's date, not by when they were written.

## Earlier

See the version sections in [`ui/README.md`](ui/README.md) (app 0.2 to 0.6.5) and [`docs/ENGINE-REFERENCE.md`](docs/ENGINE-REFERENCE.md) (engine 1.0 to 1.2.2).
