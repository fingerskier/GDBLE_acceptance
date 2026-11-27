# GDBLE reference peripheral (Pico W / Pico 2 W)

C firmware for the Raspberry Pi Pico W (RP2040) and Pico 2 W (RP2350). It advertises as
`btleplug-test` and serves btleplug's test GATT profile plus the GDBLE extras, so that both
btleplug's hardware suite and GDBLE's acceptance checks can run against it.

- `profile/profile.toml` is the source of truth. `tools/gen_profile.py` generates
  `src/profile.gatt` (the GATT database) and `src/profile_values.h` (names, fixed values,
  advertising fields, opcodes and limits) from it; don't edit either by hand. CI fails if they
  are stale.
- `src/peripheral_state.c` owns the behaviour and the test state. It is plain C and
  host-tested (`tests/`).
- `src/main.c` is the BTstack glue: advertising, the GATT callbacks, timers, the serial log.

## Prerequisites

- **pico-sdk 2.3.1 with its submodules** (BTstack, cyw43-driver, TinyUSB and others):

  ```sh
  git clone --branch 2.3.1 https://github.com/raspberrypi/pico-sdk
  git -C pico-sdk submodule update --init
  export PICO_SDK_PATH=$PWD/pico-sdk
  ```

- **An `arm-none-eabi` GCC toolchain**, either on `PATH` or named by `PICO_TOOLCHAIN_PATH`.
  Built and tested with Arm GNU Toolchain 15.3.Rel2.
- CMake 3.13 or newer (tested with 4.5.1), `make` or Ninja, and Python 3, which runs BTstack's
  `compile_gatt.py` during the build.
- **`pycryptodomex`**, which `compile_gatt.py` imports to compute the GATT Database Hash:

  ```sh
  pip3 install pycryptodomex
  ```

  Without it, `compile_gatt.py` tries PyCryptodome (`pycryptodome`), then an `openssl` that
  supports CMAC (macOS's LibreSSL 3.3.6 and OpenSSL 4.1 both work). With none of these it
  prints a warning and uses a random hash.
- Network access for the first build in each build directory. When no `picotool` is
  installed, pico-sdk downloads and builds one, with a CMake warning that says so. Set
  `PICOTOOL_FETCH_FROM_GIT_PATH` to a shared directory to build it only once.

No CMake workarounds are needed: with CMake 4.5.1, configuring doesn't hit the
"Compatibility with CMake < 3.5 has been removed" error, so `CMAKE_POLICY_VERSION_MINIMUM` is
not required.

## Build

From the repository root:

```sh
cmake -S peripheral/pico_w -B build/pico_w -DPICO_BOARD=pico_w && cmake --build build/pico_w
cmake -S peripheral/pico_w -B build/pico2_w -DPICO_BOARD=pico2_w && cmake --build build/pico2_w
cmake -S peripheral/pico_w -B build/pico_w_2 -DPICO_BOARD=pico_w -DGDBLE_REF_NAME=btleplug-test-2 && cmake --build build/pico_w_2
```

Each build directory ends up with `gdble_ref.uf2` (plus `.elf`, `.bin`, `.hex` and `.dis`).
The third build is the second unit, used by the multi-device check. If the second unit is a
Pico 2 W, build it with `-DPICO_BOARD=pico2_w -DGDBLE_REF_NAME=btleplug-test-2`.

- **`GDBLE_REF_NAME`** (CMake cache variable) is the advertised name and the GAP device name.
  Left empty, the default, it is the profile's `name`, `btleplug-test`. It can be at most 19
  bytes, because of the advertising data limit.
- **The firmware revision** in the Device Information service is
  `gdble-ref 1.0.0 (<git short sha>)`, with `-dirty` after the sha when tracked files had
  uncommitted changes. CMake sets it when it configures, from
  `git describe --always --dirty --abbrev=7 --exclude=*`; outside a git checkout the sha is
  `unknown`. Re-run the configure step after editing or committing (the commands above always
  do), so the revision names what you built. CI builds its UF2 artifacts from the pushed
  commit, or for a pull request from the PR's head commit, so their revision names a commit you
  can check out.
- **The DIS model string** is the board name, `pico_w` or `pico2_w`.

The state layer's host tests:

```sh
cmake -S peripheral/pico_w/tests -B build/host-tests && cmake --build build/host-tests && ctest --test-dir build/host-tests --output-on-failure
```

## Flashing (BOOTSEL)

1. Hold the **BOOTSEL** button while plugging the board into USB, then let go. It mounts as a
   USB drive: `RPI-RP2` for a Pico W, `RP2350` for a Pico 2 W.
2. Copy the matching UF2 onto that drive, for example on macOS:

   ```sh
   cp build/pico_w/gdble_ref.uf2 /Volumes/RPI-RP2/      # Pico W
   cp build/pico2_w/gdble_ref.uf2 /Volumes/RP2350/      # Pico 2 W
   ```

3. The board reboots by itself and starts advertising. Flash the second unit with
   `build/pico_w_2/gdble_ref.uf2` in the same way.

Use the UF2 built for the board: `pico_w` builds are for the Pico W (UF2 family `rp2040`),
`pico2_w` builds for the Pico 2 W (`rp2350-arm-s`).

## Serial log and the `status` command

The firmware logs over USB serial (CDC); the UART is not used. On macOS:

```sh
screen /dev/tty.usbmodem* 115200
```

The baud rate is ignored over USB, with one exception: opening the port at 1200 baud reboots
the board into BOOTSEL mode (pico-sdk's default), which is handy for reflashing.

Every line the firmware prints starts with `[gdble-ref]`:

- The banner: name, firmware revision and board, then the Bluetooth address. USB serial drops
  output while no terminal is attached, so the banner is printed at boot and again each time
  a terminal opens the port.
- The advertising set in use, each time advertising starts.
- Connections (peer address and connection interval) and disconnections (HCI reason code).
- The negotiated ATT MTU.
- Every control opcode, btleplug's and GDBLE's, including ignored and unknown ones.
- CCC writes (subscribe and unsubscribe).
- `stream_skipped=<n>` when stream ticks are skipped (at most one line a second), and a
  summary when the stream stops.

Type `status` and press Enter to get one line with the current state:

```text
[gdble-ref] status name=btleplug-test fw="gdble-ref 1.0.0 (<sha>)" board=pico_w connected=yes peer=<address> mtu=<mtu> silent=no periodic=off stream=on stream_subscribed=yes interval_ms=50 len=20 seq=<n> stream_skipped=0
```

BTstack's own log output and its HCI packet dump are off. For debugging, add `WANT_HCI_DUMP=1`
to the `target_compile_definitions` in `CMakeLists.txt`; those lines have no prefix.

## Verify a flashed board

`tools/probe_peripheral.py` connects to a flashed board over BLE and checks it against
`profile/profile.toml`. It needs [bleak](https://github.com/hbldh/bleak), pinned in
`tools/requirements-probe.txt`, so give it a virtual environment (`.venv*/` is git-ignored).
From the repository root, with the board powered and advertising:

```sh
python3 -m venv .venv-probe
.venv-probe/bin/pip install -r tools/requirements-probe.txt
.venv-probe/bin/python tools/probe_peripheral.py --name btleplug-test
.venv-probe/bin/python tools/probe_peripheral.py --name btleplug-test-2   # the second unit
```

On macOS the terminal needs Bluetooth permission (System Settings > Privacy & Security >
Bluetooth); macOS asks the first time. `--timeout` (default 10 seconds) bounds the scan and the
connection. A healthy board passes every step, and the probe exits 0:

```text
PASS advert
PASS setup-reset
PASS gatt
PASS static read
PASS counter increments
PASS write/read round trip
PASS long write
PASS write without response
PASS stream
PASS indication
PASS refused subscribe
PASS error read
PASS reset
```

A failed step prints `FAIL <step>: <reason>` instead, the other steps still run, and the probe
exits 1. If no board with that name advertises within the timeout, it prints
`FAIL advert: no device named ...` and stops; `FAIL connect: ...` means the connection itself
failed. The steps:

- `advert`: the name is one of the profile's two, the scan response lists the control service,
  and the manufacturer data is `BB CC 01` for company `0xFFFF` (the default set).
- `setup-reset`: btleplug `0x05`, for a known starting state.
- `gatt`: every service and characteristic, with its properties. A standard service (DIS) may
  serve more characteristics, and the secondary service may be missing from the top-level
  list, as CoreBluetooth shows it only under the service that includes it.
- `static read`: `0201` reads `01 02 03 04`.
- `counter increments`: two reads of `0202` differ by one.
- `write/read round trip`: `0205` reads back what was written.
- `long write`: all 512 bytes of `0206`, written with a response, which takes Prepare Write
  requests and an Execute Write, read back byte for byte.
- `write without response`: ten writes to `0204` numbered 0 to 9, after which `0208` reads
  `0a 00 09 00`.
- `stream`: GDBLE `0x01` at 50 ms and 20 bytes for 3 seconds. The sequence numbers must have
  no gaps, and the rate must be within 20% of one every 50 ms.
- `indication`: an indication on `0302` arrives within 3 seconds of btleplug `0x01`.
- `refused subscribe`: subscribing to `0304` fails.
- `error read`: reading `0207` fails.
- `reset`: after btleplug `0x05`, `0208` reads `00 00 00 00`.

## Behaviour

The services, characteristics, properties, fixed values and opcodes are in
`profile/profile.toml`. What it doesn't say:

- **Advertising.** Connectable, undirected, every 30–60 ms.
  - Default set. Advertising data: flags `0x06`, the complete local name, appearance
    `0x0340` and TX power `0`. Scan response: a complete list of 128-bit service UUIDs holding
    the control service, and manufacturer data `FF FF BB CC 01` (company `0xFFFF`).
  - Alternate set. After btleplug opcode `0x04`, the next restart after a disconnect uses it.
    Advertising data: flags and the name. Scan response: 128-bit service data (the control
    service UUID, then `01`) and the same manufacturer data. The next connection, or opcode
    `0x05`, clears the request, so the restart after that uses the default set again.
- **Connections.** One at a time. Advertising restarts after every disconnect. A disconnect
  also stops the periodic notifications and the stream, clears all subscriptions (nothing is
  bonded), and drops any queued long write.
- **Periodic notifications** (btleplug `0x01`, every 1000 ms) go to each subscribed
  characteristic:
  - A counter byte on `0301`, and the same byte on `dup_notify`.
  - A separate counter byte on `0302`, sent as an indication.
  - The configurable payload on `0303`. As in btleplug's firmware, it isn't sent while it is
    longer than the ATT MTU minus 3.
- **The stream** (GDBLE `0x01 <u16 interval_ms> <u8 len>`) ticks every `interval_ms`. While
  `stream` is subscribed, each tick sends one notification of `len` bytes (4–180, capped at
  the ATT MTU minus 3): a little-endian u32 sequence number, then `0xA5` filler.
  - A tick that finds the previous notification still waiting for a send slot is skipped and
    counted as `stream_skipped`.
  - The sequence number only advances when a notification is queued. Any gap a client sees
    is therefore a notification that was really lost.
- **Timed actions.**
  - btleplug `0x03`: the peripheral disconnects 500 ms later.
  - GDBLE `0x03 <u16 seconds>`: advertising stops at once. A connected central is
    disconnected 500 ms later, after the write response has gone out. Advertising resumes
    `seconds` after the command.
- **Long writes** (Prepare Write and Execute Write) work on `0101`, `0203`, `0205`, `0206` and
  `gdble_control`. The segments must be for one characteristic, and each must start where the
  previous one ended. They are reassembled and applied as one write on Execute: `0206` grows
  the way a single write would, and a control-point command runs once, at Execute.
  - A segment that would end past the characteristic's maximum size (256 bytes for `0203` and
    `0205`; 512 for `0206` and the two control points), or that leaves a gap or goes back,
    makes Execute fail with Invalid Offset (`0x07`), and the value stays unchanged. Each
    Prepare Write request still succeeds; the error answers the Execute Write request.
  - Cancelling (Execute Write with flags `0x00`) or disconnecting drops the queued segments
    and any error, so the next long write starts clean.
- **ATT MTU.** Up to 247.

## btleplug compatibility gaps

- **The `04A1` and `04A2` descriptors are missing.** BTstack's `compile_gatt.py` has no
  `.gatt` token for custom 128-bit descriptors (it only knows the standard 16-bit ones), so
  `profile.gatt` leaves them out and characteristic `0401` has no descriptors. Four tests in
  btleplug's suite need them and fail against this firmware:
  - `test_descriptor_discovery`
  - `test_read_only_descriptor`
  - `test_read_write_descriptor_roundtrip`
  - `test_operations_across_peripheral_triggered_disconnect`, which reads `04A1` in one of its
    cycles

  GDBLE's API has no descriptor calls, so the GDBLE acceptance checks don't need them.
- **Extra attributes.** The firmware also serves the GATT service (Database Hash, Service
  Changed), the Device Information service and the GDBLE extras service. BTstack's DIS server
  answers all nine DIS characteristics: model and firmware revision are set, the rest are
  empty or zero. btleplug's tests only check that their own services and characteristics are
  present, so the extras shouldn't matter.
  - `dup_notify` reuses `0301`'s UUID on purpose. btleplug sorts characteristics by UUID and
    then by service UUID, so when its tests look up `0301` by UUID they get the Notification
    service's copy.
- **One characteristic per long write.** A prepared write to a second characteristic in the
  same transaction gets Prepare Queue Full (`0x09`), where btleplug's Zephyr firmware queues
  both. btleplug's suite never does this.

## Credits

The btleplug part of the profile and the firmware's behaviour follow btleplug's Zephyr test
peripheral at commit
[`1af8299`](https://github.com/deviceplug/btleplug/tree/1af8299c291f24fca68dfb6b7ef1b5c0475892e1/test-peripheral)
(BSD-3-Clause, Copyright (c) 2020-2021, Nonpolynomial). The UUIDs, values, opcodes,
advertising sets and behaviour are reproduced; no btleplug code is copied.

`src/btstack_config.h` is a copy of pico-examples' (sdk-2.3.1)
`bluetooth/config/btstack_config_common.h`, and `pico_sdk_import.cmake` is copied from
pico-sdk 2.3.1. Both are BSD-3-Clause, by Raspberry Pi.

## Licensing

- The code in this directory is under the repository's MIT licence.
- **pico-sdk** is BSD-3-Clause.
- **BTstack** (BlueKitchen GmbH) is under its own licence, `lib/btstack/LICENSE` in the SDK,
  which allows non-commercial use only. Raspberry Pi adds a supplemental licence. It ships
  with pico-sdk 2.3.1 as `src/rp2_common/pico_btstack/LICENSE.RP`, and the `pico_btstack`
  documentation links to it.
  - It grants purchasers of a "Product" a licence to use BTstack with Products, and limits
    all use of BTstack to Products and products derived from them.
  - It defines "Product" as "Raspberry Pi hardware products Pico W, Pico WH, Pico 2 W, Pico 2
    WH, and RM2".
  - **So it covers the Pico 2 W as well as the Pico W**, and either board can be used for the
    rig. Run this firmware only on those boards.
- **cyw43-driver** (`lib/cyw43-driver/LICENSE.RP`) may only be used with Raspberry Pi's own
  chips, which includes both the RP2040 and the RP2350.
