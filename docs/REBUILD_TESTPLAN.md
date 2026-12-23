# 重构回归测试计划（v0.0.5 分支，2026-12-22）

> 原则承接 REBUILD_MAP §5：每层验收不依赖下一层；**测试是抄表不是观察行为**；
> **回归一律用 JSON 加载关卡/用例的方式运行**——数据表驱动的用例文件与关卡数据同构，
> 加用例 = 加 JSON，不改测试代码。
>
> ⚠️ 运行注意：Steam 版引擎是便携模式（editor_data 在引擎目录）。**编辑器开着时，
> 新实例会被拽进编辑器/项目管理器模式挂起**（症状：headless 跑测无输出、SSL 版本检查）。
> 解法：复制 exe 到临时目录跑（editor_data 解除关联），或先关编辑器。
> 本轮用的副本：`C:\temp\godot_run\godot.exe`。

## 运行方式（全部 headless，退出码 = 失败条数）

```sh
# 地形/规则单测（A/B/C/D 批，JSON 用例表驱动）
godot --headless --path . res://tools/tests/terrain/terrain_unit.tscn
# 关卡 JSON 加载回归（内容层验收，E 批）
godot --headless --path . res://tools/tests/level_json_unit.tscn
# C6 曲射规则（JSON 用例表 + JSON 关卡加载）
godot --headless --path . res://tools/tests/arc_unit.tscn
# 逐域单元测试（E1 等价回归，19 个场景）
godot --headless --path . res://tools/tests/<domain>_unit.tscn
```

## 当前状态（本轮重构落地后实测）

| 套件 | 方式 | 结果 | 覆盖 |
|---|---|---|---|
| terrain_unit | JSON 用例表（a1–a5c/c1–c12/d1 + 内联 b 批） | **219/219 ✅** | 统一高度模型闭式解、静态邻差通行分档、底盘适应表、LOS 分段剖面、直射平飞、跌落派生 |
| level_json_unit | **JSON 加载关卡**（levels/maps/npcs/modules 四表） | **16/16 ✅** | 内容管线根优先级、数据→实体（NPC→装配体→活核）、墙体布场、烘焙链路、物理稳定 30 帧 |
| arc_unit | **JSON 用例表 + JSON 关卡**（c6_arc.json 驱动） | **11/11 ✅** | C6 曲射：出膛绝对高度=地表高、低抛撞西崖停在 x=-300、高抛越过 180 崖面、高台贴地不误判 AIR、平地零回归 |
| 12 个纯 sim 域单测 | 场景表驱动 | **523/523 ✅**（12 套全绿） | 装配烘焙 106 / 事件区 24 / 进化 38 / 富尔顿 37+53 / IFF 29 / 学习AI 42 / 三态 16 / 母舰 23 / 舰队账本 42 / 战略图 54 / 打击流程 59 |
| view_smoke_unit | 场景实例化（菜单 → 对局） | **32/32 ✅** | 菜单关卡清单（内置表+单关文件）、输入映射在位、玩家烘焙（player_demo）、JSON 关卡加载、控制器 7 路 + 装配体 `step_physics` 驱动（按住 W 位移）、地面高度场采样、视野黑幕（Perception + FogLayer、可见多边形 60 顶点、64/64 堵墙后点落阴影）、信号面板（16 路输入）+ 出厂鼠标转向接线（hull.turn ← hull.steer）、c_sight 南坡纵向爬升到台顶（14.2→180.0）、**武器闭环（bake/lifecycle 总线接线、FxLayer、左键 → bullet_requested → 弹体烘焙 → 命中靶墙扣血 100→5.5）**、60 物理帧稳定 |

**本轮合计 808 断言全绿**（17 套件：terrain 219 + a5b 7 + level_json 16 + arc 11 + view_smoke 32 + 12 域单测 523）。

**二定音回归（2026-12-22 统一弹体高度模型落地后实测）**：**830 断言全绿**（20 套件，
在 808 基线上新增：`intercept_unit` 9 项 + `projectile_life_unit` 8 项 + `ballistic_terrain_unit` 5 项）。
- **`intercept_unit`（新增；2026-12-22 SPG 实证后 9→12 项）**：容差内相向直射弹互拦、
  爆点重合、aim 剖面保高平飞、容差外（Δalt=180）交错穿行、对地剖面弹着点引爆
  （误差 < 30px）、对空剖面爬升不误炸、直射弹拦上升段榴弹、高空榴弹从容差外飞过、
  退化直射榴弹（剖面指定）按直射平飞 1s 不坠、在剖面终点（瞄准点地表）引爆。
- **`ballistic_terrain_unit`**：跳弹用例改 12° 贴崖掠射（≤ 15° 极限）后 5/5；
  其余地形/拦截/飞越用例口径不变。
- **`projectile_life_unit`**：直射弹无寿命只吃阻力、榴弹真空抛体，8/8。
- 其余 17 套件零改动全绿——高度模型重构未破坏任何既有行为。

**墙弹道回归（2026-12-22 第七码头越墙实证修复后实测）**：**840 断言全绿**（21 套件，
上表 9 套复跑全绿 + 新增 `wall_ballistic_unit` 10 项）。
- **`wall_ballistic_unit`（新增，正式 dock 地图无 NPC）**：墙高进高度模型（height_at=100）、
  墙不进车用通行区域、墙砖登记 wall_blockers 且高度=满高口径、高抛榴弹（顶点 306）
  活着越墙落墙后、低伸榴弹（到墙弹高 27 < 100）在墙面引爆、撞墙结算打伤墙砖。

**墙=地形子类 + 性能批回归（2026-12-22 三改后实测）**：**841 断言全绿**（11 套件复跑：
wall_ballistic 11 + intercept 9 + projectile_life 8 + arc 11 + level_json 16 +
event_nature 24 + ballistic_terrain 5 + terrain 219 + view_smoke 32 + strike 59）。
- `wall_ballistic_unit` 断言更新到统一设计：墙砖 = no_climb 通行区域
  （body = 砖块 NatureBlocker 本体），撞墙接触结算（跳弹/撞伤墙砖 160→120）保留。
- 微基准 `tools/tests/bench_nature.gd`：height_at 27×、视线（`Visibility.ground_spans`
  31µs/条、`los_ok` 19µs/次，2026-12-23 重写后量级不变）。

**CIWS 火控定音回归（2026-12-23 实测）**：**865 断言全绿**（intercept 19 +
view_smoke 32 + wall_ballistic 11 + arc 11 + projectile_life 10 + strike 59 +
**ciws_survival 8** + terrain 219 等）。
- **`ciws_survival_unit`（8 项）**：命中区间两例（车顶上方 z=60 掠过零接触、
  区间内 z=14 命中掉血）+ **弹种切换两例**（高空弹 z=60 → 对空弹天顶瞄准、
  区间内弹流/榴弹 → 对地弹俯视瞄准；注意 TurretAI 出厂 `_cd=1.5s` 开火预热，
  测试须先空转耗完）+ 生存冒烟（4 波 × 6 直射弹 + 2 高抛榴弹 vs 玩家车 CIWS）。
  实测战报：**来袭 26 拦下 26 · CIWS 出膛 62（对空 14 / 对地 48）·
  车体 HP 190 → 190 满血存活**——"间歇性拦截漏弹磨死玩家"失败态未复现。
- `intercept_unit` 用例 8–10 重写：**peek vs 真实下一帧逐项对拍**（曲射/直射
  平面 <3px、高度 <2px——物理只算一遍，peek_next_frame 与真实积分同源）+
  `fly_time` 阻力反解闭式对拍；用例 11 弹流改直指车心（威胁判据 = 速度矢量
  延长线与外接圆相交，直指车心的弹必穿过），出膛统计双弹种口径。
- `projectile_life` 用例 6 新增：**动能弹撞地析构**——无爆炸战斗部
  （`_explodes()` 假）的穿甲弹对地剖面走完即毁（析构点 = 剖面终点地表 ±40px），
  `_detonate` 末行恒 `_destroy_self()` 与弹种无关。

**暂缓项（7 个，全部 preload UI/view 场景，待 view 层里程碑回归）**：
`deploy_place_unit`（arena.tscn）、`deploy_select_unit`、`evolution_drone_unit`、
`fleet_assembly_unit`、`fleet_config_unit`、`strategy_fleet_speed`、`netplay_unit`
（HUD/策略图/车库场景）——表现层职责不在本轮验收范围，场景重建后逐个恢复。

## 19 个域单测清单（每层落地后全量重跑）

| 套件 | 域 | 断言要点 |
|---|---|---|
| assembly_bay_unit | B2/B7 | 烘焙质心/惯量、BuildPlan 吸附 |
| deploy_place_unit / deploy_select_unit | G2 | 出击编队布场 |
| event_nature_unit | A7 | 事件区注册表 |
| evolution_unit / evolution_drone_unit | F5 | 进化换壳、xp 记账 |
| fleet_assembly_unit / fleet_config_unit | F1/F2 | 舰队账本、装配中心 |
| fulton_unit / fulton_ability_unit | F4 | 富尔顿纯函数结算 |
| iff_unit | E8 | 归属派生、IFF 三档 |
| learning_ai_unit | F5 | 学习 AI 记账 |
| module_switch_unit | B4 | 三态切换 |
| mothership_unit | G3 | 母舰墙/地板转化 |
| netplay_unit | H | 快照/命令/def registry 协议 |
| player_fleet_unit | F1 | 载具/库存/资源桶 |
| strategy_fleet_speed | F1 | 60s 匀加速巡航 |
| strategy_unit / strike_unit | G1/G6 | 战略图、打击流程 |

## 分层验收门槛（对应 REBUILD_MAP §5 里程碑）

- **M0 世界+造物**：terrain_unit 219 全绿（三探针逐位比对）+ level_json_unit 数据表全绿 + 动量守恒（合并/分裂）。
- **M1 三基本规则**：terrain_unit C/D 批（视野/直射/通行）+ 曲射 JSON 用例新增（弹道弧 z(t) vs terrain_height_at，撞面引爆在墙边界）+ 东崖挡/楔面低进高挡的结构性断言。
- **M2 控制与感知**：iff/learning_ai/unit 系全绿；黑幕/感知 JSON 几何用例。
- **M3 控制拓扑**：新增 connected_by 逻辑森林 JSON 用例（新写，无历史包）。
- **M4–M6**：fleet/strategy/netplay 套件全绿后逐层解锁。

## 加用例协议（与旧项目一致）

1. 写 JSON 用例（地形→`tools/tests/terrain/cases/<id>.json`；关卡→`game/data/levels/` 或 levels.json）；
2. 跑对应套件看红；
3. 实现/修纯函数转绿；
4. 全量回归 + 手测点核对。

## 本轮明确不做（留给后续里程碑）

- 表现层（arena.gd 6200 行的 HUD/战略图/车库职责——将由 view/ 层新建；地形的地面高度渲染与视野黑幕已由 `arena_view.gd` + `vision_view.gd` + `fog_layer.gd` 落地）；
- 联机实战对局（netplay_unit 只测协议纯函数）；
- 战役 UI 场景（strategy 纯函数已入回归）。
