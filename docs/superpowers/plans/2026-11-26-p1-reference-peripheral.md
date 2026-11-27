# P1: Reference Peripheral (Pico W) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Firmware for the Pico W and Pico 2 W that advertises as `btleplug-test`. It mirrors btleplug's test GATT profile and adds GDBLE extras. It is generated from one `profile/profile.toml`, has host tests and CI builds, and comes with a Mac-side probe that verifies a flashed board.

**Architecture:**
- `profile/profile.toml` is the single source of truth. `tools/gen_profile.py` emits the BTstack `.gatt` file and the GDScript constants used by P3's checks.
- The firmware has two layers. `peripheral_state.c` is pure C, owns all behavior and state, and is host-tested with CTest. `main.c` is BTstack glue on pico-sdk.
- `tools/probe_peripheral.py` (bleak) exercises a live board from the Mac.

**Tech Stack:** C11, pico-sdk 2.3.1 with its bundled BTstack, CMake ≥ 3.13, arm-none-eabi-gcc, Python 3.12 (stdlib + `unittest`), bleak (probe only), GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-26-gdble-ios-arm64-acceptance-design.md`, sections 6 and 7.1.

**Repo / branch:** `GDBLE_acceptance`, branch `feat/reference-peripheral`, merged into `main` by PR.

## Global Constraints

- **btleplug reference:** commit `1af8299c291f24fca68dfb6b7ef1b5c0475892e1`. The btleplug part of the profile matches it exactly: name `btleplug-test`, UUIDs, properties, fixed values, control opcodes `0x01`–`0x06`, both advertising sets.
- **UUID bases:**
  - btleplug: `XXXXXXXX-b5a3-f393-e0a9-e50e24dcca9e`.
  - GDBLE extras: `XXXXXXXX-0dec-44ff-961e-d89fc4df3745`.
  - New GDBLE attributes never use btleplug's base. The one exception is `dup_notify`, which deliberately reuses `00000301-b5a3-f393-e0a9-e50e24dcca9e`.
- **Build:** boards `pico_w` and `pico2_w`; pico-sdk `2.3.1`.
  - Link `pico_cyw43_arch_none` (Wi-Fi is never started), `pico_btstack_ble`, `pico_btstack_cyw43`, `pico_stdlib`.
  - Reference example: pico-examples `bluetooth/ble_temp_sensor/` (CMake, `btstack_config.h`, `.gatt`).
- **Language:** C, not MicroPython.
- **MTU and payloads:**
  - Accept an ATT MTU up to 247 (`l2cap_set_max_le_mtu(247)`).
  - Configurable payload max 244 bytes.
  - `stream` length 4–180 bytes.
- **Names:**
  - Default device name `btleplug-test`. The second unit is built with `-DGDBLE_REF_NAME=btleplug-test-2`.
  - Firmware revision string `gdble-ref 1.0.0 (<git short sha>)`.
  - DIS model string = board name (`pico_w` / `pico2_w`).
- **Python tools:**
  - Python 3.12, stdlib only, except `tools/probe_peripheral.py` (bleak, pinned with `==` in `tools/requirements-probe.txt`).
  - Run tests from the repo root with `python3 -m unittest discover -s tools/tests -t .`.
- **Generated files:** committed. `python3 tools/gen_profile.py --check` must pass.
- **Git:**
  - Work on the feature branch and commit locally freely. Pushing the feature branch to `origin` is allowed; never push `main` without the owner's OK.
  - Every commit message ends with:
    ```
    Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
    Claude-Session: https://claude.ai/code/session_01QuaTsHYkdmjuNYjZ3yNFQv
    ```
  - Before the PR into `main`, a different agent (Codex or Grok) reviews the branch, and fixes are applied.

## Review Focus

1. **Truncated or empty control writes** are ignored without touching state; for example `gdble_control 0x01` with only 2 bytes. Test: Task 4 `test_truncated_commands_are_ignored`.
2. **Out-of-range `stream` length** below 4 or above 180 is clamped and never overflows the buffer. Test: Task 4 `test_stream_length_is_clamped`.
3. **Writes past a buffer's end,** including prepared writes at a high offset, return ATT `0x07` (invalid offset) and leave the buffer unchanged. Test: Task 4 `test_write_past_end_is_rejected`.
4. **The alternate advertising set** applies for one advertising cycle only; the next connection or `0x05` clears it. Test: Task 4 `test_alt_adv_cleared_on_connect_and_reset`.
5. **`go_silent` with 0 seconds** is a no-op, and the effect is the same whether or not a central is connected. Test: Task 4 `test_go_silent_edge_cases`.

---

### Task 1: Profile source of truth

**Files:**
- Create: `profile/profile.toml`, `tools/__init__.py`, `tools/profile.py`, `tools/tests/__init__.py`, `tools/tests/test_profile.py`

**Interfaces:**
- Produces:
  - `tools.profile.load_profile(path: Path) -> Profile` and `tools.profile.loads_profile(text: str) -> Profile`.
  - Frozen dataclasses:
    - `Profile(schema: int, name: str, btleplug_commit: str, advertising: Advertising, services: tuple[Service, ...], opcodes: dict[str, dict[str, int]], limits: dict[str, int])`
    - `Advertising(appearance: int, tx_power: int, manufacturer_id: int, manufacturer_data: bytes, scan_response_service: str, alt_service_data: bytes)`
    - `Service(key: str, uuid: str, origin: str, primary: bool, includes: tuple[str, ...], characteristics: tuple[Characteristic, ...])`, where `origin` ∈ {`btleplug`, `gdble`, `standard`}
    - `Characteristic(key: str, uuid: str, properties: frozenset[str], value: bytes | None, descriptors: tuple[Descriptor, ...])`
    - `Descriptor(key: str, uuid: str, permissions: frozenset[str], value: bytes | None)`
  - Methods `Profile.service(key) -> Service` and `Profile.characteristic(service_key, char_key) -> Characteristic`.
  - `ProfileError(ValueError)`.
- **Validation** raises `ProfileError` for:
  - a property outside {`read`, `write`, `write_without_response`, `notify`, `indicate`};
  - a UUID that is not lowercase 36-character hyphenated;
  - a duplicate key within its scope;
  - a non-btleplug attribute on btleplug's base, other than `gdble_extras/dup_notify`;
  - an `includes` entry naming an unknown service.
- **TOML encodings:** hex strings for byte values (`value = "01020304"`); integers for ints.

**`profile.toml` content.** Keep services in this order. Characteristic UUIDs use the same base as their service unless noted.

| Service key | UUID | Origin | Primary | Characteristics: key UUID `[properties]` value |
|---|---|---|---|---|
| `control` | `00000001-b5a3-…` | btleplug | yes | `control_point` `00000101` [write] · `control_response` `00000102` [notify] |
| `rw` | `00000002-b5a3-…` | btleplug | yes | `static_read` `00000201` [read] `01020304` · `counter_read` `00000202` [read] · `write_with_resp` `00000203` [write] · `write_without_resp` `00000204` [write_without_response] · `read_write` `00000205` [read, write] · `long_value` `00000206` [read, write] · `error_char` `00000207` [read, write] · `write_log` `00000208` [read] |
| `notify` | `00000003-b5a3-…` | btleplug | yes | `notify` `00000301` [notify] · `indicate` `00000302` [indicate] · `configurable_notify` `00000303` [notify] · `refused_notify` `00000304` [notify] |
| `included` | `00000005-b5a3-…` | btleplug | **no** (secondary) | `included_char` `00000501` [read] `05` |
| `descriptor` | `00000004-b5a3-…` | btleplug | yes, `includes = ["included"]` | `descriptor_test` `00000401` [read] `00`, with descriptors `read_only_descriptor` `000004a1` [read] `deadbeef` and `rw_descriptor` `000004a2` [read, write] |
| `gdble_extras` | `0000a000-0dec-44ff-961e-d89fc4df3745` | gdble | yes | `gdble_control` `0000a001-0dec-…` [write] · `stream` `0000a002-0dec-…` [notify] · `dup_notify` `00000301-b5a3-f393-e0a9-e50e24dcca9e` [notify] |
| `dis` | `0000180a-0000-1000-8000-00805f9b34fb` | standard | yes | `model_number` `00002a24-…` [read] · `firmware_revision` `00002a26-…` [read] |

**Other sections:**
- `[advertising]`: `appearance = 0x0340`, `tx_power = 0`, `manufacturer_id = 0xFFFF`, `manufacturer_data = "bbcc01"`, `scan_response_service = "control"`, `alt_service_data = "01"`.
- `[opcodes.btleplug]`: `start_notifications = 1`, `stop_notifications = 2`, `trigger_disconnect = 3`, `change_advertisements = 4`, `reset_state = 5`, `set_notification_payload = 6`.
- `[opcodes.gdble]`: `stream_start = 1`, `stream_stop = 2`, `go_silent = 3`.
- `[limits]`: `rw_value_size = 256`, `long_value_size = 512`, `notify_payload_max = 244`, `stream_len_min = 4`, `stream_len_max = 180`, `notification_interval_ms = 1000`, `disconnect_delay_ms = 500`, `error_att_code = 0x80`, `refused_ccc_att_code = 0xFC`.
- Top level: `schema = 1`, `name = "btleplug-test"`, `second_name = "btleplug-test-2"`, `btleplug_commit = "1af8299c291f24fca68dfb6b7ef1b5c0475892e1"`.

- [ ] **Step 1: Write the failing tests** in `tools/tests/test_profile.py`:
  - `test_btleplug_part`:
    - `name == "btleplug-test"`.
    - `characteristic("rw","static_read").value == bytes([1,2,3,4])`.
    - `characteristic("notify","refused_notify").properties == {"notify"}`.
    - `service("included").primary is False`.
    - `service("descriptor").includes == ("included",)`.
    - Descriptor `rw_descriptor` permissions `== {"read","write"}`.
  - `test_extras`:
    - `service("gdble_extras").uuid == "0000a000-0dec-44ff-961e-d89fc4df3745"`.
    - The `dup_notify` UUID equals the `notify/notify` UUID `"00000301-b5a3-f393-e0a9-e50e24dcca9e"`.
  - `test_advertising_opcodes_limits`: every value listed above.
  - `test_rejects_bad_profiles`: build inline TOML through `loads_profile` and assert `ProfileError` for:
    - an unknown property `"broadcast"`;
    - an uppercase UUID;
    - a duplicate characteristic key;
    - a gdble characteristic on btleplug's base other than `dup_notify`;
    - `includes = ["nope"]`.
- [ ] **Step 2: Run** `python3 -m unittest tools.tests.test_profile -v`. Expected: ERROR, because `tools.profile` doesn't exist yet.
- [ ] **Step 3: Write `profile/profile.toml`** exactly as tabled, and implement `tools/profile.py`. Parse with `tomllib`; build frozen dataclasses; run the validations.
- [ ] **Step 4: Run** the same command. Expected: all tests pass.
- [ ] **Step 5: Commit:** `git add profile tools && git commit -m "feat(profile): add reference peripheral GATT profile"`, plus the trailers.

---

### Task 2: Generators (BTstack `.gatt` and GDScript constants)

**Files:**
- Create: `tools/gen_profile.py`, `tools/tests/test_gen_profile.py`.
- Generated and committed: `peripheral/pico_w/src/profile.gatt`, `godot/checks/profile_gen.gd`.

**Interfaces:**
- Consumes: `load_profile` (Task 1).
- Produces:
  - **`render_gatt(profile) -> str`.** The order and content of the output:
    1. `PRIMARY_SERVICE, GAP_SERVICE`, then `CHARACTERISTIC, GAP_DEVICE_NAME, READ | DYNAMIC,` and `CHARACTERISTIC, GAP_APPEARANCE, READ, 40 03`.
    2. `PRIMARY_SERVICE, GATT_SERVICE`, then `CHARACTERISTIC, GATT_DATABASE_HASH, READ,` and the Service Changed characteristic (`GATT_SERVICE_CHANGED`, `READ | INDICATE`).
    3. The profile services in order:
       - `SECONDARY_SERVICE` for non-primary services.
       - `INCLUDE_SERVICE, <uuid>` lines right after the including service's declaration.
       - Every characteristic flagged `DYNAMIC`.
       - Property map: read→`READ`, write→`WRITE`, write_without_response→`WRITE_WITHOUT_RESPONSE`, notify→`NOTIFY`, indicate→`INDICATE`.
       - Descriptors use the custom-descriptor form if `compile_gatt.py` supports one (see Step 6).
       - The `dis` service is emitted as `#import <device_information_service.gatt>`.
  - **`render_gdscript(profile) -> str`**, with this exact header: `# GENERATED by tools/gen_profile.py from profile/profile.toml. Do not edit.`, then `class_name ProfileGen extends RefCounted`. Constants:
    - `NAME`, `SECOND_NAME`, `BTLEPLUG_COMMIT`.
    - `SERVICES: Dictionary` (key → uuid).
    - `CHARS: Dictionary`, keyed `"<svc>/<chr>"`, each value `{ "service": uuid, "uuid": uuid, "properties": PackedStringArray, "value": PackedByteArray }`.
    - `ADV: Dictionary` (`appearance`, `tx_power`, `manufacturer_id`, `manufacturer_data: PackedByteArray`, `scan_response_service`, `alt_service_data`).
    - `OPCODES: Dictionary` (`"btleplug"` / `"gdble"` → name → int).
    - `LIMITS: Dictionary`.
  - **`main(argv: list[str]) -> int`.** It writes both files under `--out-root` (default: repo root). With `--check` it writes nothing, returns 1, and prints the stale paths.

- [ ] **Step 1: Write the failing tests:**
  - `test_gatt_characteristics_and_flags`: for every characteristic of a non-`standard` service, its **uppercase** UUID appears on a `CHARACTERISTIC,` line containing its mapped flags and `DYNAMIC`. `standard` services are covered by `test_gatt_standard_services`, through the `#import` line.
  - `test_gatt_secondary_include_order`: the `SECONDARY_SERVICE, 00000005-…` line precedes `PRIMARY_SERVICE, 00000004-…`, which is immediately followed by `INCLUDE_SERVICE, 00000005-…`.
  - `test_gatt_standard_services`: contains `GATT_DATABASE_HASH`, `GATT_SERVICE_CHANGED`, `#import <device_information_service.gatt>`.
  - `test_gdscript_constants`: contains `const NAME := "btleplug-test"`, and `"gdble_extras/dup_notify"` maps to uuid `"00000301-b5a3-f393-e0a9-e50e24dcca9e"`.
  - `test_check_mode`: `main(["--out-root", tmp])` returns 0. After one output file is edited, `main(["--check","--out-root", tmp])` returns 1.
- [ ] **Step 2: Run** `python3 -m unittest tools.tests.test_gen_profile -v`. Expected: ERROR, because the module is missing.
- [ ] **Step 3: Implement `tools/gen_profile.py`** with the interfaces above.
- [ ] **Step 4: Run** the tests. Expected: pass.
- [ ] **Step 5: Generate** with `python3 tools/gen_profile.py`, then `python3 tools/gen_profile.py --check`. Expected: exit 0.
- [ ] **Step 6: Validate the `.gatt` file against BTstack's own compiler.**
  - Run `python3 "$PICO_SDK_PATH/lib/btstack/tool/compile_gatt.py" peripheral/pico_w/src/profile.gatt /tmp/profile.h`. Expected: exit 0.
  - If the 128-bit custom descriptors (`000004a1`, `000004a2`) are rejected, drop them from `render_gatt`. Keep them in `profile.toml`, and add a "btleplug compatibility gaps" line to `peripheral/pico_w/README.md` in Task 5.
- [ ] **Step 7: Commit:** `feat(profile): generate BTstack GATT and GDScript constants`.

---

### Task 3: btleplug drift check

**Files:**
- Create: `tools/verify_btleplug_profile.py`, `tools/tests/test_verify_btleplug_profile.py`.

**Interfaces:**
- **`parse_btleplug_uuids(rust_source: str) -> set[str]`.** It extracts every 128-bit UUID constant from btleplug's `tests/common/gatt_uuids.rs`, normalized to lowercase hyphenated form. Fetch the real file once to see its literal format, and support exactly that format.
- **`compare(profile, uuids: set[str]) -> list[str]`.** It returns one problem line per UUID that is in btleplug but not in the profile's btleplug-origin services, characteristics and descriptors, and per UUID that is in the profile but not in btleplug.
- **`main(argv) -> int`.** It takes `--source PATH` or `--fetch`. `--fetch` downloads `https://raw.githubusercontent.com/deviceplug/btleplug/<btleplug_commit>/tests/common/gatt_uuids.rs`, using the commit from `profile.toml`.

- [ ] **Step 1: Write the failing tests.** Use a **synthetic** Rust fixture string in the same literal format; don't vendor btleplug's file.
  - `test_parse_formats`
  - `test_compare_reports_missing_and_extra` (one missing, one extra)
  - `test_compare_clean`, using a fixture built from the profile's own btleplug UUIDs.
- [ ] **Step 2: Run** `python3 -m unittest tools.tests.test_verify_btleplug_profile -v`. Expected: ERROR.
- [ ] **Step 3: Implement** the module.
- [ ] **Step 4: Run** the tests (pass), then `python3 tools/verify_btleplug_profile.py --fetch`. Expected: exit 0 and `btleplug profile matches 1af8299`.
- [ ] **Step 5: Commit:** `feat(profile): verify btleplug UUIDs against the pinned commit`.

---

### Task 4: Pure peripheral state (host-tested C)

**Files:**
- Create: `peripheral/pico_w/src/peripheral_state.h`, `peripheral/pico_w/src/peripheral_state.c`, `peripheral/pico_w/tests/CMakeLists.txt`, `peripheral/pico_w/tests/test_peripheral_state.c`.

**Interfaces** (C, no BTstack or pico-sdk includes):
```c
#define PS_RW_MAX 256
#define PS_LONG_MAX 512
#define PS_NOTIFY_PAYLOAD_MAX 244
#define PS_STREAM_LEN_MIN 4
#define PS_STREAM_LEN_MAX 180
#define PS_ATT_ERR_INVALID_OFFSET 0x07
enum { PS_ACT_START_PERIODIC = 1u << 0, PS_ACT_STOP_PERIODIC = 1u << 1, PS_ACT_DISCONNECT_DELAYED = 1u << 2,
       PS_ACT_START_STREAM = 1u << 3, PS_ACT_STOP_STREAM = 1u << 4, PS_ACT_GO_SILENT = 1u << 5 };
typedef struct { uint32_t actions; uint16_t silent_seconds; } ps_effect_t;
typedef struct ps_state ps_state_t;   /* fields: see btleplug gatt_profile.h `struct peripheral_state`, plus stream fields */
void        ps_reset(ps_state_t *s);
ps_effect_t ps_btleplug_command(ps_state_t *s, const uint8_t *data, uint16_t len);
ps_effect_t ps_gdble_command(ps_state_t *s, const uint8_t *data, uint16_t len);
void        ps_on_connected(ps_state_t *s);
uint16_t    ps_read_counter(ps_state_t *s, uint8_t out[4]);
uint8_t     ps_write_buffer(uint8_t *buf, uint16_t cap, uint16_t *len, uint16_t offset,
                            const uint8_t *data, uint16_t data_len, bool grow_only);
void        ps_write_without_response(ps_state_t *s, uint16_t offset, const uint8_t *data, uint16_t len);
uint16_t    ps_read_write_log(const ps_state_t *s, uint8_t out[4]);
uint16_t    ps_stream_payload(ps_state_t *s, uint8_t *out, uint16_t cap);
```
Define `struct ps_state` in the header, since the glue needs its fields.

**Semantics.** These are copied from btleplug's `control_service.c` and `test_handlers.c` at the pinned commit.
- **`ps_reset`:**
  - Zeroes counters, all buffer lengths and the buffers themselves, and the write-without-response log.
  - Clears `alt_adv_pending`.
  - Stops periodic notifications and the stream; `stream_seq = 0`.
- **btleplug opcodes:**
  - `0x01` → `START_PERIODIC`.
  - `0x02` → `STOP_PERIODIC`.
  - `0x03` → `DISCONNECT_DELAYED` (the glue waits 500 ms).
  - `0x04` → `alt_adv_pending = true`.
  - `0x05` → reset, plus `STOP_PERIODIC | STOP_STREAM`.
  - `0x06` → when `len > 1`, payload = `data[1..]` truncated to 244 bytes.
  - `len == 0` or an unknown opcode → no actions.
- **gdble opcodes:**
  - `0x01` takes `<u16 LE interval_ms> <u8 len>`. It needs `len ≥ 4`, and `interval_ms > 0` (otherwise no action). The stream length is clamped to 4–180. Effect: `START_STREAM`.
  - `0x02` → `STOP_STREAM`.
  - `0x03` takes `<u16 LE seconds>` and needs `len ≥ 3`. 0 seconds → no action; otherwise `GO_SILENT` with `silent_seconds`.
- **`ps_write_buffer`:**
  - `offset + data_len > cap` → returns `0x07` and changes nothing.
  - Otherwise it copies. With `grow_only`, `*len = max(*len, offset + data_len)`; without it, `*len = offset + data_len`. Returns 0.
- **`ps_write_without_response`:**
  - Stores into `rw_value` using `ps_write_buffer` semantics (ignored on overflow).
  - When `len > 0`: `seq = data[0]`. If `count != 0 && seq != (uint8_t)(last + 1)`, then `out_of_order++`, saturating at 255. Then `last = seq` and `count++`.
- **`ps_read_write_log`:** returns `[count & 0xFF, count >> 8, last_seq, out_of_order]`.
- **`ps_read_counter`:** writes the u32 little-endian counter, then post-increments it.
- **`ps_stream_payload`:** returns `stream_len` bytes: a u32 little-endian `stream_seq`, then `0xA5` filler. It increments `stream_seq` and is capped by `cap`.

- [ ] **Step 1: Write the failing tests** in `test_peripheral_state.c`. Use plain `assert`, and have `main()` call each test and print `ALL PASSED`.
  - `test_reset_zeroes_everything`
  - `test_btleplug_opcodes`
  - `test_set_payload_truncates_to_244`: a 300-byte write gives `notify_payload_len == 244`.
  - `test_truncated_commands_are_ignored`: gdble `0x01` with 2 bytes, gdble `0x03` with 1 byte, and any zero-length command all give `actions == 0` and an unchanged state.
  - `test_stream_length_is_clamped`: len 1 → 4; len 255 → 180; `ps_stream_payload` writes exactly that many bytes.
  - `test_write_past_end_is_rejected`: offset 250 + 10 bytes into the 256-byte buffer returns `0x07`, and the buffer and length are unchanged.
  - `test_alt_adv_cleared_on_connect_and_reset`
  - `test_go_silent_edge_cases`: 0 s → no action; 40 s → `GO_SILENT` with `silent_seconds == 40`.
  - `test_wwr_sequence_tracking`:
    - Writes 0..49 → log `[50,0,49,0]`.
    - A skipped sequence number → `out_of_order == 1`.
    - 300 out-of-order writes saturate at 255.
  - `test_counter_read_le_and_increments`: reads `00 00 00 00`, then `01 00 00 00`.
  - `test_stream_payload_seq_and_filler`: the first two payloads carry sequence numbers 0 and 1, and the remaining bytes are `0xA5`.
- [ ] **Step 2: Run** `cmake -S peripheral/pico_w/tests -B build/host-tests && cmake --build build/host-tests && ctest --test-dir build/host-tests --output-on-failure`. Expected: build failure, because `peripheral_state.c` doesn't exist yet.
- [ ] **Step 3: Implement** `peripheral_state.c` with the semantics above.
- [ ] **Step 4: Run** the same command. Expected: `100% tests passed`.
- [ ] **Step 5: Commit:** `feat(peripheral): add host-tested peripheral state`.

---

### Task 5: BTstack firmware and builds

**Files:**
- Create: `peripheral/pico_w/CMakeLists.txt`, `peripheral/pico_w/pico_sdk_import.cmake` (copied from pico-sdk 2.3.1 `external/`), `peripheral/pico_w/src/main.c`, `peripheral/pico_w/src/btstack_config.h` (start from pico-examples `bluetooth/config/btstack_config_common.h` and `ble_temp_sensor/btstack_config.h`), `peripheral/pico_w/src/version.h.in`, `peripheral/pico_w/README.md`, `.gitignore` (`build/`).

**Interfaces:**
- Consumes: `peripheral_state.h` (Task 4) and the generated `profile.gatt` (Task 2), via `pico_btstack_make_gatt_header(gdble_ref PRIVATE "${CMAKE_CURRENT_LIST_DIR}/src/profile.gatt")`.
- Produces:
  - The `gdble_ref` target, output `build/<board>/gdble_ref.uf2`.
  - CMake cache variable `GDBLE_REF_NAME`, default `btleplug-test`.

**Behavior** of `main.c`. Mirror btleplug's `main.c`, `control_service.c` and `test_handlers.c` at the pinned commit.

*Advertising:*
- **Default set:**
  - Advertising data: flags `0x06`, complete local name, appearance `0x0340`, TX power `0`.
  - Scan response: 128-bit UUID list containing the `control` UUID, plus manufacturer data `FF FF BB CC 01`.
  - Connectable undirected advertising at a fast interval (30–60 ms).
- **Alternate set:** used when `alt_adv_pending` is set as advertising restarts after a disconnect.
  - Advertising data: flags + name.
  - Scan response: 128-bit service data (the `control` UUID in little-endian order, then `0x01`) plus the same manufacturer data.
- **Connections:** one at a time. Call `ps_on_connected` on every connection. Restart advertising on every disconnect.

*Notifications and the stream:*
- **Periodic notifications** (`START_PERIODIC`) run on a 1000 ms timer:
  - If the `notify` CCC is set: a 1-byte counter on `0301`.
  - If the `indicate` CCC is set: a 1-byte counter on `0302`, sent as an indication.
  - If the `configurable_notify` CCC is set and the payload is non-empty: the payload on `0303`.
  - If the `dup_notify` CCC is set: the same 1-byte counter as `0301`.
- **Stream** (`START_STREAM`): a timer at `stream_interval_ms`. When the `stream` CCC is set, ask for a send slot with `att_server_request_can_send_now_event` and send `ps_stream_payload`.
  - Only bump `stream_seq` when a notification is actually queued.
  - If the previous notification is still pending when the timer fires, skip that tick and increment a `stream_skipped` log counter. This means any sequence gap a client sees is a real loss.

*Timed actions:*
- `DISCONNECT_DELAYED` → `gap_disconnect` after 500 ms.
- `GO_SILENT`:
  1. Disconnect if connected.
  2. Disable advertising.
  3. Re-enable it after `silent_seconds`.

*Reads:*
- `0201` → `01 02 03 04`.
- `0202` → `ps_read_counter`.
- `0205` → `rw_value`.
- `0206` → `long_value`, with blob/offset reads.
- `0207` → `ATT_READ_ERROR_CODE_OFFSET + 0x80`.
- `0208` → `ps_read_write_log`.
- `0401` → `00`.
- `0501` → `05`.
- Descriptors, if supported: `04A1` → `DE AD BE EF`; `04A2` → read/write, max 256.

*Writes:*
- `0101` → `ps_btleplug_command`.
- `0203` → sink buffer, max 256.
- `0204` → `ps_write_without_response`.
- `0205` → `rw_value`.
- `0206` → long writes (prepared-write transactions), `grow_only`.
- `0207` → error `0x80`.
- `0304` CCC write → `ATT_ERROR_WRITE_REQUEST_REJECTED` (`0xFC`).
- `gdble_control` → `ps_gdble_command`.
- CCC writes for `0301`, `0302`, `0303`, `stream` and `dup_notify` update the enable flags.

*Device info, MTU and logging:*
- **DIS:** `device_information_service_server_init()`. Model = `PICO_BOARD`; firmware revision from `version.h` (`gdble-ref 1.0.0 (<sha>)`).
- **MTU:** `l2cap_set_max_le_mtu(247)`. Log the negotiated MTU on `ATT_EVENT_MTU_EXCHANGE_COMPLETE`.
- **USB serial** (`pico_enable_stdio_usb`): log lines are prefixed `[gdble-ref]`.
  - Logged: the boot banner (name, revision, board), connect/disconnect with reason, MTU, every control opcode, `stream_skipped`.
  - A `status` line on stdin prints name, revision, connected state, MTU and stream state.

- [ ] **Step 1: Write `CMakeLists.txt` and `main.c`** to the behavior above. Wire every characteristic handle through the generated `profile.h` handle macros.
- [ ] **Step 2: Build all three variants.**
  - `cmake -S peripheral/pico_w -B build/pico_w -DPICO_BOARD=pico_w && cmake --build build/pico_w`
  - The same with `-B build/pico2_w -DPICO_BOARD=pico2_w`.
  - The same with `-B build/pico_w_2 -DPICO_BOARD=pico_w -DGDBLE_REF_NAME=btleplug-test-2`.
  - Expected: each build directory contains `gdble_ref.uf2`.
- [ ] **Step 3: Re-run** the Task 4 host tests. Expected: still passing.
- [ ] **Step 4: Write `peripheral/pico_w/README.md`:**
  - Prerequisites: pico-sdk 2.3.1 with submodules, and the toolchain.
  - The three build commands.
  - BOOTSEL flashing.
  - The serial log and the `status` command.
  - "btleplug compatibility gaps", if any.
  - Credit to btleplug's test peripheral, with a link to the pinned commit.
  - Licensing: read the supplemental BTstack licence shipped with pico-sdk 2.3.1 (linked from the `pico_btstack` documentation), and state whether it covers the **Pico 2 W**. If it doesn't, recommend the Pico W only.
- [ ] **Step 5: Commit:** `feat(peripheral): add Pico W firmware`.

---

### Task 6: Hardware probe (bleak)

**Files:**
- Create: `tools/probe_compare.py`, `tools/probe_peripheral.py`, `tools/requirements-probe.txt`, `tools/tests/test_probe_compare.py`.

**Interfaces:**
- **`probe_compare.DiscoveredChar(uuid: str, properties: frozenset[str])`** and **`DiscoveredService(uuid: str, characteristics: tuple[DiscoveredChar, ...])`.**
- **`probe_compare.normalize_properties(bleak_props: list[str]) -> frozenset[str]`.** Maps `"write-without-response"` to `write_without_response` and keeps `read`, `write`, `notify`, `indicate`.
- **`compare_gatt(profile, services: list[DiscoveredService]) -> list[str]`.** Ignores `00001800-…` and `00001801-…`. Reports each missing or unexpected service or characteristic, and each property mismatch (comparing the profile's set against the discovered set).
- **`compare_advert(profile, name: str, service_uuids: list[str], manufacturer_data: dict[int, bytes]) -> list[str]`.**
- **`probe_peripheral.py --name NAME [--timeout 10]`.** Prints `PASS <step>` or `FAIL <step>: <reason>`, and exits 1 on any failure. Its steps:
  1. Advert.
  2. GATT.
  3. Static read is `01020304`.
  4. The counter increments.
  5. A `0205` write/read round-trip.
  6. Ten write-without-response writes with sequence numbers 0–9, after which `0208` reads `0a 00 09 00`.
  7. Stream: gdble `0x01` with `50 ms / 20 B` for 3 s; sequence numbers strictly increase with no gaps, and the rate is within ±20%.
  8. An indication on `0302` arrives within 3 s of btleplug `0x01`.
  9. Subscribing to `0304` fails.
  10. Reading `0207` fails.
  11. btleplug `0x05` reset.

- [ ] **Step 1: Write the failing tests:**
  - `test_gatt_clean`
  - `test_gatt_missing_char_and_wrong_props`
  - `test_gap_gatt_ignored`
  - `test_advert_mismatch`: wrong manufacturer data and a missing control UUID.
- [ ] **Step 2: Run** `python3 -m unittest tools.tests.test_probe_compare -v`. Expected: ERROR.
- [ ] **Step 3: Implement** `probe_compare.py`, then `probe_peripheral.py`. Pin the latest bleak release with `==` in the requirements file.
- [ ] **Step 4: Run** the tests. Expected: pass.
- [ ] **Step 5: Commit:** `feat(tools): add BLE probe for the reference peripheral`.

---

### Task 7: Peripheral CI

**Files:**
- Create: `.github/workflows/peripheral.yml`

**Workflow contents.** It triggers on `push` and `pull_request` for `profile/**`, `tools/**`, `peripheral/**` and the workflow file itself. Three jobs:
- **`tools`** (ubuntu-latest, Python 3.12):
  - The unittest discovery command.
  - `python3 tools/gen_profile.py --check`.
  - `python3 tools/verify_btleplug_profile.py --fetch`.
- **`host-tests`** (ubuntu-latest): the Task 4 cmake/ctest command.
- **`firmware`** (ubuntu-latest, matrix `board: [pico_w, pico2_w]`):
  1. `apt-get install cmake gcc-arm-none-eabi libnewlib-arm-none-eabi libstdc++-arm-none-eabi-newlib libusb-1.0-0-dev pkg-config`.
  2. `git clone --depth 1 --branch 2.3.1 https://github.com/raspberrypi/pico-sdk` and `git -C pico-sdk submodule update --init --depth 1`.
  3. Set `PICO_SDK_PATH`.
  4. Build.
  5. Upload `gdble-ref-${board}.uf2`.

- [ ] **Step 1: Write** the workflow.
- [ ] **Step 2: Push and watch.** `git push -u origin feat/reference-peripheral`, then `gh run watch -R fingerskier/GDBLE_acceptance`. Expected: all jobs succeed, and the artifacts list contains two UF2 files.
- [ ] **Step 3: Commit** any fixes: `ci: build and test the reference peripheral`.

---

### Task 8: Hardware verification (M1 exit)

**Files:**
- Create: `peripheral/pico_w/VERIFICATION.md`

- [ ] **Step 1: Flash.** Hold BOOTSEL, plug in the board, and copy the `pico_w` (or `pico2_w`) UF2. Flash unit 2 with the `btleplug-test-2` build.
- [ ] **Step 2: Check the serial log.** Run `screen /dev/tty.usbmodem* 115200`. Expected: the banner shows the name and revision, and typing `status` prints the state.
- [ ] **Step 3: Probe both units.**
  - `python3 -m venv .venv-probe && .venv-probe/bin/pip install -r tools/requirements-probe.txt`
  - `.venv-probe/bin/python tools/probe_peripheral.py --name btleplug-test`. Expected: every step `PASS`.
  - Repeat with `--name btleplug-test-2`.
- [ ] **Step 4: Hand-check in nRF Connect** against `profile.toml`:
  - Every service, characteristic and property.
  - The DIS strings.
  - Database Hash and Service Changed are present.
  - The `0304` subscription is rejected.
  - Both advertising sets: btleplug `0x04`, disconnect, rescan, then `0x05`.
- [ ] **Step 4b (optional, spec 6.5 stretch):** in a btleplug checkout at `1af8299`, run `cargo test --test '*' -- --ignored` with `BTLEPLUG_TEST_PERIPHERAL=btleplug-test`. Record which tests pass against the Pico W. These results speak for btleplug 0.13.5, not GDBLE's 0.12.0. Don't block on failures.
- [ ] **Step 5: Record** the date, board, revision, the MTU from the serial log, the probe output and any gaps in `VERIFICATION.md`. Commit: `docs(peripheral): record hardware verification`.
- [ ] **Step 6: Review and merge.** Get a Codex or Grok review of `feat/reference-peripheral` against `main`, and fix the findings. Open the PR with `gh pr create -R fingerskier/GDBLE_acceptance --base main --head feat/reference-peripheral`, then watch it for review comments and resolve them.
