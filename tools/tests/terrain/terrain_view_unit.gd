extends Node2D

## 【测试工装 · 不属于引擎】地形高度视觉层单测（0.0.6 terrain_view/terrain_probe 移植）。
## headless 下不真画（draw_* 只许在 _draw 里），断言烘焙产物：
##   * 平地 → 烘焙全空（一行都不画的语义）
##   * 高台 → 联通区并集 1 片、四边崖线、台缘一圈等高线、台内无等高线
##   * 重叠层 → 并集裁剪后不重叠（色带只涂一次的语义）
##   * invalidate → 改高度后重烘焙产物随之变化
##   * 探针 → 默认开、toggle 翻转、_process 构建读数不崩
## 用法：godot --headless --path . res://tools/tests/terrain/terrain_view_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const NatureStackScript = preload("res://engine/sim/world/nature_stack.gd")
const TerrainViewScript = preload("res://engine/view/terrain_view.gd")
const TerrainProbeScript = preload("res://engine/view/terrain_probe.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[terrain_view] 地形视觉层单测")
	_t_flat_bakes_nothing()
	_t_plateau_cliff_and_contour()
	_t_overlap_union_clip()
	_t_invalidate_rebake()
	_t_probe_toggle()
	print("[terrain_view] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
	else:
		_fail += 1
		print("  FAIL: " + msg)


func _plain() -> NatureStackScript:
	var stack := NatureStackScript.new()
	var plain := NatureStackScript.Layer.new()
	plain.id = &"plain"
	plain.priority = 0
	stack.add_layer(plain)
	return stack


func _rect_layer(id: String, r: Rect2, height, priority := 5) -> NatureStackScript.Layer:
	var layer := NatureStackScript.Layer.new()
	layer.id = StringName(id)
	layer.priority = priority
	layer.height = height
	layer.area = PackedVector2Array([
		r.position, Vector2(r.end.x, r.position.y),
		r.end, Vector2(r.position.x, r.end.y)])
	return layer


func _bake(view, stack) -> void:
	view._sample(stack)
	view._bake(stack)


## 平地：_max_h < 0.01 → 烘焙全空（draw_into 直接 return 的语义基础）。
func _t_flat_bakes_nothing() -> void:
	var view := TerrainViewScript.new()
	_bake(view, _plain())
	_ok(view._max_h < 0.01, "平地最大高度 = 0")
	_ok(view._union.is_empty() and view._band_polys.is_empty()
		and view._cliff_segs.is_empty() and view._contour_segs.is_empty(),
		"平地烘焙产物全空")


## 高台 180：四边崖线 + 台缘一圈等高线 + 台内无等高线。
func _t_plateau_cliff_and_contour() -> void:
	var stack := _plain()
	var plateau := _rect_layer(&"plateau", Rect2(-300, -200, 500, 400), 180.0)
	stack.add_layer(plateau)
	var view := TerrainViewScript.new()
	_bake(view, stack)
	_ok(view._max_h >= 179.9, "采样读出台面 180（实测 %.1f）" % view._max_h)
	_ok(view._union.size() == 1, "高度区域并集 1 片")
	_ok(view._cliff_segs.size() == 4,
		"高台四边都是崖线（内外高差 180 ≥ 18；实测 %d 条）" % view._cliff_segs.size())
	# 台缘一圈：格子跨 20 间隔 → 至少 4 条（周长 1800px / 40px 步长 ≈ 45 条）
	_ok(view._contour_segs.size() >= 20,
		"台缘等高线成圈（实测 %d 条）" % view._contour_segs.size())
	# 台内无等高线：常数控只在与 0 交界跨层，台内采样全 180
	var inner := 0
	for s in view._contour_segs:
		if absf(s["a"].x + 50.0) < 120.0 and absf(s["a"].y) < 120.0:
			inner += 1
	_ok(inner == 0, "台面内部无等高线（实测 %d 条）" % inner)


## 重叠两层（180 与 100）：并集裁剪后互不重叠（色带半透明不叠深的前提）。
func _t_overlap_union_clip() -> void:
	var stack := _plain()
	stack.add_layer(_rect_layer(&"high", Rect2(-300, -200, 500, 400), 180.0))
	stack.add_layer(_rect_layer(&"low", Rect2(0, -200, 500, 400), 100.0))
	var view := TerrainViewScript.new()
	_bake(view, stack)
	_ok(view._union.size() == 2, "重叠裁剪后并集 2 片（实测 %d）" % view._union.size())
	# 逐片验证互不重叠：任两片的求交结果必须为空
	var overlap := false
	for i in view._union.size():
		for j in range(i + 1, view._union.size()):
			if not Geometry2D.intersect_polygons(
					view._union[i], view._union[j]).is_empty():
				overlap = true
	_ok(not overlap, "并集片两两不重叠")


## invalidate：改层高度 → 重烘焙崖线消失（墙塌了红崖线自动撤）。
func _t_invalidate_rebake() -> void:
	var stack := _plain()
	var plateau := _rect_layer(&"plateau", Rect2(-300, -200, 500, 400), 180.0)
	stack.add_layer(plateau)
	var view := TerrainViewScript.new()
	_bake(view, stack)
	_ok(view._cliff_segs.size() == 4, "烘焙后有 4 条崖线")
	plateau.height = 10.0
	view.invalidate()
	_bake(view, stack)
	_ok(view._cliff_segs.is_empty(),
		"高度降到 10（< 崖阈值 18）后崖线消失（实测 %d 条）" % view._cliff_segs.size())
	_ok(view._max_h <= 10.01, "重采样后最大高度 10（实测 %.1f）" % view._max_h)


## 探针：默认开、toggle 翻转、挂树跑一帧 _process 不崩（headless 鼠标在原点）。
func _t_probe_toggle() -> void:
	var probe := TerrainProbeScript.new()
	_ok(probe.is_enabled(), "探针默认开启")
	add_child(probe)
	await get_tree().process_frame
	probe.setup(_plain(), Callable())
	probe._process(0.0)
	_ok(probe._label != null and probe._label.text.contains("鼠标世界坐标"),
		"一帧后读数面板有文本")
	probe.toggle()
	_ok(not probe.is_enabled() and not probe.visible, "toggle 后隐藏")
	probe.toggle()
	_ok(probe.is_enabled() and probe.visible, "再 toggle 恢复")
	# 收起/展开（2026-12-27 用户反馈：与信号面板同款，右上角可收）。
	probe._toggle()
	_ok(not probe._label.visible and probe._arrow.text == "▸",
		"收起后只剩标题条（读数隐藏、箭头朝右）")
	probe._process(0.0)
	_ok(probe._label.text.is_empty() or probe._label.text.contains("鼠标世界坐标"),
		"收起期间 _process 不崩")
	probe._toggle()
	_ok(probe._label.visible and probe._arrow.text == "▾",
		"展开恢复（读数可见、箭头朝下）")
