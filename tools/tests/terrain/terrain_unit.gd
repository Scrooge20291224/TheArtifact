extends Node2D

## 【测试工装 · 不属于引擎】地形高度单测（DESIGN「地形高度 · 三块」）。
## 每个场景 = 一份 cases/*.json，读表逐条断言，抄表不抄帧。
## 推进协议：写 JSON → 跑红 → 实现纯函数转绿 → 全量回归 → 下一个场景。
##
## 用法：godot --headless --path . res://tools/tests/terrain/terrain_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

## 用 preload 而非全局类名：新文件首次 headless 运行时还不在 class cache 里。
const TerrainRules = preload("res://engine/sim/rules/terrain_rules.gd")
const VisibilityRules = preload("res://engine/sim/rules/visibility.gd")
const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const ImpactRules = preload("res://engine/sim/rules/impact_rules.gd")
const CASES_DIR := "res://tools/tests/terrain/cases/"
## 高度断言容差：dot 连乘有 1e-6 级浮点累积（如 0.6/0.8 不精确），1e-4 远小于任何有意义的高差
const EPS := 1e-4

var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[terrain] 地形高度单测 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_scene_a1()
	_scene_a2()
	_scene_a3()
	_scene_a4()
	_scene_a5()
	_scene_a5b()
	_scene_a5c()
	_scene_a6()
	_scene_b1()
	_scene_b2()
	_scene_b3()
	_scene_b4()
	_scene_b5()
	_scene_b6()
	_scene_c1()
	_los_cases("c2_cliff")
	_los_cases("c3_deadzone")
	_los_cases("c4_far_peak")
	_scene_c6()
	_scene_c8()
	_scene_c9()
	_scene_c10()
	_scene_c11()
	_scene_c12()
	_scene_d1()
	_los_cases("c7_wall_height")
	print("[terrain] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _read_cases(id: String) -> Dictionary:
	var path := CASES_DIR + id + ".json"
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_ok(false, "打不开场景表 %s（错误码 %d）" % [path, FileAccess.get_open_error()])
		return {}
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	if not (doc is Dictionary):
		_ok(false, "场景表 %s 不是合法 JSON 对象" % path)
		return {}
	return doc


## 批A·场景1：平地恒返回 0
func _scene_a1() -> void:
	var doc := _read_cases("a1_flat")
	if doc.is_empty():
		return
	var stack := NatureStack.new()
	var plain := NatureStack.Layer.new()
	plain.id = &"plain"
	plain.priority = 0
	stack.add_layer(plain)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var arr: Array = c.get("p", [])
		if arr.size() < 2:
			continue
		var p := Vector2(float(arr[0]), float(arr[1]))
		var expect := float(c.get("expect", 0.0))
		var got := TerrainRules.height_at(stack, p)
		_ok(absf(got - expect) < EPS,
			"%s @(%s,%s) → %s（期望 %s）"
				% [String(c.get("name", "?")), str(p.x), str(p.y), str(got), str(expect)])


## 从场景表里的 nature.layers 造 NatureStack（A2 起通用；A1 用不到自然退化）。
## 高度字段：float/int = 常数；Dictionary = 斜坡描述，原样交给 height_at 解析。
## area：[x, y, w, h] 矩形（A6 起支持多层区域重叠）；
## friction_multiplier：摩擦倍率（A6 独立覆盖判据用）。
func _build_stack(doc: Dictionary) -> NatureStack:
	var stack := NatureStack.new()
	var layers: Array = doc.get("nature", {}).get("layers", [])
	for lc in layers:
		if not (lc is Dictionary):
			continue
		var layer := NatureStack.Layer.new()
		layer.id = StringName(String(lc.get("id", "")))
		layer.priority = int(lc.get("priority", 0))
		if lc.has("height"):
			layer.height = lc.get("height")
		if lc.has("friction_multiplier"):
			layer.friction_multiplier = float(lc.get("friction_multiplier"))
		var ar: Array = lc.get("area", [])
		if ar.size() == 4:
			var r := Rect2(float(ar[0]), float(ar[1]), float(ar[2]), float(ar[3]))
			layer.area = PackedVector2Array([
				r.position, Vector2(r.end.x, r.position.y),
				r.end, Vector2(r.position.x, r.end.y)])
		stack.add_layer(layer)
	return stack


## 批A·场景2：斜坡线性插值 t=clamp(dot(p−a,dir)/L,0,1)，高度 t·H
func _scene_a2() -> void:
	var doc := _read_cases("a2_ramp")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var arr: Array = c.get("p", [])
		if arr.size() < 2:
			continue
		var p := Vector2(float(arr[0]), float(arr[1]))
		var expect := float(c.get("expect", 0.0))
		var got := TerrainRules.height_at(stack, p)
		_ok(absf(got - expect) < EPS,
			"%s @(%s,%s) → %s（期望 %s）"
				% [String(c.get("name", "?")), str(p.x), str(p.y), str(got), str(expect)])


## 批A·场景3：超出两端 clamp + 侧面最近投影
## 注意：clamp 与 dot 垂足投影是 A2 闭式解 clampf(dot(...)/L,0,1) 的固有部分，
## 本场景把它们固化为断言（防回归），预期天然全绿，无红→绿过程。
func _scene_a3() -> void:
	var doc := _read_cases("a3_ramp_clamp")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var arr: Array = c.get("p", [])
		if arr.size() < 2:
			continue
		var p := Vector2(float(arr[0]), float(arr[1]))
		var expect := float(c.get("expect", 0.0))
		var got := TerrainRules.height_at(stack, p)
		_ok(absf(got - expect) < EPS,
			"%s @(%s,%s) → %s（期望 %s）"
				% [String(c.get("name", "?")), str(p.x), str(p.y), str(got), str(expect)])


## 批A·场景4：台地/矮台常数高度。
## 常数分支在 A1 的 height_at 里已实现（h is float/int → return float(h)），
## 本场景把"整块同高、与坐标无关"固化为断言（防回归），预期天然全绿。
func _scene_a4() -> void:
	var doc := _read_cases("a4_plateau")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var arr: Array = c.get("p", [])
		if arr.size() < 2:
			continue
		var p := Vector2(float(arr[0]), float(arr[1]))
		var expect := float(c.get("expect", 0.0))
		var got := TerrainRules.height_at(stack, p)
		_ok(absf(got - expect) < EPS,
			"%s @(%s,%s) → %s（期望 %s）"
				% [String(c.get("name", "?")), str(p.x), str(p.y), str(got), str(expect)])


## 批A·场景5：墙高按血量。可损墙 = max_height×hp/max_hp，摧毁=0，不可破坏墙恒满高。
func _scene_a5() -> void:
	var doc := _read_cases("a5_wall_hp")
	if doc.is_empty():
		return
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var max_h := float(c.get("max_height", 0.0))
		var hp := float(c.get("hp", 0.0))
		var max_hp := float(c.get("max_hp", 0.0))
		var expect := float(c.get("expect", 0.0))
		var got := TerrainRules.wall_height_at(max_h, hp, max_hp)
		_ok(absf(got - expect) < EPS,
			"%s → %s（期望 %s）"
				% [String(c.get("name", "?")), str(got), str(expect)])


## 批A·场景5b：子弹撞可破坏墙的伤害口径（§6.2 撞击口径，墙按无限质量）。
## 复用 ImpactRules.split 的同一公式：墙质量无限 → 约化质量=弹质量，
## 墙承担份额 = 总伤害 × 弹装甲/(弹装甲+墙装甲)。
## 三种结局：impact 满额 / pierce 满额（子弹自己豁免）/ ricochet 法向×scale。
func _scene_a5b() -> void:
	var doc := _read_cases("a5b_wall_impact")
	if doc.is_empty():
		return
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var mass := float(c.get("mass", 0.0))
		var bullet_armor := float(c.get("bullet_armor", 0.0))
		var wall_armor := float(c.get("wall_armor", 0.0))
		var v_rel := float(c.get("v_rel", 0.0))
		var kind := String(c.get("kind", "impact"))
		var scale := float(c.get("ricochet_scale", 0.5))
		var expect := float(c.get("expect", 0.0))
		var got := ImpactRules.wall_impact_damage(mass, bullet_armor, wall_armor, v_rel, kind, scale)
		_ok(absf(got - expect) < EPS,
			"%s → %s（期望 %s）"
				% [String(c.get("name", "?")), str(got), str(expect)])


## 批A·场景5c：墙砖网格化（用户 2026-12-20 定）。
## 把一面墙区域切成等大砖块：向上取整、锚定左上角、行优先（先 x 后 y）。
## 打中一块只扣那块砖的血，塌一块留一个洞。期望值抄自用户原话的例子。
func _scene_a5c() -> void:
	var doc := _read_cases("a5c_bricks")
	if doc.is_empty():
		return
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var ra: Array = c.get("rect", [])
		if ra.size() < 4:
			continue
		var rect := Rect2(float(ra[0]), float(ra[1]), float(ra[2]), float(ra[3]))
		var cell := float(c.get("cell", 0.0))
		var bricks: Array = TerrainRules.wall_bricks(rect, cell)
		_ok(bricks.size() == int(c.get("expect_count", 0)),
			"%s：块数 %d（期望 %d）"
				% [String(c.get("name", "?")), bricks.size(), int(c.get("expect_count", 0))])
		# 块数对不齐就不用逐块比了（后续断言只会重复报错）
		if bricks.size() != int(c.get("expect_count", 0)):
			continue
		if c.has("expect_rects"):
			var want: Array = c.get("expect_rects", [])
			for k in mini(want.size(), bricks.size()):
				var wa: Array = want[k]
				var want_r := Rect2(float(wa[0]), float(wa[1]), float(wa[2]), float(wa[3]))
				var got_r: Rect2 = bricks[k]
				_ok(absf(got_r.position.x - want_r.position.x) < EPS
					and absf(got_r.position.y - want_r.position.y) < EPS
					and absf(got_r.size.x - want_r.size.x) < EPS
					and absf(got_r.size.y - want_r.size.y) < EPS,
					"%s：砖#%d = %s（期望 %s）"
						% [String(c.get("name", "?")), k, str(got_r), str(want_r)])
		if c.has("expect_order_first3"):
			var want3: Array = c.get("expect_order_first3", [])
			for k in mini(want3.size(), bricks.size()):
				var wa: Array = want3[k]
				var got_r: Rect2 = bricks[k]
				_ok(absf(got_r.position.x - float(wa[0])) < EPS
					and absf(got_r.position.y - float(wa[1])) < EPS
					and absf(got_r.size.x - float(wa[2])) < EPS
					and absf(got_r.size.y - float(wa[3])) < EPS,
					"%s：顺序砖#%d = (%s,%s,%s,%s)（期望 %s）"
						% [String(c.get("name", "?")), k, str(got_r.position.x),
							str(got_r.position.y), str(got_r.size.x), str(got_r.size.y),
							str(wa)])
	# 重叠模式（A5c 补充，用户 2026-12-20 定："砖贴紧一点，视线别从砖缝漏"）：
	# overlap>0 时块数、顺序、默认行为都不变，只是每块四边外扩 overlap，
	# 相邻砖相互压住——贴边砖之间的零宽缝是视线端点射线漏光的来源。
	var seam_rect := Rect2(100, 100, 45, 45)
	var tight: Array = TerrainRules.wall_bricks(seam_rect, 20.0)
	var overlapped: Array = TerrainRules.wall_bricks(seam_rect, 20.0, 2.0)
	_ok(tight.size() == overlapped.size() and tight.size() == 9,
		"A5c 重叠：块数不变（3×3=9 → %d）" % overlapped.size())
	if tight.size() == overlapped.size() and tight.size() == 9:
		_ok((overlapped[0] as Rect2).end.x > (overlapped[1] as Rect2).position.x + EPS,
			"A5c 重叠：相邻砖横向相互压住")
		_ok((overlapped[0] as Rect2).end.y > (overlapped[3] as Rect2).position.y + EPS,
			"A5c 重叠：相邻砖纵向相互压住")
		_ok((overlapped[0] as Rect2).position.x < (tight[0] as Rect2).position.x - EPS
			and (overlapped[0] as Rect2).position.y < (tight[0] as Rect2).position.y - EPS
			and absf((overlapped[0] as Rect2).size.x - ((tight[0] as Rect2).size.x + 4.0)) < EPS,
			"A5c 重叠：每块四边外扩 overlap（首砖 20×20 → 24×24）")

	# A5d（用户 2026-12-20 定）：矩形连通分量 → 每分量只灌包络轮廓线段。
	# 视线不看离散砖——分量内部砖缝根本不进遮挡表，缝角从几何上消灭。
	# 单矩形：包络 = 自身 4 条边
	var single: Array = TerrainRules.rect_envelopes([Rect2(0, 0, 40, 40)])
	_ok(single.size() == 4, "A5d 包络：单矩形 = 4 条边（实际 %d）" % single.size())
	# 贴边两砖：1 分量，包络 = 大矩形 4 条边（共享边不进表）
	var pair: Array = TerrainRules.rect_envelopes([
		Rect2(0, 0, 40, 40), Rect2(40, 0, 40, 40)])
	_ok(pair.size() == 4, "A5d 包络：贴边 2×1 = 4 条边（实际 %d）" % pair.size())
	# 重叠两砖（砖块 overlap 2px 的物理形态）：同样 1 分量 4 条边
	var pair_ov: Array = TerrainRules.rect_envelopes([
		Rect2(0, 0, 42, 42), Rect2(40, 0, 42, 42)])
	_ok(pair_ov.size() == 4, "A5d 包络：重叠 2 砖 = 4 条边（实际 %d）" % pair_ov.size())
	# L 形 3 砖：凹包络 6 条边
	var ell: Array = TerrainRules.rect_envelopes([
		Rect2(0, 0, 40, 40), Rect2(40, 0, 40, 40), Rect2(0, 40, 40, 40)])
	_ok(ell.size() == 6, "A5d 包络：L 形 3 砖 = 凹包络 6 条边（实际 %d）" % ell.size())
	# 2×2 满阵：大正方形 4 条边
	var quad: Array = TerrainRules.rect_envelopes([
		Rect2(0, 0, 40, 40), Rect2(40, 0, 40, 40),
		Rect2(0, 40, 40, 40), Rect2(40, 40, 40, 40)])
	_ok(quad.size() == 4, "A5d 包络：2×2 满阵 = 4 条边（实际 %d）" % quad.size())
	# 分离两砖：2 分量共 8 条边
	var sep: Array = TerrainRules.rect_envelopes([
		Rect2(0, 0, 40, 40), Rect2(100, 0, 40, 40)])
	_ok(sep.size() == 8, "A5d 包络：分离 2 砖 = 2 分量 8 条边（实际 %d）" % sep.size())
	# 3×1 打掉中间：墙断成两截 = 2 分量各 4 条边（用户原话的场景）
	var split: Array = TerrainRules.rect_envelopes([
		Rect2(0, 0, 40, 40), Rect2(80, 0, 40, 40)])
	_ok(split.size() == 8, "A5d 包络：3×1 缺中砖（断成两截）= 8 条边（实际 %d）" % split.size())
	# 段数守恒：任何输入包络段数 ≤ 砖数×4（防止退化回逐砖灌边）
	var many: Array = TerrainRules.wall_bricks(Rect2(-30, -200, 60, 400), 40.0, 2.0)
	var env: Array = TerrainRules.rect_envelopes(many)
	_ok(env.size() == 4 and many.size() == 20,
		"A5d 包络：a5c 实墙 20 砖 → 1 分量 4 条边（实际 %d，砖 %d）"
			% [env.size(), many.size()])


## 批A·场景6：多层 nature 叠加取顶层（复用 NatureStack 独立覆盖机制，无新规则）。
## 两个判据：height 取最上层表达者；摩擦等顶层未表达的属性下探到下层。
func _scene_a6() -> void:
	var doc := _read_cases("a6_overlay")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var arr: Array = c.get("p", [])
		if arr.size() < 2:
			continue
		var p := Vector2(float(arr[0]), float(arr[1]))
		var expect := float(c.get("expect", 0.0))
		var got := TerrainRules.height_at(stack, p)
		_ok(absf(got - expect) < EPS,
			"%s @(%s,%s) → %s（期望 %s）"
				% [String(c.get("name", "?")), str(p.x), str(p.y), str(got), str(expect)])
	for c in doc.get("friction_cases", []):
		if not (c is Dictionary):
			continue
		var arr: Array = c.get("p", [])
		if arr.size() < 2:
			continue
		var p := Vector2(float(arr[0]), float(arr[1]))
		var expect := float(c.get("expect", 1.0))
		var got: float = stack.friction_multiplier_at(p)
		_ok(absf(got - expect) < EPS,
			"%s @(%s,%s) → %s（期望 %s）"
				% [String(c.get("name", "?")), str(p.x), str(p.y), str(got), str(expect)])


## 批B·场景1：首触 Δ 档位表（DESIGN §766-771）。
## 高度差按 tier_height 量化为档位 → 系数 ×1.0/×0.75/×0.5，≥3 档碰撞生效。
func _scene_b1() -> void:
	var doc := _read_cases("b1_delta_table")
	if doc.is_empty():
		return
	var tier_h := float(doc.get("tier_height", 60.0))
	for c in doc.get("tier_cases", []):
		if not (c is Dictionary):
			continue
		var dh := float(c.get("delta_h", 0.0))
		var want := int(c.get("expect_tier", 0))
		var got := TerrainRules.slope_tier(dh, tier_h)
		_ok(got == want, "%s Δ=%s/%s档 → 档 %d（期望 %d）"
			% [String(c.get("name", "?")), str(dh), str(tier_h), got, want])
	for c in doc.get("factor_cases", []):
		if not (c is Dictionary):
			continue
		var tier := int(c.get("tier", 0))
		var expect := float(c.get("expect", 1.0))
		var got := TerrainRules.slope_pass_factor(tier)
		_ok(absf(got - expect) < EPS, "%s 档 %d → ×%s（期望 ×%s）"
			% [String(c.get("name", "?")), tier, str(got), str(expect)])
	# 通行档位表改挂底盘（2026-12-22 静态邻差模型）：能过几档由底盘决定。
	var md = load("res://engine/sim/body/module_def.gd")
	for c in doc.get("passable_cases", []):
		if not (c is Dictionary):
			continue
		var cs := StringName(String(c.get("chassis", "")))
		var want := int(c.get("expect", 1))
		var got: int = md.chassis_max_tier(cs)
		_ok(got == want, "%s 底盘 %s 适应档 → %d（期望 %d）"
			% [String(c.get("name", "?")), String(cs), got, want])


## 批B·场景2：首触多接触点取最小 Δ（DESIGN §766-771 多点判决）。
## 多个接触点同时首触时取最小 Δ（对通过最有利的点）代表整车判决。
func _scene_b2() -> void:
	var doc := _read_cases("b2_min_delta")
	if doc.is_empty():
		return
	var tier_h := float(doc.get("tier_height", 60.0))
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var deltas: Array = c.get("deltas", [])
		var want := int(c.get("expect_tier", 0))
		var got := TerrainRules.slope_tier_min(deltas, tier_h)
		_ok(got == want, "%s → 档 %d（期望 %d）"
			% [String(c.get("name", "?")), got, want])
	for c in doc.get("factor_cases", []):
		if not (c is Dictionary):
			continue
		var deltas: Array = c.get("deltas", [])
		var want := float(c.get("expect_factor", 1.0))
		var got := TerrainRules.slope_pass_factor(TerrainRules.slope_tier_min(deltas, tier_h))
		_ok(absf(got - want) < EPS, "%s → ×%s（期望 ×%s）"
			% [String(c.get("name", "?")), str(got), str(want)])


## 批B·场景3：底盘 × Δ（DESIGN §806：Δ 表 4 行 × 悬浮/非悬浮）。
## 悬浮 0-2 档恒 ×1.0（不减速）但 ≥3 档仍挡；非悬浮走 B1 表。
func _scene_b3() -> void:
	var doc := _read_cases("b3_chassis")
	if doc.is_empty():
		return
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var tier := int(c.get("tier", 0))
		var hover := bool(c.get("hover", false))
		var want := float(c.get("expect", 1.0))
		var got := TerrainRules.slope_pass_factor(tier, hover)
		_ok(absf(got - want) < EPS, "%s 档 %d 悬浮=%s → ×%s（期望 ×%s）"
			% [String(c.get("name", "?")), tier, str(hover), str(got), str(want)])


## 批B·场景4：下坡阻力档（DESIGN §766-771 表外语义：下坡永不阻挡；阻力只影响手感）。
func _scene_b4() -> void:
	var doc := _read_cases("b4_downhill")
	if doc.is_empty():
		return
	var tier_h := float(doc.get("tier_height", 60.0))
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var dh := float(c.get("delta_h", 0.0))
		var want := float(c.get("expect", 1.0))
		var got := TerrainRules.slope_downhill_drag(dh, tier_h)
		_ok(absf(got - want) < EPS, "%s Δ=%s → 阻力 ×%s（期望 ×%s）"
			% [String(c.get("name", "?")), str(dh), str(got), str(want)])


## 批B·场景5：跌落伤害派生（DESIGN §786-788）。
func _scene_b5() -> void:
	var doc := _read_cases("b5_fall_damage")
	if doc.is_empty():
		return
	var base := float(doc.get("base", 20.0))
	for c in doc.get("damage_cases", []):
		if not (c is Dictionary):
			continue
		var tier := int(c.get("tier", 0))
		var factor := float(c.get("factor", 1.0))
		var want := float(c.get("expect", 0.0))
		var got := TerrainRules.fall_damage_per_module(tier, factor, base)
		_ok(absf(got - want) < EPS, "%s 档 %d ×%s → %s（期望 %s）"
			% [String(c.get("name", "?")), tier, str(factor), str(got), str(want)])
	var md = load("res://engine/sim/body/module_def.gd")
	for c in doc.get("chassis_cases", []):
		if not (c is Dictionary):
			continue
		var csn := StringName(String(c.get("chassis", "")))
		var want := float(c.get("expect", 1.0))
		var got: float = md.chassis_fall_factor(csn)
		_ok(absf(got - want) < EPS, "%s 底盘减免 → ×%s（期望 ×%s）"
			% [String(c.get("name", "?")), str(got), str(want)])


## B6 通行模型（2026-12-22 静态邻差制，取代首触 Δ 状态机）：
## NatureStack 把地形预分解为"Nature 与邻居"的通行子区域——常数层一块区域；
## 斜坡按线性结构分纵向段×横向带（PASS_STRIP 细分），每区域一个静态代表高度。
## 断言：分解数量、区域高度、档位门控（纵向相对落差 / 横向绝对落差 vs 带外平地）。
func _scene_b6() -> void:
	# 复刻瞭望坡几何：rect x∈[-550,-300] y∈[500,800]，沿东抬升 0→180，
	# side_falloff=90（走廊 |s|≤60，两侧楔面 90px）。
	var doc := {
		"nature": {"layers": [
			{"id": "ramp", "area": [-550, 500, 250, 300],
				"height": {"kind": "ramp", "a": [-550, 650], "dir": [1, 0],
					"L": 250.0, "H": 180.0, "side_falloff": 90.0}},
			{"id": "plateau", "area": [-300, -500, 700, 1000], "height": 180},
		]},
	}
	var stack := _build_stack(doc)
	stack.build_pass_regions()
	var n_ramp := 0
	var n_const := 0
	for reg in stack.pass_regions:
		if reg.band < 0:
			n_const += 1
		else:
			n_ramp += 1
	_ok(n_ramp == 24 and n_const == 1,
		"分解：斜坡 6 带 × 4 段 = %d 区域，常数层 %d 区域（期望 24 + 1）"
			% [n_ramp, n_const])

	# 常数层：整层一区域，高度即层高。
	var plat = stack.region_at(Vector2(-200, 0))
	_ok(plat != null and plat.band < 0 and absf(plat.height - 180.0) < EPS,
		"高台区域 @(−200,0)：h=%.1f（期望 180）" % (plat.height if plat != null else NAN))

	# 走廊顶段（t_c=0.875, f=1）：h=157.5 → 对平地落差 3 档 → 全底盘挡
	# （东崖爬不上去——用户手测 bug 的结构性封死）。
	var cor_top = stack.region_at(Vector2(-330, 635))
	_ok(cor_top != null and absf(cor_top.height - 157.5) < EPS,
		"走廊顶段区域高度 %.1f（期望 157.5）" % (cor_top.height if cor_top != null else NAN))
	_ok(TerrainRules.slope_tier(cor_top.height, 50.0) == 3,
		"走廊顶段 vs 平地 → 3 档（全挡）")

	# 纵向步进：中段走廊 112.5 → 顶段 157.5，Δ=45 → 0 档（缓坡全底盘可爬）。
	var cor_mid = stack.region_at(Vector2(-390, 635))
	_ok(cor_mid != null and absf(cor_mid.height - 112.5) < EPS,
		"走廊中段区域高度 %.1f（期望 112.5）" % (cor_mid.height if cor_mid != null else NAN))
	_ok(TerrainRules.slope_tier(cor_top.height - cor_mid.height, 50.0) == 0,
		"走廊纵向步进 Δ=45 → 0 档（可爬）")

	# 楔面内带顶段 f=0.75：h=118.125 → 2 档（悬浮/机甲进，履带/轮式挡）。
	var wedge_in = stack.region_at(Vector2(-330, 745))
	_ok(wedge_in != null and absf(wedge_in.height - 118.125) < EPS,
		"楔面内带顶段高度 %.1f（期望 118.125）" % (wedge_in.height if wedge_in != null else NAN))
	_ok(TerrainRules.slope_tier(wedge_in.height, 50.0) == 2,
		"楔面内带 vs 平地 → 2 档（悬浮/机甲可进）")

	# 楔面外带顶段 f=0.25：h=39.375 → 0 档（全底盘可进——楔缘与平地齐平语义）。
	var wedge_out = stack.region_at(Vector2(-330, 770))
	_ok(wedge_out != null and absf(wedge_out.height - 39.375) < EPS,
		"楔面外带顶段高度 %.1f（期望 39.375）" % (wedge_out.height if wedge_out != null else NAN))
	_ok(TerrainRules.slope_tier(wedge_out.height, 50.0) == 0,
		"楔面外带 vs 平地 → 0 档（全可进）")

	# 横向绝对门控封阶梯：楔面内带 → 走廊的跨界门 = 走廊带高 − 该侧行进方向
	# 带外平地高 = 157.5 − 0 → 3 档全挡（侧向低处进楔面后无法横向阶梯登顶）。
	var gate_lat: float = cor_top.height - cor_top.side_ground[0]
	_ok(absf(gate_lat - 157.5) < EPS and TerrainRules.slope_tier(gate_lat, 50.0) == 3,
		"横向门控：楔面→走廊 = %.1f → 3 档（阶梯登顶封死）" % gate_lat)

	# 层外查不到区域。
	_ok(stack.region_at(Vector2(-800, 0)) == null, "层外点 region_at → null")


## 批C·场景1：观察·视线基本判据（DESIGN §813-851）。
## 眼高 = 地形高 + EYE_H；可见 ⟺ 每个交段上遮挡面顶高 ≤ 视线高度。
func _scene_c1() -> void:
	_los_cases("c1_basic")


## C2-C7 通用驱动：nature 布局 + los_ok 点对断言（期望 = 可见与否）。
func _los_cases(id: String) -> void:
	var doc := _read_cases(id)
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var pa: Array = c.get("a", [])
		var pb: Array = c.get("b", [])
		if pa.size() < 2 or pb.size() < 2:
			continue
		var a := Vector2(float(pa[0]), float(pa[1]))
		var b := Vector2(float(pb[0]), float(pb[1]))
		var want := bool(c.get("expect", true))
		var got: bool = VisibilityRules.los_ok(stack, a, b)
		_ok(got == want, "%s → %s（期望 %s）"
			% [String(c.get("name", "?")),
				"可见" if got else "不可见", "可见" if want else "不可见"])


## 可见区间 → [[d0,d1], …]（断言用）。
static func _spans_of(nature, from: Vector2, dir: Vector2, reach: float,
		eye: float) -> Array:
	var flat := VisibilityRules.ground_spans(nature, from, dir, reach, eye)
	var out: Array = []
	for i in range(0, flat.size(), 2):
		out.append([flat[i], flat[i + 1]])
	return out


## 断言可见区间表：容差 1px。区间数、顺序、端点全对齐才算过。
func _ok_spans(nature, from: Vector2, dir: Vector2, reach: float, eye: float,
		expect: Array, label: String) -> void:
	var got := _spans_of(nature, from, dir, reach, eye)
	var same := got.size() == expect.size()
	if same:
		for i in expect.size():
			var g: Array = got[i]
			var e: Array = expect[i]
			if absf(float(g[0]) - float(e[0])) > 1.0 \
					or absf(float(g[1]) - float(e[1])) > 1.0:
				same = false
				break
	_ok(same, "%s → %s（期望 %s）"
		% [label, _fmt_spans(got), _fmt_spans(expect)])


static func _fmt_spans(list: Array) -> String:
	var parts: PackedStringArray = []
	for s in list:
		parts.append("[%.1f, %.1f]" % [float(s[0]), float(s[1])])
	return "{" + ", ".join(parts) + "}"


## C8 坑形高台（用户 2026-12-21 设计）：台中央嵌负高度凹坑，全层并集分段的
## 专属场景——单层分段拿不到层内嵌套边界，坑壁就进不了比较。
## 布局：台 x∈[800,1400] y∈[400,1000] h=180；坑 x∈[1000,1200] y∈[600,800] h=-40。
## 眼高：平地 20 / 台上 200 / 坑底 -20。
func _scene_c8() -> void:
	var doc := _read_cases("c8_pit")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	_ok(TerrainRules.height_at(stack, Vector2(1100, 700)) == -40.0,
		"凹坑负高度表达：坑底 height_at = -40")
	_ok(not VisibilityRules.los_ok(stack, Vector2(400, 700), Vector2(2000, 700)),
		"平地看高台：被西崖挡住（视线穿台体）")
	_ok(not VisibilityRules.los_ok(stack, Vector2(850, 700), Vector2(1100, 700)),
		"台上远看坑底：近沿遮挡，不可见")
	_ok(VisibilityRules.los_ok(stack, Vector2(988, 700), Vector2(1160, 700)),
		"贴近坑沿看坑底：可见（同一个判据，没有任何豁免）")
	_ok(not VisibilityRules.los_ok(stack, Vector2(1100, 700), Vector2(400, 700)),
		"坑底看外面不可见（竖直坑壁，双向验证）")
	# 用户实锤（2026-12-23 截图二）：隔坑的**对岸台面**必须可见——
	# 台上眼(200) → 对岸台面(180) 的弦全程在地形之上，坑只挡住坑内近段。
	_ok(VisibilityRules.los_ok(stack, Vector2(950, 700), Vector2(1250, 700)),
		"隔坑看对岸同高台面：可见（旧实现错误判黑）")


## C9 黑幕：**地表可见区间表**（同一判据看地表）。区间可以多段——
## "近处被崖沿压住、越过崖沿之后重新亮起"是判据的天然结果，不是特例。
func _scene_c9() -> void:
	var doc := _read_cases("c8_pit")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	# 台上（x=950，离坑沿 50）平视：台面亮到坑沿(50) → 坑内近段黑
	# → 越过坑沿后坑底远段/对岸台面重新亮起（250 起）。
	_ok_spans(stack, Vector2(950, 700), Vector2.RIGHT, 1000.0, 20.0,
		[[0.0, 50.0], [250.0, 450.0]], "台上看坑：近黑远亮（两段可见区间）")
	# 平地看高台：亮到西沿即止，崖面之后全黑（崖壁正对视线，钻不进去）。
	_ok_spans(stack, Vector2(400, 700), Vector2.RIGHT, 1600.0, 20.0,
		[[0.0, 400.0]], "平地看高台：亮到西沿 400 即止")
	# 用户实锤 ①（2026-12-23 截图一）：浅坑 → 近段坑底被坑沿压住、
	# 远段坑底看得见。平地 h=0，坑 h=-40 x∈[100,500]，眼 20 在原点。
	# 弦斜率越过坑沿的点在 t=60/0.2=300 → 坑底 [300,500] 可见，
	# 之后地面 s=-20/t 恒在弦之上 → 一直亮到射程尽头。
	var sh := NatureStack.new()
	var pit := NatureStack.Layer.new()
	pit.id = &"pit"
	pit.priority = 6
	pit.height = -40.0
	pit.area = TerrainRules.rect_poly(Rect2(100, -100, 400, 200))
	sh.add_layer(pit)
	_ok_spans(sh, Vector2.ZERO, Vector2.RIGHT, 1000.0, 20.0,
		[[0.0, 100.0], [300.0, 1000.0]], "浅坑：近段黑、远段亮")
	# 楔面 + 高台（2026-12-21 用户 c_sight 实锤"眼高 88 为何看得见 180 区域"）：
	# 没有豁免之后，楔面之后的 180 高台就是看不见——判据只有一个答案。
	var stack2 := NatureStack.new()
	var wramp := NatureStack.Layer.new()
	wramp.id = &"ramp_wedge"
	wramp.priority = 5
	wramp.height = {"kind": "ramp", "a": [-50, 800], "dir": [0, -1],
		"L": 300.0, "H": 180.0, "side_falloff": 90.0}
	wramp.area = PackedVector2Array([
		Vector2(-200, 500), Vector2(100, 500),
		Vector2(100, 800), Vector2(-200, 800)])
	stack2.add_layer(wramp)
	var wplat := NatureStack.Layer.new()
	wplat.id = &"plateau"
	wplat.priority = 5
	wplat.height = 180.0
	wplat.area = PackedVector2Array([
		Vector2(-300, -500), Vector2(400, -500),
		Vector2(400, 500), Vector2(-300, 500)])
	stack2.add_layer(wplat)
	var wp := Vector2(30, 644)
	var wc := Vector2(268, 434)
	_ok(not VisibilityRules.los_ok(stack2, wp, wc, 20.0, 20.0),
		"楔上看 180 高台：不可见（同一判据，没有探头豁免）")


## C10 载具身高（2026-12-21，用户定义）：视线起点 = 车心地面高 + 身高
## （悬浮 34 / 机甲 26 / 履带 = 轮式 20）。同一堵 24 墙判别四种眼高组合。
func _scene_c10() -> void:
	var doc := _read_cases("c10_expose")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var label := String(c.get("name", "?"))
		match String(c.get("probe", "")):
			"chassis_eye":
				var eye: float = TerrainRules.chassis_eye(
					StringName(String(c.get("chassis", ""))))
				_ok(absf(eye - float(c.get("expect", 0.0))) < 1e-6,
					"%s（实际 %.0f）" % [label, eye])
			"los", "los_default":
				var pa: Array = c.get("a", [])
				var pb: Array = c.get("b", [])
				if pa.size() < 2 or pb.size() < 2:
					continue
				var a := Vector2(float(pa[0]), float(pa[1]))
				var b := Vector2(float(pb[0]), float(pb[1]))
				var want := bool(c.get("expect", true))
				var got: bool
				if String(c.get("probe")) == "los_default":
					got = VisibilityRules.los_ok(stack, a, b)
				else:
					got = VisibilityRules.los_ok(stack, a, b,
						float(c.get("eye_a", TerrainRules.EYE_H)),
						float(c.get("eye_b", TerrainRules.EYE_H)))
				_ok(got == want, "%s（实际 %s）"
					% [label, "可见" if got else "不可见"])
	# 命中区间（2026-12-23 用户定）：普通底盘 [地表, 地表+身高]；
	# 悬浮车车身只厚 20，车下有悬浮间隙 → 下界抬到 车顶−20。
	var hb := TerrainRules.hit_band(&"hover", 0.0)
	_ok(absf(hb.x - 14.0) < EPS and absf(hb.y - 34.0) < EPS,
		"悬浮命中区间 = [14, 34]（实际 [%.1f, %.1f]）" % [hb.x, hb.y])
	hb = TerrainRules.hit_band(&"track", 100.0)
	_ok(absf(hb.x - 100.0) < EPS and absf(hb.y - 120.0) < EPS,
		"履带命中区间 = [地表, 地表+20]（实际 [%.1f, %.1f]）" % [hb.x, hb.y])
	hb = TerrainRules.hit_band(&"walker", 0.0)
	_ok(absf(hb.x) < EPS and absf(hb.y - 26.0) < EPS,
		"机甲命中区间 = [0, 26]（实际 [%.1f, %.1f]）" % [hb.x, hb.y])


## C11 斜坡与眼高（2026-12-21 用户反馈"坡下段应该能看见"）：线性坡从外面看
## 是"倾离自己的面"，视线弦全程在坡面之上——坡面应亮到坡顶。侧缘竖直崖挡是对的。
func _scene_c11() -> void:
	var doc := _read_cases("c11_ramp_eye")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary) or String(c.get("probe", "")) != "ground_reach":
			continue
		var pa: Array = c.get("a", [])
		var pd: Array = c.get("dir", [])
		if pa.size() < 2 or pd.size() < 2:
			continue
		var a := Vector2(float(pa[0]), float(pa[1]))
		var dir := Vector2(float(pd[0]), float(pd[1]))
		# `expect` = 第一段可见区间的终点（单段可见时等价于旧"地表可见最远距离"）。
		var flat: PackedFloat32Array = VisibilityRules.ground_spans(stack, a, dir,
			float(c.get("reach", 1600.0)), float(c.get("eye", TerrainRules.EYE_H)))
		var got: float = float(flat[1]) if flat.size() >= 2 else 0.0
		var want: float = float(c.get("expect", 0.0))
		_ok(absf(got - want) < 0.5, "%s（实际 %.1f）" % [String(c.get("name", "?")), got])
	# 真实链路复核（Perception.rings → 黑幕射线表）：站坡正南 eye20，
	# 正北那条射线的第一段可见必须止在崖沿 ≈400（坡面亮到坡顶）。
	var perc := PerceptionScript.new()
	perc.nature = stack
	var rings: Dictionary = perc.rings(Vector2(-50, 900), 1600.0,
		Vector2(0, -1), 0.2, 1.5, 20.0)
	var dirs: PackedVector2Array = rings["dirs"]
	var best_i := -1
	var best_d := INF
	for i in dirs.size():
		var dd := absf(angle_difference(dirs[i].angle(), -PI * 0.5))
		if dd < best_d:
			best_d = dd
			best_i = i
	var best_spans: PackedFloat32Array = rings["spans"][best_i] if best_i >= 0 else PackedFloat32Array()
	var first_end: float = float(best_spans[1]) if best_spans.size() >= 2 else -1.0
	_ok(absf(first_end - 400.0) < 1.0,
		"真实链路（rings 正北射线）第一段可见止于 %.1f（期望 400 崖沿）" % first_end)


## C12 路堤式侧坡（side_falloff，用户 12-21 拍板，opt-in 默认 0 = 垂直侧崖）：
## 楔形高度 = 纵向进度 × 横向进度，区域侧缘归零。断言：
## 高度剖面（中央全高/侧缘零/带内半高/两侧对称）+ 侧向视线（falloff 坡
## 侧面全程可见 vs 无 falloff 坡侧崖截断——同一数据模型的直接对照）。
func _scene_c12() -> void:
	var doc := _read_cases("c12_side_falloff")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		match String(c.get("probe", "")):
			"height":
				var pp: Array = c.get("p", [])
				if pp.size() < 2:
					continue
				var gh: float = TerrainRules.height_at(stack,
					Vector2(float(pp[0]), float(pp[1])))
				var wh: float = float(c.get("expect", 0.0))
				_ok(absf(gh - wh) < 0.01, "%s（实际 %.2f）"
					% [String(c.get("name", "?")), gh])
			"ground_reach":
				var pa: Array = c.get("a", [])
				var pd: Array = c.get("dir", [])
				if pa.size() < 2 or pd.size() < 2:
					continue
				var a := Vector2(float(pa[0]), float(pa[1]))
				var dir := Vector2(float(pd[0]), float(pd[1]))
				var flat: PackedFloat32Array = VisibilityRules.ground_spans(
					stack, a, dir, float(c.get("reach", 1600.0)),
					float(c.get("eye", TerrainRules.EYE_H)))
				var gr: float = float(flat[1]) if flat.size() >= 2 else 0.0
				var wr: float = float(c.get("expect", 0.0))
				_ok(absf(gr - wr) < 0.5, "%s（实际 %.1f）"
					% [String(c.get("name", "?")), gr])
			"los":
				# 行为级：两端都在/贴边界，判据用支撑高后可见性正确。
				var la: Array = c.get("a", [])
				var lb: Array = c.get("b", [])
				if la.size() < 2 or lb.size() < 2:
					continue
				var l_ok: bool = VisibilityRules.los_ok(stack,
					Vector2(float(la[0]), float(la[1])),
					Vector2(float(lb[0]), float(lb[1])))
				_ok(l_ok == bool(c.get("expect", true)), "%s（实际 %s）"
					% [String(c.get("name", "?")),
					"可见" if l_ok else "不可见"])


## C6 两档同源（DESIGN §3398）：同一组点分别喂 Perception.line_blocked
## 与 Visibility.los_ok，断言结论一致——没有第二套判定。
func _scene_c6() -> void:
	var doc := _read_cases("c6_two_tiers")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	var p := PerceptionScript.new()
	p.nature = stack
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var pa: Array = c.get("a", [])
		var pb: Array = c.get("b", [])
		if pa.size() < 2 or pb.size() < 2:
			continue
		var a := Vector2(float(pa[0]), float(pa[1]))
		var b := Vector2(float(pb[0]), float(pb[1]))
		var want := bool(c.get("expect_visible", true))
		var by_los: bool = VisibilityRules.los_ok(stack, a, b)
		var by_perc: bool = not p.line_blocked(a, b)
		_ok(by_los == want and by_perc == want and by_los == by_perc,
			"%s → los_ok=%s line_blocked=%s（期望 %s）"
				% [String(c.get("name", "?")),
					"可见" if by_los else "不可见",
					"可见" if by_perc else "不可见",
					"可见" if want else "不可见"])


## D1 直射平飞判据（2026-12-21 用户定）：直射武器（激光/直射实弹）以
## z = height_at(shooter)+eye 恒高平飞——地形高于 z 撞面截断，低于 z
## 取消碰撞飞过（黑幕阴影不截直射）。Laser.tick 在 nature 存在时调的就是
## 这个函数（eye = chassis_eye）；实弹侧接线归 D2。
func _scene_d1() -> void:
	var doc := _read_cases("d1_direct")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var pa: Array = c.get("a", [])
		var pd: Array = c.get("dir", [])
		if pa.size() < 2 or pd.size() < 2:
			continue
		var a := Vector2(float(pa[0]), float(pa[1]))
		var dir := Vector2(float(pd[0]), float(pd[1])).normalized()
		var length := float(c.get("length", 420.0))
		var eye: float
		if c.has("chassis"):
			eye = TerrainRules.chassis_eye(StringName(String(c.get("chassis"))))
		else:
			eye = float(c.get("eye", TerrainRules.EYE_H))
		var got: float = TerrainRules.direct_fire_reach(stack, a, dir, length, eye)
		var want := float(c.get("expect", length))
		_ok(absf(got - want) < 0.5, "%s → %.1f（期望 %.0f）"
			% [String(c.get("name", "?")), got, want])


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[terrain] PASS  %s" % what)
	else:
		_fail += 1
		print("[terrain] FAIL  %s" % what)
