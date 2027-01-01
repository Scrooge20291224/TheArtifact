extends Node2D

## 【手测探针 · 不属于引擎】EW L3 雷达接线（手测场景矩阵 L3 卡）。
##
## 看什么（验收点）：
##   ① 误差圆随距离长大：←/→ 把目标拉近拉远，圆跟着缩放；
##   ② 隐身车误差圆是钢车两倍（同距离同方位对照）；
##   ③ J 开干扰机 → 静默远目标误差圆触顶（红圈=失锁，锁被强制解除）；
##   ④ home-on-jam：干扰机自己反而小圆精锁——锁它打它，一打一个准；
##   ⑤ L 锁定后看火控点抖动轨迹：噪声幅度 = 误差圆半径，越远越抖。
##
## 操作：J 干扰机开关 · 1/2/3 选目标 · ←/→ 拉近拉远 · L 锁定/解锁 ·
##       R 复位 · Esc 回主菜单。
## 用法：godot --path . res://tools/tests/ew_l3_radar_view.tscn

const AssemblyScript = preload("res://engine/sim/body/assembly.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ArtifactModuleScript = preload("res://engine/sim/body/artifact_module.gd")
const SignalFieldScript = preload("res://engine/sim/rules/signal_field.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

const MENU := "res://game/scenes/main_menu.tscn"
const C_TEXT := Color(0.92, 0.96, 1.0)
const C_DIM := Color(0.55, 0.63, 0.72)
const C_ACCENT := Color(0.35, 0.95, 0.85)
const C_OK := Color(0.45, 0.92, 0.55)
const C_BAD := Color(1.0, 0.55, 0.35)
const C_TRAIL := Color(1.0, 0.85, 0.4, 0.6)

var _radar: AssemblyBody
var _radar_mod: ArtifactModule
var _radar_ab: AbilitiesScript.Radar
var _jam_car: AssemblyBody
var _jam_mod: ArtifactModule
var _targets: Array = []          # [{car, label}]
var _sel := 0
var _locked: int = -1             # 锁定目标索引，-1 = 未锁
var _trail: Array = []            # 火控输出点轨迹（最近 90 帧）
var _jam_on := true
var _sim                          # 干扰场唯一来源：_jam_at 只认 sim.assemblies


func _ready() -> void:
	_reset()


func _reset() -> void:
	# 干扰源收集走 sim.assemblies（assembly._jam_at）——探针必须建 sim
	# 并注册全部车，否则干扰项恒 0，J 开关无效（用户反馈 ①② 的根因）。
	_sim = ArenaSimScript.new()
	# 雷达车在左（原点），三块板跨 174~346；干扰机在右，三块板跨 534~706
	# （间距必须按 3 模块车算宽，350 时两车板重叠 22px——已修）。
	_radar = _vehicle(Vector2(200, 400), [&"steel", &"steel"])
	var rd := _plate_def()
	var rd_ab := AbilitiesScript.Radar.new()
	rd_ab.active_signal = SignalFieldScript.RADAR_TX
	rd.abilities.append(rd_ab)
	_radar_mod = _add(_radar, rd)
	_radar_ab = AbilitiesScript.Radar.new()
	_jam_car = _vehicle(Vector2(560, 400), [&"steel", &"steel"])
	var jd := _plate_def()
	# 演示级功率 2.0：d≈420 处 falloff≈0.48 → jam≈0.95，目标圆触顶失锁可见。
	# 实装 0.35 在这个距离只有 ×1.2（数值对但看不出），功率找平留给 L4。
	var jam_ab := AbilitiesScript.JamToggle.new()
	jam_ab.jam_power = 2.0
	jam_ab.active_signal = 192200.0
	jd.abilities.append(jam_ab)
	_jam_mod = _add(_jam_car, jd)
	_targets = [
		{"car": _vehicle(Vector2(1400, 220), [&"steel", &"steel"]), "label": "钢车（对照）"},
		{"car": _vehicle(Vector2(1400, 580), [&"composite", &"composite"]), "label": "复合隐身车"},
		{"car": _jam_car, "label": "干扰机（强信号源）"},
	]
	for car: AssemblyBody in [_radar, _jam_car] + _targets.map(
			func(t): return t["car"]):
		car.sim = _sim
		_sim.assemblies.append(car)
	_sel = 0
	_locked = -1
	_trail.clear()
	_jam_on = true


func _plate_def() -> ModuleDef:
	var d: ModuleDef = ModuleDefScript.new()
	d.polygon = PackedVector2Array([Vector2(-26, -17), Vector2(26, -17),
		Vector2(26, 17), Vector2(-26, 17)])
	d.material = &"steel"
	return d


func _vehicle(pos: Vector2, mats: Array) -> AssemblyBody:
	var a: AssemblyBody = AssemblyScript.new()
	a.position = pos
	for i in mats.size():
		var d := _plate_def()
		d.material = mats[i]
		_add(a, d)
	return a


func _add(a: AssemblyBody, d: ModuleDef) -> ArtifactModule:
	var m: ArtifactModule = ArtifactModuleScript.new(d, a.modules.size() + 1)
	m.assembly = a
	m.local_xform = Transform2D(0.0, Vector2(float(a.modules.size()) * 60.0, 0.0))
	a.modules.append(m)
	return m


func _input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed:
		var k: InputEventKey = e
		if k.keycode == KEY_ESCAPE:
			get_tree().change_scene_to_file(MENU)
			return
		elif k.keycode == KEY_1:
			_sel = 0
		elif k.keycode == KEY_2:
			_sel = 1
		elif k.keycode == KEY_3:
			_sel = 2
		elif k.keycode == KEY_LEFT:
			_nudge(-120.0, 0.0)
		elif k.keycode == KEY_RIGHT:
			_nudge(120.0, 0.0)
		elif k.keycode == KEY_UP:
			_nudge(0.0, -80.0)
		elif k.keycode == KEY_DOWN:
			_nudge(0.0, 80.0)
		elif k.keycode == KEY_Q:
			_rotate(-PI / 12.0)   # 逆时针 15°：转向会改回波方位 → RCS/误差圆跟着变
		elif k.keycode == KEY_E:
			_rotate(PI / 12.0)
		elif k.keycode == KEY_J:
			_jam_on = not _jam_on
			for ab in _jam_mod.def.abilities:
				if ab is AbilitiesScript.JamToggle:
					ab.jam_power = 2.0 if _jam_on else 0.0
					ab.active_signal = 192200.0 if _jam_on else 0.0
		elif k.keycode == KEY_L:
			if _locked == _sel:
				_locked = -1
				_radar_ab._set_lock(_radar_mod, null)
				_trail.clear()
			else:
				_try_lock(_sel)
		elif k.keycode == KEY_R:
			_reset()
		else:
			return
		queue_redraw()


func _nudge(dx: float, dy: float) -> void:
	var car: AssemblyBody = _targets[_sel]["car"]
	# 干扰机也允许挪（靠近雷达 → 干扰变强，本身就是演示项），
	# 只压住左界避免和雷达车（跨 174~346）叠上。
	var min_x := 480.0 if car == _jam_car else 500.0
	car.position = Vector2(clampf(car.position.x + dx, min_x, 3400.0),
		clampf(car.position.y + dy, 90.0, 620.0))
	_break_lock_if_lost()


func _rotate(step: float) -> void:
	var car: AssemblyBody = _targets[_sel]["car"]
	car.rotation = wrapf(car.rotation + step, -PI, PI)
	_break_lock_if_lost()


## 目标被挪走/转开后回波读数变化：被噪声压掉就当场解锁（第三种解锁条件现场演示）。
func _break_lock_if_lost() -> void:
	var car: AssemblyBody = _targets[_sel]["car"]
	if _locked == _sel and _echo(car)["lost"]:
		_locked = -1
		_radar_ab._set_lock(_radar_mod, null)
		_trail.clear()


func _try_lock(i: int) -> void:
	var car: AssemblyBody = _targets[i]["car"]
	if _echo(car)["lost"]:
		return   # 噪声过大点不上锁（统一判定）
	_locked = i
	_radar_ab._set_lock(_radar_mod, car.modules[0])
	_trail.clear()


func _echo(car: AssemblyBody) -> Dictionary:
	return _radar.echo_at(car,
		_radar.global_transform * _radar.center_of_mass,
		ModuleAbility.param_value(_radar_mod.def, "jam_resist"))


func _process(_delta: float) -> void:
	# 锁定中：每帧取火控输出点（带确定性噪声）记轨迹。
	if _locked >= 0:
		var car: AssemblyBody = _targets[_locked]["car"]
		var p: Vector2 = _radar_ab.output_point(_radar, _radar_mod, &"target")
		if p.is_finite():
			_trail.append(p)
			if _trail.size() > 90:
				_trail.pop_front()
	queue_redraw()


func _draw() -> void:
	var font := ThemeDB.fallback_font
	# 雷达车与干扰机。
	_draw_car(_radar, C_ACCENT, "雷达车")
	_draw_car(_jam_car, Color(1.0, 0.7, 0.3) if _jam_on else Color(0.5, 0.5, 0.5),
		"干扰机 %s" % ("开（信标）" if _jam_on else "关"))
	# 三台目标 + 误差圆。
	for i in _targets.size():
		var car: AssemblyBody = _targets[i]["car"]
		var e := _echo(car)
		var col := C_ACCENT if i == _sel else Color(0.45, 0.53, 0.62, 0.7)
		if car == _jam_car:
			# 干扰机身兼 3 号目标，上面已按身份画过一遍车身；
			# 这里只补误差圆，被选中时才改色，避免两种颜色叠画
			# 看着像两台车叠在一起（用户反馈）。
			if i == _sel:
				_draw_car(_jam_car, C_ACCENT, "3 干扰机（强信号源）")
		else:
			_draw_car(car, col, "%d %s" % [i + 1, _targets[i]["label"]])
		var lost: bool = bool(e["lost"])
		var r: float = float(e["r"])
		var c := C_BAD if lost else (C_OK if i == _sel else Color(0.4, 0.5, 0.6, 0.5))
		var tp: Vector2 = car.global_transform * car.center_of_mass
		draw_arc(tp, minf(r, 2000.0), 0.0, TAU, 96,
			Color(c.r, c.g, c.b, 0.6 if lost else 0.35), 1.5 if lost else 1.0)
		# r 很小时（如 home-on-jam 的 r=10）标签会压在车身上，至少抬到车体上沿。
		draw_string(font, tp + Vector2(-40, -maxf(minf(r, 2000.0), 34.0) - 8.0),
			"%s r=%.0f%s" % ["失锁" if lost else "误差圆", r,
			"（触顶=看不见）" if lost else ""],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 12, c)
	# 锁定标记 + 火控点抖动轨迹。
	if _locked >= 0:
		var car2: AssemblyBody = _targets[_locked]["car"]
		var tp2: Vector2 = car2.global_transform * car2.center_of_mass
		draw_arc(tp2, 26.0, 0.0, TAU, 32, C_TRAIL, 2.0)
		var pts := PackedVector2Array(_trail)
		if pts.size() >= 2:
			draw_polyline(pts, C_TRAIL, 1.5)
		for p in _trail:
			draw_circle(p, 1.5, C_TRAIL)
	# HUD。
	var x := 40.0
	var y := 30.0
	for s: String in [
		"EW L3 雷达接线探针    J 干扰机  1/2/3 选目标  ←/→/↑/↓ 挪目标  Q/E 旋转  L 锁定  R 复位  Esc 返回",
		"转向会改回波方位 → RCS 变 → 误差圆变（车头正对=最肥，侧对/斜对变瘦）；挪动+干扰机开机看圆触顶失锁。",
		"L 锁定后黄点是火控输出（坐标已叠确定性噪声）：抖动幅度 = 误差圆半径。",
		"home-on-jam：干扰机自己是全场最强发射源——3 选中它，圆最小，锁它打它一打一个准。",
		"干扰机：%s    锁定：%s    （演示功率 2.0，实装 0.35 待 L4 找平）" % ["开" if _jam_on else "关",
			"目标%d" % (_locked + 1) if _locked >= 0 else "无"],
	]:
		draw_string(font, Vector2(x, y), s, HORIZONTAL_ALIGNMENT_LEFT, -1,
			15 if y <= 45.0 else 13, C_TEXT if y <= 45.0 else C_DIM)
		y += 20.0


func _draw_car(a: AssemblyBody, col: Color, label: String) -> void:
	var font := ThemeDB.fallback_font
	for m in a.modules:
		var pts := PackedVector2Array()
		# 走 global_transform（含 rotation）：Q/E 转向时车身跟着转。
		var xf: Transform2D = a.global_transform * m.local_xform
		for v in m.def.polygon:
			pts.append(xf * v)
		draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.25))
		var closed := pts.duplicate()
		closed.append(pts[0])
		draw_polyline(closed, col, 1.5)
	draw_string(font, a.position + Vector2(-40, -70), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, col)
