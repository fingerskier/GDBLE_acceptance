# P4: Linux arm64 Port (Upstream PR 2) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** GDBLE ships `libgdble.linux.arm64.so`. It is built natively on GitHub's arm64 runners, held to a glibc floor, covered by provenance, and smoke-loaded on Godot 4.2.2 and 4.6.1 on arm64. It's documented, backed by Pi 4/5 acceptance results, and proposed upstream as PR 2.

**Architecture:**
- The port is mostly packaging, because btleplug's BlueZ backend already supports aarch64. The work is:
  - an `aarch64-unknown-linux-gnu` build job;
  - a manifest key;
  - a provenance entry;
  - a machine-aware library map in `scripts/test-godot.py`;
  - a new `scripts/check-glibc.py`, so pinning build images actually keeps the glibc floor.
- Smoke tests use Godot's official `linux.arm64` builds.

**Tech Stack:** Rust stable (`aarch64-unknown-linux-gnu`), gdext 0.5.2, btleplug 0.12.0 (BlueZ over D-Bus), Python 3.12, GitHub Actions (`ubuntu-22.04`, `ubuntu-22.04-arm`, `ubuntu-24.04-arm`), Godot 4.2.2 / 4.6.1 / 4.7.2.

**Spec:** `docs/superpowers/specs/2026-11-26-gdble-ios-arm64-acceptance-design.md`, sections 8.2, 8.4, 8.5 and 7.8.

**Depends on:**
- Code (Tasks 1–4): none; it can start right away.
- Evidence (Task 5): P3 (the checks) and the macOS baseline from P3 Task 9.

**Repo / branch:** `../GDBLE` (fork), branch `linux-arm64`, based on `master` = `ecae959`.

## Global Constraints

- **Upstream conventions:** follow the conventions already in `../GDBLE`:
  - Conventional commits.
  - Python tests are `scripts/test_*.py` (unittest, discovered by `python3 -m unittest discover -s scripts -p 'test_*.py'`).
  - Provenance through `scripts/artifact_provenance.py`.
  - Bilingual READMEs (`README.md` in Chinese, `README_EN.md` in English).
- **Behavior:** no behavior change for existing platforms.
  - Don't upgrade dependencies (spec 8.5).
  - No binaries in the branch; the release flow syncs `addons/gdble` (see `docs/RELEASING.md`).
- **Names and values:**
  - Artifact name `libgdble.linux.arm64.so`, target `aarch64-unknown-linux-gnu`.
  - Manifest keys `linux.debug.arm64` and `linux.release.arm64`.
  - glibc floor **2.34**, which is the minimum README_EN already documents for Linux.
- **Build images:** Linux build jobs run on `ubuntu-22.04` (x86_64) and `ubuntu-22.04-arm` (aarch64), never `ubuntu-latest`.
- **Release notes:** `docs/RELEASING.md` has the maintainer write `release-notes/v<version>.md` when preparing a release. This PR therefore proposes release-note text in the PR body instead of adding a notes file.
- **Remotes:** pushing the branch to the fork (`origin`) is allowed. Never push to upstream.
  - The PR is opened only after a Codex or Grok review **and** the owner's explicit OK.
- **Commit trailers:** every commit message ends with:
  ```
  Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
  Claude-Session: https://claude.ai/code/session_01QuaTsHYkdmjuNYjZ3yNFQv
  ```

## Review Focus

1. **A Linux `.so` that needs a newer glibc than the floor** fails CI, and the output names the offending symbol version. Test: Task 2 `test_newer_symbol_fails_with_symbol_named`.
2. **`scripts/test-godot.py` on an aarch64 Linux host** stages `libgdble.linux.arm64.so`, not the x86_64 library. Test: Task 1 `test_linux_aarch64_host_uses_arm64_library`.
3. **An assembled addon missing the arm64 `.so`** is recorded as incomplete, and `validate` rejects it. Test: Task 1 `test_missing_arm64_library_is_incomplete`.
4. **A `.so` with no `GLIBC_*` version needs at all** passes the glibc check rather than crashing it. Test: Task 2 `test_no_glibc_symbols_passes`.
5. **Every native library in provenance's `NATIVE` map** has both debug and release keys in `gdble.gdextension`. Test: Task 1 `test_every_native_library_has_manifest_keys`.

---

### Task 1: Manifest, provenance and test-runner mapping

**Files:**
- Modify:
  - `addons/gdble/gdble.gdextension`: add two lines after the `linux.*.x86_64` keys.
  - `scripts/artifact_provenance.py:13-18`: add the `NATIVE` entry.
  - `scripts/test-godot.py:39-43`: choose the Linux library by machine.
  - `scripts/test_artifact_provenance.py`, `scripts/test_godot_artifacts.py`
- Create: `scripts/test_gdextension_manifest.py`

**Interfaces:**
- **Manifest lines:**
  ```ini
  linux.debug.arm64 =      "res://addons/gdble/libgdble.linux.arm64.so"
  linux.release.arm64 =    "res://addons/gdble/libgdble.linux.arm64.so"
  ```
- **`NATIVE` entry:** `NATIVE["libgdble.linux.arm64.so"] = "aarch64-unknown-linux-gnu"`.
- **`test-godot.py`:** the `"Linux"` entry becomes `("libgdble.so", "libgdble.linux." + ("arm64" if platform.machine() in ("aarch64", "arm64") else "x86_64") + ".so")`.

- [ ] **Step 1: Write the failing tests.**
  - In `test_artifact_provenance.py`:
    - `test_missing_arm64_library_is_incomplete`: delete the arm64 fixture binary. `generate` raises, `generate(allow_incomplete=True)` records it, and `validate` raises "incomplete".
    - The `setUp` fixtures already iterate `provenance.NATIVE`, so the new entry is covered automatically.
  - In `test_godot_artifacts.py`: `test_linux_aarch64_host_uses_arm64_library`. Patch `platform.system` → `"Linux"` and `platform.machine` → `"aarch64"`, use the existing subprocess/copy patching style, and assert the staged name is `libgdble.linux.arm64.so`.
  - In the new `test_gdextension_manifest.py`: `test_every_native_library_has_manifest_keys`. Parse `addons/gdble/gdble.gdextension` with `configparser`. For every `NATIVE` file, assert there are a `debug` key and a `release` key whose value is `res://addons/gdble/<file>`.
- [ ] **Step 2: Run** `python3 -m unittest discover -s scripts -p 'test_*.py'`. Expected: the three new tests fail.
- [ ] **Step 3: Implement** the three edits.
- [ ] **Step 4: Run** the same command, then `cargo test --all-targets --all-features --locked`. Expected: all pass, with no Rust changes.
- [ ] **Step 5: Commit:** `feat: add Linux arm64 to the manifest and provenance`.

---

### Task 2: glibc floor check

**Files:**
- Create: `scripts/check-glibc.py`, `scripts/test_check_glibc.py`

**Interfaces:**
- **`required_versions(readelf_output: str) -> list[tuple[int, int]]`:** parses the `GLIBC_<maj>.<min>` names from `readelf --version-info --wide` output, in the `.gnu.version_r` section.
- **`check(paths: list[Path], floor: tuple[int, int], run=subprocess.run) -> list[str]`:**
  - Returns one line per library whose highest requirement is above `floor`, in the form `"<path>: requires GLIBC_<x.y> (floor GLIBC_<a.b>)"`.
  - A library with no `GLIBC_*` requirements contributes nothing.
- **`main(argv) -> int`:** `--floor 2.34 FILE...`. Prints the problems, or `glibc floor GLIBC_2.34 respected by N libraries`. Exits 1 on any problem.

- [ ] **Step 1: Write the failing tests.** They use canned `readelf` text and an injected `run`.
  - `test_parses_versions`
  - `test_at_floor_passes`
  - `test_newer_symbol_fails_with_symbol_named`: `GLIBC_2.35` with floor 2.34 gives one line containing `GLIBC_2.35`.
  - `test_no_glibc_symbols_passes`
- [ ] **Step 2: Run** `python3 -m unittest scripts.test_check_glibc -v`. Expected: ERROR.
- [ ] **Step 3: Implement** the script.
- [ ] **Step 4: Run** the tests. Expected: pass.
- [ ] **Step 5: Commit:** `ci: add a glibc floor check for Linux libraries`.

---

### Task 3: CI build, glibc gate and arm64 smoke tests

**Files:**
- Modify:
  - **`.github/workflows/build-addon.yml`:**
    - Change the x86_64 Linux `os` from `ubuntu-latest` to `ubuntu-22.04`.
    - Add a matrix entry: `{os: ubuntu-22.04-arm, target: aarch64-unknown-linux-gnu, source: libgdble.so, output: libgdble.linux.arm64.so}`.
    - After "Collect native release library", add `if: runner.os == 'Linux'` running `python3 scripts/check-glibc.py --floor 2.34 artifact/*.so`.
  - **`.github/workflows/smoke-addon.yml`:**
    - Add `ubuntu-24.04-arm` to `matrix.os`.
    - Guard the existing `setup-godot` step with `if: runner.arch != 'ARM64'`.
    - Add an ARM64-only step that downloads `https://github.com/godotengine/godot-builds/releases/download/${{ matrix.godot }}-stable/Godot_v${{ matrix.godot }}-stable_linux.arm64.zip`, unzips it, and appends `GODOT=<absolute path>` to `$GITHUB_ENV`.
  - **`.github/workflows/ci.yml`:** add `ubuntu-24.04-arm` to the `godot-load` job through an `os` matrix axis, using the same ARM64 Godot download step. Its existing apt line works unchanged on arm64.

- [ ] **Step 1: Make** the workflow edits.
- [ ] **Step 2: Push and run CI.**
  - `git push -u origin linux-arm64`
  - `gh workflow run CI --ref linux-arm64 -R fingerskier/GDBLE`, then `gh run watch -R fingerskier/GDBLE`.
  - Expected:
    - Every job succeeds, including `desktop (ubuntu-22.04-arm …)`.
    - Both glibc checks print `respected`.
    - `final-addon-smoke` passes on 10 OS × Godot combinations.
    - `godot-load` passes on arm64.
- [ ] **Step 3: Inspect the assembled addon.**
  - `gh run download <run-id> -R fingerskier/GDBLE -n assembled-addon -D /tmp/aa`
  - `python3 -c "import json;d=json.load(open('/tmp/aa/BUILD_INFO.json'));print(d['release_ready'], list(d['artifacts']['libgdble.linux.arm64.so']['builds']))"`
  - Expected: `True ['aarch64-unknown-linux-gnu']`.
  - Record the run ID; Task 5 uses it.
- [ ] **Step 4: Commit** any fixes: `ci: build and smoke-test Linux arm64`.

---

### Task 4: Documentation

**Files:**
- Modify: `README_EN.md` (the Platform Support table at line 85, and the sentence below it that lists unsupported platforms), `README.md` (the matching Chinese sections), `docs/BUILD_SCRIPTS.md`, `docs/RELEASING.md` (the smoke matrix description: "eight smoke jobs" → ten, and add Linux arm64 to the OS list), `docs/REPAIR_VALIDATION.md` (an evidence entry, added in Task 5)

**Content decisions:**
- **Platform Support, Linux row:** architectures `x86_64, ARM64`. Minimum: `glibc 2.34, BlueZ/DBus runtime (Raspberry Pi OS 64-bit Bookworm or later)`. Validation: build on pinned Ubuntu 22.04 images, glibc floor check, Godot load on both architectures, hardware acceptance on Pi 4/5 (link the results from Task 5).
- **New "Raspberry Pi / BlueZ checklist" subsection** under Installation, with four items:
  1. `bluetoothd` running (`systemctl status bluetooth`).
  2. The user in the `bluetooth` group, or a D-Bus policy that allows `org.bluez`.
  3. `rfkill unblock bluetooth`.
  4. A 64-bit OS (`uname -m` → `aarch64`, and `getconf LONG_BIT` → `64`).
- **`docs/BUILD_SCRIPTS.md`:** native build on a Pi: `sudo apt install libdbus-1-dev pkg-config libudev-dev`, `cargo build --release`, then copy `target/release/libgdble.so` to `addons/gdble/libgdble.linux.arm64.so`.

- [ ] **Step 1: Write** the English text, then the matching Chinese text.
- [ ] **Step 2: Check the docs links.** `python3 -m unittest discover -s scripts -p 'test_*.py'`. Expected: pass (`test_distribution.py` checks docs packaging).
- [ ] **Step 3: Commit:** `docs: document Linux arm64 support and the glibc floor`.

---

### Task 5: Raspberry Pi acceptance evidence

**Files** (acceptance repo, branch `results/linux-arm64`):
- Modify: `addon.lock`, `results/README.md`
- Create: `results/linux-arm64-pi5/<YYYY-MM-DD>-<commit7>.jsonl`, and/or `results/linux-arm64-pi4/…`

- [ ] **Step 1: Point `addon.lock` at the candidate.** `source = "artifact"`, `repo = "https://github.com/fingerskier/GDBLE"`, `run_id = <Task 3 run>`, `artifact = "assembled-addon"`, `source_sha256 = <its BUILD_INFO.source_sha256>`. Then run `python3 tools/fetch_addon.py`. Expected: verified, and `godot/app/pin.json` shows `"pinned": true`. Push this lock change on `results/linux-arm64`. Acceptance CI now runs C02 on arm64 and C04 instead of skipping them, and both must pass.
- [ ] **Step 2: Prepare the Pi.** 64-bit Raspberry Pi OS (Bookworm or Trixie) on the Pi 5 (or Pi 4).
  - Go through the BlueZ checklist from Task 4.
  - Install the official `Godot_v4.7.2-stable_linux.arm64` and `Godot_v4.2.2-stable_linux.arm64` builds.
  - Clone the acceptance repo and run `fetch_addon.py`.
- [ ] **Step 3: Run the suite** on both Godot versions, with the Pico W units on the fixed bench:
  - `./Godot_v4.7.2-stable_linux.arm64 --headless --path godot -- --checks=all --repeat=10 --label=linux-arm64-pi5 --out=../results/linux-arm64-pi5/$(date +%F)-<commit7>.jsonl`
  - The same with 4.2.2 into a `-godot422` file.
  - Expected: both runs complete.
- [ ] **Step 4: Run M02 by hand:** switch Bluetooth off and on with `rfkill` mid-session. Record the result with the app's Manual section, or as a line appended to the results file with `check: "M02"`.
- [ ] **Step 5: Compare** each check's passes with the macOS baseline. Expected: within one pass, and ≥ 9/10. Handle any failure as spec 8.5 says: an arm64-only failure gets fixed on `linux-arm64` with a test, then rerun.
- [ ] **Step 5b: Archive the candidate addon** (spec 7.1; CI artifacts expire). Ask the owner. After the OK:
  - Zip the downloaded `assembled-addon`.
  - `gh release create v0.6.0-arm64.1 -R fingerskier/GDBLE --prerelease --target linux-arm64 --title "Linux arm64 candidate 1" --notes "Acceptance candidate; see GDBLE_acceptance results." assembled-addon.zip`
  - Record the release URL next to the run ID in `results/README.md`.
- [ ] **Step 6: Record** the "Runs" rows in `results/README.md`. Commit `test(results): Linux arm64 on Raspberry Pi` and push the branch. Merge it into acceptance `main` by PR once reviewed.
- [ ] **Step 7: Add the evidence entry** to the fork's `docs/REPAIR_VALIDATION.md`: date, Pi model, OS, Godot versions, passes per check, and a link to the committed results. Commit `docs: record Linux arm64 hardware acceptance`.

---

### Task 6: Review and upstream PR 2

**Files:**
- Create (acceptance repo): `docs/upstream/pr2-linux-arm64.md`

- [ ] **Step 1: Get the branch reviewed.** Codex or Grok reviews `linux-arm64` against `master` (for example, `codex exec review` in `../GDBLE`). Fix the findings, re-run Tasks 1–3 verification, and push.
- [ ] **Step 2: Write the PR body:**
  - **Summary:** native arm64 build; glibc floor check plus pinned images; manifest and provenance; arm64 smoke tests on 4.2.2 and 4.6.1.
  - **Out of scope:** 32-bit ARM (with the reason).
  - **Test evidence:** CI run link, plus the Pi results link and pass table.
  - **Proposed release-note text.**
  - **Disclosure:** "AI-assisted (Claude); every change reviewed and hardware-tested".
  - **A note** that binaries are left to the release flow.
  - **A short Chinese summary.**
- [ ] **Step 3: Get approval and open the PR.** Ask the owner for approval. Only after the OK:
  - `gh pr create -R Fantety/GDBLE --base master --head fingerskier:linux-arm64 --title "feat: add Linux arm64 (Raspberry Pi 4/5) support" --body-file docs/upstream/pr2-linux-arm64.md`
- [ ] **Step 4: Watch the PR.** Check it for reviews, reply, and resolve the raised issues (owner's git policy). Bring anything that needs a decision to the owner.
