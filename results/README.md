# Acceptance results

Hand-recorded runs of the GDBLE acceptance rig. Automated runs write their own result files next to this one.

## Runs

| Date | Platform | Godot | Addon pin | Peripheral revision | Summary |
|---|---|---|---|---|---|
| 2026-11-27 | macOS 26 arm64 (export only) | 4.7.2 and 4.2.2 | `ecae959` | n/a | Export check: `Info.plist` carries `NSBluetoothAlwaysUsageDescription` on both engines, bundle ad-hoc signed and verified. See Notes. |
| pending owner hardware run | macOS (exported app) | 4.7.2 | `ecae959` | `btleplug-test` on the Pico W | Explore smoke run: scan, connect, read `...0201`, write/read `...0205`, subscribe `...0302` then write `...0101`, disconnect; UI in English. Not yet run. |
| pending owner hardware run | macOS (Godot editor) | 4.2.2 / 4.7.2 | `ecae959` | `btleplug-test` on the Pico W | Run from the editor (spec 7.10): record works / crash / denied. Not yet run. |

## Notes

### Addon provenance

`python3 tools/fetch_addon.py` writes `godot/app/pin.json` next to the installed addon. Its `commit` is the locked commit in commit mode, the workflow run's `headSha` (from `gh run view <run_id> --json headSha`) in artifact mode, and null for an unpinned `--path` install. P3's results take `addon.source_commit` from it.

### Mode switches

- A tab switch tears the old mode down before it builds the next one: `AppMode.shutdown()` stops scanning and waits up to 3 s for connected devices to report `disconnected`, then the shell frees the mode.
- Freeing a real GDBLE `BluetoothManager` joins its core worker thread inside the engine's free, on the main thread, so **the UI can stall for up to that join time**. GDBLE bounds the join at 2.1 s: a 2 s cleanup budget (`CoreOptions.shutdown_timeout`) plus 0.1 s to stop its async runtime (fork source at `ecae959`). An idle manager frees in about 0.1 ms.
- The shell's `teardown_limit_s` (6 s) budgets both: the worst case is 3 s + 2.1 s.

### Vendored debugger test

- **Known-failing (pre-existing upstream):** on Godot 4.7.2, upstream's `_layouts` assertion fails: `SCRIPT ERROR: Assertion failed.` at `res://debugger/tests/debugger_test.gd:285` (`view.current_label.get_global_rect().end.x <= dimensions.x`). Upstream's own demo at `ecae959` fails it in the same way (line 282 there). Godot 4.2.2 passes it. Repro: `godot --headless --path godot --script res://debugger/tests/debugger_test.gd 2>&1 | grep -A1 'SCRIPT ERROR'` with Godot 4.7.2.
- A failed `assert` only ends the awaited call, so the script still prints `GDBLE debugger test passed.` and exits 0. CI's debugger step therefore also fails on any `SCRIPT ERROR` in its log (`tools/check_script_errors.py`), except that one location on 4.7.2.

### macOS export

Export with `python3 tools/macos_export.py --godot <path to Godot binary>`, after `python3 tools/fetch_addon.py`: the tool refuses to export without `godot/app/pin.json`, and it writes `godot/app/build_commit.txt` (`git rev-parse --short HEAD`) itself before exporting. The app lands in `build/macos/GDBLE Acceptance.app`.

- macOS kills an app that touches Bluetooth without `NSBluetoothAlwaysUsageDescription` in its `Info.plist`.
- Godot 4.2.2 has no `application/additional_plist_content` export option, so its export silently drops the string. Godot 4.3 and later have the option (it is in the 4.3 binary), and the 4.7.2 export keeps the key end to end. `tools/macos_export.py` exports, inserts the key from the preset only when it is missing, re-signs ad-hoc (`codesign --force --deep --sign -`), then verifies the signature and the key.
- Re-signing without `--options runtime` drops the hardened runtime that Godot's export applies. Its library validation would otherwise refuse the addon's ad-hoc dylib.
- **The baseline app is the Godot 4.7.2 export.** A 4.2.2 universal export copies only `libgdble.macos.x86_64.dylib` into `Contents/Frameworks`, so on Apple silicon it fails with "GDExtension dynamic library not found: addons/gdble/libgdble.macos.arm64.dylib". The 4.7.2 export bundles both dylibs and loads the extension. The project is still authored in 4.2.2, and all tests run on both engines.
- A 4.2.2 `architecture="arm64"` export is no workaround: it fails with "Requested template binary godot_macos_release.arm64 not found", as the 4.2.2 macOS template is universal only.
- 4.7.2 refuses a universal or arm64 export unless `rendering/textures/vram_compression/import_etc2_astc` is on; `godot/project.godot` enables it.
- Every preset (macOS, iOS, Linux x86_64, Linux arm64, Windows x86_64) carries `include_filter="app/pin.json, app/build_commit.txt, addons/gdble/BUILD_INFO.json, checks/known_failing.json"`; the four files are inside the exported `.pck`. `tools/tests/test_macos_export.py` enforces this for every preset.
- Exporting with 4.7.2 writes untracked `*.uid` files and `godot/icon.svg.import`. They are gitignored (`godot/**/*.uid`, `godot/**/*.import`).

### Other export presets and CI

- **iOS.** `application/export_project_only=true` (an Xcode project, no signing), bundle identifier `io.github.fingerskier.gdble-acceptance`, and `application/app_store_team_id="ABCDE12345"`, a placeholder: the owner sets the real team in Xcode before a device build. `application/additional_plist_content` is empty on purpose, so that C01 can show `NSBluetoothAlwaysUsageDescription` came from GDBLE's own export plugin. The iOS export's `Info.plist` is `build/ios/GDBLEAcceptance/GDBLEAcceptance-Info.plist`.
- **`NSLocalNetworkUsageDescription`.** Send to the LAN collector needs it on iOS 14+: without it the local-network prompt has no text. It comes from this app's own iOS-only export plugin, `godot/addons/acceptance_export/` (enabled in `project.godot`), never from `additional_plist_content`. It adds the key the way GDBLE's plugin adds its own: `add_apple_embedded_platform_plist_content` on Godot 4.5+, `add_ios_plist_content` before, chosen with `has_method`. Godot's `HTTPRequest` opens its own sockets rather than `NSURLSession`, so App Transport Security does not apply to the collector's plain HTTP; the local-network prompt does. The plugin's decisions are unit-tested (`godot/tests/test_ios_export_plugin.gd`); the plugin class itself can only be created inside the editor, so a real export checks it, and C01 does that in CI.
- **Export directories.** Godot does not create the export's target folder: `mkdir -p build/<platform>` first, as CI does.
- **CI jobs (spec 7.9).** `c02` runs `--suite=ci` on ubuntu, windows, macos and `ubuntu-24.04-arm` with Godot 4.2.2 and 4.7.2, on runners without Bluetooth: T00 passes and adapter initialization must fail cleanly. On `macos-latest` the editor binary has no `NSBluetoothAlwaysUsageDescription`, so macOS may kill the run; CI then reruns `--checks=T00` and annotates the run as load-only. `export-linux-arm64` and `c04` (the export loads headless on an arm64 runner) and `c01` (iOS `Info.plist` keys) skip with a notice while the pinned addon has no Linux arm64 library or iOS slices; `tools/ci_has_target.py --target TRIPLE` makes that call from the addon's `BUILD_INFO.json`. CI never runs a hardware check, and it fetches the addon with `GH_TOKEN` for artifact mode.

## Reading results

### Result codes

A check result's `error_code` is GDBLE's own code, passed through unchanged, or one of the harness's: `HARNESS_TIMEOUT` (no terminal event in time), `PERIPHERAL_NOT_FOUND`, `SKIPPED_REQUIREMENT` (a check needs something the run lacks, such as the second unit), `HARNESS_ERROR` and `MISMATCH` (`CheckResult.HARNESS_CODES`). Results never carry the host adapter's address (R-P3-26, corrected by R-P3-46): of each adapter info, T01 records only `{name, address_present, address_null}` in `detail.adapter` and `detail.adapter_info`, the name and whether the `address` key is there and null, and its problem lines name only the info's keys. GDBLE `ecae959` always reports a null address (`AdapterInfo::new(name, None)`, `src/backend.rs:299`); the guard is for a candidate addon that reports one. The address's form is no pass condition, only the key's presence (spec 7.5). A peripheral's address may appear, since it identifies the rig across runs.

On Godot 4.2.2 a run that abandons a check after a timeout leaves that check's coroutine suspended, and 4.2.2 reports it at exit as "ObjectDB instances leaked" and "Resources still in use" (R-P3-19). It is a known Godot 4.2 limitation: 4.7.2 is clean, and `tools/check_script_errors.py` does not count these lines.

### Pass bar and known-failing checks

A check passes with at least 9 of its 10 runs; T21 needs 48 of 50 cycles and T19 3 of 3. A candidate platform may be one pass below macOS.

Every results line carries `detail.session`, an id unique per invocation: the UTC start time and random hex, one per CLI run, per Run in the Checks tab, and per manual-check Record (R-P3-47). So the collector's exact-text dedupe (R-P3-40) keeps two invocations' lines however alike they are, and a re-send still adds nothing. The bar is judged per invocation, as the harness judges it (R-P3-15): `tools/summarize.py` and the Results tab evaluate it per (check, session), and `bar met` means every session met its bar, so one invocation's 2/3 of T19 is not hidden by three others' 3/3 (`passes/runs` still adds every line up). Lines without a session, from older files, count as one session per file. `godot/checks/known_failing.json` maps a check id to its issue link or reason: those checks are left out of the 9/10 rule and the exit code but are still listed (spec 7.8). The file is `{}` until a hardware run confirms a defect that also fails on the macOS baseline.

### Notes on single checks

- **T09.** The stream is judged over its whole 30 s window, not only between the samples that came (FW-1): `detail.stream` records `expected` (the 600 the window holds) and `coverage`, and fewer than 540 fail even when they came cleanly at 20 Hz, as after a stall or a late start. GDBLE stops a device's notifications when its outbound buffer overflows (`src/core/notifications.rs:230-236`): it emits an unsolicited `notification/failed` with `EVENT_OVERFLOW`, and nothing arrives after it. Every such event in the window is in `detail.notification_failures`, with its code, message and `at_ms` into the window.
- **T11.** Its before-window is a count in the window, never a rate: at least 10 of the 20 samples a 1 s window holds (`detail.before`, `detail.before_expected`).
- **T17.** A read cut off by the drop may end with any GDBLE failure code (R-P3-35): on CoreBluetooth `READ_FAILED`, from GDBLE itself `CANCELLED` or `NOT_CONNECTED`. The check fails only on no terminal event, a harness code or a wrong value. `detail.reads` records each read's code, so the stacks can be compared.
- **T19.** On CoreBluetooth the plain connect fails because btleplug forgot the peripheral after the disconnect (R-P3-12), not because of the silence. The check still tests GDBLE's connection-failure contract: a code within 35 s, `connection_failed`, no stuck state, and recovery (R-P3-31).
- **T20.** Violations are lines of `detail.violations`, formatted `client N (origin): id X (operation, source): k terminal events`. Clients are numbered in audit order: the `retired` ones (freed in good order) oldest first, then the `abandoned` ones (abandoned at a timeout or Stop) oldest first, then the `session` client. An abandoned client's requests in flight never got a terminal event, by design (R-P3-17), so a request with none is exempt there; more than one, or a terminal event nobody asked for, is still a violation (R-P3-50, FW-3). `detail.abandoned` counts the abandoned clients audited.
- **T21.** The budget is 1200 s, 50 cycles at 24 s each. A healthy cycle takes about 1 to 5 s, so read `detail.slowest_cycle_ms` against 24 s: a cycle whose resighting goes unreported takes 11 to 15 s, which leaves only a 1.6 times margin.
- **T22.** It is `SKIPPED_REQUIREMENT` without a second unit. It requires each device's `rw/counter_read` to rise by exactly 1 per read (R-P3-36), so a read that landed on the other unit fails it even where the counts still rise. The two units stream with sample lengths of their own (20 and 12 bytes, `T22.LENGTHS`), and every sample must have its unit's length, so a stream GDBLE published under the other unit's address, or under both, fails and names the unit (R-P3-49): see `detail.streams.<address>.length` and `wrong_length`. Each stream must also fill its 5 s window, at least 80 of 100 samples (FW-1).
- **T23.** It scans on fresh Managers, because GDBLE merges advertisement fields per address for a Manager's lifetime (`src/core/lifecycle.rs:15-30`) and API_CONTRACT.md's "Ownership and cache lifetime" says a fresh Manager knows only what it sees. On BlueZ, bluetoothd caches UUIDs and service data across Managers, so T23 may pass there without discriminating. That is a hardware watch item for the Pi.
- **Reconnects without a sighting (R-P3-30).** After a disconnect the checks reconnect only after a fresh scan sighting (R-P3-12). When the scan reports none but the Manager knew the address, `reconnect_device` makes one connect anyway and counts it in `detail.reconnects_without_sighting`. The predicted cause on CoreBluetooth is a stale peripheral: GDBLE's cache-first `peripheral()` (`backend.rs:138-140`), the snapshot of the cached object (`:317`) and notifications from it (`:459-463`), `core.rs:1167-1171` dropping an equal `DeviceInfo` with `known_devices` cleared only at `:1413`, and btleplug 0.12 removing the peripheral on disconnect (`corebluetooth/internal.rs:815`) and creating a new one on rediscovery (`adapter.rs:58-72`). Predicted effects on the same Manager after a disconnect: the rediscovery goes unreported, the connect works, and notifications on the new link are lost. This is unverified on hardware and a T9 watch item: when a result carries the count, read T22 and the notification checks (T09 to T11, T14) with it in mind. The source citations are also in the `reconnect_device` doc comment in `godot/checks/ble_client.gd`.
- **A lost peripheral (R-P3-33).** Once the peripheral is gone, each remaining check's preparation can take up to about 45 s (the 10 s scan plus GDBLE's 30 s connect deadline, plus cleanup) before it reports `PERIPHERAL_NOT_FOUND`. Nothing hangs; the Checks tab has Stop.
