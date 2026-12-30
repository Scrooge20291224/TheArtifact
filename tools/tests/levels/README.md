# tools/tests/levels —— 测试关卡夹具（2026-12-30 分家）

TESTPLAN 各阶段的手测关与单元测试夹具关都在这里（a1/a2/a5c/arc_wall/c_sight/
e5~e9/fall_damage/mothership/platform_climb/stage55/stage56/wall_ballistic）。

- 单元测试用 `res://tools/tests/levels/<名>.json` 显式加载（常量在各测试 .gd 里）；
- 手测可在 lobby「打开本地关卡 JSON」里填同样的路径；
- 玩家正式关卡只有 `game/data/levels/prologue.json`，主菜单关卡列表不再混入手测关。
