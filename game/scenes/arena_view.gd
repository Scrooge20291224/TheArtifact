extends Node2D

## 对局视图（v0.0.5 重构 view 层 M1 最小闭环，REBUILD_MAP M1）。
##
## 职责只有四件，多一件都不做（反向边教训：arena.gd 6200 行就是这么开始的）：
##   1. 造玩家（vehicles.json 的 player_demo 出厂清单，数据驱动）并接 Human 输入；
##   2. 从 JSON 加载关卡（与回归测试同一条 load_level 路）；
##   3. 画地面：统一高度模型的**可视化**——按 nature.height_at 采样上色，
##      斜坡分档/高台一肉眼可见（这就是通行/视野/曲射三条规则共用的那份数据）；
##   4. 每物理帧 tick 控制器（玩家 Human + NPC VisionAI 同构），相机追玩家。
##
## HUD / 胜负 / 战役流程 / 黑幕是 M2+ 的活，这里只有一行操作提示 + 一行状态。

const TypesScript = preload("res://engine/core/types.gd")
const NetLog = preload("res://engine/net/net_log.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ArenaSpaceScript = preload("res://engine/sim/world/arena_space.gd")
const ControllerScript = preload("res://engine/sim/input/controller.gd")
const InputSourcesScript = preload("res://engine/sim/input/input_sources.gd")
const VehiclePrefabsScript = preload("res://game/prefabs/vehicles.gd")
const VisionViewScript = preload("res://engine/view/vision_view.gd")
const SignalViewScript = preload("res://engine/view/signal_view.gd")
## 地形高度视觉层（0.0.6 terrain_view 移植）：等高线/崖线/边界裁剪色带。
## 只读 height_at + height_layers 两个原语，地形本体不动（0.0.5 口径）。
const TerrainViewScript = preload("res://engine/view/terrain_view.gd")
const TerrainProbeScript = preload("res://engine/view/terrain_probe.gd")
const KeybindPanelScript = preload("res://engine/view/hud/keybind_panel.gd")
const KeybindsScript = preload("res://engine/sim/input/keybinds.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
## EW 信号场（L3-1 拔河攻方乘子）：断链阈值 BROKEN_QUALITY 的唯一来源。
const SignalFieldScript = preload("res://engine/sim/rules/signal_field.gd")
## 视线判据（L3-1 跳板配对链的遮挡两档）：与感知/链路刷新同源。
const VisibilityRulesScript = preload("res://engine/sim/rules/visibility.gd")
const FxLayerScript = preload("res://engine/net/view/fx_layer.gd")
const FxScript = preload("res://engine/net/view/fx.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const GameSession = preload("res://game/scenes/game_session.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
## 战略打击（DESIGN §25.14）：计划是会话，导演是关前阶段，两者都不属于 arena。
const StrikePlanScript = preload("res://engine/strategy/strike_plan.gd")
const StrikeMissionScript = preload("res://game/prefabs/strike_mission.gd")
## 离场写回（DESIGN §25.15）：关卡副本 + 双向舰队结算，两条都只在离开战术图那一下。
const LevelStateScript = preload("res://engine/strategy/level_state.gd")
const FleetScript = preload("res://engine/strategy/fleet.gd")
## 富尔顿结算层号（与 `fleet.gd` 同源，不复制数字）
const FultonRulesScript = preload("res://engine/sim/rules/fulton_rules.gd")
const NetSessionScript = preload("res://engine/net/session/net_session.gd")
const NetplayViewScript = preload("res://game/scenes/netplay_view.gd")
## 战役进关（§26.12 P4）：编队、账本、空投布场。
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const FleetSpawn = preload("res://engine/strategy/fleet_spawn.gd")
const DeployPlaceScript = preload("res://game/prefabs/deploy_place.gd")
## 关卡点名的玩家载具（`player.build`）：装配台导出的 `data/builds/<名字>.json`。
## 与单人战役账本是两条路——自定义关卡 / 多人房主建关由关卡自己说"这一局用哪台车"。
const BuildFileScript = preload("res://game/prefabs/build_file.gd")
const LevelLoaderScript = preload("res://game/prefabs/level_loader.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentManifestScript = preload("res://game/framework/content_manifest.gd")
const MissingResourceDialog = preload("res://game/framework/missing_resource_dialog.gd")
## 局内读数（DESIGN §17）：视图模型 + 出力控制台（燃料条 / 总出力 / 分模块限幅）。
const ViewBuilderScript = preload("res://engine/view/model/view_builder.gd")
const PowerConsoleScript = preload("res://engine/view/hud/power_console.gd")

const MENU_SCENE := "res://game/scenes/main_menu.tscn"
## U 的选取量程（0.0.6 原值 260）：不是无线量程，而是"伸手够得着"的距离。
## 无线量程管链路成不成立，这个只管"站位太远就别让我误点"。
const LINK_PICK_RANGE := 260.0
## 玩家载具出厂清单（vehicles.json）。以后舰队/车库接进来后这里换编队选择。
const PLAYER_VEHICLE := &"player_demo"
## 地面采样步长：50px 一格，3000² 场地 = 3600 次采样，只在加载时算一次。
const GROUND_STEP := 50.0

const C_TEXT := Color(0.92, 0.96, 1.0, 0.96)
const C_DIM := Color(0.55, 0.63, 0.72, 0.9)
const C_GROUND := Color(0.10, 0.12, 0.145)
const C_GROUND_HIGH := Color(0.72, 0.66, 0.46)
const C_GRID := Color(1.0, 1.0, 1.0, 0.028)
const C_BOUNDS := Color(0.4, 0.8, 0.9, 0.35)
const C_LOW := Color(0.045, 0.055, 0.07, 0.92)

var sim = null
## 联机视图适配层（ Solo 模式不实例化；快照 ↔ 场、按键 ↔ 命令都在那里）。
var _netplay = null
## 关前导演（观瞄打击 / 观测打击；空投布场将来也走这里）。非 null 时它接管输入与相机。
## 只认三条接口：`wants_input / handle_input / tick`（`engine/view/level_phase.gd`）。
var _phase = null
## 关前阶段挂起世界（布场期间）：物理 / AI / 黑幕 / HUD 都停，画面归导演。
var _world_suspended := false
var _hud_layer: CanvasLayer = null
var _power = null
## 视图模型刷新节流：HUD 只念数字，不必每帧重建一份
var _view_tick := 0.0
var _model_name := ""
var _vision = null
var _signal = null
## 地形高度视觉层（RefCounted，不进场景树，由本节点 _draw 驱动）
## 与数值探针（Node2D HUD，F9 切换）。0.0.6 terrain_view/terrain_probe 移植。
var _terrain_view = null
var _terrain_probe = null
## 模块键位面板（B 键开关）
var _keybind_panel = null

## 游戏动作注册表（2026-12-27 键位解耦）：场景级动作不再各写一个按键分支。
## 按键链统一按 Keybinds.key_of(id, 默认键) 解析派发，键位面板经
## Keybinds.action_list() 自动枚举。加一个新动作 = 这里多登记一条。
## K 入侵连打是轮询型（fn=null），在 _tick_hijack 里用 key_of 解析。
var _actions: Array = []


func _register_actions() -> void:
	_actions = [
		{"id": "game:wireless_link", "label": "无线配对 / 入侵链",
			"default_key": KEY_U, "fn": _act_wireless_link},
		{"id": "game:dock", "label": "对接 / 强制对接",
			"default_key": KEY_F, "fn": _act_dock},
		{"id": "game:undock", "label": "解除对接",
			"default_key": KEY_G, "fn": _act_undock},
		{"id": "game:hijack_tap", "label": "入侵连打（每按一下推一格）",
			"default_key": HIJACK_KEY, "fn": null},
		{"id": "game:refuel", "label": "加满燃料（测试）",
			"default_key": KEY_5, "fn": _act_refuel},
		{"id": "game:server_panel", "label": "服务端管理面板（联机）",
			"default_key": KEY_F6, "fn": _act_server_panel},
	]
	for a in _actions:
		KeybindsScript.register_action(String(a["id"]), String(a["label"]),
			int(a["default_key"]))


func _act_wireless_link() -> void:
	_try_wireless_link()


func _act_dock() -> void:
	if _dock_blocked():
		_hint = "对接已由内容层屏蔽（当前 demo 不提供；引擎保留）"
	else:
		_try_dock()


func _act_undock() -> void:
	if _dock_blocked():
		_hint = "解除对接已由内容层屏蔽（当前 demo 不提供；引擎保留）"
	else:
		_try_undock()


func _act_refuel() -> void:
	if is_instance_valid(sim.player_assembly):
		sim.player_assembly.refuel()
		_hint = "燃料已加满"


## 服务端管理面板（2026-12-28）：房主在局内审批客户端自带载具 / 配置放行规则。
## 面板本体由 netplay_view.start() 在房主角色下创建；这里只做开关派发。
func _act_server_panel() -> void:
	if _netplay == null:
		return
	if NetSessionScript.mode != NetSessionScript.HOST:
		_set_hint("只有房主可以打开服务端管理面板")
		return
	_netplay.toggle_panel()


## 电子战可视化层（入侵链路 / 拔河条），只读 `sim.duels`。
var _ew = null
## 右键多选的"下一拳打谁"集合（0.0.6 `hijack_sel`，黄框）：
## 选中只是"下一拳的目标"，按 K 那一帧开成场后清空——开打后与选中无关，右键取消不了。
var hijack_sel: Array = []
## 鼠标悬停命中的模块（物理帧里算一次，悬浮层只读）与顶层悬浮层节点（0.0.6 HoverLayer）。
var _hover_module = null
var _hover_layer = null
## 临时提示（HUD 第二行，给 U/K 这类"按了没反应"一个说法）。
var _hint := ""
var _link_log_lines: Array = []
var _pulse := 0.0
var _hint_t := 0.0
var _player_vision := 0.0
var _cam: Camera2D = null
var _zoom := 0.8
var _hud: Label = null
## 左下角武器面板（2026-12-22 用户定）：列出当前载具全部武器与其射击模式，
## 点击行切换对空/对地（can_aa 武器才响应，单模式武器点了没效果）。
## 行是 Button：悬停/点击被面板消费，不会漏进 _unhandled_input 触发开火。
var _weapon_panel: VBoxContainer = null
var _weapon_rows: Array = []  # [{btn: Button, ab, module}]，与玩家装配体 abilities 对齐
var _bounds := Rect2()
var _ground_cells: Array = []
## 静态背景子画布（GroundLayer）：只在关卡加载与地形变化时重画一次。
var _ground_layer = null
var _low_rects: Array = []
## 榴弹炮瞄准预览缓存（移植 v0.0.6 的障碍拦截线）：
## muzzle / aim / end / theta / dist。每物理帧重算，_draw 只管画。
var _howitzer_aim: Dictionary = {}
## 直射武器瞄准预览缓存（2026-12-22：直射也有高度侧视截面）：
## muzzle / aim / end / aa。玩家没有榴弹炮时显示这一条。
var _direct_aim: Dictionary = {}


## ---- 宿主契约（关前导演 / 离场写回读这几项） ----
## 0.0.6 里 arena 本体就是仿真宿主；0.0.5 拆成 view + sim 两层，
## 这里只做**只读转发**，不留第二份状态（`player_assembly` 改了要能落回 sim）。
var player_assembly:
	get:
		return sim.player_assembly if sim != null else null

var assemblies:
	get:
		return sim.assemblies if sim != null else []

var bake:
	get:
		return sim.bake if sim != null else null

var lifecycle:
	get:
		return sim.lifecycle if sim != null else null

var nature:
	get:
		return sim.nature if sim != null else null


func _ready() -> void:
	_read_net_cmdline()
	# 进关前先顺着内容清单把这一关需要的 JSON 全走一遍：载具、载具引用的模块、
	# 模块引用的材质……缺任何一份就报「找不到资源 xxx」并原路返回，不带半份数据进战场。
	var missing := ContentManifestScript.missing_resources(GameSession.level_id)
	if not missing.is_empty():
		_show_missing_and_return(missing)
		return
	InputSourcesScript.mouse_fire_held = false
	if NetSessionScript.mode != NetSessionScript.SOLO:
		_netplay = NetplayViewScript.new()
		_netplay.setup(self)
	sim = ArenaSimScript.new()
	add_child(sim)
	# 富尔顿命中后结算（`bus.fulton_resolved`）：引擎只广播，入账 / 撤场 / 提示在这里接。
	sim.bus.fulton_resolved.connect(_on_fulton_resolved)
	# 战略打击的两个视角（观瞄 / 观测打击）都**不生成玩家载具**（§25.14）：
	# 前者是"看这一格的地形，点一个打击点"，后者是"看导弹飞进来炸"——
	# 都不是玩家下车打架。判据只有 `StrikePlan.mode`，普通开局永远是 false。
	if _strike_spectate():
		_spawn_strike_view()
		return
	_spawn_player()
	# 联机房主必须以 freeplay 加载。语义澄清（2026-12-29 用户定）：
	# story=战役，从地图边界进出口进场，根本不碰 PlayerSpawnNature；
	# 但联机直接开局不是战役（CampaignEntry 未激活），loader 仍走标记路径，
	# 而关卡声明的 mode=story 时房主出生会按 consume.story=true 把标记拆掉
	# （真机日志实锤：「关卡里没有 player 出生标记」，载具全落烘焙原位）。
	# 联机的出生方式是 PlayerSpawnNature（campaign_entry.gd 的分工注明），
	# 材质表里 freeplay 显式不拆标记（consume.freeplay=false）——按它加载。
	var load_mode := ""
	if NetSessionScript.mode == NetSessionScript.HOST:
		load_mode = "freeplay"
	var out: Dictionary = sim.load_level(GameSession.level_id, load_mode)
	# 加载记录挂两份（同一份字典）：`sim` 上那份给 `LevelState.dump` 用，
	# 本节点这份给关前导演 `bounds()` 与 `_register_loose` 用。
	set_meta(&"level_load", out)
	_bounds = _arena_bounds(out)
	# 静态背景层（2026-12-29 帧率批）：z=-1 排在所有 z=0 内容（本画布的
	# 动态线框、sim 里的车与弹、黑幕）之下，绘制顺序与原先画在本 _draw
	# 里时一致；缓存完成后立即画一次，此后只随地形变化重画。
	_ground_layer = GroundLayer.new()
	_ground_layer.game = self
	_ground_layer.z_index = -1
	add_child(_ground_layer)
	_cache_ground()
	_collect_low_obstacles()
	_ground_layer.queue_redraw()
	# 联机客户端：摆场完成后、建 HUD 之前冻结本地模拟，第一帧读数就是空的。
	if NetSessionScript.mode == NetSessionScript.CLIENT:
		_netplay.enter_watch()
	_build_hud()
	_build_camera(_spawn_point(out))
	_vision = VisionViewScript.new()
	_vision.setup(self, sim)
	if _player_vision > 0.0:
		_vision.radius = _player_vision
	_signal = SignalViewScript.new()
	_signal.setup(self, sim)
	# 地形高度视觉层（0.0.6 terrain_view）：等高线/崖线/色带贴在地面之上、
	# 网格之下。只读 height_at + height_layers，地形本体不动。平地零开销。
	# 可损墙被打矮时 nature_blocker.height_changed → invalidate 重烘焙。
	_terrain_view = TerrainViewScript.new()
	for c in sim.get_children():
		if c is NatureBlocker:
			# 地形视觉在静态层里重放：invalidate 重烘焙之外，还要让静态层
			# 下一帧重画一次（烘焙缓存更新后不重画就看不见新崖线）。
			(c as NatureBlocker).height_changed.connect(_on_height_changed)
	# 地形数值探针（0.0.6 terrain_probe）：鼠标指向任意点 → 实时读
	# height_at/friction + 玩家到该点的黑幕地表视线与 los_ok。默认开启，F9 切换。
	_terrain_probe = TerrainProbeScript.new()
	add_child(_terrain_probe)
	_terrain_probe.setup(sim.nature, func() -> Array:
		var car = sim.player_assembly
		if car == null or not is_instance_valid(car):
			return []
		return [car.global_transform * car.center_of_mass,
			TerrainRulesScript.EYE_H, car.get_control_forward()])
	# 模块键位面板（B 键开关）：列出游戏动作 + 玩家车监听键盘的能力，点击改键
	# 写 user://keybinds.json（按 id 全局覆盖）。启动时装载覆盖表 + 登记游戏动作。
	KeybindsScript.load()
	_register_actions()
	_keybind_panel = KeybindPanelScript.new()
	add_child(_keybind_panel)
	_keybind_panel.assembly_provider = func() -> Variant:
		var car = sim.player_assembly
		return car if car != null and is_instance_valid(car) else null
	# 通用操作行（2026-12-31 用户定案：键位面板是唯一的按键说明书）：
	# **按车况生成**——装了手控武器才列左键开火、武器能对空才列 X、
	# 装了推进器才列驾驶键。车上没有的键不出现，面板永远不会"说谎"。
	_keybind_panel.general_rows_provider = func() -> Array:
		var rows: Array = []
		var car = sim.player_assembly
		if car == null or not is_instance_valid(car):
			return rows
		var manual := false      # 车上有手控武器（Fulton 抓钩不算）
		var can_aa := false      # 有武器能对空（X 有意义）
		var can_drive := false   # 有推进器（驾驶键有意义）
		for e in car.abilities:
			var ab = e["ability"]
			if ab is AbilitiesScript.Fulton:
				continue
			if ab is AbilitiesScript.Weapon:
				manual = true
				if ab.aa_allowed():
					can_aa = true
			if not (e["module"].def.thrusters.is_empty()):
				can_drive = true
		if manual:
			rows.append({"key": "左键", "desc": "开火（按住连射）"})
			if can_aa:
				rows.append({"key": "X", "desc": "对空 / 对地 切换"})
		rows.append({"key": "右键", "desc": "点敌人锁定雷达 · 点空白解锁 · 入侵选中 / 指挥点"})
		rows.append({"key": "滚轮", "desc": "缩放视角"})
		if can_drive:
			rows.append({"key": "W / S", "desc": "前进 / 后退"})
			rows.append({"key": "A / D", "desc": "转向（出厂鼠标转向，信号面板可切回键盘）"})
			rows.append({"key": "Q / E", "desc": "横移"})
			rows.append({"key": "空格", "desc": "手刹"})
		return rows
	# 进关一次性指路：按键表在 B 面板里，接线在右下角信号面板（左上角不再常驻文字）
	_set_hint("按 B 查看键位与改键 · 右下角「信号」改接线", 6.0)
	# 黄框/红角标只读这里的选中集合：视图层不另存一份状态
	# 悬浮归属提示 + 全场配对箭头（0.0.6 HoverLayer，顶层 z=100）
	_hover_layer = HoverLayer.new()
	_hover_layer.game = self
	add_child(_hover_layer)
	# 爆炸圈 / 激光束：DamageNature 只往 Fx 全局表推条目，必须有 FxLayer 才画得出来。
	# 层号在 FxLayer 里取 DrawLayers.FX_TOPMOST（> 黑幕 90），爆炸不会被阴影挡住。
	FxScript.clear()
	add_child(FxLayerScript.new())
	queue_redraw()
	# 空投布场（§26.12 P4b）：带编队进关时**先把载具放下来，再开打**。
	# 布场期间世界挂起、编队不摊开——进关当场摊开只保证"彼此不叠"，不看墙，
	# 巨型载具就会落进墙里被卡死（用户实测）。
	if not _begin_deploy_placement():
		# 不带编队 / 已经放好：其余载具按包围盒排开（放完再开打）。
		_spawn_deploy_escorts()
	if _netplay != null:
		_netplay.start()


## 命令行联机开关（同机双进程验收 / 无头服务端）：`--host` / `--connect <ip>`。
## 图形界面下的正常入口仍是主菜单的「联机」大厅。
func _read_net_cmdline() -> void:
	if NetSessionScript.mode != NetSessionScript.SOLO:
		return
	var args := OS.get_cmdline_args()
	args.append_array(OS.get_cmdline_user_args())
	for i in args.size():
		match String(args[i]):
			"--host":
				var err := NetSessionScript.start_host()
				if err != "":
					print("[net] %s" % err)
			"--connect":
				var ip := "127.0.0.1"
				if i + 1 < args.size() and not String(args[i + 1]).begins_with("--"):
					ip = String(args[i + 1])
				var err2 := NetSessionScript.start_client(ip)
				if err2 != "":
					print("[net] %s" % err2)


## 资源缺失 / 无效 id：报「找不到资源 xxx」或「无效的id:xxxx」，确认后回进关前的界面。
## 这里不生成 sim、不摆场，避免半截数据把关卡拉起来再炸一堆二次错误。
func _show_missing_and_return(missing: PackedStringArray) -> void:
	MissingResourceDialog.show(self, missing, GameSession.return_scene,
		"返回上一界面，请检查内容目录。", func() -> void:
			GameSession.external_file = ""
			ContentResolver.set_level_file(""))


# ---------------------------------------------------------------- 战略打击视角

## 观瞄（`targeting`）与观测打击（`strike`）都不生成玩家载具：玩家本人不在这儿。
## 普通开局永远是 false——判据只有 `StrikePlan.mode`，不做别的推断。
func _strike_spectate() -> bool:
	var m: String = StrikePlanScript.mode
	return m == StrikePlanScript.MODE_TARGETING or m == StrikePlanScript.MODE_STRIKE


## 打击视角的进场：**不生成玩家载具**，但关卡里的敌人照常摆——这一发就是来炸它们的。
## 不走普通开局那套（相机跟车 / 黑幕 / 武器面板 / 状态读数），相机归打击导演自己管。
func _spawn_strike_view() -> void:
	var out: Dictionary = sim.load_level(GameSession.level_id)
	set_meta(&"level_load", out)
	_bounds = _arena_bounds(out)
	# 打击视角同样要静态背景（网格/边界框；地面格与矮障碍该视角本来就不缓存）
	_ground_layer = GroundLayer.new()
	_ground_layer.game = self
	_ground_layer.z_index = -1
	add_child(_ground_layer)
	_ground_layer.queue_redraw()
	# 爆炸圈 / 激光束靠 Fx 全局表 + FxLayer 才画得出来：导弹炸开的画面就是它。
	FxScript.clear()
	add_child(FxLayerScript.new())
	print("[strike] 打击视角（%s）：不生成玩家载具 · 场上装配体 %d"
		% [StrikePlanScript.mode, sim.assemblies.size()])
	_open_phase(StrikeMissionScript.new())


## 关前导演上台：arena 只认 `wants_input / handle_input / tick` 三条接口，
## 不认"是哪个导演"（观瞄打击、空投布场将来共用这一段）。
func _open_phase(node) -> void:
	_phase = node
	add_child(_phase)
	_phase.setup(self)


# ---------------------------------------------------------------- 战役进关 / 空投布场

## 玩家主控车 = 编队第一台（`CampaignPlan.deploy_ids[0]` 的账本快照）。
## 编队为空（普通单人开局 / 观瞄打击）→ 返回空，调用方回落到出厂模板，行为一字不变。
func _campaign_prefab() -> Dictionary:
	if CampaignPlan.deploy_ids.is_empty():
		return {}
	var id := String(CampaignPlan.deploy_ids[0])
	var p: Dictionary = PlayerFleet.as_prefab(id)
	if p.is_empty():
		push_warning("[deploy] 编队里的 %s 不能当主控车（不在账本 / 没有核心 / 没有快照），回落到出厂模板" % id)
		return {}
	print("[deploy] 用舰队载具 %s：%d 块模块" % [id, (p["specs"] as Array).size()])
	return p


## 带编队进关：先把载具放下来，再开打。返回 true = 这一局已经进入布场模式。
func _begin_deploy_placement() -> bool:
	if not CampaignPlan.needs_placement():
		return false
	if NetSessionScript.mode != NetSessionScript.SOLO:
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


## 不算布场的编队（比如没带编队、或已经放好）：其余载具按包围盒排开。
## 主控车**留在进场点**（不重排）：玩家从哪边进场，队友就得摆在他看得见的地方。
func _spawn_deploy_escorts() -> void:
	var ids: Array = CampaignPlan.deploy_ids
	print("[deploy] 出击编队：%s" % str(ids))
	if ids.size() <= 1:
		return
	var entries: Array = []
	var origin := Vector2.ZERO
	var reserved: Array = []
	var main = sim.player_assembly
	if is_instance_valid(main):
		var main_box: Rect2 = main.local_aabb()
		origin = main.global_position + main_box.get_center()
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
		_place_escort(entries[i], centres[i])


## 生成一台随队载具（只生成、不摆位，也不登记进 `assemblies`）。
##
## 随队车**不走玩家主控车那条 prefab 路**：那是"带核心的车"，航母/无线机本来就没核心，
## 会被整台跳过。"模块行 → 装配体"本身归 `FleetSpawn`（和关卡里那些 `loose` 载具同一条路），
## 这里只补两件编队自己的事：登记成本格的无主载具、量出包围盒给布场用。
func _spawn_escort(id: String) -> Dictionary:
	var rec: Dictionary = PlayerFleet.find(id)
	if rec.is_empty():
		push_warning("[deploy] 随队载具 %s 不在账本里，跳过" % id)
		return {}
	var spawned: Dictionary = FleetSpawn.spawn(sim.bake, rec)
	if spawned.is_empty():
		return {}
	var asm = spawned["asm"]
	# **必须登记进这一格的加载记录**：`level_state.dump` 只遍历记录里的表，
	# 不在表里的装配体不会被写回副本——母舰"丢在关卡里却消失"就是漏了这一步。
	_register_loose(asm, id, rec)
	return {"asm": asm, "id": id, "hull": bool(spawned["hull"]),
		"box": PlayerFleet.footprint_box(rec)}


## 按落点摆一台随队载具并登记进物理世界。
func _place_escort(e: Dictionary, centre: Vector2) -> void:
	var box: Rect2 = e["box"]
	var asm = e["asm"]
	asm.position = centre - box.get_center()
	asm.rotation = 0.0
	if not sim.assemblies.has(asm):
		sim.assemblies.append(asm)
	print("[deploy] 落点 %s：中心 %.0f,%.0f 尺寸 %.0f×%.0f" % [String(e["id"]),
		centre.x, centre.y, box.size.x, box.size.y])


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
		_place_escort(e, centre)


## 把一台编队载具登记成这一格的"无主载具"（`level_load.loose`，§25.15 / §26.12）。
##
## 契约只有一条：**场上不是玩家控制的东西，离场时都要被快照写回**。
## 不登记就写不进副本，于是"丢在关卡里的母舰"下次进关凭空消失；
## 同时舰队账本里那条还在，变成能反复带出来的幽灵载具。
func _register_loose(asm, fleet_id: String, rec: Dictionary) -> void:
	if not is_instance_valid(asm) or fleet_id.is_empty() or rec.is_empty():
		return
	var res = get_meta(&"level_load", null)
	if not (res is Dictionary):
		# 不是 LevelLoader 摆的场（自由任务 / 联机）：这一格没有副本可写，无需登记
		return
	var loose: Array = (res as Dictionary).get("loose", [])
	loose.append({
		"fleet_id": fleet_id,
		"kind": String(rec.get("kind", "npc")),
		"base": String(rec.get("base", "")),
		"npc": String(rec.get("npc", "")),
		"blueprint": String(rec.get("blueprint", "")),
		"faction": int(TypesScript.Faction.PLAYER),
		"asm": asm,
	})
	(res as Dictionary)["loose"] = loose


## 挂起世界（关前阶段用）：物理 / AI / 黑幕 / HUD 都停，画面归导演。
## 谁挂起谁恢复——`suspend_world(false)` 之后镜头仍由调用者决定交给谁。
func suspend_world(on: bool) -> void:
	_world_suspended = on
	if _vision != null:
		_vision.fog_enabled = not on
	if is_instance_valid(_hud_layer):
		_hud_layer.visible = not on
	if _power != null:
		_power.visible = not on


## 出力写路径：面板只管"滑条被拖到多少"，落点在这里（联机时改走命令通道）。
func _set_output_scale(v: float) -> void:
	var asm = sim.player_assembly
	if is_instance_valid(asm):
		asm.output_scale = v


func _set_module_output(uid: int, v: float) -> void:
	var asm = sim.player_assembly
	if is_instance_valid(asm):
		asm.module_output[uid] = v


## 布场结束（玩家按 Enter）：按落点生成随队载具，把镜头交还给玩家。
## 主控车不在这里生成——它一直在场，布场期间被导演"静音"，放下的那一刻已经按落点摆回去了。
func finish_deploy_placement() -> void:
	_phase = null
	_spawn_placed_fleet()
	suspend_world(false)
	_update_status()
	if is_instance_valid(_cam):
		_cam.enabled = true
		_cam.make_current()


## 布场取消（Esc / 主控车没放就按 Enter）：回战略地图，镜头不交还（场景马上换掉）。
func abort_deploy_placement() -> void:
	_phase = null
	suspend_world(false)


# ---------------------------------------------------------------- 离场写回

## 离开战术图（撤离 / 回主菜单 / 观瞄取消 / 打击观测结束 / 退出游戏）时，
## 把这一格"现在长什么样"写回**战役副本**（DESIGN §25.15）：
## 死掉的敌人、炸塌的墙、打残的母舰、触发过的事件、丢在关卡里的载具，
## 下次进来都按这一份；没有这一下，"这一格发生过什么"就全丢了。
##
## 非战役关卡（主菜单选内置关、打开本地 JSON）这里什么都不做——
## `dump` 自己按副本路径判，普通开局 `source_path` 是空的。
func _exit_tree() -> void:
	if _netplay != null:
		_netplay.stop()
	if _vision != null:
		_vision.shutdown()  # rings 后台任务必须等完，防回调打在已释放对象上
	if sim == null:
		return
	# 联机观看端不写：它看到的是服务器快照，本地文件不该被它改。
	if NetSessionScript.mode == NetSessionScript.CLIENT:
		return
	# 双向结算（§26.12）：编队带出去、这一程又没开回来的载具，资产留在这一格，
	# 账本里那条删掉。必须在 `dump` 之前——dump 要按"它还活着"把位置与损伤写进副本。
	var left: Array = FleetScript.release_left(self)
	if not left.is_empty():
		print("[fleet] 留在关卡（不进账本）：%s" % str(left))
	var rec: Dictionary = LevelStateScript.dump(self)
	if not bool(rec.get("ok", false)):
		return
	var c: Dictionary = rec.get("counts", {})
	print("[level] 关卡状态写回副本 %s（敌人 %d · 舰船 %d · 无主载具 %d · 塌墙 %d）" % [
		String(rec.get("path", "")), int(c.get("npcs", 0)), int(c.get("hulls", 0)),
		int(c.get("loose", 0)), int(c.get("walls_fallen", 0))])


# ---------------------------------------------------------------- 玩家

## 玩家 = vehicles.json 的 player_demo 出厂清单烘焙成装配体，控制器挂车体核心。
## 必须赶在 load_level 之前：NPC 的 VisionAI 与出生点回写都读 host.player_assembly。
## 本机玩家（以及联机服务端为新连接玩家）共用的载具 prefab 决议：
## 入口选的车 → 关卡点名 → 战役编队第一台 → 出厂模板。
func net_player_prefab() -> Dictionary:
	var prefab: Dictionary = _selected_build_prefab()
	if prefab.is_empty():
		prefab = _level_player_prefab()
	if prefab.is_empty():
		prefab = _campaign_prefab()
	if prefab.is_empty():
		prefab = VehiclePrefabsScript.get_prefab(
			PLAYER_VEHICLE, TypesScript.Faction.PLAYER)
	return prefab


## 联机客户端**没带载具**时的出场车（2026-12-28）：关卡点名 → 战役编队 → 出厂模板。
## 刻意不吃房主自己在入口选的车——那是房主的车，不该静默套给每个空手进来的客户端。
func factory_net_prefab() -> Dictionary:
	var prefab: Dictionary = _level_player_prefab()
	if prefab.is_empty():
		prefab = _campaign_prefab()
	if prefab.is_empty():
		prefab = VehiclePrefabsScript.get_prefab(
			PLAYER_VEHICLE, TypesScript.Faction.PLAYER)
	return prefab


func _spawn_player() -> void:
	var prefab: Dictionary = net_player_prefab()
	if prefab.is_empty() or prefab.get("specs", []).is_empty():
		push_error("[view] 玩家载具 %s 造不出来（检查 vehicles.json / modules.json）"
			% String(PLAYER_VEHICLE))
		return
	var asm = sim.bake.spawn_component(prefab["specs"])
	if asm == null:
		push_error("[view] 玩家装配体烘焙失败")
		return
	var hi := int(prefab.get("hull_index", 0))
	if hi < 0 or hi >= asm.modules.size():
		hi = 0
	asm.controller_module = asm.modules[hi]
	sim.player_assembly = asm
	sim.assemblies.append(asm)
	var ctrl: ControllerScript = ControllerScript.new()
	ctrl.slot = sim.players.claim_slot()
	ctrl.players = sim.players
	ctrl.source = InputSourcesScript.Human.new()
	ctrl.assemblies = [asm]
	sim.controllers.append(ctrl)
	# 出厂接线（vehicles.json 的 wiring）：player_demo 默认把 hull.turn 接到
	# hull.steer（MouseAim 输出）= 鼠标转向；在右下角信号面板点「默认」即切回键盘 A/D。
	_player_vision = float(prefab.get("vision", 0.0))
	_model_name = String(prefab.get("npc", prefab.get("base", PLAYER_VEHICLE)))
	_apply_prefab_wiring(prefab, asm)
	# 账本里的**模块状态**要落到场上那台车：打瘫的进关卡还是瘫的，打没的压根不装。
	# 与装配间预览同一条路（`PlayerFleet.apply_rows`）。
	if prefab.has("rows"):
		PlayerFleet.apply_rows(asm, prefab["rows"])


## 主菜单下拉选的车（`BuildFile.selected`，DESIGN §23.9）。
## 空 / 文件不在 → 空字典并**静默**回落："没配过车"不是失败。
func _selected_build_prefab() -> Dictionary:
	var build_name := String(BuildFileScript.selected).strip_edges()
	if build_name.is_empty() or not BuildFileScript.exists(build_name):
		return {}
	return _build_prefab(build_name, "入口选的载具", false)


## 关卡里点名的玩家载具：`"player": {"build": "<名字>"}`。
## `<名字>` 是装配台导出到 `data/builds/<名字>.json` 的那台车（默认名 `player`）。
## 没有这个字段 / 读不出来 → 返回空，调用方回落到战役编队或出厂模板。
func _level_player_prefab() -> Dictionary:
	var lv: Dictionary = LevelLoaderScript.level_def(GameSession.level_id)
	var pl = lv.get("player", null)
	if not (pl is Dictionary):
		return {}
	var build_name := String((pl as Dictionary).get("build", "")).strip_edges()
	if build_name.is_empty():
		return {}
	return _build_prefab(build_name, "关卡点名的载具", true)


## build 名字 → prefab。`loud_missing` = 文件不在也报错：关卡写错了要喊出来，
## 入口选的那份不在只当"没配过车"。坏文件一律报错并回落（BuildFile 的纪律：
## 宁可开局报错，也不带半台车进战场）。
func _build_prefab(build_name: String, what: String, loud_missing: bool) -> Dictionary:
	if not BuildFileScript.exists(build_name):
		if loud_missing:
			push_error("[view] %s %s 不存在（%s）"
				% [what, build_name, BuildFileScript.rel_path(build_name)])
		return {}
	var bad: String = BuildFileScript.check(build_name)
	if not bad.is_empty():
		push_error("[view] %s %s 不可用：%s（回落到下一档）" % [what, build_name, bad])
		return {}
	var prefab: Dictionary = BuildFileScript.load_build(build_name, TypesScript.Faction.PLAYER)
	if prefab.is_empty():
		push_error("[view] %s %s 读不出来（%s）"
			% [what, build_name, BuildFileScript.rel_path(build_name)])
		return {}
	print("[view] 玩家载具 ← %s %s（%d 块模块）"
		% [what, BuildFileScript.rel_path(build_name), (prefab.get("specs", []) as Array).size()])
	return prefab


func _apply_prefab_wiring(prefab: Dictionary, asm) -> void:
	var roles: Array = prefab.get("roles", [])
	var wiring: Array = prefab.get("wiring", [])
	var hull_index := int(prefab.get("hull_index", -1))
	var applied := 0
	for w in wiring:
		if not (w is Dictionary):
			continue
		var dst = _role_module(roles, asm, String(w.get("module", "")), hull_index)
		var src = _role_module(roles, asm, String(w.get("source", "")), hull_index)
		if dst != null and src != null:
			asm.set_signal_override(dst, StringName(w.get("input", "")),
				src, StringName(w.get("output", "")))
			applied += 1
		else:
			NetLog.v("[wiring] 丢弃接线 %s ← %s·%s（角色解析不到，hull_index=%d）" % [
				String(w.get("input", "")), String(w.get("source", "")),
				String(w.get("output", "")), hull_index])
	NetLog.v("[wiring] %d/%d 条落到载具 #%d（hull_index=%d）" % [
		applied, wiring.size(), asm.net_id, hull_index])


## 角色名 → 模块。0.0.6 口径（`_prefab_role_module`）："hull" 直接按
## `hull_index` 解析。vehicles.json 的出厂清单带 `roles` 数组，走上面的表；
## 而 `BuildFile.from_parsed`（玩家配装 / **客户端上传的载具**）不返回 roles
## ——不回落 hull_index 的话，自带车的出厂接线（鼠标驾驶 turn ← hull·steer）
## 会被**静默**丢掉，表现为"接线=无、鼠标动了车不转"。
func _role_module(roles: Array, asm, role: String, hull_index := -1):
	if role.is_empty():
		return null
	for i in roles.size():
		if i >= asm.modules.size():
			break
		if String(roles[i]) == role:
			return asm.modules[i]
	if role == "hull" and hull_index >= 0 and hull_index < asm.modules.size():
		return asm.modules[hull_index]
	return null


# ---------------------------------------------------------------- 相机 / HUD

func _build_camera(at: Vector2) -> void:
	_cam = Camera2D.new()
	_cam.global_position = at
	_cam.zoom = Vector2(_zoom, _zoom)
	add_child(_cam)
	_cam.enabled = true
	_cam.make_current()


func _build_hud() -> void:
	_hud_layer = CanvasLayer.new()
	_hud_layer.layer = 10
	add_child(_hud_layer)
	# 左上角写死的按键表已删（2026-12-31 用户定案）：挡视线、跟别的东西抢位置、
	# 还会跟车况脱节（没装的模块也写在那）。键位说明的唯一出处 = B 键位面板。
	_hud = Label.new()
	_hud.add_theme_font_size_override("font_size", 15)
	_hud.add_theme_color_override("font_color", C_TEXT)
	_hud.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_hud.offset_left = 18
	_hud.offset_bottom = -8
	# 多行状态从屏幕底线**向上**长：默认向下长的话，第二行就被裁到屏幕外，
	# "拔河 xx%" 和 U/K 的提示永远看不见（实测踩过）。
	_hud.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_hud_layer.add_child(_hud)
	_build_weapon_panel(_hud_layer)
	# 左侧常驻出力控制台：燃料条 / 满推剩余秒数 / 总出力 / 分模块限幅
	_power = PowerConsoleScript.new()
	add_child(_power)
	_power.on_output_scale = _set_output_scale
	_power.on_module_output = _set_module_output


## 左下角武器面板：标题 + 每把武器一行 Button。行文本每帧刷新（模式状态），
## 行集合只在玩家装配体的武器清单变化时重建（出厂车 abilities 固定，实际只建一次）。
func _build_weapon_panel(layer: CanvasLayer) -> void:
	_weapon_panel = VBoxContainer.new()
	_weapon_panel.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_weapon_panel.offset_left = 18
	_weapon_panel.offset_top = -30
	_weapon_panel.offset_bottom = -30
	# 锚在左下角后向上生长：行数变化时面板始终贴着底部
	_weapon_panel.grow_horizontal = Control.GROW_DIRECTION_END
	_weapon_panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	layer.add_child(_weapon_panel)
	var title := Label.new()
	title.text = "── 武器 ──"
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", C_DIM)
	_weapon_panel.add_child(title)


## 武器行的显示口径：手控直射炮看仰角上限推导的对空资格（对空/对地），
## 榴弹炮只有曲射，近防塔是自动拦截，抓钩（Fulton 是 Weapon 子类）不算武器不进面板。
## 对空/对地档位按模块状态读（aa_mode，与 X 切换同一份）。
func _weapon_mode_text(ab, module = null) -> String:
	if ab is AbilitiesScript.Weapon:
		if ab is AbilitiesScript.Howitzer:
			return "曲射"
		return ("对空" if ab.mode_aa(module) else "对地") if ab.aa_allowed() else "直射"
	if ab is AbilitiesScript.TurretAI:
		return "自动拦截"
	return ""


func _refresh_weapon_panel() -> void:
	if _weapon_panel == null:
		return
	var p = sim.player_assembly
	if not is_instance_valid(p):
		_weapon_panel.visible = false
		_weapon_rows.clear()
		return
	_weapon_panel.visible = true
	# 武器清单： abilities 里挑武器类（排除 Fulton 抓钩这类继承自 Weapon 的非武器）
	var weapons: Array = []
	for e in p.abilities:
		var ab = e["ability"]
		if ab is AbilitiesScript.Fulton:
			continue
		if ab is AbilitiesScript.Weapon or ab is AbilitiesScript.TurretAI:
			weapons.append({"ab": ab, "module": e["module"]})
	# 行集合与武器清单不一致（载具换装/首次进入）→ 整体重建
	if _weapon_rows.size() != weapons.size():
		for row in _weapon_rows:
			row["btn"].queue_free()
		_weapon_rows.clear()
		for w in weapons:
			var btn := Button.new()
			btn.flat = true
			btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
			btn.add_theme_font_size_override("font_size", 15)
			btn.add_theme_color_override("font_color", C_TEXT)
			btn.add_theme_color_override("font_disabled_color", C_DIM)
			var ab = w["ab"]
			var module = w["module"]
			var body = p
			btn.pressed.connect(func() -> void:
				# 点击切换射击模式：与 X 键同一个入口（trigger 收 KEY_X）。
				# 对空资格不成立的武器 trigger 直接返回 false，点了没效果。
				if is_instance_valid(body):
					ab.trigger(body, module, KEY_X)
				)
			_weapon_panel.add_child(btn)
			_weapon_rows.append({"btn": btn, "ab": ab, "module": module})
	# 每帧刷新行文本与可点态
	for i in _weapon_rows.size():
		var row = _weapon_rows[i]
		var ab = row["ab"]
		var label: String = ModuleDefsScript.label(weapons[i]["module"].def.id)
		var mode: String = _weapon_mode_text(ab, row["module"])
		var switchable: bool = (ab is AbilitiesScript.Weapon) and ab.aa_allowed()
		row["btn"].disabled = not switchable
		row["btn"].text = "%s　%s%s" % [label, mode, "（点击/X 切换）" if switchable else ""]


func _update_status() -> void:
	if _hud == null:
		return
	var p = sim.player_assembly
	if not is_instance_valid(p):
		_hud.text = "等待进场…" \
			if NetSessionScript.mode == NetSessionScript.CLIENT else "载具已损毁"
		_hud.add_theme_color_override("font_color", Color(1.0, 0.5, 0.45))
		return
	var speed: float = p.linear_velocity.length()
	var h: float = TerrainRulesScript.height_at(sim.nature, p.global_position)
	# 指针地形检查（调试用，2026-12-22）：光标处的统一高度模型读数。
	# 直射可达与黑幕同源（direct_fire_reach），可用来核对"两种阴影"的通过性：
	# 可达距离 == 光标距离 → 直射无遮挡；否则显示地形在某 t 处爬升越线。
	var mouse := get_global_mouse_position()
	var reg = sim.nature.region_at(mouse)
	var reg_txt := "平地"
	if reg != null:
		reg_txt = "区域高 %.0f（带 %d）" % [reg.height, reg.band]
	var dist := mouse.distance_to(p.global_position)
	var dir: Vector2 = (mouse - p.global_position).normalized() if dist > 1.0 else Vector2.RIGHT
	var eye: float = TerrainRulesScript.chassis_eye(p.chassis)
	var reach: float = TerrainRulesScript.direct_fire_reach(
		sim.nature, p.global_position, dir, dist, eye)
	var fire_txt := "直射可达" if reach >= dist - 0.5 else "地形挡在 %.0f/%.0f" % [reach, dist]
	# 武器射击模式（2026-12-22）：左下角武器面板逐把列出并支持点击切换（见下）。
	_refresh_weapon_panel()
	_hud.text = "速度 %4.0f px/s    阻力 %.2f/s（减速 %.0f px/s²）    地面高度 %5.1f    场上装配体 %d\n指针 (%.0f, %.0f)  地表高 %5.1f  %s  距离 %.0f  %s" % [
		speed, p.linear_damp, p.linear_damp * speed, h, sim.assemblies.size(),
		mouse.x, mouse.y, TerrainRulesScript.height_at(sim.nature, mouse), reg_txt, dist, fire_txt]
	# 拔河读条的文字版：条子还没画（那要一层带自己重绘节拍的画布），
	# 但 U/K 必须有可读反馈，否则手动验收只能靠猜。
	var duels := _duel_text()
	if not duels.is_empty():
		_hud.text += "\n" + duels
	if _hint_t > 0.0 and not _hint.is_empty():
		_hud.text += "\n" + _hint
	_hud.add_theme_color_override("font_color", C_TEXT)


## 玩家参与的拔河场（攻/守两种视角）压成一行。没有场返回空串。
func _duel_text() -> String:
	if sim == null or not is_instance_valid(sim.player_assembly):
		return ""
	var parts: Array = []
	for d in sim.duels:
		var t = d.target
		if t == null or not is_instance_valid(t):
			continue
		var role := "攻" if d.attacker == null else "守"
		parts.append("%s %s %.0f%%" % [role, String(t.def.id), float(d.progress) * 100.0])
	return "拔河  " + " / ".join(parts) if not parts.is_empty() else ""


# ---------------------------------------------------------------- 主循环

func _physics_process(delta: float) -> void:
	if sim == null:
		return
	if NetSessionScript.mode == NetSessionScript.CLIENT and _netplay != null:
		# 客户端：仿真（控制器 / 物理 / AI）已在 enter_watch 冻结，快照投影在
		# watch_step 里套用；但**视图层必须照跑**——黑幕 FogLayer 出生就是
		# enabled 且视野区间为空，没人喂它就是一整屏黑（盖住地形）；地形 /
		# 网格的 _draw 重绘、相机跟随、信号读数也全在这段里（2026-12-28 真机）。
		_netplay.watch_step(delta)
		_view_step(delta)
		return
	_pulse += delta
	# 关前导演（观瞄 / 观测打击）：它接管的只是输入与相机，物理照常推——
	# 导弹要飞、NPC 要动，都得靠下面这一段。
	if _phase != null:
		_phase.tick(delta)
	# 布场期间世界挂起：物理 / AI / 读数都不推，只有导演在动（它自己管相机与放置）。
	if _world_suspended:
		return
	# 控制器统一 tick：玩家 Human 与 NPC VisionAI 走同一个 InputSource 口。
	# 旧 arena.gd 把这段揉在主循环里，重构后 view 层只做"每帧问一次"。
	# 鼠标世界坐标：MouseAim 与瞄准口都读它，必须在 step_physics 之前刷新。
	if is_instance_valid(sim.player_assembly):
		# 有注入点（headless 测试 / 无鼠标环境）优先用注入：真实鼠标会把
		# 测试写进 mouse_world 的瞄准点每帧覆盖掉，榴弹炮就会静默拒射。
		sim.player_assembly.mouse_world = InputSourcesScript.mouse_world_override \
			if InputSourcesScript.mouse_world_override.is_finite() \
			else get_global_mouse_position()
	# 悬停命中（0.0.6 `_update_hover_layer` 的输入）：不筛敌我，自己的模块也显示。
	_hover_module = _module_at(get_global_mouse_position())
	_update_hover_layer()
	for c in sim.controllers:
		c.tick(delta)
	# 装配体逐帧物理步进：推力、摩擦、能力、地形触探全在 step_physics 里。
	# 漏掉这一步的表现就是"控制器收到了输入、车却一动不动"。
	sim.assemblies = sim.assemblies.filter(func(a): return is_instance_valid(a))
	for a in sim.assemblies:
		a.step_physics(delta)
	# EW 噪声脉冲场衰减（§28.5）：EMP 弹/EMP 环的 ttl 推进，空表零开销。
	sim.tick_ew_pulses(delta)
	# 强夺读条：必须在装配体步进之后推——候选判定读的是这一帧的控制源与位姿（0.0.6 顺序）。
	# 电子战被内容层屏蔽时整条链路（入侵 / 防守对抗 / 敌方登舰）都不推进：
	# 屏蔽发生在入口，引擎里的实现对局外保留，以后要回来只需关掉 flag。
	if not _ew_blocked():
		_tick_hijack(delta)
	# 我夺下的炮留在它的车上，鼠标瞄准、左键开火（0.0.6 顺序）
	_captured_gun_step(delta)
	# 敌方登舰：自己开过来强焊，然后反过来敲你的核心（0.0.6 顺序）
	if not _ew_blocked() and not _dock_blocked():
		_foe_boarding_step(delta)
	# 0.0.6 `dock_demo.tick` 原文 1200：每帧重绘。这同时覆盖 `arena.gd` `_physics_process`
	# 5484-5512 的按需条件（富尔顿窗口 / 对抗条 / 链路箭头 / 最后一场断开那一帧）。
	# 漏掉这一句，画在 `_draw()` 里的选中黄框 / 归属旗 / 有向链路虚线就会钉在旧坐标。
	_view_step(delta)
	if NetSessionScript.mode == NetSessionScript.HOST and _netplay != null:
		_netplay.host_step(delta)


## 视图层帧尾（主机与联机客户端共用）：只读纯数据 / 快照投影，不推仿真。
## HUD 武器面板 0.1s 一重建、地形与对抗条的 _draw 重绘、黑幕与信号读数、
## 相机跟随（客户端跟着自己的影子车）、瞄准预览。漏掉这段的表现就是
## "客户端黑屏、镜头钉死、HUD 冻结"。
func _view_step(delta: float) -> void:
	_view_tick += delta
	if _power != null and _view_tick >= 0.1:
		_view_tick = 0.0
		_power.view = ViewBuilderScript.build(sim.player_assembly, {
			"model_name": _model_name, "score": 0, "kills_goal": 0, "destroyed": 0})
	queue_redraw()
	if _hint_t > 0.0:
		_hint_t = maxf(_hint_t - delta, 0.0)
	if _vision != null:
		_vision.update(delta, _zoom)
	if _signal != null:
		_signal.update(delta)
	if is_instance_valid(_cam):
		var target := _cam.global_position
		if is_instance_valid(sim.player_assembly):
			target = sim.player_assembly.global_position
		_cam.global_position = _cam.global_position.lerp(
			target, clampf(delta * 6.0, 0.0, 1.0))
	_refresh_howitzer_aim()
	_update_status()


func _unhandled_input(event: InputEvent) -> void:
	# 资源缺失弹窗期间 sim 未建：所有游戏输入一律不接，交还弹窗/返回按钮
	if sim == null:
		return
	# 联机客户端的 A 类交互只发命令，绝不在影子世界本地执行
	if NetSessionScript.mode == NetSessionScript.CLIENT and _netplay != null \
			and event is InputEventKey and _netplay.client_key(event):
		get_viewport().set_input_as_handled()
		return
	# 关前导演先看：它接了的事，arena 一律不管（那一屏根本没有玩家的车，
	# 左键开火 / Esc 回菜单落到这里只会走进"操作一台不存在的车"的分支）。
	if _phase != null and _phase.wants_input(event):
		get_viewport().set_input_as_handled()
		_phase.handle_input(event)
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			InputSourcesScript.mouse_fire_held = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			_try_right_click(get_global_mouse_position())
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_set_zoom(_zoom * 1.1)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_set_zoom(_zoom / 1.1)
	elif event is InputEventKey and (event as InputEventKey).pressed:
		var k := event as InputEventKey
		var key: int = k.keycode if k.keycode != 0 else k.physical_keycode
		# 元级键不进解耦体系（2026-12-27）：B 是改键面板开关本身、F3 黑雾/F9 地形
		# 探针是调试、ESC 是导航——这些被玩家改丢就没救了，保持硬编码。
		if key == KEY_ESCAPE:
			InputSourcesScript.mouse_fire_held = false
			get_tree().change_scene_to_file(GameSession.return_scene)
		elif key == KEY_B and _keybind_panel != null:
			_keybind_panel.toggle()
		elif key == KEY_F3:
			if _vision != null:
				_vision.fog_enabled = not _vision.fog_enabled
		elif key == KEY_F9:
			if _terrain_probe != null:
				_terrain_probe.toggle()
		else:
			# 解耦派发（2026-12-27 键位统一）：先游戏动作（注册表按 Keybinds
			# 解析），再模块能力兜底（能力各自比对 key_of(def_id, 默认键)）。
			# 加一个新动作 = _register_actions 多登记一条，不写按键分支。
			var handled := false
			for a in _actions:
				if a["fn"] == null:
					continue
				if key == KeybindsScript.key_of(String(a["id"]), int(a["default_key"])):
					a["fn"].call()
					handled = true
					break
			if not handled and not k.echo and is_instance_valid(sim.player_assembly):
				sim.player_assembly.try_abilities(key)


func _set_zoom(v: float) -> void:
	_zoom = clampf(v, 0.3, 2.5)
	if is_instance_valid(_cam):
		_cam.zoom = Vector2(_zoom, _zoom)


# ---------------------------------------------------------------- 电子战入口（U 建链 / K 连打）

## 世界坐标下最上层的 Artifact 模块。点空白返回 null。
func _module_at(world_pos: Vector2) -> Variant:
	var space := get_world_2d().direct_space_state
	var q := PhysicsPointQueryParameters2D.new()
	q.position = world_pos
	q.collision_mask = TypesScript.LAYER_ARTIFACT
	q.collide_with_areas = false
	for h in space.intersect_point(q, 4):
		var body = h.get("collider")
		if body is AssemblyBody:
			var m = body.module_for_shape(int(h.get("shape", 0)))
			if m != null:
				return m
	return null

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
		elif not is_instance_valid(sim.player_assembly) or src != sim.player_assembly.controller_module:
			tag = "敌方"
	# 血量一起显示：打模块的时候要能看出"还差几发"，否则只能靠数爆炸声。
	var hp_now := int(round(maxf(float(m.hp), 0.0)))
	var hp_max := int(round(maxf(float(m.def.hp), 0.0)))
	_hover_layer.text = "%s  ·  %s  ·  HP %d/%d" % [String(m.def.id), tag, hp_now, hp_max]
	_hover_layer.jam = clampf(float(m.jam), 0.0, 1.0)
	_hover_layer.queue_redraw()

# ---------------------------------------------------------------- 右键：选目标 / 停手 / 原右键

func _try_right_click(world_pos: Vector2) -> void:
	if not is_instance_valid(sim.player_assembly):
		return
	# 入侵选中优先：右键点在"能下手/正在打"的模块上时只切选中，不再落到雷达锁定与指挥。
	# 目标都指着敌人了，玩家要的显然不是"让僚机开过去"。
	# 电子战被内容层屏蔽时这一支整段不参与，右键回到雷达锁定/指挥。
	if not _ew_blocked() and _try_hijack_select(world_pos):
		return
	var hit = _module_at(world_pos)
	var used: bool = sim.player_assembly.handle_click(hit)
	if hit == null:
		if sim.player_assembly.handle_command_click(world_pos):
			_hint = "指挥点 → (%.0f, %.0f)" % [world_pos.x, world_pos.y]
		elif used:
			# 点空白 = 解锁（2026-12-31 用户实测：解锁也得看得见，不然玩家
			# 不知道自己现在是锁着还是没锁，按 G 被拒时无从判断差在哪步）。
			_hint = _radar_hint()
	else:
		_hint = _radar_hint()

## 这块模块能不能被我选成入侵目标：活着、不是我自己这一组的、且有一条通道打得到它。
## 通道 = 已经焊在本车里（强制对接），或者双方之间有一条活着的入侵链路（按 U 建）。
## D12：被 EMP 打满（is_active 假）或被 k 锁定的模块不可选。
func _is_hijackable(m) -> bool:
	if not is_instance_valid(m) or not m.is_live():
		return false
	# D12：被 EMP 打满（is_active 假）或正处 k 锁（自身/祖先）中的模块不可选。
	if not m.is_active() or _is_hack_locked(m):
		return false
	if not is_instance_valid(sim.player_assembly):
		return false
	var mine = sim.player_assembly.controller_module
	if mine == null or not mine.is_live():
		return false
	if m == mine:
		return false
	# 归我方核心的都不是目标——自己黑自己毫无意义。
	# 例外：强夺进来的敌方核心按阵营认它（faction 不同），不能当成自己人。
	var mr = m.assembly.owner_root(m) if is_instance_valid(m.assembly) else null
	if mr == mine:
		return false
	if mr == null and m.assembly == sim.player_assembly:
		if not (m.def.is_core and m.faction != mine.faction):
			return false
	# §16 D2 起手点不许跳 + D2′ Scope 推进（frontier）：统一看玩家身上的候选集合，
	# 覆盖强制对接组（贴住的那块 / 已夺节点的物理邻接）与无线入侵树 / 跳板目标。
	if not sim.player_assembly.capture_scope.has(m):
		return false
	# 有通道不等于能进攻：远程夺取要**我自己**的黑客模块建立渗透信道；
	# 没有它就只能防守（敌人的链路是单向的，反渗透不过去）。焊在车上的目标例外。
	if not _can_attack(m):
		return false
	return _target_reachable(m)

## 对某一台执行一次连 / 断。返回 true = 这一下已经被无线逻辑吃掉。
func _toggle_link_with(a, host_wl) -> bool:
	var wl = a.wireless_module()
	# ① 我建的入侵链 → 撤销
	if a.intrusion_from(sim.player_assembly) != null:
		_erase_my_intrusion(a)
		return true
	# ② 已经配对的无线链路 → 断开
	if wl != null and wl.get_state(&"peer", null) == host_wl:
		a.unpair_wireless()
		_link_log("已断开无线链路")
		return true
	# ③ 空闲无核件 → 配对
	if wl != null and not a.has_control_source() and wl.get_state(&"peer", null) == null:
		if sim.player_assembly.pair_wireless(wl):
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
	if not _has_live_hacker(sim.player_assembly):
		_link_log("没有黑客模块：建不了渗透信道（只能防守）")
		return true
	if a.intrusion_from(sim.player_assembly) != null:
		_link_log("这条信道已经在了（再按 U 是解除）")
		return true
	var d: float = sim.player_assembly.global_position.distance_to(a.global_position)
	if d > LINK_PICK_RANGE:
		_link_log("太远了（%.0f / %.0f）：开近一点再按 U" % [d, LINK_PICK_RANGE])
		return true
	a.add_intrusion(sim.player_assembly)
	# D2 起手点：电子战只能先夺被配对的无线模块。
	sim.player_assembly.capture_scope = [wl]
	_link_log("入侵链路已建立 · 连打 K 推进 · 再按 U 解除")
	return true

## 链路操作日志：每次按 U 都留一行，成功和"为什么没反应"都记。
## 排查"按了没反应"先看这里：屏幕上留最近几条，控制台 / 输出面板里有全部。
func _link_log(msg: String) -> void:
	_hint = msg
	print("[link] ", msg)
	_link_log_lines.append(msg)
	if _link_log_lines.size() > 4:
		_link_log_lines.remove_at(0)

# ---------------------------------------------------------------- 对接入口（F 捡散件 / 强制对接 / 游离片段对接；G 解除）
## 0.0.6 `arena.gd` 的 `_try_dock` / `_try_undock` 原样搬进数据驱动关卡体系：
## 引擎的 `bake.merge` / `can_force_dock` / `undock_last` 全部原样调用，
## 本视图只补"按键 → 目标挑选 → 提示"。候选分两档，**先礼后兵**（0.0.6 同口径）：
##   ① 常规对接：场上「没有活跃核心」的装配体——野外散件、被切断的分量、残骸车；
##   ② 游离片段对接（C1）：贴着的有核敌车上「溯源找不到活核心」的那一段（EMP 断链 / 上游被打瘫）；
##   ③ 强制对接：贴着的是别人还在开的车（有活跃核心），**捕获模块**的职责。
## 0.0.6 由 demo 层自管装配体清单；这里沿用 `sim.assemblies` 登记簿，
## merge/undock 之后手动补登记（EventBus 只在 spawn/destroyed 时收账，
## 对接拆装不走那两个事件——0.0.6 的 demo 层也是这样手工维护的）。
## 两个装配体表面的最近距离（顶点对顶点近似）。
## 不能用刚体原点算距离：对接后形状会向外延伸，车头可能离原点很远，
## 用原点判断会变成"只有屁股附近才能对接"。
func _surface_gap(a, b) -> float:
	var best := INF
	for ma in a.modules:
		var xa: Transform2D = a.module_world_xform(ma)
		var pa: PackedVector2Array = ma.def.polygon
		for mb in b.modules:
			var xb: Transform2D = b.module_world_xform(mb)
			var pb: PackedVector2Array = mb.def.polygon
			for i in pa.size():
				var va: Vector2 = xa * pa[i]
				for j in pb.size():
					best = minf(best, va.distance_to(xb * pb[j]))
	return best

## 可对接候选：有模块、没有活跃核心、不是玩家自己、不是自己身上的盾、
## 且没有被无线配对占用。配对是独占的：已被别人遥控的装配体（敌方僚机等）
## 在信号层不属于"自由件"，既不能对接、也不能被第三方配对。
func _docking_candidates() -> Array:
	var out: Array = []
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == sim.player_assembly:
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

## 车上有没有一块还在替它出力的**捕获模块**（强制对接的资格）。
## 和黑客模块分开问：黑客管远程入侵，捕获管硬接，两者不可互相替代。
func _has_capture(asm) -> bool:
	for e in asm.abilities:
		if not (e["ability"] is AbilitiesScript.Capture):
			continue
		if e["module"].is_live() and asm.owns_module(e["module"]):
			return true
	return false

## 游离片段对接的目标：贴着玩家、且**贴住的那块沿 connected_by 上溯找不到活核心**的有核敌车。
## 判据只有这一条：EMP 只是把 parent 临时置空，所以被它切断的下游自然满足；
## 上游被打瘫/打掉后自成游离段的，也一样满足。不需要再单独认 emp_effect。
## 返回敌车装配体；没有就 null。整台车会被焊上（物理同体），只有游离那段归你。
func _orphan_dock_target():
	var best_foe = null
	var best_d := 60.0
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == sim.player_assembly or a.modules.is_empty():
			continue
		if _shield_asms.has(a) or not a.has_active_core():
			continue
		var gap: float = _surface_gap(sim.player_assembly, a)
		if gap >= best_d:
			continue
		var seam = sim.bake._best_edge_pair(sim.player_assembly, a)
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
	if not is_instance_valid(sim.player_assembly):
		return
	# 核心被 disable 之后既不能发起对接，也不能强制对接（`controlled` 已为假）
	if not sim.player_assembly.controlled:
		_hint = "你的核心已经瘫痪，无法对接"
		return
	var best = null
	var best_d := 60.0
	for d in _docking_candidates():
		var dist: float = _surface_gap(sim.player_assembly, d)
		if dist < best_d:
			best_d = dist
			best = d
	if best != null:
		var n: int = best.modules.size()
		if sim.bake.merge(sim.player_assembly, best):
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
		if sim.bake.merge(sim.player_assembly, emp_foe, true, null, true):
			sim.player_assembly.capture_scope = _capture_frontier(sim.player_assembly)
			_hint = "游离片段对接 %d 个模块 · 无写入者的那一段已归你 · 连打 K 夺物理邻接的敌方节点" % en
			hijack_sel = sim.player_assembly.capture_scope.duplicate()
		else:
			_hint = "游离片段对接被拒绝"
		return
	var foe = null
	var foe_d := 60.0
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == sim.player_assembly or a.modules.is_empty():
			continue
		if _shield_asms.has(a) or not a.has_active_core():
			continue
		var gap: float = _surface_gap(sim.player_assembly, a)
		if gap < foe_d:
			foe_d = gap
			foe = a
	if foe == null:
		_hint = "附近没有可对接的装配体"
		return
	# 强制对接是**捕获模块**的职责；黑客模块只能远程入侵（U），不能硬接。
	if not _has_capture(sim.player_assembly):
		_hint = "强制对接需要捕获模块（黑客模块只能远程入侵）"
		return
	# 装了捕获模块还不够：接口长在模块表面上，必须让**捕获模块自己那一面**去贴对方。
	if not sim.bake.can_force_dock(sim.player_assembly, foe):
		_hint = "换一面：只有捕获模块自己的空闲面对准它，才能强制对接"
		return
	var fn: int = foe.modules.size()
	if sim.bake.merge(sim.player_assembly, foe, true):
		_hint = "强制对接 %d 个模块 · 只能夺贴住的那一块（连打 K）" % fn
		# §16 D2 起手点不许跳：初始可夺候选 = 被贴住的那块敌方模块，不是它的核心。
		# 物理依据已经成立，直接把候选放进选中集，下一拳 K 就开打。
		hijack_sel = sim.player_assembly.capture_scope.duplicate()
	else:
		_hint = "强制对接被拒绝（附近没有能落边的接缝或对方没有活核心）"

## 解除最近一次合并进来的**整组**（严格后进先出）。
## 多模块一起接上来的，就一起拆下去，不逐个拆。
func _try_undock() -> void:
	if not is_instance_valid(sim.player_assembly):
		return
	if sim.player_assembly.dock_groups.is_empty():
		# 装配台装好的导弹不走对接组（它们出厂就是车的一部分）：
		# G = 就地齐射全车还在的挂载导弹（2026-12-31 用户口径：解除对接即发射）。
		# 锁定同样从面板接线来——没接 lock 线的导弹照旧拒绝，不会瞎飞。
		_launch_assembled_missiles()
		return
	# 对接是发起方的契约：被并进来的一方解不开（对手也一样，反之亦然）。
	if not sim.player_assembly.dock_by.is_empty() \
			and sim.player_assembly.dock_by.back() != sim.player_assembly.controller_module:
		_hint = "这份对接不是你发起的，你解不开"
		return
	# 发起方的核心被 disable 之后契约锁死：拆不开，也不能再对接新的
	if not sim.player_assembly.controlled:
		_hint = "你的核心已经瘫痪，接头锁死，解不开"
		return
	var n: int = sim.player_assembly.dock_groups.back().size()
	# 导弹"解除即发射"必须先有锁定。锁定从面板接线来，不自动去问雷达：
	# 没接线的导弹就是一块死重，按 G 只会拒绝，不会瞎飞。
	# 读锁定必须在拆分前做完——拆完模块到了新刚体上，覆盖表跟着旧刚体留在玩家这边。
	var group: Array = sim.player_assembly.dock_groups.back()
	var targets := {}
	for m in group:
		if not is_instance_valid(m) or not sim.player_assembly.modules.has(m):
			continue
		if _missile_carrier(m) == null:
			continue
		var t = sim.player_assembly.lock_target(m, &"lock")
		if t == null:
			# 分诊（2026-12-31 用户实测）：没接线去面板连线；接了线没锁就去右键点敌人。
			# 混成一句"没锁定"，玩家不知道差在哪一步。
			if not sim.player_assembly.slot_wired(m, &"lock"):
				_hint = "导弹没有接线：在信号面板把导弹的 lock 接到雷达的 target 输出（aim_point 语义）"
			else:
				_hint = "雷达没有锁定：右键点敌人锁定后再按 G"
			return
		targets[m] = t
	var nb = sim.bake.undock_last(sim.player_assembly)
	if nb != null:
		sim.assemblies.append(nb)
		_hint = "已解除 %d 个模块" % n
		# 它提供的输出原本在给别的模块供料的话，那些输入槽已经被自动恢复成默认了
		if sim.player_assembly.last_released > 0:
			_hint += "（%d 路输入已恢复默认）" % sim.player_assembly.last_released
		var fired := _launch_missiles(nb, targets, sim.player_assembly)
		if fired > 0:
			var ids: Array = []
			for m in targets.keys():
				ids.append(String(targets[m].def.id))
			_hint = "导弹已发射 ×%d → %s" % [fired, ", ".join(ids)]
	else:
		_hint = "解除失败"
	# 拆下来的整块保持连在一起：无核 = 无归属、不可控，不是解体。

## 临时提示：HUD 第二行显示 `seconds` 秒（默认 3 秒）。
func _set_hint(text: String, seconds := 3.0) -> void:
	_hint = text
	_hint_t = seconds


# ---------------------------------------------------------------- 榴弹炮瞄准预览

## 每帧重算瞄准预览（移植 v0.0.6 的障碍拦截线；射线查询放在物理帧，不放在 _draw 里）：
## **炮管固定**：白线沿炮管指向画，长度 = 鼠标在炮管轴上的投影距离；
## 红线 = 弹道实际终点，判据与真正的弹体结算同源：
##   ① 地形（PassRegion 高度场）：弹体高度 ≤ terrain_height_at 即撞面引爆（C6）；
##   ② 正常墙（LAYER_NATURE）：弹道在该点的相对地表高度 < H_AIR 才算被挡，
##      飞越的墙加排除表继续往后找。
func _refresh_howitzer_aim() -> void:
	_howitzer_aim = {}
	_direct_aim = {}
	if sim == null or sim.nature == null:
		return
	var p = sim.player_assembly
	if not is_instance_valid(p):
		return
	var found = _find_howitzer(p)
	if found.is_empty():
		_refresh_direct_aim(p)
		return
	var m = found["module"]
	var h = found["ability"]
	var xf: Transform2D = p.module_world_xform(m)
	var muzzle: Vector2 = xf * h.muzzle_offset
	# 炮管朝向 = 模块自身的 +X。它不是炮塔，瞄准点只能沿这条线调远近。
	var dir: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
	var aim: Vector2 = p.mouse_world
	if not aim.is_finite():
		aim = get_global_mouse_position()
	var dist: float = maxf((aim - muzzle).dot(dir), 0.0)
	var aim_point: Vector2 = muzzle + dir * dist
	# 预览与开火共用同一份解（solve_elevation 是纯函数），HUD 说什么就按什么打。
	var theta := -1.0
	var end := aim_point
	var z_of: Callable = func(_s: float) -> float: return 0.0
	if dist >= 1.0:
		# 高差进解算（2026-12-22 用户定）：h0 = 发射车中心高度 − 瞄准点地面，
		# 与 Howitzer._shoot 同一份解、同一个定义——高打低增程后落点仍在瞄准点。
		var origin_z: float = TerrainRulesScript.height_at(sim.nature, p.global_position) \
			+ TerrainRulesScript.chassis_eye(p.chassis)
		var h0: float = origin_z - TerrainRulesScript.height_at(sim.nature, aim_point)
		theta = h.solve_elevation(dist, h0)
		if theta < 0.0:
			# 退化直射：沿瞄准直线（起点高 → 瞄准点地表高），墙与地形爬升都会拦住
			var slope: float = (TerrainRulesScript.height_at(sim.nature, aim_point) - origin_z) / dist
			z_of = func(s: float) -> float: return origin_z + slope * s
		else:
			z_of = func(s: float) -> float: return origin_z + h.height_at(s, theta)
		var max_d := dist if theta < 0.0 else minf(dist, h.max_range(h0))
		end = _first_stop(muzzle, dir, max_d, z_of, p)
	_howitzer_aim = {"muzzle": muzzle, "aim": aim_point, "end": end,
		"theta": theta, "dist": dist}
	queue_redraw()


## 直射武器的瞄准预览（2026-12-22：直射也有高度侧视截面）。
## 高度剖面 = 发射车中心高 → 瞄准点高度的直线（对空模式瞄向天空高度
## Types.H_SKY，仰角随瞄准点远近增减），与弹体 _tick_altitude 同一条线；
## 红线终点 = 剖面上第一个"撞墙 / 撞面"的位置，判据与弹体结算同源。
func _refresh_direct_aim(p) -> void:
	var found = _find_direct_weapon(p)
	if found.is_empty():
		return
	var m = found["module"]
	var w = found["ability"]
	var xf: Transform2D = p.module_world_xform(m)
	var muzzle: Vector2 = xf * w.muzzle_offset
	var dir: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
	var aim: Vector2 = p.mouse_world
	if not aim.is_finite():
		aim = get_global_mouse_position()
	var dist: float = (aim - muzzle).dot(dir)
	if dist < 1.0:
		return
	var aim_point: Vector2 = muzzle + dir * dist
	var z0: float = AbilitiesScript.Weapon.muzzle_eye_z(p)
	var aa_mode: bool = w.mode_aa(m)
	var z1: float = TypesScript.H_SKY if aa_mode \
		else TerrainRulesScript.height_at(sim.nature, aim_point)
	var slope: float = (z1 - z0) / dist
	var end := _first_stop(muzzle, dir, dist,
		func(s: float) -> float: return z0 + slope * s, p)
	_direct_aim = {"muzzle": muzzle, "aim": aim_point, "end": end, "aa": aa_mode}
	# 俯仰盲区（2026-12-31 用户定音）：紫色段 = 瞄准点落进去就打不中的近距区间，
	# 与开火钳制（clamp_elev_z1）同一套数学——隐含仰角 = atan2(z1−z0, d) 出
	# [elev_min, elev_max] 界时弹道贴边飞：地面档贴下限的弹飞过瞄准点、在
	# 「仰角恰好等于下限」的距离处撞地消失（俯视角下即紫线末端）；对空档贴
	# 上限的弹从目标头顶掠过。上下限不对称（缺省 [-5, +10]），X 切档紫线
	# 长度随之变化。紫线是常驻指示，不只在当前瞄准被钳制时才画。
	var purple_len := 0.0
	if aa_mode:
		if w.elev_max_deg > 0.0 and TypesScript.H_SKY > z0:
			purple_len = (TypesScript.H_SKY - z0) / tan(deg_to_rad(w.elev_max_deg))
	else:
		var z_g: float = TerrainRulesScript.height_at(sim.nature, aim_point)
		if z_g < z0 - 0.5 and w.elev_min_deg < 0.0:
			# 地面档贴下限：落点距离定点迭代贴合地形（边界点自身的地面高参与解）
			var lim: float = tan(deg_to_rad(w.elev_min_deg))
			for i in 3:
				z_g = TerrainRulesScript.height_at(
					sim.nature, muzzle + dir * purple_len)
				purple_len = (z_g - z0) / lim
		elif z_g > z0 + 0.5 and w.elev_max_deg > 0.0:
			# 地面档贴上限：打近处的高地，仰角超上限被压平
			purple_len = (z_g - z0) / tan(deg_to_rad(w.elev_max_deg))
	if purple_len > 0.0:
		_direct_aim["purple"] = muzzle + dir * minf(purple_len, 5000.0)
	queue_redraw()


func _find_howitzer(p):
	for e in p.abilities:
		if e["ability"] is AbilitiesScript.Howitzer:
			return {"module": e["module"], "ability": e["ability"]}
	return {}


## 玩家车上第一门直射武器（Weapon 类，排除榴弹炮与富尔顿回收装置）。
func _find_direct_weapon(p):
	for e in p.abilities:
		var ab = e["ability"]
		if ab is AbilitiesScript.Weapon and not (ab is AbilitiesScript.Howitzer) \
				and not (ab is AbilitiesScript.Fulton):
			return {"module": e["module"], "ability": ab}
	return {}


## 沿投影线找弹道实际终点。三道拦截按先后取近者：
## 载具（其它装配体，含敌我——弹对己方之外的车真的会撞）→ 墙（射线 +
## 排除表，v0.0.6 语义）→ 地形高度场撞面（C6 撞面即炸）。
## `z_of(s)` = 弹道在水平距离 s 处的绝对高度（榴弹传弧线、直射传剖面直线）。
## 载具判据与弹体命中区间同源（assembly._refresh_shell_overheads）：
## 2D 足迹相交 且 弹高 ∈ TerrainRules.hit_band（普通底盘=[地表,地表+身高]，
## 悬浮=[车顶−20,车顶]，空中单位=±INTERCEPT_TOL）——侧视剖面的下降斜边
## 扫进命中区间就是打中，玩家看红线停在谁身上就知道，不用猜。
func _first_stop(from: Vector2, dir: Vector2, max_dist: float,
		z_of: Callable, shooter = null) -> Vector2:
	# ① 载具拦截：沿射线找第一个「2D 足迹相交且弹道高度扫进命中区间」的车
	var veh_dist := -1.0
	for b in sim.assemblies:
		if b == shooter or not is_instance_valid(b) or b.is_ballistic:
			continue
		if b.collision_layer & (TypesScript.LAYER_ARTIFACT | TypesScript.LAYER_AIR) == 0:
			continue
		var to_b: Vector2 = b.global_position - from
		var s_mid: float = to_b.dot(dir)
		if s_mid < 0.0 or s_mid > max_dist:
			continue
		var r: float = b.clearance_radius()
		var perp: float = absf(to_b.cross(dir))
		if perp > r:
			continue
		# 足迹弦区间 [s_in, s_out]：弹道高度在这段里扫进命中区间的第一个点
		var half: float = sqrt(maxf(r * r - perp * perp, 0.0))
		var s_in: float = maxf(s_mid - half, 0.0)
		var s_out: float = minf(s_mid + half, max_dist)
		var band: Vector2
		if b.collision_layer == TypesScript.LAYER_AIR and b.altitude > 0.0:
			band = Vector2(b.altitude - TypesScript.INTERCEPT_TOL,
				b.altitude + TypesScript.INTERCEPT_TOL)
		else:
			band = TerrainRulesScript.hit_band(b.chassis,
				TerrainRulesScript.height_at(sim.nature, b.global_position))
		# 12 步扫弦（直射线性 / 榴弹抛物线都够密），扫进区间的第一个点即命中
		var prev_z: float = z_of.call(s_in)
		var prev_s := s_in
		if prev_z >= band.x and prev_z <= band.y:
			veh_dist = s_in
		else:
			for i in range(1, 13):
				var si: float = lerpf(s_in, s_out, float(i) / 12.0)
				var zi: float = z_of.call(si)
				if zi >= band.x and zi <= band.y:
					veh_dist = prev_s
					break
				prev_z = zi
				prev_s = si
		if veh_dist >= 0.0:
			break
	var reach := max_dist if veh_dist < 0.0 else minf(veh_dist, max_dist)
	# ② 墙拦截（只在载具命中点之前找——被车挡住的弹碰不到后面的墙）
	var wall_dist := reach
	var space := get_world_2d().direct_space_state
	if space != null:
		var pos := from
		var remain := reach
		var done := 0.0
		var skip: Array[RID] = []
		for i in 8:
			if remain <= 0.5:
				break
			var q := PhysicsRayQueryParameters2D.create(
				pos, pos + dir * remain, TypesScript.LAYER_NATURE)
			q.exclude = skip
			var hit: Dictionary = space.intersect_ray(q)
			if hit.is_empty():
				break
			var point: Vector2 = hit["position"]
			var travelled: float = done + (point - pos).dot(dir)
			var z: float = z_of.call(travelled)
			var ground: float = TerrainRulesScript.height_at(sim.nature, point)
			if z - ground < TypesScript.H_AIR:
				wall_dist = travelled
				break
			# 弹道高度够，从墙顶上飞过去：排除这堵墙继续找下一道
			skip.append(hit["collider"].get_rid())
			var step: float = (point - pos).dot(dir) + 2.0
			pos = point + dir * 2.0
			remain -= step
			done += step
	# ③ 地形高度场步进采样：撞面即炸。8px 步长对 75px 宽的通行区/崖沿足够密。
	var s := 8.0
	while s < reach:
		var pnt: Vector2 = from + dir * s
		if z_of.call(s) <= TerrainRulesScript.height_at(sim.nature, pnt):
			return pnt
		s += 8.0
	if wall_dist < reach:
		return from + dir * wall_dist
	if veh_dist >= 0.0 and veh_dist <= reach:
		return from + dir * veh_dist
	return from + dir * max_dist


# ---------------------------------------------------------------- 地面绘制

## 出生点：关卡清单里的 spawn（出生点标记回写），缺了就退玩家当前位置 / 场地中心。
func _spawn_point(out: Dictionary) -> Vector2:
	var s = out.get("spawn", null)
	if s is Vector2:
		return s
	var p = sim.player_assembly
	if is_instance_valid(p):
		return p.global_position
	return _bounds.get_center()


## 场地：关卡自带 arena_bounds（战役进出口关）就用它，否则按默认战术关内沿。
func _arena_bounds(out: Dictionary) -> Rect2:
	var b = out.get("arena_bounds", null)
	if b is Rect2 and (b as Rect2).size.x > 1.0 and (b as Rect2).size.y > 1.0:
		return b
	return ArenaSpaceScript.BOUNDS


## 高度场缓存：统一高度模型的可视化。平地一块色，斜坡/高台随高度渐亮——
## 玩家看到的明暗就是通行/视野/曲射共用的那份 height_at。
func _cache_ground() -> void:
	_ground_cells.clear()
	var max_h := 0.001
	var rect := _bounds.grow(GROUND_STEP)
	var x := rect.position.x
	while x < rect.end.x:
		var y := rect.position.y
		while y < rect.end.y:
			var h: float = TerrainRulesScript.height_at(sim.nature, Vector2(x + GROUND_STEP * 0.5,
				y + GROUND_STEP * 0.5))
			if h > max_h:
				max_h = h
			_ground_cells.append({"r": Rect2(x, y, GROUND_STEP, GROUND_STEP), "h": h})
			y += GROUND_STEP
		x += GROUND_STEP
	for cell in _ground_cells:
		var h: float = cell["h"]
		if h <= 0.0:
			cell["col"] = C_GROUND
		else:
			cell["col"] = C_GROUND.lerp(C_GROUND_HIGH,
				clampf(h / max_h, 0.0, 1.0) * 0.85)


## 矮障碍：纯仿真宿主不建视觉节点（arena_sim 注释里的约定），观感归 view 层。
func _collect_low_obstacles() -> void:
	_low_rects.clear()
	for c in sim.get_children():
		if not (c is StaticBody2D):
			continue
		var body := c as StaticBody2D
		if body.collision_layer & TypesScript.LAYER_LOW_OBSTACLE == 0:
			continue
		for cs in body.get_children():
			if cs is CollisionShape2D and (cs as CollisionShape2D).shape is RectangleShape2D:
				var shape := (cs as CollisionShape2D).shape as RectangleShape2D
				_low_rects.append(Rect2(body.position - shape.size * 0.5, shape.size))


## 可损墙高度变化（nature_blocker.height_changed）：地形视觉重烘焙 + 静态层重画。
func _on_height_changed() -> void:
	_terrain_view.invalidate()
	if _ground_layer != null:
		_ground_layer.queue_redraw()


## 静态背景层（2026-12-29 帧率批）：地面格 / 地形视觉（色带·等高线·崖线）/
## 网格 / 矮障碍 / 边界框。这些内容只在关卡加载与地形变化时变——原先画在
## 主画布 _draw 里，随每 0.1s 的全量重绘重发（3000×3000 地图 3600 条
## draw_rect + 色带等高线，每秒十遍），是真机渲染侧的结构性开销。
## z=-1：画在所有 z=0 内容（主画布动态线框、sim 的车与弹）之下，顺序不变。
class GroundLayer extends Node2D:
	var game = null

	func _draw() -> void:
		if game == null or game.sim == null:
			return
		for cell in game._ground_cells:
			draw_rect(cell["r"], cell["col"], true)
		# 地形高度视觉：贴在地面之上、网格之下。平地关卡一行都不画；
		# 重烘焙（_dirty）由 height_changed → invalidate 触发，这里只重放。
		if game._terrain_view != null and game.sim.nature != null \
				and OS.get_environment("TERRAIN_OFF") != "1":
			game._terrain_view.draw_into(self, game.sim.nature)
		# 淡网格：300px 一格，跟战略图"一格 = 一个战术关"的尺度对齐
		var b: Rect2 = game._bounds
		var gx := b.position.x
		while gx <= b.end.x:
			draw_line(Vector2(gx, b.position.y), Vector2(gx, b.end.y),
				game.C_GRID, 1.0)
			gx += 300.0
		var gy := b.position.y
		while gy <= b.end.y:
			draw_line(Vector2(b.position.x, gy), Vector2(b.end.x, gy),
				game.C_GRID, 1.0)
			gy += 300.0
		for r in game._low_rects:
			draw_rect(r, game.C_LOW, true)
			draw_rect(r, Color(1.0, 1.0, 1.0, 0.10), false, 1.5)
		draw_rect(b, game.C_BOUNDS, false, 2.0)


func _draw() -> void:
	# 资源缺失时 _ready 早退、sim 未建：弹窗还在，但这一帧及后续绘制都不能碰 sim
	if sim == null:
		return
	# 静态背景（地面格 / 地形视觉 / 网格 / 矮障碍 / 边界框）已移入
	# GroundLayer 子画布（z=-1）：这些内容只在关卡加载与地形变化时变，
	# 原先混在本 _draw 里随每 0.1s 的全量重绘重发（3000×3000 地图
	# 3600 条 draw_rect + 色带等高线），是真机渲染侧的结构性开销。
	# 本 _draw 只画随时间动的：对抗条 / 链路箭头 / 瞄准线 / 选中框。
	# 电子战对抗条（0.0.6 `_draw` 2311-2313）：一条挂在**被争夺的那一块**上。
	# 中点是平手，右橙 = 我这一侧在赢，左红 = 在输。
	if not sim.duels.is_empty() and not _ew_blocked():
		_draw_duel_bars()
	_draw_link_arrows()
	_draw_jam()
	# 雷达锁定框（火控标记，不属于电子战：内容层屏蔽 EW 时照样画——
	# 屏蔽的是入侵/链路那套，不是雷达锁定本身）。
	_draw_radar_lock()
	# 0.0.6 dock_demo `_draw()`：电子战被内容层屏蔽时，归属旗 / 入侵链路 / 选中框一律不画；
	# EMP 干扰条不属于电子战，照画。
	if not _ew_blocked():
		_draw_hijack()
	_draw_fulton()
	# 瞄准预览：白线 = 意图（炮口 → 鼠标投影），红线 = 弹道实际终点（障碍拦截线），
	# 紫线 = 俯仰盲区（瞄准点落进去打不中：地面档贴下限的弹在紫线末端撞地消失）
	var preview := _howitzer_aim if not _howitzer_aim.is_empty() else _direct_aim
	if not preview.is_empty():
		var muzzle: Vector2 = preview["muzzle"]
		var aim_pt: Vector2 = preview["aim"]
		var end_pt: Vector2 = preview["end"]
		draw_line(muzzle, aim_pt, Color(1.0, 1.0, 1.0, 0.35), 2.0)
		draw_line(muzzle, end_pt, Color(1.0, 0.32, 0.28, 0.9), 2.0)
		if preview.has("purple"):
			draw_line(muzzle, preview["purple"],
				Color(0.62, 0.35, 0.95, 0.85), 3.0)
		draw_circle(end_pt, 7.0, Color(1.0, 0.32, 0.28, 0.22))
		draw_arc(end_pt, 7.0, 0.0, TAU, 20, Color(1.0, 0.32, 0.28, 0.95), 2.0)


## 悬浮指示层（0.0.6 `arena.gd` HoverLayer 原文，z=100 顶层）：
##   ① 逻辑树箭头（父→子，按父模块 uid 定色，确定性不闪烁）——夺取后归属一眼可读；
##   ② 指针旁的悬停标签（模块名 · 归属 · HP + 干扰条），内容由 arena 每物理帧更新。
## 全场无线配对绿色虚线箭头 / 入侵橙色箭头已由 0.0.6 `_draw_link_arrows` 在底层绘制，
## 不在这里重复画（0.0.5 自研的 `_draw_pairing_arrows` 已作废）。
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

	func _process(_delta: float) -> void:
		# 每帧重绘：箭头端点跟着车动、归属标签跟着归属变，没有便宜的"脏了才画"判据。
		queue_redraw()

	func _draw() -> void:
		_draw_tree_arrows()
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
				var from: Vector2 = a.module_world_xform(p).origin
				var to: Vector2 = a.module_world_xform(m).origin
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



# ---------------------------------------------------------------- 电子战（0.0.6 arena.gd 原文搬运）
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
	if not is_instance_valid(sim.player_assembly):
		return false
	if asm == sim.player_assembly:
		return true
	return asm.has_intrusion_from(sim.player_assembly) or _springboard_reachable(m)

## 跳板通道（B3/D2′）：m 是一块无线模块，它有一条正常配对 peer，
## 且那个 peer 已被我夺下（owner_root == 我方核心）、且那条入侵链路仍成立。
func _springboard_reachable(m) -> bool:
	if not is_instance_valid(m) or ModuleAbility.param_value(m.def, "bank_size") <= 0:
		return false
	var peer = m.get_state(&"peer", null)
	if not is_instance_valid(peer) or peer == m:
		return false
	var pasm = peer.assembly
	if not is_instance_valid(pasm):
		return false
	var my_core = sim.player_assembly.controller_module if is_instance_valid(sim.player_assembly) else null
	if my_core == null:
		return false
	return pasm.owner_root(peer) == my_core and pasm.has_intrusion_from(sim.player_assembly)

## 最近的可操作对象：我建的链、已配对、空闲件、能入侵的车**一视同仁**，只按距离排。
## 分类优先在这里是有害的：撤销一旦排在全局最前，"靠近 B 建 B"就会变成"撤掉 A"。
func _nearest_link_candidate():
	var best = null
	var best_d := INF
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == sim.player_assembly or a.modules.is_empty():
			continue
		# 我建过链的也算候选——哪怕它的无线模块已经废了，这条关系仍然要能撤
		if a.wireless_module() == null and a.intrusion_from(sim.player_assembly) == null:
			continue
		var d: float = sim.player_assembly.global_position.distance_to(a.global_position)
		if d < best_d:
			best_d = d
			best = a
	return best
## 以下函数除宿主引用适配（player_assembly→sim.player_assembly、duels→sim.duels、
## bake/lifecycle/assemblies/bus→sim.*、Types/Abilities→TypesScript/AbilitiesScript）外，
## 与 v0.0.6 game/scenes/arena.gd 逐字节一致。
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


## D12 目标锁每帧递减：锁到期的同时清掉守方核心引用。
func _tick_hack_locks(delta: float) -> void:
	for a in sim.assemblies:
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

## 敌方黑客**自己发起**入侵：链路活着、目标还在，就挂一条关系。
## 这是"对手不会等你按 K"的实现——玩家什么都不做，它也会把条子推到底。
## 一台车一次盯一块；这一块被夺走之后，下一轮自动轮到下一块，直到没有可夺的为止。
func _hostile_hack_step(delta: float) -> void:
	var me = sim.player_assembly
	for k in _hack_ai_cd.keys():
		if not is_instance_valid(k):
			_hack_ai_cd.erase(k)
			continue
		_hack_ai_cd[k] = maxf(0.0, _hack_ai_cd[k] - delta)
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == me:
			continue
		# 阵营写在模块上：以它的控制核心为准（没有核心就退回第一块模块）
		var fac: int = TypesScript.Faction.NEUTRAL
		if is_instance_valid(a.controller_module):
			fac = a.controller_module.faction
		elif not a.modules.is_empty():
			fac = a.modules[0].faction
		if fac != TypesScript.Faction.HOSTILE:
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

## 每帧推进所有对抗场。按键只决定"这一帧有没有敲下去"，其余全在 `_advance_duel` 里，
## 这样 headless 探针可以没有键盘，直接按帧喂 tapped 来验证同一条链路。
func _tick_hijack(delta: float) -> void:
	# 连打键走 Keybinds（game:hijack_tap，出厂 K，可改）：覆盖键存的是
	# keycode，物理键码兜底——两把查一把，字母键两口径本就一致。
	var hk: int = KeybindsScript.key_of(&"game:hijack_tap", HIJACK_KEY)
	var down := Input.is_key_pressed(hk as Key) \
		or Input.is_physical_key_pressed(hk as Key)
	# 只认**按下那一帧**：按住不放不会持续推进，必须连打
	var tapped := down and not _hijack_held_prev
	_hijack_held_prev = down
	_hijack_step(delta, tapped)

func _hijack_step(delta: float, tapped: bool) -> void:
	if not is_instance_valid(sim.player_assembly):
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
	elif tapped and hijack_sel.is_empty() and sim.duels.is_empty():
		_hint = "没有选中的夺取目标：右键点敌方模块选它（可多选；按 U 用黑客模块建自己的渗透信道，或 F 强行对接）"
	# ③ 每场独立推进：一次敲击的推进量**按场数均摊**，抵抗与对方的推进各按自己那一场算。
	#    这就是"多目标必然比单目标慢"的唯一来源——不是给多目标加惩罚，是手只有一双。
	# 分配基数 = **我在出力、且通道还活着**的场数（停手的、链路断了的都不占算力份额）。
	var n := 0
	for d0 in sim.duels:
		if d0.contributes() and _duel_channel_live(d0):
			n += 1
	n = maxi(n, 1)
	for d in sim.duels.duplicate():
		_advance_duel(d, delta, tapped, n)


## 敌方黑客被打退之后喘多久再重新挂链。
const HACK_AI_BACKOFF := 6.0

## 敌方链路：每条活着的入侵关系开一场对抗，**条挂在它要夺我的那一块上**。
## 关系里带着 `target`（它要夺哪一块），空 = 核心。
func _sync_defense_duels() -> void:
	var me = sim.player_assembly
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
		sim.duels.append(Duel.new(target, foe, e))

## 登舰：焊在车上的敌方核心。**两根条，各画各的**：
##   ① 它在夺我的核心（我守）：条在我的核心上，它按自己的 tap_hz 推；
##   ② 我在夺它（我攻）：条在它的核心上，我按 K 推——不自动开，要先右键选中它。
## 焊死就是物理依据，所以两边都不需要无线链路（entry = null）；也没法"停手"以外地解除。
func _sync_boarding_duel() -> void:
	if not is_instance_valid(sim.player_assembly):
		return
	var me = sim.player_assembly
	var core = _boarding_core_aboard()
	if core == null:
		return
	var guard = me.controller_module
	# ① 它在夺我：被我打退后要喘一会儿，否则下一帧又挂回来，这一场"赢"没有意义。
	if is_instance_valid(guard) and _duel_on(guard) == null and _hack_ai_cd.get(core, 0.0) <= 0.0:
		sim.duels.append(Duel.new(guard, core, null))

## 我主动下手：开一条**新的进攻条**，挂在目标那一块上。
## 永远不改已有场的指代——右键选谁都不会让别的条子搬家。
func _open_duel(target) -> void:
	if not is_instance_valid(target) or _duel_on(target) != null:
		return
	sim.duels.append(Duel.new(target, null, null))

## 散场：条子作废。进度**不跨场继承**，也不回填给别的场。
func _close_duel(d: Duel) -> void:
	sim.duels.erase(d)

## 有没有哪一场是由这条入侵关系开的（用于"每帧同步不重复开"）。
func _duel_has_entry(e) -> bool:
	for d in sim.duels:
		if d.entry == e:
			return true
	return false

## 这一块模块现在是不是某一场的被夺目标（同一块同一时刻最多一场）。
func _duel_on(m):
	if not is_instance_valid(m):
		return null
	for d in sim.duels:
		if d.target == m:
			return d
	return null

## 这一场的守方核心：抵抗强度、黑客加成、血量的计算基准。
## 我攻 → 守方是目标所属那一组的核心；我守 → 守方就是我自己。
func _duel_defender_core(d: Duel):
	if not d.is_attack():
		return _live_core_of(sim.player_assembly)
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
## EW 断链（§28.8 57-D4 + 第 7 条裁决补充，L3-1）：无线通道质量压穿 0.05 → 通道死
## （干扰机 = 断路器）。死通道不推进、也不占算力分摊基数。物理通道不吃无线衰减。
func _duel_channel_live(d: Duel) -> bool:
	if not is_instance_valid(d.target) or not d.target.is_live():
		return false
	if not is_instance_valid(sim.player_assembly):
		return false
	if d.is_attack():
		if is_instance_valid(d.target.assembly) and d.target.assembly == sim.player_assembly:
			return true
		return _target_reachable(d.target) \
			and _duel_attack_quality(d) >= SignalFieldScript.BROKEN_QUALITY
	if d.entry == null:
		# 焊在我车上的敌方核心：它还活着、还在这台车上，这条就成立
		return is_instance_valid(d.attacker) and is_instance_valid(d.attacker.assembly) \
			and d.attacker.assembly == sim.player_assembly
	if not (sim.player_assembly.intrusions.has(d.entry) and sim.player_assembly.intrusion_live(d.attacker)):
		return false
	# 远程敌攻：攻方（敌人）的无线通道质量走同一判据——干扰机压它一样有效。
	if is_instance_valid(d.attacker) and is_instance_valid(d.target.assembly):
		return _duel_attack_quality(d) >= SignalFieldScript.BROKEN_QUALITY
	return true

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
	# EW 攻方乘子（§28.8 + 补充设计第 7 条裁决补充，L3-1 接线）：
	# 攻方推力乘无线通道质量；断链（<0.05）已在 _duel_channel_live 拦下——
	# 死通道不推进也不占分摊基数。守方回拽不乘 quality
	# （§28.8：守方吃不到干扰，调用面就不可能传错）。
	var atk_q := _duel_attack_quality(d)
	if tapped:
		d.window = 0.5
	else:
		d.window = maxf(0.0, d.window - delta)
	# 两边的投入：攻方主动（敲 K / AI 速率），守方自动抵抗；停手的守方两边都不出。
	# 攻方侧乘通道乘子（连打次数不变、冲量随质量衰减，§28.8 tap 口径）；
	# 守方敲 K 的反击是守方侧，不乘。
	var tap := HIJACK_TAP * _hack_capacity() / float(n) if tapped else 0.0
	var resist := _hijack_pull(target, _duel_defender_core(d))
	var my_push := 0.0
	var foe_push := 0.0
	if d.is_attack():
		my_push = tap * atk_q
		foe_push = resist * delta
	else:
		foe_push = HIJACK_TAP * _duel_foe_hz(d) * atk_q * delta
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

## 这一场攻方的无线通道质量（§28.8，L3-1）：**直连与跳板链取较大值**。
## 我攻 = 玩家车；敌攻远程 = d.attacker（entry 非空）；物理通道恒 1。
## 跳板链（B3/D2′）：攻方 → 被夺跳板无线模块所在车 →（正常配对射频）→ 目标车，
## 端到端取 min——直连被墙挡/超量程正是跳板存在的意义，不能拿直连口径掐死跳板。
func _duel_attack_quality(d: Duel) -> float:
	var atk = null
	if d.is_attack():
		if is_instance_valid(sim.player_assembly):
			atk = sim.player_assembly
	else:
		atk = d.attacker
	if not is_instance_valid(atk) or not is_instance_valid(d.target):
		return 0.0
	var asm = d.target.assembly
	if not is_instance_valid(asm) or asm == atk:
		return 1.0
	if not d.is_attack() and d.entry == null:
		return 1.0
	var q: float = atk.link_quality_to(asm)
	# 跳板第二腿：target 是无线模块、其正常配对 peer 已被我夺下 → 链式信道。
	if ModuleAbility.param_value(d.target.def, "bank_size") > 0:
		var peer = d.target.get_state(&"peer", null)
		if is_instance_valid(peer) and is_instance_valid(peer.assembly) \
				and peer.assembly != asm and peer.assembly != atk \
				and peer.assembly.owner_root(peer) == atk.controller_module:
			var q_hop: float = minf(atk.link_quality_to(peer.assembly),
				_pair_quality(peer, d.target))
			q = maxf(q, q_hop)
	return q

## 一条正常配对的无线链路质量（跳板链第二腿）：与配对链路同一公式——
## d0 = 两端限量程的一半、遮挡两档、同一份噪声场、发射端取两端较小值。
func _pair_quality(a, b) -> float:
	var pa: Vector2 = a.assembly.module_world_position(a)
	var pb: Vector2 = b.assembly.module_world_position(b)
	var d0 := maxf(minf(ModuleAbility.param_value(a.def, "wireless_range"), ModuleAbility.param_value(b.def, "wireless_range")), 1.0) * 0.5
	var occ := SignalFieldScript.OCCLUSION_CLEAR
	if sim.nature != null and not VisibilityRulesScript.los_ok(sim.nature, pa, pb,
			TerrainRulesScript.EYE_H, TerrainRulesScript.EYE_H):
		occ = SignalFieldScript.OCCLUSION_BLOCKED
	var s_raw := SignalFieldScript.signal_strength(
		minf(ModuleAbility.param_value(a.def, "tx_power"), ModuleAbility.param_value(b.def, "tx_power")), pa.distance_to(pb), d0, occ)
	var jam: float = a.assembly._jam_at(pa, ModuleAbility.param_value(a.def, "jam_resist"), ModuleAbility.param_value(b.def, "jam_resist"))
	return SignalFieldScript.quality(s_raw, jam)

## 对方在这一场里的主动投入（下/秒）：无线入侵按链路算，焊进来的登舰核心按它自己的 AI 算。
func _duel_foe_hz(d: Duel) -> float:
	if d.entry != null:
		return _intrusion_hz(d.entry)
	if is_instance_valid(foe_core) and d.attacker == foe_core:
		return foe_tap_hz
	return 0.0

## 远程入侵者的敲击速率（下/秒）。**不需要接触**，代价是必须把无线模块暴露在链路半径内：
## 打掉它那块无线模块，或者把车开出 620，链路当帧就断，条子自己回落。
## 多条入侵各算各的（每个黑客单位盯一块），总速率只是给 HUD 看的汇总。
func _remote_tap_hz() -> float:
	if not is_instance_valid(sim.player_assembly):
		return 0.0
	var total := 0.0
	for e in sim.player_assembly.intrusions:
		if sim.player_assembly.intrusion_live(e["by"]):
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
		if not (e["ability"] is AbilitiesScript.Hacker):
			continue
		# 只听它自己的模块才算：被夺走的黑客留在原车上，但已经不为原主人出力了。
		# 这一条是"夺黑客 = 削弱敌人"真正生效的地方（也顺手挡掉强制对接来的外来件）。
		if not by.owns_module(e["module"]):
			continue
		power += float(e["ability"].power)
	return REMOTE_TAP_PER_POWER * power * float(entry["share"])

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
			if not (ab is AbilitiesScript.Hacker):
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
	if is_instance_valid(sim.player_assembly):
		sim.player_assembly.intrusions.erase(d.entry)
	# D12 守方反推满：成功守住后，被保护的那块模块得到一个 k 秒锁。
	_grant_k_lock(target, _live_core_of(sim.player_assembly) if is_instance_valid(sim.player_assembly) else null)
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
	var me = sim.player_assembly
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
		sim.lifecycle.disable_core(me, me.controller_module)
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

## 攻方那一侧的核心：正常是敌方装配体的活核心；
## 焊在我车上的登舰核心没有独立装配体，它自己就是攻方核心。
func _attacker_core(d: Duel):
	var a = d.attacker
	if not is_instance_valid(a):
		return null
	if a.get("def") != null:
		return a
	return _live_core_of(a)

## 拔河赢了就接手对接契约：原本由败方发起的那几组，改记在赢家的核心名下。
## 契约的意义是"谁有权解除"，所以控制权转移必须连契约一起转——
## 否则会出现"我制服了它，却因为接头是它发起的而永远拆不下来"。
func _transfer_dock_contract(from_core, to_core) -> void:
	if not is_instance_valid(sim.player_assembly) or from_core == null or to_core == null:
		return
	for i in sim.player_assembly.dock_by.size():
		if sim.player_assembly.dock_by[i] == from_core:
			sim.player_assembly.dock_by[i] = to_core


## 被夺下来的炮**归你了**：和本车武器同一套操作——鼠标瞄准、左键开火。
## **炮身不转**：固定炮本来就不会转向，模块姿态永远贴齐它所在的车体
## （转过一次就会跟相邻模块错位）。准星只决定子弹往哪飞，不决定炮身朝哪。
##
## `connected_by` 指向我方核心、却还挂在别人车上，就是这套逻辑接手的条件。

## `connected_by` 指向我方核心、却还挂在别人车上，就是这套逻辑接手的条件。
## 归属一回到原车主、或那台车核心被废 / 被夺，立刻停手。
func _captured_gun_step(delta: float) -> void:
	if not is_instance_valid(sim.player_assembly):
		return
	var me = sim.player_assembly
	var my_core = me.controller_module
	if not is_instance_valid(my_core):
		return
	var aim: Vector2 = get_global_mouse_position()
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == me:
			continue
		for m in a.modules:
			# 归属权由拓扑推导：写入者必须是我方核心，且那条链路 / 物理连接仍成立。
			# 有核心不等于有无线，光有父指针也不会响——`signal_source`（owner_root）会把断链的夺取判成无效。
			if not m.is_active() or a.signal_source(m) != my_core:
				continue
			var w = _weapon_ability(m)
			if w == null or w.current_bullet(m) == null:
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
			var xf: Transform2D = a.module_world_xform(m)
			var muzzle: Vector2 = xf * w.muzzle_offset
			var dir: Vector2 = (aim - muzzle).normalized()
			if dir == Vector2.ZERO:
				continue
			var pellets: int = maxi(w.pellets, 1)
			var bdef2: ModuleDef = w.current_bullet(m)
			# 与 Weapon._shoot 同一条规则：弹丸各自有碰撞体，不能同点出膛
			# （弹丸结构血量极低，初始重叠会当场打成 disabled，伤害判定作废）。
			var pellet_gap: float = AbilitiesScript.Weapon.pellet_step(bdef2)
			for i in pellets:
				var off := 0.0
				if pellets > 1:
					off = lerpf(-w.spread_deg, w.spread_deg, float(i) / float(pellets - 1))
				else:
					off = randf_range(-w.spread_deg, w.spread_deg)
				var d2: Vector2 = dir.rotated(deg_to_rad(off))
				# 豁免谁由**控制权**决定，不看固定写死的值（见 `_bullet_ignored`）
				sim.bus.bullet_requested.emit(muzzle + d2 * (pellet_gap * float(i)), d2, w.bullet_speed,
					bdef2, my_core.faction, _bullet_ignored(m, a, my_core), 0.0,
					-1.0, -1.0, -1.0, w.bullet_schedule, m)
			m.set_state(&"captured_gun_cd", w.cooldown)
			a.mark_noise()


## 这一发子弹把谁当"己方"。
## 判据是**控制权**而不是整块刚体：强制对接/夺炮之后敌我同体，
## 按刚体豁免会让焊上来的敌件变成无敌；按"谁写得动这块"才能打穿该打的、放过不该打的。
## 返回 {body, core}：body 只用来把出膛点推出轮廓，core 决定伤害豁免。
const CAPTURED_GUN_HITS_HOST := true
const TEST_STAGE := 25

## 敌方登舰：参数来自模块上的 `Abilities.BoardingAI`，行为放在这里才有世界视野。
##   ① 还没焊上：朝玩家开过来，距离够了就**以自己为发起方**强制对接（玩家按 G 解不开）；
##   ② 焊上之后：按 tap_hz 敲玩家的核心——和你连打 K 是同一条公式的两个方向。
## 它自己的抵抗仍走 `_hijack_pull`：没有黑客模块就只有基础档，所以你手够快就能反过来制服它。
func _foe_boarding_step(delta: float) -> void:
	var me = sim.player_assembly
	if not is_instance_valid(me):
		return
	# ① 自由状态的登舰者：追最近的玩家（P 控目标速度，避免过冲）
	for a in sim.assemblies:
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
			if sim.bake.merge(me, a, true, a):
				_hint = "被登舰：对方强制对接，你解不开（右键选中它的核心再连打 K 制服）"
	# ② 已经焊上来的登舰核心：两根条各算各的——它敲你的那条挂在你核心上，
	#    你要制服它的那条挂在它自己身上（要右键选中它再连打 K）。
	foe_core = _boarding_core_aboard()
	foe_tap_hz = 0.0
	if foe_core == null:
		return
	for e in me.abilities:
		if e["module"] == foe_core and e["ability"] is AbilitiesScript.BoardingAI:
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
			if ab is AbilitiesScript.BoardingAI:
				return ab
	return null

## 已经焊在本车里、还活着、且不是本车控制核心的登舰核心。
func _boarding_core_aboard():
	var me = sim.player_assembly
	if not is_instance_valid(me):
		return null
	for m in me.modules:
		if m == me.controller_module or not m.is_live() or not m.def.is_core:
			continue
		for ab in m.def.abilities:
			if ab is AbilitiesScript.BoardingAI:
				return m
	return null

## 跳板攻击落盘：目标靠链式信道（我的入侵 → 被夺无人机 → 它的正常配对）打得到时，
## 在开打前把它固化成一条直接入侵，让夺取边的 connected_by 能在 bake 里被保留。
func _ensure_attack_channel(m) -> void:
	var asm = m.assembly
	if not is_instance_valid(asm) or asm == sim.player_assembly:
		return
	if asm.has_intrusion_from(sim.player_assembly):
		return
	if _springboard_reachable(m):
		asm.add_intrusion(sim.player_assembly)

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
	var me = sim.player_assembly.controller_module if is_instance_valid(sim.player_assembly) else null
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
	if core.assembly == sim.player_assembly and is_instance_valid(sim.player_assembly.capture_anchor):
		return sim.player_assembly.capture_anchor
	var hack = _live_hacker_module(sim.player_assembly)
	if hack != null:
		return hack
	var wl = sim.player_assembly.wireless_module()
	if wl != null:
		return wl
	return sim.player_assembly.controller_module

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
		sim.player_assembly.capture_scope = _capture_frontier(asm)
		_hint = "已入侵模块 %s（连同下游子树）· 它不再听原车主的" % core.def.id
		return
	var n := 1
	if asm == sim.player_assembly:
		# D10：核心被夺（disable）后它那棵树自动失根（失效让位），无需手动清归属。
		sim.lifecycle.disable_core(asm, core)
		# 契约跟着胜利走：它发起的对接现在记在你名下（否则你制服了它却拆不下来）
		_transfer_dock_contract(core, asm.controller_module)
		_hint = "敌方核心已制服 · 这一组现在归你控制"
	else:
		n = 0
		for m in asm.modules:
			if m.has_active_core():
				sim.lifecycle.disable_core(asm, m)
				n += 1
		# 不清 intrusions：攻根时核心往往已是光杆司令（子树早被逐格夺走），
		# 它的 disable 只该摘掉它自己，不该把已经挂在我黑客模块下的模块一起丢掉。
		# 关系的自然失效交给 `_tick_intrusion`（超距 / 无线模块被打坏才算断）。
		_hint = "核心已禁用 ×%d（攻根）· 已夺模块仍归你 · 剩余无主块可按 F 捡走" % n

## **U 是"离我最近那一台"的开关，不是全局的连/断**：
##   靠近 A 按 U = 连 A；再靠近 B 按 U = 连 B（不会顺手把 A 撤掉）；回到 A 旁边按 U 才撤 A。
## 鼠标指着某一台时以它为准（精确操作），指不到才按距离挑最近的一台。
func _try_wireless_link() -> void:
	if not is_instance_valid(sim.player_assembly):
		return
	if not sim.player_assembly.has_active_core():
		_link_log("没有活跃核心，不能发起无线配对")
		return
	var host_wl = sim.player_assembly.wireless_module()
	if host_wl == null:
		_link_log("本车没有无线模块")
		return
	var aimed = _assembly_at(get_global_mouse_position())
	if is_instance_valid(aimed) and aimed != sim.player_assembly:
		_toggle_link_with(aimed, host_wl)
		return
	var target = _nearest_link_candidate()
	if target == null:
		_link_log("附近没有可操作的无线目标")
		return
	_toggle_link_with(target, host_wl)

## 撤销**我**打在某台车上的那条入侵关系。别的关系（别人的、它打我的）一概不动。
func _erase_my_intrusion(a) -> void:
	var entry = a.intrusion_from(sim.player_assembly)
	if entry == null:
		return
	a.intrusions.erase(entry)
	# D8/D11.3 断链回原主：夺取边不再有入侵依据，重建时按物理邻接溯回原树。
	a.refresh_links()
	# D2′ 信道断 → 攻击 fail、Scope 清空。
	if is_instance_valid(sim.player_assembly):
		sim.player_assembly.capture_scope = []
	_link_log("已解除我方发起的入侵链路")

## 52-5 的测试脚手架：给鼠标下那块模块灌满干扰条（等价于被一发 EMP 直击）。
## 这是**测试工具**，不进正式规则——正式内容里干扰条只由 emp_charge 弹体累加。
func _test_jam_hovered() -> void:
	if _hover_module == null or not is_instance_valid(_hover_module):
		_hint = "把鼠标悬到一块模块上再按 B"
		return
	var a = _hover_module.assembly
	if a == null or sim.lifecycle == null:
		return
	sim.lifecycle.jam(a, _hover_module, 1.0)
	_hint = "已打满 %s 的干扰条 · 看它下游模块的悬停标签" % String(_hover_module.def.id)

## 对抗条：一条挂在**被争夺的那一块**上。中点是平手，右橙 = 我这一侧在赢，左红 = 在输。
## 同一块模块同一时刻最多一场，所以条的数量就是场上正在进行的场数。
## 停手的场画成半透明 + 右上写"停手"：出力状态是独立标记，条子和进度不会因为停手消失。
func _draw_duel_bars() -> void:
	var font := ThemeDB.fallback_font
	for d in sim.duels:
		var anchor = d.target
		if anchor == null or not is_instance_valid(anchor) or anchor.assembly == null:
			continue
		var p: Vector2 = anchor.assembly.module_world_xform(anchor).origin
		var w := 96.0
		var h := 8.0
		# 停手的条不消失，只是暗下去——一眼分得清"没在打"和"打了但我不出力"
		var a := 0.95 if d.contributes() else 0.38
		# 多个模块贴得很近时，按场序错开一点，避免两条完全重叠
		var base := p + Vector2(0.0, -58.0 - float(sim.duels.find(d)) * 3.0)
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
	if not is_instance_valid(sim.player_assembly):
		return false
	# 场上任何一条无线配对都要画（含与玩家无关的母舰 ↔ 无人机）。
	for b in sim.assemblies:
		if not is_instance_valid(b):
			continue
		for m in b.modules:
			if m.is_active() and is_instance_valid(m.get_state(&"peer", null)):
				return true
			if b == sim.player_assembly:
				continue
			for e in b.intrusions:
				if e.get("by") == sim.player_assembly:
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
	for b in sim.assemblies:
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
				from_m.assembly.module_world_xform(from_m).origin,
				to_m.assembly.module_world_xform(to_m).origin,
				Color(0.45, 0.95, 0.60, 0.80))
	# 我方发起的入侵链路（只画与自己有关的，场地大了也不至于满屏线）
	# 电子战被屏蔽时收掉：绿色配对箭头照画（那是遥控驱动，不是电子战）
	if _ew_blocked():
		return
	if not is_instance_valid(sim.player_assembly):
		return
	for b in sim.assemblies:
		if not is_instance_valid(b) or b == sim.player_assembly:
			continue
		for e in b.intrusions:
			if e.get("by") != sim.player_assembly:
				continue
			var host_wl = sim.player_assembly.wireless_module()
			var tgt = e.get("target")
			# 链路两端都是**无线模块**——入侵是无线对无线建立的物理依据，
			# 画到核心会把"线从哪来"画错：读者会以为入侵直接接在核心上（D2′ 起手点就看不出来了）。
			var anchor = b.wireless_module()
			if anchor == null:
				anchor = tgt if is_instance_valid(tgt) else b.controller_module
			if host_wl == null or anchor == null or anchor.assembly == null:
				continue
			_dashed_arrow(sim.player_assembly.module_world_xform(host_wl).origin,
				anchor.assembly.module_world_xform(anchor).origin,
				Color(1.0, 0.62, 0.20, 0.85))

## 潜行可视化：撤离点画绿圈；360° 雷达画整圆，扇形雷达画视野锥，锁定后变红。
## 这是测试期的读图辅助，正式内容应改成"被发现时才闪一下"。
## 富尔顿：窗口在跑的时候，在被吊的那台车身上画"鼓起来的气球 + 倒计时环 + 剩余秒数"。
## **不画装置到目标的连线**——富尔顿是气球回收，弹一贴上，和发射端就没有关系了。
## 剩余量不在这里另存一份——一律问 `Fulton.progress_of()`（与判定同一份数），
## 所以画出来的环和真正的结算不可能对不上；窗口一结束，状态被清掉，画的东西自己消失。
func _draw_fulton() -> void:
	var font := ThemeDB.fallback_font
	for a in sim.assemblies:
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
	var got: Dictionary = FleetScript.fulton(self, target, result)
	var text := "富尔顿：脱钩未成"
	var col := Color(0.72, 0.74, 0.78, 0.95)
	if bool(got.get("claimed", false)):
		if layer == FultonRulesScript.LAYER_RUIN:
			text = "富尔顿：收容失败（已损毁）"
			col = Color(1.0, 0.42, 0.34, 0.98)
		elif layer == FultonRulesScript.LAYER_DAMAGED:
			text = "富尔顿：到手（路上挨了打）"
			col = Color(1.0, 0.72, 0.25, 0.98)
		else:
			text = "富尔顿：到手"
			col = Color(0.55, 0.98, 0.62, 0.98)
		# 当场撤场：它已经被吊走了，不该还停在原地挨打/挡路
		sim.assemblies.erase(target)
		target.queue_free()
	_fulton_flash.append({"pos": pos, "text": text,
		"col": col, "until": Time.get_ticks_msec() + 1600})


## 场上还有没有富尔顿窗口在跑。视图只读状态，不另存一份。
func _has_fulton_window() -> bool:
	for a in sim.assemblies:
		if a == null or not is_instance_valid(a):
			continue
		for m in a.modules:
			if m.get_state(&"fulton_target", null) != null:
				return true
	return false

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

func _dock_blocked() -> bool:
	return caps != null and caps.block_docking

## 世界点 → 那一块模块所属的装配体（点空地返回 null）。
func _assembly_at(world_pos: Vector2):
	var m = _module_at(world_pos)
	return m.assembly if is_instance_valid(m) else null

## D12 攻方是否还有发起能力：捕获锚点 / 黑客模块 / 无线模块（兜底核心）都得 is_active。
## 被 EMP 打满（is_active 假）或 disabled 即失效，正在进行的对抗要当场中断。
func _attack_anchor_active() -> bool:
	if not is_instance_valid(sim.player_assembly):
		return false
	if is_instance_valid(sim.player_assembly.capture_anchor):
		return sim.player_assembly.capture_anchor.is_active()
	var hack = _live_hacker_module(sim.player_assembly)
	if hack != null:
		return hack.is_active()
	var wl = sim.player_assembly.wireless_module()
	if wl != null:
		return wl.is_active()
	return is_instance_valid(sim.player_assembly.controller_module) \
		and sim.player_assembly.controller_module.is_active()

func _bullet_ignored(m, host, shooter_core):
	var writer = host.signal_source(m)
	if CAPTURED_GUN_HITS_HOST and (writer == null or writer != host.control_core()):
		return {"body": host, "core": shooter_core}
	return {"body": host, "core": host.control_core()}

## 我有没有资格对这块发起进攻：
##   ① 它已经焊在我车上（同一个刚体）→ 物理总线，不需要无线，也不需要黑客模块；
##   ② 我自己有一块活着的黑客模块 → 那才是"渗透信道"的硬件依据。
## 这里不看"它是不是正在打我"：那是它的链路，我不能拿来反渗透。
func _can_attack(m) -> bool:
	if not is_instance_valid(m) or not is_instance_valid(m.assembly):
		return false
	if not is_instance_valid(sim.player_assembly):
		return false
	if m.assembly == sim.player_assembly:
		return true
	return _has_live_hacker(sim.player_assembly)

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

## 右键：点中目标交给雷达锁定；点空白则下一条指挥命令（W2）。
## 点空白会顺手解锁雷达——继续对着旧目标自动开火，和"去那儿"是冲突的意图。
## 内容层的两个屏蔽开关（DESIGN §18.6）。`caps` 为 null = 全开。
func _ew_blocked() -> bool:
	return caps != null and caps.block_electronic_warfare

## 这块模块身上挂的富尔顿能力（没有就 null）。视图只读：`progress_of` / `window`
## 都是判定用的同一份对象，不新建、不缓存。
func _fulton_of(m):
	for ab in m.def.abilities:
		if ab != null and ab.has_method("progress_of"):
			return ab
	return null

## 我这边"按 K"能提供的总推进力：1.0 = 光靠手速，另外每块还活着的黑客模块加它的强度。
## 这份力要**均摊**给每一场——多目标难的根源在这里，而不是给多目标单加惩罚。
func _hack_capacity() -> float:
	var cap := 1.0
	if not is_instance_valid(sim.player_assembly):
		return cap
	for e in sim.player_assembly.abilities:
		if e["ability"] is AbilitiesScript.Hacker:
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

## 这台车上有没有一块还在替它出力的黑客模块（用来决定"它有没有进攻能力"）。
func _has_live_hacker(asm) -> bool:
	return _live_hacker_module(asm) != null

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

## 本车上第一块还在替它出力的黑客模块（电子战夺取的锚点），没有就 null。
func _live_hacker_module(asm):
	for e in asm.abilities:
		if not (e["ability"] is AbilitiesScript.Hacker):
			continue
		if e["module"].is_live() and asm.owns_module(e["module"]):
			return e["module"]
	return null

## 把解除出来的挂载态导弹换成飞行态弹体：生成一颗新弹、把老模块析构。
## 导弹自己不会飞——它没有核心，失控分量不读输入；飞行体是独立的弹道体，
## 出膛带弹射初速，靠 Homing 每帧加速并把方向拧向发射瞬间锁定的目标。
##
## 出膛走 `sim.combat.spawn_bullet` 的正规协议（2026-12-31 用户实测"按 G
## 直接消失"）：出生宽限（飞离轮廓自动解除）、发射车中心高度基准、直射
## 瞄准剖面、prime_motion 同帧首撞速度——此前视图手工拼发射漏了高度通道，
## 弹体出生弹高 0 = 贴地，第一帧就被"落地"判据吃掉；0 速出生还会被无害
## 析构当无害弹销毁。两条死路都由正规协议 + 载体 launch_speed 一起堵上。
func _launch_missiles(group_body, targets: Dictionary, launcher) -> int:
	var fired := 0
	for m in group_body.modules.duplicate():
		# 一件模块上可以有多条 Missile 能力（锻造间一个导弹圆一枚）：
		# 逐条出弹，全部发完才把挂载模块整个摘掉。锁定按模块记（同一件的
		# 几枚弹共享这一路的锁定目标），发射参数各自取各自的载体能力。
		var carriers: Array = []
		for a in m.def.abilities:
			if a is AbilitiesScript.Missile:
				carriers.append(a)
		if carriers.is_empty():
			continue
		var world_xf: Transform2D = group_body.module_world_xform(m)
		# 同一件上的多发横向展开出膛（弹体宽 14，间距 20 够）：全部从同一
		# 世界位姿出膛会第一帧互相撞上。沿模块横向排开，齐射呈一字队形。
		var lateral: Vector2 = world_xf.y.normalized()
		var forward: Vector2 = world_xf.x.normalized()
		var n := carriers.size()
		for ci in n:
			var carrier = carriers[ci]
			if carrier.launched_def == null:
				continue
			var barrel: Vector2 = world_xf.origin \
				+ lateral * (float(ci) - float(n - 1) * 0.5) * 20.0
			# 直射剖面（与武器同一口径）：发射车中心高 → 锁定目标地表高。
			# 没锁定就平推（z1 = z0），反正 Homing 会拧向目标。
			var t = targets.get(m, null)
			var aim_pt: Vector2 = barrel + forward * 200.0
			if t != null and is_instance_valid(t) and is_instance_valid(t.assembly):
				aim_pt = t.assembly.module_world_position(t)
			var z0: float = ModuleAbility.muzzle_eye_z(group_body)
			var aim_dist: float = maxf(barrel.distance_to(aim_pt), 60.0)
			var z1: float = z0
			if sim.nature != null:
				z1 = TerrainRulesScript.height_at(sim.nature, aim_pt)
			var v_h: float = ModuleAbility.shot_vh(carrier.launch_speed, z0, z1, aim_dist)
			var shot = sim.combat.spawn_bullet(barrel, forward, v_h,
				carrier.launched_def, m.faction, group_body, 0.0,
				z0, z1, aim_dist, carrier.bullet_schedule)
			if shot == null:
				continue
			# 解除对接出的组可能还叠在母车上：发射器也进出生宽限，
			# 飞离谁都要自动解除，不留永久穿透。
			if is_instance_valid(launcher) and launcher != group_body:
				shot.release_exception_when_clear(launcher,
					launcher.control_core() if launcher.has_method("control_core") else null)
			# 锁定与发射参数在发射瞬间写进**这发弹自己的模块状态**：之后雷达解锁
			# 或改锁都不影响已经飞出去的弹；也绝不能写 def 共享的能力实例——
			# 两发同 def 导弹各追各的，谁也不能抢走谁的目标。
			var shot_module = shot.modules[0]
			shot_module.set_state(&"homing_target", t)
			shot_module.set_state(&"homing_accel", carrier.accel)
			shot_module.set_state(&"homing_vmax", carrier.max_speed)
			shot_module.set_state(&"homing_turn", carrier.turn_rate)
			# 抛射段（2026-12-31 用户定案）：载体装定的点火延迟写进弹体，
			# 倒计时走完才开机加速转向；0 = 立即点火。
			shot_module.set_state(&"homing_ignition", carrier.ignition_delay)
			sim.assemblies.append(shot)
			fired += 1
		group_body.remove_module(m)
	if fired > 0 and group_body.modules.is_empty():
		sim.lifecycle.destroy(group_body)
	return fired

## 模块上的挂载态导弹能力，没有则 null。
func _missile_carrier(m):
	for a in m.def.abilities:
		if a is AbilitiesScript.Missile:
			return a
	return null

## 装配台出厂就挂在车上的导弹：G 没有对接组可拆时，就地齐射全车挂载导弹。
## 与场内对接发射（_launch_missiles）同一套语义：锁定按模块记（lock 接线），
## 发射参数各自取各自的载体能力，发完把挂载模块从车上摘掉（弹药打出去就是没了）。
func _launch_assembled_missiles() -> void:
	var body = sim.player_assembly
	if not is_instance_valid(body) or body.modules.is_empty():
		return
	var targets := {}
	for m in body.modules:
		if not is_instance_valid(m) or _missile_carrier(m) == null:
			continue
		var t = body.lock_target(m, &"lock")
		if t == null:
			if not body.slot_wired(m, &"lock"):
				_hint = "导弹没有接线：在信号面板把导弹的 lock 接到雷达的 target 输出"
			else:
				_hint = "雷达没有锁定：右键点敌人锁定后再按 G"
			return
		targets[m] = t
	if targets.is_empty():
		_hint = "没有可解除的模块"
		return
	var fired := _launch_missiles(body, targets, body)
	if fired > 0:
		_hint = "导弹已发射 ×%d" % fired

## 雷达当前是锁定还是跟随瞄准点。给提示行用（面板只显示"这一路听谁的"）。
func _radar_hint() -> String:
	for e in sim.player_assembly.abilities:
		var a = e["ability"]
		if a is AbilitiesScript.Radar:
			var m = e["module"]
			if a.is_locked(m):
				var lock = a.locked_of(m)
				return "雷达：锁定 %s" % String(lock.def.id)
			return "雷达：未锁定（跟随瞄准点）"
	return "没有雷达模块"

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

## 模块上第一个会打子弹的能力（没有就返回 null）。
func _weapon_ability(m):
	return ModuleAbility.first_of(m.def, AbilitiesScript.Weapon)

## 某块模块的显示名（内容层给的名字，没登记就退回 id）。
func module_name(m) -> String:
	if not is_instance_valid(m):
		return ""
	return DemoDefs.name_of(m.def)

## H 打一下：先打成残骸，再打才彻底消失。两段血量分别验证。
## `body` 为空 = 焦点玩家（本地按键）；服务端执行远端命令时显式传那台车。
func _hurt_first_module(body = null) -> bool:
	var asm = body if is_instance_valid(body) else sim.player_assembly
	# 通用语义是"在自己身上试残骸/修复"，所以打的是玩家自己的第一块。
	# 阶段 9 要验的却是"打瘫脚本模块后 UAV 只剩惯性"——这里必须打那台 UAV 的核心，
	# 否则按 H 会把玩家自己打成残骸（用户实测踩过）。
	if TEST_STAGE == 9 and is_instance_valid(_orbit_uav) and not _orbit_uav.modules.is_empty():
		var u = _orbit_uav.modules[0]
		if u.state == TypesScript.State.ACTIVE:
			sim.lifecycle.damage(_orbit_uav, u, u.hp + 1.0)
		else:
			sim.lifecycle.damage(_orbit_uav, u, u.wreck_hp + 1.0)
		if u.state == TypesScript.State.WRECK:
			_hint = "UAV 脚本模块打成残骸：整机失控，只剩惯性"
		elif u.state == TypesScript.State.DESTROYED or not _orbit_uav.modules.has(u):
			_hint = "UAV 脚本模块彻底消失：整机失控"
		return true
	if not is_instance_valid(asm) or asm.modules.is_empty():
		return false
	var m = asm.modules[0]
	if m.state == TypesScript.State.ACTIVE:
		sim.lifecycle.damage(asm, m, m.hp + 1.0)
		_hint = "%s 被打成残骸（可修）" % m.def.id
	else:
		sim.lifecycle.damage(asm, m, m.wreck_hp + 1.0)
		_hint = "%s 彻底消失" % m.def.id
	return true

func _repair_first_module(body = null) -> bool:
	var asm = body if is_instance_valid(body) else sim.player_assembly
	if not is_instance_valid(asm):
		return false
	for m in asm.modules:
		if m.state == TypesScript.State.WRECK:
			if sim.lifecycle.repair(asm, m):
				_hint = "已修复 %s" % m.def.id
				return true
	_hint = "没有需要修复的模块"
	return false

# ---------------------------------------------------------------- 电子战常量（0.0.6 arena.gd 原文）
# （LINK_PICK_RANGE 沿用本文件已有声明，不重复）
const EW_BLOCK_HINT := "电子战已由内容层屏蔽（配对/解链照常；EMP 也不受影响）"
const HIJACK_KEY := KEY_K
const HIJACK_TAP := 0.09
const HIJACK_TIME := 1.8
const HIJACK_SHRUG := 0.3
const HIJACK_DECAY := 1.3
const HIJACK_TOW_SPEED := 220.0
const HACK_K_LOCK := 3.0

# ---------------------------------------------------------------- 电子战状态（0.0.6 arena.gd 原文）
var foe_tap_hz := 0.0
var foe_core = null
var _hack_ai_cd := {}
var _hijack_held_prev := false
var _fulton_flash: Array = []
var _shield_asms: Array = []
var caps = null
var _orbit_uav = null

# ---------------------------------------------------------------- 电子战手测绘图（0.0.6 dock_demo.gd 原文搬运）
## 来源：0.0.6 `tools/testbench/dock_demo.gd` 的 `_draw()` / `_draw_jam` / `_draw_hijack` /
## `_draw_intrusion_links` / `_draw_arrow_chain` / `_captured_by_player` / `_captured_by_foe` /
## `_foreign_active_modules`。机械适配：`host.` 去掉（本视图即 host）、
## `host.assemblies/player_assembly/duels` → `sim.*`、`Types.` → `TypesScript.`。
## 拔河条不重复搬：0.0.6 `arena.gd` 的 `_draw_duel_bars()` 已在本视图 `_draw()` 里画。
func _draw_jam() -> void:
	for a in sim.assemblies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		for m in a.modules:
			if m.jam <= 0.0:
				continue
			var p: Vector2 = a.module_world_position(m) + Vector2(0.0, -26.0)
			var w := 36.0
			draw_rect(Rect2(p - Vector2(w * 0.5, 3.0), Vector2(w, 6.0)), Color(0.08, 0.08, 0.10, 0.85))
			var fill: Color = Color(0.95, 0.75, 0.2) if m.jam < 1.0 else Color(0.95, 0.28, 0.22)
			draw_rect(Rect2(p - Vector2(w * 0.5, 3.0), Vector2(w * m.jam, 6.0)), fill)
			if m.jam >= 1.0:
				draw_circle(a.module_world_position(m), 22.0, Color(0.95, 0.28, 0.22, 0.9), false, 2.0)


func _draw_intrusion_links() -> void:
	# 先按"无线模块对"分组：同一条链可能只画一次，也可能正反各一条
	var groups := {}
	for a in sim.assemblies:
		if not is_instance_valid(a):
			continue
		for e in a.intrusions:
			var attacker = e["by"]
			if not is_instance_valid(attacker) or not a.intrusion_live(attacker):
				continue
			var mine = a.wireless_module()
			var theirs = attacker.wireless_module()
			if mine == null or theirs == null:
				continue
			var key := "%d-%d" % [mini(mine.uid, theirs.uid), maxi(mine.uid, theirs.uid)]
			if not groups.has(key):
				groups[key] = []
			# [被入侵方无线, 攻方无线, 偏移方向]；方向符号由 uid 决定，正反两条必然相反
			groups[key].append([
				a.module_world_position(mine),
				attacker.module_world_position(theirs),
				1.0 if theirs.uid < mine.uid else -1.0,
			])
	var col := Color(0.95, 0.32, 0.28, 0.55)
	for key in groups:
		var list: Array = groups[key]
		var side := 0.0 if list.size() == 1 else 5.0
		for item in list:
			var p0: Vector2 = item[0]
			var p1: Vector2 = item[1]
			# 整条链平移开，两条反向链就不会叠在一起；箭头仍然指向 p0
			var nrm: Vector2 = (p1 - p0).normalized().orthogonal() * side * float(item[2])
			_draw_arrow_chain(p0 + nrm, p1 + nrm, col)


## 把一段"虚线"画成一串小箭头：箭头尖落在 `to` 那一端。
func _draw_arrow_chain(to: Vector2, from: Vector2, col: Color) -> void:
	var n := int(to.distance_to(from) / 14.0)
	for i in n:
		if i % 2 == 0:
			continue
		var a0: Vector2 = to.lerp(from, float(i) / maxf(float(n), 1.0))
		var a1: Vector2 = to.lerp(from, float(i + 1) / maxf(float(n), 1.0))
		draw_line(a0, a1, col, 2.0)
		# 箭头尖在靠目标的那一端，两臂朝来源方向张开
		var back := (a1 - a0).normalized()
		draw_line(a0, a0 + back.rotated(0.5) * 6.0, col, 2.0)
		draw_line(a0, a0 + back.rotated(-0.5) * 6.0, col, 2.0)


## 不受控的模块打红斜线（焊在你车上，但不听你的）；右键选中的下手目标画黄框。
func _draw_hijack() -> void:
	_draw_intrusion_links()
	for a in sim.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if m.state == TypesScript.State.DISABLED:
				draw_rect(Rect2(a.module_world_position(m) - Vector2(13.0, 13.0), Vector2(26.0, 26.0)),
					Color(0.55, 0.92, 1.0, 0.75), false, 2.0)
			# 已经被你夺取的那一块（归属指向你方核心）：蓝框 + 头顶插一面小旗。
			# 只描边不够用——边框跟"禁用"的青框、跟选中框都太像，远处根本分不出；
			# 旗是"占领"的通用记号，扫一眼就知道这块已经易主，而不是坏在原车主手里。
			if _captured_by_player(m):
				var cp: Vector2 = a.module_world_position(m)
				draw_rect(Rect2(cp - Vector2(16.0, 16.0), Vector2(32.0, 32.0)),
					Color(0.35, 0.78, 1.0, 0.9), false, 2.0)
				var foot := cp + Vector2(13.0, -13.0)
				var head := foot + Vector2(0.0, -17.0)
				# 杆先画深色打底，旗面再压上去，压在敌方底色上也不会糊成一团
				draw_line(foot, head, Color(0.08, 0.13, 0.18, 0.95), 3.0)
				draw_colored_polygon(PackedVector2Array([
					head, head + Vector2(15.0, 5.0), head + Vector2(0.0, 10.0),
				]), Color(0.35, 0.78, 1.0, 0.98))
			if _captured_by_foe(m):
				# 被敌人夺走的：红框 + 红旗。与你夺来的蓝旗正好一对，
				# 玩家扫一眼就能分清"这块归谁"。
				var ep: Vector2 = a.module_world_position(m)
				draw_rect(Rect2(ep - Vector2(16.0, 16.0), Vector2(32.0, 32.0)),
					Color(0.95, 0.42, 0.32, 0.9), false, 2.0)
				var efoot := ep + Vector2(13.0, -13.0)
				var ehead := efoot + Vector2(0.0, -17.0)
				draw_line(efoot, ehead, Color(0.10, 0.08, 0.08, 0.95), 3.0)
				draw_colored_polygon(PackedVector2Array([
					ehead, ehead + Vector2(15.0, 5.0), ehead + Vector2(0.0, 10.0),
				]), Color(0.95, 0.42, 0.32, 0.98))
			var _r1 = a.owner_root(m)
			if _r1 == null or _r1 == a.controller_module or not _r1.is_live():
				continue
			var p: Vector2 = a.module_world_position(m)
			var r := 18.0
			draw_line(p + Vector2(-r, -r), p + Vector2(r, r), Color(0.95, 0.42, 0.32, 0.85), 2.0)
			draw_line(p + Vector2(-r, r), p + Vector2(r, -r), Color(0.95, 0.42, 0.32, 0.85), 2.0)
	# 自主运作中的敌方模块：脉动圈说明"它自己有动力源，黑别处不会停"
	var pulse_r := 20.0 + 2.0 * sin(_pulse * 6.0)
	for m in _foreign_active_modules():
		draw_arc(m.assembly.module_world_position(m), pulse_r, 0.0, TAU, 28,
			Color(0.98, 0.62, 0.25, 0.85), 2.0)
	# 右键选中的下手目标：黄框，**多选**就画好几个。它只是"下一拳打谁"，还没开打，
	# 所以画得比读条轻——一旦按 K 开打，这圈就换成一条挂在该模块上的读条，并且再也取消不了。
	for sel in hijack_sel:
		if not is_instance_valid(sel) or not is_instance_valid(sel.assembly):
			continue
		var sp: Vector2 = sel.assembly.module_world_position(sel)
		draw_rect(Rect2(sp - Vector2(22.0, 22.0), Vector2(44.0, 44.0)),
			Color(0.98, 0.85, 0.35, 0.95), false, 2.0)
	# 反过来：**敌人也在我车上选目标**（`intrusions[].target`），一样要画出来。
	# 用"四角括号"而不是实心框：实心框在这套画里已经是"归属/夺走"的记号，
	# 角标才是"瞄准了、还没结算"，和我的黄框天然区分得开。
	if is_instance_valid(sim.player_assembly):
		for e in sim.player_assembly.intrusions:
			var attacker = e["by"]
			if not is_instance_valid(attacker) or not sim.player_assembly.intrusion_live(attacker):
				continue
			var tgt = e["target"] if is_instance_valid(e["target"]) else sim.player_assembly.controller_module
			if not is_instance_valid(tgt) or not is_instance_valid(tgt.assembly):
				continue
			var tp: Vector2 = tgt.assembly.module_world_position(tgt)
			var c := Color(0.95, 0.42, 0.32, 0.95)
			for corner in [Vector2(-28.0, -28.0), Vector2(28.0, -28.0),
					Vector2(-28.0, 28.0), Vector2(28.0, 28.0)]:
				draw_line(tp + corner, tp + corner - Vector2(signf(corner.x) * 12.0, 0.0), c, 3.0)
				draw_line(tp + corner, tp + corner - Vector2(0.0, signf(corner.y) * 12.0), c, 3.0)
	# 拔河条由 0.0.6 arena.gd 的 `_draw_duel_bars()` 在 `_draw()` 里统一绘制，不重复画。


## 雷达锁定框（2026-12-31 用户实测：右键锁定没有任何可见反馈，玩家不知道锁没锁上）。
## 每台带雷达的装配体、每个当前锁着的模块画一副**四角括号**：
##   * 括号 = "瞄准了"的记号（与敌方入侵目标的角标同一语言），实心框留给归属/夺取；
##   * 亮红 + 脉动 = 火控正在跟踪，点空白解锁后当场消失；
##   * 锁在模块私有状态（radar_lock）里，画哪台锁了就标哪台，不掺任何猜测。
func _draw_radar_lock() -> void:
	for a in sim.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if not m.is_active():
				continue
			var radar = ModuleAbility.first_of(m.def, AbilitiesScript.Radar)
			if radar == null:
				continue
			var lock = radar.locked_of(m)
			if lock == null or not is_instance_valid(lock) \
					or not is_instance_valid(lock.assembly):
				continue
			var p: Vector2 = lock.assembly.module_world_position(lock)
			var r := 24.0 + 2.5 * sin(_pulse * 6.0)
			var c := Color(1.0, 0.22, 0.16, 0.95)
			for corner in [Vector2(-r, -r), Vector2(r, -r), Vector2(-r, r), Vector2(r, r)]:
				var arm := 9.0
				draw_line(p + corner, p + corner - Vector2(signf(corner.x) * arm, 0.0), c, 2.5)
				draw_line(p + corner, p + corner - Vector2(0.0, signf(corner.y) * arm), c, 2.5)


## 这一块是不是**已经被我方夺取**：归属指向我方的核心（不要求那颗核心还活着——
## 打完仗车瘫了，"谁拿了这块"这个事实不会因此消失）。
## 用"owner_root 落在我方哪台车"判断，而不是"归属 == 当前控制核心"：
## 核心一旦 DISABLED，`controller_module` 会变 null，标记就会凭空消失。
func _captured_by_player(m) -> bool:
	if not is_instance_valid(sim.player_assembly) or not is_instance_valid(m) or not is_instance_valid(m.assembly):
		return false
	var root = m.assembly.owner_root(m)
	return root != null and root.def.is_core and root.assembly == sim.player_assembly


## 被敌人夺走的模块：还挂在**你的车**上，但归属是别的车的活核心。
## 和 `_captured_by_player` 正好相反，所以画成红旗——一眼分得清是谁的。
func _captured_by_foe(m) -> bool:
	var me = sim.player_assembly
	if not is_instance_valid(me) or not is_instance_valid(m) or not is_instance_valid(m.assembly):
		return false
	var root = m.assembly.owner_root(m)
	return root != null and root.def.is_core and root.is_live() and root.assembly != me


func _foreign_active_modules() -> Array:
	var out: Array = []
	var me = sim.player_assembly
	if not is_instance_valid(me):
		return out
	for a in sim.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if not m.is_live():
				continue
			var _r0 = a.owner_root(m)
			if a == me and (_r0 == null or _r0 == me.controller_module):
				continue
			for ab in m.def.abilities:
				if ab.self_driven:
					out.append(m)
					break
	return out
