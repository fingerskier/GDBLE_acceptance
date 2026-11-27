<!-- Owner: post this after P1 (the reference peripheral) merges into GDBLE_acceptance main. Until then the link below lands on a near-empty main; to post earlier, link the branch instead: https://github.com/fingerskier/GDBLE_acceptance/tree/feat/reference-peripheral -->
Hi, and thanks for GDBLE. To answer the question here: Android is already supported upstream today (see the README's Android section), and iOS isn't yet. I'm working on iOS and Linux arm64 (64-bit Raspberry Pi) support in a fork, and I'd like to check how you'd prefer to receive it.

- **iOS** is in progress on the fork's `ios` branch: an xcframework (device slice for iOS 13+, plus an arm64 simulator slice), automatic `NSBluetoothAlwaysUsageDescription` injection through an editor export plugin, per-file provenance, and export tests on Godot 4.2.2 and 4.7.2.
- **Linux arm64** (Raspberry Pi 4/5, 64-bit Raspberry Pi OS) is in progress on the `linux-arm64` branch: a native arm64 build, a glibc 2.34 floor check, and arm64 smoke tests. 32-bit Raspberry Pi OS (armv7l) is not planned.

The work is AI-assisted (Claude), and every change is reviewed by a second agent. Hardware acceptance is planned but not done yet. Results will come from a reproducible bench built around a Raspberry Pi Pico W reference peripheral that mirrors btleplug's test profile: https://github.com/fingerskier/GDBLE_acceptance

Before opening any PRs:

1. Are PRs welcome?
2. Would you prefer them separate (Linux arm64 first, then iOS)?

I could also send a small optional PR adding an English UI to the demo debugger, keeping the Chinese strings as the source keys.

---

中文摘要：上游目前已支持 Android，尚不支持 iOS。我正在自己的 fork 中开发 iOS 和 Linux arm64（树莓派 4/5，64 位系统）支持，由 AI 辅助完成并经另一个智能体审查，真机验证尚在计划中。
在提交 PR 之前想先确认：是否欢迎 PR，以及是否希望分开提交（先 Linux arm64，后 iOS）。
另外可以提供一个小的可选 PR，为演示调试器增加英文界面，并保留现有中文字符串作为键。
