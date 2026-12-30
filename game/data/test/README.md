# data/test —— 测试工装内容（2026-12-30 分家）

正式内容（`data/units/*.json`、`data/levels/`）与测试工装从这一天起分居：

| 文件 | 内容 | 谁在读 |
|---|---|---|
| `vehicles_test.json` | 测试靶车（drone_v1 / relay_drone / e7 / e9） | `VehiclePrefabs` 可选合并 |
| `npcs_test.json` | 测试靶位（probe_hover / pull_target / s56 等） | `level_loader`、`player_fleet` 可选合并 |
| `builds/` | 测试蓝图（e7_tool / e9_tool / stage55_*） | `BuildFile` 读路径回退、`json_refs` build 规则回退 |

规则：
- **正式内容不要引用本目录里的 id**（关卡、载具、NPC 一律用主表）。
- 合并都是「主表优先、缺失可选」：删掉本目录不影响正式游戏，只影响测试套件。
- 复活/新增测试工装直接在这里加条目，不用回灌主表。
- 彻底搁置的历史件在 `data/archive/`（加载器完全不读）。
