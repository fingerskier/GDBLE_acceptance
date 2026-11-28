# P3: Checks, Results and Baseline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fill the shell's **Checks** and **Results** modes:
- an awaitable GDBLE client;
- the 24 automated checks T00–T23 and the manual checks M01–M04;
- JSONL results, plus a LAN collector for phones;
- a headless CLI and the no-hardware CI checks C01, C02 and C04;
- a committed macOS baseline (M4 exit).

**Architecture:**
- **Client layer:** `BleClient` wraps GDBLE's request-ID and `ble_event` model into awaitable calls. Its `EventLedger` enforces the one-terminal-per-ID contract.
- **Checks:** thin orchestration over the client. The logic that can be wrong (advert matching, service comparison, stream analysis, write-log parsing) lives in pure `CheckAnalysis` functions with their own tests.
- **Fake BLE:** a fake that follows the profile (`FakeBle`) and runs on a virtual clock. It lets every check run headless in CI at accelerated time; real-radio evidence comes from Task 9.

**Tech Stack:** Godot 4.2.2 (authoring) and 4.7.2, GDScript, Python 3.12 (stdlib + `unittest`), GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-26-gdble-ios-arm64-acceptance-design.md`, sections 7.3–7.10.

**Depends on:**
- P1: `godot/checks/profile_gen.gd`, and Pico W units for Task 9.
- P2: shell, `AppMode`, test harness, `fetch_addon.py`, `export_presets.cfg`, `results/README.md`.

**Repo / branch:** `GDBLE_acceptance`, branch `feat/checks`, merged into `main` by PR.

## Global Constraints

- All of P2's Global Constraints apply: Godot versions, the no-`class_name`-globals rule, git and commit trailers, reviews, no upstream posts without OK.
- **Peripheral names:** `ProfileGen.NAME` (`btleplug-test`) and `ProfileGen.SECOND_NAME` (`btleplug-test-2`).
- **UUIDs, values, opcodes and limits** come only from `ProfileGen`; never hard-code them in checks.
- **GDBLE API usage follows `docs/API_CONTRACT.md` of the pinned addon:**
  - Connect `ble_event` with `CONNECT_DEFERRED`, and store the returned ID before handling.
  - Submit device work through `BleDevice` and consume the device's events.
  - From the Manager, consume only `initialize`, `scan`, `resolve_device`, and unsolicited events (ID 0).
- **Repeats:** default 10 per check. T19 runs 3. T20 and T21 run once (T21 is 50 cycles).
- **Pass bar:**
  - ≥ 9/10 per check; T21 ≥ 48/50 cycles; T19 3/3.
  - Candidates are no more than one pass below macOS.
  - Known-failing checks follow spec 7.8.
- **Harness error codes:** `HARNESS_TIMEOUT`, `PERIPHERAL_NOT_FOUND`, `SKIPPED_REQUIREMENT`. GDBLE codes pass through unchanged.
- **Results:** one JSON object per line, with exactly these top-level keys:
  `check, run, pass, skipped, ms, error_code, detail, addon, godot, os, arch, device, peripheral, app_commit, ts`
  - `addon` = `{version, source_commit, source_sha256, pinned, source}`
  - `peripheral` = `{name, fw, board}`
- **CLI:** `godot --headless --path godot -- --checks=<all|T0*|T05,T09> [--repeat=N] [--out=PATH] [--label=NAME] [--name=NAME] [--name2=NAME]`, or `-- --suite=ci`.
  - The exit code is 0 only when every run check met the pass bar for that invocation.
- **Build stamp:** before any export or results-producing run, write `git rev-parse --short HEAD > godot/app/build_commit.txt`. The file is gitignored, included in exports through the presets' `include_filter` (P2 Task 6), and becomes the results' `app_commit`.

## Review Focus

1. **Peripheral powered off or out of range:** discovery fails within 15 s, every peripheral check is recorded as skipped with `PERIPHERAL_NOT_FOUND`, the CLI exits 1, and nothing hangs. Test: Task 3 `test_peripheral_not_found_skips_and_fails`.
2. **GDBLE emits two terminal events for one ID,** or none by the end of the run: T20 fails and names the ID and operation. Test: Task 1 `test_double_and_missing_terminal_are_violations`.
3. **Stream samples reordered, duplicated or with gaps:** each is counted separately, and any of them fails T09. Test: Task 2 `test_stream_reorder_vs_gap_vs_duplicate`.
4. **Collector unreachable when sending from a phone:** the results file stays in `user://results/`, and the UI shows the error. Test: Task 7 `test_send_failure_keeps_file`.
5. **Headless run on a machine without a Bluetooth adapter:** `--suite=ci` exits 0 when initialization fails cleanly, `--checks=all` exits 1, and neither crashes. Test: Task 3 `test_no_adapter_ci_suite_vs_full_run`.

---

### Task 1: Event ledger, BLE client and the fake BLE stack

**Files:**
- Create: `godot/checks/event_ledger.gd`, `godot/checks/ble_client.gd`, `godot/checks/virtual_clock.gd`, `godot/tests/fakes/fake_ble.gd`, `godot/tests/test_event_ledger.gd`, `godot/tests/test_ble_client.gd`

**Interfaces:**
- **`class_name VirtualClock extends RefCounted`:**
  - `var time_scale := 1.0`
  - `func now_ms() -> int`: virtual milliseconds since creation.
  - `func sleep(seconds: float) -> void` (awaitable). It awaits a SceneTree timer of `seconds / time_scale`.
- **`class_name EventLedger extends RefCounted`:**
  - `func register(id: int, operation: StringName, source: String) -> void`
  - `func record(event: Dictionary, source: String) -> void`
  - `func violations() -> PackedStringArray`: one line per registered positive ID whose terminal count ≠ 1, in the form `"id <n> (<operation>, <source>): <k> terminal events"`. It also flags terminal events for unregistered positive IDs.
- **`class_name BleClient extends Node`:**
  - **Signals:**
    - `value_received(address: String, service_uuid: String, characteristic_uuid: String, data: PackedByteArray, t_ms: int)`
    - `unsolicited(event: Dictionary)`
  - **Fields:** `var ledger: EventLedger`, `var manager: Node`, `var clock: VirtualClock`
  - **Setup:**
    - `func setup(manager: Node, clock: VirtualClock) -> void`
    - `func watch(device: RefCounted) -> void`: idempotent; uses deferred connects.
  - **Calls.** Each is awaitable and returns `{ok: bool, id: int, phase: StringName, value: Variant, error: Dictionary}`. On timeout: `ok = false`, `error.code = "HARNESS_TIMEOUT"`.
    - `func initialize(timeout_s := 10.0) -> Dictionary`
    - `func scan_until(match: Callable, timeout_s := 10.0, scan_seconds := 0.0, keep_scanning := false) -> Dictionary`. Returns the first `scan/progress` DeviceInfo for which `match.call(info)` is true.
      - It stops the scan unless `keep_scanning`; in that case the caller calls `stop_scan()`.
      - `scan_seconds == 0` means a continuous scan.
      - Discovery is deduplicated for a manager's lifetime (API_CONTRACT), so a check that needs a fresh discovery uses a fresh client.
    - `func stop_scan(timeout_s := 5.0) -> Dictionary`. Its `value` is the `scan/succeeded` data: `"stopped"` or `"timeout"`.
    - `func connect_device(address: String, timeout_s := 35.0) -> Dictionary`. Does `get_or_create_device` + `watch` + `connect_async`; `value` = the `BleDevice`.
    - `func discover(device, timeout_s := 30.0) -> Dictionary`
    - `func read(device, service_uuid: String, characteristic_uuid: String, timeout_s := 30.0) -> Dictionary`
    - `func write(device, service_uuid: String, characteristic_uuid: String, data: PackedByteArray, with_response: bool, timeout_s := 30.0) -> Dictionary`
    - `func subscribe(device, service_uuid: String, characteristic_uuid: String, timeout_s := 30.0) -> Dictionary`
    - `func unsubscribe(device, service_uuid: String, characteristic_uuid: String, timeout_s := 30.0) -> Dictionary`
    - `func disconnect_device(device, timeout_s := 10.0) -> Dictionary`
  - **Collection:**
    - `func collect(address: String, service_uuid: String, characteristic_uuid: String, seconds: float) -> Array`. Returns `[{t_ms: int, data: PackedByteArray}]`.
    - Notifications are routed by `(device_address, service_uuid, characteristic_uuid)`. When the event's service UUID is empty, route by characteristic UUID among the active subscriptions.
- **`fake_ble.gd`** defines inner classes `FakeBle.Manager` (`extends Node`) and `FakeBle.Device` (`extends RefCounted`).
  - **API surface:** the same method names, return types and signals as GDBLE's `BluetoothManager` and `BleDevice` (see the addon's `docs/API_CONTRACT.md` for event shapes).
  - **Peripheral model:** `FakeBle.Peripheral` takes `name`, `address`, `clock`, and implements, driven by `ProfileGen`:
    - btleplug opcodes 1–6 and gdble opcodes 1–3, with the P1 Task 4 semantics;
    - the counter, the write-without-response log, the error characteristic (`READ_FAILED`), the refused CCC (`SUBSCRIBE_FAILED`), and the duplicate UUID (`AMBIGUOUS_CHARACTERISTIC`);
    - both advertising sets.
  - **Faults:** `var faults: Dictionary`. Supported keys:
    - `no_adapter: bool`
    - `absent: bool`: never advertise.
    - `double_terminal: StringName`: emit two terminal events for that operation.
    - `drop_terminal: StringName`
    - `stream_drop_every: int`
    - `stream_reorder_at: int`
    - `advert_missing_manufacturer: bool`
    - `omit_chars: PackedStringArray`: `"svc/chr"` keys left out of the fake GATT.
    - `wwr_drop_one: bool`: drop one write-without-response, so the log reports one less.
    - `accept_ambiguous: bool`: wrongly accept a duplicate-UUID subscription.
    - `connect_fail_every: int`: every n-th connection fails with `CONNECTION_FAILED`.

- [ ] **Step 1: Write the failing tests.**
  - `test_event_ledger.gd`:
    - `test_single_terminal_ok`
    - `test_double_and_missing_terminal_are_violations`: ID 7 with two terminals and ID 8 with none give two lines that name `7`, `8` and the operations.
  - `test_ble_client.gd` (against `FakeBle`, `time_scale = 50`):
    - `test_initialize_and_scan_until`
    - `test_connect_read_write_roundtrip`: reading `rw/static_read` gives `01 02 03 04`.
    - `test_local_rejection_resolves`: a read with UUID `"not-a-uuid"` gives `ok = false`, `error.code == "INVALID_UUID"`, and no hang.
    - `test_harness_timeout`: with `drop_terminal = &"read"`, a read with `timeout_s = 1.0` gives `HARNESS_TIMEOUT`.
    - `test_notifications_routed_by_key`
- [ ] **Step 2: Run** `godot --headless --path godot --script res://tests/run_tests.gd`. Expected: failures, because the classes are missing.
- [ ] **Step 3: Implement** the four files.
- [ ] **Step 4: Run** the tests on 4.2.2 and 4.7.2. Expected: `ACCEPTANCE TESTS PASSED`.
- [ ] **Step 5: Commit:** `feat(checks): add awaitable GDBLE client, event ledger and fake BLE`.

---

### Task 2: Analysis helpers

> **Erratum (final fix wave, FW-1):** the `rate_hz` formula below ignores the collect window: it measures only between the first and last samples received, so a stream that stalls, starts late or comes in a burst still passes. `analyze_stream` now also takes `window_s` and requires at least `window_s × expected_hz × (1 − tolerance)` samples; P4 and P5 must not reuse the formula as written.

**Files:**
- Create: `godot/checks/analysis.gd`, `godot/tests/test_analysis.gd`

**Interfaces** (`class_name CheckAnalysis extends RefCounted`, all static):
- **`func u32_le(data: PackedByteArray, offset := 0) -> int`**
- **`func parse_write_log(data: PackedByteArray) -> Dictionary`** returns `{count, last_seq, out_of_order}`, decoding `[count_lo, count_hi, last_seq, out_of_order]`.
- **`func match_advert(info: Dictionary, expect_alternate := false) -> PackedStringArray`.** Checks against `ProfileGen.ADV` and `ProfileGen.NAME`:
  - **name:** `name == NAME`.
  - **manufacturer data:** `manufacturer_data[0xFFFF] == bb cc 01`.
  - **default set:** `services` contains the `control` UUID.
  - **alternate set:** `service_data[control UUID] == 01`.
  - **RSSI:** `rssi` is an int < 0.
  - Returns one problem line per mismatch.
- **`func compare_services(services: Array) -> PackedStringArray`.** Services are GDBLE service dictionaries.
  - **Ignored:** `00001800-…` and `00001801-…`.
  - **Required:** every **primary** profile service.
  - **Optional:** the secondary `included` service. Its absence isn't a problem; record it in `detail`.
  - Each characteristic's UUID set and its five property flags must equal `ProfileGen.CHARS`.
  - UUIDs must be lowercase hyphenated.
- **`func analyze_stream(samples: Array, expected_hz: float, tolerance: float) -> Dictionary`** returns `{count, first_seq, last_seq, gaps, duplicates, reordered, rate_hz, ok}`:
  - `seq = u32_le(data)`.
  - `rate_hz = (count - 1) * 1000.0 / (last.t_ms - first.t_ms)`.
  - `ok` requires `gaps == duplicates == reordered == 0` and `abs(rate_hz - expected_hz) <= expected_hz * tolerance`.

- [ ] **Step 1: Write the failing tests:**
  - `test_write_log`
  - `test_advert_default_and_alternate`
  - `test_advert_missing_manufacturer`
  - `test_services_equal_ignoring_gap_gatt`
  - `test_services_missing_char_and_flag`
  - `test_secondary_optional`
  - `test_stream_clean_20hz`
  - `test_stream_reorder_vs_gap_vs_duplicate`, with these sequences, each reporting the counter shown and no others:
    - `[0,1,3,4]` → `gaps = 1`
    - `[0,1,1,2]` → `duplicates = 1`
    - `[0,2,1,3]` → `reordered = 1`
  - `test_stream_rate_out_of_tolerance`
- [ ] **Step 2: Run** the tests. Expected: failures.
- [ ] **Step 3: Implement** `analysis.gd`.
- [ ] **Step 4: Run** the tests. Expected: pass on both Godot versions.
- [ ] **Step 5: Commit:** `feat(checks): add pure analysis helpers`.

---

### Task 3: Check framework, runner, results writer and CLI

**Files:**
- Create: `godot/checks/acceptance_check.gd`, `godot/checks/check_result.gd`, `godot/checks/check_context.gd`, `godot/checks/check_registry.gd`, `godot/checks/check_runner.gd`, `godot/checks/results_writer.gd`, `godot/checks/check_cli.gd`, `godot/tests/test_runner.gd`
- Modify: `godot/app/shell.gd`. In `_ready()`, if `CheckCli.parse(OS.get_cmdline_user_args()).mode != "ui"`, call `CheckCli.run_headless(get_tree(), opts)` instead of building the UI.

**Interfaces:**
- **`class_name CheckResult extends RefCounted`:**
  - Fields: `passed`, `skipped`, `error_code: String`, `detail: Dictionary`, `ms: int`.
  - Constructors: `static func ok(detail := {})`, `static func fail(code: String, detail := {})`, `static func skip(code: String, detail := {})`.
- **`class_name AcceptanceCheck extends RefCounted`:**
  - Fields: `id`, `title`, `requires: PackedStringArray` (subset of `peripheral`, `second_peripheral`, `manual`), `repeat := 10`, `timeout_s := 90.0`, `start_state := &"connected"` (or `&"disconnected"`).
  - `func run(ctx: CheckContext) -> CheckResult` (awaitable).
- **`class_name CheckContext extends RefCounted`:**
  - Fields:
    - `client: BleClient`, `clock: VirtualClock`
    - `peripheral: Dictionary` (DeviceInfo), `second: Dictionary`
    - `device` (the connected `BleDevice` or null)
    - `manager_factory: Callable` (returns a fresh manager Node)
    - `peripheral_info: Dictionary` (`{fw, board}`, read once from DIS)
  - Helpers:
    - `func uuids(key: String) -> Array`: `"svc/chr"` → `[service_uuid, characteristic_uuid]`.
    - `func ensure_connected() -> Dictionary`: connect + discover when needed.
    - `func btleplug(op: StringName, args := PackedByteArray()) -> Dictionary`: write with response to `control/control_point`.
    - `func gdble(op: StringName, args := PackedByteArray()) -> Dictionary`: write with response to `gdble_extras/gdble_control`.
    - `func reset_peripheral() -> void`: `ensure_connected`, then btleplug `reset_state` and gdble `stream_stop`.
    - `func fresh_client() -> BleClient`: a client bound to a new manager from `manager_factory`, initialized.
    - `func free_client(client: BleClient) -> void`: stops scanning, disconnects, and frees the client and its manager.
- **`class_name CheckRegistry`:**
  - `static func all() -> Array`: T00…T23 in order.
  - `static func select(spec: String) -> Array`: accepts `all`, a glob such as `T0*`, or a comma list.
- **`class_name CheckRunner extends Node`:**
  - Signals: `progress(check_id: String, run: int, result: CheckResult)`, `finished(summary: Dictionary)`.
  - `func run(checks: Array, repeat_override: int, ctx: CheckContext, writer: ResultsWriter) -> Dictionary` (awaitable). It returns `{check_id: {passes, runs, skipped, last_error}}`.
  - `func cancel() -> void`
  - **Rules:**
    - **Peripheral discovery:** once per session, with `scan_until` and a 15 s timeout. If it fails, record every check that requires the peripheral as `skip("PERIPHERAL_NOT_FOUND")` and skip it.
    - **Before each repeat:** `ctx.reset_peripheral()`, except for T00, T01 and T20.
      - When the check's `start_state` is `&"disconnected"`, the runner also disconnects, awaits `disconnected`, and waits 1 s so advertising resumes. The Pico W stops advertising while connected.
      - T02, T03, T04, T21 and T22 start disconnected.
    - **Timeouts:** race the check against `ctx.clock.sleep(check.timeout_s)`. A timeout is recorded as `fail("HARNESS_TIMEOUT")`, after which the manager is replaced with a fresh one via `manager_factory`.
    - **T20 runs last,** after every other selected check.
- **`class_name ResultsWriter extends RefCounted`:**
  - `func _init(path: String, meta: Dictionary)`
  - `func write(check_id: String, run: int, result: CheckResult) -> void`: appends one line with the exact key set from Global Constraints.
  - `static func build_meta(peripheral_info: Dictionary) -> Dictionary`. Its sources:
    - `res://addons/gdble/BUILD_INFO.json` and `res://app/pin.json`, read with `FileAccess`;
    - `Engine.get_version_info()`, `OS.get_name()`, `Engine.get_architecture_name()`, `OS.get_model_name()`;
    - `res://app/build_commit.txt`, or `"dev"` if that's absent.
  - **Default path:** `user://results/<label>-<YYYY-MM-DD>-<addon commit 7 chars>.jsonl`. `<label>` defaults to `<os>-<arch>` in lowercase.
- **`class_name CheckCli`:**
  - `static func parse(args: PackedStringArray) -> Dictionary` returns `{mode: "ui"|"checks"|"ci", checks, repeat, out, label, name, name2}`.
  - `static func run_headless(tree: SceneTree, opts: Dictionary) -> void`: runs, then `tree.quit(code)`.
  - **`ci` mode** runs T00, plus the C02 rule: `initialize` either succeeds, or fails with one of `ADAPTER_NOT_FOUND`, `ADAPTER_UNAVAILABLE` or `INITIALIZATION_FAILED` without a crash. It then exits 0 when both hold.

- [ ] **Step 1: Write the failing tests** in `test_runner.gd`, with fake checks and `FakeBle`:
  - `test_repeat_counts_and_summary`
  - `test_timeout_records_and_replaces_manager`
  - `test_t20_runs_last`
  - `test_results_line_has_exact_keys`
  - `test_select_glob_and_list`
  - `test_cli_parse`
  - `test_peripheral_not_found_skips_and_fails`: with `faults.absent = true`, discovery ends within 15 virtual seconds, every peripheral check is `skipped` with `PERIPHERAL_NOT_FOUND`, and the computed exit code is 1.
  - `test_no_adapter_ci_suite_vs_full_run`: with `faults.no_adapter = true`, `ci` mode exits 0 and `checks=all` exits 1.
- [ ] **Step 2: Run** the tests. Expected: failures.
- [ ] **Step 3: Implement** the seven files and the `shell.gd` hook.
- [ ] **Step 4: Run** the tests. Expected: pass on both Godot versions.
- [ ] **Step 5: Commit:** `feat(checks): add runner, results writer and headless CLI`.

---

### Task 4: Checks T00–T05 (load, adapter, scan, connect, discover)

**Files:**
- Create: `godot/checks/t/t00_load.gd` … `t05_discover.gd`, `godot/tests/test_checks_basic.gd`

Each file contains `extends "res://checks/acceptance_check.gd"`, sets `id`, `title` and `start_state`, and implements `run()`. Use spec table 7.5 for the pass conditions and `ProfileGen` for every value. These are the decisions the spec leaves to the plan:

- **T00:**
  1. Map `(OS.get_name(), Engine.get_architecture_name())` to a target triple. For example macOS/arm64 → `aarch64-apple-darwin`, Linux/arm64 → `aarch64-unknown-linux-gnu`, iOS/arm64 → `aarch64-apple-ios`.
  2. Read `gdble.gdextension` with `ConfigFile` and find the library key for the platform.
  3. Pass when the library path exists and some `BUILD_INFO.artifacts` entry has that triple, where the entry's path equals the library path or lies under it. That covers directory libraries such as `libgdble.ios.xcframework/ios-arm64/libgdble.framework/libgdble` (P5).
  - On Android, record `aar` and pass when the extension loaded.
- **T01:** uses `ctx.manager_factory` to get a fresh, uninitialized manager for each repeat.
  1. Call `initialize()` twice back to back. The first must succeed and the second must fail with `BUSY`.
  2. Assert that `adapter_initialized(true)` was observed.
  3. Free the fresh manager.
- **T02:** each repeat uses `ctx.fresh_client()`, because discovery is deduplicated per manager.
  1. `scan_until(name == NAME, keep_scanning = true)`.
  2. While still scanning, collect `scan/progress` events for 3 more seconds. Require at least one with `kind == &"updated"`, or a `device_updated` signal.
  3. Require `match_advert(info)` to return nothing.
  4. `stop_scan()`, expecting `"stopped"`.
  5. `start_scan(2.0)`, expecting `scan/succeeded` with `"timeout"` within 4 s.
  6. `ctx.free_client(...)`.
- **T03:** `start_scan(10)`, then a second `start_scan(10)` fails with `BUSY`. `stop_scan()` returns the first ID.
- **T04:**
  1. Start disconnected.
  2. `connect_device` must emit the signals `device_connecting`, `connected` and `device_connected`.
  3. Connecting again returns data `"already_connected"`.
  4. `connect_device(address)` returns the same handle as `get_device(address)`.
- **T05:** `compare_services(event.data)` returns nothing, and the UUID sets of `get_services()` equal the event's.

- [ ] **Step 1: Write the failing tests.**
  - For each check, a pass test against a healthy `FakeBle` (`time_scale = 50`).
  - A fail test for T02 (`faults.advert_missing_manufacturer = true`) and for T05 (`faults.omit_chars = ["rw/write_log"]`).
- [ ] **Step 2: Run** the tests. Expected: failures.
- [ ] **Step 3: Implement** the six checks and register them in `CheckRegistry.all()`.
- [ ] **Step 4: Run** the tests. Expected: pass on both Godot versions.
- [ ] **Step 5: Commit:** `feat(checks): add T00-T05`.

---

### Task 5: Checks T06–T16 (GATT operations)

**Files:**
- Create: `godot/checks/t/t06_read.gd` … `t16_ambiguous.gd`, `godot/tests/test_checks_gatt.gd`

These are the decisions the spec leaves to the plan. Every UUID comes from `ctx.uuids()`.

| Check | Procedure → pass condition |
|---|---|
| **T06** | Read `rw/static_read` → `01 02 03 04`. Read `rw/counter_read` twice → the second `u32_le` = first + 1. `characteristic_read` was observed. |
| **T07** | Write 16 random bytes to `rw/read_write` with response → `characteristic_written` observed. Reading it back gives the same bytes. |
| **T08** | 50 writes to `rw/write_without_resp`, each `[i, 0xEE]` (i = 0..49), without response. Await each terminal. `parse_write_log(read rw/write_log)` → `{count: 50, last_seq: 49, out_of_order: 0}`. |
| **T09** | `gdble stream_start` with args `[0x32, 0x00, 20]` (50 ms, 20 B). Subscribe `gdble_extras/stream`. A second subscribe returns `"already_subscribed"`. `collect` for 30 s. Unsubscribe, then `gdble stream_stop`. `analyze_stream(samples, 20.0, 0.10).ok`, and `characteristic_notified` was observed. |
| **T10** | Subscribe `notify/indicate`, then btleplug `start_notifications`. `collect` for 3.5 s → ≥ 2 values. Then btleplug `stop_notifications` and unsubscribe. |
| **T11** | Stream at 50 ms / 20 B. Subscribe, `collect` 1 s → ≥ 10 values. Unsubscribe, then `collect` 2 s → 0 values. Unsubscribing again returns `"already_unsubscribed"`. Stop the stream. |
| **T12** | Subscribe `notify/refused_notify` → fails. Record the code and pass on `SUBSCRIBE_FAILED`; any other code is recorded, documented per spec 7.8, and fails. The device must stay connected, and reading `rw/static_read` afterwards succeeds. |
| **T13** | 512 bytes (`i % 251`) written to `rw/long_value` with response; reading it back gives identical bytes. |
| **T14** | btleplug `set_notification_payload` with 180 bytes (`(i * 7) % 256`). Subscribe `notify/configurable_notify`, then btleplug `start_notifications`. The first value received equals the 180-byte payload. Then stop and unsubscribe. |
| **T15** | Reading `rw/error_char` → `READ_FAILED` (record `error.details`). Reading service `rw` + `00000299-b5a3-f393-e0a9-e50e24dcca9e` → `CHARACTERISTIC_NOT_FOUND`. Reading with characteristic `"not-a-uuid"` → `INVALID_UUID`. After `disconnect_device`, reading `rw/static_read` → `NOT_CONNECTED`. `operation_failed` was observed. |
| **T16** | Subscribe `notify/notify` → OK. Subscribe `gdble_extras/dup_notify` → `AMBIGUOUS_CHARACTERISTIC`. Unsubscribe `notify/notify`. |

- [ ] **Step 1: Write the failing tests.**
  - A pass test per check against a healthy `FakeBle`.
  - Fail tests:
    - T08 with `faults.wwr_drop_one = true`, so the log reports `count = 49`.
    - T09 with `stream_drop_every = 7`.
    - T09 with `stream_reorder_at = 5`.
    - T16 with `faults.accept_ambiguous = true`.
- [ ] **Step 2: Run** the tests. Expected: failures.
- [ ] **Step 3: Implement** the checks and register them.
- [ ] **Step 4: Run** the tests. Expected: pass on both Godot versions.
- [ ] **Step 5: Commit:** `feat(checks): add GATT checks T06-T16`.

---

### Task 6: Checks T17–T23 (lifecycle, contract, soak, multi-device, advertising)

**Files:**
- Create: `godot/checks/t/t17_peripheral_disconnect.gd` … `t23_adv_change.gd`, `godot/tests/test_checks_lifecycle.gd`

| Check | Procedure → pass condition |
|---|---|
| **T17** | Subscribe `gdble_extras/stream`, then btleplug `trigger_disconnect`. Within 3 s: the device `disconnected` signal, the manager `device_disconnected` signal, and an event `disconnect/received` with data `"remote"`. `is_connected()` is false and `get_services()` is empty. 450 ms after the opcode succeeds, submit 5 reads of `rw/static_read`; each one gets a terminal event (success, or `NOT_CONNECTED` / `CANCELLED`). Then reconnect and a read succeeds. |
| **T18** | `disconnect()` → `disconnected` + `disconnect/succeeded`. Disconnecting again → data `"already_disconnected"`. Reconnect, then `manager.disconnect_device(address)` → disconnected. Reconnect and a read succeeds. |
| **T19** | `repeat = 3`, `timeout_s = 120`. Send gdble `go_silent` with args `[0x28, 0x00]` (40 s) and await the remote disconnect. Then `connect_device(timeout_s = 36)` → `ok == false` with code `CONNECTION_FAILED` or `TIMEOUT`, and `connection_failed` observed. `is_connected()` is false. Sleep until 42 s after the opcode, then connecting succeeds. |
| **T20** | `repeat = 1`, runs last. `client.ledger.violations()` is empty. On failure, `detail.violations` lists them. |
| **T21** | `repeat = 1`. 50 cycles of `connect_device` → `discover` → read `rw/static_read` → `disconnect_device`. Count the cycles where every step succeeded. Pass when ≥ 48; `detail.cycles_passed` is recorded. |
| **T22** | `requires = ["peripheral", "second_peripheral"]`. Find `SECOND_NAME` and connect both. Ten interleaved reads of `rw/counter_read` on each give a strictly increasing sequence per device. A stream at 50 ms / 20 B on both, collected for 5 s, gives `analyze_stream(…, 20.0, 0.2).ok` per device. `get_connected_devices().size() == 2`. |
| **T23** | btleplug `change_advertisements`, then `trigger_disconnect`. A 10 s scan collects updates for the address until `match_advert(info, true)` is empty. Connect, then disconnect, then a 10 s scan until `match_advert(info, false)` is empty (the default set is back). Finish with btleplug `reset_state`. |

- [ ] **Step 1: Write the failing tests:**
  - A pass test per check against a healthy `FakeBle`. T19 uses `time_scale = 50`; T22 adds a second fake peripheral.
  - Fail tests:
    - T20 with `faults.double_terminal = &"read"`.
    - T21 with `faults.connect_fail_every = 10`: 45/50 cycles pass, so the check fails.
    - T22 skipped when there's no second peripheral; the code is `SKIPPED_REQUIREMENT`.
- [ ] **Step 2: Run** the tests. Expected: failures.
- [ ] **Step 3: Implement** the checks and register them. `CheckRegistry.all()` now returns 24 checks.
- [ ] **Step 4: Run** the tests. Expected: pass on both Godot versions.
- [ ] **Step 5: Commit:** `feat(checks): add lifecycle, contract, soak, multi-device and advertising checks`.

---

### Task 7: Checks UI, Results UI, manual checks and collector

**Files:**
- Create:
  - App: `godot/app/checks_mode.gd`, `godot/app/results_mode.gd`, `godot/app/manual_checks.gd`, `godot/app/settings.gd`
  - Collector and summary: `tools/collect.py`, `tools/tests/test_collect.py`, `tools/summarize.py`, `tools/tests/test_summarize.py`
  - Tests: `godot/tests/test_results_mode.gd`
- Modify: `godot/app/shell.gd`. Its default `mode_factory` now builds `ChecksMode` and `ResultsMode` instead of placeholders.

**Interfaces:**
- **`class_name ChecksMode extends AppMode`.** It owns its manager, `BleClient`, `CheckRunner` and a real-time `VirtualClock`. UI:
  - A peripheral status line: name, address, firmware revision.
  - A repeat `SpinBox` (1–50, default 10).
  - An `ItemList` with one row per check: `id · title · passes/runs · last error`.
  - Buttons **Run all**, **Run selected** and **Stop**.
  - A **Manual** section showing M01–M04.
- **`class_name ManualChecks extends VBoxContainer`.** Each of the four rows has **Pass**, **Fail** and **Note** controls. **Record** writes a line with `check = "M0x"`, `pass` true or false, `detail.note`, and `run = 1`, through the same `ResultsWriter`.
  - The M04 row states that it is an observation, not pass/fail, and records `pass: null`.
- **`class_name ResultsMode extends AppMode`.**
  - Lists `user://results/*.jsonl`, with the passes/runs per check for the selected file.
  - **Copy** puts the file text on the clipboard.
  - **Send** POSTs the file to `<collector URL>/results` with the header `X-Platform-Label: <label>`.
    - The collector URL `LineEdit` is persisted in `user://settings.cfg` via `Settings`.
    - On failure the file stays and the error label shows `Send failed: <reason>`.
- **`tools/collect.py`:**
  - `make_server(port: int, out_root: Path) -> http.server.ThreadingHTTPServer`, plus `main(argv)` with `--port 8787 --out results`.
  - `POST /results`:
    - Validates every line as JSON with `check`, `run` and `pass` keys.
    - Validates the `X-Platform-Label` header against `^[a-z0-9][a-z0-9._-]{0,63}$`.
    - Appends to `out_root/<label>/<YYYY-MM-DD>-<addon.source_commit[:7]>.jsonl` and answers `201` with `{"lines": n}`.
    - Any invalid line or label → `400`, and nothing is written.
  - `GET /` → `200 ok`.
- **`tools/summarize.py`:**
  - `summarize(lines: list[dict]) -> dict[str, dict]`: per check, `{passes, runs, skipped}`. Lines with `pass: null` count as observations, not runs.
  - `main(argv)`: `FILE.jsonl…`; prints a Markdown table `check | passes/runs | skipped | bar met`, using the pass bar from Global Constraints.

- [ ] **Step 1: Write the failing tests.**
  - `test_collect.py`:
    - `test_post_writes_file`
    - `test_malformed_line_rejected_nothing_written`
    - `test_bad_label_rejected`, with `../x`
    - `test_get_health`
  - `test_summarize.py`:
    - `test_counts_and_bar`: T21 at 48/50 meets the bar, T05 at 8/10 doesn't.
    - `test_observation_lines_ignored`
  - `test_results_mode.gd`:
    - `test_lists_files_and_summary`
    - `test_send_failure_keeps_file`: point the URL at `http://127.0.0.1:9`. The file still exists and the error label starts with `Send failed:`.
- [ ] **Step 2: Run** `python3 -m unittest tools.tests.test_collect tools.tests.test_summarize -v` and the Godot tests. Expected: failures.
- [ ] **Step 3: Implement** the files.
- [ ] **Step 4: Run** both test suites. Expected: pass.
- [ ] **Step 5: Smoke-test the collector by hand.** Start `python3 tools/collect.py`, run any check on the Mac against the Pico W, and **Send**. Expected: a file appears under `results/macos-arm64/`. Delete it afterwards; it isn't a baseline.
- [ ] **Step 6: Commit:** `feat(app): add checks and results modes, manual checks and LAN collector`.

---

### Task 8: Export presets and acceptance CI (part 2)

**Files:**
- Modify: `godot/export_presets.cfg`. Add these presets, each with the same `include_filter` as the macOS preset (P2 Task 6):
  - **`iOS`:**
    - `application/export_project_only=true`
    - `application/bundle_identifier="io.github.fingerskier.gdble-acceptance"`
    - `application/additional_plist_content=""`: empty on purpose, for C01.
    - Export path `../build/ios/GDBLEAcceptance.ipa`.
  - **`Linux x86_64`:** `binary_format/architecture="x86_64"`.
  - **`Linux arm64`:** `binary_format/architecture="arm64"`.
  - **`Windows x86_64`.**
- Modify: `.github/workflows/ci.yml`. Add the jobs below.
- Create: `tools/ci_has_target.py --target TRIPLE`. It exits 0 when `godot/addons/gdble/BUILD_INFO.json` lists that build target, and 1 otherwise.

**New CI jobs:**
- **`c02`:** matrix `os: [ubuntu-latest, windows-latest, macos-latest, ubuntu-24.04-arm]` × `godot: [4.2.2, 4.7.2]`.
  - Install Godot:
    - On ARM64, download `https://github.com/godotengine/godot-builds/releases/download/<v>-stable/Godot_v<v>-stable_linux.arm64.zip` and set `GODOT`.
    - Elsewhere, use `setup-godot`.
  - On `ubuntu-24.04-arm` only: if `python3 tools/ci_has_target.py --target aarch64-unknown-linux-gnu` exits 1, print `::notice::C02 (arm64) skipped: pinned addon has no Linux arm64 library` and stop with success.
  - Fetch the addon, then run `$GODOT --headless --path godot -- --suite=ci --out=../build/c02.jsonl`. Expected: exit 0.
  - On `macos-latest` only: if the process is killed by macOS privacy enforcement (spec 7.9), rerun with `--checks=T00` and add a workflow annotation saying why.
- **`export-linux-arm64`** (ubuntu-latest):
  1. `setup-godot` with `include-templates: true` (4.7.2).
  2. Fetch the addon. If `python3 tools/ci_has_target.py --target aarch64-unknown-linux-gnu` exits 1, set the job output `has_arm64=false`, print a skip notice, and stop. `c04` only runs when `has_arm64 == 'true'`.
  3. `godot --headless --path godot --export-release "Linux arm64" ../build/linux-arm64/gdble_acceptance.arm64`.
  4. Upload the build.
- **`c04`** (`ubuntu-24.04-arm`, needs `export-linux-arm64`): download the build, then run `./gdble_acceptance.arm64 --headless -- --suite=ci`. Expected: exit 0.
- **`c01`** (macos-latest, Godot 4.7.2 with templates):
  1. Fetch the addon.
  2. If `python3 tools/ci_has_target.py --target aarch64-apple-ios` exits 1, print `::notice::C01 skipped: pinned addon has no iOS slices` and stop with success.
  3. Otherwise export `"iOS"`, find `build/ios/**/*-Info.plist`, and run `plutil -extract NSBluetoothAlwaysUsageDescription raw <plist>`. Expected: exit 0.

- [ ] **Step 1: Add** the presets and `ci_has_target.py`, with a unittest `tools/tests/test_ci_has_target.py` covering present, absent and missing-file cases.
- [ ] **Step 2: Add** the jobs.
- [ ] **Step 3: Push and watch.** `git push -u origin feat/checks`, then `gh run watch -R fingerskier/GDBLE_acceptance`. Expected:
  - `c02` is green on all 8 combinations. With the baseline addon, arm64 shows its skip notice, and macOS may be annotated load-only.
  - `export-linux-arm64` and `c04` skip with notices (the baseline addon has no Linux arm64 library).
  - `c01` skips with its notice (the baseline addon has no iOS slices).
  - P4 Task 5 and P5 Task 7 re-check these jobs once `addon.lock` points at a candidate.
- [ ] **Step 4: Commit:** `ci: add C01/C02/C04 and export presets`.

---

### Task 9: macOS baseline (M4 exit)

**Files:**
- Create: `results/macos-arm64/<YYYY-MM-DD>-ecae959.jsonl`
- Modify: `results/README.md`

- [ ] **Step 1: Set up the bench.** Both Pico W units are powered at fixed positions about 1 m from the Mac, and their serial banners show the expected revisions.
- [ ] **Step 2: Export** the macOS app (P2 Task 6 Step 1) with `addon.lock` at the upstream baseline.
- [ ] **Step 3: Run the full suite.**
  - `open -W -a "build/macos/GDBLE Acceptance.app" --args -- --checks=all --repeat=10 --label=macos-arm64 --out="$PWD/results/macos-arm64/$(date +%F)-ecae959.jsonl"`
  - Expected: the app exits on its own, and the file has one line per check run: 24 checks, with repeats as specified.
- [ ] **Step 4: Summarize.** Run `python3 tools/summarize.py results/macos-arm64/<file>.jsonl`. For each check below the bar:
  - If the harness is wrong, file the fix as a separate commit with a test, then rerun that check.
  - If it's a confirmed GDBLE or btleplug defect, mark it known-failing with a repro (spec 8.5 and 7.8).
- [ ] **Step 5: Record the run** in the `results/README.md` "Runs" table: date, platform, Godot version, addon pin, peripheral revision, passes per check, known-failing list. Record any pass-bar adjustment, with the reason, under "Notes".
- [ ] **Step 6 (optional): Other baselines.** If the hardware is on hand, repeat Steps 3–5 for Windows x86_64, Linux x86_64 and Android, each with its own label.
- [ ] **Step 7: Commit:** `test(results): add macOS baseline`.
- [ ] **Step 8: Review and merge.** Get a Codex or Grok review of `feat/checks`, then `gh pr create -R fingerskier/GDBLE_acceptance --base main --head feat/checks`. Resolve the review comments and merge after the owner's OK.
