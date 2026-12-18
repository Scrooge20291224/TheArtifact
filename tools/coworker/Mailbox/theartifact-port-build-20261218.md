# TheArtifact · 出厂构建改端口制 + 载具模板改 `mate` 拓扑（2026-12-18）

## 1. 用户口径（两次更正，原文）

1. 「出厂构建也是走端口啊！难道没有吗？！要改啊！」
2. 「你在设计载具时就要考虑端口对齐了，那时已经提醒过你了」

背景：前一轮已确认「对接 = 端口对端口；有主人控制不能普通对接；只有强制对接 / EMP 瘫痪对接两种
例外；外侧没有端口就完全接不上」。但当时只改了装配间，**出厂模板仍是手写坐标**（8 台车全靠
"两块叠一点点"凑成一台车），与端口制自相矛盾。

## 2. 改了什么

### 2.1 数据形状：`vehicles.json` 升 schema 3

每条模块只写端口拓扑，**不写 `pos` / `rot`**：

```json
{"module": "core:skirt", "mate": {"to": 0, "self": "bottom", "other": "top"}}
```

`mate = {to: 对方在 modules 数组里的下标, self: 自己的口, other: 对方的口}`，与 build 文件同一个键。
位姿由 `Vehicles._layout()` 用 `ModuleDef.mated_xform` 现算（端口点重合、法线相反），父件晚于子件
出现也能解（反复扫到没有新进展为止）。坐标从"事实"降级为"算出来的副产物"，
"叠一点点也算装上"在格式上不成立。

### 2.2 内容补口

`core:skirt` 原来只有 `front` / `rear`——侧裙是挂到车体**长边**上的，缺的正是 `top` / `bottom`
两个口，补上才装得上（`core:demo_skirt` 本来就有四个）。

### 2.3 模板怎么排（8 台车同一套）

车体 4 个口：`front` → 首上装甲，`rear` → 尾部引擎舱，`top` / `bottom` → 左右侧裙；
**炮塔（玩家车主炮）接在首上装甲的 `front` 口上**。炮基座因此从"压在车体内部"变成"车头外侧"：
一个口只能接一件，车体上没有第五个口给它，这是端口对端口的必然结果（用户已接受"裙板外移、
炮位变化"的视觉影响）。代价是车长变长：

| 模板 | 改后包围盒 |
|---|---|
| scout | 118 × 46 |
| mbt | 146 × 56 |
| ifv | 128 × 50 |
| spg | 142 × 50 |
| aa | 128 × 52 |
| bulwark | 132 × 58 |
| player_demo | 154 × 50 |
| drone_v1 | 84 × 26 |

### 2.4 引擎

- `BakeService.spawn_component()` 改调新增的 `_link_mates()`：specs 里带 `mate` 就照表建 links；
  **一条 mate 都没写的老内容**（母舰网格、账本行、工装夹具）回退 `_link_touching()`；
  没写 mate 的单块再回退几何接触判定；仍然接不上则 `push_error`（不再静默）。
- `BuildFile.load_build()` 把 build 文件的 `mate` 一并交给 specs（车体被提到第一位后**下标重映射**）。
- `VehiclePrefabs._validate_mates()`：每条（车体除外）必须写 `mate`、`self`/`other` 真是这两块的口、
  一个口不能接两次；数据漏改在加载期整台车作废并报原因。

### 2.5 测试

- `fleet_assembly_unit` 97 → **129 项**：新增对**每个模板**三条独立复核——精确榫接的端口对数
  = 块数−1、没有悬空块、烘焙后 links 端点 = 2×(块数−1)。
- 全量 17 个 headless 场景 **全部 0 失败**（assembly_bay 95 / deploy_place 43 / deploy_select 42 /
  event_nature 24 / evolution_drone 58 / evolution 38 / fleet_assembly 129 / fleet_config 43 /
  fulton_ability 33 / fulton 53 / learning_ai 42 / mothership 23 / netplay 376 / player_fleet 42 /
  strategy_fleet_speed 18 / strategy 54 / strike 59）。

## 3. 遗留（待用户拍板）

**游戏内对接**的 `BakeService.merge()` 仍用 `_best_edge_pair`（最近的一对多边形边）对位，
不读 `mount.ports`，比"端口对端口"偏松。收紧会改到 `arena.gd` 的强制 / EMP 对接手感
（散件常常没有可用端口），所以单独决定，本次未动。

## 4. 关键文件

- `game/data/units/vehicles.json`（schema 3，mate 拓扑）
- `game/data/units/modules.json`（`core:skirt` 补 top/bottom）
- `game/prefabs/vehicles.gd`（`_layout` / `_validate_mates` / `_defs`）
- `engine/sim/body/bake_service.gd`（`_link_mates`，spawn 走端口）
- `game/prefabs/build_file.gd`（mate 下标重映射）
- `tools/tests/fleet_assembly_unit.gd`（129 项）
- `docs/DESIGN.md` §26.14.10（新增），§26.14.8 / §26.14.9 同步更正
