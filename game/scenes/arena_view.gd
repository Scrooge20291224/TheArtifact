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
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ArenaSpaceScript = preload("res://engine/sim/world/arena_space.gd")
const ControllerScript = preload("res://engine/sim/input/controller.gd")
const InputSourcesScript = preload("res://engine/sim/input/input_sources.gd")
const VehiclePrefabsScript = preload("res://game/prefabs/vehicles.gd")
const VisionViewScript = preload("res://engine/view/vision_view.gd")
const SignalViewScript = preload("res://engine/view/signal_view.gd")
## 电子战可视化：入侵链路虚线 + 拔河条（自己一层，每帧重绘）。
const EwViewScript = preload("res://engine/view/ew_view.gd")
const FxLayerScript = preload("res://engine/net/view/fx_layer.gd")
const FxScript = preload("res://engine/net/view/fx.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const GameSession = preload("res://game/scenes/game_session.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
## 电子战入口（U 建入侵链 / K 连打）：通道常量与推进口径都在规则文件里，
## 这里只负责"按哪个键、指哪块模块"。
const IntrusionRulesScript = preload("res://engine/sim/rules/intrusion_rules.gd")
## 战略打击（DESIGN §25.14）：计划是会话，导演是关前阶段，两者都不属于 arena。
const StrikePlanScript = preload("res://engine/strategy/strike_plan.gd")
const StrikeMissionScript = preload("res://game/prefabs/strike_mission.gd")
## 离场写回（DESIGN §25.15）：关卡副本 + 双向舰队结算，两条都只在离开战术图那一下。
const LevelStateScript = preload("res://engine/strategy/level_state.gd")
const FleetScript = preload("res://engine/strategy/fleet.gd")
const NetSessionScript = preload("res://engine/net/session/net_session.gd")
## 战役进关（§26.12 P4）：编队、账本、空投布场。
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const FleetSpawn = preload("res://engine/strategy/fleet_spawn.gd")
const DeployPlaceScript = preload("res://game/prefabs/deploy_place.gd")
## 关卡点名的玩家载具（`player.build`）：装配台导出的 `data/builds/<名字>.json`。
## 与单人战役账本是两条路——自定义关卡 / 多人房主建关由关卡自己说"这一局用哪台车"。
const BuildFileScript = preload("res://game/prefabs/build_file.gd")
const LevelLoaderScript = preload("res://game/prefabs/level_loader.gd")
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
	InputSourcesScript.mouse_fire_held = false
	sim = ArenaSimScript.new()
	add_child(sim)
	# 战略打击的两个视角（观瞄 / 观测打击）都**不生成玩家载具**（§25.14）：
	# 前者是"看这一格的地形，点一个打击点"，后者是"看导弹飞进来炸"——
	# 都不是玩家下车打架。判据只有 `StrikePlan.mode`，普通开局永远是 false。
	if _strike_spectate():
		_spawn_strike_view()
		return
	_spawn_player()
	var out: Dictionary = sim.load_level(GameSession.level_id)
	# 加载记录挂两份（同一份字典）：`sim` 上那份给 `LevelState.dump` 用，
	# 本节点这份给关前导演 `bounds()` 与 `_register_loose` 用。
	set_meta(&"level_load", out)
	_bounds = _arena_bounds(out)
	_cache_ground()
	_collect_low_obstacles()
	_build_hud()
	_build_camera(_spawn_point(out))
	_vision = VisionViewScript.new()
	_vision.setup(self, sim)
	if _player_vision > 0.0:
		_vision.radius = _player_vision
	_signal = SignalViewScript.new()
	_signal.setup(self, sim)
	# 电子战可视化（链路虚线 / 拔河条）：只读 `sim.duels`，自己每帧重绘
	_ew = EwViewScript.new()
	_ew.setup(self, sim)
	add_child(_ew)
	# 黄框/红角标只读这里的选中集合：视图层不另存一份状态
	_ew.host = self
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
func _spawn_player() -> void:
	# 优先级：入口选的车（主菜单下拉）→ 关卡点名（player.build）→ 战役编队第一台 → 出厂模板。
	# 前两条都是"玩家/关卡自己点名的装配台产物"（`data/builds/<名字>.json`），**不读单人账本**。
	var prefab: Dictionary = _selected_build_prefab()
	if prefab.is_empty():
		prefab = _level_player_prefab()
	if prefab.is_empty():
		# 战役进关：玩家主控车 = 编队第一台（账本快照）；普通单人开局才回落到出厂模板。
		prefab = _campaign_prefab()
	if prefab.is_empty():
		prefab = VehiclePrefabsScript.get_prefab(
			PLAYER_VEHICLE, TypesScript.Faction.PLAYER)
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
	for w in wiring:
		if not (w is Dictionary):
			continue
		var dst = _role_module(roles, asm, String(w.get("module", "")))
		var src = _role_module(roles, asm, String(w.get("source", "")))
		if dst != null and src != null:
			asm.set_signal_override(dst, StringName(w.get("input", "")),
				src, StringName(w.get("output", "")))


func _role_module(roles: Array, asm, role: String):
	if role.is_empty():
		return null
	for i in roles.size():
		if i >= asm.modules.size():
			break
		if String(roles[i]) == role:
			return asm.modules[i]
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
	var hint := Label.new()
	hint.text = "W/S 前进后退    A/D 转向（出厂为鼠标转向）    Q/E 横移    左键开火    X 对空/对地\n空格手刹    滚轮缩放    F3 开关黑幕    右下角「信号」改接线    Esc 返回菜单"
	hint.add_theme_font_size_override("font_size", 15)
	hint.add_theme_color_override("font_color", C_DIM)
	hint.position = Vector2(18, 14)
	_hud_layer.add_child(hint)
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


## 武器行的显示口径：手控直射炮看 can_aa（对空/对地），榴弹炮只有曲射，
## 近防塔是自动拦截，抓钩（Fulton 是 Weapon 子类）不算武器不进面板。
func _weapon_mode_text(ab) -> String:
	if ab is AbilitiesScript.Weapon:
		if ab is AbilitiesScript.Howitzer:
			return "曲射"
		return ("对空" if ab.aa else "对地") if ab.can_aa else "直射"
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
				# can_aa 不开的武器 trigger 直接返回 false，点了没效果。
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
		var mode: String = _weapon_mode_text(ab)
		var switchable: bool = (ab is AbilitiesScript.Weapon) and ab.can_aa
		row["btn"].disabled = not switchable
		row["btn"].text = "%s　%s%s" % [label, mode, "（点击/X 切换）" if switchable else ""]


func _update_status() -> void:
	if _hud == null:
		return
	var p = sim.player_assembly
	if not is_instance_valid(p):
		_hud.text = "载具已损毁"
		_hud.add_theme_color_override("font_color", Color(1.0, 0.5, 0.45))
		return
	var speed: float = p.linear_velocity.length()
	var h: float = sim.nature.height_at(p.global_position)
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
	_hud.text = "速度 %4.0f px/s    地面高度 %5.1f    场上装配体 %d\n指针 (%.0f, %.0f)  地表高 %5.1f  %s  距离 %.0f  %s" % [
		speed, h, sim.assemblies.size(),
		mouse.x, mouse.y, sim.nature.height_at(mouse), reg_txt, dist, fire_txt]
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
	if sim == null or sim.duels == null or not is_instance_valid(sim.player_assembly):
		return ""
	var parts: Array = []
	for d in sim.duels.of_body(sim.player_assembly):
		var t = d["target"]
		if t == null or not is_instance_valid(t):
			continue
		var role := "攻" if d["attacker"] == sim.player_assembly else "守"
		parts.append("%s %s %.0f%%" % [role, String(t.def.id), float(d["progress"]) * 100.0])
	return "拔河  " + " / ".join(parts) if not parts.is_empty() else ""


# ---------------------------------------------------------------- 主循环

func _physics_process(delta: float) -> void:
	if sim == null:
		return
	# 关前导演（观瞄 / 观测打击）：它接管的只是输入与相机，物理照常推——
	# 导弹要飞、NPC 要动，都得靠下面这一段。
	if _phase != null:
		_phase.tick(delta)
	# 布场期间世界挂起：物理 / AI / 读数都不推，只有导演在动（它自己管相机与放置）。
	if _world_suspended:
		return
	# 视图模型每 0.1s 重建一次：HUD 只读纯数据，不直读刚体（联机时换成快照填同一份结构）
	_view_tick += delta
	if _power != null and _view_tick >= 0.1:
		_view_tick = 0.0
		_power.view = ViewBuilderScript.build(sim.player_assembly, {
			"model_name": _model_name, "score": 0, "kills_goal": 0, "destroyed": 0})
	# 控制器统一 tick：玩家 Human 与 NPC VisionAI 走同一个 InputSource 口。
	# 旧 arena.gd 把这段揉在主循环里，重构后 view 层只做"每帧问一次"。
	# 鼠标世界坐标：MouseAim 与瞄准口都读它，必须在 step_physics 之前刷新。
	if is_instance_valid(sim.player_assembly):
		# 有注入点（headless 测试 / 无鼠标环境）优先用注入：真实鼠标会把
		# 测试写进 mouse_world 的瞄准点每帧覆盖掉，榴弹炮就会静默拒射。
		sim.player_assembly.mouse_world = InputSourcesScript.mouse_world_override \
			if InputSourcesScript.mouse_world_override.is_finite() \
			else get_global_mouse_position()
	# 选中只是"下一拳打谁"：失效的块（死了 / 超出 scope / 已有场在夺）每帧剔掉。
	if sim.duels != null and not hijack_sel.is_empty():
		hijack_sel = hijack_sel.filter(func(m):
			return is_instance_valid(m) and _is_hijackable(m) \
				and sim.duels.of_target(m).is_empty())
	# 悬停命中（0.0.6 `_update_hover_layer` 的输入）：不筛敌我，自己的模块也显示。
	_hover_module = _module_at(get_global_mouse_position(), false)
	_update_hover_layer()
	for c in sim.controllers:
		c.tick(delta)
	# 装配体逐帧物理步进：推力、摩擦、能力、地形触探全在 step_physics 里。
	# 漏掉这一步的表现就是"控制器收到了输入、车却一动不动"。
	sim.assemblies = sim.assemblies.filter(func(a): return is_instance_valid(a))
	for a in sim.assemblies:
		a.step_physics(delta)
	# 拔河读条：装配体步进之后推——链路质量、守方回拽读的都是这一帧的现状。
	# 断链 / 打满都在 `duels.tick` 里收场，漏这一步的表现是"按 K 有冲量、进度却不动"。
	if sim.duels != null:
		sim.duels.tick(delta)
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
		if k.physical_keycode == KEY_F3 or k.keycode == KEY_F3:
			if _vision != null:
				_vision.fog_enabled = not _vision.fog_enabled
		elif k.physical_keycode == KEY_X or k.keycode == KEY_X:
			# X 切换对空/对地（2026-12-22 用户定）：按键派发给玩家装配体上的
			# 全部能力，只有 can_aa 的武器会响应（单模式武器按了没效果）。
			if is_instance_valid(sim.player_assembly):
				sim.player_assembly.try_abilities(KEY_X)
		elif k.physical_keycode == KEY_U or k.keycode == KEY_U:
			_toggle_link()
		elif k.physical_keycode == KEY_F or k.keycode == KEY_F:
			_try_dock()
		elif k.physical_keycode == KEY_G or k.keycode == KEY_G:
			_try_undock()
		elif k.physical_keycode == KEY_K or k.keycode == KEY_K:
			_tap_intrusion()
		elif k.physical_keycode == KEY_ESCAPE or k.keycode == KEY_ESCAPE:
			InputSourcesScript.mouse_fire_held = false
			get_tree().change_scene_to_file(MENU_SCENE)


func _set_zoom(v: float) -> void:
	_zoom = clampf(v, 0.3, 2.5)
	if is_instance_valid(_cam):
		_cam.zoom = Vector2(_zoom, _zoom)


# ---------------------------------------------------------------- 电子战入口（U 建链 / K 连打）

## 指针下的模块。`foreign_only = true` 时跳过玩家自己的车（U 只能指敌人）。
## 按模块多边形逐块判，不用物理查询：模块之间不互相碰撞，射线拿不到"是哪一块"。
func _module_under_mouse(foreign_only := true):
	return _module_at(get_global_mouse_position(), foreign_only)


## 世界点 → 那一块模块（右键选中要能点自己的块，所以按点查而不是按鼠标查）。
## 模块多边形可能互相重叠（无线模块贴装在大车体上）：命中多块时取质心离点最近的那块，
## 否则先遍历到的车体永远盖住挂件，右键永远选不到无线模块。
func _module_at(at: Vector2, foreign_only := true):
	if sim == null:
		return null
	var best = null
	var best_d := INF
	for a in sim.assemblies:
		if not is_instance_valid(a):
			continue
		if foreign_only and a == sim.player_assembly:
			continue
		for m in a.modules:
			if not m.is_active():
				continue
			var inv: Transform2D = (a.global_transform * m.local_xform).affine_inverse()
			if Geometry2D.is_point_in_polygon(inv * at, m.def.polygon):
				var d: float = a.module_world_position(m).distance_squared_to(at)
				if d < best_d:
					best_d = d
					best = m
	return best


## 鼠标指示：悬停到模块时在指针旁写"模块名 + 归属 + 血量"（0.0.6 同款）。
## 归属看 `signal_source`（逻辑树写入者）：受控 = 我的写入者；敌方 = 别人的；
## 无写入者 = 失根游离；已失效 = 模块死了。打模块的时候要能看出"还差几发"。
func _update_hover_layer() -> void:
	if _hover_layer == null:
		return
	var m = _hover_module
	if m == null or not is_instance_valid(m) or m.def == null:
		if _hover_layer.text != "":
			_hover_layer.text = ""
			_hover_layer.jam = 0.0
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
		elif not is_instance_valid(sim.player_assembly) \
				or src != sim.player_assembly.controller_module:
			tag = "敌方"
	var hp_now := int(round(maxf(float(m.hp), 0.0)))
	var hp_max := int(round(maxf(float(m.def.hp), 0.0)))
	_hover_layer.text = "%s  ·  %s  ·  HP %d/%d" % [String(m.def.id), tag, hp_now, hp_max]
	_hover_layer.jam = clampf(float(m.jam), 0.0, 1.0)


# ---------------------------------------------------------------- 右键：选目标 / 停手 / 原右键

## 右键落点（0.0.6 阶段 53 冻结语义，优先级）：
##   ① 这块正在被夺 → 我在攻：提示不可取消；我在守：停手 / 接回（条子和进度留着，退出均摊分母）；
##   ② 可下手的块 → 加入 / 移出 `hijack_sel`（多选，按 K 时一并开打）；
##   ③ 都不是 → 交还既有雷达锁定 / 僚机指挥。
func _try_right_click(world_pos: Vector2) -> void:
	if sim == null or not is_instance_valid(sim.player_assembly) or sim.duels == null:
		return
	var p = sim.player_assembly
	var m = _module_at(world_pos, false)
	if is_instance_valid(m):
		var d = sim.duels.of_target(m)
		if not d.is_empty():
			if d["attacker"] == p:
				_set_hint("右键：%s 正在被我夺取 · 进攻不能取消" % String(m.def.id))
			else:
				var engaged: bool = sim.duels.toggle_defense(p, m)
				_set_hint("接回出力 · %s 的抵抗恢复" % String(m.def.id) if engaged
					else "已停手 · %s 不出抵抗、按 K 也不算（条子留着）" % String(m.def.id))
			return
		if _is_hijackable(m):
			if hijack_sel.has(m):
				hijack_sel.erase(m)
				_set_hint("取消 %s · 已选 %d 块" % [String(m.def.id), hijack_sel.size()])
			else:
				hijack_sel.append(m)
				_set_hint("选中 %s · 已选 %d 块（连打 K 同时开打，开打后不能取消）"
					% [String(m.def.id), hijack_sel.size()])
			return
	p.handle_click(m if is_instance_valid(m) else null)
	if not is_instance_valid(m) and p.handle_command_click(world_pos):
		_set_hint("指挥点 → (%.0f, %.0f)" % [world_pos.x, world_pos.y])


## 这块模块能不能被我右键选成进攻目标（0.0.6 `_is_hijackable`）：
## 活着 + 非 EMP/锁 + 不是我的人 + 在 `capture_scope` 内 + 有通道 + 我有黑客凭证。
func _is_hijackable(m) -> bool:
	if not is_instance_valid(m) or not m.is_active() or not m.is_live():
		return false
	if sim == null or sim.duels == null or sim.duels.is_locked(m):
		return false
	var p = sim.player_assembly
	if not is_instance_valid(p) or p.control_core() == null:
		return false
	var asm = m.assembly
	if is_instance_valid(asm) and asm.owner_root(m) == p.control_core():
		return false
	if not p.capture_scope.has(m):
		return false
	if asm != p and p.hack_capacity() <= 0.0:
		return false
	return _target_reachable(m)


## 通道：焊在自己车上的（强制对接）永远成立；远处的必须有一条**我发起的**活入侵链。
## 敌人的链路是单向的，不能反用（0.0.6 `_target_reachable`）。
func _target_reachable(m) -> bool:
	var asm = m.assembly
	if not is_instance_valid(asm):
		return false
	var p = sim.player_assembly
	if not is_instance_valid(p):
		return false
	if asm == p:
		return true
	return asm.has_intrusion_from(p) or _springboard_reachable(m)


## 跳板（B3/D2′）：判据在 sim 层（`DuelSet.springboard_ok`），视图只问一句——
## 开打资格、场续活、右键可达性用的是同一份，不会出现"能选却开不了场"。
func _springboard_reachable(m) -> bool:
	if sim == null or sim.duels == null or not is_instance_valid(sim.player_assembly):
		return false
	return sim.duels.springboard_ok(sim.player_assembly, m)


## U：无线 / 电子战的统一"就近 toggle"，**照 0.0.6 `_toggle_link` 原样搬**：
## 指针指着一台 → 对它下手；否则 → 离我最近的那台（带无线模块的，或我建过入侵链的）。
## 配对是"发起点 toggle 最近一个无线/黑客模块的状态"，不按类别排序——否则"靠近 B 建 B"
## 会变成"先撤掉更近的 A"。
func _toggle_link() -> void:
	if sim == null or not is_instance_valid(sim.player_assembly):
		return
	var p = sim.player_assembly
	var a = _assembly_under_mouse()
	if a != null and a != p:
		_toggle_link_with(a)
		return
	var target = _nearest_link_candidate()
	if target == null:
		_link_log("附近没有可操作的无线目标")
		return
	_toggle_link_with(target)


## 世界点 → 那一块模块所属的装配体（点空地返回 null）。
func _assembly_under_mouse():
	var m = _module_under_mouse()
	return null if m == null else m.assembly


## 最近的可操作对象：我建的链、已配对、空闲件、能入侵的车**一视同仁**，只按距离排。
func _nearest_link_candidate():
	var p = sim.player_assembly
	var best = null
	var best_d := INF
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == p or a.modules.is_empty():
			continue
		# 我建过链的也算候选——哪怕它的无线模块已经废了，这条关系仍然要能撤
		if a.wireless_module() == null and a.intrusion_from(p) == null:
			continue
		var d: float = p.global_position.distance_to(a.global_position)
		if d < best_d:
			best_d = d
			best = a
	return best


## 对某一台执行一次连 / 断（0.0.6 `_toggle_link_with` 的四支，语义一字不改）：
## ① 我建的入侵链 → 撤销；② 已配对 → 断开；③ 空闲无核件 → 配对（遥控驾驶）；
## ④ 有控制源 → 建强制入侵链（电子战），起手点固定为对方的无线模块（D2）。
func _toggle_link_with(a) -> void:
	var p = sim.player_assembly
	# D2 起手点 = 离我最近的那块无线端点（多端点车从靠近我的一块开打，不按表序取最左）
	var wl = a.wireless_module(p)
	# ① 我建的入侵链 → 撤销
	if a.intrusion_from(p) != null:
		_erase_my_intrusions(a)
		_link_log("已解除我方发起的入侵链路")
		return
	var mine = p.wireless_module()
	# ② 已经和我的无线模块配对 → 断开（配对是发起方的契约，只有发起方能主动解）
	if wl != null and mine != null and wl.get_state(&"peer", null) == mine:
		a.unpair_wireless()
		_link_log("已断开无线链路")
		return
	# ③ 空闲无核件 → 配对（配对完直接当车开，这是遥控驾驶，不是电子战）
	if wl != null and not a.has_control_source() and wl.get_state(&"peer", null) == null:
		if p.pair_wireless(wl):
			_link_log("已配对无线链路 · 可以遥控驾驶")
		else:
			_link_log("配对失败：对方的无线模块不可用")
		return
	# ④ 有控制源（核心 / 正常配对遥控）→ 建强制入侵链（D11，跳板）
	if sim.duels == null:
		return
	if p.hacker_power() <= 0.0:
		_link_log("没有黑客模块：建不了渗透信道（只能防守）")
		return
	if wl == null:
		_link_log("这台车没有可用的无线模块")
		return
	var d: float = p.global_position.distance_to(a.global_position)
	if d > LINK_PICK_RANGE:
		_link_log("太远了（%.0f / %.0f）：开近一点再按 U" % [d, LINK_PICK_RANGE])
		return
	var why := String(sim.duels.check_open(p, wl, IntrusionRulesScript.CHANNEL_WIRELESS))
	if not why.is_empty():
		_link_log(why)
		return
	# U 只建渗透信道（单向，不直接开打）——D2 起手点固定为对方无线模块，
	# 并把它放进选中集，接下来按 K 开第一场；右键再多选别的 scope 目标。
	a.add_intrusion(p, wl, 1.0)
	# 0.0.6 原样（2026-12-25 核对 4555 行）：`capture_scope = [wl]` 整包覆盖，
	# 不做累积——scope 的常规内容归夺取后的 frontier 重算（`_capture` 4422 行）。
	p.capture_scope = [wl]
	hijack_sel = [wl]
	_link_log("入侵链路已建立 · 右键选目标 / 连打 K 推进 · 再按 U 解除")


## 撤销**我**打在某台车上的那条入侵关系。别的关系（别人的、它打我的）一概不动。
func _erase_my_intrusions(a) -> void:
	var p = sim.player_assembly
	var entry = a.intrusion_from(p)
	if entry == null:
		return
	a.intrusions.erase(entry)
	# D8/D11.3 断链回原主：夺取边不再有入侵依据，重建时按物理邻接溯回原树。
	a.refresh_links()
	# 0.0.6 原样（2026-12-25 核对 4570 行）：D2′ 信道断 → 攻击 fail、Scope 整包清空。
	if is_instance_valid(p):
		p.capture_scope = []
	hijack_sel = hijack_sel.filter(func(m):
		return is_instance_valid(m) and m.assembly != a)
	# 读条跟着散场：这一台的场全部关掉
	if sim.duels != null:
		for d in sim.duels.duels.duplicate():
			var t = d["target"]
			if t != null and is_instance_valid(t) and t.assembly == a and d["attacker"] == p:
				sim.duels.close(t)


## U/K 的日志：屏幕上留一句，控制台也留一行——排查"按了没反应"先看输出面板。
func _link_log(msg: String) -> void:
	print("[link] ", msg)
	_set_hint("U：%s" % msg, 3.0)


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

## 两块装配体的表面间隙：模块多边形顶点两两求最近距离（0.0.6 `_surface_gap` 原样）。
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


## 对接候选（0.0.6 `_docking_candidates`）：无活跃核心、非遥控、非空壳的装配体。
func _docking_candidates() -> Array:
	var out: Array = []
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == sim.player_assembly:
			continue
		if a.remote_host != null or a.modules.is_empty() or a.has_active_core():
			continue
		out.append(a)
	return out


## 这台车上有没有一块还活着、还归它出的捕获模块（0.0.6 `_has_capture` 原样）。
func _has_capture(asm) -> bool:
	for e in asm.abilities:
		if not (e["ability"] is AbilitiesScript.Capture):
			continue
		if e["module"].is_live() and asm.owns_module(e["module"]):
			return true
	return false


## 游离片段对接的目标（0.0.6 `_orphan_dock_target` 原样）：贴着玩家、且**贴住的那块
## 沿 connected_by 上溯找不到活核心**的有核敌车。判据只有这一条：被 EMP 打瘫、
## 或上游被打瘫/打掉而自成游离段的，都算无写入者。不需要再单独认 emp_effect。
func _orphan_dock_target():
	var best_foe = null
	var best_d := 60.0
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == sim.player_assembly or a.modules.is_empty():
			continue
		if not a.has_active_core():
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


## F：对接三档（0.0.6 `_try_dock` 原样，去掉内容层屏蔽分支——本视图没有这个概念）。
func _try_dock() -> void:
	if sim == null or not is_instance_valid(sim.player_assembly):
		return
	var p = sim.player_assembly
	# 核心被 disable 之后既不能发起对接，也不能强制对接（controlled 已为假）
	if not p.controlled:
		_set_hint("F：你的核心已经瘫痪，无法对接")
		return
	# ① 常规对接：先找无核散件，旁边既有散件又有敌车时 F 还是捡散件（不改原有手感）
	var best = null
	var best_d := 60.0
	for d in _docking_candidates():
		var dist: float = _surface_gap(p, d)
		if dist < best_d:
			best_d = dist
			best = d
	if best != null:
		var n: int = best.modules.size()
		if sim.bake.merge(p, best):
			sim.assemblies.erase(best)
			_set_hint("F：已合并 %d 个模块" % n)
		else:
			_set_hint("F：合并被拒绝")
		return
	# ② 游离片段对接（C1）：贴住「自己已经没有写入者」的那段，普通车也能焊上并当场占有；
	# 可夺取候选 = 游离树的物理邻接中尚未夺取的节点（frontier）。它不需要捕获模块。
	var emp_foe = _orphan_dock_target()
	if emp_foe != null:
		var en: int = emp_foe.modules.size()
		if sim.bake.merge(p, emp_foe, true, null, true):
			sim.assemblies.erase(emp_foe)
			p.capture_scope = p.capture_frontier()
			hijack_sel = p.capture_scope.duplicate()
			_set_hint("F：游离片段对接 %d 个模块 · 无写入者的那一段已归你 · 右键选物理邻接的敌方节点连打 K" % en)
		else:
			_set_hint("F：游离片段对接被拒绝")
		return
	# ③ 强制对接：贴着的是别人还在开的车。捕获模块资格 + 捕获模块自己的空闲面对准它。
	var foe = null
	var foe_d := 60.0
	for a in sim.assemblies:
		if not is_instance_valid(a) or a == p or a.modules.is_empty():
			continue
		if not a.has_active_core():
			continue
		var gap: float = _surface_gap(p, a)
		if gap < foe_d:
			foe_d = gap
			foe = a
	if foe == null:
		_set_hint("F：附近没有可对接的装配体")
		return
	# 强制对接是**捕获模块**的职责；黑客模块只能远程入侵（U），不能硬接。
	if not _has_capture(p):
		_set_hint("F：强制对接需要捕获模块（黑客模块只能远程入侵）")
		return
	# 装了捕获模块还不够：接口长在模块表面上，必须让**捕获模块自己那一面**去贴对方。
	if not sim.bake.can_force_dock(p, foe):
		_set_hint("F：换一面——只有捕获模块自己的空闲面对准它，才能强制对接")
		return
	var fn: int = foe.modules.size()
	if sim.bake.merge(p, foe, true):
		sim.assemblies.erase(foe)
		# §16 D2 起手点不许跳：初始可夺候选 = 被贴住的那块（merge 里已写进 capture_scope）。
		hijack_sel = p.capture_scope.duplicate()
		_set_hint("F：强制对接 %d 个模块 · 只能夺贴住的那一块（连打 K）" % fn)
	else:
		_set_hint("F：强制对接被拒绝（附近没有能落边的接缝或对方没有活核心）")


## G：解除最近一次合并进来的**整组**（严格后进先出，0.0.6 `_try_undock` 原样；
## 0.0.6 里的导弹锁定发射分支不搬——导弹内容还没进数据层，搬过来也是死代码）。
func _try_undock() -> void:
	if sim == null or not is_instance_valid(sim.player_assembly):
		return
	var p = sim.player_assembly
	if p.dock_groups.is_empty():
		_set_hint("G：没有可解除的模块")
		return
	# 对接是发起方的契约：被并进来的一方解不开（对手也一样，反之亦然）。
	if not p.dock_by.is_empty() and p.dock_by.back() != p.controller_module:
		_set_hint("G：这份对接不是你发起的，你解不开")
		return
	# 发起方的核心被 disable 之后契约锁死：拆不开，也不能再对接新的
	if not p.controlled:
		_set_hint("G：你的核心已经瘫痪，接头锁死，解不开")
		return
	var n: int = p.dock_groups.back().size()
	var nb = sim.bake.undock_last(p)
	if nb != null:
		sim.assemblies.append(nb)
		if p.last_released > 0:
			_set_hint("G：已解除 %d 个模块（%d 路输入已恢复默认）" % [n, p.last_released])
		else:
			_set_hint("G：已解除 %d 个模块" % n)
	else:
		_set_hint("G：解除失败")


## K：连打。按下那一帧先把右键多选的目标全部开成场并清空选中（0.0.6 `_hijack_step`），
## 然后给**所有我参与的场**各推一下（攻方推进 / 守方回顶），每场按 1/n 均摊算力。
## 选中是"下一拳打谁"，对抗是"正在打什么"——两件事分开，开打后右键取消不了。
func _tap_intrusion() -> void:
	if sim == null or sim.duels == null or not is_instance_valid(sim.player_assembly):
		return
	var p = sim.player_assembly
	var opened := 0
	for m in hijack_sel.duplicate():
		if not is_instance_valid(m) or not _is_hijackable(m):
			continue
		var ch: StringName = IntrusionRulesScript.CHANNEL_CAPTURE \
			if m.assembly == p else IntrusionRulesScript.CHANNEL_WIRELESS
		var why := String(sim.duels.check_open(p, m, ch))
		if why.is_empty() and not sim.duels.open(p, m, ch).is_empty():
			opened += 1
		elif not why.is_empty():
			_set_hint("K：%s" % why)
	hijack_sel.clear()
	var tapped := 0
	for d in sim.duels.duels.duplicate():
		var t = d["target"]
		if t != null and is_instance_valid(t) and sim.duels.tap(p, t):
			tapped += 1
	if tapped == 0 and opened == 0:
		_set_hint("K：没有正在拔河的模块（右键选目标或按 U 建链）")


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
	var xf: Transform2D = p.global_transform * m.local_xform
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
		end = _first_stop(muzzle, dir, max_d, z_of)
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
	var xf: Transform2D = p.global_transform * m.local_xform
	var muzzle: Vector2 = xf * w.muzzle_offset
	var dir: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
	var aim: Vector2 = p.mouse_world
	if not aim.is_finite():
		aim = get_global_mouse_position()
	var dist: float = (aim - muzzle).dot(dir)
	if dist < 1.0:
		return
	var aim_point: Vector2 = muzzle + dir * dist
	var z0: float = TerrainRulesScript.height_at(sim.nature, p.global_position) \
		+ TerrainRulesScript.chassis_eye(p.chassis)
	var z1: float = TypesScript.H_SKY if w.aa \
		else TerrainRulesScript.height_at(sim.nature, aim_point)
	var slope: float = (z1 - z0) / dist
	var end := _first_stop(muzzle, dir, dist,
		func(s: float) -> float: return z0 + slope * s)
	_direct_aim = {"muzzle": muzzle, "aim": aim_point, "end": end, "aa": w.aa}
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


## 沿投影线找弹道实际终点。两道拦截按先后取近者：
## 先解"第一道挡路的墙"（射线 + 排除表，v0.0.6 语义），再沿弹道采样地形
## 高度场找撞面点（C6 撞面即炸），谁先到红线就停在谁。
## `z_of(s)` = 弹道在水平距离 s 处的绝对高度（榴弹传弧线、直射传剖面直线）。
func _first_stop(from: Vector2, dir: Vector2, max_dist: float,
		z_of: Callable) -> Vector2:
	var wall_dist := max_dist
	var space := get_world_2d().direct_space_state
	if space != null:
		var pos := from
		var remain := max_dist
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
	# 地形高度场步进采样：撞面即炸。8px 步长对 75px 宽的通行区/崖沿足够密。
	var reach := minf(max_dist, wall_dist)
	var s := 8.0
	while s < reach:
		var pnt: Vector2 = from + dir * s
		if z_of.call(s) <= TerrainRulesScript.height_at(sim.nature, pnt):
			return pnt
		s += 8.0
	if wall_dist < max_dist:
		return from + dir * wall_dist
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
			var h: float = sim.nature.height_at(Vector2(x + GROUND_STEP * 0.5,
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


func _draw() -> void:
	for cell in _ground_cells:
		draw_rect(cell["r"], cell["col"], true)
	# 淡网格：300px 一格，跟战略图"一格 = 一个战术关"的尺度对齐
	var gx := _bounds.position.x
	while gx <= _bounds.end.x:
		draw_line(Vector2(gx, _bounds.position.y), Vector2(gx, _bounds.end.y),
			C_GRID, 1.0)
		gx += 300.0
	var gy := _bounds.position.y
	while gy <= _bounds.end.y:
		draw_line(Vector2(_bounds.position.x, gy), Vector2(_bounds.end.x, gy),
			C_GRID, 1.0)
		gy += 300.0
	for r in _low_rects:
		draw_rect(r, C_LOW, true)
		draw_rect(r, Color(1.0, 1.0, 1.0, 0.10), false, 1.5)
	draw_rect(_bounds, C_BOUNDS, false, 2.0)
	# 瞄准预览：白线 = 意图（炮口 → 鼠标投影），红线 = 弹道实际终点（障碍拦截线）
	var preview := _howitzer_aim if not _howitzer_aim.is_empty() else _direct_aim
	if not preview.is_empty():
		var muzzle: Vector2 = preview["muzzle"]
		var aim_pt: Vector2 = preview["aim"]
		var end_pt: Vector2 = preview["end"]
		draw_line(muzzle, aim_pt, Color(1.0, 1.0, 1.0, 0.35), 2.0)
		draw_line(muzzle, end_pt, Color(1.0, 0.32, 0.28, 0.9), 2.0)
		draw_circle(end_pt, 7.0, Color(1.0, 0.32, 0.28, 0.22))
		draw_arc(end_pt, 7.0, 0.0, TAU, 20, Color(1.0, 0.32, 0.28, 0.95), 2.0)


## 悬浮指示层（0.0.6 HoverLayer，z=100 顶层）：两件事——
##   ① 指针旁的悬停标签（模块名 · 归属 · HP + 干扰条），内容由 arena 每物理帧更新；
##   ② **全场**跨刚体无线配对的绿色虚线箭头（0.0.6 `_draw` 2380-2413）：
##      不只是玩家可达的那些——"母舰 ↔ 无人机"这种与自己无关的配对也必须看得见，
##      否则读不出对方是不是靠遥控驱动机（57-F7 跳板场景尤其致命——
##      看不到那条配对就不知道从哪儿跳）。方向 = 发起方。
class HoverLayer extends Node2D:
	var game = null
	var text := ""
	var jam := 0.0

	func _ready() -> void:
		z_index = 100

	func _process(_delta: float) -> void:
		# 每帧重绘：箭头端点跟着车动、归属标签跟着归属变，没有便宜的"脏了才画"判据。
		queue_redraw()

	func _draw() -> void:
		if game == null or not is_instance_valid(game) or game.sim == null:
			return
		_draw_pairing_arrows()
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

	## 全场无线配对箭头（0.0.6 原样）：绿色虚线，方向取发起方（`peer_initiator`），
	## 量程外的配对不画（那种配对按 D9′ 本来就活不过下一帧）。
	func _draw_pairing_arrows() -> void:
		var seen := {}
		for b in game.sim.assemblies:
			if not is_instance_valid(b):
				continue
			for m in b.modules:
				# 0.0.6 `_draw_link_arrows` 原样：只认 is_active——EMP 打满的无线
				# 模块当帧不画（干扰只是暂时的，配对结构由 _prune_dead_peers 的
				# is_live 判据保住，干扰退去箭头原样回来）。箭头永远锚在
				# m ↔ m.peer 两块真实无线/黑客模块之间，不做任何重选。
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
				# 方向取发起方；没有标记的老配对按"m 这一侧发起"处理
				var from_m = m
				var to_m = peer
				if not bool(m.get_state(&"peer_initiator", true)):
					from_m = peer
					to_m = m
				_dashed_arrow(
					from_m.assembly.module_world_position(from_m),
					to_m.assembly.module_world_position(to_m),
					Color(0.45, 0.95, 0.60, 0.80))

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
