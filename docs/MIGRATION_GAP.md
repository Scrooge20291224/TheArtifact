# v0.0.6 → v0.0.5 功能缺口盘点（2026-12-23）

> 复核：2026-12-23（本会话后）

## 判定口径

- **必需**：缺了这一条，0.0.5 这个重构版就玩不完整（进不去 / 走不完 / 看不懂 / 退不出）。
- **建议**：能玩，但对比 0.0.6 体验明显缺失（表现层、操作入口、脚手架）。
- **不需要**：0.0.5 已有更好的替代，或 0.0.6 那套本身已废除 / 被内容层屏蔽。
- 依据：0.0.6 侧读 `git show v0.0.6:<path>` 的注释、UI 文案、数据条目、测试套件名；0.0.5 侧以工作区实读为准。不比逐行 diff。
- 复核方法（2026-12-23）：把 `git ls-tree -r --name-only v0.0.6 -- engine game tools` 与本工作区做**文件级差集**（只比 `.gd`/`.tscn`），补出初版漏记的机制；行数取 `git show v0.0.6:<path>` 实测。
- 先给结论（复核后）：**引擎层（engine/sim、engine/net 前半、framework、data JSON）已全量移植且部分比 0.0.6 更新；本会话又把视线/黑幕/暴露/地形高度这一整套 rules + view 层提前做完了，所以缺口比初版更"纯"——集中在"战略层场景、局内战前/战后流程（HUD、结算）、联机后半段、验收脚手架"这四块。**
- 已等价、不再列入：装配台 garage、锻造 forge（主菜单可直达）、信号面板与单模块开关 ⏻（`engine/view/signal_panel.gd` + `signal_view.gd`）、武器面板、对空对地 X、曲射/直射预览、NPC 感知与开火、模块三态与分裂。
- 本会话做掉、从"缺"变"已更强"：① 视线/黑幕整体重写——新 `engine/sim/rules/visibility.gd`（输出**可见区间表**，可多段）、`engine/sim/rules/perception.gd`（只留 `rings()`）、`engine/view/fog_layer.gd`（按区间拼环带）、`engine/view/vision_view.gd`（统一入口），旧的 `TerrainRules.los_ok/los_block_t/los_ground_reach` 与星形可见多边形全删；② 暴露目标不再挖洞，改为把该装配体 `z_index` 抬到 `DrawLayers.EXPOSE`（91，> FOG 90）；③ 底盘件 `core:hull_hover`（modules.json）与 NPC `probe_hover`（npcs.json）入库；④ 地形标定 `tools/tests/terrain/levels/c_sight.json` 拔高统一 30、坑底 0。
- 第二批（按依赖序移植，2026-12-23）：⑤ `engine/strategy/travel.gd`（走一步：扣油 / 油不够整步不动 / 跨格才落盘）；⑥ `engine/strategy/campaign_save.gd`（格副本 + 站位 + 舰队三面一起存、一起清）；⑦ `game/scenes/strategy_map.gd|tscn`（战略层驱动者）+ 主菜单「战役地图」入口 + `fleet_config`/`deploy_select` 的返回目标改回战略图。→ 1.1/1.2/1.5/1.6/1.7/2.1 从"缺"转"已通"，P0 只剩 1.8/1.9（关前导演 + 落点布场）。
- 第三批（2026-12-23，用户指出"关卡状态存档整块丢了"）：⑧ `arena_view` 的打击视角接线（`_strike_spectate` / `_spawn_strike_view` / `_open_phase`）——观瞄与观测打击都**不生成玩家载具**；⑨ `arena_view._exit_tree`：`Fleet.release_left` → `LevelState.dump`，把这一格的死活/塌墙/损伤/无主载具写回副本。→ 1.9/1.10/1.12 从"缺"转"已通"，并补 `tools/tests/level_state_unit`（36 项）与 `view_smoke V5`（13 项）。
- 第四批（2026-12-23）：⑩ 主菜单「重置战役」（确认框 + `StrategyMap.reset_campaign()` 清三面），补 `tools/tests/campaign_reset_unit`（12 项）。→ 1.13 已通。
- 第五批（2026-12-23，用户报"一进地图就直接用默认载具出击"）：⑪ 战役进关改走正确流程——主控车 = 编队第一台（`PlayerFleet.as_prefab` + `apply_rows`），进关先开空投布场（`DeployPlace`，世界挂起、主控车静音），放完才 `_spawn_placed_fleet` 摊随队车并登记 `loose`；`deploy_place_unit` 43 项全绿。→ 1.8 已通，P0 清空。

## 1. 战役与战略层

| 功能 | 0.0.6 体验（一句话） | 0.0.5 现状 | 判定 | 依赖 |
|---|---|---|---|---|
| 1.1 战略地图场景 `strategy_map.gd`（499 行 + tscn） | 一张横纵网格 + 连续坐标上的一艘船，方向键走位，HUD 显示舰队巡航速度/瓶颈车/燃料余量/每格油耗 | **已移植**（2026-12-23）：`game/scenes/strategy_map.gd|tscn` 逐字搬 + 三处接线（Esc → 主菜单、进关 → 出击编队、进关写 `ContentResolver`+`GameSession`）；主菜单新增「战役地图」入口。回归：`strategy_fleet_speed` 18、`fleet_config_unit` 58、`deploy_select_unit` 52、`event_nature_unit` 24 全绿 | ✅ 必需（已完成） | PlayerFleet |
| 1.2 战术关 lazy 生成（`level_forge`） | 只有真正进关那一刻按地形标签选模板、落盘 `user://strategy/levels/<x>_<y>.json`，同格再进直接复用 | **已接**：`_enter_tactical` / `_pick_cell` / `_arrive` 三个入口都在那一刻 `ensure_level`；`_ready` 只扫 `existing_cells()` 上色，走过路过不生成 | ✅ 必需（已完成） | 1.1 |
| 1.3 巡航规则 `engine/strategy/travel.gd` | 燃料按轨迹长度扣（斜走/不满格都算）、油不够整步不动、只有跨格才落盘 | **缺文件**。`PlayerFleet` 里只有巡航速度，没有"走一步"的规则 | 必需 | 1.1 |
| 1.4 战役存档 `engine/strategy/campaign_save.gd` | 格副本 / 站位 / 舰队三面一起存一起清，只清一半就是半新半旧 | **缺文件**。`PlayerFleet.save()` 只存舰队 | 必需 | 1.3 |
| 1.5 站位持久化（`avatar.json` + 场景静态 `_saved_pos`） | 关掉游戏再打开还站在原处；跨场景回来也不从起点重走 | **已通**：`_remember()` 同时写内存静态量与 `CampaignSave.write_avatar`；进图优先级 = 内存 → 盘 → 出生点，`CampaignPlan.take_exit()` 覆盖前两者（从关卡哪条边走回来的就站在哪条边） | ✅ 建议（已完成） | 1.1 |
| 1.6 撤离回战略层 | 撤离圈进圈 → 带战利品回图 | **已通**：`evac_point` / `entry_exit_nature` / `deploy_place` 的 `TARGET_SCENE` 指向的 `strategy_map.tscn` 现在真的存在，结算完能落地（`event_nature_unit` 24 项绿） | ✅ 必需（已完成） | 1.1 |
| 1.7 出击编队 `deploy_select` | 选队长（活核）+ 僚机（无核 + 无线），顺带看巡航速度与载重 | 270 行完整移植；入口已接：主菜单 → 战役地图 → Enter → 本场景，返回也改回战略图（`deploy_select_unit` 52 项绿） | ✅ 必需（已完成） | 1.1 |
| 1.8 落点布场 `deploy_place` | 进关前把编队拖进场地、校验重叠与危险区、确认才开打 | **已通**（2026-12-23）：`arena_view` 补齐 `_campaign_prefab`（主控车 = 编队第一台的账本快照，不再是出厂模板）、`_begin_deploy_placement` / `_deploy_formation` / `_spawn_deploy_escorts` / `_spawn_escort` / `_spawn_placed_fleet` / `_register_loose` / `finish|abort_deploy_placement` / `suspend_world`；宿主契约用只读转发属性（`player_assembly/assemblies/bake/lifecycle/nature`）指向 `sim`。`deploy_place_unit` 修好 preload 后 43 项全绿（布场静音主控车、Q/E 切换、重叠/踩墙拒绝、放下才出击、随队车登记 loose） | ✅ 必需（已完成） | 1.9 |
| 1.9 关前导演框架 `engine/view/level_phase.gd` | 相机贴边平移 + 顶部一行状态 + 把场上输入整段接管，arena 只认 `wants_input/handle_input/tick` | **已接**：`arena_view._open_phase(node)` 上台（`_phase = node; add_child; setup(sim)`），`_unhandled_input` 先问 `wants_input` 再决定归谁，`_physics_process` 每帧 `tick`（物理照常推，导弹/NPC 才动得起来） | ✅ 必需（已完成） | — |
| 1.10 观瞄打击 `strike_mission` + `cruise_missile/cruise_target` | 关里点目标 → 回战略图看导弹飞过去 → 导弹从对应边界进场 | **已通**：`arena_view._strike_spectate()` 判 `StrikePlan.mode`，targeting/strike 两视角都**不生成玩家载具**（`_spawn_strike_view`），关卡地形与敌人照常摆、FxLayer 照常挂；`view_smoke V5` 13 项锁住"点格子不等于开车进去" | ✅ 建议（已完成） | 1.9 |
| 1.11 母舰入队与离场结算 | 坞门/甲板/炮基座/舰桥无线驾驶；离场时链上接通的进账本、没带回来的 `release_left` | **离场结算已等价**：`fleet.gd` 的 `record` / `record_player` 已由 `entry_exit_nature` 在离场那一下调用，`release_left` 纯函数也在（只差 `arena_view` 的 `_exit_tree` 调用点，归 1.12）。母舰本体与 blueprint 通道在，`mothership.json` 能进关开船；唯一硬缺口是**无线配对键 `U`**（归 3.3），没有它舰桥开不动 | 不需要（结算已通）/ 键位归 3.3 | 2.1 |
| 1.12 关卡副本持久化 `LevelState.dump` | 敌我死活、无主载具、损伤口径（少了就是没了/瘫可修/只补结构） | **已通**（2026-12-23）：`arena_view._exit_tree` 里 `Fleet.release_left(sim)` → `LevelState.dump(sim)`，读回一侧（`level_loader` 的 `regions/wall_hp/npcs/hulls/loose/event_fired` + `damage/missing`）本来就齐；新增 `tools/tests/level_state_unit.gd|tscn` 36 项锁住整条链路（塌墙删区域/残墙耐久/母舰残舰/敌车受损与析构块/玩家正常进关/无主载具写回+原位重生+账本结算）。剩余：`_register_loose` 归 1.8（编队随队载具要先有布场） | ✅ 建议（已完成） | 1.2 |
| 1.13 战役重置 | 主菜单"重置"一键清三面并报删了几格 | **已通**（2026-12-23）：主菜单新增「重置战役」+ `ConfirmationDialog`（不可逆操作先确认），确认后 `StrategyMap.reset_campaign()` 一次清三面（格副本 / `avatar.json` / 舰队账本 + 旧档 `fleet.json`），状态栏报"删除 N 个关卡副本"；新增 `tools/tests/campaign_reset_unit.gd|tscn` 12 项（模板与非 json 文件不动、位置/账本/资源桶一起归零） | ✅ 建议（已完成） | 1.4 |

## 2. 装配线（装配台/装配间/锻造/出击编队/落点布场）

| 功能 | 0.0.6 体验 | 0.0.5 现状 | 判定 | 依赖 |
|---|---|---|---|---|
| 2.1 装配间 `fleet_config` | 左栏账本选车 → 中间实例化成真装配体；生产新件、加装、新建载具、两车对接、按接缝分裂、修理、进化 | 1654 行已移植；入口与返回都已接回战略图（`STRATEGY_MAP` 常量原先临时指主菜单，已改回 `strategy_map.tscn`）→ 主菜单 → 战役地图 → 「舰队配置」可达 | ✅ 必需（已完成） | 1.1 |
| 2.2 装配中心经济口径 | `produce_quote` / `module_stock` / 资源桶（REPAIR_KIND）/ 进化材料需求 | 逻辑在 `PlayerFleet`+`CostModel` 里齐全，操作面随 2.1 一起可达 | ✅ 必需（已完成） | 2.1 |
| 2.3 装配产物校验（`build_file`） | 装配台存的 `data/builds/*.json` 在进联机前过一道指纹校验 | `build_file.gd` 在、产物能存；校验点原本在 0.0.6 的 lobby，0.0.5 无 lobby → 能存不能校 | 建议 | 4.1 |

> 装配台（garage，拖拽搭车 + 端口制连接 + 镜像派生）与锻造（forge，凸多边形削角造件 + 功能圆预算）已从主菜单直达，**无缺口**。差别只在"造出来的车进不了舰队账本"，归属 2.1。

## 3. 战斗内机制

> 引擎侧几乎全在（`abilities.gd` 2188 行含 Hacker/Capture/Wireless/Fulton/Radar/Howitzer/TurretAI/Crush，燃料 `_burn_fuel`、`output_scale`、jam 也在），视线/黑幕/暴露这一层本会话又整体重写过。缺的是**读数、键位、表现、流程**。

| 功能 | 0.0.6 体验 | 0.0.5 现状 | 判定 | 依赖 |
|---|---|---|---|---|
| 3.1 出力控制台 + 燃料读数（左栏常驻） | 一个总控滑条 + 一排分模块限幅（可折叠）+ 燃料条/剩余秒数；滑条只改推力乘数不动输入解析 | `engine/view/hud/power_console.gd`（183 行）未移植；燃料在物理侧照扣，但**没有任何读数与滑条** → 玩家看不见油、也调不了出力 | 必需 | — |
| 3.2 整车驻车/熄火键 `M` | 一键把自己车的模块全关或全唤醒（配对的僚机照常听命） | 单模块开关已由信号面板 ⏻ 接好；缺整车一键与键位 | 建议 | — |
| 3.3 无线配对/解链键 `U` | 遥控驾驶（**母舰舰桥唯一入口**）、建入侵链的同一键，带"刚才按了为什么没反应"的操作日志 | `Wireless` 能力在引擎里；`arena_view._unhandled_input` 只转发 X/F3/Esc，没有 U。信号面板能跨刚体手改接线（可当配对的临时替代），但没有一键配对语义与提示 | 必需 | 1.11 |
| 3.4 强制对接 `F` / 解除对接 `G` | 贴住按 F 整块焊上带走，G 拆下；0.0.6 内由内容层开关屏蔽但键位与拦截文案仍在 | 无键位、无拦截文案 | 建议 | — |
| 3.5 电子战夺取 `K` + scope 面板 | 连打推进（按住不算）、守方可停手（条暗下去）、打输罚锁；右上角列出当前可夺候选 | Hacker/Capture/`capture_scope` 都在引擎里；缺键位、读条、候选面板。0.0.6 自己也被 `block_electronic_warfare` 锁着 | 建议 | 3.3 |
| 3.6 悬停高亮层 | 鼠标下的模块描边、可交互候选一眼可见 | 无 | 建议 | — |
| 3.7 富尔顿抓钩表现 | 判定窗口进度、气球鼓起、四层结算文案（干净到手/先打残/报废/脱钩未成）、1.6 秒残影 | `fulton_rules` 纯函数在引擎里，**零表现** | 建议 | — |
| 3.8 潜行可视化 | 撤离点绿圈、360° 雷达整圆 / 扇形锥、锁定后变红 | 无；视线/黑幕本会话已重写（可见区间表 + 暴露抬层），但这三样表现仍缺 | 建议 | — |
| 3.9 瞄准预览 | 白线=意图、红线=实际终点（墙 + 撞面） | 已有，且**比 0.0.6 多一条直射剖面** | 不需要 | — |
| 3.10 地形高度视觉层 `terrain_view` | 色带 + 等高线 + 崖线，且贴高度区域边界（不整格涂，避免"砖缝漏光"） | `engine/view/terrain_view.gd`（182 行）未移植；地面现由 `arena_view._cache_ground/_draw` 自绘 50px 色块，无等高线/崖线 | 建议 | — |
| 3.11 `F9` 地形数值探针 | 鼠标点实时读 `height_at`，独立面板 | `engine/view/terrain_probe.gd`（95 行）未移植；读数只有 `arena_view._update_status` 左下那两行（指针/地表高/直射可达），且没有 F9 开关 | 建议 | — |
| 3.12 局内结算与胜负 | 车型/比分/击杀目标/累计析构；完成或失败给文案；`Enter` 重开；回菜单二次确认 | **无**：打完或被打爆没有任何反馈，也没有重开路径（只能 Esc 回菜单） | 必需 | — |
| 3.13 修理 `Y` / 打残残骸 `H` | 修复首块损坏模块 / 拆解残骸回收 | 无键位（引擎 repair 相关逻辑在） | 建议 | — |
| 3.14 CIWS 对空切换 `V`、能力触发 `R`/`T` | 逐件武器的次级模式与能力直触 | 只有 `X`（对空/对地）与左键开火 | 建议 | — |
| 3.15 EMP/干扰条 HUD | 干扰条随 `emp_charge` 累加、被打满即失活，可跨通道助攻 | jam 字段与 EMP 弹内容都在，无干扰条表现 | 建议 | — |
| 3.16 地形视线 / 黑幕 / 暴露 | 星形可见多边形 + 近距与探头两处豁免 + "第一个失效点之后全黑"（0.0.6 旧口径） | **已重写且更强**：判据只剩"视线全程不低于地形顶面"，`ground_spans` 输出可多段的可见区间表（坑内近段黑、越过坑沿远处重新亮起），暴露目标改为抬 `z_index = DrawLayers.EXPOSE`；`terrain_unit` 209 断言在本会话全绿 | 不需要（0.0.5 更好） | — |

## 4. 多人联机

> 0.0.5 已有：`net_session`（与 0.0.6 逐字一致，只差 `.uid`）、`input_codec`、`input_inbox`、`snapshot_codec`、`command/inbox/outbox`、`fx`、`fx_layer`、`content_cache`、`def_registry`。缺的是后半段（内容通道、插值、影子体、视图模型层）与入口。

| 功能 | 0.0.6 体验 | 0.0.5 现状 | 判定 | 依赖 |
|---|---|---|---|---|
| 4.1 联机大厅 `lobby.tscn`（0.0.6 的入口场景） | 选单人 / 开服 / 加入，填 IP+端口，顺手做内容校验、战役重置、build 文件校验 | `engine/net/lobby/lobby.gd`（334 行）+ `lobby.tscn` 整体缺失 → **无任何开服/连接界面** | 必需 | — |
| 4.2 内容同步通道 `content_host/client/protocol` | 独立 TCP（port+1）：WELCOME 指纹+清单 → 差集 → 分块请求 → `.part` 续传 → 验大小改名，mod 内容照样发 | 三个文件全缺（`content_protocol` 129 / `content_host` 127 / `content_client` 252 行）；只有 `content_cache` + `def_registry`；两端内容不一致就没法进场 | 必需 | 4.1 |
| 4.3 客户端观看模式 | 进场先把本地 sim 冻结，按下"连接"才开始收数据 | `net_session.mode` 字段在，无冻结/观看的入口与视图 | 必需 | 4.1 |
| 4.4 快照插值缓冲 `snapshot_buffer` | 120ms 延迟显示、绝不外推、丢包只拉长插值区间 | `snapshot_codec` 在、`snapshot_buffer.gd`（77 行）缺 | 必需 | 4.3 |
| 4.5 影子体 `puppet_world` | 服务端把现场读成纯数据、客户端落位建影子体并统计"建不出来"的实体 | `engine/net/view/puppet_world.gd`（175 行）缺 | 必需 | 4.4 |
| 4.6 HUD 视图层分离 `view_state` + `view_builder` | HUD 只读纯数据；单机读现场、联机读快照，HUD 一行不改 | `engine/view/model/view_state.gd`（65）+ `view_builder.gd`（81）缺；`arena_view._update_status` 直读 sim → 联机客户端没有那些对象 | 必需 | 4.4 |
| 4.7 联机状态条 `net_overlay` | 服务端看客户端数/命令统计；客户端看连接按钮、快照计数、命令回执 | `engine/net/view/net_overlay.gd`（106 行）缺 | 建议 | 4.1 |
| 4.8 联机手测与探针 | `playtest/hub_playtest`（多控制器同屏）、`probe/net_probe`、`probe_turn` | 三套工装全缺；反而 `tools/tests/netplay_unit.gd` 已整份拷过来，但它 preload 的 `view_builder`/`snapshot_buffer`/`puppet_world`/`content_host`/`content_client`/`content_protocol` 都不在 → **现在加载即报错** | 建议 | 4.4 |
| 4.9 B 类命令（对接/黑客占号） | 0.0.6 也只是"占号未实现" | 同 0.0.6 | 不需要 | — |

## 5. 内容资产（模块/载具/关卡/进化条目差集）

| 资产 | 0.0.6 | 0.0.5 | 判定 |
|---|---|---|---|
| `units/modules.json`（含 emp_gun / 富尔顿 / 母舰件 / 各族底盘） | 同一批 id | id 集合一致，且 0.0.5 **多一条** `core:hull_hover`（本会话新增的悬浮底盘，无删除项） | 不需要（0.0.5 更新） |
| `units/vehicles.json`（8 台出厂载具，含 `player_demo` 与 wiring） | 同上 | 一致，且 `player_demo` 车尾多串一门 `w4_semiauto`、车体 `steer_gain` 覆盖成 0.6 | 不需要（0.0.5 更新） |
| `units/evolutions.json`（4 条进化支） | 同上 | 一致 | 不需要 |
| `units/npcs.json`（6 种猎人）、`units/hulls.json`（母舰蓝图）、`units/artifact_materials.json` | 同上 | 一致，且 npcs 多一条 `probe_hover`（观察测试用，验"高载具在阴影中暴露"） | 不需要（0.0.5 更新） |
| `world/maps.json`（dock / shipyard）、`levels.json`（dock_demo）、`levels/mothership.json` | 同上 | 一致，且每道墙都补了显式 `height: 100`（统一高度模型下弹体与预览同源） | 不需要（0.0.5 更新） |
| `strategy/map.json` + `templates/{dock,open,yard}.json` | 被战略图消费 | 文件在、**无消费者**（归 1.1/1.2） | 见 1.1 |
| `mods/dock_siege.json`（三级传播 / mod 样例） | 有装载入口 | 文件在，无装载入口 | 建议（随 4.2） |
| 素材 `assets/tex`、`assets/sfx`、`assets/branding` | 只有 4 张贴图 + concept 入库（wav/tex 未入库） | **已全量入库**（含 5 个 wav） | 不需要（0.0.5 更全） |

## 6. UI 与体验

| 功能 | 0.0.6 体验 | 0.0.5 现状 | 判定 | 依赖 |
|---|---|---|---|---|
| 6.1 主菜单 | **0.0.6 没有主菜单**，入口直接是联机大厅 | 选择关卡（内置表 + `data/levels/*` 自动列出）+ 打开本地关卡 JSON + 锻造 + 装配台 | 不需要（0.0.5 更好） | — |
| 6.2 局内 HUD 主体 | 左上车型/比分/击杀目标/累计析构；车辆血量、装甲、弹种与模式、雷达锁定、干扰；右侧信号面板；左侧出力；右上 scope | 只有一行键位提示 + 两行调试读数（速度/高度/指针/可达）+ 左下武器面板；**右下信号面板已由 `signal_view` 接好，是唯一到位的 HUD 块** | 必需 | 3.1 |
| 6.3 音效播放层 `game/audio/sfx.gd` | 开火（轻/重）、命中、爆炸、引擎循环；播放器池 + `AudioStreamPlayer2D` 距离衰减 | wav 素材已入库，**脚本不存在 → 全程静音** | 建议 | — |
| 6.4 主题基线 `ui_theme` | 底色/面板/文字/状态色 + `panel_style`/`label` 工厂，跨屏一致 | 文件已移植，目前只有 `deploy_select` / `fleet_config` 两屏引用（这两屏都还没有入口），主菜单与局内 HUD 都自带色值 | 建议 | 6.2 |
| 6.5 相机导演 | 鼠标贴边平移、全图概览、接管场上输入 | 只有跟随玩家 + 滚轮缩放 | 建议 | 1.9 |
| 6.6 局内提示文案 | 每阶段 `_hint` 说清"这一关要你干什么"，失败给具体原因（进攻失败/网络对抗失败/争夺失败） | 一行固定键位提示 | 建议 | — |
| 6.7 退出确认 | 左下常驻"回主菜单"按钮，ESC 先问一句 | ESC 直接切场景，误触即丢局 | 建议 | — |
| 6.8 验收脚手架 | `tools/smoke` 12 套战役流程冒烟（campaign_entry/campaign_reset、evac_transition、fleet_capture、level_persist、mothership_drive/shell、strategy_lazy、strike_flight/flow/scout/shot）、`tools/testbench` 8 个 .gd（stage52/55/56/57 + dock_demo/fuel_test + level_base/registry）、`playtest`、`probe` | 两边都不在；单测侧反而更多（`arc_unit`/`intercept_unit`/`projectile_life`/`view_smoke`/`wall_ballistic`/`ciws_survival` 等 0.0.6 没有）。**但有 8 个工装是整份拷过来、依赖缺失，现在连加载都会报错**：`netplay_unit`、`strategy_fleet_speed`、`fleet_config_unit`、`deploy_select_unit`（要 `strategy_map`/`campaign_save`/`travel`）、`terrain_shot`、`fog_shot`（要已废的 `arena.tscn`）、`terrain_view_shot`、`terrain_probe_shot`（要未移植的 `terrain_view`/`terrain_probe`） | 建议 | §1/§4 同批 |
| 6.9 贴图接入 | 地面 `ground.png`、墙 `wall.png`、模块按材质 `mat_*.png` | 引擎侧 preload 已随移植生效；地面仍是自绘色块 | 建议（低） | — |

## 7. 结论：按优先级的迁移清单

**P0（必需：先把"一条能玩到的链"接通，顺序不可换）**

1. `1.1 战略地图场景`（499 行 + tscn）→ `1.3 travel`（59 行）→ `1.4 CampaignSave`（63 行）→ `1.5 站位`：**rules 与数据层全部到位，缺的就是这个驱动者**；1.2/1.6/1.7/2.1/1.13 都挂在它下面，一落地立刻多点开花。
2. `1.9 关前导演接线` → `1.8 落点布场` / `1.10 观瞄打击`：`level_phase.gd`（122）+ `deploy_place.gd`（353）都在，缺的只有 host 两个方法（`finish_deploy_placement`/`abort_deploy_placement`）与 `_open_phase` 单槽位转发，成本最低、收益最大。
3. `3.12 局内结算 + 6.7 退出确认`：让一局"有头有尾"，独立于 1.x，可先做。
4. `6.2 HUD 主体` + `3.1 出力控制台/燃料`（`power_console.gd` 183 行可照搬）：燃料是 0.0.6 用户点名过的手感，读数不做等于白扣油。
5. `3.3 无线配对 U`：母舰唯一控制入口；母舰关已经能从主菜单进，但没有 U 就开不动（离场结算已在，1.11 只剩这条）。
6. `1.6 撤离回战略层`：三个 prefab 的 `TARGET_SCENE` 改一处即可——1.1 落地即通。

**P1（建议：体验补齐，可与 P0 并行）**

- `2.1/2.2 装配间入口`（依赖 1.1）：1654 行代码已经躺在那儿，只差一个按钮。
- `4.6 view_state/view_builder` **必须先于** `4.4/4.5` 落地，否则 HUD 要按联机需求重写一遍；之后按 `4.1 lobby → 4.2 内容同步 → 4.3 观看模式 → 4.4 插值 → 4.5 影子体 → 4.7 状态条` 串行推进；`4.8` 随行。
- 表现层一批：`3.6 悬停`、`3.7 富尔顿`、`3.8 潜行`、`3.10/3.11 地形视觉与探针`、`6.3 音效`、`6.5 相机导演`、`6.6 提示文案`。
- `3.5 电子战 UI` 依赖 `3.3`，且 0.0.6 自己都锁着 → 放最后，或与 3.4/3.13/3.14/3.15 一起作为"操作入口补全"一次性做。
- `6.8 脚手架` 不要单独排期：接 1.x 时补 `smoke/campaign_*`，接 4.x 时补 `net_probe`；顺带把已拷入但 preload 缺失的 8 个工装跟着各自模块一起复活（清单见 6.8）。
- `1.12 LevelState.dump` 挂在 `arena_view._exit_tree` 上，与 1.6/1.11 的离场路径同一处改，别单独排。

**不需要迁移（0.0.5 已更好，或 0.0.6 已废）**

- `arena.gd`（5810 行单宿主，引擎/内容/HUD/战役混体）→ 已被 `ArenaSim` + `arena_view` 分层替代。
- `world.gd` / `player.gd` / `bullet.gd`（随机墙 + 逃跑敌人原型）→ 与正式玩法无关，丢掉。
- 以 `lobby` 作游戏入口 → 0.0.5 的关卡列表主菜单更适合当前阶段。
- 首触状态机式通行 → 0.0.5 已换成静态邻差分档场（A5，含 `wall_region.gd`），比 0.0.6 更新，不要回迁。
- 0.0.6 的星形可见多边形那一套（`engine/view/hud/fog_layer.gd`、`TerrainRules.los_ok/los_block_t/los_ground_reach`、`perception.polygon()`，连同 `tools/tests/terrain/seam_debug.*`、`c5_near_sight.*`）→ 本会话已整体重写为 `visibility.gd`（可见区间表）+ `EXPOSE` 抬层，删得干净，不要回迁。
- 0.0.6 的单测集合 → 0.0.5 覆盖面更广（含 `view_smoke` 武器/视野闭环、`arc_unit` 曲射 11 断言）。
