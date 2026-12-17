extends Node2D

## 关卡前阶段导演的公共基座（DESIGN §25.14 ⑥ / §26.12.2）。
##
## 「关卡开始之前，先让玩家做一件事」这类阶段已经有两个：
##   观瞄打击（`strike_mission.gd`）与空投布场（`deploy_place.gd`）。
## 两者真正不同的只有**规则**（打哪一发、把谁放在哪），完全相同的有一大堆：
## 自己建一台相机、鼠标贴边平移、屏幕顶部一行状态、把场上输入整段接管。
## 公共部分收在这里，以后再加一种关前阶段（撤离准备、侦察标点…）只写规则。
##
## arena 只认三条接口，不认"是哪个导演"：
##   * `wants_input(event)` → 这一下归我；
##   * `handle_input(event)` → 我怎么处理；
##   * `tick(delta)` → 每帧推进（在物理帧里调，所以里面可以查物理空间）。

const C_TEXT := Color(0.92, 0.96, 1.0, 0.96)

## 满偏（鼠标贴边）时的相机平移速度（px/s）
const PAN_SPEED := 1100.0
## 屏幕中心这块死区里不移动（占半宽的比例），免得想点中心时镜头一直漂
const PAN_DEADZONE := 0.12
## 追焦时允许越过场地多少（贴边时也要看得见目标）
const CAM_MARGIN := 260.0
const ArenaSpace = preload("res://engine/sim/world/arena_space.gd")

## 关卡没带 `arena_bounds` 时的默认场地（一个战术关 = 墙到墙内沿）
const DEFAULT_BOUNDS := ArenaSpace.BOUNDS

var host = null

var _cam: Camera2D = null
var _hud: Label = null
var _hud_bg: ColorRect = null


## 舞台交给导演：记 host、把开火标志归零（"按着左键切场景"会把它带进来），
## 建好 HUD 骨架，再让子类做自己的开场。
func setup(p_host) -> void:
	host = p_host
	InputSources.mouse_fire_held = false
	_build_hud()
	_on_setup()


## 子类开场：HUD 已经在了，这里只写自己的事。
func _on_setup() -> void:
	pass


func tick(_delta: float) -> void:
	pass


func wants_input(_event: InputEvent) -> bool:
	return false


func handle_input(_event: InputEvent) -> void:
	pass


func camera() -> Camera2D:
	return _cam


## HUD 的 CanvasLayer 层号。默认 4；这一屏还有别的内容层要压住时子类覆盖它。
func hud_layer_id() -> int:
	return 4


# ---------------------------------------------------------------- 相机

## 自己建一台相机（这一屏没有"玩家车"可跟，镜头由导演拿着）。
func build_camera(at: Vector2) -> void:
	if _cam != null:
		return
	_cam = Camera2D.new()
	_cam.global_position = at
	add_child(_cam)
	_cam.enabled = true
	_cam.make_current()


## 每帧追一个目标（观测类阶段用）。`k` = 每秒收敛比例。
func follow_camera(at: Vector2, delta: float, k := 5.0) -> void:
	if _cam == null:
		return
	_cam.global_position = _cam.global_position.lerp(
		at, clampf(delta * k, 0.0, 1.0))
	_clamp_camera(CAM_MARGIN)


## 鼠标离屏幕中心越远，平移越快；回到中心就停（两个阶段共用同一套手感）。
func pan_camera_by_mouse(delta: float) -> void:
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
	_cam.global_position += off * PAN_SPEED * delta
	_clamp_camera(0.0)


## 把"鼠标离中心的距离"归一成 -1..1：死区内为 0，之后线性放大。
func _pan_axis(d: float, half: float) -> float:
	var t: float = clampf(d / half, -1.0, 1.0)
	if absf(t) <= PAN_DEADZONE:
		return 0.0
	return signf(t) * (absf(t) - PAN_DEADZONE) / (1.0 - PAN_DEADZONE)


func _clamp_camera(margin: float) -> void:
	var b := bounds()
	_cam.global_position = Vector2(
		clampf(_cam.global_position.x, b.position.x - margin, b.end.x + margin),
		clampf(_cam.global_position.y, b.position.y - margin, b.end.y + margin))


## 这一关的场地：关卡自带边界就用它（战役进出口会算好），否则按默认战术关。
func bounds() -> Rect2:
	if host != null:
		var res = host.get_meta(&"level_load", null)
		if res is Dictionary:
			var b = (res as Dictionary).get("arena_bounds", null)
			if b is Rect2 and (b as Rect2).size.x > 1.0 and (b as Rect2).size.y > 1.0:
				return b
	return DEFAULT_BOUNDS


# ---------------------------------------------------------------- 界面

func _build_hud() -> void:
	var layer := CanvasLayer.new()
	layer.layer = hud_layer_id()
	add_child(layer)
	_hud_bg = ColorRect.new()
	_hud_bg.color = Color(0.05, 0.06, 0.08, 0.76)
	layer.add_child(_hud_bg)
	_hud = Label.new()
	_hud.add_theme_font_size_override("font_size", 16)
	_hud.add_theme_color_override("font_color", C_TEXT)
	layer.add_child(_hud)


## 屏幕顶部居中的状态行（可以多行）。颜色用来区分"能放 / 不能放"这类即时判定。
func set_hud(text: String, color := C_TEXT) -> void:
	if _hud == null:
		return
	_hud.text = text
	_hud.add_theme_color_override("font_color", color)
	var size := _hud.get_minimum_size()
	var vp := get_viewport_rect().size
	_hud.position = Vector2((vp.x - size.x) * 0.5, 18.0)
	_hud_bg.position = _hud.position + Vector2(-10.0, -4.0)
	_hud_bg.size = size + Vector2(20.0, 8.0)
