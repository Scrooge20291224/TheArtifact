extends Node2D

## 【测试工装 · 不属于引擎】45 卡 · 锻造台轴对称编辑 + H 镜像不改变自身。
##
## 验：
##   S1 纯几何：mirror_point / is_on_axis / snap_to_axis / clamp_to_half；
##   S2 半边→完整环：点数 2k-2、逐点对称、顶点下标映射往返；
##   S3 fix_shape 削角不破坏对称（凸形）；非对称轮廓被 is_symmetric 拦下；
##   S4 build_entry 落盘 symmetric_axis（仅轴对称模式写）；
##   S5 ModuleDefs.get_module 对轴对称件按 H 镜像（"y"/"x"/true）不改变自身：
##      mirrored=false、多边形原样、推进器不翻；非对称件仍照旧镜像。

const ForgeSymmetry = preload("res://game/prefabs/forge_symmetry.gd")
const ForgeRules = preload("res://game/prefabs/forge_rules.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	_t_geom()
	_t_half_to_polygon()
	_t_off_axis_start()
	_t_drawing_preview()
	_t_fix_shape()
	_t_entry()
	_t_mirror_noop()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _check(cond: bool, name: String) -> void:
	if cond:
		_pass += 1
		print("  [PASS] " + name)
	else:
		_fail += 1
		print("  [FAIL] " + name)


# ---------------------------------------------------------------- S1

func _t_geom() -> void:
	_check(ForgeSymmetry.mirror_point(Vector2(3, -7), &"x") == Vector2(3, 7),
		"X 轴反射：y 取反")
	_check(ForgeSymmetry.mirror_point(Vector2(3, -7), &"y") == Vector2(-3, -7),
		"Y 轴反射：x 取反")
	_check(ForgeSymmetry.is_on_axis(Vector2(8, 0.01), &"x"), "轴上点判定（X 轴）")
	_check(not ForgeSymmetry.is_on_axis(Vector2(8, 1.0), &"x"), "离轴点判定")
	_check(ForgeSymmetry.snap_to_axis(Vector2(8, -7), &"x") == Vector2(8, 0),
		"吸附到 X 轴")
	_check(ForgeSymmetry.snap_to_axis(Vector2(8, -7), &"y") == Vector2(0, -7),
		"吸附到 Y 轴")
	_check(ForgeSymmetry.clamp_to_half(Vector2(8, 5), &"x") == Vector2(8, 0),
		"错侧点贴到 X 轴（作者半边 y≤0）")
	_check(ForgeSymmetry.clamp_to_half(Vector2(-5, -7), &"y") == Vector2(0, -7),
		"错侧点贴到 Y 轴（作者半边 x≥0）")
	_check(ForgeSymmetry.clamp_to_half(Vector2(8, -5), &"x") == Vector2(8, -5),
		"同侧点不动")


# ---------------------------------------------------------------- S2

func _t_half_to_polygon() -> void:
	# X 轴对称菱形：半边 = 左轴点 → 下顶点 → 右轴点
	var half := PackedVector2Array([Vector2(-20, 0), Vector2(0, -12), Vector2(20, 0)])
	var poly := ForgeSymmetry.half_to_polygon(half, &"x")
	_check(poly.size() == 4, "半边 3 点 → 完整环 4 点（2k-2）")
	_check(ForgeSymmetry.is_symmetric(poly, &"x"), "完整环逐点关于 X 轴对称")
	var all := [Vector2(-20, 0), Vector2(0, -12), Vector2(20, 0), Vector2(0, 12)]
	var ok := true
	for i in poly.size():
		if poly[i].distance_to(all[i]) > 0.001:
			ok = false
	_check(ok, "完整环点序与预期一致")
	# 下标往返：0,1,2 → 0,1,2；3 → 1
	var mapped := true
	for i in poly.size():
		var hi := ForgeSymmetry.full_to_half_index(i, half.size())
		var exp := i if i < half.size() else 2 * half.size() - 2 - i
		if hi != exp:
			mapped = false
	_check(mapped, "full_to_half_index 往返正确（镜像侧映回半边）")

	# Y 轴对称（左右对称）：半边 = 上轴点 → 右顶点 → 下轴点
	var half_y := PackedVector2Array([Vector2(0, -18), Vector2(14, 0), Vector2(0, 18)])
	var poly_y := ForgeSymmetry.half_to_polygon(half_y, &"y")
	_check(poly_y.size() == 4 and ForgeSymmetry.is_symmetric(poly_y, &"y"),
		"Y 轴半边 → 逐点左右对称环")
	_check(not ForgeSymmetry.is_symmetric(
		PackedVector2Array([Vector2(-20, 0), Vector2(0, -12),
			Vector2(20, 0), Vector2(5, 12)]), &"y"),
		"非对称轴被拦下（菱形对两轴都对称，用偏心多边形验）")


# ---------------------------------------------------------------- S2c · 首点不必落轴
# 用户口述：「第一点为啥一定要落在对称轴上，我想第一点点在对称轴一侧立刻画出
# 第二点，这样第一条边一定垂直于对称轴」。

func _t_off_axis_start() -> void:
	var p := Vector2(22, -30)
	var one := ForgeSymmetry.half_to_polygon(PackedVector2Array([p]), &"y")
	_check(one.size() == 2 and one[1] == Vector2(-22, -30),
		"第一点在轴一侧：立刻镜像出第二点（2 点）")
	_check(absf(one[0].y - one[1].y) < 0.001,
		"第一条边垂直于对称轴（左右对称 → 水平边）")
	var half := PackedVector2Array([Vector2(22, -30), Vector2(40, -10),
		Vector2(26, 18)])
	var ring := ForgeSymmetry.half_to_polygon(half, &"y")
	_check(ring.size() == 6, "首末都不在轴 → 2k 环")
	_check(ForgeSymmetry.is_symmetric(ring, &"y"),
		"首末离轴的完整环逐点对称")
	_check(absf(ring[2].y - ring[3].y) < 0.001
		and absf(ring[5].y - ring[0].y) < 0.001,
		"两端跨轴边垂直于对称轴")
	var res := ForgeSymmetry.fix_shape(ring, &"y")
	_check(String(res["error"]).is_empty()
		and ForgeSymmetry.is_symmetric(res["polygon"], &"y", 0.6),
		"首末离轴的环削角后仍合法且对称")
	# X 轴（前后对称）：第一条边应竖直（x 相同）
	var one_x := ForgeSymmetry.half_to_polygon(
		PackedVector2Array([Vector2(-18, -25)]), &"x")
	_check(one_x.size() == 2 and absf(one_x[0].x - one_x[1].x) < 0.001,
		"X 轴模式第一条边垂直于对称轴（竖直边）")


# ---------------------------------------------------------------- S2b · 绘制中预览
# 复现手测：左右对称（Y轴），先在轴上点一下，再往右点两点，末点还没回到轴。
# 旧实现把离轴末点当轴上点，镜像侧缺一块；fix_shape 单角削凸后只剩不对称三角形。

func _t_drawing_preview() -> void:
	var half := PackedVector2Array([Vector2(0, -90), Vector2(62, -79),
		Vector2(85, -47)])
	var full := ForgeSymmetry.half_to_polygon(half, &"y")
	_check(full.size() == 5, "绘制中半边 3 点 → 完整环 5 点（末点也镜像）")
	_check(ForgeSymmetry.is_symmetric(full, &"y"), "绘制中预览逐点左右对称")
	var res := ForgeSymmetry.fix_shape(full, &"y")
	var poly: PackedVector2Array = res["polygon"]
	_check(ForgeSymmetry.is_symmetric(poly, &"y", 0.6),
		"绘制中削角后仍逐点对称（不再破对称）")
	var has_mirror := false
	for p in poly:
		if p.distance_to(Vector2(-85, -47)) <= 0.6:
			has_mirror = true
	_check(has_mirror, "第 3 个点的左侧镜像点仍在轮廓上（底部补齐）")
	_check(String(res["error"]).is_empty(), "绘制中轮廓合法（可继续闭合）")
	# 轴上首点落在凹位时只删这一个轴上点，镜像侧仍完整
	var concave := ForgeSymmetry.fix_shape(
		ForgeSymmetry.half_to_polygon(
			PackedVector2Array([Vector2(0, -60), Vector2(62, -79),
				Vector2(85, -47)]), &"y"), &"y")
	_check(int(concave["carved"]) == 1
		and ForgeSymmetry.is_symmetric(concave["polygon"], &"y", 0.6)
		and String(concave["error"]).is_empty(),
		"轴上凹角只删轴上点，剩下对称梯形（底边补齐）")


# ---------------------------------------------------------------- S3

func _t_fix_shape() -> void:
	var half := PackedVector2Array([Vector2(-20, 0), Vector2(0, -12), Vector2(20, 0)])
	var poly := ForgeSymmetry.half_to_polygon(half, &"x")
	var res := ForgeRules.fix_shape(poly)
	_check(String(res["error"]).is_empty(), "fix_shape 接受轴对称菱形")
	_check(ForgeSymmetry.is_symmetric(res["polygon"], &"x", 0.6),
		"fix_shape 后仍逐点对称")
	# 六边形半边（带一点直边）
	var half2 := PackedVector2Array([Vector2(-24, 0), Vector2(-10, -12),
		Vector2(10, -12), Vector2(24, 0)])
	var poly2 := ForgeRules.fix_shape(ForgeSymmetry.half_to_polygon(half2, &"x"))
	_check(String(poly2["error"]).is_empty()
		and ForgeSymmetry.is_symmetric(poly2["polygon"], &"x", 0.6),
		"六边形轴对称半边 → 合法且对称")
	# 两侧各带一个凹口：对称削角必须成对删，不能只削一侧
	var dented := PackedVector2Array([Vector2(0, -30), Vector2(40, -30),
		Vector2(20, -10), Vector2(40, 20), Vector2(0, 30),
		Vector2(-40, 20), Vector2(-20, -10), Vector2(-40, -30)])
	var dres := ForgeSymmetry.fix_shape(dented, &"y")
	_check(int(dres["carved"]) == 2, "对称削角成对处理两侧凹口（carved=2）")
	_check(ForgeSymmetry.is_symmetric(dres["polygon"], &"y", 0.6)
		and String(dres["error"]).is_empty(),
		"成对削角后轮廓合法且仍逐点对称")


# ---------------------------------------------------------------- S4

func _t_entry() -> void:
	var poly := PackedVector2Array([Vector2(-20, 0), Vector2(0, -12),
		Vector2(20, 0), Vector2(0, 12)])
	var e := ForgeRules.build_entry("对称测试件", poly, &"armor", [], [], &"x")
	_check(String(e.get("symmetric_axis", "")) == "x", "对称模式落盘 symmetric_axis=x")
	var e_free := ForgeRules.build_entry("自由件", poly, &"armor", [], [], &"")
	_check(not e_free.has("symmetric_axis"), "自由模式不写 symmetric_axis")


# ---------------------------------------------------------------- S5

func _t_mirror_noop() -> void:
	var poly := PackedVector2Array([Vector2(-20, 0), Vector2(0, -12),
		Vector2(20, 0), Vector2(0, 12)])
	var entry := ForgeRules.build_entry("forged:sym_test", poly, &"armor", [], [], &"y")
	# 给一条偏置推进器：若被误镜像，方向/舷别会翻（thrusters 是顶层字段）
	entry["thrusters"] = [{"offset": [10, -5], "direction": [1, 0],
		"max_force": 100.0, "side": "left"}]
	ModuleDefs._ensure()
	ModuleDefs._db["forged:sym_test"] = ModuleDefs.flatten(entry)
	var plain := ModuleDefs.get_module(&"forged:sym_test")
	_check(plain != null and String(plain.symmetric_axis) == "y",
		"get_module 读回 symmetric_axis=y")
	var m1 := ModuleDefs.get_module(&"forged:sym_test", {}, -1, "y")
	var m2 := ModuleDefs.get_module(&"forged:sym_test", {}, -1, true)
	_check(not m1.mirrored and not m2.mirrored,
		"轴对称件 H 镜像（y / true）后仍非镜像派生")
	_check(m1.polygon == plain.polygon and m2.polygon == plain.polygon,
		"轴对称件 H 镜像后多边形原样")
	_check(m1.thrusters.size() == 1 and m1.thrusters[0].side == Types.Side.LEFT
		and m1.thrusters[0].offset == Vector2(10, -5),
		"轴对称件 H 镜像不翻推进器/舷别（实际 side=%s offset=%s）" % [
			str(m1.thrusters[0].side), str(m1.thrusters[0].offset)])
	# 非对称件照旧能镜像（回归）：用偏心多边形，否则菱形两轴都对称、翻完还是原样
	entry.erase("symmetric_axis")
	entry["draw"]["polygon"] = [[-20, 0], [0, -12], [20, 0], [5, 12]]
	ModuleDefs._db["forged:asym_test"] = ModuleDefs.flatten(entry)
	var an := ModuleDefs.get_module(&"forged:asym_test")
	var am := ModuleDefs.get_module(&"forged:asym_test", {}, -1, "y")
	_check(am != null and am.mirrored, "非对称件 H 镜像仍走镜像派生")
	_check(am.polygon != an.polygon, "非对称件镜像后多边形改变")
	ModuleDefs._db.erase("forged:sym_test")
	ModuleDefs._db.erase("forged:asym_test")
