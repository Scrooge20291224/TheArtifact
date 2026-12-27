extends Node2D

## 【手测探针 · 不属于引擎】EW L2 装配体层（手测场景矩阵 L2 卡）。
##
## 在测什么（对应验收点）：
##   ① 隐身判定（全有全无）：C 喷漆 / composite 材料 → 整车 RCS ×0.5；
##      X 打残任意一块 → 整车跳回 ×1.0（现原形），且残血再按 C 涂不上。
##   ② RCS 三系数：隐身系数（材料或涂料二选一 ×0.5）× 体积（对数）×
##      形状（极坐标曲线叠在车体上，随方位角变）。
##   ③ 曲线缓存：装配体变了才重烘（B 强制置脏 / D 拆模块 → rcs_bakes+1；
##      什么都不按 → 计数不动）。
##
## 操作：C 喷漆 · X 打残一块 · B 强制重烘 · D 拆模块 · R 复位
##       1/2 选车 · ←/→ 转 15° · Esc 回主菜单。
## 用法：godot --path . res://tools/tests/ew_l2_assembly_view.tscn

const AssemblyScript = preload("res://engine/sim/body/assembly.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ArtifactModuleScript = preload("res://engine/sim/body/artifact_module.gd")
const SignalFieldScript = preload("res://engine/sim/rules/signal_field.gd")

const MENU := "res://game/scenes/main_menu.tscn"
const C_TEXT := Color(0.92, 0.96, 1.0)
const C_DIM := Color(0.55, 0.63, 0.72)
const C_FAINT := Color(0.4, 0.47, 0.55)
const C_ACCENT := Color(0.35, 0.95, 0.85)
const C_CURVE := Color(0.45, 0.9, 1.0, 0.9)
const C_OK := Color(0.45, 0.92, 0.55)
const C_BAD := Color(1.0, 0.62, 0.35)
const RING_BASE := 24.0
const RING_SCALE := 45.0
const PANEL_X := 620.0

## 两台车：0 = 钢板对照，1 = composite 隐身车。
var _cars: Array = []
var _sel := 0
var _aspect := 0.0


func _ready() -> void:
	_reset()


func _reset() -> void:
	_cars = [_car(Vector2(280, 320), false), _car(Vector2(280, 600), true)]
	_aspect = 0.0


## 一台两模块车（普通 / composite），形状故意不对称：竖板 + 小方块。
func _car(pos: Vector2, composite: bool) -> AssemblyBody:
	var a: AssemblyBody = AssemblyScript.new()
	a.position = pos
	var mat := &"composite" if composite else &"steel"
	var d1: ModuleDef = ModuleDefScript.new()
	d1.polygon = PackedVector2Array([Vector2(-26, -60), Vector2(26, -60),
		Vector2(26, 60), Vector2(-26, 60)])
	d1.material = mat
	var m1: ArtifactModule = ArtifactModuleScript.new(d1, 1)
	m1.assembly = a
	var d2: ModuleDef = ModuleDefScript.new()
	d2.polygon = PackedVector2Array([Vector2(26, -17), Vector2(78, -17),
		Vector2(78, 17), Vector2(26, 17)])
	d2.material = mat
	var m2: ArtifactModule = ArtifactModuleScript.new(d2, 2)
	m2.assembly = a
	m2.local_xform = Transform2D(0.0, Vector2(52, 0))
	a.modules = [m1, m2]
	return a


func _input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed:
		var k: InputEventKey = e
		if k.keycode == KEY_1:
			_sel = 0
		elif k.keycode == KEY_2:
			_sel = 1
		elif k.keycode == KEY_LEFT:
			_aspect = wrapf(_aspect - PI / 12.0, 0.0, TAU)
		elif k.keycode == KEY_RIGHT:
			_aspect = wrapf(_aspect + PI / 12.0, 0.0, TAU)
		elif k.keycode == KEY_C:
			var a := _car_sel()
			if a.modules.is_empty():
				return
			var on: bool = not a.modules[0].is_coated()
			for m in a.modules:
				m.apply_coating()
				if not on:
					m.coated = false
		elif k.keycode == KEY_X:
			var a := _car_sel()
			if a.modules.is_empty():
				return
			# D 拆过模块后可能只剩一块：取「第 1 块，没有就第 0 块」。
			var m = a.modules[mini(1, a.modules.size() - 1)]
			m.hp = m.hp_max * 0.85   # 破防：涂料阈值 90%
		elif k.keycode == KEY_B:
			_car_sel()._rcs_dirty = true
		elif k.keycode == KEY_D:
			var a := _car_sel()
			if a.modules.size() > 1:
				a.modules.remove_at(a.modules.size() - 1)
				a._rcs_dirty = true
		elif k.keycode == KEY_R:
			_reset()
		elif k.keycode == KEY_ESCAPE:
			# 从主菜单进来的手测探针：Esc 回主菜单（命令行直启时进菜单也成立）。
			get_tree().change_scene_to_file(MENU)
			return
		else:
			return
		queue_redraw()


func _car_sel() -> AssemblyBody:
	return _cars[_sel]


func _draw() -> void:
	var font := ThemeDB.fallback_font
	var a := _car_sel()

	# ---------------- 左区：车体轮廓 + 回波曲线（选中的亮，另一台灰暗对照）。
	for ci in _cars.size():
		var car: AssemblyBody = _cars[ci]
		var sel := ci == _sel
		var col := C_ACCENT if sel else Color(0.45, 0.53, 0.62, 0.6)
		for m in car.modules:
			var pts := PackedVector2Array()
			for v in m.def.polygon:
				pts.append(car.position + (m.local_xform * v))
			draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.25))
			var closed := pts.duplicate()
			closed.append(pts[0])
			draw_polyline(closed, col, 1.5)
		# 参考环（最终 RCS 绝对值刻度，两台车共用同一把尺）。
		for v: float in [0.5, 1.0, 2.0]:
			var rr := RING_BASE + v * RING_SCALE
			draw_arc(car.position, rr, 0.0, TAU, 72,
				Color(0.32, 0.38, 0.45, 0.5 if sel else 0.3), 1.0)
			if sel:
				draw_string(font, car.position + Vector2(rr + 4.0, -2.0),
					"RCS %.1f" % v, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_FAINT)
		# 极坐标回波曲线 = **最终 RCS**（形状 × 隐身系数 × 体积系数），
		# 和 rcs_at 同口径：隐身/材料差异直接体现在曲线大小上。
		var curve := car.rcs_curve()
		var mul: float = (0.5 if car.stealthed() else 1.0) \
			* SignalFieldScript.volume_coef(car._rcs_area)
		if sel and curve.size() > 0:
			var pts2 := PackedVector2Array()
			var n := curve.size()
			for i in n + 1:
				var th := TAU * float(i % n) / float(n)
				var sh := clampf(curve[i % n] / SignalFieldScript.SHAPE_NORM,
					SignalFieldScript.SHAPE_MIN, 2.0) * mul
				pts2.append(car.position + \
					Vector2(cos(th), sin(th)) * (RING_BASE + sh * RING_SCALE))
			draw_polyline(pts2, C_CURVE, 2.0)
		# 当前方位角指针（只画选中车）。
		if sel:
			var tip: Vector2 = car.position + \
				Vector2(cos(_aspect), sin(_aspect)) * 150.0
			draw_line(car.position, tip, Color(1.0, 0.8, 0.4, 0.85), 2.0)
		# 车名。
		draw_string(font, car.position + Vector2(-52.0, -RING_BASE - \
			2.0 * RING_SCALE - 14.0),
			"车%d · %s" % [ci + 1, "复合材料" if _mat_of(car) == "composite" else "钢板"],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 14, col)

	# ---------------- 右区：说明 + 状态 + 引导。
	var x := PANEL_X
	var y := 26.0
	var stealth_mul := 0.5 if a.stealthed() else 1.0
	var vol: float = SignalFieldScript.volume_coef(a._rcs_area)
	var rcs := a.rcs_at(_aspect)
	var shape := rcs / maxf(stealth_mul * vol, 0.0001)

	draw_string(font, Vector2(x, y), "EW L2 装配体探针 —— 在测什么",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 17, C_ACCENT)
	y += 24.0
	for s: String in [
		"整车隐身是全有全无：一块不满足，整车暴露。",
		"  材料路径：全车 composite（常驻，受伤不失效）",
		"  涂料路径：全车有效喷漆（血量>90%，破防即失效）",
		"  两条路二选一，都让整车 RCS ×0.5，不叠加。",
		"RCS = 1.0 × 隐身系数 × 体积系数 × 形状系数(随方位变)",
		"左图极坐标曲线 = 最终 RCS，隐身车比钢板车整圈小一半。",
	]:
		draw_string(font, Vector2(x, y), s, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_DIM)
		y += 19.0

	y += 12.0
	# 选中车状态横幅：颜色 + 大字，C/X 的效果一眼可见。
	var banner: String = "选中 车%d：[已隐身 整车×0.5]" % [_sel + 1] \
		if a.stealthed() else "选中 车%d：[暴露 整车×1.0]" % [_sel + 1]
	draw_string(font, Vector2(x, y), banner, HORIZONTAL_ALIGNMENT_LEFT, -1, 20,
		C_OK if a.stealthed() else C_BAD)
	y += 26.0
	draw_string(font, Vector2(x, y), "RCS@当前方位 = %.2f" % rcs,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 20, C_TEXT)
	y += 24.0
	for s: String in [
		"隐身系数 %.1f（%s）" % [stealth_mul,
			"复合/涂料" if a.stealthed() else "无隐身"],
		"体积系数 %.2f（Σ面积=%.0f，对数压缩）" % [vol, a._rcs_area],
		"形状系数 %.2f（该方位；左图曲线已乘上隐身×体积=最终RCS）" % shape,
	]:
		draw_string(font, Vector2(x, y), s, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_DIM)
		y += 19.0

	y += 10.0
	draw_string(font, Vector2(x, y), "两台车对照（同一方位角）：",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, C_TEXT)
	y += 20.0
	for ci in _cars.size():
		var car: AssemblyBody = _cars[ci]
		var mark := ">" if ci == _sel else " "
		draw_string(font, Vector2(x, y), "%s 车%d %-5s RCS=%.2f  隐身=%s  bakes=%d" % [
			mark, ci + 1, "钢板" if _mat_of(car) != "composite" else "复合",
			car.rcs_at(_aspect), "是" if car.stealthed() else "否", car.rcs_bakes],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
			C_TEXT if ci == _sel else C_DIM)
		y += 19.0

	y += 8.0
	draw_string(font, Vector2(x, y), "模块状态（选中车）：",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, C_TEXT)
	y += 20.0
	for mi in a.modules.size():
		var m = a.modules[mi]
		var coat_txt: String = "有效" if m.is_coated() \
			else ("失效(破防)" if m.coated else "无")
		var coat_col := C_OK if m.is_coated() \
			else (C_BAD if m.coated else C_FAINT)
		draw_string(font, Vector2(x, y), "模块%d  hp=%.0f%%  涂料=%s" % [
			mi + 1, m.hp_ratio() * 100.0, coat_txt],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, coat_col)
		y += 19.0

	y += 12.0
	draw_string(font, Vector2(x, y), "试一试（跟着按一遍就懂）：",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, C_ACCENT)
	y += 20.0
	for s: String in [
		"C 喷漆 → 曲线缩半、横幅变绿 [已隐身]",
		"X 打残一块 → 整车跳回 [暴露]；再按 C 也涂不上（残血即检）",
		"D 拆一块模块 → bakes+1（装配体变了才重烘）",
		"B 强制置脏 → bakes+1；什么都不按 → bakes 永远不动",
		"R 复位    1/2 选车    ←/→ 转方位角    Esc 返回",
	]:
		draw_string(font, Vector2(x, y), s, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_DIM)
		y += 19.0


func _mat_of(a: AssemblyBody) -> String:
	return String(a.modules[0].def.material) if not a.modules.is_empty() else ""
