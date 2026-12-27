extends Node2D

## 地形高度数值探针（俯视 2D 的"读数窗口"）。0.0.6 terrain_probe 移植，
## 两处按 0.0.5 演进后的 API 对齐：
##   * 0.0.6 `TerrainRules.los_ground_reach` → 0.0.5 `Visibility.ground_spans`
##     （可见区间表 [ds,de,...]，最远可见距离 = 末区间右端）；
##   * `los_ok` 同步移到 Visibility（terrain_rules 只留高度原语）。
##
## 为什么需要它：高度在俯视图里只能用色带/等高线"编码"给人看，读不出精确数值。
## 单测把数值打在命令行里，但手工验证是在游戏里做的——看不到命令行。
## 本组件把鼠标指向的任意点，实时显示"世界坐标 → height_at(p) 数值"，
## 让用户在游戏画面里就能验证每一条判据（钳到 0/H、侧面投影、坡上升趋势）。
##
## 严格只消费原语 nature.height_at / friction_multiplier_at / height_layers +
## Visibility 的 LOS 判据：不认识 NatureStack 内部、不改任何物理规则。
## 默认开启，F9 整体隐藏/显示（arena_view 负责转发按键）。
## 平地关卡数值恒 0 但照常显示，方便确认"这关确实没有高度"。
##
## 2026-12-27 用户反馈：右下角与信号面板同位，两者都开着会互相重叠看不清。
## 改成与信号面板同款**可展开/收起**（标题条箭头 + 状态记忆），并挪到
## **右上角**——右下角让给信号面板一家，两边同时展开也不再叠。
##
## 用 Node2D 作根（要 get_global_mouse_position 取世界坐标），
## 内部挂 CanvasLayer 放 HUD（屏幕坐标、置顶）。

const FONT_SIZE := 16
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")

var _canvas: CanvasLayer = null
var _panel: PanelContainer = null
var _arrow: Button = null
var _label: Label = null
var _nature = null
var _player_provider: Callable = Callable()
var _enabled := true
## 收起状态（静态：与信号面板同款——一局里手动展开过一次，重开关卡仍保持）。
static var _collapsed := false
## 玩家状态提供者（arena_view 注入的 Callable）：无参调用返回
## [世界坐标: Vector2, 载具眼高: float, 朝向: Vector2]；无玩家时返回空数组。
## 视线诊断：把黑幕判据的数字直接读给手工验证——鼠标指向可疑点，
## 三个读数当场定位截断环节。


func _ready() -> void:
	_canvas = CanvasLayer.new()
	_canvas.layer = 100  # 盖在所有 HUD 之上，保证读数不被遮挡
	add_child(_canvas)
	_panel = PanelContainer.new()
	_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	# 靠右上角长出来：宽高由内容决定，收起/展开时自动往左下收放，不用手算 offset。
	_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_panel.grow_vertical = Control.GROW_DIRECTION_END
	_panel.offset_left = -12.0
	_panel.offset_top = 12.0
	_panel.offset_right = -12.0
	_panel.offset_bottom = 12.0
	_canvas.add_child(_panel)

	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 8)
	_panel.add_child(margin)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 4)
	margin.add_child(col)

	# 标题行：箭头 + 标题，与信号面板同款。整条都能点。
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 4)
	col.add_child(head)
	_arrow = Button.new()
	_arrow.flat = true
	_arrow.focus_mode = Control.FOCUS_NONE
	_arrow.custom_minimum_size = Vector2(20.0, 20.0)
	_arrow.add_theme_font_size_override("font_size", 12)
	_arrow.tooltip_text = "收起 / 展开地形探针"
	_arrow.pressed.connect(_toggle)
	head.add_child(_arrow)
	var title := Label.new()
	title.text = "地形"
	title.add_theme_font_size_override("font_size", 13)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)

	_label = Label.new()
	_label.add_theme_font_size_override("font_size", FONT_SIZE)
	_label.set("theme_override_colors/font_color", Color(0.92, 0.96, 1.0))
	col.add_child(_label)
	_apply_collapsed()


func _toggle() -> void:
	_collapsed = not _collapsed
	_apply_collapsed()


## 箭头方向 = 点下去会发生什么：▸ 收起态（点开）、▾ 展开态（点收）。
## 收起后只剩一条小标题，右上角不挡视野，也绝不与右下角的信号面板相叠。
func _apply_collapsed() -> void:
	_label.visible = not _collapsed
	_arrow.text = "▸" if _collapsed else "▾"


func setup(nature, player_provider = Callable()) -> void:
	_nature = nature
	_player_provider = player_provider


func toggle() -> void:
	_enabled = not _enabled
	visible = _enabled


func is_enabled() -> bool:
	return _enabled


func _process(_delta: float) -> void:
	if not _enabled or _label == null or _collapsed:
		return
	var p := get_global_mouse_position()
	var h := 0.0
	var mu := 1.0
	if _nature != null:
		h = _nature.height_at(p)
		mu = _nature.friction_multiplier_at(p)
	var txt := "鼠标世界坐标\n" \
		+ "x=%d  y=%d\n" % [int(round(p.x)), int(round(p.y))] \
		+ "高度 height_at = %.2f\n" % h \
		+ "摩擦 friction = %.2f" % mu
	# 视线诊断：玩家到鼠标方向的黑幕地表视线 / 两套判据 / 层数。
	# 最远可见距离 < 目标距 = 黑幕在此截断（该点在阴影里）；= 目标距 = 亮。
	# 两套判据**终点高度不同**，读数不同不是 bug：
	#   地形可见 —— 终点 = 该点地表高（黑幕画的就是它）；
	#   单位可见 —— 终点 = 该点地表高 + 眼高（站个兵，头部探出遮挡面算被看见）。
	if _nature != null and _player_provider.is_valid():
		var st: Array = _player_provider.call()
		if st.size() >= 3:
			var pos: Vector2 = st[0]
			var eye: float = st[1]
			var to_m: Vector2 = p - pos
			var dist := to_m.length()
			var g := 0.0
			if dist > 1.0:
				var spans := VisibilityScript.ground_spans(
					_nature, pos, to_m.normalized(), dist, eye)
				if spans.size() >= 2:
					g = spans[spans.size() - 1]
			var ok_ground: bool = VisibilityScript.los_ok(
				_nature, pos, p, eye, 0.0)
			var ok_unit: bool = VisibilityScript.los_ok(
				_nature, pos, p, eye, eye)
			var nl: int = _nature.height_layers().size()
			txt += "\n── 视线诊断（玩家→鼠标）──\n" \
				+ "地表视线 ground = %.0f / 目标距 %.0f %s\n" % [g, dist,
					"亮" if g >= dist - 1.0 else "黑幕截断"] \
				+ "地形可见（黑幕口径）= %s\n" % ("亮" if ok_ground else "黑") \
				+ "单位可见（站个兵）  = %s\n" % ("可见" if ok_unit else "不可见") \
				+ "眼高=%.0f  地形层=%d" % [
					_nature.height_at(pos) + eye, nl]
	_label.text = txt
