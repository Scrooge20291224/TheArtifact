class_name EwView
extends Node2D

## 电子战可视化（DESIGN §28.4）：**入侵链路虚线 + 拔河条**。
##
## 纯只读层：每帧照 `sim.duels` 重画，不产生任何状态、不改任何判据。
## 单独一个节点而不是塞进 arena 的 `_draw`——arena 那张画布只在加载/缩放时重绘，
## 而条子要跟着进度每帧动，必须有自己的一层。
##
## 端点取"攻方无线模块 → 被夺模块"：链路本来就是两个无线模块之间的事，
## 画在目标模块中心会看起来像"黑客模块连到了车壳上"。

## 入侵链路（0.0.6 的红色虚线，这里用橙红，和"敌方"的红区分开）
const C_LINK := Color(1.0, 0.52, 0.22, 0.9)
const C_BAR_BG := Color(0.05, 0.06, 0.08, 0.88)
## 攻方视角：你在赢 = 绿；守方视角：你在输 = 红。
const C_BAR_ATK := Color(0.35, 0.95, 0.65, 0.95)
const C_BAR_DEF := Color(0.95, 0.42, 0.42, 0.95)
const C_BAR_EDGE := Color(1.0, 1.0, 1.0, 0.35)
const BAR_W := 64.0
const BAR_H := 8.0
## 条子离模块中心的抬升：压住模块本体就看不见模块被打成什么状态了。
const BAR_LIFT := 34.0

var _sim = null


func setup(_host, sim) -> void:
	_sim = sim
	# 盖过黑幕（VisionView 的 fog 在 90）：否则阴影里的拔河完全看不见。
	z_index = 95


func _process(_delta: float) -> void:
	if _sim != null and _sim.duels != null and not _sim.duels.duels.is_empty():
		queue_redraw()


func _draw() -> void:
	if _sim == null or _sim.duels == null:
		return
	var me = _sim.player_assembly
	for d in _sim.duels.duels:
		var t = d["target"]
		if t == null or not is_instance_valid(t):
			continue
		var host = t.assembly
		if host == null or not is_instance_valid(host):
			continue
		var tp: Vector2 = host.module_world_position(t)
		# 链路：攻方电子战模块 → 被夺模块（黑客模块本身就是无线模块，同一个查找口径）
		if is_instance_valid(d["attacker"]):
			var mine = d["attacker"].wireless_module()
			if mine != null:
				draw_dashed_line(d["attacker"].module_world_position(mine), tp,
					C_LINK, 2.0, 10.0)
		_draw_bar(d, tp, me)


func _draw_bar(d: Dictionary, at: Vector2, me) -> void:
	var r := Rect2(at + Vector2(-BAR_W * 0.5, -BAR_LIFT - BAR_H * 0.5),
		Vector2(BAR_W, BAR_H))
	draw_rect(r, C_BAR_BG, true)
	var p: float = clampf(float(d.get("progress", 0.0)), 0.0, 1.0)
	if p > 0.0:
		var col: Color = C_BAR_DEF if (me != null and d["attacker"] != me) else C_BAR_ATK
		draw_rect(Rect2(r.position, Vector2(BAR_W * p, BAR_H)), col, true)
	draw_rect(r, C_BAR_EDGE, false, 1.0)
