extends Node2D

## 地形高度数值探针（俯视 2D 的"读数窗口"）。
##
## 为什么需要它：高度在俯视图里只能用色带/等高线"编码"给人看，读不出精确数值。
## 单测把数值打在命令行里，但手工验证是在游戏里做的——看不到命令行。
## 本组件把鼠标指向的任意点，实时显示"世界坐标 → height_at(p) 数值"，
## 让用户在游戏画面里就能验证 A 批每一条判据（钳到 0/H、侧面投影、坡上升趋势）。
##
## 严格只消费一个原语 nature.height_at(p)：不认识 NatureStack 内部、不解释斜坡数据、
## 不改任何物理规则。默认开启，F9 切换（arena 负责转发按键）。
## 平地关卡数值恒 0 但照常显示，方便确认"这关确实没有高度"。
##
## 用 Node2D 作根（要 get_global_mouse_position 取世界坐标），
## 内部挂 CanvasLayer 放 HUD（屏幕坐标、置顶）。

const FONT_SIZE := 18
const PANEL_MARGIN := Vector2(18.0, 18.0)
const PANEL_PAD := Vector2(12.0, 10.0)

var _canvas: CanvasLayer = null
var _label: Label = null
var _bg: ColorRect = null
var _nature = null
var _enabled := true


func _ready() -> void:
	_canvas = CanvasLayer.new()
	_canvas.layer = 100  # 盖在所有 HUD 之上，保证读数不被遮挡
	add_child(_canvas)
	_bg = ColorRect.new()
	_bg.color = Color(0.04, 0.06, 0.10, 0.78)
	_canvas.add_child(_bg)
	_label = Label.new()
	_label.add_theme_font_size_override("font_size", FONT_SIZE)
	_label.set("theme_override_colors/font_color", Color(0.92, 0.96, 1.0))
	_canvas.add_child(_label)
	_position_panel()


func _position_panel() -> void:
	var vs := get_viewport_rect().size
	if _label == null or _bg == null:
		return
	var sz := _label.get_combined_minimum_size() + PANEL_PAD * 2.0
	# 右下角：避开左上角的主 HUD 和右上角的 scope 面板，也避开左下角回主菜单按钮
	var pos := Vector2(vs.x - sz.x - PANEL_MARGIN.x, vs.y - sz.y - PANEL_MARGIN.y - 60.0)
	_bg.position = pos
	_bg.size = sz
	_label.position = pos + PANEL_PAD


func setup(nature) -> void:
	_nature = nature


func toggle() -> void:
	_enabled = not _enabled
	visible = _enabled
	if _enabled:
		_position_panel()


func is_enabled() -> bool:
	return _enabled


func _process(_delta: float) -> void:
	if not _enabled or _label == null:
		return
	var p := get_global_mouse_position()
	var h := 0.0
	var mu := 1.0
	if _nature != null:
		h = _nature.height_at(p)
		mu = _nature.friction_multiplier_at(p)
	_label.text = "地形探针 · 鼠标世界坐标\n" \
		+ "x=%d  y=%d\n" % [int(round(p.x)), int(round(p.y))] \
		+ "高度 height_at = %.2f\n" % h \
		+ "摩擦 friction = %.2f" % mu
	_position_panel()
