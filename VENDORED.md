# Vendored explorer

The files below are byte-for-byte copies of the demo debugger (Explore mode). Do not edit them here: change the fork's `demo-i18n` branch and re-run `python3 tools/sync_explorer.py --from <GDBLE checkout> --commit <SHA>`. `python3 tools/sync_explorer.py --check` detects any local edit.

- Source repo: https://github.com/fingerskier/GDBLE
- Commit: 4c0d56d81eb2dca2de822162ba3524d8334be619
- Origin: the debugger is upstream Fantety/GDBLE's demo, with an English translation added on the fork's `demo-i18n` branch.

## Upstream license

MIT License

Copyright (c) 2025 Fantety

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Files

| path | sha256 |
| --- | --- |
| godot/debugger/codec.gd | 020fd0afa56169f36afd409ee61817e81e3bd5f81cc49f68330d096031050d20 |
| godot/debugger/controller.gd | 38c79b2bf19120a4b6b1ec974c9fbf1ad5126e244c080e3d4b323767d4c84cda |
| godot/debugger/debugger.gd | a4e93e409a237ec21a6dd37877aec0edfd7a9bd1a1f7f499f5d7f1f3576f16fa |
| godot/debugger/device_access.gd | 91d39ab3a56cb3be303ffba855f681add7b0b399a21ceb8f2154aae2c64801d8 |
| godot/debugger/device_panel.gd | ae6d1ed89fbbfd3dfa431c6d1f517f649738a90e07255a5c5dd8f22057c55c20 |
| godot/debugger/gatt_panel.gd | 2132cd26a4d93ac9c5f943945a5d2c79f1316232374380e57744518e35356e16 |
| godot/debugger/i18n.gd | 47aece982ef0d0de0749f353d7b6683710f1c931421a41e86fe1dd66762cca8a |
| godot/debugger/log_panel.gd | b85134114f3e0a6d3cf4cf5dc9e2a8356a10f58cbf17d6b9feabbbdc2d1c58fb |
| godot/debugger/log_store.gd | 83610aca8be1d82edccbc36d20ce90f3c0c0e9efe133a2f5331e1aff49a9cc72 |
| godot/debugger/session.gd | 14c394cd278cc33392cdd1b322bdbc3b399540c605ed5c16ea90efaee64f4f6e |
| godot/debugger/tests/debugger_test.gd | 22a94dbd4202b663eef495eccdcbf7d668d65029865d349754e8c4df2f8c7949 |
| godot/debugger/tests/fake_event.gd | a690100b8373d0ab74df0746aa2bfb7fd4bb84987b42f8d29e9f88ad9a9519b7 |
| godot/debugger/tests/fakes.gd | d71331776032d41af8b66db057f216c54efad9c49bb81bb1c1bb098ae3f58a9b |
| godot/debugger/ui.gd | 957539d0d9a911b6c2353c77547ef24dd864fd299dd1b130421dc6d675647aba |
| godot/node_2d.tscn | 5ec1dcf48805e11d3d0f5cb2be218039beb954479f5fc475b70ba021747c7251 |
