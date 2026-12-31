extends Node2D

const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
## 【测试工装 · 不属于引擎】view 层冒烟（v0.0.5 重构 view 层验收）。
##
## 验两条链：
##   V1 主菜单：关卡清单能从内容 JSON 里列出来（内置表 + 单关文件）；
##   V2 对局闭环：主菜单 → 对局场景 → 玩家烘焙 + 关卡 JSON 加载 + 60 物理帧稳定，
##      控制器（玩家 Human + NPC VisionAI）逐帧 tick 不报错。
##
## 用法：godot --headless --path . res://tools/tests/view_smoke_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const MainMenuScene = preload("res://game/scenes/main_menu.tscn")
const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const GameSession = preload("res://game/scenes/game_session.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const BuildFileScript = preload("res://game/prefabs/build_file.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[view_smoke] view 层冒烟 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	# 入口选车固定为空（2026-12-31）：玩家在自己的 user://content 里放
	# data/builds/player.json（装配台导出的自定义车）会把出厂车顶掉，
	# 本测试的火力断言是对着 player_demo 出厂清单写的——不钉死就会
	# 随用户内容漂移（真事：用户挂了纯导弹架的 player.json，火力 3 例全灭）。
	BuildFileScript.selected = ""
	await _v1_menu_list()
	await _v2_arena_loop()
	await _v3_slope_climb()
	await _v4_weapon_fire()
	await _v5_strike_view()
	print("[view_smoke] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[view_smoke] PASS  ", msg)
	else:
		_fail += 1
		print("[view_smoke] FAIL  ", msg)


## ---- V1 · 主菜单：关卡清单从内容 JSON 里来 ----
func _v1_menu_list() -> void:
	var menu = MainMenuScene.instantiate()
	add_child(menu)
	await get_tree().process_frame
	await get_tree().process_frame
	_ok(menu.get("_entries") is Array, "菜单清单是数组")
	var entries: Array = menu.get("_entries")
	_ok(entries.size() >= 1, "菜单至少列出一关（实际 %d）" % entries.size())
	var has_dock := false
	for e in entries:
		if e is Dictionary and String(e.get("id", "")) == "dock_demo":
			has_dock = true
	_ok(has_dock, "内置关 dock_demo 在清单里")
	# 输入映射在位（重构时丢了 [input] 段，表现为 WASD 无反应）
	for action in ["up", "down", "left", "right", "strafe_left", "strafe_right"]:
		_ok(ProjectSettings.has_setting("input/" + action), "输入动作 %s 已登记" % action)
	menu.queue_free()
	await get_tree().process_frame


## ---- V2 · 对局闭环：玩家 + JSON 关卡 + 控制器 tick + 物理稳定 ----
func _v2_arena_loop() -> void:
	GameSession.external_file = ""
	GameSession.level_id = &"dock_demo"
	var view = ArenaViewScene.instantiate()
	add_child(view)
	await get_tree().process_frame
	var sim = view.get("sim")
	_ok(sim != null, "对局视图创建了仿真宿主")
	if sim == null:
		return
	var player = sim.get("player_assembly")
	_ok(is_instance_valid(player), "玩家装配体已生成（player_demo 出厂清单）")
	_ok(sim.controllers.size() >= 7, "控制器数 ≥ 玩家+6 NPC（实际 %d）" % sim.controllers.size())
	_ok(is_instance_valid(view.get("_cam")), "相机已建立")
	_ok(view.get("_ground_cells").size() > 3000, "地面高度场已采样（%d 格）"
		% (view.get("_ground_cells") as Array).size())
	_ok(view.get("_low_rects").size() >= 1, "矮障碍已收集（%d）"
		% (view.get("_low_rects") as Array).size())
	# 视野遮蔽：Perception + FogLayer 已接线，可见多边形非空且黑幕启用
	# 视野遮蔽：Perception.rings + FogLayer 已接线，射线表与可见区间对齐且黑幕启用
	var vision = view.get("_vision")
	_ok(vision != null and vision.get("fog") != null, "视野层已建立（Perception + FogLayer）")
	if vision != null and vision.get("fog") != null:
		var fog = vision.get("fog")
		_ok(bool(fog.get("enabled")), "黑幕处于启用状态")
		var dirs: PackedVector2Array = fog.get("dirs")
		var reachs: PackedFloat32Array = fog.get("reach")
		var spans: Array = fog.get("spans")
		_ok(dirs.size() >= 3 and spans.size() == dirs.size(),
			"黑幕射线表已算出（%d 条）" % dirs.size())
		# 有墙就有阴影：至少一条射线的可见区间在到达射程之前就断了
		# （断掉的地方就是黑幕盖住的地方）。
		var shadowed := 0
		for i in dirs.size():
			var sp: PackedFloat32Array = spans[i]
			if sp.is_empty() or float(sp[sp.size() - 1]) < reachs[i] - 1.0:
				shadowed += 1
		_ok(shadowed >= 1, "存在被遮挡的射线（%d/%d 条）——黑幕边界不是空的"
			% [shadowed, dirs.size()])
	# 移动闭环：按住 W 若干物理帧，玩家必须真的位移（验 step_physics 接线）
	var start_pos: Vector2 = player.global_position
	Input.action_press("up")
	for i in 30:
		# 鼠标瞄准已按出厂接线接管转向：把瞄准点放在车头正前方，避免 headless 默认鼠标(0,0)拉偏
		player.mouse_world = player.global_position + player.get_control_forward() * 300.0
		await get_tree().physics_frame
	Input.action_release("up")
	var moved: float = player.global_position.distance_to(start_pos)
	_ok(moved > 5.0, "按住 W 玩家载具产生位移（%.1f px）" % moved)
	# 异步 rings（2026-12-29 帧率批）：位移验证期间眼位一直在变，提交→后台
	# 解算→收割应已闭环。轮询等待任务回收干净（不许悬挂到场景释放）。
	var settle := 0
	while bool(vision.get("_task_pending")) and settle < 120:
		await get_tree().process_frame
		settle += 1
	_ok(not bool(vision.get("_task_pending")), "后台 rings 任务已收割干净（等 %d 帧）" % settle)
	for i in 30:
		await get_tree().physics_frame
	var alive := 0
	for a in sim.assemblies:
		if is_instance_valid(a):
			alive += 1
	_ok(alive >= sim.assemblies.size() - 1, "60 物理帧后装配体存活 ≥ n-1（%d/%d）"
		% [alive, sim.assemblies.size()])
	_ok(is_instance_valid(sim.get("player_assembly")), "玩家在 60 物理帧后仍在场")
	# 信号面板与出厂鼠标转向接线
	var sig = view.get("_signal")
	_ok(sig != null and sig.get("panel") != null, "信号面板已建立")
	if sig != null:
		_ok((sig.get("view").get("signal_inputs") as Array).size() > 0,
			"信号面板列出输入口（%d 路）"
			% (sig.get("view").get("signal_inputs") as Array).size())
	var hull_mod = null
	for m in player.modules:
		if String(m.def.id) == "core:demo_hull":
			hull_mod = m
			break
	var ov = player.get_signal_override(hull_mod, &"turn") if hull_mod != null else null
	_ok(ov != null and String(ov["semantic"]) == "steer",
		"出厂接线 hull.turn ← hull.steer（鼠标转向）；hull=%s ov=%s"
			% [str(hull_mod.def.id if hull_mod != null else null), str(ov)])
	# 出力控制台（DESIGN §17）：左侧常驻，只读视图模型；写回走两个回调
	var power = view.get("_power")
	_ok(power != null, "出力控制台已常驻（燃料条 + 总出力 + 分模块）")
	if power != null:
		var pv = power.get("view")
		_ok(pv != null and bool(pv.has_vehicle), "视图模型读到焦点车")
		if pv != null and bool(pv.has_vehicle):
			_ok(pv.module_count == player.modules.size(),
				"视图模型模块数 = 刚体模块数（%d）" % pv.module_count)
			_ok(absf(float(pv.output_scale) - float(player.output_scale)) < 0.01,
				"总出力读数跟随刚体（%.2f）" % float(pv.output_scale))
			if bool(pv.has_fuel):
				_ok(pv.fuel_ratio > 0.0 and pv.fuel_ratio <= 1.0,
					"燃料比例在 (0,1]（%.2f）" % float(pv.fuel_ratio))
			else:
				_ok(true, "该车没油箱 → 面板显示“无油箱（不限燃料）”")
		view._set_output_scale(0.5)
		_ok(absf(float(player.output_scale) - 0.5) < 0.01, "总出力滑条写回刚体（0.50）")
		view._set_output_scale(1.0)
	view.queue_free()
	await get_tree().process_frame


## ---- V3 · 斜坡可爬：回归"跨带绝对门控误伤纵向爬升" ----
func _v3_slope_climb() -> void:
	var path := "res://tools/tests/levels/c_sight.json"
	ContentResolver.set_level_file(path)
	GameSession.external_file = path
	var view = ArenaViewScene.instantiate()
	add_child(view)
	await get_tree().process_frame
	var sim = view.get("sim")
	var p = sim.get("player_assembly")
	if sim == null or not is_instance_valid(p):
		_ok(false, "c_sight 关卡加载失败")
		view.queue_free()
		await get_tree().process_frame
		ContentResolver.set_level_file("")
		return
	# 放到南坡坡脚，车头朝北（沿坡纵向爬上台顶）；本用例只验地形通行，切回键盘转向。
	# 2026-12-22 车尾加了半自动炮（w4_semiauto），车长 ~220px：车心放 780 时
	# 车尾（南端）伸到 y≈906，会压进南边界墙内缘（860）卡死起步——按车长北移。
	for m in p.modules:
		if String(m.def.id) == "core:demo_hull":
			p.set_signal_override(m, &"turn", null, &"")
			break
	p.position = Vector2(-50.0, 730.0)
	p.rotation = deg_to_rad(-90.0)
	for i in 5:
		await get_tree().physics_frame
	var h0: float = TerrainRulesScript.height_at(sim.nature, p.global_position)
	const InputSourcesScript = preload("res://engine/sim/input/input_sources.gd")
	# 鼠标转向同样走注入点：headless 死鼠标会被 view 层每帧覆盖 mouse_world
	InputSourcesScript.mouse_world_override = Vector2(-50.0, 480.0)
	Input.action_press("up")
	for i in 140:
		await get_tree().physics_frame
	Input.action_release("up")
	InputSourcesScript.mouse_world_override = Vector2.INF
	var h1: float = TerrainRulesScript.height_at(sim.nature, p.global_position)
	# 2026-12-23 高度重标定：c_sight 拔高地形最高点 180 → 30（低于悬浮车高 34），
	# 断言跟着改成"爬到台顶量级"（台面 30），不再写死 150。
	_ok(h1 > 20.0, "c_sight 南坡纵向爬升到台顶（%.1f → %.1f）" % [h0, h1])
	view.queue_free()
	await get_tree().process_frame
	ContentResolver.set_level_file("")
	GameSession.external_file = ""


## ---- V4 · 武器闭环：开火广播 → 弹体烘焙 → 飞行 → 命中扣血 → 爆炸特效 ----
## 回归"扳机按下但子弹打不出来"：ArenaSim 漏接 bake.bus 时，武器 tick 在
## `body.bus == null` 处直接 return，整条战斗链静默哑火。
func _v4_weapon_fire() -> void:
	const InputSourcesScript = preload("res://engine/sim/input/input_sources.gd")
	GameSession.external_file = ""
	GameSession.level_id = &"dock_demo"
	var view = ArenaViewScene.instantiate()
	add_child(view)
	await get_tree().process_frame
	var sim = view.get("sim")
	var player = sim.get("player_assembly")
	if sim == null or not is_instance_valid(player):
		_ok(false, "武器测试：对局未建立")
		view.queue_free()
		return
	_ok(sim.bake.get("bus") == sim.bus, "BakeService 挂上 EventBus（武器广播入口）")
	_ok(sim.lifecycle.get("bus") == sim.bus, "LifecycleService 挂上 EventBus（损毁事件）")
	var has_fx := false
	for c in view.get_children():
		if c.get_class() == "Node2D" and c.get("z_index") == 100:
			has_fx = true
	_ok(has_fx, "FxLayer 已挂上（FX_TOPMOST=100，爆炸不被黑幕挡）")
	# 正前方摆一堵靶墙，验证弹体命中与伤害结算
	var fwd: Vector2 = player.get_control_forward()
	var wall = sim._add_wall(player.global_position + fwd * 320.0,
		Vector2(40.0, 240.0), 10.0, 100.0, 60.0)
	var hp0: float = wall.hp
	var req := [0]
	sim.bus.bullet_requested.connect(func(_p, _d, _s, _def, _f, _ig, _v, _z0, _z1, _ad, _sc, _l): req[0] += 1)
	InputSourcesScript.mouse_fire_held = true
	# 榴弹炮按 mouse_world 解仰角：必须用注入点，否则 view 层每帧用
	# headless 死鼠标覆盖它，瞄准点落在炮管后方 → 按设计拒射。
	InputSourcesScript.mouse_world_override = player.global_position + fwd * 400.0
	var saw_bullet := false
	# 榴弹炮（2026-12-22 换装）：抛射全程 ~2s（120 物理帧），跑满落点才能看到爆炸伤害
	for i in 170:
		player.mouse_world = player.global_position + fwd * 400.0
		await get_tree().physics_frame
		# 探测按**弹体装配体**语义（§29.12 发射打标）：单模块 + is_ballistic。
		# 2026-12-31"一门炮一种弹"后玩家主弹随存档走，不再猜具体弹种 id。
		for a in sim.assemblies:
			if a != player and a.is_ballistic and a.modules.size() == 1:
				saw_bullet = true
				break
	InputSourcesScript.mouse_fire_held = false
	InputSourcesScript.mouse_world_override = Vector2.INF
	_ok(req[0] >= 1, "左键开火发出 bullet_requested（%d 次）" % req[0])
	_ok(saw_bullet, "CombatService 烘焙出弹体装配体（单模块 is_ballistic，§29.12 打标语义）")
	# 2026-12-22 半自动炮上车：直射弹与榴弹联合火力常把靶墙直接打爆（墙 freed）。
	# 墙被摧毁是比"扣血"更强的命中证据，两者都算通过。
	_ok(not is_instance_valid(wall) or wall.hp < hp0,
		"火力命中靶墙并结算伤害（%.1f → %s）" % [hp0,
			"已摧毁" if not is_instance_valid(wall) else "%.1f" % wall.hp])
	view.queue_free()
	await get_tree().process_frame


## ---- V5 · 打击视角：观瞄/观测都**不生成玩家载具**（DESIGN §25.14） ----
## 回归用户 2026-12-23 指出的现象：战略图上点一格，进关后却是一台玩家车开进去。
## 判据只有 `StrikePlan.mode`（targeting / strike）：这两种视角玩家本人不在场。
func _v5_strike_view() -> void:
	GameSession.external_file = ""
	GameSession.level_id = &"dock_demo"
	var prev_mode: String = StrikePlan.mode
	StrikePlan.begin_targeting(Vector2i(2, 2), StrikePlan.WARHEAD_HE)

	var view = ArenaViewScene.instantiate()
	add_child(view)
	for i in 3:
		await get_tree().process_frame
	var sim = view.get("sim")
	_ok(sim != null, "打击视角也建了仿真宿主（地形/敌人要摆）")
	if sim != null:
		const InputSourcesScript = preload("res://engine/sim/input/input_sources.gd")
		_ok(not is_instance_valid(sim.player_assembly), "观瞄视角不生成玩家载具")
		var human := 0
		for c in sim.controllers:
			if c.source is InputSourcesScript.Human:
				human += 1
		_ok(human == 0, "观瞄视角没有人类玩家控制器（没人可开）")
		_ok(sim.nature.wall_regions.size() > 0, "关卡地形照常加载（观瞄要看地形）")
	var phase = view.get("_phase")
	_ok(phase != null, "打击导演已上台（_open_phase）")
	if phase != null:
		_ok(String(phase.get("mode")) == StrikePlan.MODE_TARGETING, "导演进入 targeting 模式")
		_ok(is_instance_valid(phase.get("_cam")), "镜头归导演自己管（不跟车）")
	_ok(view.get("_hud") == null, "不建 arena 的调试读数（那一行是给车看的）")
	# 输入整段交给导演：左键在观瞄里是"定打击点"，不许落到开火分支
	var left := InputEventMouseButton.new()
	left.button_index = MOUSE_BUTTON_LEFT
	left.pressed = true
	_ok(phase != null and bool(phase.wants_input(left)), "观瞄吞掉左键（不会被当成开火）")

	view.queue_free()
	await get_tree().process_frame

	# 观测打击（strike）同样没有玩家车，但会真的放一枚导弹进场。
	# 方向故意给斜的（2026-12-23 用户报"导弹都是正的"）：进场点 → 目标 必须是这个斜角。
	var diag := Vector2(1.0, 1.0).normalized()
	StrikePlan.begin_strike(diag, StrikePlan.WARHEAD_HE)
	var view2 = ArenaViewScene.instantiate()
	add_child(view2)
	for i in 3:
		await get_tree().process_frame
	var sim2 = view2.get("sim")
	_ok(sim2 != null and not is_instance_valid(sim2.player_assembly), "观测打击不生成玩家载具")
	var phase2 = view2.get("_phase")
	_ok(phase2 != null and String(phase2.get("mode")) == StrikePlan.MODE_STRIKE,
		"导演进入 strike 模式")
	var missile = phase2.get("_missile") if phase2 != null else null
	_ok(is_instance_valid(missile), "巡航导弹已进场（从对应边界飞向目标）")
	await get_tree().physics_frame
	if is_instance_valid(missile):
		_ok(missile.altitude > 100.0, "导弹在高空进场（高度 %.0f）" % missile.altitude)
		_ok(absf(angle_difference(missile.rotation, diag.angle())) < 0.02,
			"导弹真的斜着飞（朝向 %.1f° / 期望 %.1f°）"
			% [rad_to_deg(missile.rotation), rad_to_deg(diag.angle())])
	view2.queue_free()
	await get_tree().process_frame

	StrikePlan.clear()
	StrikePlan.mode = prev_mode
	ContentResolver.set_level_file("")
