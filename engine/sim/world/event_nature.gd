class_name EventNature
extends Node2D

## 事件型 Nature（DESIGN §25.13）：**完全不影响物理**。
##
## 没有碰撞体、不进 `NatureStack`、不挡视线、不挡子弹、不参与任何伤害结算——
## 它只是一块"区域"，每帧回答一个问题：**谁在区域里**。进来 / 离开各发一个信号，
## 第一次进来再发一次 `triggered`；子类只实现"事件发生时做什么"（撤离、占领、补给……），
## 判定与绘制全留在这里。
##
## 为什么不直接用 `Area2D`：Area2D 要进物理服务器、参与碰撞对与层管理，
## 还会因为"静止判定区被物理推挤"产生噪声；这里只需要按矩形比一个坐标。

## 有谁进了区域（每进一次发一次）
signal entered(asm)
## 有谁离开了区域
signal left(asm)
## 首次进入（`repeatable=false`）或每次进入（`repeatable=true`）时发一次
signal triggered(asm)

var rect := Rect2()
var visual: Dictionary = {}
## 事件类型（数据里的 `event`，如 "evac"）。建场时按它选子类，基类只用来打印。
var event_id := &""
## 判定对象："player" = 只看焦点玩家；"any" = 场上所有装配体。
var target := "player"
## 可重复触发。默认一次：事件通常只该发生一次（撤离点走一次就该进下一层）。
var repeatable := false
## 宿主（arena / 关卡脚本）：只读它的 `player_assembly` 与 `assemblies`，不反向依赖。
var host = null
## 显示文字（来自材质 label，如「撤离点」）
var label := ""

var _fired := false
var _inside: Dictionary = {}


func setup(p_host, p_rect: Rect2, p_visual: Dictionary, p_event: StringName,
		p_label := "", p_target := "player", p_repeatable := false) -> void:
	host = p_host
	rect = p_rect
	visual = p_visual
	event_id = p_event
	label = p_label
	target = p_target
	repeatable = p_repeatable
	position = p_rect.get_center()
	queue_redraw()


## 每帧只比坐标，不碰物理。玩家还没出生 / 已析构时什么都不判定。
func _process(_delta: float) -> void:
	if not is_instance_valid(host):
		return
	var now := {}
	for asm in _watched():
		if not is_instance_valid(asm):
			continue
		if not rect.has_point(asm.global_position):
			continue
		now[asm] = true
		if not _inside.has(asm):
			entered.emit(asm)
			_maybe_trigger(asm)
	for asm in _inside:
		if is_instance_valid(asm) and not now.has(asm):
			left.emit(asm)
	_inside = now


## 子类钩子：事件真的发生时要做什么。基类什么都不做。
func _on_trigger(_asm) -> void:
	pass


func _watched() -> Array:
	if target == "any":
		var all = host.get("assemblies")
		return all if all is Array else []
	if is_instance_valid(host.player_assembly):
		return [host.player_assembly]
	return []


func _maybe_trigger(asm) -> void:
	if _fired and not repeatable:
		return
	_fired = true
	print("[event] %s 触发（%s）" % [label, String(event_id)])
	triggered.emit(asm)
	_on_trigger(asm)


## 画法：填充 + 描边 + 内缩高光（和 marker 同一套 visual 字段），中间写事件名。
## 不画任何物理轮廓——它本来就不挡路。
func _draw() -> void:
	var half := rect.size * 0.5
	var r := Rect2(-half, rect.size)
	var fill: Color = visual.get("fill", Color(0, 0, 0, 0))
	var border: Color = visual.get("border", Color(0, 0, 0, 0))
	var highlight: Color = visual.get("highlight", Color(0, 0, 0, 0))
	if fill.a > 0.0:
		draw_rect(r, fill, true)
	if border.a > 0.0:
		draw_rect(r, border, false, 3.0)
	if highlight.a > 0.0:
		var inner := Rect2(r.position + Vector2(7.0, 7.0), r.size - Vector2(14.0, 14.0))
		if inner.size.x > 0.0 and inner.size.y > 0.0:
			draw_rect(inner, highlight, false, 2.0)
	if label.is_empty():
		return
	var font := ThemeDB.fallback_font
	var size := 14
	var w := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	var color := Color(0.75, 1.0, 0.82, 0.95) if border.a <= 0.0 else border.lightened(0.25)
	draw_string(font, Vector2(-w * 0.5, 0.5), label, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)
