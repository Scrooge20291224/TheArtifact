# TheArtifact · 更正：进关后车尾那块"幽灵无线模块"（2026-12-18）

## 用户口径（原文）

「这玩意我装配间看不到就不应该有」

## 问题

`arena._make_player_assembly()` 在配装车缺无线模块时，会**凭空补一块** `core:wl1_link` 贴在车尾
（`_player_wireless_spec`）。这块模块不在任何清单里，装配间看不到、拆不掉、也装不回来
（`core:wl1_link` 当时根本没有 `mount.ports`）。上一轮把车改长以后，它从"藏在车尾近防塔里"
变成明显露在外面，用户当场发现。

## 改法

1. `core:wl1_link` 补四个对接口（front / rear / top / bottom）→ 装配间可见、可装、可拆。
2. `core:w3_ciws_turret` 补一个车尾 `rear` 口（原来只有 `base`）。
3. `player_demo` 出厂清单**真加一块** `core:wl1_link`，挂在近防塔的 `rear` 口上
   （端口榫接 → 车尾正中，中心 x=-72）。
4. `arena._make_player_assembly()` **删掉凭空补模块那段**：玩家车就是装配间 / 出厂模板里
   那台车，多一块少一块都能在装配间看见。老的单壳测试车（TEST_STAGE < 25）仍按阶段表的
   `builtin_wireless` 走原路径。

## 结果

- 玩家车包围盒 154×50 → **178×50**（含车尾近防塔 + 无线模块）。
- `fleet_assembly_unit` 129 项 0 失败；`netplay_unit` 376 项、`deploy_place` 43、`strike` 59、
  `strategy` 54、`mothership` 23、`evolution_drone` 58、`strategy_fleet_speed` 18 全部 0 失败。
- `DESIGN.md` §26.14.8/9/10 与 §25.17 相关段落同步更正。
