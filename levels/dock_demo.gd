extends Node2D

## 「第七码头」概念示例关：一关三区，兼做教学局。
## 这里只做"内容装配 + 流程判定"：所有物体都由 DemoDefs 的现有预设拼出来，
## 不新增机制、不改物理。材质与光放在 S3，这一版先用几何占位。
##
## 教学节奏：压矮障碍 → 看见锥形视野 → 切对空 → 绕后/捡散件 → 打核心带组件 → 撤离。
## 数值刻意放松（扫描半径、开火间隔、重炮台血量都比测试场低），第一次玩能活着学完。

var host = null
var bake = null

var _sentries: Array = []       # 会累计暴露的炮台（哨戒 / 守望 / 增援）
var _heavies: Array = []        # 重炮台：不累计暴露，只做压制
var _target_asm = null          # 目标组件（有核：先打掉核心，整块才可对接）
var _target_modules: Array = [] # 目标组件的模块对象，用来判断"被带走"还是"被打没"
var _pickup_asm = null          # 场边散件（无核，可直接捡）
var _air_asm = null             # 空中无人机：只有对空模式的弹能打到

var _exposed := 0.0
var _elapsed := 0.0
var _state := 0                 # 0 进行中 / 1 成功 / 2 失败
var _fail_reason := ""
var _reinforced := false
var _pulse := 0.0

var _task_label: Label = null   # 任务指引单独一行，永远不被其它提示覆盖

## 阶段 26 调试场景的样本引用与自检状态
var _dock_paired = null
var _dock_free = null
var _dock_last := ""

const EXIT_POS := Vector2(1420.0, 0.0)
const EXIT_RADIUS := 80.0
const TARGET_POS := Vector2(1320.0, 0.0)
const REINFORCE_AT := 8.0

## 调试开关：只留两台墙后重炮，用来测"被发现 → 同时挨两种弹 → 半路拦截"。
## 关掉（改 false）即恢复完整关卡。
const DEBUG_HOWITZER_TEST := false

## 调试开关：阶段 26「无线配对与对接豁免」。
## 三个样本并排：已配对件 / 自由散件 / 玩家自带的盾，
## 用来自检"配对成功 ⇔ 链路占用 ⇔ 不可对接"这三条是否同步。
const DEBUG_DOCK_TEST := true

## 调试场景里两台重炮的探测/射程：**必须一致**。
## 加农炮弹速 700，比榴弹的 650 更快，同样的距离下留给近防塔的提前量更少——
## 所以它不能比榴弹炮打得近，否则出场就贴脸，根本来不及拦。
const HEAVY_VISION := 1300.0


func setup(h) -> void:
	host = h
	bake = h.bake
	_build_task_label()
	# 自动拦截塔：近防炮 + 只认榴弹的火控合成一体，装在车尾。
	# 它只打飞行中的榴弹，玩家只管用半自动炮打点目标。
	if host._install_on_player(DemoDefs.ciws_turret(), Vector2(-46.0, 0.0)) == null:
		print("[ciws] 车尾装不上，检查车身几何")
	if DEBUG_HOWITZER_TEST:
		# 调试期先拆掉盾：盾挂在车身两侧，会挡住近防塔的出弹口
		for s in host._shield_asms:
			if is_instance_valid(s):
				s.queue_free()
		host._shield_asms.clear()
		_test_player_tough()
		_build_howitzer_test()
	elif DEBUG_DOCK_TEST:
		_test_player_tough()
		_build_dock_test()
	else:
		_build_terrain()
		_spawn_enemies()
		_spawn_pickup()
		_spawn_air()
		# 目标件放在调试场景里正好挡在炮口前面，所以只在正式关卡里生成
		_spawn_target()
	host._hint = "WASD 移动 · 左键开火 · X 切对空 · F 对接 · U 配对 · V 盾 · Enter 重开"
	_refresh_task()


## 调试期不死：只拉血量，装甲保持原样，便于反复观察弹道。
func _test_player_tough() -> void:
	var p = host.player_assembly
	if not is_instance_valid(p):
		return
	for m in p.modules:
		m.def.hp = 1.0e6


## 调试场景：玩家右侧远处并排两台紫炮（没有掩体）——
## 一台抛榴弹（带高度，近防要切对空弹），一台平射穿甲弹（快、贴地）。
## 摆在 1400 外、视野 1300：玩家往右开进去，正好在探测圈最外缘被发现，
## 两台同时开火，用来看近防塔能不能在最大距离上把两种弹都拦下来。
func _build_howitzer_test() -> void:
	var lobber = _spawn_heavy(Vector2(1400.0, -150.0), PI)
	_tune_vision(lobber, HEAVY_VISION)
	# 抛射要够得着 1400：最大抛射距离 = v0²/g，1150 对应 1653，留出余量。
	for ab in lobber.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.bullet_speed = 1150.0
	_heavies.append(lobber)
	var gunner = _spawn_heavy(Vector2(1400.0, 150.0), PI)
	_tune_vision(gunner, HEAVY_VISION)
	for ab in gunner.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.lob = false
			ab.bullet_def = DemoDefs.shell_heavy()
			ab.bullet_speed = 700.0
	_heavies.append(gunner)


## 把一台炮台的探测与射程同时拉到指定距离（视野和射程一致）。
func _tune_vision(asm, r: float) -> void:
	for ab in asm.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.scan_radius = r
			ab.range_max = r


## 每帧自检：`remote_host` 是每帧派生的缓存（`step_physics` 里刷新），
## 所以不能在 setup 里立刻读，得等控制源刷新过一轮；只在结果变化时打印。
func _dock_selfcheck() -> void:
	var cands: Array = host._docking_candidates()
	var shield_hit := false
	for s in host._shield_asms:
		if cands.has(s):
			shield_hit = true
	var line := "[dockcheck] 候选=%d · 已配对件入选=%s · 自由件入选=%s · 盾入选=%s" % [
		cands.size(),
		str(is_instance_valid(_dock_paired) and cands.has(_dock_paired)),
		str(is_instance_valid(_dock_free) and cands.has(_dock_free)),
		str(shield_hit),
	]
	if line != _dock_last:
		_dock_last = line
		print(line)


# ---------------------------------------------------------------- 阶段 26 调试场景

## 三样本并排 + 一台低血"上游核心"。判据只有一条：
## **配对中的件绝不能出现在 `_docking_candidates()` 里。**
## 上游核心活着 = 链路有效；把它打掉 = 链路自然失效、该件应恢复可对接。
func _build_dock_test() -> void:
	var hub_core := DemoDefs.spar_core()
	hub_core.hp = 6.0
	hub_core.armor = 4.0
	var hub = bake.spawn_component([
		{"def": hub_core, "xform": Transform2D(0.0, Vector2(-20.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(20.0, 0.0)), "faction": Types.Faction.HOSTILE},
	])
	hub.position = Vector2(520.0, 0.0)
	hub.controller_module = hub.modules[0]
	host.assemblies.append(hub)

	# 样本 1：装甲 + 无线，peer 指向上游的无线模块 → 链路占用 → 不可对接
	var paired = _spawn_wireless_sample(Vector2(150.0, -90.0))
	var pw = paired.wireless_module()
	if pw != null:
		pw.set_state(&"peer", hub.wireless_module())

	# 样本 2：两片装甲，无核无无线 → 应该能整块捡走
	var free = bake.spawn_component([
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(-20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	])
	free.position = Vector2(150.0, 90.0)
	host.assemblies.append(free)

	# 样本 3 就是玩家自己身上的两块盾，不用另建
	_dock_paired = paired
	_dock_free = free


func _spawn_wireless_sample(pos: Vector2):
	var asm = bake.spawn_component([
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(-20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	])
	asm.position = pos
	host.assemblies.append(asm)
	return asm


# ---------------------------------------------------------------- HUD

## 任务指引独立成一个标签：主 HUD 那串读数每帧重写、提示行也会被增援之类的消息顶掉，
## 只有这里保证"现在该干什么"永远看得见。
func _build_task_label() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 2
	host.add_child(layer)
	_task_label = Label.new()
	_task_label.position = Vector2(16.0, 548.0)
	_task_label.add_theme_font_size_override("font_size", 20)
	_task_label.add_theme_color_override("font_color", Color(0.93, 0.96, 1.0, 0.95))
	_task_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.85))
	_task_label.add_theme_constant_override("shadow_offset_x", 1)
	_task_label.add_theme_constant_override("shadow_offset_y", 1)
	layer.add_child(_task_label)


func _refresh_task() -> void:
	if _task_label == null:
		return
	if DEBUG_HOWITZER_TEST:
		_task_label.text = "调试：往右开进视野圈（1300）→ 榴弹 + 加农炮同时开火 → 看近防塔拦截\n累计暴露 %.1fs" % _exposed
		return
	if DEBUG_DOCK_TEST:
		_task_label.text = "阶段 26：样本在 (150,±90) · 上游核心 (520,0) 血 6\nF 对接 / U 配对 · 判据：已配对件不能出现在对接候选里"
		return
	if _state == 1:
		_task_label.text = "★ 任务完成 · 评级 %s · 暴露 %.1fs · 用时 %.0fs\n按 Enter 重开" % [
			_rating(), _exposed, _elapsed
		]
		return
	if _state == 2:
		_task_label.text = "✕ 任务失败 · %s · 暴露 %.1fs\n按 Enter 重开" % [_fail_reason, _exposed]
		return
	_task_label.text = "%s\n用时 %.0fs · 累计暴露 %.1fs" % [_objective_line(), _elapsed, _exposed]


## 分步指引：按"人在哪、目标什么状态"给下一步，不做成固定文案。
func _objective_line() -> String:
	var p = host.player_assembly
	if not is_instance_valid(p):
		return "✕ 载具损毁"
	if _carried_by_player(p):
		return "⑤ 撤到东侧绿圈 —— 带着组件进圈就算完成"
	if not is_instance_valid(_target_asm) or _target_asm.modules.is_empty():
		return "目标组件已损毁，按 Enter 重开"
	if _target_core_alive() and p.global_position.distance_to(_target_asm.global_position) < 260.0:
		return "③ 打掉目标组件的核心（红圈标记那台）"
	var x: float = p.global_position.x
	if x < 400.0:
		# 慢速段只教"压过去"，唯一的活靶是空中那台（它不会还手）
		return "① 往东走：这段路慢，但没有火力。空中无人机按 X 切对空再打"
	if x < 600.0:
		return "② 厂房只有南北两道门；守望塔背对北门，从背后摸过去"
	if x < 860.0:
		return "② 出门就是两侧交叉火力：按 V 把盾合拢成尖顶，顶着冲过去"
	if x < 1100.0:
		return "③ 那台重炮有掩体挡着正面：别硬顶，从侧翼绕过去"
	if _target_core_alive():
		return "③ 打掉目标组件的核心（红圈标记那台，打黄点）"
	return "④ 靠近目标按 F，整块带走"


# ---------------------------------------------------------------- 场地

## 三个区。原则只有一条：**难度不叠加**。
## 路难走的地方不安排火力，有火力的地方一定留得出机动空间。
##   A 压载带：慢 = 安全。出生点正前方一条横贯的矮障碍带，一个会打的敌人都没有。
##   B 厂房双门：从背后接近守望塔（锥形视野的教学），出门才是侧翼交叉火力——
##     这一段是给"盾合拢成尖顶"用的冲锋段。
##   C 核心舱：掩体后的榴弹重炮（逼你绕后）+ 目标件近卫。这里是唯一的难度峰值。
func _build_terrain() -> void:
	# A 压载带：两侧只用低矮围挡标出场地边界，不做成隧道——窄和慢不能同时加在玩家身上
	host._add_wall(Vector2(150.0, -300.0), Vector2(360.0, 40.0))
	host._add_wall(Vector2(150.0, 300.0), Vector2(360.0, 40.0))
	host._add_low_obstacle(Vector2(260.0, 0.0), Vector2(260.0, 420.0))
	# B 厂房正面：一堵墙 + 南北两道 80px 的门。门窄，但门外是开阔地
	host._add_wall(Vector2(620.0, 0.0), Vector2(60.0, 300.0))
	host._add_wall(Vector2(620.0, -320.0), Vector2(60.0, 180.0))
	host._add_wall(Vector2(620.0, 320.0), Vector2(60.0, 180.0))
	# C 掩体：只挡重炮台正西方向。正面硬顶会被压制，绕到侧后才打得着它
	host._add_wall(Vector2(1030.0, -190.0), Vector2(240.0, 40.0))


# ---------------------------------------------------------------- 敌人

func _spawn_enemies() -> void:
	# A：过带之后才会进射程的弱炮。血 12 甲 8，一炮点掉——
	# "压载带上被打"是最糟糕的组合：又慢又要打，所以它 240 的射程刚好够不到带尾。
	var dud_def := DemoDefs.enemy_turret()
	dud_def.id = &"enemy_dud"
	dud_def.hp = 12.0
	dud_def.armor = 8.0
	dud_def.color = Color(0.78, 0.46, 0.30)
	for ab in dud_def.abilities:
		if ab is Abilities.TurretAI:
			ab.use_radar = true
			ab.scan_radius = 240.0
			ab.scan_interval = 0.8
			ab.fire_interval = 3.2
			ab.bullet_speed = 480.0
	_sentries.append(_spawn_one(dud_def, Vector2(540.0, 210.0), PI))

	# B：守望塔背对北门。背面接近安全——这是"锥形视野"的第一课
	var watcher = _spawn_one(DemoDefs.enemy_watcher(), Vector2(780.0, -260.0), 0.0)
	_tune(watcher, 320.0, 0.6, 1.8, 650.0)
	for ab in watcher.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.patrol_speed_deg = 8.0
	_sentries.append(watcher)
	# B：侧翼交叉火力。两台都压到 300 射程，够不到厂房内部——
	# 也就是说"出门前安全，出门后同时挨两边"，这一段用盾合拢冲过去
	for y in [-250.0, 250.0]:
		var flank = _spawn_one(DemoDefs.enemy_sentry(), Vector2(940.0, y), PI)
		_tune(flank, 280.0, 0.6, 1.8, 650.0)
		_sentries.append(flank)

	# C：掩体后的重炮台 + 目标件近卫。两种火力距离不同，不会同时压上来
	_heavies.append(_spawn_heavy(Vector2(1150.0, -300.0), PI))
	var s3 = _spawn_one(DemoDefs.enemy_sentry(), Vector2(1240.0, 180.0), PI)
	_tune(s3, 260.0, 0.6, 1.8, 650.0)
	_sentries.append(s3)


## 教学局的炮台统一调软：扫描慢一点、开火慢一点、弹速低一点。
## 弹速同时决定撞击伤害（伤害来自动量），所以压低弹速比改血量更直观。
func _tune(asm, radius: float, scan_interval: float, fire_interval: float, bullet_speed: float) -> void:
	for ab in asm.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.scan_radius = radius
			ab.scan_interval = scan_interval
			ab.fire_interval = fire_interval
			ab.bullet_speed = bullet_speed


## 重炮台：壳沿用 enemy_turret，只换血/甲/弹种与射程。
## 血 70 / 甲 35：轻甲车正面也打得动，不至于逼玩家只能走一条路。
func _spawn_heavy(pos: Vector2, rot: float):
	var d := DemoDefs.enemy_turret()
	d.id = &"enemy_heavy"
	d.hp = 70.0
	d.armor = 35.0
	d.color = Color(0.66, 0.34, 0.72)
	for ab in d.abilities:
		if ab is Abilities.TurretAI:
			ab.use_radar = true
			ab.scan_radius = 460.0
			ab.scan_interval = 0.6
			ab.noise_window = 2.0
			ab.fire_interval = 4.0
			# 榴弹 + 抛射：按距离解高低角，能越过墙砸落点；血只有 2，可以在半路打掉。
			# 看不见你、但听到枪声时照样隔墙抛——掩体挡视线，不挡弹道。
			ab.bullet_def = DemoDefs.grenade()
			ab.bullet_speed = 650.0
			ab.lob = true
			ab.range_max = 850.0
	return _spawn_one(d, pos, rot)


## 空中无人机：AIR 层的静止目标。对地弹从它下面穿过去，只有 X 切到对空才打得到。
func _spawn_air() -> void:
	_air_asm = bake.spawn_component([{
		"def": DemoDefs.air_drone(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}])
	_air_asm.position = Vector2(380.0, -160.0)
	_air_asm.controller_module = _air_asm.modules[0]
	host.assemblies.append(_air_asm)


# ---------------------------------------------------------------- 可交互物

## 场边散件：重炮 + 装甲板，没有核心 —— 靠近按 F 就能整块捡走。
func _spawn_pickup() -> void:
	_pickup_asm = bake.spawn_component([
		{"def": DemoDefs.weapon_heavy(), "xform": Transform2D(0.0, Vector2(-24.0, 0.0)), "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(24.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	])
	_pickup_asm.position = Vector2(720.0, 120.0)
	host.assemblies.append(_pickup_asm)


## 目标组件：核心 + 装甲板，有核 —— 现在是一台待机机器，不能直接对接。
## 教学局把核心压到 18 血 / 6 甲：机炮扫几发就能打掉，不用来回磨。
func _spawn_target() -> void:
	var core := DemoDefs.spar_core()
	core.hp = 18.0
	core.armor = 6.0
	_target_asm = bake.spawn_component([
		{"def": core, "xform": Transform2D(0.0, Vector2(-22.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(22.0, 0.0)), "faction": Types.Faction.HOSTILE},
	])
	_target_asm.position = TARGET_POS
	host.assemblies.append(_target_asm)
	# 记下模块对象本身：对接时它们被并进玩家，打爆时被析构。
	# 用"这两个对象还在不在玩家身上"判断有没有带走，比数模块数可靠。
	_target_modules = _target_asm.modules.duplicate()


# ---------------------------------------------------------------- 每帧

func tick(delta: float) -> void:
	_pulse += delta
	if _state != 0:
		_refresh_task()
		queue_redraw()
		return
	_elapsed += delta
	_tick_exposure(delta)
	if DEBUG_DOCK_TEST:
		_dock_selfcheck()
	# 调试场景只测单一机制：不派增援、不判胜负，免得弹窗和第三台炮打断观察
	if not (DEBUG_HOWITZER_TEST or DEBUG_DOCK_TEST):
		_tick_reinforce()
		_check_result()
	_refresh_task()
	queue_redraw()


## 暴露：任意一台炮台（哨戒 / 守望 / 重炮台）锁着玩家就计时。
## 之前只统计哨戒，玩家被墙后重炮台压着打时读数一直是 0——"被看见"这件事
## 不该取决于看见你的那台炮台叫什么名字。
func _tick_exposure(delta: float) -> void:
	for a in _sentries + _heavies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		for ab in a.modules[0].def.abilities:
			if ab is Abilities.TurretAI and ab.is_locked():
				_exposed += delta
				return


## 暴露累计到 8 秒 → 派一台增援（教学局只加一台，不判负）。
func _tick_reinforce() -> void:
	if _reinforced or _exposed < REINFORCE_AT:
		return
	_reinforced = true
	var s = _spawn_one(DemoDefs.enemy_sentry(), Vector2(700.0, -120.0), PI)
	_tune(s, 300.0, 0.6, 1.8, 650.0)
	_sentries.append(s)


func _check_result() -> void:
	var p = host.player_assembly
	if not is_instance_valid(p):
		_finish(2, "载具损毁")
		return
	var carried := _carried_by_player(p)
	if not carried and (not is_instance_valid(_target_asm) or _target_asm.modules.is_empty()):
		_finish(2, "目标组件被打没了")
		return
	if not carried:
		return
	var pos: Vector2 = p.global_transform * p.center_of_mass
	if pos.distance_to(EXIT_POS) < EXIT_RADIUS:
		_finish(1, "")


## 带走判定：目标组件的任一模块已经出现在玩家身上，就算带走。
func _carried_by_player(p) -> bool:
	for m in _target_modules:
		if p.modules.has(m):
			return true
	return false


func _target_core_alive() -> bool:
	if not is_instance_valid(_target_asm):
		return false
	for m in _target_asm.modules:
		if m.def.is_core and m.state == Types.State.ACTIVE:
			return true
	return false


func _finish(state: int, reason: String) -> void:
	_state = state
	_fail_reason = reason
	host._hint = ""
	_refresh_task()


func _rating() -> String:
	if _exposed <= 0.05:
		return "S"
	if _exposed <= 3.0:
		return "A"
	if _exposed <= 8.0:
		return "B"
	return "C"


# ---------------------------------------------------------------- 绘制

## 画三样东西：撤离圈、目标标记、以及**所有炮台的视野**。
## 视野必须画出来：玩家要靠"锥形/整圆 → 背后安全"来决策，
## 只靠开火暴露去猜，第一次玩的人根本不知道自己在谁的视线里。
func _draw() -> void:
	_draw_exit()
	_draw_cones()
	_draw_links()
	_draw_target()
	_draw_hint_arrow()


## 无线配对：两块无线模块之间拉一条直线段。
## 只在**一端**画（peer 互为反向引用，两端都画会重影），判据是模块 uid 小的一侧。
## 颜色区分三种状态：亮青 = 链路有效；暗灰 = peer 还在但链路已断（超距/对端没核/被并体）；
## 不画 = 根本没配对。端点画一个小方点，方便看清是哪块模块在发信。
func _draw_links() -> void:
	if host == null:
		return
	for a in host.assemblies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		var wl = a.wireless_module()
		if wl == null:
			continue
		var peer = wl.get_state(&"peer", null)
		if not is_instance_valid(peer) or not is_instance_valid(peer.assembly):
			continue
		# 两端互为引用时只画一次；只有单端写了 peer 的（例如调试里手工挂的）照常画
		var back = peer.get_state(&"peer", null)
		if is_instance_valid(back) and back == wl and peer.uid < wl.uid:
			continue
		var p0: Vector2 = a.module_world_position(wl)
		var p1: Vector2 = peer.assembly.module_world_position(peer)
		var live: bool = peer.is_active() \
			and peer.assembly.has_active_core() != a.has_active_core() \
			and a.wireless_in_range(wl, peer)
		if live:
			draw_line(p0, p1, Color(0.45, 0.95, 1.0, 0.75), 2.0)
			draw_circle(p0, 4.0, Color(0.45, 0.95, 1.0, 0.95))
			draw_circle(p1, 4.0, Color(0.45, 0.95, 1.0, 0.95))
		else:
			draw_line(p0, p1, Color(0.65, 0.65, 0.70, 0.35), 1.5)
			draw_circle(p0, 3.0, Color(0.65, 0.65, 0.70, 0.55))
			draw_circle(p1, 3.0, Color(0.65, 0.65, 0.70, 0.55))


func _draw_exit() -> void:
	# 调试场景没有撤离环节，绿圈会正好压在炮台上，容易误读成"目标"
	if DEBUG_HOWITZER_TEST:
		return
	draw_circle(EXIT_POS, EXIT_RADIUS, Color(0.35, 0.95, 0.55, 0.10))
	draw_arc(EXIT_POS, EXIT_RADIUS, 0.0, TAU, 64, Color(0.35, 0.95, 0.55, 0.85), 3.0)
	draw_arc(EXIT_POS, EXIT_RADIUS - 12.0, 0.0, TAU, 48, Color(0.35, 0.95, 0.55, 0.30), 1.5)
	draw_line(EXIT_POS - Vector2(18.0, 0.0), EXIT_POS + Vector2(18.0, 0.0), Color(0.35, 0.95, 0.55, 0.55), 2.0)
	draw_line(EXIT_POS - Vector2(0.0, 18.0), EXIT_POS + Vector2(0.0, 18.0), Color(0.35, 0.95, 0.55, 0.55), 2.0)


## 视野圈：和潜行关（场景 17/18）同一套画法——整圆是天性 360°，扇形是 ±60°，
## 锁定时变红。重炮台也画，玩家才知道"墙后面那台正盯着哪个方向"。
func _draw_cones() -> void:
	for a in _sentries + _heavies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		var radius := 0.0
		var half := 180.0
		var locked := false
		for ab in a.modules[0].def.abilities:
			if ab is Abilities.TurretAI:
				radius = ab.scan_radius
				half = ab.scan_half_angle_deg
				locked = ab.is_locked()
		if radius <= 0.0:
			continue
		var col := Color(1.0, 0.35, 0.30, 0.60) if locked else Color(0.90, 0.75, 0.25, 0.30)
		if half >= 179.0:
			draw_circle(a.global_position, radius, Color(col.r, col.g, col.b, 0.055))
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


func _draw_target() -> void:
	if _state == 2:
		return
	if not is_instance_valid(_target_asm) or _target_asm.modules.is_empty():
		return
	var pos: Vector2 = _target_asm.global_position
	var col := Color(1.0, 0.42, 0.32, 0.85) if _target_core_alive() else Color(0.92, 0.95, 1.0, 0.85)
	var r: float = 34.0 + sin(_pulse * 3.0) * 4.0
	var pts := PackedVector2Array([
		pos + Vector2(0.0, -r), pos + Vector2(r, 0.0),
		pos + Vector2(0.0, r), pos + Vector2(-r, 0.0),
	])
	var loop := pts.duplicate()
	loop.append(pts[0])
	draw_polyline(loop, col, 2.0)


## 目标方向箭头：贴在车头前方 110px，指向"下一步该去哪"。
## 小地图和路径点都没有，这个箭头是最省事的指路方式。
func _draw_hint_arrow() -> void:
	var p = host.player_assembly
	if not is_instance_valid(p) or _state != 0:
		return
	var goal: Vector2 = _target_asm.global_position if is_instance_valid(_target_asm) else TARGET_POS
	if _carried_by_player(p):
		goal = EXIT_POS
	elif not is_instance_valid(_target_asm) or _target_asm.modules.is_empty():
		goal = EXIT_POS
	var dir: Vector2 = (goal - p.global_position)
	if dir.length() < 40.0:
		return
	dir = dir.normalized()
	var at: Vector2 = p.global_position + dir * 110.0
	var side := dir.rotated(PI * 0.5)
	var tip: Vector2 = at + dir * 18.0
	var a1: Vector2 = at - dir * 6.0 + side * 12.0
	var a2: Vector2 = at - dir * 6.0 - side * 12.0
	var col := Color(0.55, 0.85, 1.0, 0.55)
	draw_line(a1, tip, col, 3.0)
	draw_line(a2, tip, col, 3.0)


# ---------------------------------------------------------------- 工具

func _spawn_one(def: ModuleDef, pos: Vector2, rot: float):
	var asm = bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}])
	asm.position = pos
	asm.rotation = rot
	asm.controller_module = asm.modules[0]
	host.assemblies.append(asm)
	return asm
