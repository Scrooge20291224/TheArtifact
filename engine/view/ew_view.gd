class_name EwView
extends Node2D

## 电子战可视化（DESIGN §28.4 / §28.8）：**入侵链路虚线 + 拔河条 + 选中/瞄准/停手/锁标记**。
##
## 纯只读层：每帧照 `sim.duels` / `sim.player_assembly` 重画，不产生任何状态、不改任何判据。
## 单独一个节点而不是塞进 arena 的 `_draw`——arena 那张画布只在加载/缩放时重绘，
## 而条子要跟着进度每帧动，必须有自己的一层。
##
## 端点取"攻方无线模块 → 守方无线模块"：链路本来就是两个无线模块之间的事，
## 画在目标模块中心会看起来像"黑客模块连到了车壳上"。
## 连线画在**持续存在的入侵关系**上（0.0.6 体验），夺完一块不会跟着消失，
## 直到断链、主动撤销或目标无线模块被毁。

## 入侵链路（0.0.6 的红色虚线，这里用橙红，和"敌方"的红区分开）
const C_LINK := Color(1.0, 0.52, 0.22, 0.9)
const C_BAR_BG := Color(0.05, 0.06, 0.08, 0.88)
## 攻方视角：你在赢 = 绿；守方视角：你在输 = 红。
const C_BAR_ATK := Color(0.35, 0.95, 0.65, 0.95)
const C_BAR_DEF := Color(0.95, 0.42, 0.42, 0.95)
const C_BAR_EDGE := Color(1.0, 1.0, 1.0, 0.35)
## 右键多选的进攻目标（0.0.6 黄框）与敌方在我车上的瞄准（红四角括号）
const C_SEL := Color(1.0, 0.88, 0.25, 0.95)
const C_AIMED := Color(1.0, 0.30, 0.30, 0.95)
## D12 子树锁（青色方框 + 锁字）
const C_LOCK := Color(0.35, 0.90, 1.0, 0.9)
const C_STOP := Color(0.85, 0.85, 0.85, 0.9)
const BAR_W := 96.0
const BAR_H := 8.0
## 条子离模块中心的抬升：压住模块本体就看不见模块被打成什么状态了。
const BAR_LIFT := 34.0
## 多个模块贴得很近时按场序错开，避免两条完全重叠（0.0.6 同款）。
const BAR_STACK := 3.0
## 标记框的半边长（模块质心周围）
const MARK_HALF := 22.0

var _sim = null
## 视图宿主（arena_view）：只读它的 `hijack_sel`（黄框），不另存一份选中状态。
var host = null


func setup(_host, sim) -> void:
	_sim = sim
	host = _host
	# 盖过黑幕（VisionView 的 fog 在 90）：否则阴影里的拔河完全看不见。
	z_index = 95


func _process(_delta: float) -> void:
	if _sim != null:
		queue_redraw()


func _draw() -> void:
	if _sim == null or _sim.duels == null:
		return
	var me = _sim.player_assembly
	_draw_selection(me)
	if is_instance_valid(me):
		# 持续入侵链路：我方发起的每条关系一条虚线。0.0.6 `_draw_link_arrows` 原样：
		# 端点 = 双方 `wireless_module()` 现算，攻方端兜底无 → 不画；
		# 被攻方端兜底：无线模块不在（被 EMP 打满且无别的 bank 模块）时锚回
		# **被夺的那块本体**（e.target）——线仍落在无线/黑客模块上，不漂。
		for b in _sim.assemblies:
			if not is_instance_valid(b) or b == me:
				continue
			for e in b.intrusions:
				if e.get("by") != me:
					continue
				var host_wl = me.wireless_module()
				var tgt = e.get("target")
				var anchor = b.wireless_module()
				if anchor == null:
					anchor = tgt if is_instance_valid(tgt) else b.controller_module
				if host_wl == null or anchor == null \
						or not is_instance_valid(anchor.assembly):
					continue
				draw_dashed_line(me.module_world_position(host_wl),
					b.module_world_position(anchor), C_LINK, 2.0, 10.0)
		# 敌方在我车上的瞄准（还没结算，红四角括号）
		for e in me.intrusions:
			var foe = e["by"]
			if not is_instance_valid(foe) or not me.intrusion_live(foe):
				continue
			var t = e["target"]
			if not is_instance_valid(t):
				t = me.control_core()
			if is_instance_valid(t):
				_draw_brackets(me.module_world_position(t), C_AIMED)
	var idx := 0
	for d in _sim.duels.duels:
		var t = d["target"]
		if t == null or not is_instance_valid(t):
			continue
		var asm = t.assembly
		if asm == null or not is_instance_valid(asm):
			continue
		var tp: Vector2 = asm.module_world_position(t)
		tp.y -= float(idx) * BAR_STACK
		idx += 1
		_draw_bar(d, tp, me)
		if float(t.hack_lock_remaining) > 0.0:
			_draw_lock(tp)


## 右键多选的黄框；同时给 capture_scope 里的其它候选画淡一档的框，
## 让玩家一眼看出"哪些块是现在能选的"（D2′ Scope 来源可视化）。
func _draw_selection(me) -> void:
	if not is_instance_valid(me):
		return
	var sel: Array = host.hijack_sel if host != null else []
	for m in me.capture_scope:
		if not is_instance_valid(m) or sel.has(m):
			continue
		draw_rect(_mark_rect(me.module_world_position(m)),
			Color(C_SEL.r, C_SEL.g, C_SEL.b, 0.32), false, 1.0)
	for m in sel:
		if not is_instance_valid(m):
			continue
		var asm = m.assembly
		if asm == null or not is_instance_valid(asm):
			continue
		draw_rect(_mark_rect(asm.module_world_position(m)), C_SEL, false, 2.0)


func _draw_bar(d: Dictionary, at: Vector2, me) -> void:
	# 0.0.6 `_draw_duel_bars` 同款：**中点起步的双向读条**。
	# 进度 −1..1，填充从条子正中往两边长：攻方把它推向夺取端，守方把它顶回罚锁端。
	# 中点刻度立在正中——"起点在中间"必须看得见：两边到头的敲击量一样多，
	# 条子空着不等于失败，只是还没分出胜负（0.0.6 用左端锚条时观感恰好相反）。
	var w := BAR_W
	var h := BAR_H
	var box := Rect2(at + Vector2(-w * 0.5, -BAR_LIFT - h * 0.5), Vector2(w, h))
	var center_x: float = box.position.x + w * 0.5
	var stopped: bool = not bool(d.get("defending", true))
	draw_rect(box, C_BAR_BG if not stopped else Color(C_BAR_BG.r, C_BAR_BG.g, C_BAR_BG.b, 0.5), true)
	var p: float = clampf(float(d.get("progress", 0.0)), -1.0, 1.0)
	var fill: float = p * w * 0.5
	if not is_zero_approx(fill):
		var winning: bool = (p > 0.0) == (me != null and d["attacker"] == me)
		var col: Color = C_BAR_ATK if winning else C_BAR_DEF
		if stopped:
			col = Color(col.r, col.g, col.b, 0.35)
		if fill >= 0.0:
			draw_rect(Rect2(Vector2(center_x, box.position.y), Vector2(fill, h)), col, true)
		else:
			draw_rect(Rect2(Vector2(center_x + fill, box.position.y), Vector2(-fill, h)), col, true)
	# 中点刻度（0.0.6 的白色竖线）：起点在哪、离两端各多远，一眼可见
	draw_line(Vector2(center_x, box.position.y - h), Vector2(center_x, box.end.y + h),
		Color(1.0, 1.0, 1.0, 0.8), 1.0)
	draw_rect(box, C_BAR_EDGE, false, 1.0)
	# "谁在夺谁"：攻 = 我下手夺它，守 = 它在夺我（0.0.6 的攻/守标签）
	var mine: bool = me != null and d["attacker"] == me
	draw_string(ThemeDB.fallback_font, box.position + Vector2(0.0, -5.0),
		"攻" if mine else "守", HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
		Color(0.90, 0.93, 1.0, 0.85))
	if stopped:
		draw_string(ThemeDB.fallback_font, box.position + Vector2(w - 24.0, -5.0),
			"停手", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_STOP)


## 四角括号（敌方瞄准标记，0.0.6 的红色四角标）
func _draw_brackets(at: Vector2, col: Color) -> void:
	var r := _mark_rect(at)
	var s := 8.0
	var pts := [r.position, r.position + Vector2(r.size.x, 0.0),
		r.position + Vector2(0.0, r.size.y), r.end]
	var dirs := [Vector2(1.0, 1.0), Vector2(-1.0, 1.0),
		Vector2(1.0, -1.0), Vector2(-1.0, -1.0)]
	for i in 4:
		draw_line(pts[i], pts[i] + dirs[i] * s, col, 2.0)


func _draw_lock(at: Vector2) -> void:
	draw_rect(_mark_rect(at).grow(3.0), C_LOCK, false, 1.5)
	draw_string(ThemeDB.fallback_font, at + Vector2(-MARK_HALF, -BAR_LIFT - BAR_H - 5.0),
		"锁", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11.0, C_LOCK)


func _mark_rect(at: Vector2) -> Rect2:
	return Rect2(at - Vector2(MARK_HALF, MARK_HALF), Vector2(MARK_HALF * 2.0, MARK_HALF * 2.0))
