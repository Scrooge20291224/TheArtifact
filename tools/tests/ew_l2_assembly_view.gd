extends Node2D

## 【手测探针 · 不属于引擎】EW L2 装配体层（手测场景矩阵 L2 卡）。
##
## 看什么（验收点）：
##   ① RCS 三系数上屏：材料（composite/涂料 全有全无）× 体积（对数）× 形状（查表）；
##   ② 涂料 buff：C 全车喷涂 → 隐身 0.5；X 把一块打到 85% → 整车现原形；
##   ③ 曲线缓存：B 置脏重烘 / D 拆一块模块重烘 → rcs_bakes 计数 +1；
##      不按键反复看 → 计数不动（未变不烘）；
##   ④ 极坐标回波曲线叠在车体轮廓上，1/2 换车，←/→ 转 15° 看方位角扫描。
##
## 操作：1/2 选车 · C 喷涂/擦除 · X 打残一块 · B 重烘 · D 拆模块 ·
##       ←/→ 转 15° · Esc 回主菜单。
## 用法：godot --path . res://tools/tests/ew_l2_assembly_view.tscn

const AssemblyScript = preload("res://engine/sim/body/assembly.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ArtifactModuleScript = preload("res://engine/sim/body/artifact_module.gd")
const SignalFieldScript = preload("res://engine/sim/rules/signal_field.gd")

const MENU := "res://game/scenes/main_menu.tscn"
const C_TEXT := Color(0.92, 0.96, 1.0)
const C_DIM := Color(0.55, 0.63, 0.72)
const C_ACCENT := Color(0.35, 0.95, 0.85)
const C_CURVE := Color(0.45, 0.9, 1.0, 0.85)

## 两台车：0 = 平板对照（普通材质），1 = composite 隐身车。
var _cars: Array = []
var _sel := 0
var _aspect := 0.0


func _ready() -> void:
	_cars.append(_car(Vector2(300, 400), false))
	_cars.append(_car(Vector2(300, 640), true))
	_cars[1].rcs_curve()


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
			var on: bool = not _car_sel().modules[0].is_coated()
			for m in _car_sel().modules:
				m.apply_coating()
				if not on:
					m.coated = false
		elif k.keycode == KEY_X:
			var m = _car_sel().modules[1]
			m.hp = m.hp_max * 0.85   # 破防：涂料阈值 90%
		elif k.keycode == KEY_B:
			_car_sel()._rcs_dirty = true
		elif k.keycode == KEY_D:
			var a := _car_sel()
			if a.modules.size() > 1:
				a.modules.remove_at(a.modules.size() - 1)
				a._rcs_dirty = true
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
	var curve := a.rcs_curve()

	# 车体轮廓 + 曲线叠加（车 0 / 车 1 都画，选中的亮）。
	for ci in _cars.size():
		var car: AssemblyBody = _cars[ci]
		var col := C_ACCENT if ci == _sel else Color(0.4, 0.5, 0.6, 0.6)
		for m in car.modules:
			var pts := PackedVector2Array()
			for v in m.def.polygon:
				pts.append(car.position + (m.local_xform * v))
			draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.25))
			var closed := pts.duplicate()
			closed.append(pts[0])
			draw_polyline(closed, col, 1.5)
		# 极坐标回波曲线：圆心 = 车位置，半径 = 20 + 计数 × 8。
		if car == a and curve.size() > 0:
			var pts2 := PackedVector2Array()
			var n := curve.size()
			for i in n + 1:
				var th := TAU * float(i % n) / float(n)
				var r := 24.0 + curve[i % n] * 8.0
				pts2.append(car.position + Vector2(cos(th), sin(th)) * r)
			draw_polyline(pts2, C_CURVE, 1.5)
			# 当前方位角指针。
			var tip: Vector2 = car.position + \
				Vector2(cos(_aspect), sin(_aspect)) * (24.0 + 300.0)
			draw_line(car.position, tip, Color(1.0, 0.8, 0.4, 0.8), 2.0)

	# 面板。
	var lines := [
		"EW L2 装配体探针    1/2 选车  ←/→ 转 15°  C 喷涂  X 打残  B 重烘  D 拆模块  Esc 返回",
		"车%d  aspect=%.0f°   RCS=@该方位 %.2f    rcs_bakes=%d（未变不烘）" % [
			_sel + 1, rad_to_deg(_aspect), a.rcs_at(_aspect), a.rcs_bakes],
		"材料系数：全车 %s → %s    涂料：全车 %s    整车隐身=%s（0.5 硬系数，全有全无）" % [
			_mat_of(a), "0.5" if a.stealthed() or _mat_of(a) == "composite" else "1.0",
			"已涂" if a.modules[0].is_coated() else "未涂",
			"是" if a.stealthed() else "否"],
		"体积系数：%.2f（面积 Σ=%.0f，A0=%d，对数压缩）" % [
			SignalFieldScript.volume_coef(a._rcs_area), a._rcs_area,
			int(SignalFieldScript.RCS_AREA_REF)],
		"验收：C 后整车隐身=是；X 后=否（一块破防整车现原形）；D/B 后 bakes+1；空看不变",
	]
	var y := 20.0
	for s in lines:
		draw_string(font, Vector2(20, y), s, HORIZONTAL_ALIGNMENT_LEFT, -1, 15,
			C_TEXT if y <= 40.0 else C_DIM)
		y += 22.0
	# 每块模块的涂料/血量状态。
	y += 6.0
	for mi in a.modules.size():
		var m = a.modules[mi]
		draw_string(font, Vector2(30, y), "模块%d  hp=%.0f%%  涂料=%s" % [
			mi + 1, m.hp_ratio() * 100.0, "有效" if m.is_coated()
			else ("失效(破防)" if m.coated else "无")],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_DIM)
		y += 18.0


func _mat_of(a: AssemblyBody) -> String:
	return String(a.modules[0].def.material)
