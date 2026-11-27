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
- Every preset carries `include_filter="app/pin.json, app/build_commit.txt, addons/gdble/BUILD_INFO.json"`; the three files are inside the exported `.pck`.
- Exporting with 4.7.2 writes untracked `*.uid` files and `godot/icon.svg.import`. They are gitignored (`godot/**/*.uid`, `godot/**/*.import`).
