extends Node2D

## 巡航导弹打击导演（DESIGN §25.14）：从战略地图带计划进关卡后，**唯一**负责这一发的节点。
##
## 两种模式，都是内容层行为，不碰引擎规则：
##   * `targeting`：观瞄。只摆地形与 NPC（**没有玩家载具**），左键把鼠标这一处定成打击点；
##     点完立刻回战略地图（导弹还没发射，先让玩家看到它在战略图上飞过去）。
##   * `strike`：观测打击。同样没有玩家载具：在目标点摆一个 `CruiseTarget`，
##     从对应边界放一枚巡航弹进场，**镜头跟着这枚弹走**；弹体消失时收尾
##     （核弹头补辐射区、命中就析构目标标记），之后按任意键回战略地图。
##
## 为什么"弹体消失"才收尾：引擎已经把爆炸、撞墙、拦截都处理完了——
## 弹体死在哪儿，就是这一发在哪儿开花；导演只补引擎不负责的两件事：
## 核辐射的第二段伤害，以及目标标记的析构。

const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const CruiseMissile = preload("res://game/prefabs/cruise_missile.gd")
const CruiseTarget = preload("res://game/prefabs/cruise_target.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

const STRATEGY_SCENE := "res://game/scenes/strategy_map.tscn"

const C_AIM := Color(1.0, 0.55, 0.40, 0.95)
const C_TEXT := Color(1.0, 0.86, 0.66, 0.95)
const C_TRACK := Color(1.0, 0.62, 0.28, 0.55)
## 核辐射区的可见范围（引擎那片 DamageNature 只有特效，这里补一圈实线）
const C_RAD := Color(0.55, 1.0, 0.45, 0.85)
const C_RAD_FILL := Color(0.45, 0.95, 0.40, 0.10)
## 观瞄相机：满偏（鼠标贴边）时的平移速度（px/s）
const PAN_SPEED := 1100.0
## 屏幕中心这块死区里不移动（占半宽的一半），免得想点中心目标时镜头一直漂
const PAN_DEADZONE := 0.12
## 打击观测：镜头追弹的跟随强度（每秒收敛比例）
const FOLLOW_K := 5.0

var host = null
var mode := StrikePlan.MODE_NONE

## 导演自己的相机（没有玩家载具，所以不挂在任何车上）
var _cam: Camera2D = null

var _warhead := StrikePlan.WARHEAD_HE
var _target_world := Vector2.ZERO
var _target = null
var _missile = null
var _last_pos := Vector2.ZERO
## 最后一帧还活着时的高度。用"死亡瞬间的高度"区分被拦截与真的炸开：
## 对空拦截只发生在 AIR 层（高度 ≥ H_AIR），降到地面层之后死掉就是撞墙/落地。
var _last_altitude := 0.0
## 弹体是被拦截掉的（高度还在空中层就没了），不是自己炸的
var _shot_down := false
var _done := false
## 落点（= 核辐射区中心）
var _impact := Vector2.ZERO
var _radiation = null
var _rad_radius := 0.0
var _time := 0.0
var _status := ""

var _hud: Label
var _hud_bg: ColorRect


func setup(p_host) -> void:
	host = p_host
	mode = StrikePlan.mode
	_warhead = StrikePlan.warhead
	_target_world = StrikePlan.target_world()
	_build_hud()
	# 两种模式都没有玩家载具：接管输入、开火标志当场归零，
	# 否则"按着左键切场景"会把它留成 true。
	InputSources.mouse_fire_held = false
	if mode == StrikePlan.MODE_TARGETING:
		_build_camera(StrikePlan.ARENA_BOUNDS.get_center())
		_set_status("观瞄：移动鼠标平移镜头 · 左键设定打击点 · Esc 取消回战略地图")
		print("[strike] 观瞄模式：格 %d,%d · 弹头 %s → 在关卡里点一个打击点"
			% [StrikePlan.cell.x, StrikePlan.cell.y, StrikePlan.warhead_label(_warhead)])
		return
	if mode == StrikePlan.MODE_STRIKE:
		_place_target()
		_launch()
		_build_camera(_last_pos)
		_set_status("巡航导弹进场 · 高度 %.0f · Esc 返回战略地图" % _last_altitude)


# ---------------------------------------------------------------- 模式判定

## 两种模式都**没有玩家载具**，输入整段接管：
## 落到 arena 只会走进"操作一台不存在的车"的分支。
func wants_input(event: InputEvent) -> bool:
	if mode != StrikePlan.MODE_TARGETING and mode != StrikePlan.MODE_STRIKE:
		return false
	if event is InputEventMouseButton:
		if mode == StrikePlan.MODE_TARGETING:
			return event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT
		return true
	return event is InputEventKey


func handle_input(event: InputEvent) -> void:
	if mode == StrikePlan.MODE_TARGETING:
		_handle_targeting_input(event)
		return
	if mode == StrikePlan.MODE_STRIKE:
		_handle_strike_input(event)


func _handle_targeting_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var uv := StrikePlan.uv_from_world(get_global_mouse_position())
		StrikePlan.set_target(uv)
		print("[strike] 打击点已设定：格内 (%.3f, %.3f) → 世界 %s" % [uv.x, uv.y, str(StrikePlan.target_world())])
		ContentResolver.set_level_file("")
		get_tree().change_scene_to_file(STRATEGY_SCENE)
		return
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_ESCAPE:
			_back_to_strategy("观瞄取消，回战略地图", true)
			return
		_set_status("移动鼠标平移镜头 · 左键设定打击点 · Esc 取消")


## 观测中的按键：没打完时只有 Esc 能走；打完了任意键回战略地图。
func _handle_strike_input(event: InputEvent) -> void:
	var pressed := false
	if event is InputEventKey:
		pressed = event.pressed and not event.echo
		if pressed and event.keycode == KEY_ESCAPE:
			_back_to_strategy("观测中止，回战略地图", true)
			return
	elif event is InputEventMouseButton:
		pressed = event.pressed
	if not pressed:
		return
	if _done:
		_back_to_strategy("打击观测结束，回战略地图", true)
	else:
		_set_status("观测中 · Esc 返回战略地图")


# ---------------------------------------------------------------- 每帧

func tick(delta: float) -> void:
	_time += delta
	if mode == StrikePlan.MODE_TARGETING:
		_tick_aim_camera(delta)
		queue_redraw()
		return
	if mode != StrikePlan.MODE_STRIKE:
		return
	if is_instance_valid(_missile):
		_last_pos = _missile.global_position
		_last_altitude = _missile.altitude
		_follow_camera(_last_pos, delta)
		_set_status("巡航导弹 · 高度 %.0f · 距目标 %.0f · Esc 返回战略地图" % [
			_missile.altitude, _last_pos.distance_to(_target_world)])
		queue_redraw()
		return
	if not _done:
		_finish()
	# 打完镜头停在落点：核辐射圈必须看得见
	_follow_camera(_impact, delta)
	queue_redraw()


func _launch() -> void:
	_missile = CruiseMissile.launch(host.bake, host, _target_world, StrikePlan.travel_dir, _warhead)
	if _missile == null:
		_done = true
		_last_pos = _target_world
		_set_status("巡航导弹没能进场（bake 不可用）· 按任意键回战略地图")
		return
	_last_pos = _missile.global_position
	_last_altitude = _missile.altitude


func _place_target() -> void:
	_target = CruiseTarget.new()
	_target.setup_target(host, _target_world, 30.0, "打击点")
	host.add_child(_target)


## 弹体消失 = 这一发结束。引擎已经处理了爆炸/撞墙/拦截，这里只做收尾。
func _finish() -> void:
	_done = true
	_impact = _last_pos
	var blast := float(CruiseMissile.blast_spec(_warhead)["radius"])
	var hit := _impact.distance_to(_target_world) <= blast
	# 最后还挂在空中层就没了 = 被对空拦截打掉（地面层根本打不到它）
	_shot_down = _last_altitude >= Types.H_AIR
	if _shot_down:
		_set_status("巡航导弹被拦截（高度 %.0f · 未爆）· 打击目标保留 · 按任意键回战略地图" % _last_altitude)
		print("[strike] 弹体在 %s（高度 %.0f）被拦截，目标未受损" % [str(_impact), _last_altitude])
		return
	if _warhead == StrikePlan.WARHEAD_NUKE:
		_radiation = CruiseMissile.spawn_radiation(host, _impact, host.lifecycle)
		_rad_radius = float(CruiseMissile.radiation_spec()["radius"])
	if hit and is_instance_valid(_target):
		_target.destroy("巡航导弹爆炸")
		_set_status("命中 · 已在 %s 炸开 · 按任意键回战略地图" % str(_impact))
	else:
		_set_status("未命中：在 %s 爆炸（距目标 %.0f，爆炸半径 %.0f）· 按任意键回战略地图" % [
			str(_impact), _impact.distance_to(_target_world), blast])
	print("[strike] 收尾：落点 %s · 目标 %s · 距离 %.0f · 爆炸半径 %.0f · %s · %s" % [
		str(_impact), str(_target_world), _impact.distance_to(_target_world), blast,
		"命中" if hit else "未命中", StrikePlan.warhead_label(_warhead)])


# ---------------------------------------------------------------- 相机

func _build_camera(at: Vector2) -> void:
	if _cam != null:
		return
	_cam = Camera2D.new()
	_cam.global_position = at
	add_child(_cam)
	_cam.enabled = true
	_cam.make_current()


## 观测：镜头追着弹体（没有玩家载具可跟，也就不会出现"镜头锁在出生点"）。
func _follow_camera(at: Vector2, delta: float) -> void:
	if _cam == null:
		return
	var k := clampf(delta * FOLLOW_K, 0.0, 1.0)
	_cam.global_position = _cam.global_position.lerp(at, k)
	var b := StrikePlan.ARENA_BOUNDS
	var margin := 260.0
	_cam.global_position = Vector2(
		clampf(_cam.global_position.x, b.position.x - margin, b.end.x + margin),
		clampf(_cam.global_position.y, b.position.y - margin, b.end.y + margin))


## 观瞄：鼠标离屏幕中心越远，平移越快；回到中心就停。
func _tick_aim_camera(delta: float) -> void:
	if _cam == null:
		return
	var half := get_viewport_rect().size * 0.5
	if half.x <= 0.0 or half.y <= 0.0:
		return
	var mouse := get_viewport().get_mouse_position()
	var off := Vector2(
		_pan_axis(mouse.x - half.x, half.x),
		_pan_axis(mouse.y - half.y, half.y)).limit_length(1.0)
	if off == Vector2.ZERO:
		return
	var b := StrikePlan.ARENA_BOUNDS
	_cam.global_position = Vector2(
		clampf(_cam.global_position.x + off.x * PAN_SPEED * delta, b.position.x, b.end.x),
		clampf(_cam.global_position.y + off.y * PAN_SPEED * delta, b.position.y, b.end.y))


## 把"鼠标离中心的距离"归一成 -1..1：死区内为 0，之后线性放大。
func _pan_axis(d: float, half: float) -> float:
	var t: float = clampf(d / half, -1.0, 1.0)
	if absf(t) <= PAN_DEADZONE:
		return 0.0
	return signf(t) * (absf(t) - PAN_DEADZONE) / (1.0 - PAN_DEADZONE)


func _back_to_strategy(note: String, clear_plan: bool) -> void:
	if clear_plan:
		StrikePlan.clear()
	ContentResolver.set_level_file("")
	print("[strike] " + note)
	get_tree().change_scene_to_file(STRATEGY_SCENE)


# ---------------------------------------------------------------- 界面

func _build_hud() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 4
	add_child(layer)
	_hud_bg = ColorRect.new()
	_hud_bg.color = Color(0.05, 0.06, 0.08, 0.72)
	layer.add_child(_hud_bg)
	_hud = Label.new()
	_hud.add_theme_font_size_override("font_size", 16)
	_hud.add_theme_color_override("font_color", C_TEXT)
	layer.add_child(_hud)


## 状态行永远带弹头前缀：玩家不该靠猜"刚才打的是核还是常规"。
func _set_status(text: String) -> void:
	_status = text
	if _hud == null:
		return
	_hud.text = "【%s】%s" % [StrikePlan.warhead_label(_warhead), text]
	_hud.add_theme_color_override("font_color",
		Color(0.72, 1.0, 0.62) if _warhead == StrikePlan.WARHEAD_NUKE else C_TEXT)
	var size := _hud.get_minimum_size()
	var vp := get_viewport_rect().size
	_hud.position = Vector2((vp.x - size.x) * 0.5, 18.0)
	_hud_bg.position = _hud.position + Vector2(-10.0, -4.0)
	_hud_bg.size = size + Vector2(20.0, 8.0)


# ---------------------------------------------------------------- 绘制

func _draw() -> void:
	if mode == StrikePlan.MODE_TARGETING:
		_draw_aim()
		return
	if mode != StrikePlan.MODE_STRIKE:
		return
	# 弹体 → 目标的一条淡线：空中层没有影子，靠这条线读出"它正对着哪"
	if is_instance_valid(_missile):
		draw_line(_last_pos, _target_world, C_TRACK, 1.5)
		draw_circle(_last_pos, 4.0, C_TRACK)
	# 核辐射区：引擎那片 DamageNature 只在特效层开花，这里把范围画实
	if _rad_radius > 0.0:
		_draw_radiation()


func _draw_radiation() -> void:
	var r := _rad_radius
	draw_circle(_impact, r, C_RAD_FILL)
	draw_arc(_impact, r, 0.0, TAU, 128, C_RAD, 2.5)
	# 一圈向内的呼吸环：读得出"这是一片还在持续的伤害区"，不是一次性的炸点
	var breathe := 0.94 + 0.05 * sin(_time * 2.4)
	draw_arc(_impact, r * breathe, 0.0, TAU, 96, Color(C_RAD.r, C_RAD.g, C_RAD.b, 0.35), 1.5)
	var font := ThemeDB.fallback_font
	draw_string(font, _impact + Vector2(-46.0, -r - 10.0), "核辐射区 %.0f" % r,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 16, C_RAD)


func _draw_aim() -> void:
	var at := to_local(get_global_mouse_position())
	var r := 22.0
	draw_arc(at, r, 0.0, TAU, 32, C_AIM, 2.0)
	draw_line(at - Vector2(r * 1.6, 0.0), at - Vector2(r * 0.4, 0.0), C_AIM, 1.5)
	draw_line(at + Vector2(r * 0.4, 0.0), at + Vector2(r * 1.6, 0.0), C_AIM, 1.5)
	draw_line(at - Vector2(0.0, r * 1.6), at - Vector2(0.0, r * 0.4), C_AIM, 1.5)
	draw_line(at + Vector2(0.0, r * 0.4), at + Vector2(0.0, r * 1.6), C_AIM, 1.5)
	var font := ThemeDB.fallback_font
	draw_string(font, at + Vector2(18.0, -18.0), "打击点", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_AIM)
