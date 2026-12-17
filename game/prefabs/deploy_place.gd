extends Node2D

## 空投布场导演（DESIGN §26.12 P4b）：带编队进关后，**先把载具放下来再开打**。
##
## 为什么要有这一步：原来的做法是进关当场把编队摊开（`PlayerFleet.layout_boxes`），
## 它只保证"彼此不叠"，不看墙——巨型载具偶尔正好落在一堵墙上，被物理卡死在正中间推不动。
## 这里把落点交回玩家：轮廓跟着鼠标走，**轮廓里有墙 / 矮障碍 / 载具，或者出了场地，就放不下**。
## 设定上这就是空投：放不下的（含玩家没放的）这一程没上飞机，留在舰队。
##
## 与 `strike_mission.gd` 同一类导演节点：自建相机、接管输入、自己 `_draw`。
## 布场期间关卡的物理与 AI 整段停住（`arena._physics_process` 见到这个节点只 tick 它），
## 所以"敌人在你找落点时开枪"这种事先不会发生。
##
## 三条规则（用户 2026-12-17 拍板）：
##   1) **所有**编队载具（含主控车）都由玩家放落点，主控车必须先放下；
##   2) Enter：主控车已放 → 进关；没放的从 `deploy_ids` 剔掉（等于本次不出击，账本不动）；
##      主控车没放 → **整场行动取消**，回战略地图，所有载具留在舰队；
##   3) Esc = 取消整场（同"主控车没放"）。

const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

const STRATEGY_SCENE := "res://game/scenes/strategy_map.tscn"

const C_OK := Color(0.45, 1.0, 0.55, 0.95)
const C_OK_FILL := Color(0.35, 1.0, 0.50, 0.10)
const C_BAD := Color(1.0, 0.35, 0.30, 0.95)
const C_BAD_FILL := Color(1.0, 0.30, 0.25, 0.12)
const C_PLACED := Color(0.55, 0.85, 1.0, 0.75)
const C_PLACED_FILL := Color(0.45, 0.75, 1.0, 0.08)
const C_BOUND := Color(0.45, 0.70, 1.0, 0.22)
const C_TEXT := Color(0.92, 0.96, 1.0, 0.96)
const C_WARN := Color(1.0, 0.82, 0.55, 0.96)

## 观瞄相机：满偏（鼠标贴边）时的平移速度（px/s），与打击观瞄同一口径
const PAN_SPEED := 1100.0
const PAN_DEADZONE := 0.12
## 判定收紧量：边缘正好贴墙时，物理会判成"已经挤上了"
const EPS := 2.0
## 场地内缩：贴边落地会被边界墙挤压、物理一推就飞出视野
const BOUND_INSET := 70.0
## 两台载具之间至少留的空隙
const BLOCK_GAP := 20.0

var host = null

## 这一程要放的载具（顺序 = `CampaignPlan.deploy_ids`，第 0 台是主控车）
var _ids: Array = []
## 当前选中的下标（Q/E 切换）
var _index := 0
## 已放下的落点：id → 包围盒中心（世界坐标）
var _spots := {}
## 每台的局部包围盒（AABB）：主控车用场上那台的实测值，随队用账本快照
var _boxes := {}

var _main = null
var _main_box := Rect2()
var _main_orig_pos := Vector2.ZERO
var _main_orig_rot := 0.0
var _main_layer := 0
var _main_mask := 0
var _main_visible := true
var _main_frozen := false

var _cam: Camera2D = null
var _hud: Label = null
var _hud_bg: ColorRect = null
var _legal := false
var _reason := ""
var _hint := ""
var _done := false


func setup(p_host) -> void:
	host = p_host
	_ids = []
	for id in CampaignPlan.deploy_ids:
		_ids.append(String(id))
	if _ids.is_empty():
		# 防御：没有编队就不该进来，直接放行，别把玩家困在一个空布场里
		host.finish_deploy_placement()
		queue_free()
		return
	_boxes = {}
	for id in _ids:
		var rec: Dictionary = PlayerFleet.find(id)
		_boxes[id] = PlayerFleet.spec_box(rec) if not rec.is_empty() \
			else Rect2(Vector2(-60.0, -60.0), Vector2(120.0, 120.0))
	# 主控车**已经在场**（arena 按老路径生成、内容层可能还给它外挂了模块），
	# 布场期间把它静音：隐身、去碰撞、冻结。它既是"还没空投的那台"，
	# 也不该成为自己落点的障碍。
	_main = host.player_assembly
	_park_main()
	if is_instance_valid(_main):
		var measured := _body_box(_main)
		if measured.size.x > 1.0 and measured.size.y > 1.0:
			_boxes[_ids[0]] = measured
			_main_box = measured
	InputSources.mouse_fire_held = false
	_index = 0
	_build_camera(_bounds().get_center())
	_build_hud()
	_refresh_legality()
	_refresh_status()
	print("[deploy] 空投布场：%d 台待放（主控 %s · %.0f×%.0f）· 场地 %s" % [
		_ids.size(), String(_ids[0]), box_of(String(_ids[0])).size.x,
		box_of(String(_ids[0])).size.y, str(_bounds())])


# ---------------------------------------------------------------- 输入

## 布场期间**整段接管**输入：左键是"放下"，不是开火。
func wants_input(_event: InputEvent) -> bool:
	return not _done


func handle_input(event: InputEvent) -> void:
	if _done:
		return
	if event is InputEventMouseButton:
		if event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			place_current()
		return
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match event.keycode:
		KEY_Q:
			cycle(-1)
		KEY_E:
			cycle(1)
		KEY_ENTER, KEY_KP_ENTER:
			confirm()
		KEY_ESCAPE:
			_abort("布场取消：所有载具留在舰队，回战略地图")


## Q/E 切换要放的载具（顺序切，已放下的也能切回来——再点一次就是挪位置）。
func cycle(step: int) -> void:
	if _done or _ids.size() <= 1:
		return
	select(String(_ids[posmod(_index + step, _ids.size())]))


## 直接选中某一台（`cycle` 的底层；id 不在这一程里就不动）。
func select(id: String) -> bool:
	var i := _ids.find(id)
	if i < 0:
		return false
	_index = i
	_hint = ""
	_refresh_legality()
	_refresh_status()
	queue_redraw()
	return true


# ---------------------------------------------------------------- 每帧

func tick(delta: float) -> void:
	if _done:
		return
	_tick_aim_camera(delta)
	_refresh_legality()
	_refresh_status()
	queue_redraw()


# ---------------------------------------------------------------- 查询（测试与绘制共用）

func current_id() -> String:
	if _ids.is_empty():
		return ""
	return String(_ids[_index])


## 这台载具的局部包围盒（AABB，装配体局部坐标）
func box_of(id: String) -> Rect2:
	var b = _boxes.get(id, null)
	return b if b is Rect2 else Rect2()


func spots() -> Dictionary:
	return _spots.duplicate()


func main_placed() -> bool:
	return not _ids.is_empty() and _spots.has(String(_ids[0]))


## Enter 现在会发生什么：`place` = 主控车已放，收编队进关；`cancel` = 主控车没放，整场取消。
func confirm_action() -> String:
	if _ids.is_empty():
		return "cancel"
	return "place" if main_placed() else "cancel"


## 这个落点合法吗：`{ok, reason}`。
## 判据三条（用户口径：轮廓内部不能有墙和载具，且必须整块落在场地里）：
##   1) 整块 AABB 在场地内（内缩一圈，贴边会被边界墙挤压）；
##   2) 不与已放下的轮廓重叠；
##   3) 轮廓里没有静态阻挡（墙 / 矮障碍）与场上载具——用引擎的形状查询，不自己比多边形。
func legal_at(centre: Vector2, box: Rect2, ignore_id := "") -> Dictionary:
	if box.size.x <= 0.0 or box.size.y <= 0.0:
		return {"ok": false, "reason": "这台载具量不出轮廓"}
	var rect := Rect2(centre - box.size * 0.5, box.size)
	if not _bounds().grow(-BOUND_INSET).encloses(rect):
		return {"ok": false, "reason": "超出场地"}
	for id in _spots.keys():
		if String(id) == ignore_id:
			continue
		var other := box_of(String(id))
		var orect := Rect2((_spots[id] as Vector2) - other.size * 0.5, other.size)
		if orect.grow(BLOCK_GAP).intersects(rect):
			return {"ok": false, "reason": "与已放下的 %s 重叠" % _short(String(id))}
	return _solid_at(centre, box)


## 场上有东西压在这块轮廓里吗（墙 / 矮障碍 / 载具）。
func _solid_at(centre: Vector2, box: Rect2) -> Dictionary:
	var shape := RectangleShape2D.new()
	shape.size = Vector2(maxf(box.size.x - EPS * 2.0, 2.0), maxf(box.size.y - EPS * 2.0, 2.0))
	var q := PhysicsShapeQueryParameters2D.new()
	q.shape = shape
	q.transform = Transform2D(0.0, centre)
	q.collision_mask = Types.LAYER_NATURE | Types.LAYER_LOW_OBSTACLE | Types.LAYER_ARTIFACT
	q.collide_with_bodies = true
	q.collide_with_areas = false
	var hits: Array = get_world_2d().direct_space_state.intersect_shape(q, 8)
	if hits.is_empty():
		return {"ok": true, "reason": ""}
	var who = (hits[0] as Dictionary).get("collider", null)
	if who is AssemblyBody:
		return {"ok": false, "reason": "轮廓里有一台载具"}
	return {"ok": false, "reason": "轮廓里有墙 / 矮障碍"}


## 从 `from` 起环形扫描，找第一个合法中心（工装用；玩家是自己用鼠标找的）。
## 找不到返回 `Vector2.INF`（这台在这张图上放不下）。
func find_legal_centre(id: String, from := Vector2.INF) -> Vector2:
	var box := box_of(id)
	if box.size.x <= 0.0:
		return Vector2.INF
	var centre := from if from.is_finite() else _bounds().get_center()
	# 步长跟形体走：巨舰走大步（否则环形扫描要绕几十圈），小车走小步（否则缝隙里进不去）
	var step := clampf(minf(box.size.x, box.size.y) * 0.5, 40.0, 200.0)
	var rings := int(ceil(maxf(_bounds().size.x, _bounds().size.y) / step)) + 1
	for ring in range(0, rings):
		for iy in range(-ring, ring + 1):
			for ix in range(-ring, ring + 1):
				if maxi(absi(ix), absi(iy)) != ring:
					continue
				var c := centre + Vector2(float(ix), float(iy)) * step
				if bool(legal_at(c, box, id)["ok"]):
					return c
	return Vector2.INF


# ---------------------------------------------------------------- 放下 / 收尾

## 把当前这台放在 `centre`（默认鼠标位置）。不合法就只更新提示，不改任何状态。
func place_current(centre := Vector2.INF) -> bool:
	if _done or _ids.is_empty():
		return false
	var id := current_id()
	var at: Vector2 = centre if centre.is_finite() else get_global_mouse_position()
	var box := box_of(id)
	var v := legal_at(at, box, id)
	if not bool(v["ok"]):
		_hint = "放不下：%s" % String(v["reason"])
		_refresh_status()
		queue_redraw()
		return false
	_spots[id] = at
	_hint = ""
	_index = _next_unplaced(_index)
	_refresh_legality()
	_refresh_status()
	queue_redraw()
	print("[deploy] 放下 %s：中心 %.0f,%.0f（%.0f×%.0f）" % [
		id, at.x, at.y, box.size.x, box.size.y])
	return true


## 选中下一台还没放下的（都放完了就停在原地）。
func _next_unplaced(from: int) -> int:
	for k in range(1, _ids.size() + 1):
		var i := posmod(from + k, _ids.size())
		if not _spots.has(String(_ids[i])):
			return i
	return from


## Enter：主控车已放 → 进关；没放 → 整场取消。
func confirm() -> void:
	if _done:
		return
	if confirm_action() != "place":
		_abort("主控车没放下：整场行动取消，所有载具留在舰队")
		return
	_done = true
	var main_id := String(_ids[0])
	CampaignPlan.deploy_spots = _spots.duplicate()
	CampaignPlan.drop_unplaced()
	var placed: int = CampaignPlan.deploy_ids.size()
	var left: int = _ids.size() - placed
	_restore_main(_spots[main_id])
	print("[deploy] 空投完成：放下 %d 台 · 留在舰队 %d 台 · %s" % [
		placed, left, str(CampaignPlan.deploy_ids)])
	host.finish_deploy_placement()
	queue_free()


func _abort(note: String) -> void:
	if _done:
		return
	_done = true
	_restore_main()
	print("[deploy] " + note)
	host.abort_deploy_placement()
	CampaignPlan.clear()
	ContentResolver.set_level_file("")
	get_tree().change_scene_to_file(STRATEGY_SCENE)
	queue_free()


# ---------------------------------------------------------------- 主控车的"静音"与归位

func _park_main() -> void:
	if not is_instance_valid(_main):
		return
	_main_orig_pos = _main.global_position
	_main_orig_rot = _main.rotation
	_main_layer = _main.collision_layer
	_main_mask = _main.collision_mask
	_main_visible = _main.visible
	_main_frozen = _main.freeze
	_main.visible = false
	_main.collision_layer = 0
	_main.collision_mask = 0
	_main.linear_velocity = Vector2.ZERO
	_main.angular_velocity = 0.0
	_main.freeze = true
	if _main_box.size.x <= 0.0:
		var rec: Dictionary = PlayerFleet.find(String(_ids[0])) if not _ids.is_empty() else {}
		_main_box = PlayerFleet.spec_box(rec) if not rec.is_empty() else Rect2()


## 归位：`centre` 有效 = 按落点放下；否则原样退回进场点（取消 / 没放）。
func _restore_main(centre := Vector2.INF) -> void:
	if not is_instance_valid(_main):
		return
	_main.visible = _main_visible
	_main.collision_layer = _main_layer
	_main.collision_mask = _main_mask
	_main.linear_velocity = Vector2.ZERO
	_main.angular_velocity = 0.0
	if centre.is_finite():
		# 轮廓不旋转：AABB 中心就是"落点 → 原点"的偏移
		_main.rotation = 0.0
		_main.global_position = centre - _main_box.get_center()
	else:
		_main.global_position = _main_orig_pos
		_main.rotation = _main_orig_rot
	_main.freeze = _main_frozen


## 装配体的实测 AABB（含外挂模块）。量不出来返回空矩形。
static func _body_box(asm) -> Rect2:
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	if not is_instance_valid(asm):
		return Rect2()
	for m in asm.modules:
		if not is_instance_valid(m) or m.def == null:
			continue
		var xf: Transform2D = m.local_xform
		for p in m.def.polygon:
			var q: Vector2 = xf * p
			lo = lo.min(q)
			hi = hi.max(q)
	if not (lo.is_finite() and hi.is_finite()):
		return Rect2()
	return Rect2(lo, hi - lo)


# ---------------------------------------------------------------- 场地

## 这一关的场地：战役进出口给的是真实关卡边界；没有就回落到战术关默认矩形。
func _bounds() -> Rect2:
	var res = host.get_meta(&"level_load", null)
	if res is Dictionary:
		var b = (res as Dictionary).get("arena_bounds", null)
		if b is Rect2 and (b as Rect2).size.x > 1.0 and (b as Rect2).size.y > 1.0:
			return b
	return StrikePlan.ARENA_BOUNDS


# ---------------------------------------------------------------- 相机

func _build_camera(at: Vector2) -> void:
	if _cam != null:
		return
	_cam = Camera2D.new()
	_cam.global_position = at
	add_child(_cam)
	_cam.enabled = true
	_cam.make_current()


## 鼠标离屏幕中心越远，平移越快；回到中心就停（与打击观瞄同一套手感）。
func _tick_aim_camera(delta: float) -> void:
	if _cam == null:
		return
	var half := get_viewport_rect().size * 0.5
	if half.x <= 0.0 or half.y <= 0.0:
		return
	var mouse := get_viewport().get_mouse_position()
	var off := Vector2(_pan_axis(mouse.x - half.x, half.x),
		_pan_axis(mouse.y - half.y, half.y)).limit_length(1.0)
	if off == Vector2.ZERO:
		return
	var b := _bounds()
	_cam.global_position = Vector2(
		clampf(_cam.global_position.x + off.x * PAN_SPEED * delta, b.position.x, b.end.x),
		clampf(_cam.global_position.y + off.y * PAN_SPEED * delta, b.position.y, b.end.y))


func _pan_axis(d: float, half: float) -> float:
	var t: float = clampf(d / half, -1.0, 1.0)
	if absf(t) <= PAN_DEADZONE:
		return 0.0
	return signf(t) * (absf(t) - PAN_DEADZONE) / (1.0 - PAN_DEADZONE)


# ---------------------------------------------------------------- 界面

func _build_hud() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 12
	add_child(layer)
	_hud_bg = ColorRect.new()
	_hud_bg.color = Color(0.05, 0.06, 0.08, 0.78)
	layer.add_child(_hud_bg)
	_hud = Label.new()
	_hud.add_theme_font_size_override("font_size", 16)
	_hud.add_theme_color_override("font_color", C_TEXT)
	layer.add_child(_hud)


func _refresh_legality() -> void:
	if _ids.is_empty():
		_legal = false
		_reason = ""
		return
	var id := current_id()
	var v := legal_at(get_global_mouse_position(), box_of(id), id)
	_legal = bool(v["ok"])
	_reason = String(v["reason"])


## 状态行两行：现状 + 操作。永远写清"已放下几台"，免得玩家以为漏了谁。
func _refresh_status() -> void:
	if _hud == null or _ids.is_empty():
		return
	var id := current_id()
	var box := box_of(id)
	var head := "【空投布场】已放下 %d/%d · 当前 %s（%.0f×%.0f）%s" % [
		_spots.size(), _ids.size(), _short(id), box.size.x, box.size.y,
		" · 已放下（左键可挪）" if _spots.has(id) else ""]
	var what := _hint
	if what.is_empty():
		what = "可放" if _legal else _reason
	_hud.text = "%s\n%s\nQ/E 切换载具 · 鼠标移动轮廓 · 左键放下 · Enter 出击 · Esc 取消" % [head, what]
	_hud.add_theme_color_override("font_color", C_TEXT if _legal else C_WARN)
	var size := _hud.get_minimum_size()
	var vp := get_viewport_rect().size
	_hud.position = Vector2((vp.x - size.x) * 0.5, 18.0)
	_hud_bg.position = _hud.position + Vector2(-10.0, -4.0)
	_hud_bg.size = size + Vector2(20.0, 8.0)


## 只取 id 的尾巴（`npc:xxx@3,4` → `xxx@3,4`），一长串 id 会把状态行撑爆。
func _short(id: String) -> String:
	var i := id.find(":")
	return id.substr(i + 1) if i >= 0 else id


# ---------------------------------------------------------------- 绘制

func _draw() -> void:
	if _ids.is_empty():
		return
	draw_rect(_bounds().grow(-BOUND_INSET), C_BOUND, false, 2.0)
	for id in _spots.keys():
		var box := box_of(String(id))
		var c: Vector2 = _spots[id]
		var r := Rect2(c - box.size * 0.5, box.size)
		draw_rect(r, C_PLACED_FILL, true)
		draw_rect(r, C_PLACED, false, 2.0)
		draw_circle(c, 3.0, C_PLACED)
	var cur := current_id()
	var box2 := box_of(cur)
	if box2.size.x <= 0.0:
		return
	var at := get_global_mouse_position()
	var r2 := Rect2(at - box2.size * 0.5, box2.size)
	var col := C_OK if _legal else C_BAD
	draw_rect(r2, C_OK_FILL if _legal else C_BAD_FILL, true)
	draw_rect(r2, col, false, 2.5)
	draw_line(at - Vector2(20.0, 0.0), at + Vector2(20.0, 0.0), col, 1.5)
	draw_line(at - Vector2(0.0, 20.0), at + Vector2(0.0, 20.0), col, 1.5)
