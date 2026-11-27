# GDBLE on iOS and 64-bit Raspberry Pi: upstream PRs and a Pico W acceptance rig

**Status:** design, pending approval · **Date:** 2026-11-26
**Repos:** [`fingerskier/GDBLE`](https://github.com/fingerskier/GDBLE) (fork of [`Fantety/GDBLE`](https://github.com/Fantety/GDBLE) at `ecae959`, v0.6.0) · [`fingerskier/GDBLE_acceptance`](https://github.com/fingerskier/GDBLE_acceptance) (this repo)
**Supersedes:** `/Users/fingerskier/dev/godot/GDBLE_Plan.md`. The good parts of that plan are carried forward here; where the two disagree, this document wins.

---

## 1. Intent

GDBLE is a Godot 4 GDExtension (Rust, godot-rust `gdext` 0.5.2, `btleplug` 0.12) that gives Godot apps the Bluetooth LE central role. Today it ships for Windows x86_64, Linux x86_64, macOS (x86_64 and arm64) and Android. **We want it to also run on iOS and on 64-bit Raspberry Pi (Pi 4 and Pi 5), and we want that support merged upstream.** If upstream declines, the fork becomes a standalone spin-off.

The owner has a specific downstream project in mind but hasn't described it, and doesn't need to: a **generic BLE scanner/controller app** is the test vehicle. That app should let a person scan, connect, browse services and characteristics, and read, write and subscribe. It should also run a repeatable automated pass against a known reference peripheral, so the PRs come with real-device numbers and not just "works on my phone".

**Success looks like:**
1. Two upstream PRs, one for Linux arm64 and one for iOS. Each carries CI, docs, and a link to committed acceptance results. Each is either merged or released from the fork.
2. An English scanner/controller app that works against real hardware on macOS (baseline), iOS, and a Pi 4/5 running 64-bit Pi OS.
3. A Pico W reference peripheral that anyone can reproduce: a $7 board, drag-and-drop firmware.
4. Automated check results with pass rates. iOS and Pi results are within the pass bar of the macOS baseline (section 7.8).

## 2. Goals, non-goals, anti-goals

**Goals**
- **G1:** iOS support in GDBLE: arm64 devices, plus a simulator slice used only to prove the library loads.
- **G2:** Linux arm64 support (`aarch64-unknown-linux-gnu`), validated on a Pi 4/5 running 64-bit Raspberry Pi OS (Bookworm or Trixie).
- **G3:** An acceptance app made of three parts: (a) upstream's demo debugger, vendored and in English, as the **Explore** mode; (b) a **Checks** mode that runs a scripted pass against the reference peripheral; (c) **Results**.
- **G4:** Reference-peripheral firmware for the Raspberry Pi Pico W.
- **G5 (optional):** offer upstream the English UI for its demo debugger as a small first PR.

**Non-goals**
- **armv7l / 32-bit Pi OS** was dropped on 2026-11-26. Raspberry Pi aims the 32-bit image at older boards and uses 64-bit for the Pi 3, 4 and 5. Supporting it would mean cross-compiling with 32-bit bindings that gdext doesn't test.
- Windows arm64, and macOS exported-app hardening (old plan M9). Don't do them, but the iOS Info.plist mechanism must not preclude reusing it for macOS later.
- The peripheral role, auto-reconnect, and any Android changes.
- **New public GDBLE API** (descriptors, MTU, scan filters, RSSI on a connection). The platform PRs only port the existing API.
- A plugin-agnostic "driver" layer in the acceptance app. It targets GDBLE only.
- The owner's downstream project.

**Anti-goals** (failure even if it technically works)
- A PR upstream can't review in one sitting, or one that mixes platforms or unrelated changes.
- Claiming device testing without committed result files.
- Changing GDBLE behavior on existing platforms, or breaking existing artifacts, provenance or CI.
- **Posting anything upstream (issue comments, PRs) without the owner's explicit OK for that specific post.**

## 3. Constraints

- **Upstream conventions:**
  - Conventional commits (`feat:`, `fix:`, `ci:`, `docs:`, `build:`).
  - ADRs in `docs/adr/` (next number: 0006).
  - Bilingual READMEs: `README.md` in Chinese, `README_EN.md` in English.
  - Release notes in `release-notes/`.
  - Strict artifact provenance: `SHA256SUMS`, `BUILD_INFO.json`, `scripts/artifact_provenance.py`.
  - The assembled addon is committed under `addons/gdble`.
  - CI runs build → assemble → smoke-load; the smoke matrix covers Godot 4.2.2 and 4.6.1.
- **Godot versions:**
  - GDBLE's `compatibility_minimum` is `4.2`. The acceptance app is authored in **Godot 4.2.2** so it opens in the minimum, and is also tested on the **latest stable (4.7.2 as of 2026-11-26)**.
  - Godot publishes official `linux.arm64` editor builds and export templates for every one of these versions.
- **Toolchain:** gdext 0.5.2 (`api-4-2`), btleplug 0.12.0. On Linux, btleplug talks to BlueZ over D-Bus, so it needs `libdbus-1-dev`, `pkg-config` and `libudev-dev` to build.
- **Radio tests are noisy.** Every automated check repeats, and results are recorded as pass rates.
- **Owner's git policy:**
  - Commit locally freely, and work on feature branches.
  - Ask before pushing `main`.
  - Larger changes go through PRs.
  - A different agent (Codex or Grok) reviews each non-trivial change before it goes out.

## 4. Approaches considered

**Acceptance app.** The owner picked **A**.

| | Approach | Trade-off |
|---|---|---|
| **A ✓** | Vendor upstream's demo debugger (≈1,000 lines of GDScript, MIT; multi-device; ships its own GDScript tests) as the Explore mode, translated to English, and add a Checks screen and a Results screen | Fastest path to a working explorer that's already been tested; we inherit its structure |
| B | Build our own scanner/controller plus checks | English from day one and shaped around the checks, but roughly 2–3× the UI work and no existing tests |
| C | Scanner/controller only, plus a written manual checklist | Least code, but repeated pass rates aren't practical, the PRs get weaker evidence, and there's no quick regression run after a rebase |

**Reference peripheral.** The owner proposed the Pico W, and Claude concurred.

| | Option | Trade-off |
|---|---|---|
| **Pico W ✓** | Custom C firmware (pico-sdk + BTstack) that mirrors btleplug's test GATT profile, plus GDBLE extras | Cheap; drag-and-drop UF2 flashing makes the bench easy for upstream or other testers to reproduce; we write and maintain the firmware |
| ESP32-S3 DevKitC | Flash btleplug's own Zephyr test peripheral (`deviceplug/btleplug/test-peripheral`) | No firmware work, but Zephyr has no Bluetooth support on the Pico W, so it can't serve as a Pico W fallback; also a heavier toolchain |

**armv7l.** It was included in the original ask and dropped after discussion (see non-goals).

## 5. System overview

```
 ┌───────────────────────┐   BLE   ┌───────────────────────────────────────────┐
 │ Pico W "btleplug-test"│◄──────► │ GDBLE_acceptance app (Godot, central)     │
 │ (2nd unit optional:   │         │  Explore | Checks | Results               │
 │  "btleplug-test-2")   │         │  uses the GDBLE addon pinned by addon.lock│
 └───────────────────────┘         └───────────────┬───────────────────────────┘
        USB serial logs                            │ runs on: macOS (baseline),
                                                   │ iPhone, Pi 4/5 (64-bit),
                                                   │ + Windows/Linux/Android if available
                                                   ▼
                          results/<platform>/<date>-<addon-commit>.jsonl  (committed)

 fingerskier/GDBLE branches: demo-i18n ─► PR 1 (optional)
                             linux-arm64 ─► PR 2
                             ios ─────────► PR 3   (all to Fantety/GDBLE:master)
```

**Fork setup:**
- `git remote add upstream https://github.com/Fantety/GDBLE`. Keep `master` identical to `upstream/master` and do all work on branches.
- PR branches contain **source, CI and docs only**. Built binaries never appear in a PR diff; upstream syncs binaries through its own release flow.
- Candidate addons for the acceptance app come from the fork's CI artifacts (section 7.1).

## 6. Reference peripheral (Pico W)

### 6.1 Hardware
- Raspberry Pi Pico W (RP2040) or Pico 2 W (RP2350). Both use the CYW43439 radio. Build a UF2 for each: `PICO_BOARD=pico_w` and `pico2_w`.
- Two units. The second one enables the multi-device check (T22); the check is skipped without it.

### 6.2 Stack
- C on a pinned pico-sdk 2.x release, with its bundled BTstack.
- Link `pico_cyw43_arch_none` so Wi-Fi is never started; the radio is shared, and Wi-Fi traffic would skew the timing checks. Also link `pico_btstack_ble` and `pico_btstack_cyw43`.
- The GATT database is a BTstack `.gatt` file compiled by `pico_btstack_make_gatt_header`.
- Not MicroPython: we need direct control of MTU, indications and GATT caching.
- **Licensing:**
  - pico-sdk is BSD-3.
  - BTstack is covered by Raspberry Pi's supplemental commercial licence for the Pico W. **Confirm that it also covers the Pico 2 W** before recommending that board.
  - We copy btleplug's profile at the level of UUIDs and behavior. Credit btleplug and read its `LICENSE.md` before copying any code.

### 6.3 GATT profile
1. **btleplug part: an exact mirror of btleplug's test profile at commit [`1af8299`](https://github.com/deviceplug/btleplug/tree/1af8299c291f24fca68dfb6b7ef1b5c0475892e1/test-peripheral).** Same name, UUIDs, properties, values, advertising sets and control opcodes. Base UUID: `XXXXXXXX-b5a3-f393-e0a9-e50e24dcca9e`.
   - **Control `00000001`:**
     - Control point `0101` (write) takes the opcodes: `0x01` start 1 Hz notifications, `0x02` stop, `0x03` disconnect after 500 ms, `0x04` alternate advertising on the next restart, `0x05` reset state, `0x06` set notification payload.
     - Control response `0102`.
   - **Read/Write `00000002`:** static read `0201` (= `01 02 03 04`), counter read `0202`, write-with-response `0203`, write-without-response `0204`, read-write `0205`, long value `0206` (512 B), error char `0207` (ATT error `0x80`), write-without-response ordering log `0208`.
   - **Notification `00000003`:** notify `0301`, indicate `0302`, configurable notify `0303`, refused notify `0304`.
   - **Descriptor `00000004`** and **Included (secondary) `00000005`:** mirror them, even though GDBLE can't reach descriptors. They keep btleplug compatibility.
   - The authoritative definitions are btleplug's `tests/common/gatt_uuids.rs` and `test-peripheral/zephyr/src/*.c`. Mirror the advertising contents from its `main.c`.
2. **GDBLE extras: a new service on a fresh random GDBLE base UUID, not btleplug's base.**
   - `gdble_control` (write with response):
     - `0x01 <u16 interval_ms> <u8 len>` starts the stream.
     - `0x02` stops the stream.
     - `0x03 <u16 seconds>` goes silent: disconnect, stop advertising for N s, then resume.
   - `stream` (notify): payload = u32 little-endian sequence number + filler, total `len` bytes (4–180).
   - `dup_notify` (notify): **its UUID equals btleplug's `00000301-…`** on purpose, to provoke `AMBIGUOUS_CHARACTERISTIC`. It sends the same periodic payload as `0301`.
3. **Standard services:**
   - GATT service with Service Changed and Database Hash, for iOS GATT caching.
   - Device Information `0x180A`, with Model = `pico_w`/`pico2_w` and Firmware Revision = `gdble-ref <semver> (<git sha>)`. Every result line records this.
4. **Name:** `btleplug-test` (btleplug's default). The second unit is `btleplug-test-2`, set at build time.
5. **MTU:** accept up to 247, the size btleplug's profile assumes. If CYW43439 + BTstack can't reach it, record the real maximum and cap the payloads to match. **The checks never rely on more than 180-byte notifications**, which fit iOS's usual MTU of 185.

### 6.4 One source of truth
- `profile/profile.toml` describes the whole profile: services, characteristics, properties, fixed values, opcodes, name.
- `tools/gen_profile.py` generates `peripheral/pico_w/src/profile.gatt` and `godot/checks/profile_gen.gd` from it.
- The generated files are committed, and CI fails if they're stale.
- A CI step compares the btleplug part against btleplug's `gatt_uuids.rs` at the pinned commit.

### 6.5 Operations
- **USB-serial log:** boot banner with firmware revision, connections with negotiated MTU, control commands, disconnect reasons.
- **`status` serial command:** prints name, firmware revision and connection state.
- **Hand check:** every service and characteristic is checked by hand in nRF Connect against `profile.toml` before M1 closes.
- **Stretch (don't block on it):** run btleplug's own hardware suite (`cargo test --test '*' -- --ignored`) on the Mac against the Pico W, and document any incompatibilities. That gives a "btleplug vs GDBLE" triage tool on macOS and the Pi. Caveat: at `1af8299` btleplug is 0.13.5, while GDBLE pins 0.12.0. The suite's results speak for 0.13.5, so treat them as a hint unless the tests are run against 0.12.0.

## 7. Acceptance app (`GDBLE_acceptance`)

### 7.1 Repo layout and addon pinning
```
addon.lock                  # which GDBLE addon to test (see below)
profile/profile.toml        # GATT source of truth (6.4)
tools/  fetch_addon.py  gen_profile.py  collect.py
peripheral/pico_w/          # CMake project, pinned pico-sdk, generated profile.gatt
godot/
  project.godot             # Compatibility renderer; authored in Godot 4.2.2
  export_presets.cfg        # macOS, iOS, Linux x86_64, Linux arm64, Windows; Android optional
  debugger/                 # vendored explorer, kept at res://debugger/ so its preloads resolve
  translations/             # vendored with the explorer (English + Chinese)
  app/                      # shell: tab bar, mode switching, settings
  checks/                   # runner, ble_client.gd helper, one file per check, profile_gen.gd
  addons/                   # gitignored; filled by fetch_addon.py
results/<platform>/<yyyy-mm-dd>-<addon-commit>.jsonl, results/README.md
VENDORED.md                 # origin repo + commit of godot/debugger and translations
```

**`addon.lock`** names one addon source:
- **commit:** a repo commit that has the assembled addon committed under `addons/gdble` (upstream baseline `ecae959`).
- **artifact:** a fork CI run ID plus artifact name (the candidates `linux-arm64`, `ios`).

`fetch_addon.py` gets the addon, either by sparse checkout or by downloading the artifact. It then verifies `SHA256SUMS` and `BUILD_INFO.source_sha256` before installing to `godot/addons/gdble`. `--path ../GDBLE/addons/gdble` overrides the lock for local development, and those runs are marked `pinned: false`.

CI artifacts expire, so when a candidate's results are committed, the same addon zip is also attached to a fork pre-release (for example `v0.6.0-ios.1`). Create that only with the owner's OK.

### 7.2 Explore mode (the vendored debugger)
- Copy `demo/debugger/` from the fork's `demo-i18n` branch (section 8.1) into `godot/debugger/`. `VENDORED.md` records the source commit and keeps upstream's MIT notice.
- English comes from the translation table. The app sets the locale to `en` at startup, and Chinese stays available.
- The debugger's own tests (`debugger/tests/`, which use GDScript fakes rather than the Rust test harness) run in acceptance CI.
- Re-syncing means copying again from a newer commit. Keep local changes to the vendored copy at zero: anything the shell needs (embedding in a tab, teardown) goes into the fork's `demo-i18n` branch so it can travel upstream too.

### 7.3 Mode isolation
- Explore and Checks each create their own `BluetoothManager`, and only one mode is live at a time.
- Switching modes first tears down the other mode's manager: disconnect all devices, free the manager.
- The Pico W accepts one connection, and two managers scanning or connecting at once would make results meaningless.

### 7.4 Checks engine
- `checks/ble_client.gd` turns GDBLE's request IDs plus `ble_event` into awaitable calls returning `{ok, value, error}`.
  - Connect with `CONNECT_DEFERRED`, as `docs/API_CONTRACT.md` requires.
  - Store the ID before the handler runs.
  - Enforce a per-call timeout, longer than GDBLE's own 30 s deadline.
- The runner records every event, and **verifies that each positive operation ID gets exactly one terminal event** (T20).
- Each check is `extends AcceptanceCheck` with `id`, `title`, `requires` (`peripheral`, `second_peripheral`, `manual`, `none`), `repeat`, `timeout_s` and `func run(ctx) -> CheckResult`.
- Before each repeat, the runner resets the peripheral with btleplug opcode `0x05` and stops the GDBLE stream.

### 7.5 Checks
Automated checks run against `btleplug-test`. Service and characteristic sets are compared on the **profile's services only**, because some platforms hide the GAP (`0x1800`) and GATT (`0x1801`) services from apps.

| ID | Check | Pass when |
|---|---|---|
| T00 | Load and identity | Extension loads; `BluetoothManager`/`BleDevice` exist; records Godot version, OS, `Engine.get_architecture_name()`, and `BUILD_INFO` of the loaded addon; the architecture matches the library that loaded |
| T01 | Adapter | `initialize()` → `adapter_initialized(true)` + `initialize/succeeded`; `is_initialized()`; `get_adapter_info()` has `name`/`address`; a second `initialize()` while one is in progress → `BUSY`; `set_debug_mode`/`is_debug_mode` round-trip |
| T02 | Scan and advertising | `start_scan(10)` → `scan_started`; `device_discovered` for `btleplug-test` within 10 s; name, service UUIDs and manufacturer data (company `0xFFFF`) match the profile; RSSI present; `device_updated` seen; `get_discovered_devices()` includes it; `stop_scan()` → `scan_stopped` + `scan/succeeded "stopped"`; a timed scan ends with `"timeout"` |
| T03 | Scan busy | `start_scan` during a scan → `BUSY`; `stop_scan()` returns the active scan ID |
| T04 | Connect | `get_or_create_device` → `connect_async` → `device_connecting`, `connected`, `device_connected`; `is_connected()`, `get_address()`, `get_name()`, `get_device()`, `get_connected_devices()` agree; reconnecting → `"already_connected"`; the `connect_device()` alias works |
| T05 | Discover | `discover_services` → `services_discovered`; UUID set (lowercase, hyphenated) and each characteristic's read / write / write-without-response / notify / indicate flags equal the profile; `get_services()` matches |
| T06 | Read | `0201` = `01 02 03 04`; `0202` increases between reads; `characteristic_read` fires |
| T07 | Write with response | Write `0205` → `characteristic_written`; reading it back returns the same bytes |
| T08 | Write without response | 50 sequenced writes to `0204`; ordering log `0208` reports 50 received, none out of order (allow the drops the profile documents, if any) |
| T09 | Notify stream | `gdble_control 0x01` at 50 ms / 20 B; subscribe `stream` for 30 s: sequence strictly increasing, no gaps, rate within ±10% of 20 Hz, `characteristic_notified` fires; subscribing again → `"already_subscribed"` |
| T10 | Indicate | Subscribe `0302` and trigger btleplug `0x01`; indications arrive |
| T11 | Unsubscribe | After `unsubscribe_characteristic`, no values for 2 s; repeating it → `"already_unsubscribed"` |
| T12 | Refused subscribe | Subscribing to `0304` fails with `SUBSCRIBE_FAILED` (or the platform's documented code) and the connection survives |
| T13 | Long value | A 512-byte write then read of `0206` is byte-identical |
| T14 | MTU-sized notification | btleplug `0x06` with a 180-byte payload, then `0x01`; the notification arrives intact |
| T15 | Error paths | Reading `0207` fails (`READ_FAILED`; record whatever ATT detail appears); an unknown characteristic UUID → `CHARACTERISTIC_NOT_FOUND`; a malformed UUID → `INVALID_UUID`; any GATT call while disconnected → `NOT_CONNECTED`; `operation_failed` fires |
| T16 | Ambiguous subscription | Subscribe `0301` in the Notification service, then `dup_notify` in the extras service → `AMBIGUOUS_CHARACTERISTIC` |
| T17 | Peripheral disconnect | btleplug `0x03` → `disconnected`, `device_disconnected`, `disconnect/received "remote"`; services and subscriptions cleared; in-flight or queued work fails; reconnect plus read works |
| T18 | Local disconnect | `disconnect()` → `disconnected`; again → `"already_disconnected"`; the manager's `disconnect_device()` path works; reconnect plus read works |
| T19 | Connection failure | `gdble_control 0x03` (silent for 40 s), then `connect_async` → `connection_failed` or `TIMEOUT` within 35 s, with no stuck state; after the silence, connecting works. Repeat 3 times, not 10 |
| T20 | Operation-ID contract | Across the whole run, every positive ID gets exactly one terminal event |
| T21 | Soak | 50 cycles of connect → discover → read → disconnect |
| T22 | Multi-device | Needs `btleplug-test-2`. Both connected; interleaved reads and notifications land on the right device; `get_connected_devices()` has 2 |
| T23 | Advertising change | btleplug `0x04`, then disconnect → the alternate advertising set (service data and manufacturer data in the scan response) shows up via `device_updated`; `0x05` restores it |

**Manual checks** are done on phones and recorded through the same Results screen as pass, fail or note:

| ID | Check | Platforms |
|---|---|---|
| M01 | Permission denied → structured error, no crash | iOS (Android if baselined) |
| M02 | Bluetooth switched off mid-session → adapter event; recovers when switched back on | iOS, Pi, Android |
| M03 | App backgrounded for 30 s while subscribed → recovers, or fails in a documented way | iOS |
| M04 | Device ID behavior: record whether the ID survives a relaunch and whether it changes after a reinstall. This is observed and documented, not pass/fail: Apple doesn't guarantee identifier lifetime, and GDBLE adds no identity management (non-goal) | iOS |

**CI-only checks** (no radio):
- **C01:** the exported iOS `Info.plist` contains `NSBluetoothAlwaysUsageDescription` because GDBLE injected it. The preset's manual plist field must be empty for this check.
- **C02:** `--suite=ci` on runners without Bluetooth: T00 passes, and adapter initialization fails cleanly (`ADAPTER_NOT_FOUND`/`ADAPTER_UNAVAILABLE`, no crash).
- **C03:** the vendored debugger's tests pass.
- **C04:** a Linux arm64 export loads headless on an arm64 runner.

**GDBLE API coverage.** Every public method and signal is exercised.
- **Manager methods:**
  - `initialize`, `is_initialized`, `get_adapter_info`, `set_debug_mode`, `is_debug_mode`: T01
  - `start_scan`, `stop_scan`: T02, T03
  - `get_discovered_devices`: T02
  - `get_or_create_device`, `connect_device`, `get_device`: T04
  - `get_connected_devices`: T04, T22
  - `disconnect_device`: T18
- **Manager signals:**
  - `adapter_initialized`: T01
  - `device_discovered`, `scan_started`, `scan_stopped`: T02
  - `device_updated`: T02, T23
  - `error_occurred`: T03, T15
  - `device_connecting`, `device_connected`: T04
  - `device_disconnected`: T17, T18
  - `ble_event`: T20
- **Device methods:**
  - `connect_async`, `get_address`, `get_name`: T04
  - `is_connected`: T04, T17
  - `disconnect`: T18
  - `discover_services`, `get_services`: T05
  - `read_characteristic`: T06, T13, T15
  - `write_characteristic` with and without response: T07, T08, T13
  - `subscribe_characteristic`: T09, T10, T12, T16
  - `unsubscribe_characteristic`: T11
- **Device signals:**
  - `connected`: T04
  - `disconnected`: T17, T18
  - `connection_failed`: T19
  - `services_discovered`: T05
  - `characteristic_read`: T06
  - `characteristic_written`: T07
  - `characteristic_notified`: T09, T10
  - `operation_failed`: T12, T15, T16
  - `ble_event`: T20

`test_use_fake_backend` is excluded; it exists only in test-harness builds.

### 7.6 Running checks
- **GUI:**
  - Pick the peripheral (auto-found by name; shows its firmware revision from DIS).
  - **Run all** or **Run one**, with a repeat count (default 10; T19 runs 3; T21 runs 1×50).
  - Live list of check, passes/runs and last error; **Stop**.
- **Headless (desktop and Pi):** `godot --headless --path godot -- --checks=all --repeat=10 --out=<file>`, or `--checks=T0*`.
- **No-hardware suite:** `--suite=ci`.
- A full run takes roughly 20–30 minutes.

### 7.7 Results
- **One JSON object per line**, with these fields:
  - The check: `check`, `run`, `pass`, `ms`, `error_code`, `detail`.
  - The addon: `version`, `source_commit`, `source_sha256`, `pinned`, `source` (commit or artifact).
  - The host: `godot`, `os`, `arch`, `device`.
  - The peripheral: `name`, `fw`, `board`.
  - Also `app_commit` and `ts`.
- Results are saved under `user://results/`. On phones, **Send** POSTs the file to `tools/collect.py` on the LAN and **Copy** puts it on the clipboard. Desktop and Pi runs write to `--out`.
- Results are committed under `results/<platform>/`, with a one-line summary per run in `results/README.md`.

### 7.8 Pass bar
This is the default; adjust it after the macOS baseline:
- **Each check:** passes at least 9 of 10 runs. For T21 soak, at least 48 of 50 cycles; T19 must pass 3 of 3.
- **Candidates vs baseline:** each candidate platform (iOS, Pi) is **no more than one pass below macOS** on any check.
- **Platform differences:** where a platform legitimately differs (for example the exact error code in T12 or T15), document it in `results/README.md` rather than counting it as a fail.
- **Known-failing checks:** a check that also fails on the macOS baseline because of a confirmed pre-existing defect (8.5) is marked known-failing in `results/README.md`, with its issue link. It's excluded from the 9/10 rule but still counts for the comparison: candidates must not do worse than macOS on it.

### 7.9 Acceptance CI (no hardware)
- Fetch and verify the pinned addon; check `profile_gen` freshness and the btleplug UUID comparison.
- C03 (vendored debugger tests).
- C02 on `ubuntu-latest`, `windows-latest`, `macos-latest`, and `ubuntu-24.04-arm` (using Godot's official `linux.arm64` binary).
- C04 (Linux arm64 export loads headless).
- iOS export with `application/export_project_only` on `macos-latest`, then C01: `plutil -extract NSBluetoothAlwaysUsageDescription raw <exported>/Info.plist`.
- If touching CoreBluetooth trips macOS privacy enforcement on the hosted runner, because the Godot binary has no usage string, limit C02 there to load-only and say why in the workflow.

### 7.10 macOS baseline note
- On macOS 12+, a process that touches CoreBluetooth without `NSBluetoothAlwaysUsageDescription` in its responsible app's plist can be killed.
- **The baseline therefore runs from an exported, ad-hoc-signed macOS app**, with the key in the preset's `application/additional_plist_content`.
- Running from the editor may or may not work. Record what happens, but don't depend on it.

## 8. GDBLE fork work and upstream PRs

### 8.0 Kickoff (needs the owner's OK)
Post a short comment on upstream issue #5. It should say that iOS and Linux arm64 support is in progress, that the work is AI-assisted and tested on real devices with a reproducible Pico W bench, and ask whether PRs are welcome.

### 8.1 PR 1 (optional, small): English UI for the demo debugger (`demo-i18n`)
- Wrap the debugger's ~75 hardcoded Chinese strings in `tr()`, or rely on Control auto-translation where that's enough.
- Add a CSV translation table whose keys are the **existing Chinese strings**, so upstream's source stays readable, with `zh` and `en` columns.
- Register it in `demo/project.godot`.
- Locale follows the OS and falls back to Chinese. No behavior change.
- Also carry any small embedding hooks the acceptance shell needs (7.2).
- Its `debugger_test.gd` must still pass.

### 8.2 PR 2: Linux arm64 (`linux-arm64`)
- **CI build:**
  - `build-addon.yml`: add `{os: ubuntu-22.04-arm, target: aarch64-unknown-linux-gnu, output: libgdble.linux.arm64.so}` with the same apt dependencies as x86_64.
  - Pin the x86_64 Linux job to `ubuntu-22.04` instead of `ubuntu-latest`, so the glibc floor can't creep.
- **New `scripts/check-glibc.py`:** fail if the highest `GLIBC_*` symbol version required by either Linux `.so` is above the documented floor.
  - Expected floor: 2.34. That covers Debian 12, Pi OS Bookworm (2.36) and Trixie, and Ubuntu 22.04+.
  - Confirm the real number from the built artifacts and document it.
- **Addon files:**
  - `addons/gdble/gdble.gdextension`: add `linux.debug.arm64` and `linux.release.arm64` = `res://addons/gdble/libgdble.linux.arm64.so`.
  - `scripts/artifact_provenance.py`: add `libgdble.linux.arm64.so → aarch64-unknown-linux-gnu` to `NATIVE`, update the fixtures and tests, and record the target in `BUILD_INFO.json`.
- **Smoke:** add an arm64 entry to `smoke-addon.yml` for Godot 4.2.2 and 4.6.1. If `chickensoft-games/setup-godot` can't install arm64, download `Godot_v<ver>-stable_linux.arm64.zip` directly.
- **Docs:**
  - Platform tables in both READMEs, plus the glibc floor.
  - A BlueZ checklist: `bluetoothd` running, user allowed on D-Bus or in the `bluetooth` group, adapter not blocked by `rfkill`.
  - `docs/BUILD_SCRIPTS.md`.
  - A release-notes entry.
- **Evidence:** Pi 4 and/or Pi 5 acceptance results, run headless from the official Godot arm64 binary or an exported arm64 app, set against the macOS baseline.

### 8.3 PR 3: iOS (`ios`)
- **Rust:**
  - Audit the `cfg(target_os = …)` gates (`src/backend.rs`, `src/backend/mapping_tests.rs`, `src/lib.rs`). Where a gate means "CoreBluetooth", widen it to `any(target_os = "macos", target_os = "ios")`.
  - Confirm the non-Android path of `BtleplugBackend` works unchanged.
  - `cargo check --locked` is clean for `aarch64-apple-ios` and `aarch64-apple-ios-sim`.
  - Verify the `tokio` `full` feature and the `build.rs` BUILD_INFO embedding on the iOS targets.
- **`scripts/build-ios.sh`:**
  - Build the cdylib for the device and simulator targets.
  - Set the install name with `install_name_tool -id @rpath/libgdble.framework/libgdble`.
  - Wrap each slice in `libgdble.framework` (Info.plist with `CFBundleExecutable`, `CFBundleIdentifier`, `CFBundlePackageType=FMWK`, `MinimumOSVersion`).
  - Run `xcodebuild -create-xcframework` to produce `addons/gdble/libgdble.ios.xcframework`.
  - Add `ios.debug` and `ios.release` keys to `gdble.gdextension`.
  - Verify the export links on 4.2.2 and 4.7.2, and fall back to a bare `.framework` where needed (known iOS GDExtension export issues exist, e.g. godotengine/godot#90168).
  - Set `MinimumOSVersion` to the minimum iOS of the pinned Godot versions, and never below 13, where `NSBluetoothAlwaysUsageDescription` applies.
- **Provenance:** the xcframework is a **directory**, so the inventory and `SHA256SUMS` must list every file inside it. `release_ready` must fail when the iOS slices are missing. Add fixture tests.
- **Info.plist injection:**
  - The extension registers an `EditorExportPlugin` that adds `NSBluetoothAlwaysUsageDescription` to iOS exports.
  - Dispatch with `has_method`: `add_apple_embedded_platform_plist_content` on 4.5+, `add_ios_plist_content` on older versions.
  - Spike first: try registering it from Rust so users have nothing to enable. If Rust can't do it on 4.2, fall back to a GDScript `plugin.cfg` export plugin that users enable.
  - Document the manual fallback, the iOS preset's `application/additional_plist_content`.
  - Keep the mechanism Apple-generic, but ship iOS only (non-goals).
- **CI:**
  - New `macos-latest` job building both iOS targets and running `build-ios.sh`; it uploads `built-ios`, and the assemble job consumes it.
  - Host smoke tests can't load iOS binaries, so iOS export coverage lives in acceptance CI (C01).
- **Docs:**
  - `docs/adr/0006-ios-xcframework-packaging.md`.
  - Both READMEs: platform table, iOS requirements, plist note, known limits (device IDs are CoreBluetooth identifiers with no guaranteed lifetime, per M04; background behavior per M03).
  - `docs/BUILD_SCRIPTS.md`.
  - A release-notes entry.
- **Evidence:** iPhone acceptance results within the pass bar of the macOS baseline, plus M01–M04 notes and C01.

### 8.4 PR hygiene
- **Commits and descriptions:**
  - Small commits in upstream's style.
  - State the AI assistance in the PR body.
  - Link the acceptance results; don't copy the acceptance repo into upstream.
  - An English description with a short Chinese summary is a nice touch, but not required.
- **Review before each PR goes out:**
  - Codex or Grok reviews every PR branch (owner's git policy), and fixes are applied.
  - Then the owner approves opening it.
- **Order:**
  - PR 2 goes before PR 3: both touch `build-addon.yml`, `gdble.gdextension` and `artifact_provenance.py`.
  - If PR 2 stalls, open PR 3 rebased on `master` and note the overlap. Decide that with the owner at the time.
  - PR 1 can go any time; nothing waits on it.
- **If upstream is silent** for about 30 days after a PR: with the owner's OK, publish fork releases (the spin-off) and leave the PRs open.

### 8.5 Defects the checks uncover
Classify by comparing with the macOS baseline:
- **The new platform fails and macOS passes** (iOS-only or arm64-only): fixing it is part of the port. Fix it in that platform's branch, with a regression test where one fits.
- **macOS fails too** (a pre-existing GDBLE defect): keep it out of the platform PRs, and mark the check known-failing (7.8). Write it up in `results/README.md` with a repro. With the owner's OK, open an upstream issue, and offer a separate small fix PR only if the owner wants one.
- **btleplug defect:** reproduce it with btleplug's own suite or a minimal Rust test if possible. With the owner's OK, report it to btleplug. Work around it in GDBLE only if the workaround is small and platform-local; otherwise document it as a limitation.
- **Dependency upgrades** (gdext, btleplug, tokio): only when a target can't work without one. Make it a separate commit called out in the PR, and re-run the smoke matrix for every existing platform. Never upgrade opportunistically.

## 9. Milestones

| # | Milestone | Depends on | Exit criteria |
|---|---|---|---|
| M0 | Setup | – | Fork `upstream` remote; `demo-i18n`, `linux-arm64`, `ios` branches; acceptance repo skeleton (layout of 7.1, `addon.lock` at `ecae959`, `fetch_addon.py`). No upstream posting |
| M1 | Reference peripheral | M0 | `profile.toml` + generator; UF2s for `pico_w` and `pico2_w`; every characteristic hand-checked in nRF Connect; serial log works |
| M2 | Explorer in English | M0 | `demo-i18n` done in the fork; vendored at `res://debugger/`; Explore works on macOS against the Pico W; C03 green |
| M3 | Checks, results, CI | M1, M2 | T00–T23 implemented; `--suite=ci` and acceptance CI green; collector works from a phone |
| M4 | Baseline | M3 | macOS results committed (required); Windows, Linux x86_64 and Android if hardware is on hand; pass bar adjusted if needed; harness bugs fixed |
| M5 | Linux arm64 | M4 (code can start at M0) | Fork CI builds and smoke-loads arm64; glibc check green; Pi 4/5 results within the bar → Codex/Grok review → **PR 2 (owner OK)** |
| M6 | iOS build and plist | M0 | CI builds the xcframework; provenance passes with iOS; injection works on 4.2.2 and 4.7.2; acceptance C01 green |
| M7 | iOS on device | M4, M6 | iPhone results within the bar; M01–M04 recorded → Codex/Grok review → **PR 3 (owner OK)** |
| – | PR 1 (optional) | M2 | Codex/Grok review → owner OK → open |

M1/M2, M5's code and M6 can all run in parallel. The hardware evidence gates M5 and M7.

## 10. Hardware and accounts
- 2× Pico W (or Pico 2 W, once BTstack licence coverage is confirmed), with USB data cables.
- An Apple Silicon Mac with Xcode. An Intel Mac isn't needed.
- An iPhone on a supported iOS version. A free Apple ID covers sideloading to the owner's own phone (profiles expire after 7 days). TestFlight for other testers needs a paid account; that's optional.
- A Raspberry Pi 4 and/or Pi 5 with 64-bit Raspberry Pi OS (Bookworm or Trixie). Test both boards if both are available; at minimum one, stated in the PR.
- Optional baselines: an Android phone (API 31+), and a Windows or Linux x86_64 machine with Bluetooth 4.0+.
- A fixed bench: same placement and about 1 m distance every run, away from busy 2.4 GHz sources.

## 11. Risks

| Risk | Mitigation |
|---|---|
| iOS GDExtension export bugs vary by Godot version | Test 4.2.2 and 4.7.2; keep a `.framework` fallback |
| Rust-registered EditorExportPlugin may not work on 4.2 | Spike first; fall back to the GDScript plugin with documented enablement |
| xcframework is a directory, which breaks file-based provenance | Per-file inventory, with fixture tests (8.3) |
| iOS caches GATT tables, hiding firmware changes | Service Changed + Database Hash; after reflashing a changed layout, "Forget This Device" on the phone |
| iOS device IDs are CoreBluetooth identifiers whose lifetime Apple doesn't guarantee | Never assume a MAC address; M04 records the observed behavior; the docs say to rescan rather than persist IDs |
| CYW43439/BTstack can't reach MTU 247 | Checks stay at ≤180 bytes; record the real MTU; cap configurable payloads |
| Pico W firmware drifts from btleplug's profile | Generated from `profile.toml`; CI compares against btleplug's UUID file at the pinned commit |
| macOS privacy enforcement kills unexported or CI processes | Baseline from an exported app (7.10); C02 falls back to load-only on hosted macOS if needed |
| `setup-godot` lacks arm64 | Download the official arm64 build directly |
| glibc floor creeps when runner images update | Pinned build images + `check-glibc.py` |
| RF flakiness | Repeats, pass rates, fixed bench, and a second-unit check only when the second unit is present |
| Upstream is slow or declines (one maintainer) | Small, separate PRs; the fork stays usable; spin-off after about 30 days of silence (owner's call) |
| PR 2 and PR 3 conflict | Sequence them (8.4) |

## 12. Decisions

**Made by the owner:**
- Targets are iOS and Linux arm64 only; armv7l is dropped.
- Upstream first, with a spin-off if declined.
- Pico W as the reference peripheral.
- A generic scanner/controller app is the acceptance vehicle.
- Approach A for the app.

**Claude's calls (correct any of these):**
1. Pico W firmware in C on pico-sdk + BTstack, not MicroPython; Wi-Fi never started.
2. Mirror btleplug's test profile exactly at `1af8299`, with GDBLE extras in a separate service on a separate base UUID.
3. Two Pico Ws, so the multi-device check (T22) is possible.
4. `profile.toml` as the single source of truth, generating both the firmware's GATT file and the GDScript constants.
5. The explorer is vendored from the fork's `demo-i18n` branch, with zero local edits; i18n uses Chinese strings as keys so upstream's source stays readable.
6. One mode (Explore or Checks) live at a time, each with its own manager.
7. No plugin-agnostic driver layer.
8. Godot 4.2.2 (authoring and minimum) + 4.7.2 (latest stable).
9. PR branches are source-only; candidate addons come from fork CI artifacts, mirrored to fork pre-releases when results are committed.
10. PR order: PR 2 (arm64) before PR 3 (iOS); PR 1 (i18n) optional and independent.
11. The macOS baseline runs from an exported app.
12. Pass bar: ≥9/10 per check, and candidates within one pass of macOS.
13. Defects found by the checks are handled per 8.5: port-specific fixes go in the platform PR; pre-existing defects get documented, plus a separate issue or PR only with the owner's OK.
14. M04 observes and documents iOS identifier behavior; it is not a pass/fail requirement.

## 13. Left to the builder
- Internal structure of the firmware, the check scripts and the app shell; the UI layout of the Checks and Results tabs.
- Exact CLI flag names, file names under `tools/`, and the collector implementation.
- Workflow YAML details, caching, and job names.
- The exact glibc floor (from measurement), and `MinimumOSVersion` (from the pinned Godot versions).
- Whether the plist injection ends up in Rust or GDScript (from the spike).
- Whether btleplug's own suite runs against the Pico W (stretch, 6.5).
