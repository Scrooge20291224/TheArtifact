class_name VisionView
extends RefCounted

## 视野呈现（v0.0.5 view 层，DESIGN §19）。
##
## 职责边界：把仿真层的 `Perception`（与 AI 索敌同源的可见多边形）接到 `FogLayer` 上。
##   - 算：全交给 `Perception.polygon()`，玩家黑幕与 AI 感知共用一份结果，
##     不存在"玩家被蒙住、敌人全知"的两套口径；
##   - 画：全交给 `FogLayer`，本类只负责灌 poly / holes / radius / enabled；
##   - 遮挡表：从宿主里的 NatureBlocker 归并包络线段（`TerrainRules.rect_envelopes`），
##     砖缝不进表，擦缝射线不会漏光。
##
## 与旧 6200 行 arena.gd 的区别：这里不读战役、不碰 HUD、不写玩家位姿，
## 只依赖 sim.nature / sim.get_children() / 玩家装配体，测试可单独实例化。

const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const FogLayerScript = preload("res://engine/view/fog_layer.gd")
const NatureBlockerScript = preload("res://engine/sim/world/nature_blocker.gd")
const AssemblyBodyScript = preload("res://engine/sim/body/assembly.gd")

## 正面最远视距（侧面/背面按 Perception 的方向性衰减）。
const VISION_RADIUS := 1500.0

var radius: float = VISION_RADIUS
## 调试开关：false = 全图可见（仅用于排查，不影响 AI 口径）。
var fog_enabled := true
var perception = null
var fog = null

var _host: Node2D = null
var _sim = null
var _occluder_timer := 0.0
var _fog_facing := Vector2.ZERO
var _fog_ready := false
var _fog_tick := 0
var _fog_div := 2


func setup(host: Node2D, sim) -> void:
	_host = host
	_sim = sim
	perception = PerceptionScript.new(host.get_world_2d().direct_space_state)
	perception.nature = sim.nature
	fog = FogLayerScript.new()
	host.add_child(fog)
	refresh_occluders()


## 重建遮挡线段表。带高度表达的墙（max_height>0）不进 2D 表：
## 它们在 NatureStack 里有随血量缩放的高度层，地形遮挡走 los_block_t，
## 2D 投影不认识高度，会把半血墙误判成全高（与旧版同一口径）。
func refresh_occluders() -> void:
	if perception == null or _sim == null:
		return
	var plain_rects: Array = []
	for c in _sim.get_children():
		if c is NatureBlockerScript and (c as NatureBlockerScript).max_height <= 0.0:
			plain_rects.append((c as NatureBlockerScript).rect)
	perception.set_segments(TerrainRulesScript.rect_envelopes(plain_rects))
	_fog_ready = false


func update(delta: float, zoom: float) -> void:
	if fog == null or perception == null or _sim == null:
		return
	var car = _sim.player_assembly
	if not fog_enabled or not is_instance_valid(car):
		fog.enabled = false
		fog.queue_redraw()
		_fog_ready = false
		return
	# 墙表每 0.5 秒扫一次；没有墙时回退物理空间查询。
	_occluder_timer -= delta
	if _occluder_timer <= 0.0:
		_occluder_timer = 0.5
		refresh_occluders()
	if perception.segments.is_empty():
		perception.space = _host.get_world_2d().direct_space_state
	# 自适应预算：视野多边形算得慢就降频（30→20→15Hz），算得快恢复 30Hz。
	_fog_tick += 1
	if _fog_ready and _fog_tick % _fog_div != 0:
		fog.enabled = true
		return
	var eye: Vector2 = car.global_transform * car.center_of_mass
	var facing: Vector2 = car.get_control_forward()
	var moved: bool = not _fog_ready or fog.eye.distance_to(eye) > 0.75
	var turned: bool = not _fog_ready or _fog_facing.angle_to(facing) > 0.012
	if moved or turned:
		var t0 := Time.get_ticks_usec()
		var player_eye: float = TerrainRulesScript.chassis_eye(car.chassis)
		fog.poly = perception.polygon(eye, radius, facing, 0.2, 1.5, player_eye)
		var poly_us := Time.get_ticks_usec() - t0
		_fog_div = 2 if poly_us < 2500 else (3 if poly_us < 4000 else 4)
		fog.eye = eye
		fog.holes = _expose_holes(car, eye, player_eye)
		_fog_facing = facing
		_fog_ready = true
		fog.queue_redraw()
	# 涂黑范围必须盖满整屏：镜头拉远时屏幕半对角会超出视野圆，
	# 不盖满就会在黑幕边缘露出"视距外"的地形。
	var half_diag: float = (_host.get_viewport_rect().size * 0.5).length()
	fog.radius = maxf(radius * 1.02, half_diag / maxf(zoom, 0.01) + 64.0)
	fog.enabled = true


## 暴露洞：车心在阴影里、但车顶高出遮挡面被看见的敌车，在其外接圆处挖亮区。
## 判据与 AI 索敌同源（los_ok），所以"太高了反而暴露位置"两边口径一致。
func _expose_holes(car, eye: Vector2, player_eye: float) -> Array:
	var out: Array = []
	var iff: int = car.own_iff()
	for other in AssemblyBodyScript._all_bodies:
		if other == car or not is_instance_valid(other) or other.is_ballistic:
			continue
		if not other.controlled or not other.is_hostile_to(iff):
			continue
		var p: Vector2 = other.global_transform * other.center_of_mass
		if fog.poly.size() >= 3 and Geometry2D.is_point_in_polygon(p, fog.poly):
			continue
		var visible := false
		if perception.nature != null:
			visible = TerrainRulesScript.los_ok(perception.nature, eye, p,
				player_eye, TerrainRulesScript.chassis_eye(other.chassis))
		else:
			visible = not perception.line_blocked(eye, p)
		if visible:
			out.append({"pos": p, "radius": other.clearance_radius()})
	return out
