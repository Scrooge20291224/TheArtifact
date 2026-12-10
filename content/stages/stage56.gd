extends "res://content/level.gd"

## 阶段 56：**敌人的视野**验收场（DESIGN §19）。
##
## 场上两台"有人操作的敌车"（单模块载具），它们不画自己的黑幕，也不开火——
## 只用与玩家完全相同的那套感知（`systems/perception.gd`）去看：
##   · Nature：看得见的那几段墙轮廓与顶点坐标；
##   · Artifact：看得见的那几块模块轮廓与顶点坐标。
## 行为只有一条链：看不见 → 原地不动；看见 → 转正靠近；进 300 → 松油刹住。
##
## 判据（都在 HUD/调试图层上直接读）：
##   ① 你站在纵墙后面时，敌车一动不动（它没有"全知"）；
##   ② 你绕到纵墙端头露头，对应那台开始转、开始靠近；
##   ③ 你缩回墙后，它立刻停（不会再往你最后出现的位置追）；
##   ④ 它靠近到 300 左右就停住，不再压上来。

const VisionAI = preload("res://content/ai/vision_ai.gd")


## 感知调试图层：画的是**敌人的感知结果**，不是敌人的视野表现。
##   青色折线 = 它这一帧的可见多边形（和玩家的黑幕边界是同一套算法）；
##   品红轮廓 + 圆点 = 它看见的 Nature 轮廓与顶点坐标；
##   黄色轮廓 + 圆点 = 它看见的 Artifact 轮廓与顶点坐标。
## 玩家自己的黑幕在 z=90，这层压到 95：**黑幕之上仍能看到敌车"看见"了什么**，
## 这样才能直接对比"我瞎着的地方，它是不是也瞎"。
class SightLayer extends Node2D:
	var brains: Array = []
	var target = null
	var show_debug := true

	func _ready() -> void:
		z_index = 95

	func _process(_delta: float) -> void:
		queue_redraw()

	func _draw() -> void:
		if not show_debug:
			return
		var font := ThemeDB.fallback_font
		for b in brains:
			if b == null or not is_instance_valid(b.self_assembly):
				continue
			var origin: Vector2 = b.self_assembly.global_position
			# ① 可见多边形
			var poly: PackedVector2Array = b.sight_poly
			if poly.size() >= 3:
				var loop := poly.duplicate()
				loop.append(poly[0])
				draw_polyline(loop, Color(0.25, 0.95, 1.0, 0.55), 1.0)
			# ② 看见的 Nature：轮廓 + 顶点
			for part in b.seen_nature:
				_outline(part, Color(1.0, 0.25, 0.85, 0.9), true)
			# ③ 看见的 Artifact：轮廓 + 顶点
			for part in b.seen_artifacts:
				_outline(part, Color(1.0, 0.85, 0.20, 0.95), true)
			# ④ 状态行：看见没看见、还差多远
			var tag := "看见" if b.sees_target else "看不见"
			var col := Color(1.0, 0.45, 0.35) if b.sees_target else Color(0.65, 0.72, 0.80)
			draw_string(font, origin + Vector2(-40.0, -46.0),
				"%s · %.0f" % [tag, b.last_dist],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 14, col)
			if b.sees_target and is_instance_valid(target):
				draw_line(origin, target.global_position, Color(1.0, 0.45, 0.35, 0.35), 1.0)

	func _outline(part: PackedVector2Array, col: Color, dots: bool) -> void:
		if part.size() < 2:
			return
		var loop := part.duplicate()
		loop.append(part[0])
		draw_polyline(loop, col, 1.0)
		if dots:
			for q in part:
				draw_circle(q, 2.0, col)


var _brains: Array = []
var _layer = null


func setup(a) -> void:
	api = a
	# 视野限制打开：这一关要的就是"双方同样瞎"。黑幕是玩家的表现手法，
	# 敌人的那份多边形只进决策、不画（只有调试层把它画出来当验收工具）。
	if api.caps != null:
		api.caps.limit_player_vision = true
	# 一道纵墙把出生点与敌车隔开；两块掩体制造"只露一个角"的遮挡。
	api.spawn_wall(Vector2(520.0, 0.0), Vector2(40.0, 560.0))
	api.spawn_wall(Vector2(760.0, -520.0), Vector2(160.0, 120.0))
	api.spawn_wall(Vector2(760.0, 520.0), Vector2(160.0, 120.0))
	var rects: Array = api.nature_rects()
	_spawn_enemy(Vector2(900.0, -300.0), rects)
	_spawn_enemy(Vector2(900.0, 300.0), rects)
	_layer = SightLayer.new()
	_layer.brains = _brains
	_layer.target = api.player()
	api.game.add_child(_layer)
	hint = "两台敌车用与你相同的视野判定：看不见就停 · 看见就靠近 · 进 300 刹住 · F9 开关感知调试"


func _spawn_enemy(pos: Vector2, rects: Array) -> void:
	var asm = api.spawn([{
		"def": DemoDefs.minotaur(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}], pos)
	if asm == null:
		return
	# 面朝 -X：出生就朝着玩家来的方向，先验"看得见但不该动"的初始状态
	asm.rotation = PI
	var ai = VisionAI.new()
	ai.setup(asm, api.player(), rects)
	api.control(asm, ai)
	_brains.append(ai)


func on_key(event: InputEventKey) -> bool:
	if event.physical_keycode != KEY_F9:
		return false
	if _layer == null:
		return true
	_layer.show_debug = not _layer.show_debug
	_layer.queue_redraw()
	api.set_hint("感知调试：%s（青=可见多边形 · 品红=看见的墙 · 黄=看见的模块）" %
		("开" if _layer.show_debug else "关"))
	return true
