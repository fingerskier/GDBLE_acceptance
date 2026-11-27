## Summary

This adds an English UI to the demo debugger (`demo/debugger/`). The Chinese UI is unchanged: Chinese stays the default and the fallback, so Chinese-locale users see exactly what they see today. English is shown when the system locale is English, or when `Internationalization > Locale > Test` is set to `en`.

<!-- Owner: before posting, check that the review sentence below still matches the records. If a78d2c4..6637b39 get their own review first, say so. -->
AI-assisted (Claude). A second agent (Codex) reviewed the first commit (`5ee9405`), then the fixes up to `4c0d56d`, and its findings are fixed in this branch: the second review ("ready with fixes", four findings) is answered by `a78d2c4` and `b07e741`. Those two commits, and `6637b39` (two small polish fixes), have not had a review of their own yet. Tested locally on Godot 4.2.2, 4.6.3 and 4.7.2.

Branch: `fingerskier:demo-i18n`, seven commits on top of `ecae959`:

- `5ee9405` feat(demo): add an English translation for the debugger
- `e9ea085` docs(demo): describe locale selection accurately
- `a05eef3` fix(demo): harden the debugger translation after review
- `4c0d56d` fix(demo): use shared translations and keep embedders' window title
- `a78d2c4` test: check every GDScript string form and skip comments in the demo i18n checker
- `b07e741` fix(demo): retitle the window only when the debugger owns it
- `6637b39` fix(demo): drop the doubled space before the seconds suffix

## Changes

- `demo/debugger/i18n.gd` (new) builds a runtime `Translation` for locale `en` and installs it into `TranslationServer`. It is keyed by the existing Chinese strings, so there is no CSV or `.translation` import step and no new asset files.
- Every user-visible Chinese literal in the debugger is wrapped:
  - `tr()` in instance code;
  - `TranslationServer.translate()` in static functions;
  - constant dictionaries (label tables and similar) are translated where they are consumed, not where they are declared.
- `demo/project.godot` sets `locale/fallback="zh"` so any locale without a translation falls back to Chinese.
- `debugger.gd` translates the window title only when the debugger owns the window: when it is the current scene or, in a tree without a current scene (a script-run test), a direct child of the root. An app that embeds the debugger under its own node keeps its window title.
- `README.md`, `README_EN.md` and `demo/DEMO_GUIDE.md` describe how the locale is chosen (system locale, or the `Locale > Test` project setting).

## Testing

- `scripts/test_demo_i18n.py` (unittest, picked up by the repo's existing discovery) tokenizes each debugger script. It ignores comments and recognizes every GDScript string form (`"…"`, `'…'`, triple-quoted, `r"…"`, `&"…"`, `^"…"`). It checks that:
  - every CJK literal in `demo/debugger/*.gd` is, by itself, the first argument of `tr()`, `self.tr()` or `TranslationServer.translate()`, also when the call spans lines;
  - a constant table of CJK labels is used by name inside such a call;
  - every literal has an English entry, the English contains no CJK, and the `%s`/`%d` placeholders match.

  Negative fixtures must fail: an unwrapped single-quoted branch, a wrapper that exists only in a comment, and a constant named only inside a string. Positive ones must pass: a call split across lines, and `self.tr()`.
- `demo/debugger/tests/debugger_test.gd` forces `zh` for the existing assertions. It then checks the English title and window title, and that a host which embeds the debugger keeps its window title.
- Local runs on macOS with Godot 4.2.2, 4.6.3 and 4.7.2: none of the new English and embedding assertions failed on any of them. `scripts/test-godot.py --mode debugger` is clean on 4.6.3 (exit 0, no `ERROR` line). On 4.2.2 and 4.7.2 it exits 1, for the pre-existing reasons below.
- CI: the workflows on my fork are not enabled yet, so a CI run for this branch is pending. I have not claimed a green CI result.

## Notes

- Strings are not reworded; the English is a translation of each existing Chinese string. A missing entry falls back to the Chinese key, so a new string added later without an English entry still renders (the unittest above will flag it).
- A key shared by two UI uses gets one English text: for example, the log reads "Start scan" (the button's text) when a scan starts, and the notify flag reads "Notification".
- Pre-existing, unrelated to this change (I have not changed either):
  - On Godot 4.7.2, upstream's `_layouts` assertion in `debugger_test.gd` (`view.current_label.get_global_rect().end.x <= dimensions.x`) fails, on macOS and on Linux. It fails in the same way on the untouched base `ecae959` (line 282 there).
  - After that failure the script still prints `GDBLE debugger test passed.` and exits 0, because a failed `assert` inside an awaited call only ends that call. So neither the pass line nor the exit code shows that the assertions held: `scripts/test-godot.py` catches it only through its scan for `ERROR`. You may want to know about this harness weakness.
  - On macOS, `scripts/test-godot.py --mode debugger` also exits 1 on Godot 4.2.2, because of FreeType font errors. This is the same on `ecae959`.

## 中文摘要

为 demo 调试工具增加英文界面。运行时构建 `Translation`（语言 `en`），以现有中文字符串作为键，无需导入 CSV。
`project.godot` 设置 `locale/fallback="zh"`，中文仍是默认和回退语言，中文用户看到的界面不变。同一个中文键用于两处界面时只有一个英文译文。
新增 `scripts/test_demo_i18n.py` 检查每个中文字面量都已包装、都有英文条目、占位符一致。
已在 Godot 4.2.2、4.6.3、4.7.2 上本地测试；本分支在我的 fork 上的 CI 尚未运行。本 PR 由 AI（Claude）辅助完成；另一个智能体（Codex）审查了 `5ee9405` 及至 `4c0d56d` 的修复，其发现均已修复，最后三个提交尚未单独审查。
