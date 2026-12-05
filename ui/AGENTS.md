# Warm-up menu app (ui/)

Swift package `WarmupMenu`. Targets: `WarmupCore` (logic, tested), `WarmupMenu` (the AppKit and SwiftUI app), `WarmupCoreTests`. macOS 26 or later; Swift tools 6.2, Swift 6 language mode. Dependencies: none.

## Build and test

- Build: `swift build` in this folder.
- Test: `Scripts/test.sh` or `swift test`. All tests must pass.
- Also run, on its own: `xcrun swift-format lint <changed files>`.
- `WarmupMenu --status` and `--json` read the live engine on the machine they run on. Tests never run them against a real installation.
- Stage the app: `Scripts/package_app.sh /ABSOLUTE/OUT`. It signs with the local "Warm-up Dev" certificate and stops if that certificate is missing (`--adhoc` is for CI only). It never installs or launches anything.
- After building or testing, delete `.build`.

## Style

- 4-space indent; `.swift-format` holds the settings. Lint only the files you changed; do not reformat untouched files.
- Logic goes in `WarmupCore` with a test; `WarmupMenu` stays thin.
- New SwiftUI models use `@Observable`. The existing `AppModel` is an `ObservableObject`: code that reads it uses `@EnvironmentObject` or `@ObservedObject`. macOS `Table` cells do not receive environment objects, so pass the model in as `@ObservedObject` (an earlier version crashed on the Accounts page).
- Every new user-facing string passes the plain-wording tests (`Fixes051`, `FixesTests`).
- Log with `os.Logger` (one subsystem, one category per area) and always through `Log.redact`; put a signpost around every engine read, child program and page build.
- A control that changes something without a dialog sends the value the user clicked (a `Binding` setter's new value), never a flip of the last value read.
- Standard components only (sidebar, toolbar, inspector, sheets); no glass on content; nothing important only on hover; every reading shows its age; anything computed says "estimate". UI tests cover only Core, so open every page of a new build before handing it over.

## Safety rules in code

- `WarmupCore` runs only the allowlisted engine commands (`EngineCommand`). Never add a shell or a free-form argument path.
- Never open, read, copy or write a sign-in file; never store a token; no Keychain items.
- No screen element ranks accounts, recommends one, or names the one with the most room. Facts per account are fine.
- No network request from the app's own code, except a future update check.
- Our files: folders 700, files 600, written to a new file and then swapped in.

## Contributions

- Third-party code keeps its notice in `NOTICE.md` and `LICENSES/`.
