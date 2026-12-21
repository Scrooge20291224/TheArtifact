extends Node2D

## 「猎杀牛头人」重制版：用新架构的最小可跑组装。
## 玩家 = 单模块载具（核心 + 控制器 + 四推进器），牛头人 = 单模块逃跑 AI，
## 墙是 Nature 的实体阻挡层，子弹走形状归因 → 生命周期 → 析构。
##
## ============================================================================
## 【冻结机制总表】2026-12-12
##
## 下列机制已从**内容层**撤出：玩家侧没有操作入口、没有教学、没有生成的样本。
## **底层代码一行未删**，随时可以复活（也可能只让更强的 AI 用，玩家永远拿不到）。
## 它们平时走不到，唯一入口是 `levels/dock_demo.gd` 里那 9 个 `DEBUG_*`（当前全 false）。
##
##   机制          代码在哪
##   ------------  ------------------------------------------------------------
##   对接/焊接      artifact/assembly.gd（对接端口、吸附判定、豁免）
##   解除对接      artifact/module_def.gd（dock 相关字段）、assembly.gd 的拓扑重建
##   电子战·链路   artifact/abilities.gd: Wireless（bank_size / wireless_range）
##   电子战·入侵   artifact/abilities.gd: Hacker（读条累积、多目标平分）
##   电子战·夺取   artifact/abilities.gd: Capture（控制权转移）
##   敌方登舰      artifact/abilities.gd: BoardingAI（纯服务端 AI）
##   远程渗透      game.gd: _remote_tap_hz() 与电子战 tick
##   样本与判定     content/prefabs/demo_defs.gd: hack_unit() / capture_unit() / shield
##                 levels/dock_demo.gd: 9 个 DEBUG_* 调试场景（含判定文案）
##
## 联机结论（重要）：这些机制只要**不暴露给客户端**，就不需要"意图化 + 服务器裁决"，
## 协议里只需给 Command 编号留扩展位。将来复活时按上表找，不必全库搜。
##
## 不在冻结范围内、仍属正式玩法：物理分裂、模块被打掉、火力、性能随损。
## ============================================================================

const MAP_RANGE := 1200.0
## 富尔顿结算的四个层（干净到手 / 先打残 / 报废 / 脱钩未成）：只在屏幕提示里用。
const FultonRules = preload("res://engine/sim/rules/fulton_rules.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
## 玩家可到达的世界范围：地面是 ±GRID_RANGE(1600)，留 150 余量给视口。
## 超出这个范围，跟随玩家的相机会拍到地面之外（清屏色），画面就"没了"。
const PLAYER_LIMIT := 1450.0
## 玩家单帧 Δv 上限（安全网）：正常最大是 Boost（≈340 px/s）+ 一记正面爆炸（≈120），
## 两车对撞 ≈150，都到不了 600。超过它只能是某条受力通道算爆了，
## 这一帧的速度改动直接拒绝并打 `[move]` 日志，见 `_keep_player_in_world()`。
const PLAYER_MAX_DV := 600.0
## 场外硬线：边界墙内沿在 ±1500，正常行驶碰不到 1600 以外。
## 越过它就不是"开得太远"，而是物理把位姿算爆了——见 `_keep_player_in_world()`。
const WORLD_LIMIT := 1600.0
## 当前是"靶子测试场"：不生成墙与敌人，把中间场地空出来，让自转靶子能自由旋转。
## 需要恢复原样时把这两个数改回 60。
const WALL_COUNT := 0
const MINOTAUR_COUNT := 0
const WALL_MIN := 40.0
const WALL_MAX := 100.0
## 世界网格：给空旷场地一个视觉参照（纯绘制，不参与碰撞）
const GRID_STEP := 200.0
const GRID_RANGE := 1600.0
## 地面蒙皮：一张可平铺的钢板/混凝土贴图，按 GROUND_TILE 一块块铺满场地。
## 只影响观感；网格线叠在上面当坐标系用。
const GROUND_TEX := preload("res://assets/tex/ground.png")
const GROUND_TILE := 400.0
const SAFE_RADIUS := 120.0

var bus: EventBus
var nature: NatureStack
var _terrain_view  # TerrainView：地形高度视觉层（RefCounted，不进场景树）
var _terrain_probe  # TerrainProbe：鼠标处高度读数（CanvasLayer，F9 切换）
var players: Players
var bake: BakeService
var lifecycle: LifecycleService
var combat: CombatService

var controllers: Array = []
var assemblies: Array = []
## 富尔顿结算残影（[{pos, text, col, until}]）：纯显示，1.6 秒自清，不参与任何判定。
var _fulton_flash: Array = []
## 本局所有玩家身份（NETPLAY L1）。单机时只有 1 个；本地多 hub 验收时 2 个。
## 顺序即加入顺序，hub 0 是"本机主玩家"。
var hubs: Array = []
## 当前相机 / 黑幕 / HUD 跟着哪个 hub 走。单机恒为 0；本地多 hub 用 F1/F2 切。
var hub_focus := 0
## 焦点 hub 的装配体。引擎里几百处旧引用仍然读这一个口子——
## **单数假设就收在这里**：换焦点 = 换"当前这个玩家"，物理/战斗代码一行不用改。
## 断言："哪里需要按 hub 区分"就说明那里本来就该读 hub，而不是读这个口子。
var player_assembly = null:
	get:
		if hub_focus < 0 or hub_focus >= hubs.size():
			return null
		return hubs[hub_focus].asm
	set(value):
		if hub_focus >= 0 and hub_focus < hubs.size():
			hubs[hub_focus].asm = value
## 场景 16：两块悬浮盾是独立刚体，不是玩家身上的模块。
## _shield_rails 存 ShieldRail 能力（按键只改它的 slide_target），_shield_asms 用来读血量与加碰撞例外。
var _shield_asms: Array = []
var _shield_rails: Array = []
var _shields_closed := false
## 舰桥接管（§25.17）：玩家当前在开的那艘大船（无核、靠无线配对挂到玩家核心上）。
## 每帧现算（配对随时会因超距 / 舰桥被打掉而断），只用它做三件事：
## 静音玩家自己的车、给玩家的车免掉场地边界碰撞、让玩家兜底不再钳位。
var _helm_ship = null

## 场景 17/18 潜行：炮台、撤离点、整局累计暴露时长、是否已到撤离点。
var _stealth_sentries: Array = []
var _stealth_exit := Vector2.ZERO
var _stealth_done := false
## 累计暴露时长：整局不清零，脱锁也不清。用来给这次潜行打分（0 = 全程没被看见）。
var _stealth_exposed := 0.0
## 场景 19 的靶子清单：HUD 要显示血量，否则"跨平面到底有没有打中"肉眼看不出来。
var _plane_targets: Array = []
## 场景 20 的瞄准预览缓存：炮口、鼠标点、红线终点、仰角。
## 每帧算一次、绘制只读缓存——射线查询不该发生在 _draw 里。
var _howitzer_aim := {}
## 场景 9 的环绕 UAV：HUD 只读它模块状态里的"模式 + 距离"，不参与决策
var _orbit_uav = null
## 场景 23 的铰接臂：独立刚体 + 宿主上的 HingeArm。_arm_open 只是"当前要哪档"
var _hinge_arm = null
var _hinge = null
var _arm_open := false
## 场景 24 的多段链：每段一条记录 {asm, hinge}，链式语义靠"宿主是上一段"实现
var _chain: Array = []
var _chain_curled := false
## 阶段 11/12：玩家车上的雷达 / 指挥模块。僚机在**另一个刚体**上，
## 生成时要直接把它的输入来源指到这两块——信号不再经过无线中转。
var _stage_radar = null
var _stage_cmd = null

## 测试场固定一个载具。当前切回机甲（6）验收环绕跟随；要坦克改成 0。
var _current_model := 6

var score := 0
var _rng := RandomNumberGenerator.new()
var _wall_centers: Array = []
var _label: Label
## HUD 的 CanvasLayer：「回主菜单」按钮与确认框都挂在它下面（Control 挂在 Node2D 下面位置会跑）
var _hud_layer: CanvasLayer = null
## 右上角的「可夺取 scope」面板：列出当前 capture_scope 里的候选模块。
var _scope_label: Label = null
## 阶段 54：甲板的初始位置框（世界坐标）。甲板滑走后框留在原地，作为位移参照。
var _deck_ghost := Rect2()
## 右下角的装配体信号面板（只读，P1）。
## 用 preload 而不是 class_name：headless 运行不会扫描全局类，class_name 解析不到。
const SignalPanelScript = preload("res://engine/view/hud/signal_panel.gd")
var signal_panel = null
## 左侧出力控制台（DESIGN §17）：总控 + 分模块限幅 + 燃料读数。
const PowerConsoleScript = preload("res://engine/view/hud/power_console.gd")
var power_console = null
## 视图模型（NETPLAY L5）：HUD 的唯一数据源。每帧由 ViewBuilder 从引擎现场读一遍，
## 联机时改由下行快照填同一份结构——HUD 本身不知道数据从哪来。
const ViewBuilderScript = preload("res://engine/view/model/view_builder.gd")
var _view = null
## 联机（NETPLAY）：角色由入口场景选好，引擎这里只负责"按角色切换运行方式"。
## 传输、编解码、快照捕获全在 `net/` 下，引擎不认识 socket。
const NetSession = preload("res://engine/net/session/net_session.gd")
const SnapshotCodec = preload("res://engine/net/session/snapshot_codec.gd")
const PuppetWorld = preload("res://engine/net/view/puppet_world.gd")
const NetOverlayScript = preload("res://engine/net/view/net_overlay.gd")
## 内容通道（第 4 步）：服务端把这一关需要的内容发出去；跟着场景生死，不占 autoload
const ContentHostScript = preload("res://engine/net/content/content_host.gd")
const DefRegistry = preload("res://engine/net/content/def_registry.gd")
## 特效统一入口：服务端所有纯视觉的东西（爆炸圈 / 激光束）都从这里画与下发
const Fx = preload("res://engine/net/view/fx.gd")
const FxLayerScript = preload("res://engine/net/view/fx_layer.gd")
const SnapshotBuffer = preload("res://engine/net/session/snapshot_buffer.gd")
## 命令层（L3）：客户端"按了一下"在协议里的样子，以及结果码
const CommandScript = preload("res://engine/net/session/command.gd")
## 客户端观看模式：本地不跑物理、不跑 AI、不跑内容推进，只套用下行快照。
var _net_watch := false
## 快照插值缓冲（延迟 120ms 显示，丢一两个包也不会停住）
var _net_buffer = null
## 联机状态打印节流（客户端每 2 秒一行；服务端只在客户端数变化时打）
var _net_log_t := 0.0
var _net_log_clients := 0
## 客户端最近一条已显示的命令回执（避免每帧重复写同一句提示）
var _net_ack_seen := 0
## 客户端："我自己"那台车（服务端 hello 给的 net_id 对应的影子体）
var _net_my_body = null
## 客户端：本机键位 → 输入帧（帧上行；服务端从头到尾不知道按了什么键）
var _net_local_source = null
## 出力控制台盯着哪台车。null = 跟着焦点 hub 走（默认）。
## 内容层要让控制台指向别的车时用 `bind_console()`——控制台不认识刚体，
## 它只读视图模型，所以这里换的只是"给谁做视图"。
var _console_asm = null
var destroyed_count := 0
var _hint := ""
## 最近几次按 U 的链路操作（成功/失败都记），用来回答"刚才按了为什么没反应"。
var _link_log_lines: Array = []
## 对抗场：**每场 = 一次有方向的夺取**（谁在夺哪一块），可以同时有好几场。
## 每条是一个 `Duel`（见下面的内嵌类），字段含义写在类上。
## 条子永远画在**被夺的那一块**上：我攻 = 那条在敌人模块上，我守 = 那条在我自己的模块上。
## 同一块模块同一时刻最多一场（D12），所以"一个模块一根条、进度各算各的"。
## 右键敌人模块只会**新开**一条进攻条，绝不让已有条子搬家。
var duels: Array = []
## 上一帧有没有画过对抗条。最后一场散场的那一帧也要重绘一次，
## 否则画布会留着"已经填满"的旧条不消失。
var _duels_drawn := false
## 上一帧有没有画过链路箭头：最后一条链路消失那一帧也要重绘一次，否则旧箭头留在画布上。
var _links_drawn := false
## 鼠标悬停命中的模块（_process 里算一次，_draw 只读），以及"上一帧画过名字"标记。
var _hover_module = null
## 悬停指示的顶层绘制层（见 HoverLayer）
var _hover_layer = null
## 右键选中的下手目标，**多选**（再点一次从集合里去掉）。**鼠标悬停不选目标**：
## 悬停太容易误操作，而"按下 K 就开打"是不可逆的，门槛必须是一次明确的点击。
## 选了几块，按 K 就同时开几场，之后每一下按"我在出力的场数"均摊。
## 选中只决定"下一拳打谁"；开打之后这一场就不能取消，只能推完或被打满。
var hijack_sel: Array = []
## 敌方登舰者每秒敲几下（0 = 没有人在敲你）。焊上来的核心不需要无线链路，
## 所以它的速率不从入侵关系里查，单独记一份。
var foe_tap_hz := 0.0
var foe_core = null
## 敌方黑客被顶回去之后的喘息时间（key = 敌方装配体 / 焊进来的敌方核心，value = 剩余秒数）。
## 没有这一条，玩家刚打赢一场，对方当帧就把链路重新挂上，等于永远赢不了。
var _hack_ai_cd := {}
## K 的上一帧状态：只在"刚按下"时提示一次，不每帧刷
var _hijack_held_prev := false
## 内容层：概念示例关。用 preload 而不是 class_name（headless 不扫全局类）。
const DockDemoScript = preload("res://tools/testbench/dock_demo.gd")
## 载具模板表（content/data/vehicles.json）：模块 id + 相对位姿 + 出厂接线 + 视野。
const VehiclePrefabsScript = preload("res://game/prefabs/vehicles.gd")
## 装配台产物（content/prefabs/build_file.gd，`data/builds/<名字>.json`）：
## 玩家自己配的车优先于出厂模板（DESIGN §23.9）。
const BuildFileScript = preload("res://game/prefabs/build_file.gd")
## 阶段 52 的场景声明表（玩家装什么只在那张表里写一次）
const Stage52Data = preload("res://tools/testbench/stage52.gd")
## 玩家身份层（NETPLAY L1）：一台车 = 可换的载具，一个人 = 常驻的 hub。
const PlayerHubScript = preload("res://engine/sim/input/player_hub.gd")
## 内容层（DESIGN §18）：关卡脚本 + 钩子。登记在 `content/stage_registry.gd` 的阶段
## 由内容脚本摆场/驱动；没登记的仍走 `_apply_test_stage` 里的历史分支（逐关搬迁）。
const StageRegistryScript = preload("res://tools/testbench/registry.gd")
const ContentAPIScript = preload("res://game/framework/api.gd")
## 内容解析器：所有内容 JSON 的唯一读取入口（外部同名优先，pck 兜底）。
const ContentResolver = preload("res://game/framework/content_resolver.gd")
## 战略打击计划（DESIGN §25.14）：由战略地图跨场景带进来；普通开局这里是空的。
const StrikePlanScript = preload("res://engine/strategy/strike_plan.gd")
const StrikeMissionScript = preload("res://game/prefabs/strike_mission.gd")
## 空投布场导演（§26.12 P4b）：带编队进关时先把载具放下来，再开打。
const DeployPlaceScript = preload("res://game/prefabs/deploy_place.gd")
const LevelStateScript = preload("res://engine/strategy/level_state.gd")
## 观瞄模式只摆地形与 NPC，不经过内容脚本，直接调加载器。
const LevelLoaderScript = preload("res://game/prefabs/level_loader.gd")
## 内容层的引擎能力开关（DESIGN §18.6）：屏蔽对某几类引擎功能的入口，
## 引擎实现一律保留。默认由内容层给（当前 demo 关掉电子战与对接）。
const ContentCapsScript = preload("res://game/framework/capabilities.gd")
## 视野感知与真黑幕（DESIGN §19）。黑幕与 AI 读同一份可见多边形。
const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const FogLayerScript = preload("res://engine/view/hud/fog_layer.gd")
## 玩家视野半径（≈ 一屏对角，超出部分一律黑的）
const VISION_RADIUS := 1500.0
## 出击编队（§26.12 P4）：战略图选过载具时，第一台（带核）拿来当玩家主控车。
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
## 离场结算（§25.17）：链上接通的进账本；带出去没带回来的留在关卡（`release_left`）。
const Fleet = preload("res://engine/strategy/fleet.gd")
## 模块行 → 场上装配体：与关卡里的无主载具共用同一条路（甲板层 / 母舰 meta / 还原损伤）。
const FleetSpawn = preload("res://engine/strategy/fleet_spawn.gd")
## 绘制层级表：地面之上的先后顺序只由它决定（见 `engine/view/draw_layers.gd`）。
const DrawLayers = preload("res://engine/view/draw_layers.gd")
## 地形高度视觉层：只读 nature.height_at(p)，把高度画成色带/等高线/崖线。
const TerrainViewScript = preload("res://engine/view/terrain_view.gd")
const TerrainProbeScript = preload("res://engine/view/terrain_probe.gd")
## 玩家视野半径（黑幕）：概念示例关由载具模板（`vehicles.json` 的 `player_demo.vision`）决定，
## 其余阶段沿用默认值。放变量里是因为它现在是**内容**，不是机制。
var _vision_radius := VISION_RADIUS
## 本车的**基线**视野（载具模板给的），接管舰桥期间不减它、只往上取大（§25.17 ⑨）。
## 交还操舵时 `_vision_radius` 回落到这个数，所以"视野是船给的"这件事永远是暂时的。
var _base_vision_radius := VISION_RADIUS
## 滚轮缩放档位（1.0 = 原样）。**只能往小里调**：拉远的上限由当前视野半径决定
## （`_zoom_floor()` 里算），拉近没有意义，所以上限恒为 1.0。
## 未接管母舰时 `_zoom_floor()` 返回 1.0 —— 这个能力是舰桥给的，玩家的车没有。
var _cam_zoom := 1.0
## 我的逻辑链路上有没有电子传感（`Abilities.Sensor`）：决定滚轮能不能缩放。
## 每帧由 `_refresh_sensor()` 现算，不存"已接管"这类状态。
var _sensor_zoom := false
var _perception = null
var _fog = null
## 遮挡表刷新节流（秒）。墙是静态的，没必要每帧重扫场景树。
var _occluder_timer := 0.0
## 视野性能诊断：把"算多边形"和"画黑幕"分开计时，每 2 秒打一行。
## 定位性能问题必须先分清是计算还是绘制——两者的解法完全不同。
const PROFILE_VISION := true
var _prof_poly_usec := 0
var _prof_frames := 0
var _prof_timer := 0.0
## 视野调试图层：品红 = 遮挡线段表，青色 = 可见多边形。
## 黑幕边界不对时先看这里：品红线段横在本该通透的位置 = 数据错（矩形坐标/多出来的墙）；
## 品红没问题而青色多边形缺一角 = 采样错（射线没穿过去）。
## 默认关：阶段 56 自己有更细的敌方感知调试层（F9），两层同色会互相干扰。
const DEBUG_VISION := false
## F10 调试：临时关掉黑幕，用来区分"看到的是黑幕还是一堵深灰色的墙"。
var _fog_debug_off := false
## 本局生效的能力开关（null = 全开，历史分支不受影响）
var caps = null
## 本局挂在内容层下的关卡实例（null = 这一关还走历史分支）
var _content_level = null
var _content_api = null
var _demo = null
## 关卡前阶段导演（DESIGN §25.14 ⑥）：观瞄打击、空投布场都是这一类。
## **一次只有一个**：谁来谁拿走 `wants_input` / `handle_input` / `tick` 三条口子。
## 普通开局恒为 `null`，所有分支零开销。
var _phase = null
## 世界是否被关前阶段**挂起**：物理、AI、黑幕、HUD、内容层覆盖层一起让位。
## 谁挂起谁负责恢复（`suspend_world(false)`）。
var _world_suspended := false

## 测试阶段：按 TESTPLAN.md 逐条推进，改这个常量就是切换场景配置。
## 1 对接资格 · 2 打断后捡零件 · 3 UAV 会动 · 4 打掉核心后可捡 · 5 雷达自动瞄准
## 3 与 4 共用同一套场景：3 验"会动"，4 验"核心打掉后整块能捡"。
## 9 = UAV 行为脚本：远时接近、进圈后环绕（两种模式 + 一个距离阈值）；10 = 浮动件 + 位姿伺服；11 = W1 无线链路；
## 12 = W2 指挥（右键点地 → 僚机自己开过去）；13 = W3 位姿上报（核心 pos/fwd → 无线 → 回显件）；
## 14 = W4 伺服（浮动件的目标位姿改走 pos/fwd 信号）；15 = W5 环绕（策略每帧改 bearing）；
## 16 = 实体盾原型（双盾开合、跳弹、走火扣盾血）。伤害必须开，所以 DEBUG_MODE 关掉。
## 17 = 潜行（哨戒雷达按距离+视线探测，开火在 2 秒内暴露位置）。
## 18 = 扇形视野（±60° 的哨戒雷达，背面安全；开火仍然全向暴露）。
## 19 = 对空 / 对地两套射击平面（X 切换模式；跨平面不结算）。
## 20 = W-10 高抛榴弹炮（高度标量 → 越墙 / 切层 / 落地引爆；白红瞄准预览）。
## 21 = 矮障碍 + 四档通行（轮式过不去 / 履带 0.35 / 机甲 0.6 / 悬浮 1.0）。
## 22 = 爆炸伤害按整机结算一次（多模块长条吃一发只掉一块的血）。
## 23 = 可动部件（铰接）：机械臂是独立刚体，绕宿主上的铰链角摆，自己吃伤害。
## 24 = 可动部件（多段链）：三段串联，每段的宿主是上一段，角度逐段累加。
## 25 = 内容层：「第七码头」概念示例关（一关三区、四条路线）。场景装配在 levels/dock_demo.gd，
##      这里只负责挂节点、每帧驱动与 HUD 拼接；不新增任何机制。
## 56 = 敌人视野（DESIGN §19）：两台敌车用与玩家相同的感知多边形识别 Nature/Artifact，
##      看见才靠近、看不见就停。场景装配在 content/stages/stage56.gd。
## 57 = 性能随损验收：三台同款履带车，只有 performance_scaling / performance_curve 不同，
##      按 B 扣血看推力与速度的台阶式下降。场景装配在 content/stages/stage57.gd。
## 52 = 控制拓扑重构验收（DESIGN §16）。第一个场地只摆链式敌车 + 游离双模块，
##      验 P0-b / T4：打掉中间模块，物理分量应分裂，逻辑指针不应被改写。
##
## 当前值 25 = 「第七码头」肃清战（试玩入口），敌我双方都吃性能随损：
## 玩家是温和曲线（半血 −10%、四分之一血 −25%），敌人是严厉曲线（75% 就开始掉、25% 只剩 35%）。
const TEST_STAGE := 25
## 阶段 52 的子场地：1 = 物理分裂（P0-b），2 = 强制对接（T3）。
const STAGE52_VARIANT := 8
## 阶段 53 = 控制拓扑**定版**验收（DESIGN §16.6 定版）。子场景按 TESTPLAN 阶段 53 逐条推进。
const STAGE53_VARIANT := 10

## 调试模式：测试期间关掉碰撞伤害（碰撞本身仍在，只是不结算伤害）。
## 目的是保护无线模块这类一撞就碎的测试件；正式内容前改回 false。
const DEBUG_MODE := false

## 无线链路：按键能配对的装配体距离（链路本身的有效半径写在模块定义上）。
const LINK_PICK_RANGE := 260.0
## 内容层屏蔽电子战时，玩家真去点"入侵"那一下的提示。
## 注意它**只**属于强制入侵链：配对 / 解链是遥控驾驶，不受这条屏蔽影响。
const EW_BLOCK_HINT := "电子战已由内容层屏蔽（配对/解链照常；EMP 也不受影响）"

## 强夺的两条通道，最终都收口成同一件事：**制服一颗还活着的核心**。
##   ① 无线通道（阶段 28）：按 U 对远处的有核车建立入侵链路，链路就是物理依据；
##   ② 强制对接通道（阶段 29）：按 F 把那台还开着的车**直接焊上来**，它整组不受控，
##      再对它的核心按 K 制服——焊着就是物理依据，不需要再画一条线。
## 制服成功 = 核心 DISABLED（不摧毁、不掉血），强制组当场归本车控制。
const HIJACK_KEY := KEY_K
## 每敲一次键推进的条量。**连打才推进，按住不算**——按住对抗一旦打输，玩家只能干看着，
## 那是最糟的体验；连打把胜负交回到"你按得多快"，快的人能硬吃下更强的守方。
const HIJACK_TAP := 0.09
## 守方每节点回拽：满血叶节点回拽 = HIJACK_SHRUG / HIJACK_TIME（0.167/秒），
## 越靠根（下游子树越大）按规模乘上去（D3 叶软根难）。
const HIJACK_TIME := 1.8
## 每节点守方回拽系数。0.6 时中间块就推不动，调到 0.3：根（4 块）≈0.67/s、中间（2 块）≈0.33/s。
const HIJACK_SHRUG := 0.3
## 目标丢了（链路断、核心死了）之后条子自己的回落速率
const HIJACK_DECAY := 1.3
## 被夺走之后，对方把你的车开走的速度（只用于"战败有后果"，不参与对抗计算）
const HIJACK_TOW_SPEED := 220.0
## D12 守方反推满后给目标（连同子树）的定时锁时长（秒）。
const HACK_K_LOCK := 3.0
## 阶段 21 的换底盘快捷键 1/2/3/4 → 型号下标（履带 / 轮式 / 步行 / 悬浮）。
## 四档各一台，按一下就地重建，位置与朝向沿用。
const CHASSIS_KEYS := [0, 5, 6, 2]


## 阶段 13 的位姿回显层：画在所有装配体之上，只读 pose_rx 的输入口。
## 单独一层是为了让十字与朝向线不被车体盖住——父节点的 _draw 总是在子节点之前。
class PoseEcho extends Node2D:
	var host = null
	var recv = null

	func _process(_delta: float) -> void:
		queue_redraw()

	func _draw() -> void:
		if not is_instance_valid(host) or not is_instance_valid(recv):
			return
		var p: Vector2 = host.point_value(recv, &"pos")
		if not p.is_finite():
			# 还没收到位姿：画一个暗色的"待配对"十字。
			# 不画的话场上根本看不到目标在哪，玩家不知道该对谁按 U。
			var idle := Color(0.55, 0.66, 0.78, 0.60)
			var h: Vector2 = host.global_position
			draw_circle(h, 12.0, idle, false, 1.5)
			draw_line(h - Vector2(14.0, 0.0), h + Vector2(14.0, 0.0), idle, 1.0)
			draw_line(h - Vector2(0.0, 14.0), h + Vector2(0.0, 14.0), idle, 1.0)
			return
		var c := Color(0.45, 0.90, 1.0, 0.95)
		draw_circle(p, 12.0, c, false, 2.0)
		draw_line(p - Vector2(18.0, 0.0), p + Vector2(18.0, 0.0), c, 1.5)
		draw_line(p - Vector2(0.0, 18.0), p + Vector2(0.0, 18.0), c, 1.5)
		var f: Vector2 = host.point_value(recv, &"fwd")
		if f.is_finite() and f.length() > 0.001:
			draw_line(p, p + f.normalized() * 48.0, c, 3.0)


## 悬停指示画在**独立的顶层节点**上：game 自己的 `_draw` 在子节点之前执行，
## 直接画会被车体贴图盖住（用户看到的就是"名字被模块遮了一半"）。
## 逻辑树箭头（§16 验收工具）同样画在这里，保证置顶可见。
class HoverLayer extends Node2D:
	var text := ""
	var jam := 0.0
	var game = null
	## 逻辑树箭头的固定高对比色板：和车体/靶子的 HSV 散列 tint 刻意错开，避免撞色。
	const ARROW_COLORS := [
		Color(1.0, 0.30, 0.30),
		Color(1.0, 0.62, 0.18),
		Color(0.95, 0.85, 0.20),
		Color(0.28, 0.90, 0.40),
		Color(0.25, 0.80, 1.0),
		Color(0.55, 0.45, 1.0),
		Color(1.0, 0.35, 0.90),
	]

	func _ready() -> void:
		z_index = 100

	func _draw() -> void:
		_draw_tree_arrows()
		_draw_deck_ghost()
		_draw_vision_debug()
		if text == "":
			return
		var font := ThemeDB.fallback_font
		var p := get_global_mouse_position() + Vector2(16.0, -8.0)
		var sz := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13)
		draw_rect(Rect2(p + Vector2(-5.0, -13.0), Vector2(sz.x + 10.0, 20.0)),
			Color(0.0, 0.0, 0.0, 0.72), true)
		draw_string(font, p, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0.95, 0.95, 0.90))
		if jam > 0.0:
			var bar := Rect2(p + Vector2(0.0, 8.0), Vector2(72.0, 4.0))
			draw_rect(bar, Color(0.0, 0.0, 0.0, 0.65), true)
			draw_rect(Rect2(bar.position, Vector2(bar.size.x * jam, bar.size.y)),
				Color(1.0, 0.86, 0.30) if jam < 0.999 else Color(1.0, 0.35, 0.30), true)

	## 视野调试：品红 = 遮挡线段表，青色 = 可见多边形的实际采样点。
	## 黑幕不对时先分清是哪一类错：
	##   品红横在通透处 → 数据错（矩形坐标偏了 / 混进了不该挡的墙）；
	##   品红正常、青色缺一段 → 采样错（没有射线穿过那条缝）。
	func _draw_vision_debug() -> void:
		if game == null or not is_instance_valid(game) or not game.DEBUG_VISION:
			return
		if game._perception != null:
			var col := Color(1.0, 0.25, 0.85, 0.85)
			for s in game._perception.segments:
				draw_line(s[0], s[1], col, 1.5)
		if game._fog != null:
			var p: PackedVector2Array = game._fog.poly
			var n := p.size()
			if n >= 3:
				var c2 := Color(0.25, 0.95, 1.0, 0.75)
				for i in n:
					draw_line(p[i], p[(i + 1) % n], c2, 1.0)
				for i in n:
					draw_circle(p[i], 1.6, c2)

	## 阶段 54：甲板的"初始位置"虚线框 + 一圈刻度。
	## 甲板被蹬得滑走时框留在原地，一眼就能量出它跑了多远
	## （世界网格 200px 太粗，几十像素的位移根本看不出来）。
	func _draw_deck_ghost() -> void:
		if game == null or not is_instance_valid(game):
			return
		var r: Rect2 = game._deck_ghost
		if r.size == Vector2.ZERO:
			return
		var edge := Color(1.0, 0.62, 0.25, 0.80)
		var tick := Color(1.0, 0.62, 0.25, 0.22)
		draw_rect(r, edge, false, 2.0)
		var step := 70.0
		var x := r.position.x
		while x <= r.end.x:
			draw_line(Vector2(x, r.position.y - 12.0), Vector2(x, r.end.y + 12.0), tick, 1.0)
			x += step
		var y := r.position.y
		while y <= r.end.y:
			draw_line(Vector2(r.position.x - 12.0, y), Vector2(r.end.x + 12.0, y), tick, 1.0)
			y += step

	## 逻辑树箭头：从父指向子；每段父子关系按父模块 uid 取不同颜色（确定性散列，不闪烁）。
	func _draw_tree_arrows() -> void:
		if game == null or not is_instance_valid(game):
			return
		for a in game.assemblies:
			if not is_instance_valid(a):
				continue
			for m in a.modules:
				var p = m.connected_by
				if p == null or not is_instance_valid(p) or p.assembly != a:
					continue
				var col: Color = ARROW_COLORS[posmod(p.uid, ARROW_COLORS.size())]
				var from: Vector2 = a.global_transform * p.local_xform.origin
				var to: Vector2 = a.global_transform * m.local_xform.origin
				var d := to - from
				var dist := d.length()
				if dist < 10.0:
					continue
				var dir := d / dist
				var n := dir.orthogonal()
				var t := 10.0
				while t <= dist - 2.0:
					var tip: Vector2 = from + dir * t
					var back: Vector2 = tip - dir * 7.0
					draw_line(back + n * 4.0, tip, col, 2.0)
					draw_line(back - n * 4.0, tip, col, 2.0)
					t += 22.0


## 一场对抗 = **一次有方向的夺取**：谁在夺哪一块。
##   target   被夺的那一块。**条子的唯一锚点**——我攻时是敌人的模块，我守时是我自己的模块。
##   attacker 攻方：null = 我，否则是敌方装配体，或是焊在我车上的敌方核心（模块）。
##   entry    敌方用无线链路发起的那条关系；我发起 / 焊接场为 null。
##   progress 拔河进度 -1..1，**> 0 表示我这一侧在赢**。
##   engaged  我这一侧有没有出力。只有"我是守方"时能关掉：条子和进度都留着，
##            只是我不再自动抵抗、按 K 也不往这条上出力（算力让给别的场）。
##   window   刚敲过的余温，用来给"敲一下又被顶回零"的进攻场一个缓冲，不当帧散。
class Duel extends RefCounted:
	var target = null
	var attacker = null
	var entry = null
	var progress := 0.0
	var engaged := true
	var window := 0.0

	func _init(p_target = null, p_attacker = null, p_entry = null) -> void:
		target = p_target
		attacker = p_attacker
		entry = p_entry

	## 我这一侧是不是攻方（我在夺 target）。进攻场不能停手。
	func is_attack() -> bool:
		return attacker == null

	## 我这一侧有没有在出力：进攻恒出力，防守看有没有停手。
	func contributes() -> bool:
		return is_attack() or engaged


## 哪些测试阶段需要"已解锁位姿上报"的核心：W3/W4，以及被 W4 迁移后的阶段 10。
func _player_needs_pose() -> bool:
	return TEST_STAGE == 10 or TEST_STAGE >= 13


## 阶段 52-1 的链式敌车：核心 / 装甲 / 装甲 / 炮 沿 +X 排开并登记连接边。
## 这张图是"打掉中间模块 → 物理分量分裂"的实物依据（P0-b / T4）。
func _spawn_chain_car(pos: Vector2, with_wireless := false) -> void:
	var specs := [
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2.ZERO), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(37.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(77.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.weapon_cannon(), "xform": Transform2D(0.0, Vector2(117.0, 0.0)), "faction": Types.Faction.HOSTILE},
	]
	if with_wireless:
		# 远程入侵的物理依据是"两块无线对上"（intrusion_live 要求双方都有无线），
		# 没带无线的车只能靠捕获模块硬接。
		# 位置必须挂在**核心的孙节点**上：核心被 disable 时会对自己的直接子节点
		# 之间做物理绝缘（遗言封锁），若无线是核心的另一个子节点，核心一瘫
		# 无线就和装甲/炮那段断成两半，整台车再也不可能连在一起。
		# 挂在第一块装甲下面（与第二块装甲同属一个子节点子树），封锁后仍内部连通。
		specs.append({
			"def": DemoDefs.wireless(1),
			"xform": Transform2D(0.0, Vector2(37.0, -30.0)),
			"faction": Types.Faction.HOSTILE,
		})
	var asm := bake.spawn_component(specs)
	asm.position = pos
	asm.controller_module = asm.modules[0]
	# 只把原始的链式主体串起来；无线靠几何自动贴到第一块装甲上（见上面的位置说明）。
	var chain_len := 4
	for i in range(chain_len - 1):
		bake.link(asm.modules[i], asm.modules[i + 1])
	assemblies.append(asm)


## 阶段 52-1 的游离双模块（无核）：给合作对接用，
## 验证的是"把对方树的根挂过来"，而不是覆盖接触模块自己的指针。
func _spawn_free_pair(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2.ZERO), "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	])
	asm.position = pos
	bake.link(asm.modules[0], asm.modules[1])
	assemblies.append(asm)


## 阶段 53-2 的无主游离体（无线 + 装甲）：无核，配对即把整块挂到玩家树上。
## 两块模块链接成一体，验证"配对改 parent 是整块生效，不是只动无线那一块"。
func _spawn_free_drone(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.wireless(2), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	])
	asm.position = pos
	bake.link(asm.modules[0], asm.modules[1])
	assemblies.append(asm)


## 阶段 52-2：一台有核、会自己慢慢开的敌车，用来验强制对接（T3）。
## 焊上来之后它和本车是同一个刚体，但没有一条控制边——它由**自己的核心**驱动，
## 所以焊着的时候还在跑；K 制服核心后能力登记消失，它会当场停下。
func _spawn_forced_dock_car(pos: Vector2, with_wireless := false) -> void:
	var core_def := DemoDefs.uav_script()
	for ab in core_def.abilities:
		if ab is Abilities.UavDrive:
			ab.throttle = 0.40
	var specs := [
		{"def": core_def, "xform": Transform2D(0.0, Vector2(-38.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.uav_body(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.weapon_cannon(), "xform": Transform2D(0.0, Vector2(80.0, 0.0)), "faction": Types.Faction.HOSTILE},
	]
	if with_wireless:
		# 要测"无线入侵"就必须给它一块无线：没有无线的车按 U 只会提示无可用模块。
		specs.append({
			"def": DemoDefs.wireless(2),
			"xform": Transform2D(0.0, Vector2(0.0, -24.0)),
			"faction": Types.Faction.HOSTILE,
		})
	var asm := bake.spawn_component(specs)
	asm.position = pos
	# 朝玩家开，方便靠近后按 F；速度很低，撞上来也不至于把玩家顶飞
	asm.rotation = PI
	var wl_mod = null
	for m in asm.modules:
		if m.def.bank_size > 0:
			wl_mod = m
	# 链式连接：相邻两块接线；无线是外挂件，单独挂到机身上，不打断主链
	for i in range(asm.modules.size() - 1):
		var a = asm.modules[i]
		var b = asm.modules[i + 1]
		if a == wl_mod or b == wl_mod:
			continue
		bake.link(a, b)
	if wl_mod != null:
		for m in asm.modules:
			if m.def.id == &"core:uav_body":
				bake.link(m, wl_mod)
				break
	var script_mod = null
	var body_mod = null
	for m in asm.modules:
		if m.def.id == &"core:uav_script":
			script_mod = m
		elif m.def.id == &"core:uav_body":
			body_mod = m
	asm.controller_module = script_mod
	if script_mod != null and body_mod != null:
		asm.set_signal_override(body_mod, &"move_fwd", script_mod, &"throttle")
		asm.set_signal_override(body_mod, &"turn", script_mod, &"steer")
	assemblies.append(asm)


## 场景声明表里用字符串写模块名，这里做一次转译。
## 只登记测试场景真正用到的配件，不追求覆盖全部定义。
func _def_by_name(id: StringName) -> ModuleDef:
	match id:
		&"weapon_cannon":
			return DemoDefs.weapon_cannon()
		&"wireless":
			return DemoDefs.wireless(2)
		&"hack_unit":
			return DemoDefs.hack_unit()
		&"capture_unit":
			return DemoDefs.capture_unit()
	return null


## 玩家车出厂是否带内置无线。阶段 52 由场景声明表决定，其余阶段沿用老规则。
func _stage_builtin_wireless() -> bool:
	if TEST_STAGE == 52:
		var sc: Dictionary = Stage52Data.SCENES.get(STAGE52_VARIANT, {})
		return bool(sc.get("builtin_wireless", true))
	# 阶段 25（概念示例关 / 战役战术图）**需要**内置无线：§25.17 的"捕获 + 操舵"全靠它——
	# 玩家要把车开进船坞、和舰桥配对才能开走母舰；没有无线模块，U 连候选项都点不出来。
	# （早先判定它"这一关用不上"是因为电子战在内容层被屏蔽；现在捕获不是电子战，是驾驶入口。）
	if TEST_STAGE == 25:
		return true
	return TEST_STAGE >= 14


## 不同阶段往场上放不同的对照物，玩家一侧的配置始终不动
func _apply_test_stage() -> void:
	# 内容层优先（DESIGN §18）：登记过就整关交给内容脚本，历史分支不再参与。
	_content_level = StageRegistryScript.make(TEST_STAGE)
	if _content_level != null:
		_content_api = ContentAPIScript.new()
		_content_api.game = self
		_content_api.caps = caps
		_content_level.setup(_content_api)
		_hint = _content_level.hint
		# 开场那台车 = 账本快照 + 内容层这一关给它装上的东西（概念示例关的车尾近防塔）。
		# 开场就回写一次账本：装配间 / 下一关看到的永远是"玩家真开的那台车"，
		# 不要求玩家一定从进出口离场（用户 2026-12-17 手动测试：装配间看不到车尾近防炮）。
		var refreshed := Fleet.record_player(self)
		if not refreshed.is_empty():
			print("[campaign] 开场回写玩家车：%s" % refreshed)
		# 通用补枪：射击是每个阶段的通用手段，内容脚本不必重复这件事
		if TEST_STAGE < 8:
			_spawn_gun(Vector2(-160.0, 0.0))
		return
	match TEST_STAGE:
		1:
			_spawn_dock_pair()
			_spawn_armed_pair(Vector2(420.0, 0.0))
		2:
			_spawn_dummy()
		3, 4:
			_spawn_uav(Vector2(420.0, 0.0))
		5:
			_spawn_dock_target()
			_spawn_uav(Vector2(520.0, 0.0))
		6:
			_spawn_dock_target()
			_spawn_missile(Vector2(-260.0, 0.0))
			_spawn_uav(Vector2(520.0, 0.0))
		7:
			# 自动炮台：与阶段 5 同场，靠接线把"锁定"变成"开火"
			_spawn_dock_target()
			_spawn_uav(Vector2(520.0, 0.0))
		8:
			# 火控提前量：配件进场就装好（手动对接太麻烦，撞一下还会撞坏），
			# 场上只留两个观察靶
			_install_stage8_kit()
			_spawn_loose_gun(Vector2(210.0, -90.0), true)
			_spawn_loose_gun(Vector2(210.0, 90.0), false)
			_spawn_shuttle(Vector2(560.0, -340.0))
		9:
			# 场景 9：环绕型 UAV。远时直冲，进入半径后转成切向绕圈；
			# 它和杂兵是同一套硬件，区别只在"舵量接了线、目标写进了脚本状态"。
			# 出生点必须留在初始视野内（窗口 1152×648，半宽仅 576）：放到 640 会直接出屏，
			# 玩家开场什么都看不见，只看到一台机器从画面外冲进来。
			_install_stage9_kit()
			_spawn_orbit_uav(Vector2(400.0, -180.0))
			_hint = "看它先直冲、进圈后转着绕你；鼠标指它就能跟上，H 打掉红色脚本模块（核心）整机只剩惯性"
		10:
			# 浮动件：一个已经连好的 + 一个散放的（供手动连接）
			_install_stage10_floater()
		11:
			# W1 无线链路：玩家自带无线模块与雷达，场上一台无核僚机
			_install_stage11_kit()
			_spawn_wingman(Vector2(380.0, 0.0))
		12:
			# W2 指挥：玩家多一块指挥模块，僚机换 Goto 机壳
			_install_stage12_kit()
			_spawn_wingman_nav(Vector2(380.0, 0.0))
		13:
			# W3 位姿上报：核心带 pos/fwd，场上一块无动力的位姿回显件
			_install_stage13_kit()
			_spawn_pose_marker(Vector2(320.0, 0.0))
		14:
			# W4 伺服：浮动件的目标位姿走 pos/fwd 信号，进场即配对
			_install_stage14_kit()
			_spawn_servo_floater(Vector2(70.0, -70.0), -35.0, 0.0)
		15:
			# W5 环绕：同一个伺服，加一个每帧改 bearing 的策略
			_install_stage14_kit()
			_spawn_servo_floater(Vector2(70.0, -70.0), -35.0, 0.0, 35.0)
			_hint = "已自动配对：浮动件贴着外壳绕圈（35°/s）；碰撞后会自己回到轨道"
		16:
			# 场景 16：实体盾原型。玩家是机甲 + 屋顶内朝正前的枪，
			# 两块盾是独立刚体，V 切换开/闭，B 从右侧打一发测试弹。
			_install_stage14_kit()
			_spawn_shields()
			_spawn_enemies()
			_hint = "V 盾开合 · B 测试弹 · 合盾时开火会打自家盾 · 三门敌炮台朝你开火（打掉核心即失效）"
		17:
			# 场景 17：潜行。机甲 + 双盾 + 屋顶枪；三台 360° 哨戒炮台，
			# 掩体之间留出视线缝隙。开火会在 2 秒内暴露位置（隔墙也会被锁）。
			_install_stage14_kit()
			_spawn_shields()
			_spawn_stealth_field()
			_hint = "潜行：绕开炮台视线走到右侧绿圈 · 开火会暴露位置（2 秒）· V 盾开合"
		18:
			# 场景 18：扇形视野。地形沿用 17，炮台换成 ±60° 的守望者；
			# 背面接近安全，但从正面进入扇形会立刻被锁；开火仍然全向暴露。
			_install_stage14_kit()
			_spawn_shields()
			_spawn_watcher_field()
			_hint = "扇形视野：从背后接近不会被发现 · 正面进入扇形立刻被锁 · 开火全向暴露 · 走到右侧绿圈"
		19:
			# 场景 19：对空 / 对地两套射击平面。机甲 + 双盾 + 屋顶对空机炮；
			# 地面靶与空中靶各两个，其中一个空中靶躲在墙后，验证对空弹越墙。
			_install_stage14_kit()
			_spawn_shields()
			_spawn_air_test_field()
			_hint = "X 切换对空/对地：对地弹穿过空中靶 · 对空弹越过墙与地面靶 · 左键开火 · V 盾开合"
		20:
			# 场景 20：W-10 高抛榴弹炮。只有榴弹模式，没有 X 切换：
			# 近处按高抛解把弹丢过墙，够不着（鼠标拉过 R_max）自动退化为平射。
			_install_on_player(DemoDefs.howitzer(), Vector2(0.0, -52.0))
			_spawn_howitzer_field()
			_hint = "左键开炮：炮管固定、只能沿自身方向打，鼠标决定打多远（白=意图 红=实际）· 贴墙平射会自炸"
		21:
			# 场景 21：矮障碍 + 四档通行。碎石带横在车道上，1/2/3/4 原地换底盘，
			# 换完再往前开一次就能看到同一片石头对不同底盘的效果完全不同。
			_spawn_low_obstacle_field()
			_hint = "矮障碍：轮式过不去，履带 0.35 / 机甲 0.6 / 悬浮 1.0 · 1/2/3/4 换底盘 · 左键开火（子弹不受影响）"
		22:
			# 场景 22：爆炸按整机结算一次。玩家只有榴弹炮（没有内置机枪），
			# 一发砸在五模块长条正中间：修好之后只有离爆心最近的那一块掉血。
			_install_on_player(DemoDefs.howitzer(), Vector2(0.0, -52.0))
			_spawn_blast_field()
			_hint = "原地站着打：B 在长条正中定点引爆一发（最干净的验证）· 左键开炮也可，但直击靶子会多一笔撞击伤害"
		24:
			# 场景 24：多段链。三段串联挂在车头，每段的宿主是上一段；
			# V 在"平直"与"折起"之间切，折起时第 2、3 段各扭 60°，整条卷起来。
			_install_on_player(DemoDefs.weapon_cannon(), Vector2(0.0, -52.0))
			_spawn_chain_arm(3)
			_hint = "V 卷起/展开（第 2、3 段各扭 60°）· 开起来看整条链跟不跟得上 · 左键打哪段掉哪段的血"
		23:
			# 场景 23：可动部件（铰接）。车头前方挂一条机械臂，V 在前伸 0° / 横扫 75° 之间摆；
			# 它是独立刚体，挨打扣自己的血，不会把伤害转给车体。
			_install_on_player(DemoDefs.weapon_cannon(), Vector2(0.0, -52.0))
			_spawn_hinge_arm()
			_hint = "V 摆臂（0° ↔ 75°）· 开起来看它跟不跟得上 · 左键打臂：掉的是臂自己的血"
		25:
			# 内容层：概念示例关。**不带双盾**（V 形浮游盾暂时撤掉，先把车体外形做干净），
			# 场地/敌人/胜负全交给 level 脚本。
			_spawn_demo_level()
		52:
			# 阶段 52：控制拓扑重构的验收场地。玩家装什么由 tools/testbench/stage52.gd 的声明表决定，
			# 这里只负责把表里的 extras 装上去、再按子场景摆场上的东西。
			var sc: Dictionary = Stage52Data.SCENES.get(STAGE52_VARIANT, {})
			for e in sc.get("extras", []):
				var d: ModuleDef = _def_by_name(StringName(e["def"]))
				if d != null:
					_install_on_player(d, e["at"])
			if bool(sc.get("turn_to_steer", false)):
				var hull = player_assembly.controller_module
				if hull != null:
					player_assembly.set_signal_override(hull, &"turn", hull, &"steer")
			if STAGE52_VARIANT == 1:
				# 52-1：链式敌车 + 游离双模块。打掉中间那块，物理分量应当分裂，
				# 逻辑指针不应被改写（P0-b / T4 的实物）。
				_spawn_chain_car(Vector2(460.0, 0.0))
				_spawn_free_pair(Vector2(230.0, -170.0))
				_hint = "链式敌车（核心—装甲—装甲—炮）· 左侧游离双模块可按 F 对接 · 打掉中间模块看分量分裂"
			elif STAGE52_VARIANT == 2:
				# 52-2：强制对接（T3）。焊上有核敌车后物理同体但不受控，
				# 再连打 K 制服它的核心。
				_spawn_forced_dock_car(Vector2(300.0, 0.0))
				_hint = "让捕获模块那一面贴住有核敌车再按 F（物理一体但不受控）· K 连打制服敌方核心"
			elif STAGE52_VARIANT == 3:
				# 52-3：无线配对（T7/B4）。游离的位姿回显件按 U 配对后跟着你动；
				# 有核的那台按 U 只会建入侵链路，不会变成"听你的"。
				_install_stage13_kit()
				_spawn_pose_marker(Vector2(170.0, -90.0))
				_spawn_forced_dock_car(Vector2(-200.0, 120.0), true)
				if player_assembly.wireless_module() == null:
					# 装不上就没有 U 可谈——这属于场景装配错误，直接亮出来
					_hint = "场景错误：本车没有无线模块（U 不会起作用）"
				else:
					_hint = "U 配对左侧回显件（十字/朝向跟着你动）· 对右侧有核敌车按 U 只建入侵链路（它不会听你）"
			elif STAGE52_VARIANT == 4:
				# 52-4：信号面板的数据源。配对之后，右下角应列出**同一棵逻辑树上**
				# 全部模块的信号，而不只是本刚体的；撤链后应缩回只剩本车。
				var far := bake.spawn_component([
					{"def": DemoDefs.wireless(2), "xform": Transform2D.IDENTITY, "faction": Types.Faction.PLAYER},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(36.0, 0.0)), "faction": Types.Faction.PLAYER},
					{"def": DemoDefs.weapon_cannon(), "xform": Transform2D(0.0, Vector2(76.0, 0.0)), "faction": Types.Faction.PLAYER},
				])
				far.position = Vector2(160.0, -90.0)
				bake.link(far.modules[0], far.modules[1])
				bake.link(far.modules[1], far.modules[2])
				assemblies.append(far)
				_hint = "U 配对右侧三模块散件 · 右下角面板应列出整棵树的全部模块（撤链后缩回本车）"
			elif STAGE52_VARIANT == 5:
				# 52-5：EMP 打枢纽（T5/T6）。链式车 = 核心—机身—装甲—炮，
				# 装甲就是枢纽：把它打满，炮那一段应当失去写入者；干扰归零后自动恢复。
				# B 是测试脚手架（给鼠标下的模块灌满干扰），不是正式机制。
				_spawn_chain_car(Vector2(300.0, 0.0))
				_hint = "悬停中间装甲按 B 灌满干扰 · 再看末端炮的标签：应从『敌方』变成『无写入者』· 干扰衰减后自动恢复"
			elif STAGE52_VARIANT == 6:
				# 52-6：电子战夺叶（T9/T10）。车上多一块黑客模块：
				# 先 U 建入侵链路（远程入侵的物理依据）→ 右键点敌车最末那门炮 →
				# 连打 K 争夺 → 赢了它就该挂到你这边，并且能朝原车开火（同树豁免不成立）。
				_spawn_chain_car(Vector2(300.0, 0.0), true)
				var has_hack := false
				for m in player_assembly.modules:
					for ab in m.def.abilities:
						if ab is Abilities.Hacker:
							has_hack = true
				if has_hack:
					_hint = "先靠近敌车按 U 建入侵链路 · 右键点末端那门炮选中它 · 连打 K 争夺 · 赢了悬停看标签变『受控』，再朝原车开火"
				else:
					_hint = "场景错误：黑客模块没装上（争夺不会推进）"
			elif STAGE52_VARIANT == 7:
				# 52-7：攻根（T11 / D6）。目标换成**会自己开、并且带无线**的敌车：
				# U 建入侵链路 → 右键点它的核心（整棵树的根）→ 连打 K。
				# 赢了核心自废，整台车同时失去控制源（不是只掉一门炮），按 F 可整块捡走。
				_spawn_forced_dock_car(Vector2(320.0, 0.0), true)
				var has_hack7 := false
				for m in player_assembly.modules:
					for ab in m.def.abilities:
						if ab is Abilities.Hacker:
							has_hack7 = true
				if has_hack7:
					_hint = "靠近敌车按 U 建入侵链 · 右键点它的核心（树根）选中 · 连打 K：核心自废后整车停摆，再按 F 整块捡走"
				else:
					_hint = "场景错误：黑客模块没装上（争夺不会推进）"
			else:
				# 52-8：夺取后断链（T12 / D8）。夺下链车末端那门炮，再按 U 断掉入侵链：
				# 指针按物理邻接重建，向上溯源回原主核心（没有永久归属）；
				# 重新建链后要再夺一次，不自动归我。
				_spawn_chain_car(Vector2(300.0, 0.0), true)
				var has_hack8 := false
				for m in player_assembly.modules:
					for ab in m.def.abilities:
						if ab is Abilities.Hacker:
							has_hack8 = true
				if has_hack8:
					_hint = "F 会被拒绝（本车只有黑客模块）· U 建链 · 右键末端那门炮 · 连打 K 拿下 · 再按 U 断链：标签回『敌方』、左键打不出"
				else:
					_hint = "场景错误：黑客模块没装上（争夺不会推进）"
		53:
			if STAGE53_VARIANT == 2:
				# 阶段 53-2（B3 / D11.0 正常配对）：玩家车（内置无线）+ 无主游离体（无线 + 装甲）。
				# 靠近按 U 配对 → 配对即改写 parent，游离体整块直接听我（§16 树落地）。
				_spawn_free_drone(Vector2(220.0, -120.0))
				# 附加 case（2026-12-05 用户提出）：核心 → 装甲 → 装甲 → 无线，无线是**叶子**。
				# 先把核心打掉（无核后游离根必须换成无线），再按 U 配对：
				# 整串（无线 + 两块装甲）都要变成受控，不能留下"甲自己当根"的孤立逻辑树。
				_install_on_player(DemoDefs.weapon_cannon(), Vector2(20.0, 0.0))
				var tangle := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, -90.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(0.0, -60.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(0.0, -30.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.wireless(2), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
				])
				tangle.position = Vector2(420.0, 0.0)
				tangle.controller_module = tangle.modules[0]
				for i in range(tangle.modules.size() - 1):
					bake.link(tangle.modules[i], tangle.modules[i + 1])
				assemblies.append(tangle)
				_hint = "① 左上无线游离体按 U 配对→整块受控→再 U 断开回『无写入者』 · ② 右侧那台开火打掉核心→它无核后按 U 配对→无线+两块装甲都要变『受控』（不能剩一块自己当根）"
			elif STAGE53_VARIANT == 3:
				# 阶段 53-3（D2 起手点不许跳·捕获）：玩家装捕获模块 + 有核敌车（可接触）。
				# 焊上后右键乱点（核心/别的模块）应被拒，只有贴住的那一块可选中。
				_install_on_player(DemoDefs.capture_unit(), Vector2(64.0, 0.0))
				_spawn_forced_dock_car(Vector2(320.0, 0.0))
				_hint = "让捕获模块那一面贴住敌车按 F 焊上 · 右键乱点核心/别的模块应被拒 · 只有贴住的那一块可选中 · 连打 K 夺下它"
			elif STAGE53_VARIANT == 5:
				# 阶段 53-5（D3/D4 子树连带与难度）：垂直链式敌车，捕获模块贴中间块。
				# 夺下中间块 → 它下游（炮）一起过来；越靠根（子树越大）越难夺。
				_install_on_player(DemoDefs.capture_unit(), Vector2(64.0, 0.0))
				var chain := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, -80.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(0.0, -40.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.weapon_cannon(), "xform": Transform2D(0.0, Vector2(0.0, 40.0)), "faction": Types.Faction.HOSTILE},
				])
				chain.position = Vector2(300.0, 0.0)
				chain.controller_module = chain.modules[0]
				for i in range(chain.modules.size() - 1):
					bake.link(chain.modules[i], chain.modules[i + 1])
				assemblies.append(chain)
				_hint = "贴住中间那块装甲（与你同高）按 F · 夺下它 → 它下游的炮应一起过来 · 越靠根（往上）越难夺"
			elif STAGE53_VARIANT == 6:
				# 阶段 53-6（D9 失效让位）：链式敌车，玩家打瘫中间块，观察 children 让位到 grandparent。
				# 用低甲配重当中间块：一枪能打瘫但不至于当场摧毁（残骸耐久还有第二段）。
				_install_on_player(DemoDefs.weapon_cannon(), Vector2(20.0, 0.0))
				var chain := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, -60.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.spar_weight(), "xform": Transform2D(0.0, Vector2(0.0, -30.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.spar_weight(), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.weapon_cannon(), "xform": Transform2D(0.0, Vector2(0.0, 30.0)), "faction": Types.Faction.HOSTILE},
				])
				chain.position = Vector2(320.0, 0.0)
				chain.controller_module = chain.modules[0]
				for i in range(chain.modules.size() - 1):
					bake.link(chain.modules[i], chain.modules[i + 1])
				assemblies.append(chain)
				_hint = "开火打瘫中间那块配重（与你同高）→ 逻辑树箭头应跳过残骸：core→上配重→炮"
			elif STAGE53_VARIANT == 7:
				# 阶段 53-7（D9′ 无线特例）：敌方母舰用**正常配对**遥控无人机。
				# 玩家打瘫无人机的无线模块 → 被配对方 parent = null、无人机整块失根（无写入者）。
				# 不能拿自己的配对件来测：同一逻辑树上的模块有碰撞无伤害，玩家打不坏它。
				_install_on_player(DemoDefs.weapon_cannon(), Vector2(20.0, 0.0))
				var mother7 := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.wireless(2), "xform": Transform2D(0.0, Vector2(0.0, -28.0)), "faction": Types.Faction.HOSTILE},
				])
				mother7.position = Vector2(480.0, 0.0)
				mother7.controller_module = mother7.modules[0]
				bake.link(mother7.modules[0], mother7.modules[1])
				bake.link(mother7.modules[0], mother7.modules[2])
				assemblies.append(mother7)
				var drone7 := bake.spawn_component([
					{"def": DemoDefs.wireless(2), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(36.0, 0.0)), "faction": Types.Faction.HOSTILE},
				])
				drone7.position = Vector2(260.0, 0.0)
				bake.link(drone7.modules[0], drone7.modules[1])
				assemblies.append(drone7)
				mother7.pair_wireless(drone7.wireless_module())
				_hint = "先看母舰→无人机的绿色配对箭头 · 开火把**无人机那块无线**打成残骸（变残骸即停，别打第二段）→ 无人机的无线和装甲都应变『无写入者』、无入边箭头"
			elif STAGE53_VARIANT == 8:
				# 阶段 53-8（D10 核心失效 + 长兄接管）：链式敌车，打瘫核心。
				# 核心 disabled → 长兄（它唯一的 child 装甲）接管成根 → 整块无主 → 可普通对接。
				_install_on_player(DemoDefs.weapon_cannon(), Vector2(20.0, 0.0))
				_spawn_chain_car(Vector2(300.0, 0.0))
				_hint = "开火打瘫链车最左边的核心（一枪变残骸）→ 长兄（右邻装甲）接管成根、整块无主 → 贴上去按 F 普通对接整块归你"
			elif STAGE53_VARIANT == 9:
				# 阶段 53-9（C1/C1′ EMP）：玩家 EMP 枪 + 无武器链式靶子。
				# 判据：打满写 null；没碰原样恢复；打核心永久自废；期间被对接不写回。
				_install_on_player(DemoDefs.emp_gun(), Vector2(46.0, 0.0))
				var chain := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, -60.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.spar_weight(), "xform": Transform2D(0.0, Vector2(0.0, -30.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.spar_weight(), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.spar_weight(), "xform": Transform2D(0.0, Vector2(0.0, 30.0)), "faction": Types.Faction.HOSTILE},
				])
				chain.position = Vector2(320.0, 0.0)
				chain.controller_module = chain.modules[0]
				for i in range(chain.modules.size() - 1):
					bake.link(chain.modules[i], chain.modules[i + 1])
				assemblies.append(chain)
				_hint = "EMP 枪打满某块配重→该块去父（无写入者）、下游仍挂它→回落恢复；贴住这块按 F→游离树立即归你（无需捕获模块）→连打 K 夺上游；打满核心→核心自废、整车无主按 F 捡走"
			elif STAGE53_VARIANT == 4:
				# 阶段 53-4（D2′ Scope 信道·电子战）：玩家黑客模块 + 有核敌车（无线—装甲—核心）。
				# 只能先夺被配对的无线模块，夺一格 Scope 才前进一格；断配对 → 攻击 fail、Scope 清空。
				_install_on_player(DemoDefs.hack_unit(), Vector2(20.0, -40.0))
				var chain4 := bake.spawn_component([
					{"def": DemoDefs.wireless(2), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(80.0, 0.0)), "faction": Types.Faction.HOSTILE},
				])
				chain4.position = Vector2(220.0, 0.0)
				chain4.controller_module = chain4.modules[2]
				for i in range(chain4.modules.size() - 1):
					bake.link(chain4.modules[i], chain4.modules[i + 1])
				assemblies.append(chain4)
				_hint = "靠近敌车按 U 入侵 · 只能右键选最左的无线模块（核心/装甲被拒）· 连打 K 夺无线 → scope 前进到装甲 → 再夺 → 到核心；中途按 U 断链 → 攻击失败、scope 清空"
			elif STAGE53_VARIANT == 10:
				# 阶段 53-10（D12 攻方失效）：敌方黑客自己入侵你（开始读条），
				# 用 EMP 枪打满它的黑客模块 → 攻方失效 → 对抗中断、进度清零、锁释放。
				_install_on_player(DemoDefs.emp_gun(), Vector2(46.0, 0.0))
				var foe10 := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.wireless(2), "xform": Transform2D(0.0, Vector2(0.0, -30.0)), "faction": Types.Faction.HOSTILE},
				])
				foe10.position = Vector2(200.0, 0.0)
				foe10.controller_module = foe10.modules[0]
				bake.link(foe10.modules[0], foe10.modules[1])
				bake.link(foe10.modules[0], foe10.modules[2])
				assemblies.append(foe10)
				_hint = "敌车会自己入侵你（右下读条开始）· 用 EMP 枪打满它的黑客模块 → 对抗当场中断、读条清零"
			elif STAGE53_VARIANT == 11:
				# 阶段 53-11（D12 守方反推满）：敌方入侵你，你连打 K 反推（打退）后，
				# 被守模块获得 k 秒锁：锁期间敌 AI 不再盯这块、已在打的自动取消。
				_install_on_player(DemoDefs.hack_unit(), Vector2(20.0, -40.0))
				var foe11 := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.wireless(2), "xform": Transform2D(0.0, Vector2(0.0, -30.0)), "faction": Types.Faction.HOSTILE},
				])
				foe11.position = Vector2(200.0, 0.0)
				foe11.controller_module = foe11.modules[0]
				bake.link(foe11.modules[0], foe11.modules[1])
				bake.link(foe11.modules[0], foe11.modules[2])
				assemblies.append(foe11)
				_hint = "敌车自己入侵你 · 条子画在它要夺的那块上 · 连打 K 反推到回满（= 守住）· 提示『X 获得 3 秒锁』· 锁期间敌 AI 不再盯那块"
			elif STAGE53_VARIANT == 12:
				# 阶段 53-12（D6 攻根）：一路夺到树根（核心），攻根成功后核心自废 → 整车控制被阻断；
				# 不自动归我，要重新贴上去按 F 普通对接才吃下。
				# 起手点照 D2 走：无线 → 装甲 → 核心（不能跳格，所以核心是第三个才可选）。
				_install_on_player(DemoDefs.hack_unit(), Vector2(20.0, -40.0))
				var chain12 := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.wireless(2), "xform": Transform2D(0.0, Vector2(80.0, 0.0)), "faction": Types.Faction.HOSTILE},
				])
				chain12.position = Vector2(240.0, 0.0)
				chain12.controller_module = chain12.modules[0]
				for i in range(chain12.modules.size() - 1):
					bake.link(chain12.modules[i], chain12.modules[i + 1])
				assemblies.append(chain12)
				_hint = "靠近敌车按 U 建链 · 只能从最右的无线开始夺（核心在最左，一开始点它会被拒）· 连打 K：无线 → 装甲 → 核心（攻根）· 攻根后核心自废、整车停摆且不归我 · 再贴上去按 F 整块捡走"
			elif STAGE53_VARIANT == 13:
				# 阶段 53-13（D8/D11.3 断链回原主）：无线入侵夺下末端无线模块，
				# 再按 U 断链 → 指针按物理邻接溯回原树（不永久归属）；重新建链要再夺一次。
				_install_on_player(DemoDefs.hack_unit(), Vector2(20.0, -40.0))
				var chain13 := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, -60.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(0.0, -30.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.weapon_cannon(), "xform": Transform2D(0.0, Vector2(0.0, 30.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.wireless(2), "xform": Transform2D(0.0, Vector2(0.0, 60.0)), "faction": Types.Faction.HOSTILE},
				])
				chain13.position = Vector2(300.0, 0.0)
				chain13.controller_module = chain13.modules[0]
				for i in range(chain13.modules.size() - 1):
					bake.link(chain13.modules[i], chain13.modules[i + 1])
				assemblies.append(chain13)
				_hint = "靠近敌车按 U 建链 · 右键末端无线模块（最下那块）· 连打 K 拿下 → 标签变『受控』· 再按 U 断链 → 标签回『敌方』（指针回原主）· 重新建链要再夺一次"
			elif STAGE53_VARIANT == 14:
				# 阶段 53-14（B3/D2′ 跳板）：母舰（有核）正常配对遥控无人机（无核）。
				# 玩家强制入侵无人机 → 夺下它 → 经它的正常配对打母舰无线模块；
				# 母舰断配对 → 攻击 fail、Scope 清空。
				_install_on_player(DemoDefs.hack_unit(), Vector2(20.0, -40.0))
				var mother := bake.spawn_component([
					{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.HOSTILE},
					{"def": DemoDefs.wireless(2), "xform": Transform2D(0.0, Vector2(0.0, -28.0)), "faction": Types.Faction.HOSTILE},
				])
				mother.position = Vector2(360.0, 0.0)
				mother.controller_module = mother.modules[0]
				bake.link(mother.modules[0], mother.modules[1])
				bake.link(mother.modules[0], mother.modules[2])
				assemblies.append(mother)
				var drone := bake.spawn_component([
					{"def": DemoDefs.wireless(2), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
					{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(36.0, 0.0)), "faction": Types.Faction.NEUTRAL},
				])
				drone.position = Vector2(200.0, 0.0)
				bake.link(drone.modules[0], drone.modules[1])
				assemblies.append(drone)
				mother.pair_wireless(drone.wireless_module())
				_hint = "按 U 强制入侵无人机（它在被母舰遥控）· 连打 K 夺下它的无线 → scope 前进到母舰无线 → 右键母舰无线 + 连打 K 经跳板打下 · 中途对无人机按 U 断配对 → 攻击失败"
			else:
				# 阶段 53-1（B1 普通对接 + 单树约束）：只把"接触的那一块"接进来。
				# 右边那块没被碰到的游离件不该跟着走——它连"顺带"都不该发生。
				_spawn_free_pair(Vector2(210.0, -150.0))
				var lone := bake.spawn_component([
					{"def": DemoDefs.armor_plate(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
				])
				lone.position = Vector2(170.0, 160.0)
				assemblies.append(lone)
				_hint = "F 对接左上那块双模块 · 右下单独那块不该被带走（没被接触）· 悬停看标签、面板看模块数"
		54:
			# 阶段 54（支撑关系 · 悬浮甲板）：甲板的地板是"可通行模块"——不生成碰撞形状，
			# 所以车能压上去；三面墙照常挡人，下方留口当入口。
			# 判据：轮式/履带/步行的推力会蹬得甲板反向滑；悬浮完全不影响甲板。
			# 关掉碰撞伤害，否则撞墙会把测试车打瘫，看不到力学行为。
			AssemblyBody.collision_damage_enabled = false
			# 装一把枪：静止开火，后坐力会把车往后推；车相对甲板滑动，
			# 摩擦把这份动量传给甲板——这就是"外力经摩擦传给平台"的验证入口。
			# 模块一律挂在**正前方**（屏幕右侧）沿 +X 排成一串：
			# 挂在侧面会让整车质心偏到一侧，转向和蹬地的左右对称性都看不准。
			var gun54 = _install_on_player(DemoDefs.weapon_cannon(), Vector2(44.0, 0.0))
			if gun54 != null:
				# 标准弹单发冲量只有 0.008 × 950 ≈ 7.6，甲板（2.0）每发只涨 3.8 px/s，
				# 肉眼追不上。这里把弹重 ×3.75、射速 ×3，只为看清"后坐力 → 摩擦 → 甲板"这条链路。
				# 只改这一把枪实例的弹种：bullet() 的全局缓存不受影响，其它场景照旧。
				var w54: Abilities.Weapon = gun54.def.abilities[0]
				var heavy54 := DemoDefs.bullet()
				heavy54.mass = 0.03
				w54.bullet_def = heavy54
				w54.cooldown = 0.05
			var deck := bake.spawn_component([
				{"def": DemoDefs.deck_floor(300.0, 300.0, true), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
				# 54-R（临时试验）：撤掉甲板右侧那堵墙，让平台能自己塞进玩家脚下。
				# 原来这里有一块 deck_wall(24, 300) @ (150, 0)，会先把车顶开。
				{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(0.0, 170.0)), "faction": Types.Faction.NEUTRAL},
			])
			deck.position = Vector2(420.0, 0.0)
			# 甲板是"地板"：按层级表压在载具下面（不能用负 z，会掉到地面底下）
			DrawLayers.apply(deck, DrawLayers.HULL)
			# 甲板初始位置框：开阔地上唯一的静止参照（场地参照墙已去掉）
			_deck_ghost = Rect2(270.0, -150.0, 300.0, 300.0)
			for i in range(1, deck.modules.size()):
				bake.link(deck.modules[0], deck.modules[i])
			# 玩家的指挥模块：把它**跨刚体**直接指定为平台 target 的来源。
			# 无线模块只负责建立物理链路（配对边让 connected_by 跨刚体），
			# 坐标本身不需要经过 tx/rx 信号槽。
			# 合并会释放临时刚体，_install_on_player 返回的模块引用随之失效；
			# 必须回到 player_assembly.modules 里取**合并后**的活对象。
			_install_on_player(DemoDefs.command_module(), Vector2(72.0, 0.0))
			var cmd = null
			for m in player_assembly.modules:
				if m.def.id == &"core:cmd1_command":
					cmd = m
					break
			if cmd == null:
				push_warning("阶段 54：指挥模块没合并进玩家车，平台拿不到目标点")
			# 平台自航接线：目标 ← 玩家指挥模块（跨刚体）、转向/油门 ← 自己的 Goto。
			var floor_m = deck.modules[0]
			if cmd != null:
				deck.set_signal_override(floor_m, &"target", cmd, &"aim_point")
			deck.set_signal_override(floor_m, &"turn", floor_m, &"steer")
			deck.set_signal_override(floor_m, &"drive", floor_m, &"throttle")
			assemblies.append(deck)
			_hint = "① U 配对平台 → 右键点地指挥它开过去（看车会不会被一起带走） · ② 履带加速可把甲板蹬得反向滑 · ③ 静止只开火 → 后坐力顶得甲板后退 · ④ 按 4 换悬浮 → 甲板纹丝不动"
		55:
			# 内容层：阶段 55 已迁到 `content/stages/stage55.gd`，见 `_apply_test_stage` 顶部的分派。
			pass
		_:
			pass
	# 每个阶段都补一把枪：射击是通用手段，不该因为换场景就缺席
	if TEST_STAGE < 8:
		_spawn_gun(Vector2(-160.0, 0.0))


## 测试便利：把模块直接装到玩家身上。
## 合并会自己做边对齐，所以只要把散件放在车身附近，它会自己贴上去。
## 返回装好的模块对象（装不上返回 null），由调用方再接线。
func _install_on_player(def: ModuleDef, offset: Vector2):
	var asm := bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.PLAYER,
	}])
	asm.global_position = player_assembly.global_position + offset
	var m = asm.modules[0]
	assemblies.append(asm)
	if not bake.merge(player_assembly, asm):
		return null
	return m


## 阶段 8 的套装：瞄准 + r1 雷达 + r2 雷达 + 机炮，装好并接好线。
## 默认接的是 r2（带提前量），要对比就在面板把 s1_aim·aim 改接 r1。
func _install_stage8_kit() -> void:
	# 火控只装带提前量的雷达（原始雷达封存，不再进场），装在车尾
	var radar = _install_on_player(DemoDefs.radar_lead(), Vector2(-62.0, 0.0))
	var hull = player_assembly.controller_module
	if hull == null:
		return
	# 鼠标瞄准已整合进核心：核把自己的 steer 输出接回自己的 turn 输入
	player_assembly.set_signal_override(hull, &"turn", hull, &"steer")
	if radar != null:
		player_assembly.set_signal_override(hull, &"aim", radar, &"aim_point")
	# 雷达的 muzzle 插座故意留空：没接之前按默认 950 解算，
	# 玩家自己把枪对接上来、再接上这根线，提前量才会按那把枪的真实弹速算
	_hint = "F 对接车前的枪（快 1500 / 慢 950）→ 面板把 雷达·muzzle 接到 枪·muzzle_speed → 右键锁靶"


## 阶段 9 的套装：给玩家一把机炮，并把转向交给鼠标。
## 机甲只有 Q/E 转向、steer_gain 0.18（约 78°/s、转 90° 要 1.2s），
## 要追着 35°/s 环绕、只有 36px 的红色脚本模块打，手感太沉。这里做两件事：
## 1. 核心的 `turn` 接回自己的 `steer` 输出 —— 鼠标瞄准接管转向（与阶段 8 同一套接线）；
## 2. 转向增益提到 0.30（约 187°/s、90° 约 0.85s）。
## 只改这台车的 def，型号默认的 0.18 手感不动。
func _install_stage9_kit() -> void:
	_install_on_player(DemoDefs.weapon_cannon(), Vector2(0.0, -52.0))
	var hull = player_assembly.controller_module
	if hull == null:
		return
	hull.def.steer_gain = 0.30
	player_assembly.set_signal_override(hull, &"turn", hull, &"steer")


## 场上放一把没主的枪：单模块、无核，玩家开过去按 F 就能并进车体
func _spawn_loose_gun(pos: Vector2, fast: bool) -> void:
	var def: ModuleDef = DemoDefs.weapon_cannon_fast() if fast else DemoDefs.weapon_cannon()
	var asm := bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.PLAYER,
	}])
	if asm == null:
		return
	asm.position = pos
	assemblies.append(asm)


## 阶段 10 的浮动件：一个已连好（车头左前）+ 一个散放（按 U 手动连）。
## 链路本身走无线模块的 peer，浮动件不再靠"一根指针"挂到玩家身上。
func _install_stage10_floater() -> void:
	if not is_instance_valid(player_assembly):
		return
	# 玩家先装一块无线模块，配对才能成立（发起方必须有活跃核心）。
	# 信号不再走无线中转：浮动件生成时直接把来源指向玩家的核心（见 _spawn_floater）。
	_install_on_player(DemoDefs.wireless(), Vector2(0.0, -56.0))
	var base: Vector2 = player_assembly.global_position
	var linked = _spawn_floater(base + Vector2(70.0, -70.0), -35.0, 0.0, "P-1 浮动件（已连）")
	if linked != null:
		player_assembly.pair_wireless(linked.wireless_module())
	_spawn_floater(base + Vector2(-70.0, 90.0), 140.0, 90.0, "P-2 浮动件（U 连接）")
	_hint = "U 连接 / 断开最近的浮动件"


## 场上放一块无核浮动件。它不并入玩家——无线链路只是控制权，不是拓扑。
## 伺服的目标位姿**直接绑定玩家的核心**（跨刚体），不再经过无线信号槽。
## 「载荷模块 + 无线模块」这一类双模块刚体的标准装配：找到载荷（按 id）并返回。
## 物理邻接（links）现在由 spawn_component 按几何自动建（"构建即对接"），
## 这里只负责取载荷、必要时补一次显式边（幂等，重复调用无害）。
func _link_body_payload(asm, payload_id: StringName):
	var payload = null
	var wl = null
	for m in asm.modules:
		if m.def.id == payload_id:
			payload = m
		elif m.def.bank_size > 0 and wl == null:
			wl = m
	if payload != null and wl != null:
		bake.link(payload, wl)
	return payload


func _spawn_floater(pos: Vector2, bearing_deg: float, spin_deg: float, text: String, orbit_rate := 0.0):
	var asm := bake.spawn_component([
		{"def": DemoDefs.floater(bearing_deg, spin_deg, 14.0, orbit_rate), "xform": Transform2D.IDENTITY, "faction": Types.Faction.PLAYER},
		{"def": DemoDefs.wireless(2), "xform": Transform2D.IDENTITY, "faction": Types.Faction.PLAYER},
	])
	asm.global_position = pos
	if is_instance_valid(player_assembly):
		asm.rotation = player_assembly.rotation + deg_to_rad(spin_deg)
	var box = _link_body_payload(asm, &"core:p1_floater")
	# 目标位姿直接取自玩家核心（跨刚体绑定）。无线模块只负责让链路成立，不中转信号。
	var host_core = null
	if is_instance_valid(player_assembly):
		host_core = player_assembly.controller_module
	if box != null and host_core != null:
		asm.set_signal_override(box, &"pos", host_core, &"pos")
		asm.set_signal_override(box, &"fwd", host_core, &"fwd")
	var tag := Label.new()
	tag.text = text
	tag.position = Vector2(-34.0, -34.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)
	return asm


## 阶段 11 套装：雷达 + 无线模块，进场就装好并接好线。
## 接线：核心·aim ← 雷达·aim_point（鼠标 → 雷达）、核心·turn ← 核心·steer（自带鼠标瞄准）、
## 僚机·aim ← 雷达·aim_point（跨刚体直连，把同一个瞄准点送给僚机）。
func _install_stage11_kit() -> void:
	var radar = _install_on_player(DemoDefs.radar_lead(), Vector2(-62.0, 0.0))
	# 无线模块只用来建立配对链路，不再承担信号中转
	_install_on_player(DemoDefs.wireless(), Vector2(0.0, -56.0))
	var hull = player_assembly.controller_module
	if hull == null:
		return
	player_assembly.set_signal_override(hull, &"turn", hull, &"steer")
	if radar != null:
		player_assembly.set_signal_override(hull, &"aim", radar, &"aim_point")
	# 僚机是另一个刚体：它生成时把 aim 的来源直接指到这块雷达
	_stage_radar = radar
	_hint = "U 配对僚机 → 僚机舵量跟随鼠标；再按 U 断开 → 僚机失速"


## 无核僚机：机身 + 无线模块。它不并入玩家，只通过一条配对链路受控。
func _spawn_wingman(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.wingman_hull(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.wireless(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
	])
	asm.global_position = pos
	var hull = _link_body_payload(asm, &"core:wg1_hull")
	if hull != null:
		# 僚机自己的三条线：瞄准 ← 玩家车上的雷达（跨刚体）、转向 ← 自己的瞄准、油门 ← 自己的脚本
		if is_instance_valid(_stage_radar):
			asm.set_signal_override(hull, &"aim", _stage_radar, &"aim_point")
		asm.set_signal_override(hull, &"turn", hull, &"steer")
		asm.set_signal_override(hull, &"drive", hull, &"throttle")
	var tag := Label.new()
	tag.text = "WG-1 僚机（U 配对）"
	tag.position = Vector2(-30.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 12 套装：雷达 + 无线模块 + 指挥模块，进场就装好并接好线。
## 接线：核心·aim ← 雷达·aim_point、核心·turn ← 核心·steer（鼠标瞄准照旧）、
## 僚机·target ← 指挥·aim_point（跨刚体直连，右键点地的坐标直接给僚机）。
func _install_stage12_kit() -> void:
	var radar = _install_on_player(DemoDefs.radar_lead(), Vector2(-62.0, 0.0))
	# 无线模块只用来建立配对链路，不再承担信号中转
	_install_on_player(DemoDefs.wireless(), Vector2(0.0, -56.0))
	var cmd = _install_on_player(DemoDefs.command_module(), Vector2(0.0, 56.0))
	var hull = player_assembly.controller_module
	if hull == null:
		return
	player_assembly.set_signal_override(hull, &"turn", hull, &"steer")
	if radar != null:
		player_assembly.set_signal_override(hull, &"aim", radar, &"aim_point")
	# 僚机的目标点直接来自这块指挥模块（跨刚体）
	_stage_cmd = cmd
	_hint = "U 配对僚机 → 右键点地指挥；右键点敌人仍是雷达锁定"


## W2 僚机：机身（Goto）+ 无线模块。无核，必须靠配对链路才受控。
func _spawn_wingman_nav(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.wingman_nav_hull(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.wireless(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
	])
	asm.global_position = pos
	var hull = _link_body_payload(asm, &"core:wg2_nav")
	if hull != null:
		# 目标点来自玩家车上的指挥模块（跨刚体），不再经过无线信号槽
		if is_instance_valid(_stage_cmd):
			asm.set_signal_override(hull, &"target", _stage_cmd, &"aim_point")
		asm.set_signal_override(hull, &"turn", hull, &"steer")
		asm.set_signal_override(hull, &"drive", hull, &"throttle")
	var tag := Label.new()
	tag.text = "WG-2 僚机（右键指挥）"
	tag.position = Vector2(-30.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 13 套装：只要玩家车上有无线模块（配对用），回显件就能直接读核心的 pos/fwd。
## 核心本身在 _spawn_player 里用"已解锁位姿上报"的版本生成。
func _install_stage13_kit() -> void:
	# 阶段 ≥14 的玩家车已经带一块内置无线（烘焙在车体中心），这里只在没有时才另装一块
	if player_assembly.wireless_module() == null:
		_install_on_player(DemoDefs.wireless(), Vector2(0.0, -56.0))
	if player_assembly.controller_module == null:
		return
	_hint = "U 配对姿态回显件 → 十字与朝向线跟随你的车位姿（链路 620）"


## W3 位姿回显件：无核、无动力，只收 pos/fwd。
## 回显层 PoseEcho 按收到的坐标画十字与朝向线，验证"位姿真的过了信号"。
func _spawn_pose_marker(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.pose_receiver(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.PLAYER},
		{"def": DemoDefs.wireless(2), "xform": Transform2D.IDENTITY, "faction": Types.Faction.PLAYER},
	])
	asm.global_position = pos
	var recv = _link_body_payload(asm, &"core:pose_rx")
	# 直接读玩家核心的位姿输出（跨刚体）。无线模块只负责让这条链路成立。
	var core = null
	if is_instance_valid(player_assembly):
		core = player_assembly.controller_module
	if recv != null and core != null:
		asm.set_signal_override(recv, &"pos", core, &"pos")
		asm.set_signal_override(recv, &"fwd", core, &"fwd")
	var echo := PoseEcho.new()
	echo.host = asm
	echo.recv = recv
	echo.z_index = 5
	add_child(echo)
	var tag := Label.new()
	tag.text = "POSE-1 位姿回显（U 配对）"
	tag.position = Vector2(-34.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 14 套装：玩家装 2 槽无线，把核心 pos/fwd 送出去。
## 浮动件由 _spawn_servo_floater 生成，进门就自动配对，省去手动 U。
func _install_stage14_kit() -> void:
	# 无线已随车体内置；浮动件的位姿来源在 _spawn_floater 里直接指向核心，这里只管鼠标瞄准
	var core = player_assembly.controller_module
	if core == null or player_assembly.wireless_module() == null:
		return
	# 鼠标瞄准：核心的 steer 输出接回自己的 turn 输入，指哪转哪
	player_assembly.set_signal_override(core, &"turn", core, &"steer")
	_hint = "已自动配对：浮动件贴住宿主左前方；撞歪/急转后应自己拉回（验收 静止 1px / 急转 3px）"


## W4 浮动件：伺服的目标位姿来自玩家核心（跨刚体直绑），生成后立即配对。
func _spawn_servo_floater(pos: Vector2, bearing_deg: float, spin_deg: float, orbit_rate := 0.0) -> void:
	var asm = _spawn_floater(pos, bearing_deg, spin_deg, "FL-1 浮动件（信号伺服）", orbit_rate)
	if asm == null or not is_instance_valid(player_assembly):
		return
	player_assembly.pair_wireless(asm.wireless_module())


## 场景 16：生成左右两块悬浮盾。
## 它们不并入玩家（独立刚体，质量与质心都不共享），只是由伺服挂靠在宿主旁边；
## 伺服直接拿宿主引用算目标位姿——正式版应改走 pos/fwd 链路，原型先省掉配对。
func _spawn_shields() -> void:
	_shield_asms.clear()
	_shield_rails.clear()
	if not is_instance_valid(player_assembly):
		return
	for side in [-1.0, 1.0]:
		var def := DemoDefs.shield(side)
		var asm := bake.spawn_component([{
			"def": def,
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.PLAYER,
		}])
		var rail = null
		for m in asm.modules:
			for a in m.def.abilities:
				if a is Abilities.ShieldRail:
					rail = a
		if rail == null:
			continue
		rail.host = player_assembly
		rail.slide = 0.0
		rail.slide_target = 0.0
		asm.global_position = player_assembly.global_transform * rail.open_offset
		asm.rotation = player_assembly.rotation + deg_to_rad(rail.tilt_deg)
		_shield_asms.append(asm)
		_shield_rails.append(rail)
		assemblies.append(asm)
		# 自己身上的盾不跟自己的车体碰撞：盾是挂在滑轨上的部件，
		# 一旦车体因为对接变长/变宽伸进盾里，解算器会把"重叠"当成穿透，
		# 给整车一个巨大的分离冲量（现象：对接后被甩飞并解体）。
		asm.add_collision_exception_with(player_assembly)
	# 两块盾合拢时尖端会互相重叠 4px（防正中一条缝漏弹），
	# 所以它们之间必须免碰撞，否则伺服会被自己的几何顶开、尖顶一直抖。
	if _shield_asms.size() == 2:
		_shield_asms[0].add_collision_exception_with(_shield_asms[1])
		_shield_asms[1].add_collision_exception_with(_shield_asms[0])


## 场景 23：铰接臂。独立刚体（单模块、无核、无推进器），由挂在自己身上的
## HingeArm 按"宿主位姿 + 铰链角"驱动——和盾同一套机制，只是目标从直线换成圆弧。
## 初始位姿必须直接摆到伺服的目标上，否则开场会自己"飞过去"。
func _spawn_hinge_arm() -> void:
	_hinge_arm = null
	_hinge = null
	_arm_open = false
	if not is_instance_valid(player_assembly):
		return
	var asm := bake.spawn_component([{
		"def": DemoDefs.hinge_arm(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.PLAYER,
	}])
	var arm = null
	for m in asm.modules:
		for a in m.def.abilities:
			if a is Abilities.HingeArm:
				arm = a
	if arm == null:
		return
	arm.host = player_assembly
	arm.angle_deg = 0.0
	arm.angle_target = 0.0
	asm.global_position = player_assembly.global_transform * (arm.mount + Vector2(arm.reach, 0.0))
	asm.rotation = player_assembly.rotation
	# 臂与宿主免碰撞：铰链就在车头外侧，摆臂时伺服有几十毫秒的滞后，
	# 那一瞬间臂根会扫进车体，不豁免就变成"自己的车把自己的臂磨掉"（探针实测两边都在掉血）。
	# 只豁免宿主；子弹照常打得到臂。
	asm.add_collision_exception_with(player_assembly)
	_hinge_arm = asm
	_hinge = arm
	assemblies.append(asm)


## 场景 24：多段链。复用同一个 HingeArm——链式语义不靠新类，靠"**宿主是上一段**"：
## 第 1 段的宿主是车，第 2 段的宿主是第 1 段，于是每段的基准方向自动变成上一段当前朝向，
## 角度逐段累加（各扭 60° → 总弯 120°）。整条链因此是"一串各自独立、各自跟上一段"的刚体，
## 和阶段 23 的单段完全同一套物理，只是接力了两次。
##
## 两个必须做的手工活：
## 1. **初始位姿要直接摆到目标上**，否则开场整条链会自己"飞"过去；
## 2. **相邻段免碰撞**：铰链就在上一段末端，伺服滞后时两段会互啃，不豁免就是自己磨自己。
func _spawn_chain_arm(count: int) -> void:
	_chain.clear()
	_chain_curled = false
	if not is_instance_valid(player_assembly):
		return
	var prev = player_assembly
	var mount := Vector2(34.0, 0.0)
	for i in count:
		var asm := bake.spawn_component([{
			"def": DemoDefs.hinge_arm(),
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.PLAYER,
		}])
		var hinge = null
		for m in asm.modules:
			for a in m.def.abilities:
				if a is Abilities.HingeArm:
					hinge = a
		if hinge == null:
			return
		hinge.host = prev
		hinge.mount = mount
		hinge.angle_deg = 0.0
		hinge.angle_target = 0.0
		asm.global_position = prev.global_transform * (mount + Vector2(hinge.reach, 0.0))
		asm.rotation = prev.global_rotation
		# 越靠外的段颜色越深，肉眼能分清是哪一段在动
		asm.modules[0].def.color = Color(0.92 - 0.16 * float(i), 0.78 - 0.14 * float(i), 0.35)
		asm.add_collision_exception_with(player_assembly)
		if prev != player_assembly:
			asm.add_collision_exception_with(prev)
		_chain.append({"asm": asm, "hinge": hinge})
		# 必须进主循环的 assemblies：step_physics 只遍历这个表，漏了就整条链"不 tick"，
		# 角度永远停在 0、误差永远是 INF（探针实测踩过）。
		assemblies.append(asm)
		prev = asm
		# 下一段的挂点 = 本段的远端（本段质心在挂点前方 reach 处，半长 38）
		mount = Vector2(38.0, 0.0)


## 场景 24：V 在两档之间卷/展。第 1 段保持 0°（贴着车头），第 2、3 段各扭 60°，
## 于是整条链在"一条直线"和"卷成 120° 的钩子"之间来回。
func _toggle_chain() -> void:
	if _chain.is_empty():
		_hint = "没有多段链"
		return
	_chain_curled = not _chain_curled
	var target := 60.0 if _chain_curled else 0.0
	for i in _chain.size():
		var hinge = _chain[i]["hinge"]
		# 第 1 段不扭：贴着车头当根，卷的只有外面两段
		hinge.angle_target = 0.0 if i == 0 else target
	_hint = "多段链 → %s" % ("卷起" if _chain_curled else "展开")


## 场景 23：V 在两档之间摆臂。只改目标角，摆多快由 HingeArm.rate_deg 决定——
## 玩家下的是"指令"，不是"位置"，中间那段圆弧由伺服走出来。
func _toggle_arm() -> void:
	if _hinge == null or not is_instance_valid(_hinge):
		_hint = "没有铰接臂"
		return
	_arm_open = not _arm_open
	_hinge.angle_target = 75.0 if _arm_open else 0.0
	_hint = "铰接臂 → %.0f°" % _hinge.angle_target


## 场景 16：三台敌方悬浮炮台，围在出生点周围。
## 它们不移动，只慢慢转向并朝玩家开火；打掉核心（单模块就是整台）即失效。
func _spawn_enemies() -> void:
	if not is_instance_valid(player_assembly):
		return
	var spots := [
		Vector2(-520.0, 0.0),
		Vector2(300.0, -430.0),
		Vector2(300.0, 430.0),
	]
	for p in spots:
		var asm := bake.spawn_component([{
			"def": DemoDefs.enemy_turret(),
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.HOSTILE,
		}])
		asm.position = p
		# 出生就朝向玩家：省掉开场原地转半圈
		asm.rotation = (player_assembly.global_position - p).angle()
		asm.controller_module = asm.modules[0]
		# 原型直接塞玩家引用；正式版应改成雷达锁定 + 链路
		for a in asm.modules[0].def.abilities:
			if a is Abilities.TurretAI:
				a.target = player_assembly
		assemblies.append(asm)


## 场景 17：三段错位掩体 + 三台哨戒炮台 + 右侧撤离点。
## 炮台只靠雷达（330px + 视线）看人：躲在墙后或距离外不会被发现；
## 开火会打上噪声时间戳，2 秒内即使隔墙也会被锁。
func _spawn_stealth_field() -> void:
	_stealth_sentries.clear()
	_stealth_exit = Vector2(980.0, 0.0)
	_stealth_done = false
	_stealth_exposed = 0.0
	# 掩体：上下两条长墙 + 中间竖墙，留出可以绕的缝隙
	_add_stealth_walls()
	var spots := [
		Vector2(420.0, -320.0),
		Vector2(660.0, 330.0),
		Vector2(940.0, -300.0),
	]
	for p in spots:
		var asm := bake.spawn_component([{
			"def": DemoDefs.enemy_sentry(),
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.HOSTILE,
		}])
		asm.position = p
		asm.rotation = (Vector2.ZERO - p).angle()
		asm.controller_module = asm.modules[0]
		_stealth_sentries.append(asm)
		assemblies.append(asm)


## 场景 18：同一张掩体图，换成三台 ±60° 的守望者。
## 前两台固定朝向 +X（背面对着玩家来的方向），第三台 12°/s 缓慢巡逻。
func _spawn_watcher_field() -> void:
	_stealth_sentries.clear()
	_stealth_exit = Vector2(980.0, 0.0)
	_stealth_done = false
	_stealth_exposed = 0.0
	_add_stealth_walls()
	var spots := [
		[Vector2(420.0, -320.0), 0.0, 0.0],
		[Vector2(660.0, 330.0), 0.0, 0.0],
		[Vector2(940.0, -300.0), 0.0, 12.0],
	]
	for s in spots:
		var asm := bake.spawn_component([{
			"def": DemoDefs.enemy_watcher(),
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.HOSTILE,
		}])
		asm.position = s[0]
		asm.rotation = s[1]
		asm.controller_module = asm.modules[0]
		for ab in asm.modules[0].def.abilities:
			if ab is Abilities.TurretAI:
				ab.patrol_speed_deg = s[2]
		_stealth_sentries.append(asm)
		assemblies.append(asm)


## 两个潜行场景共用的掩体布局。
func _add_stealth_walls() -> void:
	_add_wall(Vector2(280.0, -190.0), Vector2(360.0, 56.0))
	_add_wall(Vector2(280.0, 190.0), Vector2(360.0, 56.0))
	_add_wall(Vector2(560.0, 0.0), Vector2(56.0, 280.0))
	_add_wall(Vector2(800.0, -190.0), Vector2(300.0, 56.0))
	_add_wall(Vector2(800.0, 190.0), Vector2(300.0, 56.0))


## 内容层：概念示例关。场地、敌人、目标、撤离判定都在 levels/dock_demo.gd 里，
## 这里只把它挂成子节点并交给它 host 引用；不往这个文件里塞关卡内容。
func _spawn_demo_level() -> void:
	_demo = DockDemoScript.new()
	add_child(_demo)
	_demo.setup(self)


## 场景 19：两套射击平面的对照场。
## 地面靶两个（ARTIFACT 层），空中靶两个（AIR 层）；A-2 躲在墙后：
## 墙只挡地面弹，对空弹直接飞过去。空中靶之间不会和地面靶/墙互相碰撞。
func _spawn_air_test_field() -> void:
	_plane_targets.clear()
	_add_wall(Vector2(620.0, 0.0), Vector2(40.0, 360.0))
	_plane_targets.append({"asm": _spawn_ground_target(Vector2(360.0, -150.0), "G-1 地面靶"), "name": "G-1"})
	_plane_targets.append({"asm": _spawn_ground_target(Vector2(540.0, 150.0), "G-2 地面靶"), "name": "G-2"})
	_plane_targets.append({"asm": _spawn_air_drone(Vector2(360.0, 140.0), "A-1 空中靶"), "name": "A-1"})
	_plane_targets.append({"asm": _spawn_air_drone(Vector2(820.0, 0.0), "A-2 空中靶（墙后）"), "name": "A-2"})


## 地面靶：有核但无推进，只作为"对地弹能打中"的对照。
func _spawn_ground_target(pos: Vector2, text: String):
	var asm := bake.spawn_component([{
		"def": DemoDefs.spar_core(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}])
	asm.position = pos
	asm.controller_module = asm.modules[0]
	_add_target_tag(asm, text)
	assemblies.append(asm)
	return asm


## 空中靶：AIR 层的单模块，悬停不动。只有对空模式的弹体才与它结算。
func _spawn_air_drone(pos: Vector2, text: String):
	var asm := bake.spawn_component([{
		"def": DemoDefs.air_drone(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}])
	asm.position = pos
	asm.controller_module = asm.modules[0]
	_add_target_tag(asm, text)
	assemblies.append(asm)
	return asm


func _add_target_tag(asm, text: String) -> void:
	var tag := Label.new()
	tag.text = text
	tag.position = Vector2(-34.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)


## 场景 20：两道正常墙 + 三个地面靶。
## 近墙贴脸（近边 x=100），把"近距高抛"与"贴墙平射自炸"都逼出来；
## 远墙在 x=500，用来验证红线停在**第一处**挡路的墙，而不是最后一道。
func _spawn_howitzer_field() -> void:
	_plane_targets.clear()
	_add_wall(Vector2(120.0, 0.0), Vector2(40.0, 260.0))
	_add_wall(Vector2(520.0, 60.0), Vector2(40.0, 260.0))
	_plane_targets.append({"asm": _spawn_ground_target(Vector2(330.0, 0.0), "T-1 近墙后"), "name": "T-1"})
	_plane_targets.append({"asm": _spawn_ground_target(Vector2(760.0, 60.0), "T-2 两道墙后"), "name": "T-2"})
	_plane_targets.append({"asm": _spawn_ground_target(Vector2(220.0, -260.0), "T-3 侧翼空地"), "name": "T-3"})


## 场景 21：一片矮障碍带 + 一处对照墙 + 一个靶子。
## 碎石带横跨整条车道，四档底盘都要从它上面过一遍；
## 正后方的靶子用来验证"矮障碍不挡子弹"，右边的正常墙用来做同高度的对照
## （外形差不多，但那一个是真墙：挡视线、挡子弹、挡所有移动）。
func _spawn_low_obstacle_field() -> void:
	_plane_targets.clear()
	_add_low_obstacle(Vector2(320.0, 0.0), Vector2(120.0, 420.0))
	_add_wall(Vector2(320.0, 330.0), Vector2(120.0, 90.0))
	_plane_targets.append({"asm": _spawn_ground_target(Vector2(700.0, 0.0), "靶（碎石后）"), "name": "靶"})


## 矮障碍：只挡轮式底盘的静态碰撞体，单独占一层。
## 不进 NATURE 层是刻意的——雷达的视线射线只查 NATURE，子弹掩码也只有 NATURE|ARTIFACT，
## 所以"不挡视线、不挡射击"是分层直接给出的结果，不需要在别处写例外。
func _add_low_obstacle(center: Vector2, size: Vector2) -> void:
	var body := StaticBody2D.new()
	body.position = center
	body.collision_layer = Types.LAYER_LOW_OBSTACLE
	body.collision_mask = 0
	DrawLayers.apply(body, DrawLayers.NATURE)
	var cs := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = size
	cs.shape = shape
	body.add_child(cs)
	var h := size * 0.5
	# 视觉：暗色碎石台 + 一圈内缩的亮边，和"实心高墙"区分开
	var base := Polygon2D.new()
	base.polygon = PackedVector2Array([
		Vector2(-h.x, -h.y), Vector2(h.x, -h.y), Vector2(h.x, h.y), Vector2(-h.x, h.y),
	])
	base.color = Color(0.30, 0.27, 0.21, 0.55)
	body.add_child(base)
	var rim := h - Vector2(14.0, 14.0)
	if rim.x > 0.0 and rim.y > 0.0:
		var inner := Polygon2D.new()
		inner.polygon = PackedVector2Array([
			Vector2(-rim.x, -rim.y), Vector2(rim.x, -rim.y),
			Vector2(rim.x, rim.y), Vector2(-rim.x, rim.y),
		])
		inner.color = Color(0.62, 0.54, 0.36, 0.30)
		body.add_child(inner)
	add_child(body)


## 场景 22：爆炸伤害按整机结算一次。
## 五块装甲板排成一条（同一个装配体）+ 下方一块单模块对照，两者都在同一发榴弹的爆炸半径内。
## 修好之后：长条只有离爆心最近的那一块掉血（受损 1/5），单模块掉同样多——
## 伤害取决于"这一发落在哪台车上"，不取决于那台车有几块。
func _spawn_blast_field() -> void:
	_plane_targets.clear()
	var specs: Array = []
	for i in 5:
		# 靶子定为"有核"：有活跃核心的装配体进不了对接候选，
		# 免得测试时顺手按 F 把长条拆走一块，分母就变了。
		var plate := DemoDefs.armor_plate()
		plate.is_core = true
		specs.append({
			"def": plate,
			"xform": Transform2D(0.0, Vector2(40.0 * float(i - 2), 0.0)),
			"faction": Types.Faction.HOSTILE,
		})
	var row := bake.spawn_component(specs)
	row.position = Vector2(300.0, -52.0)
	_add_target_tag(row, "M-5 五模块长条")
	assemblies.append(row)
	_plane_targets.append({"asm": row, "name": "M-5"})

	var lone := DemoDefs.armor_plate()
	lone.is_core = true
	var single := bake.spawn_component([{
		"def": lone,
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}])
	single.position = Vector2(300.0, 60.0)
	_add_target_tag(single, "S-1 单模块对照")
	assemblies.append(single)
	_plane_targets.append({"asm": single, "name": "S-1"})


## 52-5 的测试脚手架：给鼠标下那块模块灌满干扰条（等价于被一发 EMP 直击）。
## 这是**测试工具**，不进正式规则——正式内容里干扰条只由 emp_charge 弹体累加。
func _test_jam_hovered() -> void:
	if _hover_module == null or not is_instance_valid(_hover_module):
		_hint = "把鼠标悬到一块模块上再按 B"
		return
	var a = _hover_module.assembly
	if a == null or lifecycle == null:
		return
	lifecycle.jam(a, _hover_module, 1.0)
	_hint = "已打满 %s 的干扰条 · 看它下游模块的悬停标签" % String(_hover_module.def.id)


## 场景 22 的定点引爆：在长条正中放一发和榴弹同参数的爆炸。
## 玩家自己开炮时，弹着点会随车身与鼠标漂，还可能**直接砸在靶上**（撞击伤害 + 爆炸伤害两笔），
## 这一键给"线伤害模型"一个可重复、无干扰的检查：
## 每条射线从爆心射向一块模块，沿途被别的模块按装甲削掉剂量，末端那块吃剩下的。
func _test_blast() -> void:
	if TEST_STAGE != 22:
		return
	DamageNature.explosion(self, Vector2(300.0, -52.0), 130.0, 260.0, 0.18, lifecycle, false, 0.0)
	_hint = "定点引爆：M-5 中间那块吃满、左右两邻居吃残量、再远的被挡住；S-1 单独吃一条线"


## 开盾/合盾：只改伺服的目标进度，实际滑移由 ShieldRail 按 slide_rate 走完。
func _toggle_shields() -> void:
	_shields_closed = not _shields_closed
	for r in _shield_rails:
		r.slide_target = 1.0 if _shields_closed else 0.0
	_hint = "盾：%s（0.33 秒行程）" % ("合拢成尖顶" if _shields_closed else "张开护侧翼")


## 场景 16 的测试弹：从玩家右侧 520px 处朝当前质心打一发。
## 玩家转向即可改变入射角：正对时打尖顶，转过 30°/60° 后会打在斜面上。
func _test_shot() -> void:
	if not is_instance_valid(player_assembly):
		return
	var com: Vector2 = player_assembly.global_transform * player_assembly.center_of_mass
	var origin: Vector2 = player_assembly.global_position + Vector2(520.0, 0.0)
	var dir: Vector2 = (com - origin).normalized()
	combat.spawn_bullet(origin, dir, 1000.0, DemoDefs.test_slug(), Types.Faction.HOSTILE)
## 它是"无核单模块"装配体，所以天然在对接候选里。
func _spawn_gun(pos: Vector2) -> void:
	var asm := bake.spawn_component([{
		"def": DemoDefs.weapon_cannon(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	asm.position = pos
	var tag := Label.new()
	tag.text = "W-1 机炮（F 对接，按住左键开火）"
	tag.position = Vector2(-30.0, -46.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 6 的挂载态导弹：无核单模块，挂在车上就是一发弹药，G 解除即发射。
func _spawn_missile(pos: Vector2) -> void:
	var asm := bake.spawn_component([{
		"def": DemoDefs.missile(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	asm.position = pos
	var tag := Label.new()
	tag.text = "M-1 导弹（F 挂载 / G 发射）"
	tag.position = Vector2(-40.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 8 的火控雷达：和 r1 外观不同，面板里一眼能区分接的是哪一台。
func _spawn_lead_radar(pos: Vector2) -> void:
	var asm := bake.spawn_component([{
		"def": DemoDefs.radar_lead(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	asm.position = pos
	var tag := Label.new()
	tag.text = "R-2 雷达（带提前量）"
	tag.position = Vector2(-56.0, -44.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 8 的横穿靶：有核但没有任何推进，只给一个侧向初速，自己不会加速也不会转向。
## 已从测试场撤掉（妨碍视线，且往返靶已足够验证提前量），保留定义备查。
func _spawn_crosser(pos: Vector2) -> void:
	var asm := bake.spawn_component([{
		"def": DemoDefs.spar_core(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}])
	asm.position = pos
	asm.linear_velocity = Vector2(0.0, 170.0)
	var tag := Label.new()
	tag.text = "横穿靶（侧向 170）"
	tag.position = Vector2(-46.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 圆周巡逻型 UAV：脚本给固定油门 + 固定舵量，机身带前进组与一对纯转向喷口。
## 前进与转向复合 = 圆周运动；半径由"速度 ÷ 角速度"决定，不是写死的轨迹。
## 场上不给它加墙：它要能一直绕圈，而不是顶在墙上推。
func _spawn_shuttle(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.uav_shuttle(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE},
	])
	if asm == null:
		return
	asm.position = pos
	asm.controller_module = asm.modules[0]
	# 靶子自己的方波油门喂给自己的推力口：模块 → 自己的输入槽，不需要外部操作者
	asm.set_signal_override(asm.modules[0], &"lift", asm.modules[0], &"throttle")
	assemblies.append(asm)


## UAV：核心兼脚本模块 + 机身，两个模块烘焙成一块。
## 关键点是它**没有 Controller**：油门全部来自脚本模块的输出口，
## 通过一条显式接线的输入槽喂给机身喷口——没有自动配对，接线必须写在这里。
## 正前方放一道墙，用来验证"撞墙不绕路"：它会一直顶着墙推。
func _spawn_uav(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.uav_script(), "xform": Transform2D(0.0, Vector2(-38.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.uav_body(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE},
	])
	asm.position = pos
	bake.link(asm.modules[0], asm.modules[1])

	var script_mod = null
	var body_mod = null
	for m in asm.modules:
		if m.def.id == &"core:uav_script":
			script_mod = m
		elif m.def.id == &"core:uav_body":
			body_mod = m
	asm.controller_module = script_mod
	if script_mod != null and body_mod != null:
		asm.set_signal_override(body_mod, &"move_fwd", script_mod, &"throttle")
		# 舵量口也接上：杂兵的脚本给 0，行为上等价于没接，但面板上看得见"这路是谁在给"
		asm.set_signal_override(body_mod, &"turn", script_mod, &"steer")
	assemblies.append(asm)

	# 挡在航线上的一道短墙：撞上去不绕路是设定，不是缺陷
	_add_wall(pos + Vector2(280.0, 0.0), Vector2(60.0, 260.0))


## 阶段 9：环绕型 UAV。硬件与杂兵完全一样，只多两件事：
## 把舵量通道接上，并把"追谁"写进脚本模块的私有状态。
## 行为全在脚本能力里，装配体那一层不知道它在接近还是环绕。
func _spawn_orbit_uav(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.uav_script(), "xform": Transform2D(0.0, Vector2(-38.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.uav_body(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE},
	])
	asm.position = pos
	bake.link(asm.modules[0], asm.modules[1])
	var script_mod = null
	var body_mod = null
	for m in asm.modules:
		if m.def.id == &"core:uav_script":
			script_mod = m
		elif m.def.id == &"core:uav_body":
			body_mod = m
	asm.controller_module = script_mod
	if script_mod != null and body_mod != null:
		asm.set_signal_override(body_mod, &"move_fwd", script_mod, &"throttle")
		asm.set_signal_override(body_mod, &"turn", script_mod, &"steer")
		# 目标走模块私有状态：能力对象挂在 def 上，多个实例会串成一份
		script_mod.set_state(&"target", player_assembly)
	_orbit_uav = asm
	assemblies.append(asm)


## 无核两模块分量：测"整块合并"用；它在候选里，应该能被 F 选中
func _spawn_dock_pair() -> void:
	var asm = bake.spawn_component([
		{"def": DemoDefs.spar_rod(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.spar_weight(), "xform": Transform2D(0.0, Vector2(140.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	])
	# 放远一点：这根杆 240 长，贴太近会和玩家初始形状重叠
	asm.position = Vector2(260.0, 140.0)
	bake.link(asm.modules[0], asm.modules[1])
	assemblies.append(asm)


## 有核对照：它必须是"选中不了"的，用来验证对接资格
func _spawn_armed_pair(pos: Vector2) -> void:
	var asm = bake.spawn_component([{
		"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE,
	}])
	asm.position = pos
	asm.controller_module = asm.modules[0]
	assemblies.append(asm)


## 战略打击的两个视角（观瞄 / 观测打击）都**不生成玩家载具**：
## 前者是"看地形点目标"，后者是"看导弹飞进来炸"——都不是玩家下车打架。
## 普通开局永远是 false。
func _strike_spectate() -> bool:
	var m: String = StrikePlanScript.mode
	return m == StrikePlanScript.MODE_TARGETING or m == StrikePlanScript.MODE_STRIKE


## 打击视角的进场：**不生成玩家载具**，但关卡里的敌人照常摆——这一发就是来炸它们的。
## 为什么不走 `_spawn_demo_level()`：概念示例关的 setup 会往玩家车上装近防塔、开引导层、
## 判胜负，全都假定玩家存在（`_install_on_player` 直接读 player_assembly）。
## 观瞄 / 观测只需要"地形 + 场上单位"，玩家本人不在那儿。
func _spawn_strike_view() -> void:
	var res: Dictionary = LevelLoaderScript.load_level(self, &"scout")
	var npcs: Array = res.get("npcs", [])
	print("[strike] 打击视角（%s）：不生成玩家载具 · 墙 %d · 矮障碍 %d · 事件 %d · 敌军 %d" % [
		StrikePlanScript.mode, int(res.get("walls", 0)), int(res.get("low_obstacles", 0)),
		int(res.get("events", 0)), npcs.size()])
	_open_phase(StrikeMissionScript.new())

func _ready() -> void:
	# 命令行联机开关最先读：它决定这一局是单人 / 服务端 / 客户端，
	# 后面的摆场与 HUD（联机状态条）都要看这个角色。
	_net_read_cmdline()
	AssemblyBody.collision_damage_enabled = not DEBUG_MODE
	_rng.randomize()
	_build_services()
	_spawn_nature()
	# 能力开关先于摆场建好：内容脚本在 setup 里就可能要读它
	caps = ContentCapsScript.new()
	# 感知与黑幕：感知服务只算多边形，画不画、给谁看由上层决定
	_perception = PerceptionScript.new(get_world_2d().direct_space_state)
	_perception.nature = nature  # 地形高度 LOS（批 C，DESIGN §835）；黑幕 polygon 暂不消费
	_fog = FogLayerScript.new()
	add_child(_fog)
	# 战略打击视角（DESIGN §25.14）：观瞄格子的地形、或观测导弹打进来。
	# 两者都**不生成玩家载具**（判据见 `_strike_spectate`）：地形/敌人照常按模板加载，
	# 但玩家、控制器、HUD、黑幕都不建；相机由打击导演自己管。
	if _strike_spectate():
		_spawn_strike_view()
		return
	_spawn_player()
	# 火控测试要完全无遮挡的场地：网格保留（纯视觉），标柱与参照墙都不放。
	# 概念示例关自己布场，参照标柱会挡在堆场里，也一并跳过。
	# 阶段 56 要精确控制墙的位置（它就是在测"墙怎么挡视线"），也不能混进标柱。
	if TEST_STAGE != 8 and TEST_STAGE != 25 and TEST_STAGE != 54 and TEST_STAGE != 56 and TEST_STAGE != 57:
		_spawn_reference()
	_apply_test_stage()
	# HUD 先建好：布场要把它藏起来（`suspend_world`），建晚了就藏不住。
	_build_hud()
	# 空投布场（§26.12 P4b）：带编队进关时**先把载具放下来，再开打**。
	# 布场期间编队不摊开、世界挂起（`suspend_world`）：
	# 进关当场摊开只看"彼此不叠"，不看墙——巨型载具就会落进墙里被卡死。
	var placing: bool = _begin_deploy_placement()
	if not placing:
		# 出击编队里其余的载具：进关时**全部放下来**、按外接圆排开、互不叠放（§26.12 P4）。
		# 放在摆场之后：关卡墙体已经就位，被墙压住的会被物理推开而不是穿过去。
		_spawn_deploy_escorts()
	# 摆场会触发内容加载（关卡/载具/模块/材质），这里汇总一次"内容从哪儿来的"：
	# 外部同名文件优先，看这几行就知道这一局用的是外置内容还是 pck 内置。
	ContentResolver.report()
	# 关卡已摆完：让地形视觉层丢弃首次可能采到的空缓存，下一绘制帧按最终 nature 重采样。
	if _terrain_view != null:
		_terrain_view.invalidate()
		queue_redraw()
	# 战略打击（DESIGN §25.14）：只有从战略地图带着计划进来才存在。
	# 关卡已经摆好（墙/出生点/敌人都在），导弹才有东西可撞、目标点才有意义。
	# 联机观看端不跑：它只是服务器快照的投影，本地没有真实弹体可言。
	if not placing and StrikePlanScript.is_active() and NetSession.mode != NetSession.CLIENT:
		_open_phase(StrikeMissionScript.new())
	# 联机客户端：摆场全部完成之后、建 HUD 之前冻结本地模拟 + 交出"我的车"。
	# 顺序有讲究：HUD 第一帧就该是空的（客户端不拥有载具），不能先闪一下房主的读数。
	if NetSession.mode == NetSession.CLIENT:
		_net_enter_watch()
	bus.assembly_destroyed.connect(_on_assembly_destroyed)
	bus.fulton_resolved.connect(_on_fulton_resolved)
	if NetSession.mode == NetSession.HOST:
		# 命令/输入归属：新连接到达时告诉传输层"这个人是谁"（会话层的事）。
		NetSession.on_arrival = _net_join
		# 内容通道：和游戏端口分开（port+1），客户端进服前来这里补内容。
		add_child(ContentHostScript.new())
	if NetSession.mode != NetSession.SOLO:
		print("[net] 角色 = %s · 端口 %d" % [NetSession.mode_name(), NetSession.port])


func _build_services() -> void:
	bus = EventBus.new()
	nature = NatureStack.new()
	_terrain_view = TerrainViewScript.new()
	players = Players.new()

	lifecycle = LifecycleService.new()
	lifecycle.bus = bus

	combat = CombatService.new()
	combat.host = self
	combat.lifecycle = lifecycle
	combat.bus = bus
	# 武器能力不持有战斗系统，只广播开火意图，由这里接上生成子弹
	bus.bullet_requested.connect(combat.on_bullet_request)

	bake = BakeService.new(self)
	bake.bus = bus
	bake.nature = nature
	bake.lifecycle = lifecycle
	# 新刚体要能沿逻辑树查"根核心绑了哪个玩家槽位"，默认输入源就取那个帧
	bake.players = players
	# 解体要新建刚体，生命周期只做判定，建节点交给烘焙服务（弱引用避免引用环）
	lifecycle.bake_ref = weakref(bake)
	# 子弹也是装配体：由战斗系统烘焙生成，主循环要把它纳入逐帧驱动
	combat.bake = bake
	bus.assembly_spawned.connect(_on_assembly_spawned)


## 运行时新生成的装配体（子弹等）立刻加入驱动列表
func _on_assembly_spawned(a) -> void:
	if a != null and not assemblies.has(a):
		assemblies.append(a)


func _spawn_nature() -> void:
	var plain := NatureStack.Layer.new()
	plain.id = &"plain"
	plain.priority = 0
	plain.friction_multiplier = 1.0
	nature.add_layer(plain)

	for i in WALL_COUNT:
		var size := Vector2(
			_rng.randf_range(WALL_MIN, WALL_MAX),
			_rng.randf_range(WALL_MIN, WALL_MAX)
		)
		var center := Vector2(
			_rng.randf_range(-MAP_RANGE, MAP_RANGE),
			_rng.randf_range(-MAP_RANGE, MAP_RANGE)
		)
		_add_wall(center, size)


## 加一道墙：静态碰撞体 + Nature 阻挡层。阻挡靠碰撞体，效果靠层描述。
## 加一堵墙。`armor` 决定子弹能不能打穿：默认 20，给场地边界传一个大值就是"无敌墙"。
## `hp` > 0 = 可破坏墙（爆炸能炸塌）；默认 0，脚本摆的墙保持不可破坏。
func _add_wall(center: Vector2, size: Vector2, armor := 20.0, hp := 0.0, max_height := 0.0) -> NatureBlocker:
	var blocker := NatureBlocker.new()
	blocker.setup(Rect2(center - size * 0.5, size), armor, hp, max_height)
	add_child(blocker)
	# 地形压在甲板之上、载具之下（层级表）：运输舰开过墙时，墙不会被甲板盖掉。
	DrawLayers.apply(blocker, DrawLayers.NATURE)
	_wall_centers.append(center)

	var wall_layer := NatureStack.Layer.new()
	wall_layer.id = &"wall"
	wall_layer.priority = 10
	wall_layer.blocking = true
	var poly := PackedVector2Array()
	for p in blocker.polygon():
		poly.append(p + center)
	wall_layer.area = poly
	# 墙有高度（DESIGN §760）：与 blocking 同一层挂 height，受击掉血时同步刷新。
	# max_height=0 的墙不表达高度（普通边界墙），height_at 仍返回 0，行为零变化。
	if max_height > 0.0:
		wall_layer.height = blocker.current_height()
		blocker.height_changed.connect(func(new_h: float) -> void:
			wall_layer.height = new_h
			if _terrain_view != null:
				_terrain_view.invalidate())
	nature.add_layer(wall_layer)
	blocker.set_meta(&"nature_layer", wall_layer)
	blocker.set_meta(&"wall_center", center)
	blocker.destroyed.connect(_on_wall_destroyed)
	return blocker


## 墙被炸塌：把它的阻挡层从 NatureStack 里摘掉，视线/子弹/寻路立刻恢复通行。
## 碰撞体由自己 `queue_free`，这里只负责"别留一层看不见的墙"。
func _on_wall_destroyed(blocker) -> void:
	var layer = blocker.get_meta(&"nature_layer", null)
	if layer != null:
		nature.remove_layer(layer)
		# 墙塌 = 高度层被摘掉，色带缓存必须跟着失效，否则洞的位置留假高度
		if _terrain_view != null:
			_terrain_view.invalidate()
	_wall_centers.erase(blocker.get_meta(&"wall_center", blocker.position))
	print("[nature] 可破坏墙被炸塌：%s" % str(blocker.get_meta(&"wall_center", blocker.position)))


## 测试用：出生点下方放一个鼠标瞄准模块。按 F 接上之后，在右下角面板里点
## "turn" 那一行，把来源改成 s1_aim·steer，转向就由鼠标瞄准接管，Q/E 立刻失效。
func _spawn_dock_target() -> void:
	# 瞄准模块：输入 aim_point（默认 player.mouse_world）→ 输出 steer
	var aim := bake.spawn_component([{
		"def": DemoDefs.mouse_aim(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	aim.position = Vector2(-50.0, 78.0)
	assemblies.append(aim)
	# 雷达：输入 aim_point（默认鼠标）→ 输出 aim_point（锁定点 / 透传）
	var radar := bake.spawn_component([{
		"def": DemoDefs.radar(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	radar.position = Vector2(50.0, 78.0)
	assemblies.append(radar)


## 测试场参照物：一排距离标柱 + 四角参照墙。
## 标柱沿 +X 每 200px 一根、偏在轴线一侧，不挡前进路线，用来读"跑出去多远"；
## 四角墙给出边界感，撞上去也有实体反馈。
func _spawn_reference() -> void:
	for i in 5:
		_add_wall(Vector2(200.0 * float(i + 1), -220.0), Vector2(28.0, 64.0))
	for sx in [-1.0, 1.0]:
		for sy in [-1.0, 1.0]:
			_add_wall(Vector2(sx * 820.0, sy * 820.0), Vector2(160.0, 160.0))


## 地面：一张可平铺贴图按 GROUND_TILE 铺满整块场地。
## 分块画而不是拉伸整图——拉伸会把钢板纹理拉成大色块，分块还能让接缝落在网格上。
func _draw_ground() -> void:
	var x := -GRID_RANGE
	while x < GRID_RANGE - 0.5:
		var y := -GRID_RANGE
		while y < GRID_RANGE - 0.5:
			draw_texture_rect(GROUND_TEX, Rect2(x, y, GROUND_TILE, GROUND_TILE), false)
			y += GROUND_TILE
		x += GROUND_TILE


## 世界网格：纯视觉参照，不参与碰撞。
## 没有它，空旷场地里判断不了"转向有没有转正、横移是不是真的垂直、走直线会不会歪"。
func _draw() -> void:
	_draw_ground()
	# 地形高度视觉：贴在地面之上、网格之下。只读 height_at，平地关卡零开销。
	# 采样缓存首次绘制时建立；关卡加载/地形变动后由调用方 invalidate()。
	if _terrain_view != null and nature != null and OS.get_environment("TERRAIN_OFF") != "1":
		_terrain_view.draw_into(self, nature)  # 【临时排查开关 TERRAIN_OFF，排查完删】
	var minor := Color(1.0, 1.0, 1.0, 0.06)
	var major := Color(0.45, 0.75, 1.0, 0.18)
	var x := -GRID_RANGE
	while x <= GRID_RANGE + 0.1:
		draw_line(Vector2(x, -GRID_RANGE), Vector2(x, GRID_RANGE),
			major if absf(x) < 0.1 else minor, 1.0)
		x += GRID_STEP
	var y := -GRID_RANGE
	while y <= GRID_RANGE + 0.1:
		draw_line(Vector2(-GRID_RANGE, y), Vector2(GRID_RANGE, y),
			major if absf(y) < 0.1 else minor, 1.0)
		y += GRID_STEP
	if _stealth_active():
		_draw_stealth()
	# 电子战被内容层屏蔽时，拔河条/归属标记一律不画（§18.6：只关入口与读数，机制保留）
	if not duels.is_empty() and not _ew_blocked():
		_draw_duel_bars()
	_draw_link_arrows()
	_draw_fulton()
	if TEST_STAGE == 20 or TEST_STAGE == 22:
		_draw_grenades()
		_draw_howitzer()


## 对抗条：一条挂在**被争夺的那一块**上。中点是平手，右橙 = 我这一侧在赢，左红 = 在输。
## 同一块模块同一时刻最多一场，所以条的数量就是场上正在进行的场数。
## 停手的场画成半透明 + 右上写"停手"：出力状态是独立标记，条子和进度不会因为停手消失。
func _draw_duel_bars() -> void:
	var font := ThemeDB.fallback_font
	for d in duels:
		var anchor = d.target
		if anchor == null or not is_instance_valid(anchor) or anchor.assembly == null:
			continue
		var p: Vector2 = anchor.assembly.global_transform * anchor.local_xform.origin
		var w := 96.0
		var h := 8.0
		# 停手的条不消失，只是暗下去——一眼分得清"没在打"和"打了但我不出力"
		var a := 0.95 if d.contributes() else 0.38
		# 多个模块贴得很近时，按场序错开一点，避免两条完全重叠
		var base := p + Vector2(0.0, -58.0 - float(duels.find(d)) * 3.0)
		var box := Rect2(base - Vector2(w * 0.5, h * 0.5), Vector2(w, h))
		draw_rect(box, Color(0.0, 0.0, 0.0, 0.55), true)
		var fill: float = clampf(d.progress, -1.0, 1.0) * w * 0.5
		var col := Color(1.0, 0.62, 0.20, a) if fill >= 0.0 else Color(1.0, 0.32, 0.28, a)
		if fill >= 0.0:
			draw_rect(Rect2(Vector2(base.x, base.y - h * 0.5), Vector2(fill, h)), col, true)
		else:
			draw_rect(Rect2(Vector2(base.x + fill, base.y - h * 0.5), Vector2(-fill, h)), col, true)
		draw_line(Vector2(base.x, base.y - h), Vector2(base.x, base.y + h), Color(1.0, 1.0, 1.0, 0.8), 1.0)
		draw_rect(box, Color(1.0, 1.0, 1.0, 0.35), false, 1.0)
		# "谁在夺谁"：攻 = 我下手夺它，守 = 它在夺我。停手的守场多一个标记。
		var tag := "攻" if d.is_attack() else "守"
		draw_string(font, base + Vector2(-w * 0.5, -9.0), tag,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.90, 0.93, 1.0, 0.85))
		if not d.contributes():
			draw_string(font, base + Vector2(w * 0.5 - 24.0, -9.0), "停手",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.78, 0.80, 0.86, 0.90))


## 有没有链路要画（绿 = 无线配对，橙 = 我方发起的入侵链路）。
## **不能只看 `linked_bodies()`**：它只算无线配对，按 U 建的入侵链路不增加刚体数，
## 用它驱动重绘就会出现"日志说链路已建立，但箭头永远不画"。
func _has_drawable_links() -> bool:
	if not is_instance_valid(player_assembly):
		return false
	# 场上任何一条无线配对都要画（含与玩家无关的母舰 ↔ 无人机）。
	for b in assemblies:
		if not is_instance_valid(b):
			continue
		for m in b.modules:
			if m.is_active() and is_instance_valid(m.get_state(&"peer", null)):
				return true
			if b == player_assembly:
				continue
			for e in b.intrusions:
				if e.get("by") == player_assembly:
					return true
	return false


## 链路可视化：活着的无线配对画绿箭头；我方发起的入侵链路画橙箭头。
## **线是带方向的一段段小箭头（虚线）**：配对与对接都是单向契约，只有发起方能主动解除，
## 被发起方要解只能夺下对方的捕获 / 电子战模块。所以箭头永远从**发起方**指向**被发起方**，
## 谁先伸手一眼看得出来。测试期靠它确认"到底连没连上"，正式内容里属于调试层。
func _draw_link_arrows() -> void:
	var seen := {}
	# 全场的无线配对都画，不只是玩家可达的那些：
	# "母舰 ↔ 无人机"这种与自己无关的配对也必须看得见，否则读不出对方是不是靠遥控驱动机
	# （53-14 跳板场景尤其致命——看不到那条配对就不知道从哪儿跳）。
	for b in assemblies:
		if not is_instance_valid(b):
			continue
		for m in b.modules:
			if not m.is_active():
				continue
			var peer = m.get_state(&"peer", null)
			if not is_instance_valid(peer) or not peer.is_active():
				continue
			var other = peer.assembly
			if other == null or other == b:
				continue
			if not b.wireless_in_range(m, peer):
				continue
			var ka := int(m.get_instance_id())
			var kb := int(peer.get_instance_id())
			var key := "%d|%d" % [mini(ka, kb), maxi(ka, kb)]
			if seen.has(key):
				continue
			seen[key] = true
			# 方向取发起方；没有标记的老配对按"玩家这一侧发起"处理（玩家是唯一能按 U 的人）
			var from_m = m
			var to_m = peer
			if not bool(m.get_state(&"peer_initiator", true)):
				from_m = peer
				to_m = m
			_dashed_arrow(
				from_m.assembly.global_transform * from_m.local_xform.origin,
				to_m.assembly.global_transform * to_m.local_xform.origin,
				Color(0.45, 0.95, 0.60, 0.80))
	# 我方发起的入侵链路（只画与自己有关的，场地大了也不至于满屏线）
	# 电子战被屏蔽时收掉：绿色配对箭头照画（那是遥控驱动，不是电子战）
	if _ew_blocked():
		return
	if not is_instance_valid(player_assembly):
		return
	for b in assemblies:
		if not is_instance_valid(b) or b == player_assembly:
			continue
		for e in b.intrusions:
			if e.get("by") != player_assembly:
				continue
			var host_wl = player_assembly.wireless_module()
			var tgt = e.get("target")
			# 链路两端都是**无线模块**——入侵是无线对无线建立的物理依据，
			# 画到核心会把"线从哪来"画错：读者会以为入侵直接接在核心上（D2′ 起手点就看不出来了）。
			var anchor = b.wireless_module()
			if anchor == null:
				anchor = tgt if is_instance_valid(tgt) else b.controller_module
			if host_wl == null or anchor == null or anchor.assembly == null:
				continue
			_dashed_arrow(player_assembly.global_transform * host_wl.local_xform.origin,
				anchor.assembly.global_transform * anchor.local_xform.origin,
				Color(1.0, 0.62, 0.20, 0.85))


## 方向虚线：沿 a→b 排一串小箭头。不画实线连接——
## 两个模块"有没有连上"由箭头存在与否表达，"谁发起"由箭头朝向表达。
func _dashed_arrow(a: Vector2, b: Vector2, col: Color) -> void:
	var d := b - a
	var dist := d.length()
	if dist < 10.0:
		return
	var dir := d / dist
	var n := dir.orthogonal()
	var t := 10.0
	while t <= dist - 2.0:
		var tip: Vector2 = a + dir * t
		var back: Vector2 = tip - dir * 7.0
		draw_line(back + n * 4.0, tip, col, 2.0)
		draw_line(back - n * 4.0, tip, col, 2.0)
		t += 22.0


## 面板的数据源：**整棵逻辑树上的模块**（按写入者溯源到本车核心）。
## 被电子战夺下来的模块还嵌在对方的刚体上，但 `signal_source` 已经是我方核心，
## 本机玩家**自己名下**的那台车。
## 单机 / 服务端 = 焦点 hub 的车（房里可能有别人的 hub，那些不算我的）；
## 联机客户端 = 服务端 hello 分给我的那个 net_id 对应的影子体（还没到 = 没有）。
## HUD / 信号面板 / 出力控制台都以这个为准——没有车就应该是空的，
## 不能拿"正在看的那台车"冒充"我的车"（那样客户端的接线会写到房主车上）。
func _local_assembly():
	if NetSession.mode == NetSession.CLIENT:
		return _net_my_body if is_instance_valid(_net_my_body) else null
	if hub_focus < 0 or hub_focus >= hubs.size():
		return null
	var h = hubs[hub_focus]
	if not bool(h.is_local):
		return null
	return h.asm


## 它就在这棵树上，必须列出来；同一刚体上还在听对方的模块不能跟着列。
## 返回 [{body, modules}]：面板按刚体分组渲染，绑定仍写在那块模块自己的刚体上。
func _signal_tree_groups() -> Array:
	var out: Array = []
	var asm = _local_assembly()
	if not is_instance_valid(asm):
		return out
	var my_core = asm.controller_module
	if my_core == null:
		return out
	for a in assemblies:
		if not is_instance_valid(a):
			continue
		var mods: Array = []
		for m in a.modules:
			if a.signal_source(m) == my_core:
				mods.append(m)
		if not mods.is_empty():
			out.append({"body": a, "modules": mods})
	return out


## 视图面板的**写路径**（NETPLAY L3 的雏形）：面板只报"用户点了什么"，落笔在引擎这边。
## 单机 = 直接改引擎；联机 = 这三个函数换成"发一条命令到服务器"，面板一行不用改。

## 按 uid 找模块。uid 跨帧稳定，是快照 / 命令里唯一能指认"是哪一块"的东西。
func _module_by_uid(uid: int):
	if uid < 0:
		return null
	for a in assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if m.uid == uid:
				return m
	return null


## 信号面板的下拉候选：点开才问一次，不进每帧视图。
## 候选跨**整棵逻辑树**——源可以在别的刚体上（无线配对 / 夺取边建立的链路天然跨刚体）。
func _signal_pick_options(uid: int, port: String) -> Array:
	var out: Array = []
	var m = _module_by_uid(uid)
	if m == null:
		return out
	var pdef = null
	for p in m.def.input_ports:
		if String(p.id) == port:
			pdef = p
			break
	if pdef == null:
		return out
	for t in _signal_tree_groups():
		var b = t["body"]
		if b == null or not is_instance_valid(b):
			continue
		for e in b.signal_source_options(m, pdef):
			out.append({
				"label": e["label"],
				"uid": int(e["module"].uid),
				"semantic": e["semantic"],
			})
	return out


## 改接线：src_uid < 0 表示恢复默认。
## 单机 = 直接落引擎；联机客户端 = 发一条命令（面板的写路径本来就是这个回调）。
func _apply_signal_override(uid: int, port: String, src_uid: int, semantic: String) -> void:
	if NetSession.mode == NetSession.CLIENT:
		var seq := NetSession.send_command(CommandScript.make(
			CommandScript.T_SIGNAL_OVERRIDE, uid, port, src_uid, semantic))
		_hint = "接线命令没发出去（还没连上服务器）" if seq < 0 else "接线命令已发出 #%d" % seq
		return
	var m = _module_by_uid(uid)
	if m == null:
		return
	var body = m.assembly
	if body == null or not is_instance_valid(body):
		return
	body.set_signal_override(m, StringName(port), _module_by_uid(src_uid), StringName(semantic))


## 出力控制台的写路径：只改乘数，不碰输入解析（手感不变）。
## 落点 = 控制台正在看的那台车（默认就是**我自己**那台，没有就什么都不改）。
func _console_target():
	if is_instance_valid(_console_asm):
		return _console_asm
	return _local_assembly()


## 内容层：把出力控制台指向另一台车（默认已指向玩家）。
func bind_console(body) -> void:
	_console_asm = body


func _set_output_scale(v: float) -> void:
	var asm = _console_target()
	if is_instance_valid(asm):
		asm.output_scale = v


func _set_module_output(uid: int, v: float) -> void:
	var asm = _console_target()
	if is_instance_valid(asm):
		asm.module_output[uid] = v


## 模块开关（DESIGN §25.18）：信号面板上按 ⏻ 的那一下落在这里。
## 整棵逻辑树里找 uid 所属的刚体——已配对/夺取的模块在**别的刚体**上，
## 但它们照样在面板里、照样要能关（否则"一手两台"就关不掉船上那台）。
func _set_module_enabled(uid: int, on: bool) -> void:
	for a in assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if is_instance_valid(m) and int(m.uid) == uid:
				a.set_module_halted(uid, not on)
				return


## 驻车/熄火（显式动作，`M`）：把**我自己的车**的模块全部关掉或全部唤醒。
## 这不是"引擎替我关油门"——按 W 前按一下 M，WASD 就完全归我配对的那台大船；
## 想再开自己的车，再按一下 M。状态是玩家自己的，不是每帧派生出来的。
func _toggle_park() -> void:
	var asm = _local_assembly()
	if not is_instance_valid(asm):
		return
	if asm.all_halted():
		var n: int = asm.halt_all(false)
		_hint = "本车唤醒：%d 块模块恢复听信号" % n
	else:
		var n: int = asm.halt_all(true)
		_hint = "本车驻车：%d 块模块已关闭输入（WASD 全留给配对的那台）" % n


## 鼠标指示：悬停到模块时在指针旁写“模块名 + 状态”。
## 只在 `_process` 里更新内容，真正的绘制在 `HoverLayer`（顶层节点）上。
func _update_hover_layer() -> void:
	if _hover_layer == null:
		return
	var m = _hover_module
	if m == null or not is_instance_valid(m) or m.def == null:
		if _hover_layer.text != "":
			_hover_layer.text = ""
			_hover_layer.queue_redraw()
		return
	var tag := "受控"
	if not m.is_active():
		tag = "已失效"
	elif m.assembly == null:
		tag = "无写入者"
	else:
		var src = m.assembly.signal_source(m)
		if src == null:
			tag = "无写入者"
		elif not is_instance_valid(player_assembly) or src != player_assembly.controller_module:
			tag = "敌方"
	# 血量一起显示：打模块的时候要能看出"还差几发"，否则只能靠数爆炸声。
	var hp_now := int(round(maxf(float(m.hp), 0.0)))
	var hp_max := int(round(maxf(float(m.def.hp), 0.0)))
	_hover_layer.text = "%s  ·  %s  ·  HP %d/%d" % [String(m.def.id), tag, hp_now, hp_max]
	_hover_layer.jam = clampf(float(m.jam), 0.0, 1.0)
	_hover_layer.queue_redraw()


## 潜行可视化：撤离点画绿圈；360° 雷达画整圆，扇形雷达画视野锥，锁定后变红。
## 这是测试期的读图辅助，正式内容应改成"被发现时才闪一下"。
## 富尔顿：窗口在跑的时候，在被吊的那台车身上画"鼓起来的气球 + 倒计时环 + 剩余秒数"。
## **不画装置到目标的连线**——富尔顿是气球回收，弹一贴上，和发射端就没有关系了。
## 剩余量不在这里另存一份——一律问 `Fulton.progress_of()`（与判定同一份数），
## 所以画出来的环和真正的结算不可能对不上；窗口一结束，状态被清掉，画的东西自己消失。
func _draw_fulton() -> void:
	var font := ThemeDB.fallback_font
	for a in assemblies:
		if a == null or not is_instance_valid(a):
			continue
		for m in a.modules:
			var target = m.get_state(&"fulton_target", null)
			if target == null or not is_instance_valid(target) or target.modules.is_empty():
				continue
			var ab = _fulton_of(m)
			if ab == null:
				continue
			var q: Vector2 = target.global_position
			var k: float = clampf(ab.progress_of(m), 0.0, 1.0)
			# 越接近结算越亮、气球越鼓：一眼看得出"还在判定"
			var col := Color(0.86, 0.94, 0.52, 0.45 + 0.45 * (1.0 - k))
			# **气球就挂在目标身上**：富尔顿是回收气球，弹贴上之后跟发射端已经没关系了，
			# 所以这里不画"装置→目标"的线（那不是富尔顿，是牵引光束）。
			var r: float = 7.0 + 11.0 * (1.0 - k)
			var lift: float = 26.0 + 14.0 * (1.0 - k)
			var belly := q + Vector2(0.0, -lift - r)
			# 气球下面的那根短绳：从车顶吊到球底，鼓起来的时候一起升高
			draw_line(q + Vector2(0.0, -14.0), belly + Vector2(0.0, r),
				Color(0.92, 0.92, 0.86, 0.55), 1.5)
			draw_circle(belly, r, Color(0.86, 0.94, 0.52, 0.20))
			draw_arc(belly, r, 0.0, TAU, 28, col, 2.0)
			# 倒计时环画在车身上：判定的是这台车，不是气球
			draw_arc(q, 24.0, -PI * 0.5, -PI * 0.5 + TAU * k, 36, col, 2.5)
			draw_string(font, q + Vector2(28.0, 4.0),
				"富尔顿 %.1fs" % (k * ab.window),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 12, col)
	# 结算残留：窗口结束后把"成没成"贴在目标上 1.6 秒，别让人猜这一发有没有用
	var now := Time.get_ticks_msec()
	for e in _fulton_flash.duplicate():
		if now >= int(e["until"]):
			_fulton_flash.erase(e)
			continue
		draw_string(font, e["pos"] + Vector2(-42.0, -46.0), String(e["text"]),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, e["col"])


## 结算（`bus.fulton_resolved`）：**先入账、再撤场**。
## 归属唯一入口是 `Fleet.fulton`——它决定这一格该不该收、记成什么（并把车写进玩家舰队）。
## 入账是立刻发生的，所以哪怕这局输了、重开，这台车也已经属于你了：捕获是既成事实，
## 不随战局回滚（`level_state.dump` 见到 `captured` 就不再写回这一格）。
func _on_fulton_resolved(_by, _module, target, result: Dictionary) -> void:
	if target == null or not is_instance_valid(target):
		return
	# 位置必须在 `queue_free()` 之前抄：提示要贴在它原来的位置上
	var pos: Vector2 = target.global_position
	var layer := int(result.get("layer", 1))
	var got: Dictionary = Fleet.fulton(self, target, result)
	var text := "富尔顿：脱钩未成"
	var col := Color(0.72, 0.74, 0.78, 0.95)
	if bool(got.get("claimed", false)):
		if layer == FultonRules.LAYER_RUIN:
			text = "富尔顿：收容失败（已损毁）"
			col = Color(1.0, 0.42, 0.34, 0.98)
		elif layer == FultonRules.LAYER_DAMAGED:
			text = "富尔顿：到手（路上挨了打）"
			col = Color(1.0, 0.72, 0.25, 0.98)
		else:
			text = "富尔顿：到手"
			col = Color(0.55, 0.98, 0.62, 0.98)
		# 当场撤场：它已经被吊走了，不该还停在原地挨打/挡路
		assemblies.erase(target)
		target.queue_free()
	_fulton_flash.append({"pos": pos, "text": text,
		"col": col, "until": Time.get_ticks_msec() + 1600})


## 这块模块身上挂的富尔顿能力（没有就 null）。视图只读：`progress_of` / `window`
## 都是判定用的同一份对象，不新建、不缓存。
func _fulton_of(m):
	for ab in m.def.abilities:
		if ab != null and ab.has_method("progress_of"):
			return ab
	return null


## 场上还有没有富尔顿窗口在跑。视图只读状态，不另存一份。
func _has_fulton_window() -> bool:
	for a in assemblies:
		if a == null or not is_instance_valid(a):
			continue
		for m in a.modules:
			if m.get_state(&"fulton_target", null) != null:
				return true
	return false


func _draw_stealth() -> void:
	draw_circle(_stealth_exit, 70.0, Color(0.35, 0.95, 0.55, 0.10))
	draw_arc(_stealth_exit, 70.0, 0.0, TAU, 48, Color(0.35, 0.95, 0.55, 0.85), 2.0)
	for a in _stealth_sentries:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		var radius := 330.0
		var half := 180.0
		var locked := false
		for ab in a.modules[0].def.abilities:
			if ab is Abilities.TurretAI:
				radius = ab.scan_radius
				half = ab.scan_half_angle_deg
				locked = ab.is_locked()
		var col := Color(1.0, 0.35, 0.30, 0.60) if locked else Color(0.90, 0.75, 0.25, 0.28)
		if half >= 179.0:
			draw_arc(a.global_position, radius, 0.0, TAU, 64, col, 2.0)
			continue
		var pts := PackedVector2Array()
		pts.append(a.global_position)
		var base: float = a.get_control_forward().angle()
		var steps := 20
		for i in steps + 1:
			var ang: float = base - deg_to_rad(half) + deg_to_rad(half * 2.0) * float(i) / float(steps)
			pts.append(a.global_position + Vector2.from_angle(ang) * radius)
		draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.10))
		draw_polyline(pts, col, 2.0)


## 出击编队全体（含主控车）在场上的排布（§26.12 P4）。
##
## 规则：进关必然全部放下来，不搭乘、不叠放；**按各自包围盒排开、全程留在场界内**。
## 三条经验都来自实测：
##   1) **大件先占位**（母舰 1800×1800 先落中心），否则小车把中间占满，母舰只剩墙外可去；
##   2) 判据用**包围盒**不用外接圆——母舰是空心框，外接圆 1273 px 会占满 3000 px 场地；
##   3) 位置必须 `bounds.encloses()`，贴边生成会被边界墙挤压、物理一推就飞出视野。
##
## 注意：这条路现在只走"**没有**布场"的场合（自由任务 / 联机 / 编队为空）。
## 战役带编队进关会先让玩家放落点（§26.12 P4b，见 `_begin_deploy_placement`），
## 落点之后由 `_spawn_placed_fleet()` 按玩家选的位置生成。
func _spawn_deploy_escorts() -> void:
	var ids: Array = CampaignPlan.deploy_ids
	print("[deploy] 出击编队：%s" % str(ids))
	if ids.size() <= 1:
		return
	var entries: Array = []
	# 主控车**留在进场点**（不重排）：玩家从哪边进场，队友就得摆在他看得见的地方
	var origin := Vector2.ZERO
	var reserved: Array = []
	if not hubs.is_empty() and is_instance_valid(hubs[0].asm):
		var main_box: Rect2 = hubs[0].asm.local_aabb()
		origin = hubs[0].asm.global_position + main_box.get_center()
		reserved.append(Rect2(origin - main_box.size * 0.5, main_box.size))
	print("[deploy] 进场点 %.0f,%.0f" % [origin.x, origin.y])
	for i in range(1, ids.size()):
		var e: Dictionary = _spawn_escort(String(ids[i]))
		if not e.is_empty():
			entries.append(e)
	# 面积大的先摆（母舰先落中心）、每个盒子都留场内：规则都在 `PlayerFleet.layout_boxes()`
	var boxes: Array = []
	var ghosts: Array = []
	for e in entries:
		boxes.append(e["box"])
		if bool(e.get("hull", false)):
			ghosts.append(e["box"])   # 甲板不挡别的车（允许停在它上面）
	var centres: Array = PlayerFleet.layout_boxes(
		StrikePlanScript.ARENA_BOUNDS.grow(-80.0), boxes, origin, reserved, ghosts)
	for i in entries.size():
		var e: Dictionary = entries[i]
		var box: Rect2 = e["box"]
		var centre: Vector2 = centres[i]
		var asm = e["asm"]
		asm.position = centre - box.get_center()
		asm.rotation = 0.0
		if not assemblies.has(asm):
			assemblies.append(asm)
		print("[deploy] 落点 %s：中心 %.0f,%.0f 尺寸 %.0f×%.0f" % [String(e["id"]),
			centre.x, centre.y, box.size.x, box.size.y])


## 生成一台随队载具（只生成、不摆位，也不登记进 `assemblies`）。
##
## 随队车**不走 `as_prefab`**：那是"主控车 prefab"，找不到核心就返回空
## （航母/无线机本来就没核心，之前就是被它整台跳过 → "没看到航母"）。
## "模块行 → 装配体"本身归 `FleetSpawn`（和关卡里那些 `loose` 载具同一条路），
## 这里只补两件编队自己的事：登记成本格的无主载具、量出包围盒给布场用。
## 返回 `{asm, id, hull, box}`；没有可用快照返回 `{}`。
func _spawn_escort(id: String) -> Dictionary:
	var rec: Dictionary = PlayerFleet.find(id)
	if rec.is_empty():
		push_warning("[deploy] 随队载具 %s 不在账本里，跳过" % id)
		return {}
	var spawned: Dictionary = FleetSpawn.spawn(bake, rec)
	if spawned.is_empty():
		return {}
	var asm = spawned["asm"]
	# **必须登记进这一格的加载记录**：`level_state.dump` 只遍历记录里的表，
	# 不在表里的装配体不会被写回副本——母舰"丢在关卡里却消失"就是漏了这一步。
	_register_loose(asm, id, rec)
	# 盒子按记录里**真实的多边形列**量（`footprint_box` 两种写法都认）。
	return {"asm": asm, "id": id, "hull": bool(spawned["hull"]),
		"box": PlayerFleet.footprint_box(rec)}


# ---------------------------------------------------------------- 空投布场（§26.12 P4b）

## 把关前阶段的导演挂进**唯一的槽位**（§25.14 ⑥）：一次只有一个，
## arena 只认 `wants_input` / `handle_input` / `tick` 三条口子。
func _open_phase(node) -> void:
	_phase = node
	add_child(_phase)
	_phase.setup(self)


## 带编队进关：先把载具放下来，再开打。返回 true = 这一局已经进入布场模式。
##
## 为什么不在进关当场摊开：`layout_boxes` 只保证"彼此不叠"，不看墙。
## 巨型载具偶尔正好落在一堵墙上，被物理卡在正中间推不动（用户实测）。
## 这里把落点交给玩家（轮廓跟鼠标），放不下的那一程干脆不上飞机。
func _begin_deploy_placement() -> bool:
	if not CampaignPlan.needs_placement():
		return false
	if NetSession.mode != NetSession.SOLO:
		return false   # 联机没有"战略编队"这条路，进关必然直接开打
	var dp = DeployPlaceScript.new()
	# 布场只认"id + 包围盒"：账本长什么样是这一层的事，导演不必知道。
	dp.formation = _deploy_formation()
	_open_phase(dp)
	suspend_world(true)
	return true


## 布场清单：`[{id, box}]`，顺序即 `CampaignPlan.deploy_ids`（第 0 台是主控车）。
## 盒子量自账本快照里**真实的多边形列**；账本里查不到就给个摆得下的方框。
func _deploy_formation() -> Array:
	var out: Array = []
	for id in CampaignPlan.deploy_ids:
		var key := String(id)
		var rec: Dictionary = PlayerFleet.find(key)
		var box: Rect2 = PlayerFleet.footprint_box(rec) if not rec.is_empty() \
			else Rect2(Vector2(-60.0, -60.0), Vector2(120.0, 120.0))
		out.append({"id": key, "box": box})
	return out


## 挂起世界（关前阶段用）：物理 / AI / 内容推进停、黑幕与 HUD 收、
## 内容层的覆盖层也让位（对它只有一个可选钩子 `set_suspended`，不认识它的内部字段）。
## 谁挂起谁恢复——`suspend_world(false)` 之后镜头仍由调用者决定交给谁。
func suspend_world(on: bool) -> void:
	_world_suspended = on
	if _fog != null:
		_fog.enabled = not on
	if is_instance_valid(_hud_layer):
		_hud_layer.visible = not on
	if _content_level != null and _content_level.has_method("set_suspended"):
		_content_level.set_suspended(on)


## 布场结束（玩家按 Enter）：按落点生成随队载具，把镜头交还给玩家。
##
## 主控车不在这里生成——它一直在场，布场期间被导演"静音"（隐身 / 去碰撞 / 冻结），
## 放下的那一刻已经按落点摆回去了。
func finish_deploy_placement() -> void:
	_phase = null
	_spawn_placed_fleet()
	suspend_world(false)
	_update_hud()
	var cam = _camera_of(_local_assembly())
	if is_instance_valid(cam):
		cam.enabled = true
		cam.make_current()
		# 位姿刚从进场点跳到落点：不重置平滑，镜头会从旧位置慢慢飘过来
		cam.reset_smoothing()


## 布场取消（Esc / 主控车没放就按 Enter）：回战略地图，镜头不交还（场景马上换掉）。
func abort_deploy_placement() -> void:
	_phase = null
	suspend_world(false)


## 按玩家放下的位置生成随队载具（主控车已经在场，不重复生成）。
func _spawn_placed_fleet() -> void:
	var ids: Array = CampaignPlan.deploy_ids
	print("[deploy] 空投收编队：%d 台 · %s" % [ids.size(), str(ids)])
	for i in range(1, ids.size()):
		var id := String(ids[i])
		var centre: Vector2 = CampaignPlan.spot_of(id)
		if not centre.is_finite():
			continue
		var e: Dictionary = _spawn_escort(id)
		if e.is_empty():
			continue
		var box: Rect2 = e["box"]
		var asm = e["asm"]
		asm.position = centre - box.get_center()
		asm.rotation = 0.0
		if not assemblies.has(asm):
			assemblies.append(asm)
		print("[deploy] 落点 %s：中心 %.0f,%.0f 尺寸 %.0f×%.0f" % [id,
			centre.x, centre.y, box.size.x, box.size.y])


## 把一台编队载具登记成这一格的"无主载具"（`level_load.loose`，DESIGN §25.15 / §26.12）。
##
## 契约只有一条：**场上不是玩家控制的东西，离场时都要被快照写回**。
## 不登记就写不进副本（`level_state.dump` 只遍历记录里的表），于是"丢在关卡里的母舰"
## 下次进关凭空消失；同时舰队账本里那条还在，变成能反复带出来的幽灵载具。
## 记的是 `fleet_id`（账本 id，撤离时按它把账本那条删掉）+ 模块行（重进时整份摊开）。
func _register_loose(asm, fleet_id: String, rec: Dictionary) -> void:
	if not is_instance_valid(asm) or fleet_id.is_empty() or rec.is_empty():
		return
	var res = get_meta(&"level_load", null)
	if not (res is Dictionary):
		# 不是 LevelLoader 摆的场（自由任务 / 联机）：这一格没有副本可写，无需登记
		return
	var loose: Array = res.get("loose", [])
	loose.append({
		"fleet_id": fleet_id,
		"kind": String(rec.get("kind", "npc")),
		"base": String(rec.get("base", "")),
		"npc": String(rec.get("npc", "")),
		"blueprint": String(rec.get("blueprint", "")),
		"faction": int(Types.Faction.PLAYER),
		"asm": asm,
	})
	res["loose"] = loose


func _spawn_player() -> void:
	# 测试场固定出生在网格原点、朝向 +X，这样参照物与坐标读数才对得上。
	# 概念示例关从履带起步：矮障碍是它要教的第一件事，抓地高、转向稳，不会一进场就滑。
	# 阶段 56 同理用履带：要绕墙、要贴边站，抓地稳才控制得住位置。
	if TEST_STAGE == 25 or TEST_STAGE == 54 or TEST_STAGE == 56:
		_current_model = 0
	# 概念示例关用"车体 + 侧裙 + 首上 + 主炮"拼出来的一台车（纯多边形，无贴图）；
	# 其余阶段仍然是单块底盘 + 内置枪的测试件。
	var base_def: ModuleDef = DemoDefs.demo_hull() if TEST_STAGE == 25 else DemoDefs.model_def(_current_model, _player_needs_pose())
	var asm := _make_player_assembly(
		base_def,
		Vector2.ZERO,
		0.0,
		_stage_builtin_wireless()
	)
	_open_hub(asm, _player_source(_current_model), "P1")
	_focus_hub(0)


## 给一台已经烘焙好的装配体开一个玩家身份：领槽位、建控制器、绑核心、认相机。
## 单机只调用一次；联机时服务器每来一个客户端就调用一次——它不需要知道对方在哪。
func _open_hub(asm, source, display_name: String):
	var hub = PlayerHubScript.new()
	hub.display_name = display_name
	hub.source = source
	hub.asm = asm
	hub.camera = _camera_of(asm)
	hub.slot = players.claim_slot()

	var ctrl := Controller.new()
	ctrl.slot = hub.slot
	ctrl.players = players
	ctrl.source = source
	ctrl.assemblies = [asm]
	controllers.append(ctrl)
	hub.controller = ctrl

	# 核心 ↔ 玩家槽位的绑定：这颗核心这一组的默认输入（player.throttle / player.steer …）
	# 从此读这个槽位的帧。被夺到别处的模块沿逻辑树溯源到这颗核心，也就拿到了同一个帧。
	players.bind_core(asm.controller_module, hub.slot)
	if not assemblies.has(asm):
		assemblies.append(asm)
	hubs.append(hub)
	print("[hub] %s slot=%d 装配体=%s 相机=%s" % [
		hub.display_name, hub.slot,
		"有" if is_instance_valid(hub.asm) else "无",
		"有" if is_instance_valid(hub.camera) else "无"])
	return hub


func _camera_of(asm):
	if not is_instance_valid(asm):
		return null
	for c in asm.get_children():
		if c is Camera2D:
			return c
	return null


## 滚轮缩放的下限（§25.17 ⑥）：屏幕半对角 / 视野半径 = "整个视野圆正好塞进屏幕"。
## 视野越大 → 能缩得越小；交还操舵后视野回落，下限自己抬回来。
## 单独拆成静态函数是为了让冒烟能直接验这条口径：headless 的视口尺寸不代表真机，
## 拿它算出来的数两头都被钳在 0.1，比不出差别。
static func zoom_floor(half_diag: float, vision: float) -> float:
	return clampf(half_diag / maxf(vision, 1.0), 0.1, 1.0)


## 滚轮缩放的**能力边界**（§25.17 ⑥）：缩放是**感知能力**给的，不是玩家车自带的。
## `_sensor_zoom` 为真 = 我的逻辑链路上挂着一块电子传感模块；没有就恒 1.0（滚轮推到死也不动）。
func _zoom_floor() -> float:
	if not _sensor_zoom:
		return 1.0
	var half_diag: float = (get_viewport_rect().size * 0.5).length()
	return zoom_floor(half_diag, _vision_radius)


## 态势感知刷新（§25.17 ⑥）：视野半径与缩放许可都来自**模块 ability**（`Abilities.Sensor`）。
##
## 判据与"武器能不能开火"完全同源：模块沿 `connected_by` 上溯到**我自己的核心**
## （`AssemblyBody.owner_root`）。所以母舰的舰桥一配对上来就生效，
## 解链 / 舰桥被打掉 / 超距，下一帧自动失效——不存"接管/交还"这种状态，也不看刚体元数据。
func _refresh_sensor() -> void:
	var core = null
	if is_instance_valid(player_assembly):
		core = player_assembly.control_core()
	var best := _base_vision_radius
	var found := false
	if core != null:
		for a in AssemblyBody._all_bodies:
			if not is_instance_valid(a) or a.modules.is_empty():
				continue
			for m in a.modules:
				if not is_instance_valid(m) or not m.is_active():
					continue
				var rad := _sensor_radius(m.def)
				if rad <= 0.0:
					continue  # 绝大多数模块走到这里就结束，不碰链路查询
				if a.owner_root(m) != core:
					continue  # 不是我这棵树上的传感器：看得见也不能用它的视野
				found = true
				best = maxf(best, rad)
	_sensor_zoom = found
	if not is_equal_approx(best, _vision_radius):
		_vision_radius = best
		# 半径变了必须让黑幕重算：`_update_player_vision` 只在"动了 / 转了"时重算，
		# 站着不动接管传感器时两条判据都不成立，不作废就会一直用旧半径。
		_fog_ready = false


## 一块模块定义上的最强传感半径（没有 = 0）。纯查定义，不涉及归属。
static func _sensor_radius(def) -> float:
	if def == null:
		return 0.0
	var best := 0.0
	for ab in def.abilities:
		if ab is Abilities.Sensor:
			best = maxf(best, float(ab.vision_radius))
	return best


## 滚轮缩放（§25.17 ⑥）：把镜头拉远，看全"当前视野"那一圈。
## 不给这个下限的话，滚轮可以把镜头拉到黑幕之外，满屏都是黑边，纯属浪费帧时间。
func _apply_camera_zoom() -> void:
	var cam = _camera_of(_local_assembly())
	if not is_instance_valid(cam):
		return
	var before := _cam_zoom
	_cam_zoom = clampf(_cam_zoom, _zoom_floor(), 1.0)
	cam.zoom = Vector2(_cam_zoom, _cam_zoom)
	# 缩放变了，黑幕的**涂黑范围**（要盖满整屏）就得跟着重算一次，
	# 否则缩小时屏幕四角会露出一圈"视野之外的地面"。
	if absf(_cam_zoom - before) > 0.001:
		_fog_ready = false
		if _fog != null:
			_fog.queue_redraw()


## 切换焦点：相机、黑幕、HUD、位姿安全网都跟着它走。
## **这里不碰输入源**——"谁用哪套键位"是会话层/工装的事，引擎的 hub 只认已有的 source。
func _focus_hub(index: int) -> void:
	if index < 0 or index >= hubs.size():
		return
	hub_focus = index
	for i in hubs.size():
		var cam = hubs[i].camera
		if is_instance_valid(cam):
			cam.enabled = (i == index)
	if is_instance_valid(player_assembly):
		# 换焦点要重新记基线：否则位姿安全网会拿上一台车的速度算这一帧的 Δv
		_last_good_player_pos = player_assembly.global_position
		_last_good_player_rot = player_assembly.rotation
		_prev_player_vel = player_assembly.linear_velocity


## 行走式机动用另一套按键（WASD 全移动、Q/E 转向），其余型号沿用坦克式的 A/D 转向。
func _player_source(index: int):
	return InputSources.HumanMech.new() if DemoDefs.is_walker(index) else InputSources.Human.new()


## 出厂接线用**角色名**寻址（hull），不是下标——清单里增删模块时接线不用改。
## 目前只认车体；炮塔等角色有需求再加。
func _prefab_role_module(asm, role: String, hull_index: int):
	if role != "hull" or hull_index < 0 or hull_index >= asm.modules.size():
		return null
	return asm.modules[hull_index]


## 贴在车体**车尾外侧**那块无线模块的规格（§25.17）。
## 位置按"车体半宽 + 无线半宽"算，保证正好贴边——`spawn_component` 按多边形接触补 links，
## 留一点缝它就是一棵独立的游离树，配对/信号全都上溯不到这台车的核心。
func _player_wireless_spec(hull_spec: Dictionary) -> Dictionary:
	var wl_def := DemoDefs.wireless(2)
	var hull_def: ModuleDef = hull_spec["def"]
	var half_w := 12.0
	for q in hull_def.polygon:
		half_w = maxf(half_w, absf(q.x))
	var wl_w := 8.0
	for q in wl_def.polygon:
		wl_w = maxf(wl_w, absf(q.x))
	var hxf: Transform2D = hull_spec.get("xform", Transform2D.IDENTITY)
	return {
		"def": wl_def,
		"xform": Transform2D(hxf.get_rotation(), hxf * Vector2(-(half_w + wl_w), 0.0)),
		"faction": Types.Faction.PLAYER,
	}


## 舰队记录 → 和 `vehicles.json` 的 prefab 同形状（specs / wiring / hull_index / vision），
## 这样玩家车的生成、相机、控制绑定全部复用同一条路径。
## 真正的摊平在 `PlayerFleet.as_prefab()`（带核那块排第一，arena 用 modules[0] 当控制器）。
func _fleet_prefab(id: String) -> Dictionary:
	var p: Dictionary = PlayerFleet.as_prefab(id)
	if p.is_empty():
		push_warning("[deploy] 编队里的 %s 不能当主控车（不在账本 / 没有核心 / 没有快照），回落到出厂模板" % id)
		return {}
	print("[deploy] 用舰队载具 %s：%d 块模块" % [id, (p["specs"] as Array).size()])
	return p


func _make_player_assembly(def: ModuleDef, pos: Vector2, rot: float, builtin_wireless := false, mouse_drive := true) -> AssemblyBody:

	# 概念示例关的出厂清单住在 `vehicles.json`（`player_demo`）：装哪几块、焊在哪、
	# 出厂接线、视野半径全是内容数据，引擎只负责照着摆。
	# **玩家在装配台配过车就用玩家的**（`data/builds/<名字>.json`，§23.9）；
	# 没配过（文件不存在）才回落到出厂模板。配置存在但坏了这件事应该在入口界面就被拦住，
	# 这里再坏一次说明那道门漏了——报错并回落，至少不带着半台车进战场。
	# 其余阶段仍是"单块底盘 + 内置枪"的测试件，走下面的历史分支。
	var prefab: Dictionary = {}
	# 出击编队优先（§26.12 P4）：战略图选过载具，就用第一台（带核的那台）当玩家主控车。
	# 编队为空 = 老路径（玩家配装 / 出厂模板），行为一字不变。
	if not CampaignPlan.deploy_ids.is_empty():
		prefab = _fleet_prefab(String(CampaignPlan.deploy_ids[0]))
	if prefab.is_empty() and TEST_STAGE == 25:
		prefab = BuildFileScript.load_build(BuildFileScript.selected, Types.Faction.PLAYER)
		if not prefab.is_empty():
			# 一行指认"这局开的是玩家配的车"：没它的话，配装生效与否只能靠数模块猜
			print("[build] 用玩家配装 %s：%d 块模块" % [
				BuildFileScript.rel_path(BuildFileScript.selected),
				(prefab["specs"] as Array).size()])
		else:
			prefab = VehiclePrefabsScript.get_prefab(&"player_demo", Types.Faction.PLAYER)
	var specs: Array = []
	var wiring: Array = []
	var hull_index := 0
	if not prefab.is_empty():
		specs = prefab["specs"]
		wiring = prefab["wiring"]
		hull_index = int(prefab["hull_index"])
		_vision_radius = float(prefab.get("vision", VISION_RADIUS))
		_base_vision_radius = _vision_radius
		specs[hull_index]["def"].input_group = &"player"
		# **不往清单里偷加模块**（用户 2026-12-18：「这玩意我装配间看不到就不应该有」）：
		# 玩家车就是装配间 / 出厂模板里那台车，多一块少一块都必须能在装配间看见。
		# 无线模块要让车能配对开船，就写进出厂清单（`player_demo` 车尾近防塔的 rear 口上），
		# 或者玩家自己在装配间装一块——不再由 arena 凭空补。
	else:
		specs.append({
			"def": def,
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.PLAYER,
		})
		if builtin_wireless:
			specs.append(_player_wireless_spec(specs[0]))
		if TEST_STAGE == 16 or TEST_STAGE == 19 or TEST_STAGE == 21 or TEST_STAGE == 25:
			# 屋顶内朝正前的枪：和车体一起烘焙，位姿完全可控（走对接会歪在某个端口上）。
			# 枪口 = 模块局部 x 26，模块在整机 x 16 → 枪口在 x 42，正对前方尖顶。
			# 阶段 19 是"对空机炮"场景，必须带枪；阶段 20 不带——
			# 多一把自动开火的机枪会盖住榴弹炮的落点，干扰"这一炮打没打中"的判断。
			# 阶段 21 带枪：子弹能不能穿过矮障碍，要能当场打一发看出来。
			var gun: ModuleDef = DemoDefs.weapon_cannon_aa() if TEST_STAGE == 19 else DemoDefs.weapon_cannon()
			specs.append({
				"def": gun,
				"xform": Transform2D(0.0, Vector2(16.0, 0.0)),
				"faction": Types.Faction.PLAYER,
			})
	var asm := bake.spawn_component(specs)
	# 账本里的**模块状态**要落到场上那台车上：打瘫的（WRECK）进关卡还是瘫的，
	# 得回舰队修；打没的压根不在行里（永久没了）。与装配间预览同一条路。
	if prefab.has("rows"):
		PlayerFleet.apply_rows(asm, prefab["rows"])
		asm.refresh_after_damage()
	# 补图：出厂就一起烘焙的模块之间建链式物理边（DESIGN 16.7 第一步）。
	# 链式 connected_by 重建依赖它；外装模块（capture 等）走 merge 的 seam 边。
	for i in range(asm.modules.size() - 1):
		bake.link(asm.modules[i], asm.modules[i + 1])
	asm.position = pos
	asm.rotation = rot
	asm.controller_module = asm.modules[0]
	# 出厂接线（内容层）：概念示例关默认**鼠标驾驶**——车体 `turn` 的输入改由
	# 核心自己的 `steer` 输出供给，键盘 A/D 当帧失效；删掉这根接线就换回键盘。
	# 第二辆车（联机预演）不给这根接线：它要走键位，两套输入才验得出互不串味。
	if mouse_drive:
		for w in wiring:
			if not (w is Dictionary):
				continue
			var target = _prefab_role_module(asm, String(w.get("module", "")), hull_index)
			var source = _prefab_role_module(asm, String(w.get("source", "")), hull_index)
			if target == null or source == null:
				continue
			asm.set_signal_override(target, StringName(String(w.get("input", ""))),
				source, StringName(String(w.get("output", ""))))

	var cam := Camera2D.new()
	cam.position_smoothing_enabled = true
	cam.position_smoothing_speed = 8.0
	asm.add_child(cam)
	return asm


## 测试场只保留一个载具：型号由 _current_model 固定，不再提供换型号按键。
func _unhandled_input(event: InputEvent) -> void:
	# 关卡前阶段（§25.14 ⑥ / §26.12.2）：导演先拿输入——左键是"定目标 / 放载具"，
	# 不是开火。必须先标记已处理再回调：回调里可能切场景，切完 `get_viewport()` 就是 null。
	if _phase != null and _phase.wants_input(event):
		get_viewport().set_input_as_handled()
		_phase.handle_input(event)
		return
	# 右键给雷达当"选目标"：点中敌人锁定、点空白解锁。
	# 不能放在左键上——左键是开火，一开枪就会点到自己锁定的目标，顺手把自己解锁了。
	# 面板（Control）会先吃掉点到它上面的点击，所以这里只会收到战场上的点击。
	if event is InputEventMouseButton:
		# 左键：只有"没被界面吃掉"的按下才算开火。走 _unhandled_input 而不是轮询——
		# 面板、按钮、下拉弹窗吃掉的点击，这里根本收不到，从源头杜绝点 UI 走火。
		if event.button_index == MOUSE_BUTTON_LEFT:
			InputSources.mouse_fire_held = event.pressed
		if event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
			_try_right_click(get_global_mouse_position())
		# 滚轮 = 把场景拉远（§25.17 ⑨）。只往远里调：拉近不带信息量，上限恒为原样 1.0。
		if event.pressed and (event.button_index == MOUSE_BUTTON_WHEEL_DOWN
				or event.button_index == MOUSE_BUTTON_WHEEL_UP):
			var step := 1.12
			if event.button_index == MOUSE_BUTTON_WHEEL_UP:
				step = 1.0 / 1.12
			_cam_zoom *= step
			_apply_camera_zoom()
			get_viewport().set_input_as_handled()
		return
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	# ESC = 回主菜单（要先问一句：这一局就这么结束了，联机会话也会断）
	if event.keycode == KEY_ESCAPE:
		_ask_back_to_menu()
		get_viewport().set_input_as_handled()
		return
	# 联机客户端：A 类交互在服务器上是"一次操作"，本机只是影子世界，**不能在本地执行**。
	# 键位映射留在客户端，服务器从头到尾只收到一条命令（它不认识按键）。
	if NetSession.mode == NetSession.CLIENT and _net_client_key(event):
		return
	# 内容层先拿按键：关卡自己的按键（比如阶段 55 的"5 加满燃料"）由它消费，
	# 消费掉就不再进引擎的按键表。
	if _content_level != null and _content_level.on_key(event):
		return
	# 概念示例关：Enter 整局重开。整场重建比逐项复位可靠——墙、Nature 层、
	# 控制器、相机都在 _ready 里一次性装配，重载场景不会留下半截状态。
	if TEST_STAGE == 25 and (event.physical_keycode == KEY_ENTER or event.physical_keycode == KEY_KP_ENTER):
		get_tree().reload_current_scene()
		return
	match event.physical_keycode:
		KEY_F10:
			# 调试：临时关掉黑幕。用来区分"这块黑到底是黑幕还是墙本身"——
			# 墙是深灰色的，被黑幕罩住时和"没画"几乎分不出来。
			_fog_debug_off = not _fog_debug_off
			_hint = "黑幕已关闭（调试）" if _fog_debug_off else "黑幕已恢复"
		KEY_F9:
			# 地形高度数值探针：鼠标指向任意点实时读 height_at(p)。默认开启。
			if _terrain_probe != null:
				_terrain_probe.toggle()
				_hint = "地形探针已开（F9 关）" if _terrain_probe.is_enabled() else "地形探针已关（F9 开）"
		KEY_F:
			if _dock_blocked():
				_hint = "对接已由内容层屏蔽（当前 demo 不提供；引擎保留）"
			else:
				_try_dock()
		KEY_G:
			if _dock_blocked():
				_hint = "解除对接已由内容层屏蔽（当前 demo 不提供；引擎保留）"
			else:
				_try_undock()
		KEY_H:
			_hurt_first_module()
		KEY_Y:
			_repair_first_module()
		KEY_R:
			_use_ability(KEY_R)
		KEY_T:
			_use_ability(KEY_T)
		KEY_U:
			# **不能**整键屏蔽：U 上有两件事——普通配对/解链（遥控驾驶，§25.17 就靠它开母舰）
			# 和强制入侵链（电子战）。内容层屏蔽的是后者，前者照常；拦截在
			# `_toggle_link_with` 的④号分支里（只有它才是电子战）。
			_try_wireless_link()
		KEY_M:
			# 驻车/熄火：显式关掉自己那台车的全部输入（§25.18）。
			# 一人开两台时，这就是"把 WASD 完全让给配对那台"的那个动作。
			_toggle_park()
		KEY_V:
			if TEST_STAGE == 23:
				_toggle_arm()
			elif TEST_STAGE == 24:
				_toggle_chain()
			elif _shield_asms.is_empty() and not _ciws_turrets().is_empty():
				# 这一关没有浮游盾，V 就归车尾近防塔——否则按下去什么也不会发生
				_toggle_ciws()
			else:
				_toggle_shields()
		KEY_B:
			if TEST_STAGE == 22:
				_test_blast()
			elif TEST_STAGE == 52 and STAGE52_VARIANT == 5:
				_test_jam_hovered()
			else:
				_test_shot()
		KEY_X:
			_toggle_aa()
		KEY_1, KEY_2, KEY_3, KEY_4:
			_switch_chassis(CHASSIS_KEYS[int(event.physical_keycode - KEY_1)])


## 阶段 21 专用：就地换一台底盘。推力布局、质量、抓地全在定义里，
## 所以只能重建刚体，不能只改字段。位置与朝向沿用，控制器/相机/面板一起换过去。
func _switch_chassis(model_index: int) -> void:
	# 概念示例关不允许就地换底盘：换底盘会重建刚体，已经捡到手的模块会一起丢，
	# 而"带着战利品被强制换车"是最难解释的失败。装载差异留给出生前的装载界面。
	if (TEST_STAGE != 21 and TEST_STAGE != 54) or not is_instance_valid(player_assembly):
		return
	var pos: Vector2 = player_assembly.global_position
	var rot: float = player_assembly.rotation
	_current_model = model_index
	assemblies.erase(player_assembly)
	player_assembly.queue_free()

	var d: ModuleDef = DemoDefs.model_def(model_index, _player_needs_pose())
	var asm := _make_player_assembly(d, pos, rot, TEST_STAGE >= 14)
	player_assembly = asm
	assemblies.append(asm)
	var hub = hubs[hub_focus] if hub_focus < hubs.size() else null
	if hub != null:
		hub.camera = _camera_of(asm)
		if hub.controller != null:
			hub.controller.assemblies = [asm]
	# 新车带了一台新相机，而且默认是启用的：重钉焦点（顺带换回该型号的输入源、重置位姿基线）
	_focus_hub(hub_focus)
	if TEST_STAGE == 54:
		_hint = "底盘：%s · %s" % [DemoDefs.model_name(model_index),
			"悬浮不接触甲板：踩上去甲板纹丝不动" if d.chassis == ModuleDef.CHASSIS_HOVER
			else "靠摩擦做功：开动时甲板被蹬得反向滑"]
	else:
		_hint = "底盘：%s · 矮障碍系数 %.2f" % [DemoDefs.model_name(model_index), ModuleDef.chassis_scale(d.chassis)]


func _spawn_minotaurs() -> void:
	for i in MINOTAUR_COUNT:
		var asm := bake.spawn_component([{
			"def": DemoDefs.minotaur(),
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.HOSTILE,
		}])
		asm.position = _random_safe_position()
		asm.rotation = _rng.randf_range(-PI, PI)
		asm.controller_module = asm.modules[0]

		var src := InputSources.Flee.new()
		src.self_assembly = asm
		src.target = player_assembly

		var ctrl := Controller.new()
		ctrl.slot = players.claim_slot()
		ctrl.players = players
		ctrl.source = src
		ctrl.assemblies = [asm]
		controllers.append(ctrl)
		assemblies.append(asm)


## 多模块靶子（哑铃形，5 个模块）：
##   核心 — 左喷口 — 长杆 — 右喷口 — 配重
## 两个喷口各自独立、方向相反，同时点火成力偶 → 原地缓慢自转。
## 打核心 → 失去控制权，但整块还在、可被对接；打杆 → 杆断，核心端直飞、配重端失控且喷口作废。
func _spawn_dummy() -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(-163, 0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.spar_jet(true), "xform": Transform2D(0.0, Vector2(-133, 0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.spar_rod(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.spar_jet(false), "xform": Transform2D(0.0, Vector2(133, 0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.spar_weight(), "xform": Transform2D(0.0, Vector2(163, 0)), "faction": Types.Faction.HOSTILE},
	])
	# 放在出生点右侧，和左侧的试验台一起构成"一进场就能看到"的测试场
	var base: Vector2 = player_assembly.global_position if is_instance_valid(player_assembly) else Vector2.ZERO
	asm.position = base + Vector2(420.0, 0.0)
	asm.controller_module = asm.modules[0]
	# 连接图：核 — 左喷口 — 杆 — 右喷口 — 配重。
	# 打掉杆就等于把这条链从中间剪断，两端各成一个分量。
	for i in asm.modules.size() - 1:
		bake.link(asm.modules[i], asm.modules[i + 1])

	var ctrl := Controller.new()
	ctrl.slot = players.claim_slot()
	ctrl.players = players
	ctrl.source = InputSources.Spin.new()
	ctrl.assemblies = [asm]
	controllers.append(ctrl)
	assemblies.append(asm)


func _spawn_debris() -> void:
	var base: Vector2 = player_assembly.global_position if is_instance_valid(player_assembly) else Vector2.ZERO
	# 测试散件统一摆在出生点旁边的一块"试验台"区域，按编号左右排开，
	# 不再散落在场地各处，避免和后续测试内容混在一起。
	_spawn_loadout(base)


## 测试散件集中放在出生点左侧的试验台，从左到右按编号排开，头顶带编号标签。
## 对接后模块继承载具的输入组，武器才会开始读开火键。
func _spawn_loadout(base: Vector2) -> void:
	var bench: Vector2 = base + Vector2(-320.0, 0.0)
	var defs: Array = [
		# 后坐力对照：橙=重弹（0.4 质量），蓝=轻弹（0.02 质量），出膛速度都是 950
		{"def": DemoDefs.weapon_recoil_heavy(), "tag": "#1 重弹 0.4"},
		{"def": DemoDefs.weapon_recoil_light(), "tag": "#2 轻弹 0.02"},
	]
	for i in defs.size():
		var asm := bake.spawn_component([{
			"def": defs[i]["def"],
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.NEUTRAL,
		}])
		asm.position = bench + Vector2(float(i) * 170.0, 0.0)
		var tag := Label.new()
		tag.text = defs[i]["tag"]
		tag.position = Vector2(-40.0, -44.0)
		tag.add_theme_font_size_override("font_size", 11)
		asm.add_child(tag)
		assemblies.append(asm)


## 两个装配体表面的最近距离（顶点对顶点近似）。
## 不能用刚体原点算距离：对接后形状会向外延伸，车头可能离原点很远，
## 用原点判断会变成"只有屁股附近才能对接"。
func _surface_gap(a, b) -> float:
	var best := INF
	for ma in a.modules:
		var xa: Transform2D = a.global_transform * ma.local_xform
		var pa: PackedVector2Array = ma.def.polygon
		for mb in b.modules:
			var xb: Transform2D = b.global_transform * mb.local_xform
			var pb: PackedVector2Array = mb.def.polygon
			for i in pa.size():
				var va: Vector2 = xa * pa[i]
				for j in pb.size():
					best = minf(best, va.distance_to(xb * pb[j]))
	return best


## 游离片段对接的目标：贴着玩家、且**贴住的那块沿 connected_by 上溯找不到活核心**的有核敌车。
## 判据只有这一条：EMP 只是把 parent 临时置空，所以被它切断的下游自然满足；
## 上游被打瘫/打掉后自成游离段的，也一样满足。不需要再单独认 emp_effect。
## 返回敌车装配体；没有就 null。整台车会被焊上（物理同体），只有游离那段归你。
func _orphan_dock_target():
	var best_foe = null
	var best_d := 60.0
	for a in assemblies:
		if not is_instance_valid(a) or a == player_assembly or a.modules.is_empty():
			continue
		if _shield_asms.has(a) or not a.has_active_core():
			continue
		var gap: float = _surface_gap(player_assembly, a)
		if gap >= best_d:
			continue
		var seam = bake._best_edge_pair(player_assembly, a)
		if seam.is_empty():
			continue
		var donor = seam.get("donor_module")
		if donor == null or not is_instance_valid(donor):
			continue
		# EMP 只是把 parent 临时置空；溯源找不到活核心就是游离件，与它是不是被 EMP 打的无。
		if a.signal_source(donor) != null:
			continue
		best_d = gap
		best_foe = a
	return best_foe


## 对接最近的可并装配体。
## 候选分两档，**先礼后兵**：
##   ① 常规对接：场上「没有活跃核心」的装配体——野外散件、被切断的分量、残骸车；
##   ② 强制对接：贴着的是**别人还在开的车**（有活跃核心），F 直接把它焊上来。
##      焊上来那组仍按 B2 自成逻辑树（敌核心仍是根）→ 整组不受控，直到按 K 制服那颗核心。
## 先找①是为了不改变原有手感：旁边既有散件又有敌车时，F 还是捡散件。
func _try_dock() -> void:
	if not is_instance_valid(player_assembly):
		return
	# 核心被 disable 之后既不能发起对接，也不能强制对接（`controlled` 已为假）
	if not player_assembly.controlled:
		_hint = "你的核心已经瘫痪，无法对接"
		return
	var best = null
	var best_d := 60.0
	for d in _docking_candidates():
		var dist: float = _surface_gap(player_assembly, d)
		if dist < best_d:
			best_d = dist
			best = d
	if best != null:
		var n: int = best.modules.size()
		if bake.merge(player_assembly, best):
			_hint = "已合并 %d 个模块" % n
		else:
			_hint = "合并被拒绝"
		return
	# 游离片段对接（C1）：贴住「自己已经没有写入者」的那块，普通车也能焊上并当场占有游离段；
	# 可夺取候选 = 游离树的物理邻接中尚未夺取的节点（frontier）。它不需要捕获模块。
	# 判据是"谁写得动它"：被 EMP 打瘫、或上游被打瘫/打掉而自成游离段，都算无写入者。
	var emp_foe = _orphan_dock_target()
	if emp_foe != null:
		var en: int = emp_foe.modules.size()
		if bake.merge(player_assembly, emp_foe, true, null, true):
			player_assembly.capture_scope = _capture_frontier(player_assembly)
			_hint = "游离片段对接 %d 个模块 · 无写入者的那一段已归你 · 连打 K 夺物理邻接的敌方节点" % en
			hijack_sel = player_assembly.capture_scope.duplicate()
		else:
			_hint = "游离片段对接被拒绝"
		return
	var foe = null
	var foe_d := 60.0
	for a in assemblies:
		if not is_instance_valid(a) or a == player_assembly or a.modules.is_empty():
			continue
		if _shield_asms.has(a) or not a.has_active_core():
			continue
		var gap: float = _surface_gap(player_assembly, a)
		if gap < foe_d:
			foe_d = gap
			foe = a
	if foe == null:
		_hint = "附近没有可对接的装配体"
		return
	# 强制对接是**捕获模块**的职责；黑客模块只能远程入侵（U），不能硬接。
	if not _has_capture(player_assembly):
		_hint = "强制对接需要捕获模块（黑客模块只能远程入侵）"
		return
	# 装了捕获模块还不够：接口长在模块表面上，必须让**捕获模块自己那一面**去贴对方。
	if not bake.can_force_dock(player_assembly, foe):
		_hint = "换一面：只有捕获模块自己的空闲面对准它，才能强制对接"
		return
	var fn: int = foe.modules.size()
	if bake.merge(player_assembly, foe, true):
		_hint = "强制对接 %d 个模块 · 只能夺贴住的那一块（连打 K）" % fn
		# §16 D2 起手点不许跳：初始可夺候选 = 被贴住的那块敌方模块，不是它的核心。
		# 物理依据已经成立，直接把候选放进选中集，下一拳 K 就开打。
		hijack_sel = player_assembly.capture_scope.duplicate()
	else:
		_hint = "强制对接被拒绝（附近没有能落边的接缝或对方没有活核心）"


## 每帧推进所有对抗场。按键只决定"这一帧有没有敲下去"，其余全在 `_advance_duel` 里，
## 这样 headless 探针可以没有键盘，直接按帧喂 tapped 来验证同一条链路。
func _tick_hijack(delta: float) -> void:
	var down := Input.is_physical_key_pressed(HIJACK_KEY)
	# 只认**按下那一帧**：按住不放不会持续推进，必须连打
	var tapped := down and not _hijack_held_prev
	_hijack_held_prev = down
	_hijack_step(delta, tapped)


func _hijack_step(delta: float, tapped: bool) -> void:
	if not is_instance_valid(player_assembly):
		return
	# D12 目标锁每帧递减（守方反推满的 k 秒锁）。
	_tick_hack_locks(delta)
	# ① 先让敌方黑客自己发起进攻——它不等玩家按键。
	_hostile_hack_step(delta)
	# ② 再理清"这一帧该有哪几场对抗"：
	#    敌人链路打过来的（每条关系一场，条挂在它要夺我的那一块上）、焊在车上的登舰核心。
	_sync_defense_duels()
	_sync_boarding_duel()
	# 选中集合里失效的块（死了 / 链路断了 / 已经有场在夺它）剔掉。
	# 注意：**选中只是"下一拳打谁"，不是"正在打"**——开打之后这一场就与选中无关了。
	hijack_sel = hijack_sel.filter(func(m):
		return is_instance_valid(m) and _is_hijackable(m) and _duel_on(m) == null)
	# 我主动下手：**按下 K 那一帧才开打**，目标来自右键多选，不来自鼠标悬停。
	# 悬停选目标太容易误操作，而这第一下是不可逆的，门槛必须是一次明确的点击。
	if tapped and not hijack_sel.is_empty():
		# 选了几块就同时开几场，之后每一下按场数均摊
		for m in hijack_sel:
			# 跳板目标：先把它固化成一条直接入侵（链式信道 → 可落盘的夺取边）。
			_ensure_attack_channel(m)
			_open_duel(m)
		hijack_sel.clear()
	elif tapped and hijack_sel.is_empty() and duels.is_empty():
		_hint = "没有选中的夺取目标：右键点敌方模块选它（可多选；按 U 用黑客模块建自己的渗透信道，或 F 强行对接）"
	# ③ 每场独立推进：一次敲击的推进量**按场数均摊**，抵抗与对方的推进各按自己那一场算。
	#    这就是"多目标必然比单目标慢"的唯一来源——不是给多目标加惩罚，是手只有一双。
	# 分配基数 = **我在出力、且通道还活着**的场数（停手的、链路断了的都不占算力份额）。
	var n := 0
	for d0 in duels:
		if d0.contributes() and _duel_channel_live(d0):
			n += 1
	n = maxi(n, 1)
	for d in duels.duplicate():
		_advance_duel(d, delta, tapped, n)


## 敌方黑客被打退之后喘多久再重新挂链。
const HACK_AI_BACKOFF := 6.0


## 敌方黑客**自己发起**入侵：链路活着、目标还在，就挂一条关系。
## 这是"对手不会等你按 K"的实现——玩家什么都不做，它也会把条子推到底。
## 一台车一次盯一块；这一块被夺走之后，下一轮自动轮到下一块，直到没有可夺的为止。
func _hostile_hack_step(delta: float) -> void:
	var me = player_assembly
	for k in _hack_ai_cd.keys():
		if not is_instance_valid(k):
			_hack_ai_cd.erase(k)
			continue
		_hack_ai_cd[k] = maxf(0.0, _hack_ai_cd[k] - delta)
	for a in assemblies:
		if not is_instance_valid(a) or a == me:
			continue
		# 阵营写在模块上：以它的控制核心为准（没有核心就退回第一块模块）
		var fac: int = Types.Faction.NEUTRAL
		if is_instance_valid(a.controller_module):
			fac = a.controller_module.faction
		elif not a.modules.is_empty():
			fac = a.modules[0].faction
		if fac != Types.Faction.HOSTILE:
			continue
		# 已经在打我了（多条关系里的一条）：不重复挂
		if me.intrusion_from(a) != null:
			continue
		if _hack_ai_cd.get(a, 0.0) > 0.0:
			continue
		# 攻方硬件：一块活着的黑客模块 + 一块空着的无线模块，缺一样都攻不了
		if a.wireless_module() == null or not _has_live_hacker(a):
			continue
		# 链路成不成立现算（距离 / 对端无线是否被占用）
		if not me.intrusion_live(a):
			continue
		me.add_intrusion(a, _next_hack_target(me))


## 下一条入侵盯哪一块：先挑还听本车、且没被别的关系盯着的**非核心**模块；
## 全都挑完了才轮到核心（`null` = 核心，丢了就是交车，必须放在最后）。
func _next_hack_target(me):
	var taken: Array = []
	for e in me.intrusions:
		if is_instance_valid(e["target"]):
			taken.append(e["target"])
	for m in me.modules:
		if not m.is_live() or m == me.controller_module:
			continue
		if taken.has(m) or not me.owns_module(m):
			continue
		# D12：守方反推满锁住的模块，AI 这一轮不碰（等锁到期）。
		if _is_hack_locked(m):
			continue
		return m
	return null


## 车上有没有一块还在替它出力的**捕获模块**（强制对接的资格）。
## 和黑客模块分开问：黑客管远程入侵，捕获管硬接，两者不可互相替代。
func _has_capture(asm) -> bool:
	for e in asm.abilities:
		if not (e["ability"] is Abilities.Capture):
			continue
		if e["module"].is_live() and asm.owns_module(e["module"]):
			return true
	return false


## 这台车上有没有一块还在替它出力的黑客模块（用来决定"它有没有进攻能力"）。
func _has_live_hacker(asm) -> bool:
	return _live_hacker_module(asm) != null


## 本车上第一块还在替它出力的黑客模块（电子战夺取的锚点），没有就 null。
func _live_hacker_module(asm):
	for e in asm.abilities:
		if not (e["ability"] is Abilities.Hacker):
			continue
		if e["module"].is_live() and asm.owns_module(e["module"]):
			return e["module"]
	return null


## 敌方链路：每条活着的入侵关系开一场对抗，**条挂在它要夺我的那一块上**。
## 关系里带着 `target`（它要夺哪一块），空 = 核心。
func _sync_defense_duels() -> void:
	var me = player_assembly
	if not is_instance_valid(me):
		return
	for e in me.intrusions:
		var foe = e["by"]
		if not is_instance_valid(foe) or not me.intrusion_live(foe):
			continue
		# 一条入侵关系对应一场，不要每帧重复开
		if _duel_has_entry(e):
			continue
		var target = e["target"] if is_instance_valid(e["target"]) else me.controller_module
		if not is_instance_valid(target):
			continue
		# 已经被 D12 锁住的模块不再开新场（老场由 `_advance_duel` 当帧中断）；
		# 同一块模块同一时刻只挂一条（旧的那条可能正在回落）
		if _is_hack_locked(target) or _duel_on(target) != null:
			continue
		duels.append(Duel.new(target, foe, e))


## 登舰：焊在车上的敌方核心。**两根条，各画各的**：
##   ① 它在夺我的核心（我守）：条在我的核心上，它按自己的 tap_hz 推；
##   ② 我在夺它（我攻）：条在它的核心上，我按 K 推——不自动开，要先右键选中它。
## 焊死就是物理依据，所以两边都不需要无线链路（entry = null）；也没法"停手"以外地解除。
func _sync_boarding_duel() -> void:
	if not is_instance_valid(player_assembly):
		return
	var me = player_assembly
	var core = _boarding_core_aboard()
	if core == null:
		return
	var guard = me.controller_module
	# ① 它在夺我：被我打退后要喘一会儿，否则下一帧又挂回来，这一场"赢"没有意义。
	if is_instance_valid(guard) and _duel_on(guard) == null and _hack_ai_cd.get(core, 0.0) <= 0.0:
		duels.append(Duel.new(guard, core, null))


## 我主动下手：开一条**新的进攻条**，挂在目标那一块上。
## 永远不改已有场的指代——右键选谁都不会让别的条子搬家。
func _open_duel(target) -> void:
	if not is_instance_valid(target) or _duel_on(target) != null:
		return
	duels.append(Duel.new(target, null, null))


## 散场：条子作废。进度**不跨场继承**，也不回填给别的场。
func _close_duel(d: Duel) -> void:
	duels.erase(d)


## 有没有哪一场是由这条入侵关系开的（用于"每帧同步不重复开"）。
func _duel_has_entry(e) -> bool:
	for d in duels:
		if d.entry == e:
			return true
	return false


## 这一块模块现在是不是某一场的被夺目标（同一块同一时刻最多一场）。
func _duel_on(m):
	if not is_instance_valid(m):
		return null
	for d in duels:
		if d.target == m:
			return d
	return null


## 这一场的守方核心：抵抗强度、黑客加成、血量的计算基准。
## 我攻 → 守方是目标所属那一组的核心；我守 → 守方就是我自己。
func _duel_defender_core(d: Duel):
	if not d.is_attack():
		return _live_core_of(player_assembly)
	if not is_instance_valid(d.target):
		return null
	# 攻的就是它的核心：它自己就是守方根（子树最大 = 最难）
	if d.target.def.is_core:
		return d.target
	var asm = d.target.assembly
	if not is_instance_valid(asm):
		return null
	var core = asm.owner_root(d.target)
	if is_instance_valid(core):
		return core
	return _live_core_of(asm)


## 这一场的通道还在不在：焊在车上的永远算，远处的必须有一条**我这边发起的**活链路。
## 敌人的链路是单向的——它渗透我的无线模块，我并不能拿同一条信道反渗透回去。
func _duel_channel_live(d: Duel) -> bool:
	if not is_instance_valid(d.target) or not d.target.is_live():
		return false
	if not is_instance_valid(player_assembly):
		return false
	if d.is_attack():
		if is_instance_valid(d.target.assembly) and d.target.assembly == player_assembly:
			return true
		return _target_reachable(d.target)
	if d.entry == null:
		# 焊在我车上的敌方核心：它还活着、还在这台车上，这条就成立
		return is_instance_valid(d.attacker) and is_instance_valid(d.attacker.assembly) \
			and d.attacker.assembly == player_assembly
	return player_assembly.intrusions.has(d.entry) and player_assembly.intrusion_live(d.attacker)


## 推进一场对抗。**攻方主动投入（敲 K / AI 速率），守方自动抵抗**，两边作用在同一条上。
## 敲击冲量 = HIJACK_TAP × 我方黑客算力 / 场数：多开一场，每场就慢一半。
## 谁把条子推满谁赢：我攻推满 = 夺得 target；我守推满 = 守住 target（只上锁，不反夺）。
func _advance_duel(d: Duel, delta: float, tapped: bool, n: int) -> void:
	var target = d.target
	if not is_instance_valid(target) or not target.is_live():
		_close_duel(d)
		return
	# D12 攻方失效：攻方电子战/捕获模块被 EMP 打满或 disabled → 中断、锁释放。
	if d.is_attack() and not _attack_anchor_active():
		_close_duel(d)
		return
	if not d.is_attack() and d.entry != null and not _foe_anchor_active(d.attacker):
		_close_duel(d)
		return
	# D12 目标锁：守方反推满后目标（或祖先）已锁 → 这一场自动中断。
	if _is_hack_locked(target):
		_close_duel(d)
		return
	if not _duel_channel_live(d):
		# 通道断了：条子自己回落。推手没了，负向也不再加深。
		d.window = 0.0
		d.progress = move_toward(d.progress, 0.0, HIJACK_DECAY * delta)
		if absf(d.progress) <= 0.0001:
			_close_duel(d)
		return
	if tapped:
		d.window = 0.5
	else:
		d.window = maxf(0.0, d.window - delta)
	# 两边的投入：攻方主动（敲 K / AI 速率），守方自动抵抗；停手的守方两边都不出。
	var tap := HIJACK_TAP * _hack_capacity() / float(n) if tapped else 0.0
	var resist := _hijack_pull(target, _duel_defender_core(d))
	var my_push := 0.0
	var foe_push := 0.0
	if d.is_attack():
		my_push = tap
		foe_push = resist * delta
	else:
		foe_push = HIJACK_TAP * _duel_foe_hz(d) * delta
		if d.engaged:
			my_push = resist * delta + tap
	d.progress = clampf(d.progress + my_push - foe_push, -1.0, 1.0)
	if d.progress >= 1.0:
		_duel_win(d)
	elif d.progress <= -1.0:
		_duel_lose(d)
	elif absf(d.progress) <= 0.0001 and d.window <= 0.0 and d.is_attack():
		# 我主动开的进攻、什么都没推进（敲一下又被顶回来）：散场，把目标还回去。
		_close_duel(d)


## 对方在这一场里的主动投入（下/秒）：无线入侵按链路算，焊进来的登舰核心按它自己的 AI 算。
func _duel_foe_hz(d: Duel) -> float:
	if d.entry != null:
		return _intrusion_hz(d.entry)
	if is_instance_valid(foe_core) and d.attacker == foe_core:
		return foe_tap_hz
	return 0.0


## 我这边"按 K"能提供的总推进力：1.0 = 光靠手速，另外每块还活着的黑客模块加它的强度。
## 这份力要**均摊**给每一场——多目标难的根源在这里，而不是给多目标单加惩罚。
func _hack_capacity() -> float:
	var cap := 1.0
	if not is_instance_valid(player_assembly):
		return cap
	for e in player_assembly.abilities:
		if e["ability"] is Abilities.Hacker:
			cap += float(e["ability"].power)
	return cap



## 远程入侵：链路另一端的每点黑客强度折多少下/秒的敲击。
## 3 × 0.8 = 2.4 下/秒 = 0.216/秒，顶不过一台满血核心的 0.333 抵抗；
## 两块黑客（0.432/秒）才开始推得动，但净推进只有 0.099/秒——**约 10 秒**才见底，
## 留出"打掉它无线模块 / 开出 620"的反应时间。远程入侵是压力，不是秒杀。
const REMOTE_TAP_PER_POWER := 3.0

## 黑客强度折算成**抵抗速率**的系数。这一项必须小：抵抗是持续速率，敲击是离散冲量，
## 按 1:1 折的话一块黑客就把门槛抬到 8 下/秒以上——人类按不出来，
## 结果就是"键盘敲烂也拼不过"。0.10 让一块黑客 ≈ 4.0 下/秒、两块 ≈ 4.7 下/秒：
## 想赢要真的快，但手够快就赢得了。
const HACKER_RESIST_K := 0.10


## 远程入侵者的敲击速率（下/秒）。**不需要接触**，代价是必须把无线模块暴露在链路半径内：
## 打掉它那块无线模块，或者把车开出 620，链路当帧就断，条子自己回落。
## 多条入侵各算各的（每个黑客单位盯一块），总速率只是给 HUD 看的汇总。
func _remote_tap_hz() -> float:
	if not is_instance_valid(player_assembly):
		return 0.0
	var total := 0.0
	for e in player_assembly.intrusions:
		if player_assembly.intrusion_live(e["by"]):
			total += _intrusion_hz(e)
	return total


## 一条入侵关系的推进速率 = 攻方黑客总强度 × 它摊给这条的份额。
## 份额让"一台车同时打三块"不会凭空多出三倍算力：多开一路，每路都薄。
func _intrusion_hz(entry) -> float:
	var by = entry["by"]
	if not is_instance_valid(by):
		return 0.0
	var power := 0.0
	for e in by.abilities:
		if not (e["ability"] is Abilities.Hacker):
			continue
		# 只听它自己的模块才算：被夺走的黑客留在原车上，但已经不为原主人出力了。
		# 这一条是"夺黑客 = 削弱敌人"真正生效的地方（也顺手挡掉强制对接来的外来件）。
		if not by.owns_module(e["module"]):
			continue
		power += float(e["ability"].power)
	return REMOTE_TAP_PER_POWER * power * float(entry["share"])


## 被夺模块下游子树节点数（含自己）。叶 = 1，越靠根越大（D3 难度基准）。
func _subtree_size(m) -> int:
	if not is_instance_valid(m):
		return 0
	var n := 1
	var asm = m.assembly
	if is_instance_valid(asm):
		for x in asm.modules:
			if x != m and x.connected_by == m:
				n += _subtree_size(x)
	return n


## 守方对这一块的回拽速率：规模看**被夺的这块自己**（D3：叶最软、根最硬），
## 黑客看它所属那一组的核心（一块黑客护整棵树，打掉就掉回规模档），血量按这块自己。
func _hijack_pull(m, core = null) -> float:
	if not is_instance_valid(m) or m.def.hp <= 0.0:
		return 0.0
	var asm = m.assembly
	if not is_instance_valid(core) and is_instance_valid(asm):
		core = asm.owner_root(m)
	var hacker := 0.0
	if is_instance_valid(asm) and is_instance_valid(core):
		for e in asm.abilities:
			var ab = e["ability"]
			if not (ab is Abilities.Hacker):
				continue
			# 只算守方那一组的黑客：它的 owner_root 必须是守方核心。
			# 被攻方黑掉的模块 owner_root 已是攻方核心，天然被排除；
			# 强制对接时焊在你车里的敌方黑客 owner_root = 敌核心，也一并排除。
			if asm.owner_root(e["module"]) != core:
				continue
			hacker += float(ab.power)
	return (HIJACK_SHRUG * float(_subtree_size(m)) + hacker * HACKER_RESIST_K) / HIJACK_TIME \
		* clampf(m.hp / m.def.hp, 0.0, 1.0)


## 我这一侧把条推满了：target 归我。
##   我攻 → 夺下它（核心则 disable；模块则改写归属，下游子树跟着走）。
##   我守 → 只是守住：给它一个 k 秒锁，**不反夺攻方**（双方同一套规则）。
func _duel_win(d: Duel) -> void:
	var target = d.target
	var foe = d.attacker
	if d.is_attack():
		_close_duel(d)
		_capture(target)
		return
	_close_duel(d)
	if is_instance_valid(player_assembly):
		player_assembly.intrusions.erase(d.entry)
	# D12 守方反推满：成功守住后，被保护的那块模块得到一个 k 秒锁。
	_grant_k_lock(target, _live_core_of(player_assembly) if is_instance_valid(player_assembly) else null)
	# 打退了就让它喘一会儿：否则下一帧它又把链路挂回来，这场"赢"没有意义。
	if is_instance_valid(foe):
		_hack_ai_cd[foe] = HACK_AI_BACKOFF
	_hint = "守住了这次夺取 · %s 获得 %.0f 秒锁" % [
		module_name(target) if is_instance_valid(target) else "目标", HACK_K_LOCK,
	]


## 这一场输了：target 归对方。
##   我攻 → 这次进不去，目标上锁（不丢自己的东西，也绝不反被夺）。
##   我守 → 那块模块被对方拿走；拿的是核心就是整车失控。
func _duel_lose(d: Duel) -> void:
	var me = player_assembly
	var target = d.target
	var entry = d.entry
	if d.is_attack():
		var guard = _duel_defender_core(d)
		_grant_k_lock(target, guard)
		_close_duel(d)
		if is_instance_valid(guard) and is_instance_valid(guard.assembly):
			_hack_ai_cd[guard.assembly] = HACK_AI_BACKOFF
		_hint = "进攻失败 · %s 获得 %.0f 秒锁（你的东西不受影响）" % [
			module_name(target) if is_instance_valid(target) else "目标", HACK_K_LOCK,
		]
		return
	# 赢家得是**一颗核心**：写父指针时 target 必须挂到一颗核心上，owner_root 上溯才归敌方。
	var winner = _attacker_core(d)
	_close_duel(d)
	if not is_instance_valid(me):
		return
	# 被夺的是核心：整车失控（disable，不摧毁），车由对方的核心开走。
	# 找不到赢家时**绝不退化成丢核心**——那会把"丢了块模块"升级成"丢车"。
	if not is_instance_valid(target) or target == me.controller_module:
		if me.controller_module == null:
			return
		lifecycle.disable_core(me, me.controller_module)
		# 赢的一方接手对接契约：这场网络对抗的输家把"发起方"的身份也一并交出去
		_transfer_dock_contract(me.controller_module, winner)
		_hint = "网络对抗失败 · 你的核心被夺走，车正被对方开走"
		return
	if not is_instance_valid(winner):
		_hint = "争夺失败 · 找不到接手的核心，%s 暂时不动" % module_name(target)
		return
	# 被夺的模块改归赢家（D4）：写父指针 = 攻方核心，owner_root 上溯即归敌方。
	# 它立刻不听你的（能力登记只认写入者），"替敌人出力"由模块自解析输入口实现。
	target.connected_by = winner
	# 这一场结算完，打进它身上的那条关系也跟着结束：不会立刻用"没有目标"的
	# 状态再推一遍把别的模块也吃掉。想继续打，得由它重新发起。
	if entry != null:
		me.intrusions.erase(entry)
	me.bake(me.modules)
	_hint = "争夺失败 · %s 被夺走，现在听敌人的" % module_name(target)


## 某台车上还活着的核心（没有就 null）。被夺模块的归属、契约转移都必须落在核心上。
func _live_core_of(asm):
	if not is_instance_valid(asm):
		return null
	if asm.controller_module != null and asm.controller_module.def.is_core and asm.controller_module.is_live():
		return asm.controller_module
	for m in asm.modules:
		if m.def.is_core and m.is_live():
			return m
	return null


## 攻方那一侧的核心：正常是敌方装配体的活核心；
## 焊在我车上的登舰核心没有独立装配体，它自己就是攻方核心。
func _attacker_core(d: Duel):
	var a = d.attacker
	if not is_instance_valid(a):
		return null
	if a.get("def") != null:
		return a
	return _live_core_of(a)


## 被夺走的模块替敌人出力：不需要单独的驱动逻辑。
## 一块模块归谁，由 `signal_source` 溯源；推进器按**写入者**登记，
## 每块模块只解析自己的输入口——强制对接进来的敌车因此仍然按它自己核心的输出出力，
## 和我的输入顶在一起。这里只保留"归属换了会怎样"的那条提示。



## 拔河赢了就接手对接契约：原本由败方发起的那几组，改记在赢家的核心名下。
## 契约的意义是"谁有权解除"，所以控制权转移必须连契约一起转——
## 否则会出现"我制服了它，却因为接头是它发起的而永远拆不下来"。
func _transfer_dock_contract(from_core, to_core) -> void:
	if not is_instance_valid(player_assembly) or from_core == null or to_core == null:
		return
	for i in player_assembly.dock_by.size():
		if player_assembly.dock_by[i] == from_core:
			player_assembly.dock_by[i] = to_core


## 被夺下来的炮**归你了**：和本车武器同一套操作——鼠标瞄准、左键开火。
## **炮身不转**：固定炮本来就不会转向，模块姿态永远贴齐它所在的车体
## （转过一次就会跟相邻模块错位）。准星只决定子弹往哪飞，不决定炮身朝哪。
##
## `connected_by` 指向我方核心、却还挂在别人车上，就是这套逻辑接手的条件。
## 归属一回到原车主、或那台车核心被废 / 被夺，立刻停手。
func _captured_gun_step(delta: float) -> void:
	if not is_instance_valid(player_assembly):
		return
	var me = player_assembly
	var my_core = me.controller_module
	if not is_instance_valid(my_core):
		return
	var aim: Vector2 = get_global_mouse_position()
	for a in assemblies:
		if not is_instance_valid(a) or a == me:
			continue
		for m in a.modules:
			# 归属权由拓扑推导：写入者必须是我方核心，且那条链路 / 物理连接仍成立。
			# 有核心不等于有无线，光有父指针也不会响——`signal_source`（owner_root）会把断链的夺取判成无效。
			if not m.is_active() or a.signal_source(m) != my_core:
				continue
			var w = _weapon_ability(m)
			if w == null or w.current_bullet() == null:
				continue
			# ① 冷却 + 扳机：按住左键就按它自己的射速连发
			var left: float = float(m.get_state(&"captured_gun_cd", 0.0)) - delta
			if left > 0.0:
				m.set_state(&"captured_gun_cd", left)
				continue
			# 扳机读**这块炮自己的轴**（写入者是我方核心 → 我的槽位帧），
			# 不读本车 input_frame：那等于"整块刚体一个扳机"，强制对接时会串。
			var firing: bool = bool(a.module_axes(m)["fire"])
			if not firing:
				continue
			var xf: Transform2D = a.global_transform * m.local_xform
			var muzzle: Vector2 = xf * w.muzzle_offset
			var dir: Vector2 = (aim - muzzle).normalized()
			if dir == Vector2.ZERO:
				continue
			var pellets: int = maxi(w.pellets, 1)
			var bdef2: ModuleDef = w.current_bullet()
			# 与 Weapon._shoot 同一条规则：弹丸各自有碰撞体，不能同点出膛
			# （弹丸结构血量极低，初始重叠会当场打成 disabled，伤害判定作废）。
			var pellet_gap: float = Abilities.Weapon.pellet_step(bdef2)
			for i in pellets:
				var off := 0.0
				if pellets > 1:
					off = lerpf(-w.spread_deg, w.spread_deg, float(i) / float(pellets - 1))
				else:
					off = randf_range(-w.spread_deg, w.spread_deg)
				var d2: Vector2 = dir.rotated(deg_to_rad(off))
				# 豁免谁由**控制权**决定，不看固定写死的值（见 `_bullet_ignored`）
				bus.bullet_requested.emit(muzzle + d2 * (pellet_gap * float(i)), d2, w.bullet_speed,
					bdef2, my_core.faction, _bullet_ignored(m, a, my_core), 0.0)
			m.set_state(&"captured_gun_cd", w.cooldown)
			a.mark_noise()


## 这一发子弹把谁当"己方"。
## 判据是**控制权**而不是整块刚体：强制对接/夺炮之后敌我同体，
## 按刚体豁免会让焊上来的敌件变成无敌；按"谁写得动这块"才能打穿该打的、放过不该打的。
## 返回 {body, core}：body 只用来把出膛点推出轮廓，core 决定伤害豁免。
const CAPTURED_GUN_HITS_HOST := true

func _bullet_ignored(m, host, shooter_core):
	var writer = host.signal_source(m)
	if CAPTURED_GUN_HITS_HOST and (writer == null or writer != host.control_core()):
		return {"body": host, "core": shooter_core}
	return {"body": host, "core": host.control_core()}


## 模块上第一个会打子弹的能力（没有就返回 null）。
func _weapon_ability(m):
	for ab in m.def.abilities:
		if ab is Abilities.Weapon:
			return ab
	return null


## 敌方登舰：参数来自模块上的 `Abilities.BoardingAI`，行为放在这里才有世界视野。
##   ① 还没焊上：朝玩家开过来，距离够了就**以自己为发起方**强制对接（玩家按 G 解不开）；
##   ② 焊上之后：按 tap_hz 敲玩家的核心——和你连打 K 是同一条公式的两个方向。
## 它自己的抵抗仍走 `_hijack_pull`：没有黑客模块就只有基础档，所以你手够快就能反过来制服它。
func _foe_boarding_step(delta: float) -> void:
	var me = player_assembly
	if not is_instance_valid(me):
		return
	# ① 自由状态的登舰者：追最近的玩家（P 控目标速度，避免过冲）
	for a in assemblies:
		if not is_instance_valid(a) or a == me or a.modules.is_empty():
			continue
		var ai = _boarding_ai(a)
		if ai == null or not a.has_active_core():
			continue
		var dir: Vector2 = me.global_position - a.global_position
		var dist := dir.length()
		if dist > 1.0:
			var want: Vector2 = dir / dist * float(ai.speed)
			a.apply_central_force((want - a.linear_velocity) * a.mass * 3.0)
		if _surface_gap(me, a) <= 60.0:
			if bake.merge(me, a, true, a):
				_hint = "被登舰：对方强制对接，你解不开（右键选中它的核心再连打 K 制服）"
	# ② 已经焊上来的登舰核心：两根条各算各的——它敲你的那条挂在你核心上，
	#    你要制服它的那条挂在它自己身上（要右键选中它再连打 K）。
	foe_core = _boarding_core_aboard()
	foe_tap_hz = 0.0
	if foe_core == null:
		return
	for e in me.abilities:
		if e["module"] == foe_core and e["ability"] is Abilities.BoardingAI:
			foe_tap_hz = float(e["ability"].tap_hz)
	# ③ 你已经输了：它接手驾驶，把你的车开走（控制源已经换了，你按什么它都不听）
	if me.controller_module == null or not me.controller_module.is_live():
		var want: Vector2 = Vector2(HIJACK_TOW_SPEED, 0.0)
		me.apply_central_force((want - me.linear_velocity) * me.mass * 2.5)


## 某台装配体上的登舰 AI 参数（没有就 null）。
func _boarding_ai(asm):
	for m in asm.modules:
		if not m.is_active():
			continue
		for ab in m.def.abilities:
			if ab is Abilities.BoardingAI:
				return ab
	return null


## 已经焊在本车里、还活着、且不是本车控制核心的登舰核心。
func _boarding_core_aboard():
	var me = player_assembly
	if not is_instance_valid(me):
		return null
	for m in me.modules:
		if m == me.controller_module or not m.is_live() or not m.def.is_core:
			continue
		for ab in m.def.abilities:
			if ab is Abilities.BoardingAI:
				return m
	return null


## 世界坐标下面是哪一块模块（不在任何模块上就 null）。
## 只做几何判定：点要换到模块自己的局部坐标里再判多边形，跟渲染/碰撞无关。
func module_at(p: Vector2):
	for a in assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			var local: Vector2 = m.local_xform.affine_inverse() * a.to_local(p)
			if Geometry2D.is_point_in_polygon(local, m.def.polygon):
				return m
	return null


## 某块模块的显示名（内容层给的名字，没登记就退回 id）。
func module_name(m) -> String:
	if not is_instance_valid(m):
		return ""
	return DemoDefs.name_of(m.def)


## 这个目标还有没有"打得到它的通道"：贴身焊着的永远算，远处的必须还有一条活链路。
## 链路一断（打掉无线模块 / 开出 620 / 目标死）这场对抗就失去物理依据，
## 条子按原规则回落，而不是"对着一条已经断掉的线继续敲"。
## 无线跳板（B3/D2′）：目标是一块无线模块、且它的正常配对对端已被我夺下，也算有通道。
## 这个目标还有没有"打得到它的通道"：贴身焊着的永远算，远处的必须有一条**我发起的**活链路。
## **单向**：它渗透我的无线模块是它的事，我不能拿同一条信道反渗透回去；
## 要反击就得用自己的黑客模块另建一条（按 U），或者贴上去强制对接。
## 链路一断（打掉无线模块 / 开出 620 / 目标死）这场对抗就失去物理依据，
## 条子按原规则回落，而不是"对着一条已经断掉的线继续敲"。
## 无线跳板（B3/D2′）：目标是一块无线模块、且它的正常配对对端已被我夺下，也算有通道。
func _target_reachable(m) -> bool:
	if not is_instance_valid(m) or not m.is_live():
		return false
	var asm = m.assembly
	if not is_instance_valid(asm):
		return false
	if not is_instance_valid(player_assembly):
		return false
	if asm == player_assembly:
		return true
	return asm.has_intrusion_from(player_assembly) or _springboard_reachable(m)


## 跳板通道（B3/D2′）：m 是一块无线模块，它有一条正常配对 peer，
## 且那个 peer 已被我夺下（owner_root == 我方核心）、且那条入侵链路仍成立。
func _springboard_reachable(m) -> bool:
	if not is_instance_valid(m) or m.def.bank_size <= 0:
		return false
	var peer = m.get_state(&"peer", null)
	if not is_instance_valid(peer) or peer == m:
		return false
	var pasm = peer.assembly
	if not is_instance_valid(pasm):
		return false
	var my_core = player_assembly.controller_module if is_instance_valid(player_assembly) else null
	if my_core == null:
		return false
	return pasm.owner_root(peer) == my_core and pasm.has_intrusion_from(player_assembly)


## 跳板攻击落盘：目标靠链式信道（我的入侵 → 被夺无人机 → 它的正常配对）打得到时，
## 在开打前把它固化成一条直接入侵，让夺取边的 connected_by 能在 bake 里被保留。
func _ensure_attack_channel(m) -> void:
	var asm = m.assembly
	if not is_instance_valid(asm) or asm == player_assembly:
		return
	if asm.has_intrusion_from(player_assembly):
		return
	if _springboard_reachable(m):
		asm.add_intrusion(player_assembly)


## 停手 / 接回：只关掉**我这一侧的出力**（自动抵抗 + 敲 K），条子和进度都不动。
## 停手是模块级的：这块模块上的那一条不再吃我的算力，别的场不受影响。
## 进攻场不能停（说好的不可反悔）；守核心和守别的模块一样能停——停手不带任何结算。
func _toggle_defense(d: Duel) -> void:
	if d.is_attack():
		_hint = "进攻已经开始 · 要么推满，要么被对方推满（目标上锁），不能取消"
		return
	d.engaged = not d.engaged
	if d.engaged:
		_hint = "接回出力 · %s 的抵抗恢复" % module_name(d.target)
		return
	_hint = "已停手 · %s 这条不出抵抗、按 K 也不算（条子和进度都留着）" % module_name(d.target)


## 可夺取候选（frontier）：已归我方节点的物理邻接中、仍属于敌方的节点。
## 用在强制对接 / EMP 断链 / 夺取推进时计算下一格可夺目标。
## 无线跳板：被夺下的无线模块若还带着一条正常配对，对端无线模块也补进候选（B3/D2′）。
func _capture_frontier(asm) -> Array:
	var me = player_assembly.controller_module if is_instance_valid(player_assembly) else null
	if me == null:
		return []
	var out := {}
	for m in asm.modules:
		if asm.owner_root(m) != me:
			continue
		for wr in m.links:
			var n = wr.get_ref()
			if n == null or out.has(n):
				continue
			if asm.owner_root(n) == me:
				continue
			out[n] = true
		var peer = m.get_state(&"peer", null)
		if is_instance_valid(peer) and peer != m and not out.has(peer):
			var pasm = peer.assembly
			if is_instance_valid(pasm) and pasm.owner_root(peer) != me:
				out[peer] = true
	return out.keys()


## 夺取胜利时被夺模块要挂到的「攻方对应模块」（D4），不是直接挂核心：
## - 强制对接：贴住它的捕获模块（capture_anchor，seam 的 host_module）；
## - 电子战：我方的黑客模块（没有黑客模块退回无线模块）；
## - 都拿不到才退回核心（兜底，正常流程走不到）。
func _capture_anchor(core) -> Variant:
	if core.assembly == player_assembly and is_instance_valid(player_assembly.capture_anchor):
		return player_assembly.capture_anchor
	var hack = _live_hacker_module(player_assembly)
	if hack != null:
		return hack
	var wl = player_assembly.wireless_module()
	if wl != null:
		return wl
	return player_assembly.controller_module


## D12 攻方是否还有发起能力：捕获锚点 / 黑客模块 / 无线模块（兜底核心）都得 is_active。
## 被 EMP 打满（is_active 假）或 disabled 即失效，正在进行的对抗要当场中断。
func _attack_anchor_active() -> bool:
	if not is_instance_valid(player_assembly):
		return false
	if is_instance_valid(player_assembly.capture_anchor):
		return player_assembly.capture_anchor.is_active()
	var hack = _live_hacker_module(player_assembly)
	if hack != null:
		return hack.is_active()
	var wl = player_assembly.wireless_module()
	if wl != null:
		return wl.is_active()
	return is_instance_valid(player_assembly.controller_module) \
		and player_assembly.controller_module.is_active()


## D12 攻方失效（对称侧）：敌方黑客/无线模块被 EMP 打满或 disabled 时，
## 它发起的入侵对抗要当场中断。
func _foe_anchor_active(foe) -> bool:
	if not is_instance_valid(foe):
		return false
	var hack = _live_hacker_module(foe)
	if hack != null:
		return hack.is_active()
	var wl = foe.wireless_module()
	if wl != null:
		return wl.is_active()
	return foe.has_active_core()


## 读条满：核心被**禁用**（不摧毁、不掉血）。
## - 强制对接组：敌核心一 disable，它那棵逻辑树自动失根 → 本车控制核心接管，不用再对接一次；
## - 无线链路目标：整块失去控制源 → 变成普通无核件，按 F 可整块捡走。
func _capture(core) -> void:
	var asm = core.assembly
	if not core.def.is_core:
		# 模块级入侵（D4）：只改写**这一块**的父指针，它下游的整棵子树随之一并归攻方
		# （子树仍沿 connected_by 挂它下面，它换根，整棵自动跟着换）。
		# 定版：挂到「攻方对应模块」（捕获 / 黑客模块），不是核心——挂核心时打爆
		# 捕获/黑客模块抢不回被夺模块（锚点不是那个可被击毁的模块）。
		# D2′ Scope 推进（frontier）：夺下这一块后，把它物理邻接里仍属敌方的节点补进候选。
		core.connected_by = _capture_anchor(core)
		asm.bake(asm.modules)
		# D2′ Scope 统一记在玩家身上（可同时覆盖强制对接组、无线入侵树与跳板目标）。
		player_assembly.capture_scope = _capture_frontier(asm)
		_hint = "已入侵模块 %s（连同下游子树）· 它不再听原车主的" % core.def.id
		return
	var n := 1
	if asm == player_assembly:
		# D10：核心被夺（disable）后它那棵树自动失根（失效让位），无需手动清归属。
		lifecycle.disable_core(asm, core)
		# 契约跟着胜利走：它发起的对接现在记在你名下（否则你制服了它却拆不下来）
		_transfer_dock_contract(core, asm.controller_module)
		_hint = "敌方核心已制服 · 这一组现在归你控制"
	else:
		n = 0
		for m in asm.modules:
			if m.has_active_core():
				lifecycle.disable_core(asm, m)
				n += 1
		# 不清 intrusions：攻根时核心往往已是光杆司令（子树早被逐格夺走），
		# 它的 disable 只该摘掉它自己，不该把已经挂在我黑客模块下的模块一起丢掉。
		# 关系的自然失效交给 `_tick_intrusion`（超距 / 无线模块被打坏才算断）。
		_hint = "核心已禁用 ×%d（攻根）· 已夺模块仍归你 · 剩余无主块可按 F 捡走" % n


## 可对接候选：有模块、没有活跃核心、不是玩家自己、不是自己身上的盾、
## 且没有被无线配对占用。配对是独占的：已被别人遥控的装配体（敌方僚机等）
## 在信号层不属于"自由件"，既不能对接、也不能被第三方配对。
func _docking_candidates() -> Array:
	var out: Array = []
	for a in assemblies:
		if not is_instance_valid(a) or a == player_assembly:
			continue
		if _shield_asms.has(a):
			continue
		if a.remote_host != null:
			continue
		if a.modules.is_empty():
			continue
		if a.has_active_core():
			continue
		out.append(a)
	return out


## 手动无线配对 / 入侵链路的**开关**：只写两块无线模块的 peer，或目标的 intrusions 条目，
## 不改拓扑。资格与对接同构——发起方必须有活跃核心；被连方必须当前没有控制源（无核且没被别人连）。
## 有核且通道空着的装配体建立的是**入侵链路**：只给强夺读条当依据，不改控制权。
##
## **U 是"离我最近那一台"的开关，不是全局的连/断**：
##   靠近 A 按 U = 连 A；再靠近 B 按 U = 连 B（不会顺手把 A 撤掉）；回到 A 旁边按 U 才撤 A。
## 鼠标指着某一台时以它为准（精确操作），指不到才按距离挑最近的一台。
func _try_wireless_link() -> void:
	if not is_instance_valid(player_assembly):
		return
	if not player_assembly.has_active_core():
		_link_log("没有活跃核心，不能发起无线配对")
		return
	var host_wl = player_assembly.wireless_module()
	if host_wl == null:
		_link_log("本车没有无线模块")
		return
	var aimed = _assembly_at(get_global_mouse_position())
	if is_instance_valid(aimed) and aimed != player_assembly:
		_toggle_link_with(aimed, host_wl)
		return
	var target = _nearest_link_candidate()
	if target == null:
		_link_log("附近没有可操作的无线目标")
		return
	_toggle_link_with(target, host_wl)


## 最近的可操作对象：我建的链、已配对、空闲件、能入侵的车**一视同仁**，只按距离排。
## 分类优先在这里是有害的：撤销一旦排在全局最前，"靠近 B 建 B"就会变成"撤掉 A"。
func _nearest_link_candidate():
	var best = null
	var best_d := INF
	for a in assemblies:
		if not is_instance_valid(a) or a == player_assembly or a.modules.is_empty():
			continue
		# 我建过链的也算候选——哪怕它的无线模块已经废了，这条关系仍然要能撤
		if a.wireless_module() == null and a.intrusion_from(player_assembly) == null:
			continue
		var d: float = player_assembly.global_position.distance_to(a.global_position)
		if d < best_d:
			best_d = d
			best = a
	return best


## 对某一台执行一次连 / 断。返回 true = 这一下已经被无线逻辑吃掉。
func _toggle_link_with(a, host_wl) -> bool:
	var wl = a.wireless_module()
	# ① 我建的入侵链 → 撤销
	if a.intrusion_from(player_assembly) != null:
		_erase_my_intrusion(a)
		return true
	# ② 已经配对的无线链路 → 断开
	if wl != null and wl.get_state(&"peer", null) == host_wl:
		a.unpair_wireless()
		_link_log("已断开无线链路")
		return true
	# ③ 空闲无核件 → 配对
	if wl != null and not a.has_control_source() and wl.get_state(&"peer", null) == null:
		if player_assembly.pair_wireless(wl):
			_link_log("已配对无线链路")
		else:
			_link_log("配对失败：对方的无线模块不可用")
		return true
	# ④ 有控制源（核心 / 正常配对遥控）→ 建强制入侵链（D11，跳板）。
	# **只有这一支属于电子战**：②③ 的配对/解链是遥控驾驶（无核件配对后直接当车开），
	# 内容层屏蔽电子战时它们必须照常工作，否则母舰这类战利品永远开不走（§25.17）。
	if _ew_blocked():
		_link_log(EW_BLOCK_HINT)
		return true
	if wl == null:
		_link_log("这台车没有可用的无线模块")
		return true
	if not a.has_control_source():
		_link_log("这台车没有控制源，也不接受配对")
		return true
	# 渗透信道是**单向**的：它可能正用它的黑客模块打我，但那条信道不能反过来用。
	# 要反击就得用我自己的黑客模块另建一条——这是"没有黑客只能防守"的落点。
	if not _has_live_hacker(player_assembly):
		_link_log("没有黑客模块：建不了渗透信道（只能防守）")
		return true
	if a.intrusion_from(player_assembly) != null:
		_link_log("这条信道已经在了（再按 U 是解除）")
		return true
	var d: float = player_assembly.global_position.distance_to(a.global_position)
	if d > LINK_PICK_RANGE:
		_link_log("太远了（%.0f / %.0f）：开近一点再按 U" % [d, LINK_PICK_RANGE])
		return true
	a.add_intrusion(player_assembly)
	# D2 起手点：电子战只能先夺被配对的无线模块。
	player_assembly.capture_scope = [wl]
	_link_log("入侵链路已建立 · 连打 K 推进 · 再按 U 解除")
	return true


## 撤销**我**打在某台车上的那条入侵关系。别的关系（别人的、它打我的）一概不动。
func _erase_my_intrusion(a) -> void:
	var entry = a.intrusion_from(player_assembly)
	if entry == null:
		return
	a.intrusions.erase(entry)
	# D8/D11.3 断链回原主：夺取边不再有入侵依据，重建时按物理邻接溯回原树。
	a.refresh_links()
	# D2′ 信道断 → 攻击 fail、Scope 清空。
	if is_instance_valid(player_assembly):
		player_assembly.capture_scope = []
	_link_log("已解除我方发起的入侵链路")


## 世界点 → 那一块模块所属的装配体（点空地返回 null）。
func _assembly_at(world_pos: Vector2):
	var m = _module_at(world_pos)
	return m.assembly if is_instance_valid(m) else null


## 链路操作日志：每次按 U 都留一行，成功和"为什么没反应"都记。
## 排查"按了没反应"先看这里：屏幕上留最近几条，控制台 / 输出面板里有全部。
func _link_log(msg: String) -> void:
	_hint = msg
	print("[link] ", msg)
	_link_log_lines.append(msg)
	if _link_log_lines.size() > 4:
		_link_log_lines.remove_at(0)


## 解除最近一次合并进来的**整组**（严格后进先出）。
## 多模块一起接上来的，就一起拆下去，不逐个拆。
func _try_undock() -> void:
	if not is_instance_valid(player_assembly):
		return
	if player_assembly.dock_groups.is_empty():
		_hint = "没有可解除的模块"
		return
	# 对接是发起方的契约：被并进来的一方解不开（对手也一样，反之亦然）。
	if not player_assembly.dock_by.is_empty() \
			and player_assembly.dock_by.back() != player_assembly.controller_module:
		_hint = "这份对接不是你发起的，你解不开"
		return
	# 发起方的核心被 disable 之后契约锁死：拆不开，也不能再对接新的
	if not player_assembly.controlled:
		_hint = "你的核心已经瘫痪，接头锁死，解不开"
		return
	var n: int = player_assembly.dock_groups.back().size()
	# 导弹"解除即发射"必须先有锁定。锁定从面板接线来，不自动去问雷达：
	# 没接线的导弹就是一块死重，按 G 只会拒绝，不会瞎飞。
	# 读锁定必须在拆分前做完——拆完模块到了新刚体上，覆盖表跟着旧刚体留在玩家这边。
	var group: Array = player_assembly.dock_groups.back()
	var targets := {}
	for m in group:
		if not is_instance_valid(m) or not player_assembly.modules.has(m):
			continue
		if _missile_carrier(m) == null:
			continue
		var t = player_assembly.lock_target(m, &"lock")
		if t == null:
			_hint = "导弹没有锁定目标：在面板把 m1_missile·lock 接到 r1_radar·aim_point"
			return
		targets[m] = t
	var nb = bake.undock_last(player_assembly)
	if nb != null:
		assemblies.append(nb)
		_hint = "已解除 %d 个模块" % n
		# 它提供的输出原本在给别的模块供料的话，那些输入槽已经被自动恢复成默认了
		if player_assembly.last_released > 0:
			_hint += "（%d 路输入已恢复默认）" % player_assembly.last_released
		var fired := _launch_missiles(nb, targets, player_assembly)
		if fired > 0:
			var ids: Array = []
			for m in targets.keys():
				ids.append(String(targets[m].def.id))
			_hint = "导弹已发射 ×%d → %s" % [fired, ", ".join(ids)]
	else:
		_hint = "解除失败"
	# 拆下来的整块保持连在一起：无核 = 无归属、不可控，不是解体。


## 模块上的挂载态导弹能力，没有则 null。
func _missile_carrier(m):
	for a in m.def.abilities:
		if a is Abilities.Missile:
			return a
	return null


## 把解除出来的挂载态导弹换成飞行态弹体：生成一颗新弹、把老模块析构。
## 导弹自己不会飞——它没有核心，失控分量不读输入；飞行体是独立的弹道体，
## 速度从 0 起步，靠 Homing 每帧加速并把方向拧向发射瞬间锁定的目标。
func _launch_missiles(group_body, targets: Dictionary, launcher) -> int:
	var fired := 0
	for m in group_body.modules.duplicate():
		var carrier = _missile_carrier(m)
		if carrier == null or carrier.launched_def == null:
			continue
		var world_xf: Transform2D = group_body.global_transform * m.local_xform
		var shot := bake.spawn_component([{
			"def": carrier.launched_def,
			"xform": Transform2D.IDENTITY,
			"faction": m.faction,
		}])
		shot.global_transform = world_xf
		shot.linear_velocity = Vector2.ZERO
		shot.angular_velocity = 0.0
		# 发射点在母车外壳边上：刚分离时它会先蹭到自己人。给它和母车、和拆下来的
		# 那个空壳加碰撞例外，否则第一帧就自撞、自己先被打成残骸，根本飞不出去。
		if is_instance_valid(launcher):
			shot.add_collision_exception_with(launcher)
		if is_instance_valid(group_body):
			shot.add_collision_exception_with(group_body)
		# 锁定在发射瞬间复制过去：之后雷达解锁或改锁都不影响已经飞出去的弹
		for a in shot.modules[0].def.abilities:
			if a is Abilities.Homing:
				a.target_module = targets.get(m, null)
				a.accel = carrier.accel
				a.max_speed = carrier.max_speed
				a.turn_rate = carrier.turn_rate
		assemblies.append(shot)
		group_body.remove_module(m)
		fired += 1
	if fired > 0 and group_body.modules.is_empty():
		lifecycle.destroy(group_body)
	return fired


## H 打一下：先打成残骸，再打才彻底消失。两段血量分别验证。
## `body` 为空 = 焦点玩家（本地按键）；服务端执行远端命令时显式传那台车。
func _hurt_first_module(body = null) -> bool:
	var asm = body if is_instance_valid(body) else player_assembly
	# 通用语义是"在自己身上试残骸/修复"，所以打的是玩家自己的第一块。
	# 阶段 9 要验的却是"打瘫脚本模块后 UAV 只剩惯性"——这里必须打那台 UAV 的核心，
	# 否则按 H 会把玩家自己打成残骸（用户实测踩过）。
	if TEST_STAGE == 9 and is_instance_valid(_orbit_uav) and not _orbit_uav.modules.is_empty():
		var u = _orbit_uav.modules[0]
		if u.state == Types.State.ACTIVE:
			lifecycle.damage(_orbit_uav, u, u.hp + 1.0)
		else:
			lifecycle.damage(_orbit_uav, u, u.wreck_hp + 1.0)
		if u.state == Types.State.WRECK:
			_hint = "UAV 脚本模块打成残骸：整机失控，只剩惯性"
		elif u.state == Types.State.DESTROYED or not _orbit_uav.modules.has(u):
			_hint = "UAV 脚本模块彻底消失：整机失控"
		return true
	if not is_instance_valid(asm) or asm.modules.is_empty():
		return false
	var m = asm.modules[0]
	if m.state == Types.State.ACTIVE:
		lifecycle.damage(asm, m, m.hp + 1.0)
		_hint = "%s 被打成残骸（可修）" % m.def.id
	else:
		lifecycle.damage(asm, m, m.wreck_hp + 1.0)
		_hint = "%s 彻底消失" % m.def.id
	return true


func _repair_first_module(body = null) -> bool:
	var asm = body if is_instance_valid(body) else player_assembly
	if not is_instance_valid(asm):
		return false
	for m in asm.modules:
		if m.state == Types.State.WRECK:
			if lifecycle.repair(asm, m):
				_hint = "已修复 %s" % m.def.id
				return true
	_hint = "没有需要修复的模块"
	return false


## 触发监听该按键的载具能力。
func _use_ability(key: int) -> void:
	if not is_instance_valid(player_assembly):
		return
	var n: int = player_assembly.try_abilities(key)
	if n > 0:
		_hint = "能力触发 ×%d" % n
	else:
		_hint = "该键没有对应能力"


## 玩家车上的近防塔（`TurretAI` + `projectile_only`）。没装就返回空数组。
## 按能力找而不是按 def.id：近防塔是内容层装上去的，引擎不该记住它叫什么。
## `body` 为空 = 焦点玩家；服务端执行远端命令时显式传那台车。
func _ciws_turrets(body = null) -> Array:
	var out: Array = []
	var asm = body if is_instance_valid(body) else player_assembly
	if not is_instance_valid(asm):
		return out
	for m in asm.modules:
		for ab in m.def.abilities:
			if ab is Abilities.TurretAI and ab.projectile_only:
				out.append(ab)
	return out


## V：近防塔总开关。关掉只是不扣扳机——锁定、换弹、炮管转向照常，
## 所以重新打开时不用等冷却，也不会因为"关着的这段时间漏了一发"而丢锁。
func _toggle_ciws(body = null) -> bool:
	var list := _ciws_turrets(body)
	if list.is_empty():
		_hint = "本车没有近防塔可切"
		return false
	var on: bool = not bool(list[0].enabled)
	for ab in list:
		ab.enabled = on
	_hint = "近防塔 %s（V 切换）" % ("开" if on else "关")
	return true


## X：切换对空/对地。对空是武器能力——没装对空武器的车按了不会有反应。
func _toggle_aa(body = null) -> bool:
	var asm = body if is_instance_valid(body) else player_assembly
	if not is_instance_valid(asm):
		return false
	var n: int = asm.try_abilities(KEY_X)
	if n > 0:
		_hint = _plane_hud_text().strip_edges()
		return true
	_hint = "本车没有可切换的武器（对空是武器能力）"
	return false


## 右键：点中目标交给雷达锁定；点空白则下一条指挥命令（W2）。
## 点空白会顺手解锁雷达——继续对着旧目标自动开火，和"去那儿"是冲突的意图。
## 内容层的两个屏蔽开关（DESIGN §18.6）。`caps` 为 null = 全开。
func _ew_blocked() -> bool:
	return caps != null and caps.block_electronic_warfare


func _dock_blocked() -> bool:
	return caps != null and caps.block_docking


## 玩家的可见范围（DESIGN §19）。**开关同时决定敌人 AI 的口径**：
## 关掉它 = 玩家全图可见 + 敌人全知，不存在"只有一方被蒙住"的中间态。
func vision_limited() -> bool:
	return caps == null or caps.limit_player_vision


## 每帧重算一次可见多边形，交给黑幕层。眼睛取质心，跟着车走。
## 黑幕上一帧用的朝向 / 是否已经算过一次。
## 黑幕的开销不在"算多边形"而在"重画一整屏"：玩家不动时完全没必要每帧重画，
## 所以只有眼睛移动超过 0.75px 或朝向转了 >0.012rad 才重算 + 重绘。
var _fog_facing := Vector2.ZERO
var _fog_ready := false
## 黑幕按 30Hz 更新（每两帧一次）。一帧全屏填充的开销远大于它带来的信息量，
## 而 60fps 下每步边界只挪 2~3px，肉眼看不出来。
## **自适应预算（2026-12-21 性能批，业界 cap-recompute-budget 同款）**：
## 上次"算多边形"超过预算时自动降低更新频率（30→20→15Hz），
## 算得快就恢复 30Hz——复杂关卡不拖帧，简单关卡不牺牲手感。
var _fog_tick := 0
var _fog_div := 2


func _update_player_vision(delta: float) -> void:
	if _fog == null:
		return
	# 视野是**本机玩家**的东西：单机/服务端是焦点那台车，联机客户端是 hello 分给我的那台。
	# 服务端从不替客户端算可见性——它只广播坐标，镜头与黑幕各端自己算。
	var car = _local_assembly()
	if not vision_limited() or not is_instance_valid(car) or _fog_debug_off:
		_fog.enabled = false
		_fog_ready = false
		_fog.queue_redraw()
		return
	if _perception == null:
		_fog.enabled = false
		return
	# 遮挡表：墙是静态的，每 0.5 秒扫一次场景树足够了
	_occluder_timer -= delta
	if _occluder_timer <= 0.0:
		_occluder_timer = 0.5
		_refresh_occluders()
	# 没有墙的场地（段的表为空）才会走物理回退，这时才需要空间状态
	if _perception.segments.is_empty():
		_perception.space = get_world_2d().direct_space_state
	# 自适应频率：奇数帧沿用上一帧的黑幕（间隔由上次计算耗时决定）
	_fog_tick += 1
	if _fog_ready and _fog_tick % _fog_div != 0:
		_fog.enabled = true
		return
	var eye: Vector2 = car.global_transform * car.center_of_mass
	# 方向性视野：正面最远、侧面中等、背面很短（角度余弦平滑衰减）。
	# 朝向取控制前向——不是车头贴图朝向，倒车/侧移时"看着哪"仍按操控方向算。
	var facing: Vector2 = car.get_control_forward()
	# 站着不动、也没转向时不重算也不重绘：黑幕是一整屏的绘制，省下来的是纯帧时间
	var moved: bool = not _fog_ready or _fog.eye.distance_to(eye) > 0.75
	var turned: bool = not _fog_ready or _fog_facing.angle_to(facing) > 0.012
	if moved or turned:
		var t0 := Time.get_ticks_usec()
		# 载具身高（z 轴，2026-12-21）：玩家视线从"驾驶舱"出发（车心地面高 + 身高），
		# 悬浮 > 机甲 > 履带 = 轮式——底盘类型直接决定黑幕能越过哪些遮挡。
		var player_eye: float = TerrainRulesScript.chassis_eye(car.chassis)
		_fog.poly = _perception.polygon(eye, _vision_radius, facing, 0.2, 1.5, player_eye)
		var poly_us := Time.get_ticks_usec() - t0
		_prof_poly_usec += poly_us
		# 自适应预算：>2.5ms 降到 20Hz，>4ms 降到 15Hz；算得快就回到 30Hz。
		_fog_div = 2 if poly_us < 2500 else (3 if poly_us < 4000 else 4)
		_fog.eye = eye
		# 暴露挖洞（2026-12-21，用户定义）：敌车车心在阴影里、但车顶高出遮挡面
		# 被看见（los_ok 到对方车顶高度）→ 在其外接圆处从黑幕挖一块亮区——
		# "太高了反而暴露位置"。低矮底盘在同一个位置不会暴露。
		_fog.holes = _expose_holes(car, eye, player_eye)
		# 涂黑范围必须**盖满整屏**，不能只到视野半径：滚轮能把镜头拉远（§25.17 ⑥），
		# 缩到最小时屏幕半对角会超出视野圆，那圈"超出视距"的地面就会露在黑的边上
		# ——看上去像"能看见视野之外的地形"。
		var half_diag: float = (get_viewport_rect().size * 0.5).length()
		_fog.radius = maxf(_vision_radius * 1.02, half_diag / maxf(_cam_zoom, 0.01) + 64.0)
		_fog_facing = facing
		_fog_ready = true
		_fog.queue_redraw()
	_fog.enabled = true


## 暴露洞列表：车心不可见、但车顶可见的敌对装配体，按外接圆挖亮区。
func _expose_holes(car, eye: Vector2, player_eye: float) -> Array:
	if _perception == null:
		return []
	var out: Array = []
	var iff: int = car.own_iff()
	for other in AssemblyBody._all_bodies:
		if other == car or not is_instance_valid(other) or other.is_ballistic:
			continue
		if not other.controlled or not other.is_hostile_to(iff):
			continue
		var p: Vector2 = other.global_transform * other.center_of_mass
		# 车心本来就被看见（亮区内）→ 不需要挖
		if _fog.poly.size() >= 3 and Geometry2D.is_point_in_polygon(p, _fog.poly):
			continue
		# 车顶可见性：与 AI 索敌同一个判据（los_ok，看对方车顶高度）
		var visible := false
		if _perception.nature != null:
			visible = TerrainRulesScript.los_ok(_perception.nature, eye, p,
				player_eye, TerrainRulesScript.chassis_eye(other.chassis))
		else:
			visible = not _perception.line_blocked(eye, p)
		if visible:
			out.append({"pos": p, "radius": other.clearance_radius()})
	return out


## 把场景里的 NatureBlocker 归并成"遮挡线段表"。
## 视线不逐矩形灌边：矩形先归并连通分量，每分量只灌**包络多边形**的轮廓——
## 砖墙分量内部的砖缝根本不进遮挡表，擦缝射线没有漏光机会（TerrainRules.rect_envelopes）。
## 用解析求交取代逐射线物理查询：成本从"每条射线一次物理查询"降到"射线 × 线段"的乘法，
## 这是这套视野能跑快的根本原因（见 `Perception.segments`）。
func _refresh_occluders() -> void:
	if _perception == null:
		return
	# 带高度表达的墙（max_height>0）不进 2D 墙段表：它们在 NatureStack 里有
	# 随血量缩放的高度层，黑幕走地形遮挡（los_block_t）才是 hp 精确的——
	# 2D 投影不认识高度，半血墙（顶 < 眼高）和矮墙会被误挡。
	# 无高度的墙（边界墙/脚本墙）与低障碍保持 2D 表（旧行为，零回归）。
	var plain_rects: Array = []
	for c in get_children():
		if c is NatureBlocker and c.max_height <= 0.0:
			plain_rects.append(c.rect)
	_perception.set_segments(TerrainRulesScript.rect_envelopes(plain_rects))
	# 墙表变了（墙被打掉/新增），黑幕必须重算一次，不能等玩家移动
	_fog_ready = false


## 场上所有 Nature 阻挡块（世界坐标矩形）。
## 玩家视野、AI 视野、调试图层都从这里取，避免各自扫一遍场景树扫出不一致的墙表。
func nature_rects() -> Array:
	var out: Array = []
	for c in get_children():
		if c is NatureBlocker:
			out.append(c.rect)
	return out


func _segments_from_rects(rects: Array) -> Array:
	var segs: Array = []
	for r in rects:
		segs.append_array(PerceptionScript.rect_segments(r))
	return segs


## 视野的性能读数：每 2 秒一行，分别给出"算多边形"与"画黑幕"的毫秒数。
## 这两项谁大，决定了该往哪边优化：
##   计算大 → 减少射线数 / 改成对墙端点投射；
##   绘制大 → 减少绘制命令 / 降黑幕更新频率。
func _profile_vision(delta: float) -> void:
	if not PROFILE_VISION:
		return
	_prof_timer += delta
	_prof_frames += 1
	if _prof_timer < 2.0:
		return
	var f := maxf(float(_prof_frames), 1.0)
	var draw_us := float(_fog.last_draw_usec) if _fog != null else 0.0
	var tris := int(_fog.last_tri_count) if _fog != null else 0
	print("[vision] 计算 %.2f ms/帧 · 绘制 %.2f ms/帧 · 三角形 %d · 射线 %d · 线段 %d" % [
		(_prof_poly_usec / f) / 1000.0,
		draw_us / 1000.0,
		tris,
		_perception.rays if _perception != null else 0,
		_perception.segments.size() if _perception != null else 0,
	])
	_prof_poly_usec = 0
	_prof_frames = 0
	_prof_timer = 0.0


func _try_right_click(world_pos: Vector2) -> void:
	if not is_instance_valid(player_assembly):
		return
	# 入侵选中优先：右键点在"能下手/正在打"的模块上时只切选中，不再落到雷达锁定与指挥。
	# 目标都指着敌人了，玩家要的显然不是"让僚机开过去"。
	# 电子战被内容层屏蔽时这一支整段不参与，右键回到雷达锁定/指挥。
	if not _ew_blocked() and _try_hijack_select(world_pos):
		return
	var hit = _module_at(world_pos)
	player_assembly.handle_click(hit)
	if hit == null:
		if player_assembly.handle_command_click(world_pos):
			_hint = "指挥点 → (%.0f, %.0f)" % [world_pos.x, world_pos.y]
	else:
		_hint = _radar_hint()


## 右键切换"夺取目标"。返回 true = 这一下已经被夺取逻辑吃掉（不再走雷达/指挥）。
## **多选**：每点一块就往集合里加一块，再点同一块就从集合里去掉。
## 规则：
##   这块正在被夺（我是守方）→ 停手 / 接回，只关我这一侧的出力（条子和进度都留着）；
##   这块我在攻 → 吃掉点击并提示"不能取消"；
##   能下手的块 → 加入 / 移出选择集合（**永远新开一场，不改已有场的指代**）；
##   既不能下手也没有场（自己的块、够不着的块）→ 返回 false，交还给原逻辑。
func _try_hijack_select(world_pos: Vector2) -> bool:
	var m = _module_at(world_pos)
	if not is_instance_valid(m):
		return false
	# 这块已经有场在夺它：右键只动"我这一侧出不出力"，不碰条子本身。
	var live = _duel_on(m)
	if live != null:
		if live.is_attack():
			_hint = "%s · 我在夺它 · 进攻不能取消（要么推满，要么被对方推满）" % module_name(m)
		else:
			_toggle_defense(live)
		return true
	# 没有通道、也不在我车上：这既不是可夺目标，也不该吃掉雷达/指挥的点击
	if not _is_hijackable(m):
		if not _can_attack(m) and _target_reachable(m):
			_hint = "没有黑客模块：建不了自己的渗透信道，只能防守"
			return true
		return false
	if hijack_sel.has(m):
		hijack_sel.erase(m)
		_hint = "取消 %s · 已选 %d 块" % [module_name(m), hijack_sel.size()]
	else:
		hijack_sel.append(m)
		_hint = "选中 %s · 已选 %d 块（连打 K 同时开打，开打后不能取消）" % [
			module_name(m), hijack_sel.size(),
		]
	return true


## D12 目标锁每帧递减：锁到期的同时清掉守方核心引用。
func _tick_hack_locks(delta: float) -> void:
	for a in assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if m.hack_lock_remaining <= 0.0:
				continue
			m.hack_lock_remaining = maxf(0.0, m.hack_lock_remaining - delta)
			if m.hack_lock_remaining <= 0.0:
				m.hack_lock_core = null


## D12 锁是子树级的：目标或其任一祖先（沿 connected_by 上溯）被锁即拒绝。
func _is_hack_locked(m) -> bool:
	if not is_instance_valid(m):
		return false
	var cur = m
	var guard := 0
	while guard < 256 and is_instance_valid(cur):
		guard += 1
		if cur.hack_lock_remaining > 0.0:
			return true
		cur = cur.connected_by
	return false


## 守方反推满：给这块模块发一个 k 秒锁（带守方核心引用）。
func _grant_k_lock(m, core) -> void:
	if not is_instance_valid(m):
		return
	m.hack_lock_remaining = HACK_K_LOCK
	m.hack_lock_core = core


## 这块模块能不能被我选成入侵目标：活着、不是我自己这一组的、且有一条通道打得到它。
## 通道 = 已经焊在本车里（强制对接），或者双方之间有一条活着的入侵链路（按 U 建）。
## D12：被 EMP 打满（is_active 假）或被 k 锁定的模块不可选。
func _is_hijackable(m) -> bool:
	if not is_instance_valid(m) or not m.is_live():
		return false
	# D12：被 EMP 打满（is_active 假）或正处 k 锁（自身/祖先）中的模块不可选。
	if not m.is_active() or _is_hack_locked(m):
		return false
	if not is_instance_valid(player_assembly):
		return false
	var mine = player_assembly.controller_module
	if mine == null or not mine.is_live():
		return false
	if m == mine:
		return false
	# 归我方核心的都不是目标——自己黑自己毫无意义。
	# 例外：强夺进来的敌方核心按阵营认它（faction 不同），不能当成自己人。
	var mr = m.assembly.owner_root(m) if is_instance_valid(m.assembly) else null
	if mr == mine:
		return false
	if mr == null and m.assembly == player_assembly:
		if not (m.def.is_core and m.faction != mine.faction):
			return false
	# §16 D2 起手点不许跳 + D2′ Scope 推进（frontier）：统一看玩家身上的候选集合，
	# 覆盖强制对接组（贴住的那块 / 已夺节点的物理邻接）与无线入侵树 / 跳板目标。
	if not player_assembly.capture_scope.has(m):
		return false
	# 有通道不等于能进攻：远程夺取要**我自己**的黑客模块建立渗透信道；
	# 没有它就只能防守（敌人的链路是单向的，反渗透不过去）。焊在车上的目标例外。
	if not _can_attack(m):
		return false
	return _target_reachable(m)


## 我有没有资格对这块发起进攻：
##   ① 它已经焊在我车上（同一个刚体）→ 物理总线，不需要无线，也不需要黑客模块；
##   ② 我自己有一块活着的黑客模块 → 那才是"渗透信道"的硬件依据。
## 这里不看"它是不是正在打我"：那是它的链路，我不能拿来反渗透。
func _can_attack(m) -> bool:
	if not is_instance_valid(m) or not is_instance_valid(m.assembly):
		return false
	if not is_instance_valid(player_assembly):
		return false
	if m.assembly == player_assembly:
		return true
	return _has_live_hacker(player_assembly)


## 世界坐标下最上层的 Artifact 模块。点空白返回 null。
func _module_at(world_pos: Vector2) -> Variant:
	var space := get_world_2d().direct_space_state
	var q := PhysicsPointQueryParameters2D.new()
	q.position = world_pos
	q.collision_mask = Types.LAYER_ARTIFACT
	q.collide_with_areas = false
	for h in space.intersect_point(q, 4):
		var body = h.get("collider")
		if body is AssemblyBody:
			var m = body.module_for_shape(int(h.get("shape", 0)))
			if m != null:
				return m
	return null


## 雷达当前是锁定还是跟随瞄准点。给提示行用（面板只显示"这一路听谁的"）。
func _radar_hint() -> String:
	for e in player_assembly.abilities:
		var a = e["ability"]
		if a is Abilities.Radar:
			if a.is_locked():
				return "雷达：锁定 %s" % String(a.locked_module.def.id)
			return "雷达：未锁定（跟随瞄准点）"
	return "没有雷达模块"


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	_hud_layer = layer
	add_child(layer)
	_label = Label.new()
	_label.position = Vector2(16, 12)
	_label.add_theme_font_size_override("font_size", 18)
	layer.add_child(_label)
	# 右上角的可夺取 scope 面板：列出当前可 K 键夺取的候选模块（capture_scope）。
	_scope_label = Label.new()
	_scope_label.add_theme_font_size_override("font_size", 15)
	_scope_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	layer.add_child(_scope_label)
	# 右下角的装配体信号面板（只读）：输入口显示当前从哪儿拿输入，输出口只列口
	signal_panel = SignalPanelScript.new()
	add_child(signal_panel)
	# 改接线 = 写路径：面板只报"哪块模块哪个口接到了哪"，落到哪由引擎这边决定
	# （联机时这两行换成"发一条命令"，面板一行不用改）
	signal_panel.on_signal_options = _signal_pick_options
	signal_panel.on_signal_apply = _apply_signal_override
	# 模块开关（§25.18）：⏻ 关掉某块模块 = 它不再响应任何输入（停车/熄火）
	signal_panel.on_module_enable = _set_module_enabled
	# 左侧出力控制台：滑条只写 output_scale / module_output，燃料由物理侧扣减
	power_console = PowerConsoleScript.new()
	add_child(power_console)
	power_console.on_output_scale = _set_output_scale
	power_console.on_module_output = _set_module_output
	# 悬停指示必须画在所有车体之上，所以单独挂一个顶层节点
	_hover_layer = HoverLayer.new()
	_hover_layer.game = self
	add_child(_hover_layer)
	# 联机状态条（只有联机角色才建）：服务端看客户端数，客户端看连接与快照计数
	if NetSession.mode != NetSession.SOLO:
		add_child(NetOverlayScript.new())
	# 特效层：端到端唯一入口，跟着场景一起建（单机 / 服务端 / 客户端都有）
	add_child(FxLayerScript.new())
	# 局内退出：左下角常驻按钮（四个角只有这里是空的）+ ESC 快捷方式。
	# 以前进了局就没有出口，只能关进程——那对玩家来说不叫"能退出"。
	var back := Button.new()
	back.text = "回主菜单"
	back.tooltip_text = "ESC（会先问一句）"
	back.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	back.offset_left = 16.0
	back.offset_top = -52.0
	back.offset_right = 140.0
	back.offset_bottom = -16.0
	back.pressed.connect(_ask_back_to_menu)
	layer.add_child(back)
	# 地形高度数值探针：鼠标指向任意点 → 实时读 height_at(p)。默认开启，F9 切换。
	# 只消费 nature.height_at 一个原语，不改规则；给手工验证用（看不到命令行）。
	_terrain_probe = TerrainProbeScript.new()
	add_child(_terrain_probe)
	# 视线诊断（批 C）：探针同时读玩家位置/身高/朝向，算到鼠标点的
	# 黑幕地表视线与 AI 判据——"斜坡下段该可见却看不见"当场读数定位。
	_terrain_probe.setup(nature, func() -> Array:
		var car = _local_assembly()
		if car == null or not is_instance_valid(car):
			return []
		var eye: Vector2 = car.global_transform * car.center_of_mass
		return [eye, TerrainRulesScript.chassis_eye(car.chassis),
			car.get_control_forward()])
	_update_hud()


## 回主菜单（入口）。**必须先 `NetSession.stop()`**：不断会话的话，下一局还会挂在
## 上一局的 host/client 上（端口没释放、静态状态还是上一局的人）。
## 先问一句：误按 ESC 不该直接丢掉一整局。
func _ask_back_to_menu() -> void:
	var dlg := ConfirmationDialog.new()
	dlg.title = "回主菜单"
	dlg.dialog_text = "结束这一局，回到入口？\n（联机会话会断开，本局的载具与战果都不保留）"
	dlg.ok_button_text = "回主菜单"
	dlg.cancel_button_text = "继续玩"
	dlg.confirmed.connect(func() -> void:
		NetSession.stop()
		get_tree().change_scene_to_file("res://engine/net/lobby/lobby.tscn"))
	# 挂 HUD 层：Control 直接挂在 Node2D 下面会跟着世界坐标跑
	if is_instance_valid(_hud_layer):
		_hud_layer.add_child(dlg)
	else:
		add_child(dlg)
	dlg.popup_centered(Vector2i(420, 0))


var _last_good_player_pos := Vector2.ZERO
var _last_good_player_rot := 0.0
## 上一帧结算完的玩家速度，用来算"这一帧被谁推了多少"（Δv 安全网）
var _prev_player_vel := Vector2.ZERO


## 玩家兜底（2026-12-11）：物理步进一旦把车推到地面之外、或算出非有限值，
## 相机就跟着失效——位置是 NaN 时相机的画布变换无效，**整个世界层都不再绘制**；
## HUD 在 CanvasLayer 上不受影响，于是画面只剩 HUD + 清屏色（整屏灰），
## 而且不会自己恢复。这里在物理步进之后、相机/黑幕读位姿之前把玩家拉回来。
## 恢复用**上一帧的正常位姿**而不是原点：否则一帧传送到地图中心，
## 看上去就像被一发冲击波掀飞了大半张地图。
func _keep_player_in_world() -> void:
	if not is_instance_valid(player_assembly):
		return
	# 玩家正在开母舰、或者人被母舰的甲板带着走（§25.17）：这时位姿由船决定，**不钳位**。
	# 船要驶出地图，人被船带出去是预期行为；钳回来会把人从船体里拽出来，
	# 反而让进出口 Nature 永远等不到"玩家进来了"。
	if is_instance_valid(_helm_ship) or _carried_out_of_bounds():
		return
	var p: Vector2 = player_assembly.global_position
	var v: Vector2 = player_assembly.linear_velocity
	var rot: float = player_assembly.rotation
	# 场外硬线：一圈边界墙内沿在 ±1500，正常行驶碰不到 1600 以外——
	# 越过它只能是物理爆掉（异常冲量 / 重烘焙把速度算飞）。
	# 这种情况**必须回退上一帧位姿**，不能钳到边界：逐轴钳位会把车瞬移到场地角落，
	# 玩家看到的就是"突然飞到左上角 / 右下角"，比原地复原更像 bug。
	var outside := absf(p.x) > WORLD_LIMIT or absf(p.y) > WORLD_LIMIT
	if not (p.is_finite() and is_finite(rot)
			and v.is_finite() and is_finite(player_assembly.angular_velocity)) or outside:
		print("[world] 玩家位姿异常，回退上一帧：pos=%s vel=%s rot=%s w=%.2f" % [
			str(p), str(v), str(rot), player_assembly.angular_velocity])
		player_assembly.global_position = _last_good_player_pos
		player_assembly.rotation = _last_good_player_rot
		player_assembly.linear_velocity = Vector2.ZERO
		player_assembly.angular_velocity = 0.0
		_prev_player_vel = Vector2.ZERO
		return
	# 单帧 Δv 上限（安全网）：正常受力最大是加速（≈340 px/s），爆炸正面推一盘是 ≈120，
	# 两车对撞 ≈150。出现明显更大的跳变只能是某条通道算爆了，**整帧速度改动直接拒绝**
	# （不是钳到上限：钳位会让车持续以 600 px/s 往一个方向漂，最后还是滑到边界）。
	# 顺带把 `assembly.impulse_tag` 记的来源打出来——这条日志就是下次定位根因的证据。
	var dv: Vector2 = v - _prev_player_vel
	if dv.length() > PLAYER_MAX_DV:
		print("[move] 单帧 Δv=%.0f 超上限（%.0f），已拒绝：冲量来源=%s 冲量Δv=%.0f · vel %s → 保持 %s · 质量=%.2f 模块=%d" % [
			dv.length(), PLAYER_MAX_DV, player_assembly.impulse_tag,
			player_assembly.impulse_dv, str(v), str(_prev_player_vel),
			player_assembly.mass, player_assembly.modules.size()])
		v = _prev_player_vel
		player_assembly.linear_velocity = v
	var q := Vector2(clampf(p.x, -PLAYER_LIMIT, PLAYER_LIMIT),
		clampf(p.y, -PLAYER_LIMIT, PLAYER_LIMIT))
	if q != p:
		player_assembly.global_position = q
		# 贴边后消掉朝外的速度分量，否则下一帧还会继续往外顶
		if (p.x <= -PLAYER_LIMIT and v.x < 0.0) or (p.x >= PLAYER_LIMIT and v.x > 0.0):
			v.x = 0.0
		if (p.y <= -PLAYER_LIMIT and v.y < 0.0) or (p.y >= PLAYER_LIMIT and v.y > 0.0):
			v.y = 0.0
		player_assembly.linear_velocity = v
		_last_good_player_pos = q
		_last_good_player_rot = rot
	else:
		_last_good_player_pos = p
		_last_good_player_rot = rot
	# 记账清零：下一帧的 Δv 只反映那一帧新收到的冲量，也避免同一记冲量被重复报
	_prev_player_vel = player_assembly.linear_velocity
	player_assembly.impulse_dv = 0.0
	player_assembly.impulse_tag = ""


## 舰桥接管（DESIGN §25.17）：玩家把车上的无线模块和**舰桥**配对之后，WASD 开的是那艘船。
##
## 判据全部是派生的，不存"已接管"这种布尔量：
##   玩家无线模块的 peer → 对端所在刚体 → 它带 `drivable` 元数据（母舰蓝图自己打）
##   且它现在有控制源（配对链路还在一帧一帧地校验导电 / 半径）。
## 链路一断（开太远超半径、舰桥被打掉、玩家核心没了），下一帧就自动交还。
##
## **不静音玩家自己的车**：按机制，配对就是把对方的逻辑树挂到我这颗核心下，
## 于是"我这颗核心里有几台刚体，就有几台听这双手"——同一个槽位帧对链上所有有效模块
## 一律生效，不做"谁例外"的特判。想让某一台不动，是玩家的**显式操作**
## （出力控制台把它的模块限到 0），不是引擎偷偷替他关油门。
##
## 所以这里只剩两件**船级**的事（都在状态**变化**那一下做，不逐帧刷）：
##   1. 玩家车与场地边界免碰撞：船要驶出地图，车在船体里，不能被边界墙拦下；
##   2. 舰炮换边：捕获的船不该拿自己的炮打自己的新船长。
func _sync_helm() -> void:
	var ship = null
	if is_instance_valid(player_assembly):
		var wl = player_assembly.wireless_module()
		var peer = wl.get_state(&"peer", null) if wl != null else null
		if is_instance_valid(peer) and peer.is_active():
			var other = peer.assembly
			if is_instance_valid(other) and other != player_assembly \
					and bool(other.get_meta(&"drivable", false)) and other.has_control_source():
				ship = other
	if ship == _helm_ship:
		return
	var was = _helm_ship
	_helm_ship = ship
	_set_boundary_exception(player_assembly, ship != null)
	# 视野不在这里算：它现在是**模块能力**（`Abilities.Sensor`），由 `_refresh_sensor()`
	# 按"链路归属"现算。原先从刚体元数据取半径的写法只认舰桥这一种船，属于船级特例。
	if ship != null:
		_set_hull_guns_faction(ship, Types.Faction.PLAYER)
		print("[helm] 接管舰桥：%d 块模块 · 质量 %.0f（视野/缩放由它身上的传感模块给）" % [
			ship.modules.size(), ship.mass])
	elif is_instance_valid(was):
		_set_hull_guns_faction(was, Types.Faction.HOSTILE)
		print("[helm] 交还操舵（视野回落到本车基线 %.0f）" % _base_vision_radius)


## 玩家是不是正被一艘"允许出界"的船带着走（踩在它甲板上）。
func _carried_out_of_bounds() -> bool:
	if not is_instance_valid(player_assembly):
		return false
	var sup = player_assembly.support
	return is_instance_valid(sup) and bool(sup.get_meta(&"out_of_bounds", false))


## 玩家车 ↔ 场地边界的碰撞例外（只在接管期间生效；普通载具永远出不了界）。
func _set_boundary_exception(body, on: bool) -> void:
	if not is_instance_valid(body):
		return
	var res = get_meta(&"level_load", {})
	if not (res is Dictionary):
		return
	for b in res.get("boundary_bodies", []):
		if not is_instance_valid(b):
			continue
		if on:
			body.add_collision_exception_with(b)
		else:
			body.remove_collision_exception_with(b)


## 船上的炮换边：捕获前按敌方（蓝图里没写阵营），捕获后归新船长。
## 只改**装在船壳里的那几门**（它们各自一份独立定义，改一行不会串到别的船上）。
## 用 `get(&"contain")` 而不是 `m.contain`：船上还有履带/舰桥这类普通模块，
## 它们没有 contain 这个属性，直接取属性会报错。
func _set_hull_guns_faction(ship, faction: int) -> void:
	for m in ship.modules:
		var piece = m.get(&"contain")
		if not is_instance_valid(piece):
			continue
		for ab in piece.def.abilities:
			if ab is Abilities.TurretAI:
				ab.bullet_faction = faction


## --- 性能探针 ---------------------------------------------------------------
## FPS 爆降时，把这一帧各步骤的耗时打出来，直接指出是哪一段拖慢的。
## 正常帧只多两次取时钟（微秒级），不采样、不分配、不打印；
## 掉帧时才 `print` 一行，且最多每 60 帧报一次，避免把控制台刷爆。
const PERF_SLOW_MS := 22.0        # 单帧物理耗时超过它算"卡"（60fps 的 16.7ms 再留余量）
const PERF_SLOW_FPS := 50         # 或者 FPS 掉到这个数以下
const PERF_REPORT_GAP := 60       # 两次报告之间至少隔这么多帧

var _perf_seg := {}               # 步骤名 → 本帧累计微秒
var _perf_t0 := 0
var _perf_frame := 0
var _perf_last := -9999
var _perf_peak := {}


## 收掉"上一个检查点到现在"的时间，记到 tag 上。
func _perf_mark(tag: String) -> void:
	var now := Time.get_ticks_usec()
	_perf_seg[tag] = int(_perf_seg.get(tag, 0)) + (now - _perf_t0)
	_perf_t0 = now


## 帧末结算：把本帧的各段耗时与"渲染 / 引擎其它"一起报出来。
func _perf_end() -> void:
	_perf_frame += 1
	# 两块"在别的节点里跑、平时看不见"的开销：伤害区（Area2D）与装配体绘制
	_perf_seg["爆炸区/激光"] = DamageNature.frame_us
	DamageNature.frame_us = 0
	_perf_seg["装配体绘制"] = AssemblyBody.frame_draw_us
	AssemblyBody.frame_draw_us = 0
	var phys_us := 0
	for k in _perf_seg:
		phys_us += int(_perf_seg[k])
	var phys_ms := float(phys_us) / 1000.0
	var fps := Engine.get_frames_per_second()
	var frame_ms := 1000.0 / float(maxi(fps, 1)) if fps > 0 else phys_ms
	var other_ms := maxf(0.0, frame_ms - phys_ms)
	if (phys_ms > PERF_SLOW_MS or (fps > 0 and fps < PERF_SLOW_FPS)) \
			and _perf_frame - _perf_last >= PERF_REPORT_GAP:
		_perf_last = _perf_frame
		var parts := []
		for k in _perf_seg:
			var ms := float(_perf_seg[k]) / 1000.0
			# 这两段经常很小但必须一直可见：它们正是"敌人开火时"可疑的两处
			if ms >= 0.3 or k == "爆炸区/激光" or k == "装配体绘制":
				parts.append("%s %.1f" % [k, ms])
		parts.sort_custom(func(a, b): return float(a.get_slice(" ", 1)) > float(b.get_slice(" ", 1)))
		var worst := ""
		if not _perf_peak.is_empty():
			worst = " · 最重一台 %s(%d块 %.1fms)" % [
				String(_perf_peak["id"]), int(_perf_peak["n"]), float(_perf_peak["us"]) / 1000.0]
		var mods := 0
		for a in assemblies:
			mods += a.modules.size()
		print("[perf] %d FPS · 物理 %.1fms / 渲染及其它 %.1fms · 刚体 %d 台 %d 模块 · %s%s" % [
			fps, phys_ms, other_ms, assemblies.size(), mods, ", ".join(parts), worst])
		# 掉帧还伴随单调恶化时，先看这几个数在不在涨：
		# 节点数涨 = 有东西没释放；碰撞对涨 = 物理世界在堆积；绘制调用涨 = 渲染批次变多。
		print("[perf]   主循环 %.1fms · 物理帧 %.1fms · 节点 %d（孤儿 %d）· 2D 碰撞对 %d · 绘制调用 %d · 图元 %d · 对象 %d · 资源 %d" % [
			float(Performance.get_monitor(Performance.TIME_PROCESS)) * 1000.0,
			float(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)) * 1000.0,
			int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
			int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
			int(Performance.get_monitor(Performance.PHYSICS_2D_COLLISION_PAIRS)),
			int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
			int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
			int(Performance.get_monitor(Performance.OBJECT_COUNT)),
			int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT))])
	_perf_seg.clear()
	_perf_peak.clear()


func _physics_process(delta: float) -> void:
	# 客户端观看模式：本机不模拟，只把快照套上位姿，然后照常刷 HUD
	if _net_watch:
		_net_watch_step(delta)
		return
	# 关卡前阶段（§25.14 ⑥ / §26.12.2）：导演每帧推进自己的镜头与判定。
	# 走到这里时物理帧刚开始，导演里查物理空间是合法的。
	if _phase != null:
		_phase.tick(delta)
	# 世界被挂起（空投布场）：物理 / AI / 内容推进整段让位，只让导演这一层活着。
	# 否则玩家在找落点时就被敌人先开一轮，载具也还没落地就先挨打。
	if _world_suspended:
		return
	# 富尔顿窗口 / 结算残影期间必须逐帧重画：绳子、倒计时和那行结果要跟着走。
	# 没有窗口时一行都不重画（`_draw` 的成本只在这种时刻付）。
	if _has_fulton_window() or not _fulton_flash.is_empty():
		queue_redraw()
	_perf_t0 = Time.get_ticks_usec()
	for c in controllers:
		c.tick(delta)
	_perf_mark("控制器/AI")

	assemblies = assemblies.filter(func(a): return is_instance_valid(a))
	_perf_mark("列表过滤")
	for a in assemblies:
		var _t := Time.get_ticks_usec()
		a.step_physics(delta)
		var _du := Time.get_ticks_usec() - _t
		if _du > int(_perf_peak.get("us", 0)):
			_perf_peak = {"id": a.modules[0].def.id if not a.modules.is_empty() else &"?",
				"n": a.modules.size(), "us": _du}
	_perf_mark("物理步进")
	# 舰桥接管（§25.17）：必须在"玩家兜底"之前——兜底会按老规则把玩家钳回场内。
	_sync_helm()
	# 态势感知（§25.17 ⑥）：视野半径 / 缩放许可来自"我链路上的电子传感模块"。
	# 放在这里：链路与配对在本帧已经校验完，黑幕与相机紧接着就要读它。
	_refresh_sensor()
	# 玩家兜底：必须在相机/黑幕读位姿之前修好，否则这一帧世界层就是空的
	_keep_player_in_world()

	# 强夺读条：必须在装配体步进之后推——候选判定读的是这一帧的控制源与位姿。
	# 电子战被内容层屏蔽时整条链路（入侵 / 防守对抗 / 敌方登舰）都不推进：
	# 屏蔽发生在入口，引擎里的实现对局外保留，以后要回来只需关掉 flag。
	if not _ew_blocked():
		_tick_hijack(delta)
	# 我夺下的炮留在它的车上，鼠标瞄准、左键开火
	_captured_gun_step(delta)
	# 敌方登舰：自己开过来强焊，然后反过来敲你的核心
	if not _ew_blocked() and not _dock_blocked():
		_foe_boarding_step(delta)
	_perf_mark("电子战/登舰")
	# 内容层钩子：放在所有引擎步进之后，内容读到的是这一帧的真实状态
	if _content_level != null:
		_content_level.tick(delta)
	_perf_mark("关卡内容")
	# 玩家可见范围：黑幕与 AI 感知共用同一份结果
	_update_player_vision(delta)
	_perf_mark("视野计算")
	# 镜头缩放（§25.17 ⑨）：下限跟着视野半径走，所以每帧都过一遍钳位——
	# 接管/交还舰桥改了半径的那一帧，缩放会当场被拉回合法区间。
	_apply_camera_zoom()
	_profile_vision(delta)
	_perf_mark("视野绘制")

	if _stealth_active():
		_tick_stealth(delta)
		queue_redraw()
	# 对抗条每帧都要重绘（进度是现算的）；最后一场散场那一帧也要重绘，把旧条抹掉
	if not duels.is_empty() or _duels_drawn:
		queue_redraw()
		_duels_drawn = not duels.is_empty()
	# 链路箭头同理：有链就每帧重绘，最后一条断开那一帧再补一次
	var has_link := _has_drawable_links()
	if has_link or _links_drawn:
		queue_redraw()
		_links_drawn = has_link
	# 阶段 53：逻辑树箭头是调试验收工具，每帧重绘（拓扑随夺取/失效实时变）
	if TEST_STAGE == 53 and _hover_layer != null:
		_hover_layer.queue_redraw()
	# 悬停指示：鼠标在动就得每帧刷新（内容在顶层 HoverLayer 上画，不会被车体盖住）
	_hover_module = _module_at(get_global_mouse_position())
	_update_hover_layer()

	# 场景 20/22：每帧重算瞄准预览（弹道随鼠标与车身朝向变），并重绘白/红线与榴弹高度
	if TEST_STAGE == 20 or TEST_STAGE == 22:
		_refresh_howitzer_preview()
		queue_redraw()

	# 概念示例关：关卡自己推进暴露/增援/胜负，并在自绘层画撤离圈与目标标记
	if _demo != null:
		_demo.tick(delta)

	if is_instance_valid(player_assembly):
		# 视图模型每帧重读一次，面板/读数都从它拿数据（不再各自摸刚体）。
		# 信号面板的数据源是**整棵逻辑树**：按写入者溯源到本车核心的模块，
		# 不管它嵌在哪台刚体上（电子战夺下的模块仍在对方车上，但已经在这棵树上）。
		_update_hud()
	elif _demo != null:
		# 载具被打毁后 player_assembly 会被置空，正常分支就不再刷 HUD；
		# 但失败结算还得显示，所以这里补一次。
		_update_hud()
	_perf_mark("HUD/其它")
	_perf_end()
	# 服务端：收上行 + 按 20Hz 广播世界快照（客户端只观看，这里不发命令）
	if NetSession.mode == NetSession.HOST:
		_net_host_step(delta)


## 客户端观看模式：冻结本地一切模拟，只留"套快照 + 刷 HUD"。
## 冻结而不是删掉是因为客户端也要有自己的车体/地块来承接位姿——
## 渲染用的是同一份关卡内容，服务器只补位姿与血量。
##
## 同时把这些 hub 标成**不是我的**：场上的车都属于别人（房主 / 远端玩家）。
## 身份语义（L1）为此早就有 `is_local` 字段——客户端不拥有场上的任何一台车，
## 它在等服务端 hello 告诉它"你自己那台是新开出来的 net_id N"。
func _net_enter_watch() -> void:
	_net_watch = true
	_net_buffer = SnapshotBuffer.new()
	for h in hubs:
		h.is_local = false
	for a in assemblies:
		if is_instance_valid(a):
			a.freeze = true
	for c in controllers:
		c.source = null
	# 本机玩家的键位翻译留在客户端：原样轮询，把帧发上去（服务端只见到推力与转向）
	_net_local_source = _player_source(_current_model)
	print("[net] 观看模式：本地模拟已冻结（物理/AI/内容都不推进），等服务器快照与 hello")


func _net_watch_step(delta: float) -> void:
	# 快照先进缓冲，画面显示的是 DELAY_MS 之前那一刻——这样两帧之间永远有得插值
	var frame: InputFrame = _net_local_source.poll(delta) if _net_local_source != null else null
	# 瞄准点是"本机玩家的眼睛"：在客户端算，随帧上行。服务端只把它写进那台车，
	# 绝不拿自己的鼠标替别人瞄准（否则车会对着服务端窗口里的坐标转）。
	if frame != null:
		frame.mouse_world = get_global_mouse_position()
	if NetSession.poll_client(delta, frame) and _net_buffer != null:
		_net_buffer.push(NetSession.snapshot, Time.get_ticks_msec())
		# 特效不做插值：收到就并进同一个绘制入口，寿命到了自己消失
		Fx.apply_remote(NetSession.snapshot.get("effects", []))
	# 回执是"服务器到底执行了没有"的唯一证据：一到就写在 HUD 提示行上
	if NetSession.last_ack_seq != _net_ack_seen:
		_net_ack_seen = NetSession.last_ack_seq
		_hint = "命令 #%d：%s" % [_net_ack_seen, CommandScript.reason(NetSession.last_ack_code)]
	if _net_buffer != null and _net_buffer.size() > 0:
		PuppetWorld.apply(self, _net_buffer.sample(Time.get_ticks_msec()))
	# hello 到了、影子体也已经建出来 → 相机跟到自己那台车，HUD 读它
	_net_track_my_body()
	# 黑幕也在本地算：服务端只广播坐标，遮挡用的是本机这张图和自己的车
	_update_player_vision(delta)
	if is_instance_valid(player_assembly) or is_instance_valid(_net_my_body):
		_update_hud()
	# 状态行：让"到底有没有在收数据"这件事在控制台里也看得见
	_net_log_t += delta
	if _net_log_t >= 2.0:
		_net_log_t = 0.0
		var p := Vector2.ZERO
		if is_instance_valid(player_assembly):
			p = player_assembly.global_position
		var missing: Array = DefRegistry.missing_ids()
		print("[net] 客户端：快照 %d · 刚体 %d · 影子 %d · 未识别 %d · 未登记 %d%s · P1 (%.0f, %.0f)" % [
			NetSession.snapshots, NetSession.snapshot.get("bodies", []).size(),
			PuppetWorld.spawned, PuppetWorld.unknown, missing.size(),
			("（%s）" % String(missing[0])) if not missing.is_empty() else "",
			p.x, p.y])


func _net_host_step(delta: float) -> void:
	var t := NetSession.poll_server(delta)
	# 命令跟快照节拍无关：收进来就执行、就回执，别让一次按键跟着 50ms 的广播等
	for e in NetSession.take_commands():
		var cmd: Dictionary = e["cmd"]
		var slot := int(e["slot"])
		var code := _net_apply_command(slot, cmd)
		NetSession.send_ack(String(e["key"]), int(cmd["seq"]), code)
		print("[net] 命令 #%d %s（槽位 %d）→ %s" % [
			int(cmd["seq"]), CommandScript.type_name(int(cmd["type"])), slot,
			CommandScript.reason(code)])
	for e in NetSession.take_departures():
		_net_leave(int(e["slot"]))
	if NetSession.clients.size() != _net_log_clients:
		_net_log_clients = NetSession.clients.size()
		print("[net] 服务端：客户端 %d" % _net_log_clients)
	if t < 0:
		return
	var snap: Dictionary = PuppetWorld.capture(self)
	# 全局可见的纯视觉（爆炸圈 / 激光）跟快照一起下去；本机可见的不占带宽
	snap["effects"] = Fx.net_list()
	NetSession.broadcast(SnapshotCodec.encode(snap, t))


## 新连接到达：给他开一台车 + 一个 hub，把 {slot, net_id} 交回传输层下发 hello。
## 引擎里没有"网络"这个概念：这不过是"再来一个玩家"，和本地开局走同一个 `_open_hub`。
## 返回 {slot: -1} = 这台机器不给车（关掉联机角色时），命令会被拒。
func _net_join(key: String) -> Dictionary:
	var base_def: ModuleDef = DemoDefs.demo_hull() if TEST_STAGE == 25 \
		else DemoDefs.model_def(_current_model, _player_needs_pose())
	var asm := _make_player_assembly(base_def, _net_free_spot(), 0.0, true)
	var src := InputSources.Network.new()
	src.inbox = NetSession.input_inbox
	src.body = asm
	# 注意：`_open_hub` 里面才发槽位，所以 src.slot 只能开完再补
	var hub = _open_hub(asm, src, "远端 %s" % key)
	src.slot = int(hub.slot)
	# 这台车不是本机玩家：不抢相机、不抢 HUD、不吃本机键位
	hub.is_local = false
	if is_instance_valid(hub.camera):
		hub.camera.enabled = false
	# 新开出来的相机刚刚可能抢了 current：把相机还给原来的焦点
	_focus_hub(hub_focus)
	print("[net] 加入：%s → 槽位 %d · 载具 net_id %d" % [key, hub.slot, asm.net_id])
	return {"slot": int(hub.slot), "net_id": int(asm.net_id)}


## 服务端：这条连接掉线了 → 回收那台车与 hub。
## 不回收的后果就是"旧车没消失、重连又来一台，两台都还挂着同一个客户端"。
## 注意：**车被摧毁 ≠ 人走了**——车毁时 hub 留着（重连夺回的地基），只有掉线才回收。
func _net_leave(slot: int) -> void:
	for i in hubs.size():
		var hub = hubs[i]
		if int(hub.slot) != slot:
			continue
		if is_instance_valid(hub.asm):
			players.unbind_core(hub.asm.controller_module)
			assemblies.erase(hub.asm)
			hub.asm.queue_free()
		if hub.controller != null:
			controllers.erase(hub.controller)
		hubs.remove_at(i)
		if hub_focus > i:
			hub_focus -= 1
		elif hub_focus == i:
			hub_focus = 0
		if not hubs.is_empty():
			_focus_hub(clampi(hub_focus, 0, hubs.size() - 1))
		print("[net] 离开：槽位 %d 的车已回收（剩 %d 个 hub）" % [slot, hubs.size()])
		return


## 出生点：绕原点一圈圈找一块没有地形、也不贴着别人的空地。
## 宁可贴墙出生，也不要和现有车叠在同一点（叠在一起物理会互推，看起来像"卡住"）。
func _net_free_spot() -> Vector2:
	var rects: Array = nature_rects()
	var reach := 190.0 * float(maxi(hubs.size(), 1))
	for k in 16:
		var p: Vector2 = Vector2.from_angle(float(k) * TAU / 16.0) * reach
		var probe := Rect2(p - Vector2(62.0, 32.0), Vector2(124.0, 64.0))
		var clear := true
		for r in rects:
			if (r as Rect2).intersects(probe):
				clear = false
				break
		if not clear:
			continue
		for a in assemblies:
			if is_instance_valid(a) and a.global_position.distance_to(p) < 140.0:
				clear = false
				break
		if clear:
			return p
	return Vector2(-reach, -reach)


## 客户端：hello 里的 net_id 对应的影子体一出现就认下来，并把相机搬过去。
func _net_track_my_body() -> void:
	if NetSession.my_net_id < 0:
		# 断线/重连中：身份已清空，"我的车"也要跟着清空（等新的 hello）
		_net_my_body = null
		return
	if is_instance_valid(_net_my_body) and int(_net_my_body.net_id) == NetSession.my_net_id:
		return
	_net_my_body = null
	for a in assemblies:
		if is_instance_valid(a) and int(a.net_id) == NetSession.my_net_id:
			_net_my_body = a
			# 这台车是我的：信号面板要能读、更要能改。
			# 影子体默认是"别人家的刚体"（controlled=false，面板一律显示未接入/灰），
			# 但这一台代表的是本机玩家的车，恢复控制权语义后行才可编辑。
			a.controlled = true
			_net_follow(a)
			print("[net] 客户端：认领自己的载具 net_id %d（槽位 %d）" % [
				NetSession.my_net_id, NetSession.my_slot])
			return


## 相机跟到"我自己"那台车上：直接 reparent，平滑参数/缩放/限制全都沿用，
## 不用复制第二份相机配置（复制出来的那份迟早和主相机走散）。
func _net_follow(body) -> void:
	if not is_instance_valid(body) or hubs.is_empty():
		return
	var cam = hubs[0].camera
	if not is_instance_valid(cam):
		return
	if cam.get_parent() == body:
		return
	cam.reparent(body, false)
	cam.position = Vector2.ZERO
	cam.enabled = true
	cam.make_current()


## 服务端：执行一条客户端命令。**只认这条连接自己的槽位**——
## 命令包里没有槽位字段，所以客户端在协议层面就说不出"操作别人那台车"。
## 返回 `net/command.gd` 的结果码，原样回执给客户端。
func _net_apply_command(slot: int, cmd: Dictionary) -> int:
	var hub = null
	for h in hubs:
		if int(h.slot) == slot:
			hub = h
			break
	if hub == null:
		return CommandScript.NO_HUB
	var t := int(cmd.get("type", 0))
	if not CommandScript.is_known(t):
		# B 类（对接 / 黑客）也走这里：号占住了，实现留给以后
		return CommandScript.BAD_CMD
	if t == CommandScript.T_RESTART:
		# 整场重建比逐项复位可靠（墙、Nature、控制器、相机都在 _ready 里一次性装配）
		get_tree().reload_current_scene()
		return CommandScript.OK
	var asm = hub.asm
	if not is_instance_valid(asm):
		return CommandScript.NO_VEHICLE
	match t:
		CommandScript.T_SWITCH_CIWS:
			return CommandScript.OK if _toggle_ciws(asm) else CommandScript.NO_TARGET
		CommandScript.T_SWITCH_AA:
			return CommandScript.OK if _toggle_aa(asm) else CommandScript.NO_TARGET
		CommandScript.T_REPAIR:
			return CommandScript.OK if _repair_first_module(asm) else CommandScript.NO_TARGET
		CommandScript.T_BREAK_WRECK:
			return CommandScript.OK if _hurt_first_module(asm) else CommandScript.NO_TARGET
		CommandScript.T_SIGNAL_OVERRIDE:
			return _net_apply_signal(asm, cmd)
	return CommandScript.BAD_CMD


## 接线命令的归属校验：目标模块**和源模块**都必须在这条连接那棵逻辑树上。
## 树上判据与信号面板一致：沿写入者溯源到这台车自己的核心。
func _net_apply_signal(asm, cmd: Dictionary) -> int:
	var uid := int(cmd.get("uid", -1))
	var m = _module_by_uid(uid)
	if m == null or not is_instance_valid(m.assembly):
		return CommandScript.NO_TARGET
	var core = asm.controller_module
	if core == null or m.assembly.signal_source(m) != core:
		return CommandScript.NOT_OWNED
	var src_uid := int(cmd.get("src_uid", -1))
	if src_uid >= 0:
		var src = _module_by_uid(src_uid)
		if src == null or not is_instance_valid(src.assembly):
			return CommandScript.NO_TARGET
		if src.assembly.signal_source(src) != core:
			return CommandScript.NOT_OWNED
	_apply_signal_override(uid, String(cmd.get("port", "")), src_uid, String(cmd.get("semantic", "")))
	return CommandScript.OK


## 客户端键位表：A 类交互 → 命令。返回是否被消费。
## 注意这里**故意不与单机的 V 完全等价**：阶段 25 单机的 V 是浮游盾，而盾不在 A 类枚举里。
## 等 L6 按载具能力分发后再统一；现在客户端按 V 就是"切近防塔"，服务器会回"没有可切"。
func _net_client_key(event: InputEventKey) -> bool:
	var t := -1
	match event.physical_keycode:
		KEY_V:
			t = CommandScript.T_SWITCH_CIWS
		KEY_X:
			t = CommandScript.T_SWITCH_AA
		KEY_Y:
			t = CommandScript.T_REPAIR
		KEY_H:
			t = CommandScript.T_BREAK_WRECK
		KEY_ENTER, KEY_KP_ENTER:
			t = CommandScript.T_RESTART
	if t < 0:
		return false
	var seq := NetSession.send_command(CommandScript.make(t))
	if seq < 0:
		_hint = "还没连上服务器，命令没发出去"
	else:
		_hint = "命令已发出 #%d（%s），等服务器回执" % [seq, CommandScript.type_name(t)]
	return true


## 命令行联机开关（便于在同一台机器上开两个进程验收，也方便以后开无头服务端）：
##   --host            当服务端
##   --connect <ip>    当客户端（观看模式，默认 127.0.0.1）
## 图形界面下的正常入口仍然是 `net/lobby.tscn` 的角色选择。
func _net_read_cmdline() -> void:
	if NetSession.mode != NetSession.SOLO:
		return
	var args := OS.get_cmdline_args()
	for i in args.size():
		match String(args[i]):
			"--host":
				var err := NetSession.start_host()
				if err != "":
					print("[net] %s" % err)
			"--connect":
				var ip := "127.0.0.1"
				if i + 1 < args.size() and not String(args[i + 1]).begins_with("--"):
					ip = String(args[i + 1])
				# 命令行下没有人去点"连接"按钮，所以这里直接连（图形界面走 net/net_overlay.gd）
				var err2 := NetSession.start_client(ip)
				if err2 != "":
					print("[net] %s" % err2)


## 潜行判定：被任意炮台锁定时累计暴露时间；走进撤离圈算成功。
func _tick_stealth(delta: float) -> void:
	if not is_instance_valid(player_assembly):
		return
	var locked := 0
	for a in _stealth_sentries:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		for ab in a.modules[0].def.abilities:
			if ab is Abilities.TurretAI and ab.is_locked():
				locked += 1
	if locked > 0:
		_stealth_exposed += delta
	if _stealth_done:
		return
	var p: Vector2 = player_assembly.global_transform * player_assembly.center_of_mass
	if p.distance_to(_stealth_exit) < 70.0:
		_stealth_done = true
		if _stealth_exposed < 0.05:
			_hint = "潜行成功：全程没被发现"
		else:
			_hint = "潜行成功：累计暴露 %.1f 秒" % _stealth_exposed


## 潜行场景专用：17/18 之外不跑判定、不画探测圈（19 的场地没有炮台也没有撤离点）。
func _stealth_active() -> bool:
	return TEST_STAGE == 17 or TEST_STAGE == 18


func _stealth_hud_text() -> String:
	if not _stealth_active():
		return ""
	if _stealth_done:
		return "\n潜行：已撤离（累计暴露 %.1fs）" % _stealth_exposed
	var locked := 0
	for a in _stealth_sentries:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		for ab in a.modules[0].def.abilities:
			if ab is Abilities.TurretAI and ab.is_locked():
				locked += 1
	if locked > 0:
		return "\n潜行：被 %d 台锁定（累计暴露 %.1fs）" % [locked, _stealth_exposed]
	return "\n潜行：未被发现（累计暴露 %.1fs）" % _stealth_exposed


## 场景 19 的射击平面：读玩家身上第一门可切对空的武器当前模式。
## 状态存在武器能力对象上（跟模块走），所以打掉枪就自然没有平面可切了。
func _plane_hud_text() -> String:
	if TEST_STAGE != 19 or not is_instance_valid(player_assembly):
		return ""
	var plane := "无对空武器"
	for m in player_assembly.modules:
		if not m.is_active():
			continue
		for a in m.def.abilities:
			if a is Abilities.Weapon and a.can_aa:
				plane = "对空 AIR" if a.aa else "对地 GROUND"
	return "\n射击平面：%s（X 切换）    %s" % [plane, _targets_hp_text()]


## 靶子血量清单：19/20 共用。整块被打掉时模块列表会空，必须能显示"已毁"。
func _targets_hp_text() -> String:
	var parts: Array = []
	for t in _plane_targets:
		var a = t["asm"]
		if not is_instance_valid(a) or a.modules.is_empty():
			parts.append("%s 已毁" % t["name"])
			continue
		parts.append("%s %.0f/%.0f" % [t["name"], a.modules[0].hp, a.modules[0].def.hp])
	return "    ".join(parts)


## 场景 20 的 HUD：当前弹道模式、仰角、红线终点与靶子血量。
## 模式与预览共用同一份解（solve_elevation），所以"HUD 说高抛"就一定按高抛打出去。
func _howitzer_hud_text() -> String:
	if TEST_STAGE != 20 or not is_instance_valid(player_assembly):
		return ""
	if _howitzer_aim.is_empty():
		return "\n榴弹炮：没有可用的炮"
	var dist: float = _howitzer_aim["dist"]
	if dist < 1.0:
		return "\n榴弹炮：炮管前方没有目标（鼠标在炮口后方）    %s" % _targets_hp_text()
	var theta: float = _howitzer_aim["theta"]
	var end: Vector2 = _howitzer_aim["end"]
	var mode := "直射（够不着，地面平面）" if theta < 0.0 else "高抛 %.0f°" % rad_to_deg(theta)
	return "\n榴弹炮：%s    装定距离 %.0f    红线终点 (%.0f, %.0f)    %s" % [
		mode, dist, end.x, end.y, _targets_hp_text()
	]


## 场景 21 的 HUD：当前底盘、是否压在矮障碍上、实际系数与速度。
## 系数直接读装配体每帧算出来的那个值，所以 HUD 说 0.35 就一定是 0.35 在生效。
func _low_obstacle_hud_text() -> String:
	if TEST_STAGE == 54:
		return _support_hud_text()
	if TEST_STAGE != 21 or not is_instance_valid(player_assembly):
		return ""
	var asm = player_assembly
	var where := "平地 1.00"
	if asm.low_obstacle_scale < 0.999:
		where = "碎石上 %.2f" % asm.low_obstacle_scale
	return "\n底盘：%s    %s    速度 %.0f    %s" % [
		ModuleDef.chassis_name(asm.chassis), where, asm.linear_velocity.length(), _targets_hp_text()
	]


## 阶段 54：把支撑关系的数值摆到台面上。
## 甲板被蹬着滑时，肉眼追相对位移很慢——没有这行就分不清"没生效"和"太慢"。
func _support_hud_text() -> String:
	if not is_instance_valid(player_assembly):
		return ""
	var asm = player_assembly
	var deck = asm.support
	var head := "底盘：%s · 踩住 %d 块模块" % [
		ModuleDef.chassis_name(asm.chassis), asm.support_count()
	]
	if deck == null or not is_instance_valid(deck):
		return "\n%s · 未踩上甲板" % head
	return "\n%s · 甲板速度 %+.1f px/s · 甲板位移 %+.1f px" % [
		head, deck.linear_velocity.x, deck.global_position.x - 420.0
	]


## 场景 22 的 HUD：每个靶的"总血 + 受损模块数"。
## 受损模块数就是这次改动的观测量：一发榴弹砸在 5 模块长条上，
## 修好之后只会是 1/5，改之前是 5/5。
func _blast_settle_hud_text() -> String:
	if TEST_STAGE != 22 or not is_instance_valid(player_assembly):
		return ""
	var parts: Array = []
	for t in _plane_targets:
		var a = t["asm"]
		if not is_instance_valid(a) or a.modules.is_empty():
			parts.append("%s 已毁" % t["name"])
			continue
		var total := 0.0
		var max_total := 0.0
		var hurt := 0
		for m in a.modules:
			total += maxf(m.hp, 0.0)
			max_total += m.def.hp
			if m.hp < m.def.hp:
				hurt += 1
		var hps: Array = []
		for m in a.modules:
			hps.append(int(round(maxf(m.hp, 0.0))))
		# 多模块靶把逐块血量摊开显示（顺序 = 生成顺序 = 左→右），
		# 一眼就能看出"这一发只有一块变了"
		var list_txt := "" if hps.size() <= 1 else " %s" % str(hps)
		parts.append("%s 血 %.0f/%.0f 受损 %d/%d%s" % [
			t["name"], total, max_total, hurt, a.modules.size(), list_txt
		])
	var aim_txt := ""
	if not _howitzer_aim.is_empty() and float(_howitzer_aim["dist"]) >= 1.0:
		var theta: float = _howitzer_aim["theta"]
		var mode := "直射"
		if theta >= 0.0:
			mode = "高抛 %.0f°" % rad_to_deg(theta)
		aim_txt = "榴弹炮 %s 装定 %.0f    " % [mode, _howitzer_aim["dist"]]
	return "\n爆炸结算：" + aim_txt + "    ".join(parts)


## 场景 9：环绕 UAV 的当前模式与距离。模式是脚本能力自己写进模块状态的，
## HUD 只念出来——它不参与决策，也不猜行为。
func _orbit_hud_text() -> String:
	if TEST_STAGE != 9:
		return ""
	if _orbit_uav == null or not is_instance_valid(_orbit_uav) or _orbit_uav.modules.is_empty():
		return "\nUAV：已析构"
	var m = _orbit_uav.modules[0]
	# 脚本模块被打瘫后 input 不再解析，uav_mode 会停在最后一次的值——不能照念，
	# 否则屏幕写着"环绕"、机体其实已经在飘。
	if not m.is_active():
		return "\nUAV：脚本模块%s —— 只剩惯性" % ("成残骸" if m.state == Types.State.WRECK else "已消失")
	var mode := str(m.get_state(&"uav_mode", &"idle"))
	var mode_txt := "静止"
	if mode == "chase":
		mode_txt = "接近"
	elif mode == "orbit":
		mode_txt = "环绕"
	return "\nUAV：%s    距离 %.0f    核心 %.0f/%.0f" % [
		mode_txt,
		float(m.get_state(&"uav_dist", 0.0)),
		maxf(m.hp, 0.0), m.def.hp,
	]


## 玩家身上第一门榴弹炮：[{module, ability}]。枪被打瘫/拆掉就自然没有了。
func _find_howitzer() -> Variant:
	for m in player_assembly.modules:
		if not m.is_active():
			continue
		for a in m.def.abilities:
			if a is Abilities.Howitzer:
				return {"module": m, "ability": a}
	return null


## 每帧重算瞄准预览（射线查询放在物理帧，不放在 _draw 里）：
## **炮管固定**：白线沿炮管指向画，长度 = 鼠标在炮管轴上的投影距离；
## 红线同方向，长度 = min(该距离, 最大射程, 第一处挡路的正常墙)。
## 弹道在高处的部分可以从墙上方飞过去，只有"该点的弹道高度 < 墙高"才算被挡。
func _refresh_howitzer_preview() -> void:
	_howitzer_aim = {}
	if TEST_STAGE != 20 and TEST_STAGE != 22:
		return
	if not is_instance_valid(player_assembly):
		return
	var found = _find_howitzer()
	if found == null:
		return
	var m = found["module"]
	var h = found["ability"]
	var xf: Transform2D = player_assembly.global_transform * m.local_xform
	var muzzle: Vector2 = xf * h.muzzle_offset
	# 炮管朝向 = 模块自身的 +X。它不是炮塔，瞄准点只能沿这条线调远近。
	var dir: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
	var aim: Vector2 = player_assembly.mouse_world
	if not aim.is_finite():
		aim = get_global_mouse_position()
	var dist: float = maxf((aim - muzzle).dot(dir), 0.0)
	var aim_point: Vector2 = muzzle + dir * dist
	var theta: float = h.solve_elevation(dist)
	var end := aim_point
	if dist >= 1.0:
		if theta < 0.0:
			# 退化直射：z ≡ 0，于是任何正常墙都会让红线立刻停下
			end = _first_wall_stop(muzzle, dir, dist, 0.0, 0.0, 0.0)
		else:
			var reach: float = minf(dist, h.max_range())
			end = _first_wall_stop(
				muzzle, dir, reach,
				h.bullet_speed * cos(theta), h.bullet_speed * sin(theta), h.gravity
			)
	_howitzer_aim = {"muzzle": muzzle, "aim": aim_point, "end": end, "theta": theta, "dist": dist}


## 沿投影线找"第一处挡路的正常墙"，返回红线终点。
## 已经判过"飞越"的墙加进排除表继续往后找：同一发弹不会在同一个墙上停两次。
func _first_wall_stop(
	from: Vector2, dir: Vector2, max_dist: float,
	v_h: float, v_z: float, g: float
) -> Vector2:
	var space := get_world_2d().direct_space_state
	if space == null:
		return from + dir * max_dist
	var pos := from
	var remain := max_dist
	var done := 0.0
	var skip: Array[RID] = []
	for i in 8:
		if remain <= 0.5:
			break
		var q := PhysicsRayQueryParameters2D.create(pos, pos + dir * remain, Types.LAYER_NATURE)
		q.exclude = skip
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			return pos + dir * remain
		var point: Vector2 = hit["position"]
		var travelled: float = done + (point - pos).dot(dir)
		var z := 0.0
		if v_h > 0.0001:
			var t: float = travelled / v_h
			z = v_z * t - 0.5 * g * t * t
		if z < Types.H_AIR:
			return point
		skip.append(hit["collider"].get_rid())
		var step: float = (point - pos).dot(dir) + 2.0
		pos = point + dir * 2.0
		remain -= step
		done += step
	return pos + dir * maxf(remain, 0.0)


## 瞄准预览：白线=意图（炮口 → 鼠标），红线=实际终点（含终止标记）。
func _draw_howitzer() -> void:
	if _howitzer_aim.is_empty():
		return
	var muzzle: Vector2 = _howitzer_aim["muzzle"]
	var aim: Vector2 = _howitzer_aim["aim"]
	var end: Vector2 = _howitzer_aim["end"]
	draw_line(muzzle, aim, Color(1.0, 1.0, 1.0, 0.35), 2.0)
	draw_line(muzzle, end, Color(1.0, 0.32, 0.28, 0.9), 2.0)
	draw_circle(end, 7.0, Color(1.0, 0.32, 0.28, 0.22))
	draw_arc(end, 7.0, 0.0, TAU, 20, Color(1.0, 0.32, 0.28, 0.95), 2.0)


## 榴弹的调试绘制：地面画投影点，高度按系数抬到屏幕上。
## 抬升只是"看得出它现在多高"，不参与任何判定。
func _draw_grenades() -> void:
	for a in assemblies:
		if not is_instance_valid(a) or not a.has_altitude:
			continue
		var lift := Vector2(0.0, -a.altitude * 0.35)
		draw_circle(a.global_position, 4.0, Color(1.0, 0.65, 0.25, 0.18))
		draw_circle(a.global_position + lift, 5.0, Color(1.0, 0.68, 0.25, 0.95))
		draw_arc(a.global_position + lift, 5.0, 0.0, TAU, 12, Color(0.0, 0.0, 0.0, 0.6), 1.0)


## 右上角显示当前可夺取的 scope（capture_scope）。空就清空隐藏。
func _update_scope_hud() -> void:
	if _scope_label == null:
		return
	# 电子战被屏蔽时这块面板没有意义（"右键选 · K 连打"都进不去），连标题一起收掉
	if _ew_blocked():
		_scope_label.text = ""
		return
	if not is_instance_valid(player_assembly) or player_assembly.capture_scope.is_empty():
		_scope_label.text = ""
		return
	var names := PackedStringArray()
	for m in player_assembly.capture_scope:
		if is_instance_valid(m):
			names.append(module_name(m))
	var vw := get_viewport_rect().size.x
	_scope_label.text = "可夺取 scope（右键选 · K 连打）\n%s" % "、".join(names)
	_scope_label.size = Vector2(300, 0)
	_scope_label.position = Vector2(vw - 316, 12)


func _update_hud() -> void:
	_update_scope_hud()
	# 视图模型：HUD 只认这一份纯数据，不再直读刚体/模块对象。
	# 数据源是**我自己**那台车：客户端没有车时这里就是空的（面板/读数全空），
	# 不会拿"正在观看的那台车"冒充"我的车"。
	var own = _local_assembly()
	_view = ViewBuilderScript.build(own, {
		"model_name": DemoDefs.model_name(_current_model),
		"score": score,
		"kills_goal": MINOTAUR_COUNT,
		"destroyed": destroyed_count,
	}, _signal_tree_groups())
	# 面板只读视图模型：数据从哪来（本机引擎 / 下行快照）它们不关心
	if signal_panel != null:
		signal_panel.view = _view
	if power_console != null:
		# 控制台默认跟着本机那台车；内容层 bind 过别的车时，给它做另一份视图
		var ct = _console_target()
		if ct == own:
			power_console.view = _view
		else:
			power_console.view = ViewBuilderScript.build(ct, {
				"model_name": DemoDefs.model_name(_current_model),
				"score": score,
				"kills_goal": MINOTAUR_COUNT,
				"destroyed": destroyed_count,
			})
	var drift_txt := "    · 漂移" if _view.drift else ""
	var bake_txt := ""
	if _view.has_vehicle:
		var com: Vector2 = _view.com
		bake_txt = "\n速度 %.0f px/s   模块 %d   形状 %d   质量 %.2f   质心 (%.1f, %.1f)   惯量 %.0f   ω %.2f" % [
			_view.speed,
			_view.module_count, _view.shape_count, _view.mass,
			com.x, com.y, _view.inertia, _view.omega
		]
	var keys := "[F 对接 · G 解除 · U 无线连接 · 左键开火 · 右键点敌人=雷达锁定 · 右键点地=指挥 · H 打残骸 · Y 修复 · R 助推 · T 悬浮]"
	if TEST_STAGE == 16:
		keys = "[左键开火 · V 盾开合 · B 测试弹 · U 无线连接 · H 打残骸 · Y 修复]"
	if TEST_STAGE == 17:
		keys = "[WASD 移动 · 左键开火（会暴露）· V 盾开合 · U 无线连接 · H 打残骸 · Y 修复]"
	if TEST_STAGE == 18:
		keys = "[WASD 移动 · 左键开火（全向暴露）· V 盾开合 · U 无线连接 · H 打残骸 · Y 修复]"
	if TEST_STAGE == 19:
		keys = "[WASD 移动 · 左键开火 · X 切换对空/对地 · V 盾开合 · H 打残骸 · Y 修复]"
	if TEST_STAGE == 20:
		keys = "[WASD 移动 · 左键开炮 · 鼠标=沿炮管装定距离（白=意图 红=实际）· H 打残骸 · Y 修复]"
	if TEST_STAGE == 21:
		keys = "[WASD 移动 · 左键开火 · 1 履带 / 2 轮式 / 3 机甲 / 4 悬浮 · H 打残骸 · Y 修复]"
	if TEST_STAGE == 22:
		keys = "[WASD 移动 · B 定点引爆一发 · 左键开炮（鼠标沿炮管装定距离）· H 打残骸 · Y 修复]"
	if TEST_STAGE == 9:
		keys = "[WASD 移动 · 左键开火 · H 打 UAV 核心 · Y 修复]"
	if TEST_STAGE == 23:
		keys = "[WASD 移动 · V 摆臂 · 左键开火 · H 打残骸 · Y 修复]"
	if TEST_STAGE == 24:
		keys = "[WASD 移动 · V 卷起/展开 · 左键开火 · H 打残骸 · Y 修复]"
	if TEST_STAGE == 25:
		keys = "[WASD 移动 · 左键开火 · X 切对空/对地 · V 盾开合 · Enter 重开]"
	if TEST_STAGE == 55:
		keys = "[WASD 移动 · 左键开火 · 左侧滑条=总出力 · 5 加满燃料 · Y 修复]"
	_label.text = "%s    击杀 %d / %d    析构 %d    %s%s%s%s%s%s%s%s%s%s%s%s" % [
		_view.model_name, _view.score, _view.kills_goal, _view.destroyed, keys, drift_txt, bake_txt, _shield_hud_text(), _stealth_hud_text(), _plane_hud_text(), _howitzer_hud_text(), _low_obstacle_hud_text(), _blast_settle_hud_text(), _orbit_hud_text(), _hinge_hud_text(), _chain_hud_text()
	]
	# 概念示例关的任务指引由 level 自己的独立标签显示（不跟这串读数抢位置、不会被覆盖）
	if _hint != "":
		_label.text += "\n> " + _hint
	# 内容开关：被屏蔽的功能在读数区单列一行，避免玩家按了没反应却找不到原因
	var off: Array = []
	if _ew_blocked():
		off.append("电子战（EMP 照常）")
	if _dock_blocked():
		off.append("对接 / 解除对接")
	if not off.is_empty():
		_label.text += "\n[内容开关] 已屏蔽：%s —— 引擎保留，换内容即恢复" % "、".join(off)
	# 链路操作历史（最上面那条就是 _hint，没重复的必要）
	if _link_log_lines.size() > 1:
		_label.text += "\n" + "\n".join(_link_log_lines.slice(0, _link_log_lines.size() - 1))
	if DEBUG_MODE:
		_label.text += "\n[DEBUG] 碰撞伤害关闭"


## 场景 24：整条链的角度、最大跟靶误差、以及各段血量。
## 误差取"最差那一段"——链式伺服的问题总是从最外段开始放大，
## 看平均值会把末段的抖掩盖掉。
func _chain_hud_text() -> String:
	if TEST_STAGE != 24:
		return ""
	if _chain.is_empty():
		return "\n多段链：无"
	var angles := PackedStringArray()
	var hp := PackedStringArray()
	var worst := 0.0
	for rec in _chain:
		var asm = rec["asm"]
		var hinge = rec["hinge"]
		if not is_instance_valid(asm) or asm.modules.is_empty():
			angles.append("--")
			hp.append("--")
			continue
		var m = asm.modules[0]
		angles.append("%.0f" % hinge.angle_deg)
		hp.append("%.0f" % maxf(m.hp, 0.0) if m.state == Types.State.ACTIVE else "残")
		if hinge.last_error < INF:
			worst = maxf(worst, hinge.last_error)
	return "\n多段链：%d 段  角 %s  最大误差 %.1fpx  血 %s" % [
		_chain.size(), "/".join(angles), worst, "/".join(hp)
	]


## 场景 23：铰接臂的角度、目标与跟靶误差，外加它自己的血。
## 角度是"指令已执行到哪"，误差是"伺服跟不跟得上"——两件事分开显示，
## 摆得慢（rate_deg）和跟不住（kp 太小）一眼就能区分。
func _hinge_hud_text() -> String:
	if TEST_STAGE != 23:
		return ""
	if _hinge_arm == null or not is_instance_valid(_hinge_arm) or _hinge_arm.modules.is_empty():
		return "\n铰接臂：已毁"
	var m = _hinge_arm.modules[0]
	var st := "残骸" if m.state != Types.State.ACTIVE else "%.0f/%.0f" % [maxf(m.hp, 0.0), m.def.hp]
	return "\n铰接臂：角 %.0f° → %.0f°    误差 %.1fpx    血 %s" % [
		_hinge.angle_deg, _hinge.angle_target,
		float(_hinge.last_error) if _hinge.last_error < INF else 0.0, st
	]


## 场景 16 的盾状态：两块盾的功能血量 + 当前开/闭。走"独立刚体"的模块血量，
## 所以打到盾上扣的是盾自己的血，不经过主体。
func _shield_hud_text() -> String:
	if _shield_asms.is_empty():
		return ""
	var names := ["盾L", "盾R"]
	var parts: Array = []
	for i in _shield_asms.size():
		var a = _shield_asms[i]
		var nm: String = names[i] if i < names.size() else "盾%d" % i
		if not is_instance_valid(a) or a.modules.is_empty():
			parts.append("%s 已毁" % nm)
			continue
		var m = a.modules[0]
		var st := "残骸" if m.state != Types.State.ACTIVE else ("闭" if _shields_closed else "开")
		parts.append("%s %.0f/%.0f %s" % [nm, m.hp, m.def.hp, st])
	return "\n" + "    ".join(parts)


func _on_assembly_destroyed(assembly) -> void:
	# 先把"这是谁的车"问清楚：车毁了不等于人没了，hub 留着等下一台车（联机重连就靠这个）。
	for h in hubs:
		if h.asm == assembly:
			h.detach()
			if h == hubs[hub_focus]:
				_label.text = "载具损毁 · %s · 击杀 %d" % [DemoDefs.model_name(_current_model), score]
			return
	destroyed_count += 1
	score += 1
	_update_hud()


func _random_safe_position() -> Vector2:
	var fallback := Vector2.ZERO
	for _i in 120:
		var pos := Vector2(
			_rng.randf_range(-MAP_RANGE, MAP_RANGE),
			_rng.randf_range(-MAP_RANGE, MAP_RANGE)
		)
		fallback = pos
		var ok := true
		for center in _wall_centers:
			if pos.distance_to(center) < SAFE_RADIUS:
				ok = false
				break
		if ok:
			return pos
	return fallback


## 离开战术图（撤离 / 回主菜单 / 观瞄取消 / 打击观测结束 / 退出游戏）时，
## 把这一格"现在长什么样"写回**战役副本**（DESIGN §25.15）：
## 死掉的敌人、炸塌的墙、打残的母舰、触发过的事件，下次进来都按这一份。
## 非战役关卡（--level 指到别处、普通单人开局）在这里什么都不做。
## 联机观看端不写：它看到的是服务器快照，本地文件不该被它改。
func _exit_tree() -> void:
	if _net_watch or NetSession.mode == NetSession.CLIENT:
		return
	# 双向结算（§26.12）：编队带出去、这一程又没开回来的载具，资产留在这一格，
	# 账本里那条删掉。必须在 `dump` 之前——dump 要按"它还活着"把位置与损伤写进副本。
	var left: Array = Fleet.release_left(self)
	if not left.is_empty():
		print("[fleet] 留在关卡（不进账本）：%s" % str(left))
	var rec: Dictionary = LevelStateScript.dump(self)
	if bool(rec.get("ok", false)):
		var c: Dictionary = rec.get("counts", {})
		print("[level] 关卡状态写回副本 %s（敌人 %d · 舰船 %d · 无主载具 %d · 塌墙 %d）" % [
			String(rec.get("path", "")), int(c.get("npcs", 0)), int(c.get("hulls", 0)),
			int(c.get("loose", 0)), int(c.get("walls_fallen", 0))])
