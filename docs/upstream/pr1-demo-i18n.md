## Summary

This adds an English UI to the demo debugger (`demo/debugger/`). The Chinese UI is unchanged: Chinese stays the default and the fallback, so Chinese-locale users see exactly what they see today. English is shown when the system locale is English, or when `Internationalization > Locale > Test` is set to `en`.

AI-assisted (Claude); every change reviewed by a second agent (Codex) and tested on Godot 4.2.2, 4.6.3 and 4.7.2.

Branch: `fingerskier:demo-i18n`, four commits on top of `ecae959`.

## Changes

- `demo/debugger/i18n.gd` (new) builds a runtime `Translation` for locale `en` and installs it into `TranslationServer`. It is keyed by the existing Chinese strings, so there is no CSV or `.translation` import step and no new asset files.
- Every user-visible Chinese literal in the debugger is wrapped:
  - `tr()` in instance code;
  - `TranslationServer.translate()` in static functions;
  - constant dictionaries (label tables and similar) are translated where they are consumed, not where they are declared.
- `demo/project.godot` sets `locale/fallback="zh"` so any locale without a translation falls back to Chinese.
- The window title is translated in `debugger.gd` when the debugger is the main scene. If an app embeds the debugger as a child of its own scene, its window title is left alone.
- `README.md`, `README_EN.md` and `demo/DEMO_GUIDE.md` describe how the locale is chosen (system locale, or the `Locale > Test` project setting).

## Testing

- `scripts/test_demo_i18n.py` (unittest, picked up by the repo's existing discovery) checks that:
  - every CJK literal in `demo/debugger/*.gd` is the first argument of a translation call (with negative fixtures that must fail);
  - every such literal has an English entry;
  - the English text contains no CJK characters;
  - `%s`/`%d` placeholders match between the Chinese key and the English value.
- `demo/debugger/tests/debugger_test.gd` forces `zh` for the existing assertions, then runs an English check of the title and window title.
- Run locally on macOS with Godot 4.2.2, 4.6.3 and 4.7.2: `GDBLE debugger test passed.` was printed on each.
- CI: the workflows on my fork are not enabled yet, so a CI run for this branch is pending. I have not claimed a green CI result.

## Notes

- Strings are not reworded; the English is a translation of each existing Chinese string. A missing entry falls back to the Chinese key, so a new string added later without an English entry still renders (the unittest above will flag it).
- Observation, unrelated to this change: on macOS, `scripts/test-godot.py --mode debugger` exits 1 on Godot 4.2.2 (FreeType font errors) and on 4.7.2 (a `_layouts` assertion in `debugger_test.gd`). This is identical on the untouched base commit `ecae959`. On Linux CI (my acceptance repo), the 4.7.2 `_layouts` assertion also logs, but the test passes. I have not changed it here; mentioning it in case it is useful.

## 中文摘要

为 demo 调试工具增加英文界面。运行时构建 `Translation`（语言 `en`），以现有中文字符串作为键，无需导入 CSV。
`project.godot` 设置 `locale/fallback="zh"`，中文仍是默认和回退语言，中文用户看到的界面不变。
新增 `scripts/test_demo_i18n.py` 检查每个中文字面量都已包装、都有英文条目、占位符一致。
已在 Godot 4.2.2、4.6.3、4.7.2 上本地测试；本分支在我的 fork 上的 CI 尚未运行。本 PR 由 AI（Claude）辅助完成，并经另一个智能体（Codex）审查。
