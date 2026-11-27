# P2: Fork Setup, Addon Pinning, English Explorer and App Shell Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** This plan delivers five things:
- The fork has its upstream remote and three work branches.
- The acceptance repo fetches a pinned, hash-verified GDBLE addon.
- Upstream's demo debugger gains an English UI (fork branch `demo-i18n`, optional PR 1).
- That debugger is vendored as the acceptance app's **Explore** mode, inside a tabbed shell that keeps one BLE mode live at a time.
- Explore works on macOS against the Pico W (M2 exit).

**Architecture:**
- **Translation:** done in the fork as a runtime `Translation` built from a dictionary keyed by the existing Chinese strings. That avoids Godot's CSV import step, so it works in headless tests.
- **Vendoring:** `tools/sync_explorer.py` copies `demo/debugger/` and `demo/node_2d.tscn` from an exact fork commit, and records per-file hashes in `VENDORED.md`. There are no local edits.
- **Shell:** `godot/app/shell.gd` owns a tab bar and exactly one `AppMode` at a time, tearing the previous one down before the next one starts.

**Tech Stack:** Godot 4.2.2 (authoring) and 4.7.2, GDScript, Python 3.12 (stdlib + `unittest`), `git`, `gh`, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-26-gdble-ios-arm64-acceptance-design.md`, sections 5, 7.1–7.3, 7.10, 8.0, 8.1 and 8.4.

**Repos / branches:**
- `../GDBLE` (fork): branches `demo-i18n`, `linux-arm64`, `ios`.
- `GDBLE_acceptance`: branch `feat/explorer-shell`, merged into `main` by PR.

## Global Constraints

- **Godot:**
  - Author the acceptance project in **Godot 4.2.2** (`config_version=5`, feature tag `"4.2"`), with the Compatibility renderer (`gl_compatibility`).
  - Run every Godot test on **4.2.2 and 4.7.2**.
- **Fork branches:**
  - `master` stays identical to `upstream/master` (`ecae959ef60b631b3538fad4745ddc482ade8740`).
  - Work only on `demo-i18n`, `linux-arm64` and `ios`, which contain source, CI and docs only (no binaries).
  - Pushing feature branches to the fork (`origin`) is allowed. **Never push to upstream.**
- **Upstream posts:** nothing goes upstream (issue comment or PR) without the owner's explicit OK for that specific post.
- **Upstream style:** conventional commits (`feat(demo): …`, `test: …`, `docs: …`).
- **Addon pinning:** `addon.lock` names exactly one source.
  - The baseline is `commit = "ecae959ef60b631b3538fad4745ddc482ade8740"` with `source_sha256 = "eac97287ca3f62975d079b9e2b2f2c67984314d6f2f3282d0e9cacdcb6fc023e"`, repo `https://github.com/Fantety/GDBLE`.
  - Runs that use `--path` are marked `pinned: false`.
- **Vendored explorer:** zero local edits. Any change goes to the fork's `demo-i18n` branch, which is then re-synced.
- **Translation:**
  - Keys are the existing Chinese strings.
  - One `en` translation.
  - The demo's fallback locale is `zh`.
  - The acceptance app forces `en` at startup.
- **Python tools:** stdlib only. Tests run with `python3 -m unittest discover -s tools/tests -t .`.
- **Godot tests** run with `godot --headless --path godot --script res://tests/run_tests.gd`, which prints `ACCEPTANCE TESTS PASSED` and exits 0.
- **No `class_name` globals:** every script reaches others through `const X = preload("res://…")` and `extends "res://…"`, as the vendored debugger does. Headless `--script` runs on a clean checkout have no global class cache. Declaring `class_name` is fine for readability; referring to a class by its global name is not.
- **Commit trailers:** every commit message ends with
  ```
  Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
  Claude-Session: https://claude.ai/code/session_01QuaTsHYkdmjuNYjZ3yNFQv
  ```
- **Reviews:** a different agent (Codex or Grok) reviews each branch before its PR.

## Review Focus

1. **Rapid mode switching** (Explore → Checks → Explore before teardown has finished) never leaves two `BluetoothManager`s alive; the last request wins. Test: Task 5 `test_rapid_switch_never_overlaps`.
2. **A device that never reports `disconnected`** still lets teardown finish within 3 s, and the mode is freed anyway. Test: Task 5 `test_teardown_is_bounded`.
3. **A lock pointing at an addon whose `SHA256SUMS` lists a missing file** makes fetch fail, naming the file. Test: Task 2 `test_missing_listed_file_fails`.
4. **A phone with OS locale `zh`** still gets an English acceptance app. Test: Task 5 `test_locale_forced_english`.
5. **A local edit to a vendored file** makes `sync_explorer.py --check` fail, naming the file. Test: Task 4 `test_check_detects_local_edit`.

---

### Task 1: Fork setup and kickoff draft

**Files:**
- Create (acceptance repo): `docs/upstream/issue-5-kickoff.md`

- [ ] **Step 1: Add the upstream remote.**
  - `git -C ../GDBLE remote add upstream https://github.com/Fantety/GDBLE.git && git -C ../GDBLE fetch upstream`
  - `git -C ../GDBLE rev-parse master upstream/master`. Expected: both print `ecae959ef60b631b3538fad4745ddc482ade8740`. If upstream has moved, stop and tell the owner.
- [ ] **Step 2: Create the branches.** `for b in demo-i18n linux-arm64 ios; do git -C ../GDBLE branch $b master; done`. Expected: `git -C ../GDBLE branch --list` shows all three.
- [ ] **Step 3: Enable Actions on the fork.** Run `gh api repos/fingerskier/GDBLE/actions/permissions`.
  - If it shows `"enabled": false`, ask the owner to enable Actions on the fork, or get their OK to run `gh api -X PUT repos/fingerskier/GDBLE/actions/permissions -F enabled=true`.
  - Expected afterwards: `"enabled": true`.
- [ ] **Step 4: Draft the issue #5 comment** in `docs/upstream/issue-5-kickoff.md`.
  - Content: iOS and Linux arm64 (64-bit Pi OS) support is in progress, AI-assisted, with hardware results from a reproducible Pico W bench (link to `GDBLE_acceptance`). It asks whether PRs are welcome, and mentions the optional English-UI PR.
  - Format: English, then a 2–3 line Chinese summary.
- [ ] **Step 5: Ask the owner** to approve posting it. Only after the OK, run `gh issue comment 5 -R Fantety/GDBLE --body-file docs/upstream/issue-5-kickoff.md`.
- [ ] **Step 6: Commit** in the acceptance repo: `docs: draft upstream kickoff comment`.

---

### Task 2: Acceptance skeleton and addon pinning

**Files:**
- Create: `addon.lock`, `tools/addon_lock.py`, `tools/fetch_addon.py`, `tools/tests/test_fetch_addon.py`, `godot/project.godot`, `godot/icon.svg`, `.gitignore` (`godot/addons/`, `godot/.godot/`, `godot/app/pin.json`, `godot/app/build_commit.txt`, `build/`, `.venv*`)

**Interfaces:**
- **`addon_lock.AddonLock`** (frozen dataclass):
  ```
  source: Literal["commit", "artifact"]
  repo: str
  commit: str | None
  run_id: int | None
  artifact: str | None
  source_sha256: str
  ```
- **`addon_lock.load_lock(path: Path) -> AddonLock`** raises `LockError(ValueError)` in these cases:
  - `commit` mode without a 40-hex `commit`;
  - `artifact` mode without `run_id` and `artifact`;
  - `source_sha256` that isn't 64 hex characters.
- **`fetch_addon.verify_addon(addon_dir: Path, expected_source_sha256: str | None) -> dict`** returns the parsed `BUILD_INFO.json`. It raises `AddonError(ValueError)` in these cases:
  - a `SHA256SUMS` line whose file is missing, with the message naming the file;
  - a hash mismatch;
  - a file on disk that `SHA256SUMS` doesn't list;
  - `BUILD_INFO.release_ready` is not true;
  - `expected_source_sha256` is given and differs from `BUILD_INFO.source_sha256`.
- **`fetch_addon.fetch(lock: AddonLock, dest: Path) -> Path`:**
  - **commit mode:** `git clone --filter=blob:none --no-checkout <repo> <tmp>`, then `git -C <tmp> sparse-checkout set addons/gdble`, then `git -C <tmp> checkout <commit>`.
  - **artifact mode:** `gh run download <run_id> -R <repo-owner/name> -n <artifact> -D <tmp>`.
  - In both modes: verify the addon, replace `dest`, and write `godot/app/pin.json` = `{pinned, source, repo, commit, run_id, artifact, source_sha256}`. It isn't a hidden file, so exports can include it (Task 6 `include_filter`).
- **`fetch_addon.main(argv) -> int`:** `--lock` (default `addon.lock`), `--path DIR` (copy a local addon and write `pinned: false`), `--dest` (default `godot/addons/gdble`).

- [ ] **Step 1: Write the failing tests** against fixture addons built in a temp dir, each with `SHA256SUMS` and `BUILD_INFO.json` generated by a test helper:
  - `test_lock_modes_and_errors`
  - `test_verify_clean`
  - `test_tampered_file_fails`
  - `test_unlisted_file_fails`
  - `test_missing_listed_file_fails`: the message contains the file name.
  - `test_wrong_source_sha_fails`
  - `test_not_release_ready_fails`
  - `test_path_override_writes_unpinned`
- [ ] **Step 2: Run** `python3 -m unittest tools.tests.test_fetch_addon -v`. Expected: ERROR.
- [ ] **Step 3: Implement** both modules. Write `addon.lock`:
  ```toml
  source = "commit"
  repo = "https://github.com/Fantety/GDBLE"
  commit = "ecae959ef60b631b3538fad4745ddc482ade8740"
  source_sha256 = "eac97287ca3f62975d079b9e2b2f2c67984314d6f2f3282d0e9cacdcb6fc023e"
  ```
  Write `godot/project.godot` (4.2 format, name "GDBLE Acceptance", `gl_compatibility` for desktop and mobile, main scene `res://app/main.tscn`).
- [ ] **Step 4: Run** the tests (pass), then `python3 tools/fetch_addon.py`. Expected: `godot/addons/gdble/gdble.gdextension` exists, and `godot/app/pin.json` has `"pinned": true`.
- [ ] **Step 5: Commit:** `feat: pin and verify the GDBLE addon`.

---

### Task 3: English UI for the demo debugger (fork branch `demo-i18n`)

**Files** (all in `../GDBLE`, on `demo-i18n`):
- Create: `demo/debugger/i18n.gd`, `scripts/test_demo_i18n.py`
- Modify: `demo/debugger/{codec,controller,debugger,device_panel,gatt_panel,log_panel,log_store,session}.gd` (wrap every user-visible Chinese literal: about 76 lines, 8 of them format strings); `demo/debugger/tests/debugger_test.gd`; `demo/project.godot`; `README_EN.md` and `README.md` (one sentence each in the demo section); `demo/DEMO_GUIDE.md` (one sentence)

**Interfaces:**
- **`demo/debugger/i18n.gd`:**
  - `const EN := { "<中文原文>": "<English>", … }`
  - `static func install() -> void`: idempotent. Registers one `Translation` with `locale = "en"` built from `EN`, via `TranslationServer.add_translation`.
  - Called as the first line of `debugger.gd` `_ready()` and of `controller.gd` `configure()`.
- **Literal wrapping:**
  - Wrap each literal at its point of use with `tr("…")`.
  - Format strings become `tr("当前设备：%s · %s · %s") % [...]`: translate first, then format.
  - Device names and test data stay untranslated.
  - **Inside `static func`s** (for example in `codec.gd`), use `TranslationServer.translate("…")`, because `tr()` is an instance method.
  - **Literals inside `const` dictionaries or arrays** (for example in `controller.gd`) stay as Chinese keys. Translate them where they're consumed, because a constant can't call a function.
- **Locale:**
  - `demo/project.godot`: `[internationalization] locale/fallback="zh"`.
  - **Pinned translation:** `"GDBLE 调试工具"` → `"GDBLE Debugger"`.
  - Translate the rest consistently with `README_EN.md` terminology.

- [ ] **Step 1: Write the failing Python test** `scripts/test_demo_i18n.py` (unittest, picked up by upstream's `python3 -m unittest discover -s scripts -p 'test_*.py'`):
  - `test_every_cjk_literal_is_translated`: every line in `demo/debugger/*.gd` (excluding `tests/` and `i18n.gd`) that has a string literal containing CJK must contain `tr(` or `TranslationServer.translate(`. The exception is lines inside a `const` declaration. For each such constant, there must be a `tr(` or `TranslationServer.translate(` call that consumes the constant's name; check it with a regex.
  - `test_every_literal_has_english`: each such literal is a key in `i18n.gd` `EN`. Parse the dict with a regex over `"key": "value"` pairs.
  - `test_english_has_no_cjk`
  - `test_placeholders_match`: the multiset of `%s` / `%d` / `%.1f`-style placeholders is equal for key and value.
- [ ] **Step 2: Run** `python3 -m unittest scripts.test_demo_i18n -v` from `../GDBLE`. Expected: FAIL, listing the untranslated lines.
- [ ] **Step 3: Write the failing Godot assertion** in `debugger_test.gd`:
  - First line of `_run()`: `TranslationServer.set_locale("zh")`.
  - Add `_english_check()`, called just before the final `print("GDBLE debugger test passed.")`:
    1. `TranslationServer.set_locale("en")`.
    2. Instantiate `res://node_2d.tscn` with the fake controller and await two frames.
    3. Assert the title label text `== "GDBLE Debugger"`.
    4. Restore `"zh"`.
- [ ] **Step 4: Implement** `i18n.gd`, the wrapping, the dictionary, the project setting and the doc sentences.
- [ ] **Step 5: Run the tests.**
  - `python3 -m unittest scripts.test_demo_i18n -v`. Expected: pass.
  - `GODOT=<godot-4.2.2> python3 scripts/test-godot.py --mode debugger`, then the same with Godot 4.6.1 and with 4.7.2. Expected each time: `GDBLE debugger test passed.`
- [ ] **Step 6: Commit** on `demo-i18n`: `feat(demo): add an English translation for the debugger`.
- [ ] **Step 7: Push and run CI.**
  - `git -C ../GDBLE push -u origin demo-i18n`
  - `gh workflow run CI --ref demo-i18n -R fingerskier/GDBLE`, then `gh run watch -R fingerskier/GDBLE`.
  - Expected: every job succeeds, including `godot-load` (debugger mode) on 4.2.2 and 4.6.1.

---

### Task 4: Vendor the explorer

**Files:**
- Create: `tools/sync_explorer.py`, `tools/tests/test_sync_explorer.py`, `VENDORED.md`, `godot/debugger/**`, `godot/node_2d.tscn`

**Interfaces:**
- **`sync(src_repo: Path, commit: str, dest_root: Path) -> list[str]`.** It exports `demo/debugger/**` to `godot/debugger/` and `demo/node_2d.tscn` to `godot/node_2d.tscn`.
  - It lists files with `git -C src_repo ls-tree -r --name-only <commit> -- demo/debugger demo/node_2d.tscn` and reads each with `git -C src_repo show <commit>:<path>`. That copies committed bytes rather than the working tree. **Don't use `git archive`:** upstream's `.gitattributes` marks everything outside `addons/` as `export-ignore`, so an archive comes out empty.
  - It writes `VENDORED.md` containing: source repo URL, commit, upstream's MIT notice, and a table of `path | sha256`.
  - It returns the list of written paths.
- **`check(dest_root: Path) -> list[str]`.** Compares the files on disk with the `VENDORED.md` table and reports edited, missing or extra files under `godot/debugger/`, naming each one.
- **`main(argv)`:** `--from ../GDBLE --commit SHA`, or `--check`.

- [ ] **Step 0: Record the explorer commit.** Run `git -C ../GDBLE rev-parse demo-i18n` and note it as `EXPLORER_COMMIT`. Then `git -C ../GDBLE show EXPLORER_COMMIT:demo/node_2d.tscn`. Expected: it references only `res://debugger/debugger.gd`.
- [ ] **Step 1: Write the failing tests.** They use a temp git repo fixture with `demo/debugger/a.gd`, `demo/debugger/tests/t.gd`, `demo/node_2d.tscn` and upstream's `.gitattributes` (`/** export-ignore`), all committed. That proves export attributes don't hide files.
  - `test_sync_copies_committed_bytes`: an uncommitted working-tree edit in the source is not copied.
  - `test_manifest_lists_hashes`
  - `test_check_clean`
  - `test_check_detects_local_edit`: the message names `godot/debugger/a.gd`.
  - `test_check_detects_extra_and_missing`
- [ ] **Step 2: Run** `python3 -m unittest tools.tests.test_sync_explorer -v`. Expected: ERROR.
- [ ] **Step 3: Implement** the module.
- [ ] **Step 4: Run the tests and vendor the explorer.**
  - Run the tests. Expected: pass.
  - `python3 tools/sync_explorer.py --from ../GDBLE --commit EXPLORER_COMMIT`, then `python3 tools/sync_explorer.py --check`. Expected: exit 0.
- [ ] **Step 5: Run the vendored debugger test (C03).** Run `python3 tools/fetch_addon.py` first, then `godot --headless --path godot --script res://debugger/tests/debugger_test.gd`. Expected: `GDBLE debugger test passed.`
- [ ] **Step 6: Commit:** `feat: vendor the English GDBLE debugger as Explore mode`.

---

### Task 5: App shell with exclusive modes

**Files:**
- Create:
  - App: `godot/app/main.tscn` (root `Control`, full rect, script `shell.gd`), `godot/app/shell.gd`, `godot/app/app_mode.gd`, `godot/app/explore_mode.gd`, `godot/app/placeholder_mode.gd`, `godot/app/locale.gd`
  - Tests: `godot/tests/run_tests.gd`, `godot/tests/test_case.gd`, `godot/tests/fakes/fake_manager.gd`, `godot/tests/test_shell.gd`

**Interfaces:**
- **`class_name AppMode extends Control`** (`app_mode.gd`):
  - `var manager: Node`: the mode's own `BluetoothManager`, or null.
  - `func shutdown(timeout_s: float = 3.0) -> void` (awaitable). Default implementation:
    1. `manager.stop_scan()`.
    2. `disconnect()` every device in `manager.get_connected_devices()`.
    3. Await all `disconnected` signals, or `timeout_s`, whichever comes first.
- **`class_name ExploreMode extends AppMode`** (`explore_mode.gd`):
  - `func _init(injected_manager: Node = null)`.
  - In `_ready()`: instantiate `res://node_2d.tscn`. With `injected_manager`:
    1. `add_child(injected_manager)`.
    2. `controller = Controller.new()`, then `add_child(controller)`, then `controller.configure(injected_manager, false, func(d): return d)`.
    3. Assign it to the view's `controller` before the view enters the tree.
    - The parenting is required: `configure()` and `debugger._ready()` only parent the nodes they create themselves.
    - Without injection, the debugger creates its own controller and manager.
  - Set `manager = view.controller.manager`.
- **`class_name AppShell extends Control`** (`shell.gd`):
  - `signal mode_changed(name: StringName)`
  - `var current: AppMode`
  - `var mode_factory: Callable`: `func(name: StringName) -> AppMode`. The default builds `explore`, `checks` and `results`, with `checks` and `results` as `PlaceholderMode` until P3.
  - `func switch_to(name: StringName) -> void` (awaitable). It serializes switches with a `_switching` flag plus a pending-name slot (the last request wins). It awaits `current.shutdown()`, then `queue_free()`s it and waits one frame, then instantiates the new mode.
  - A `TabBar` with "Explore", "Checks" and "Results" calls `switch_to`.
  - `_ready()` calls `Locale.force_english()`, then `switch_to(&"explore")`.
- **`class_name Locale`** (`locale.gd`): `static func force_english() -> void`, which runs `TranslationServer.set_locale("en")`.
- **Test harness:**
  - **`test_case.gd`:** `class_name TestCase extends RefCounted`, with `func check(cond: bool, msg: String)` and `var failures: PackedStringArray`.
  - **`run_tests.gd`** (`extends SceneTree`):
    1. Loads every `res://tests/test_*.gd`.
    2. Awaits each `test_*` method.
    3. Prints `ACCEPTANCE TESTS PASSED` and quits with 0, or prints the failures and quits with 1.
    4. Has a global 60 s timeout.
  - **`fake_manager.gd`:** a `Node` exposing the GDBLE methods the debugger and shell call (`initialize`, `is_initialized`, `start_scan`, `stop_scan`, `get_or_create_device`, `get_connected_devices`, `ble_event` signal). It has a per-test switch `never_disconnect: bool`, and a static `live_count` incremented in `_enter_tree` and decremented in `_exit_tree`.

- [ ] **Step 1: Write the failing tests** in `test_shell.gd`. They use `mode_factory`, which builds `ExploreMode.new(FakeManager.new())` for explore and fake modes owning a `FakeManager` for checks:
  - `test_switch_frees_previous_mode`: after `switch_to(&"checks")`, `FakeManager.live_count == 1` and `current is` the checks mode.
  - `test_rapid_switch_never_overlaps`:
    1. Call `switch_to(&"checks")`, `switch_to(&"explore")` and `switch_to(&"checks")` without awaiting between them.
    2. Sample `live_count` every frame until the shell settles, asserting it is always ≤ 1.
    3. Finally `current` is checks.
  - `test_teardown_is_bounded`:
    1. Use an explore fake with a connected device and `never_disconnect = true`.
    2. `switch_to(&"checks")` completes within 3.5 s, and the old manager is freed.
  - `test_locale_forced_english`:
    1. `TranslationServer.set_locale("zh")`.
    2. Start the shell.
    3. Assert `TranslationServer.get_locale().begins_with("en")`, and the explorer title label text `== "GDBLE Debugger"`.
- [ ] **Step 2: Run** `godot --headless --path godot --script res://tests/run_tests.gd` on 4.2.2. Expected: failures, because the shell is missing.
- [ ] **Step 3: Implement** the files above.
- [ ] **Step 4: Run** the same command on 4.2.2 and 4.7.2. Expected: `ACCEPTANCE TESTS PASSED`.
- [ ] **Step 5: Commit:** `feat(app): add tabbed shell with exclusive BLE modes`.

---

### Task 6: macOS export and Explore on hardware (M2 exit)

**Files:**
- Create: `godot/export_presets.cfg`, `results/README.md`

**The macOS preset** (`preset.0`, name `"macOS"`):
- `export_path="../build/macos/GDBLE Acceptance.app"`
- `application/bundle_identifier="io.github.fingerskier.gdble-acceptance"`
- `application/additional_plist_content="<key>NSBluetoothAlwaysUsageDescription</key><string>GDBLE Acceptance connects to the BLE reference peripheral.</string>"`
- Ad-hoc codesign: `codesign/codesign=1`, `codesign/identity="-"`.
- `include_filter="app/pin.json, app/build_commit.txt, addons/gdble/BUILD_INFO.json"`. Every preset carries this filter so exported builds keep their result metadata. Godot exports neither dotfiles nor non-resource files by default.

**`results/README.md`** has two sections: a "Runs" table (date, platform, Godot, addon pin, peripheral revision, summary), and a "Notes" section.

- [ ] **Step 1: Export.**
  1. `python3 tools/fetch_addon.py`, then `git rev-parse --short HEAD > godot/app/build_commit.txt`.
  2. `godot --headless --path godot --export-release "macOS" "../build/macos/GDBLE Acceptance.app"`.
  3. `plutil -extract NSBluetoothAlwaysUsageDescription raw "build/macos/GDBLE Acceptance.app/Contents/Info.plist"`.
  - Expected: the usage string is printed.
- [ ] **Step 2: Run Explore against the Pico W.** Open the app, and with `btleplug-test` powered:
  1. Scan lists `btleplug-test`.
  2. Connect lists the profile's services.
  3. Reading `…0201` shows `01 02 03 04`.
  4. Writing HEX `AA BB` to `…0205` and reading it back shows `AA BB`.
  5. Subscribe to `…0302`, then write `01` to `…0101`: indications arrive about once a second.
  6. Disconnect.
  - Expected: every step works, and the UI is in English.
- [ ] **Step 3: Try running from the Godot editor** on macOS, as in spec 7.10. Record what happens (works / crash / denied) without depending on it.
- [ ] **Step 4: Record** the Explore smoke run (date, Godot version, addon pin, peripheral revision) and the editor-run outcome in `results/README.md`. Commit: `docs(results): record macOS explore smoke run`.

---

### Task 7: Acceptance CI (part 1)

**Files:**
- Create: `.github/workflows/ci.yml`

**Jobs** (on `push` and `pull_request`):
- **`tools`** (ubuntu-latest, Python 3.12): unittest discovery, then `python3 tools/sync_explorer.py --check`.
- **`godot-tests`** (ubuntu-latest, matrix `godot: ["4.2.2", "4.7.2"]`):
  1. `chickensoft-games/setup-godot@v2` with `use-dotnet: false`.
  2. `python3 tools/fetch_addon.py`.
  3. `godot --headless --path godot --script res://tests/run_tests.gd`.
  4. `godot --headless --path godot --script res://debugger/tests/debugger_test.gd`.
  - No import step is needed: the project has no imported assets, and no script relies on `class_name` globals (Global Constraints).
  - Each job fails on a non-zero exit, or when the expected pass line is missing.

- [ ] **Step 1: Write** the workflow.
- [ ] **Step 2: Push and watch.** `git push -u origin feat/explorer-shell`, then `gh run watch -R fingerskier/GDBLE_acceptance`. Expected: all jobs succeed on both Godot versions.
- [ ] **Step 3: Commit** any fixes: `ci: test the shell and the vendored explorer`.

---

### Task 8: Reviews and optional PR 1

**Files:**
- Create (acceptance repo): `docs/upstream/pr1-demo-i18n.md`

- [ ] **Step 1: Review the fork branch.** Get a Codex or Grok review of `demo-i18n` against `master`, for example `codex exec review` run in `../GDBLE` with the base set to `master`. Fix the findings, re-run Task 3 Step 5, and push.
- [ ] **Step 2: Draft the PR body** in `docs/upstream/pr1-demo-i18n.md`:
  - What changes: runtime translation, Chinese source strings kept as keys, `zh` fallback.
  - How it's tested: `test_demo_i18n.py`, plus the English check in `debugger_test.gd`.
  - "AI-assisted; reviewed and tested on Godot 4.2.2 / 4.6.1 / 4.7.2".
  - A short Chinese summary.
- [ ] **Step 3: Ask the owner** for approval. Only after the OK, run `gh pr create -R Fantety/GDBLE --base master --head fingerskier:demo-i18n --title "feat(demo): add an English UI for the debugger" --body-file docs/upstream/pr1-demo-i18n.md`, then watch it for reviews and respond.
- [ ] **Step 4: Review and merge the acceptance branch.** Get a Codex or Grok review of `feat/explorer-shell`, then run `gh pr create -R fingerskier/GDBLE_acceptance --base main --head feat/explorer-shell`. Resolve the review comments and merge once the owner OKs it.
