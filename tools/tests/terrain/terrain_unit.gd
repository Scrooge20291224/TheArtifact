extends Node2D

## 【测试工装 · 不属于引擎】地形高度单测（DESIGN「地形高度 · 三块」）。
## 每个场景 = 一份 cases/*.json，读表逐条断言，抄表不抄帧。
## 推进协议：写 JSON → 跑红 → 实现纯函数转绿 → 全量回归 → 下一个场景。
##
## 用法：godot --headless --path . res://tools/tests/terrain/terrain_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

## 用 preload 而非全局类名：新文件首次 headless 运行时还不在 class cache 里。
const TerrainRules = preload("res://engine/sim/rules/terrain_rules.gd")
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
	_scene_los_block()
	_los_cases("c2_cliff")
	_los_cases("c3_deadzone")
	_los_cases("c4_far_peak")
	_los_cases("c5_near_sight")
	_scene_c6()
	_scene_c8()
	_scene_c9()
	_scene_c10()
	_scene_c11()
	_scene_c12()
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
	for c in doc.get("passable_cases", []):
		if not (c is Dictionary):
			continue
		var tier := int(c.get("tier", 0))
		var want := bool(c.get("expect", true))
		var got := TerrainRules.slope_passable(tier)
		_ok(got == want, "%s 档 %d → 可过=%s（期望 %s）"
			% [String(c.get("name", "?")), tier, str(got), str(want)])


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


## B6 首触状态机（DESIGN §764-778）：喂接触序列，逐步断言判决。
## 序列状态 = [判决, 上次接触时刻]，起步无登记（-1）。
func _scene_b6() -> void:
	var doc := _read_cases("b6_first_touch")
	if doc.is_empty():
		return
	var grace := float(doc.get("grace", 0.1))
	for c in doc.get("seq_cases", []):
		if not (c is Dictionary):
			continue
		var verdict := -1
		var touch_t := 0.0
		var t := 0.0
		var prev_tier := -1
		for s in c.get("steps", []):
			if not (s is Dictionary):
				continue
			var step_dt := float(s.get("dt", 0.0))
			t += step_dt
			# 区间推进：上一步的接触状态贯穿到本步时刻。接触区间超过半个宽限时
			# 细分推进——连续接触必须按帧喂（帧间隔 ≪ grace），宽限语义才成立；
			# 真实运行是逐物理帧调用的，天然满足。
			if prev_tier >= 0 and step_dt > grace * 0.5:
				var n := int(ceilf(step_dt / (grace * 0.5)))
				for k in n:
					var tt := t - step_dt + step_dt * float(k + 1) / float(n)
					var rr: Array = TerrainRules.first_touch_step(
						verdict, touch_t, prev_tier, tt, grace)
					verdict = int(rr[0])
					touch_t = float(rr[1])
			else:
				var r: Array = TerrainRules.first_touch_step(
					verdict, touch_t, prev_tier, t, grace)
				verdict = int(r[0])
				touch_t = float(r[1])
			# 本步时刻切换接触状态
			var r2: Array = TerrainRules.first_touch_step(
				verdict, touch_t, int(s.get("tier", -1)), t, grace)
			verdict = int(r2[0])
			touch_t = float(r2[1])
			prev_tier = int(s.get("tier", -1))
			if s.has("expect"):
				_ok(verdict == int(s.get("expect")), "%s · t=%.3fs 判决=%d（期望 %s）"
					% [String(c.get("name", "?")), t, verdict, str(s.get("expect"))])


## 批C·场景1：观察·视线基本判据（DESIGN §813-851）。
## 眼高 = 地形高 + EYE_H；可见 ⟺ 每个交段上遮挡面顶高 ≤ 视线高度。
func _scene_c1() -> void:
	_los_cases("c1_basic")


## C2-C5 / C7 通用驱动：nature 布局 + los_ok 点对断言（期望 = 可见与否）。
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
		var got: bool = TerrainRules.los_ok(stack, a, b)
		_ok(got == want, "%s → %s（期望 %s）"
			% [String(c.get("name", "?")),
				"可见" if got else "不可见", "可见" if want else "不可见"])


## C6 前置：los_block_t 第一遮挡点（玩家黑幕的射线截断用，与 los_ok 同源）。
## c1 布局：高墙45 x∈[420,460]，台地60 x∈[560,680]，平地眼高 20。
func _scene_los_block() -> void:
	var doc := _read_cases("c1_basic")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	# 高墙挡：平地视线 y=180 从 x=100 到 540，入墙点 x=420 → t=320/440≈0.727
	var t := TerrainRules.los_block_t(stack, Vector2(100, 180), Vector2(540, 180))
	_ok(t > 0.72 and t < 0.735, "高墙入射点 t=%.3f（期望≈0.727，遮挡点在墙面 x=420）" % t)
	_ok(not TerrainRules.los_ok(stack, Vector2(100, 180), Vector2(540, 180)),
		"同源校验：los_ok 与 los_block_t 结论一致（不可见）")
	# 全程可见 → -1（y=350 线在所有遮挡带之外）
	var tc := TerrainRules.los_block_t(stack, Vector2(100, 350), Vector2(600, 350))
	_ok(tc < 0.0, "空地射线返回 -1（实际 %.3f）" % tc)
	# 近距豁免：< NEAR_SIGHT 一律可见 → -1（跨高墙也没用）
	var tn := TerrainRules.los_block_t(stack, Vector2(300, 180), Vector2(380, 180))
	_ok(tn < 0.0, "近距豁免段返回 -1（实际 %.3f）" % tn)


## C8 坑形高台（用户 2026-12-21 设计）：台中央嵌负高度凹坑，全层并集分段的
## 专属场景——单层分段拿不到层内嵌套边界，坑内会被错误判可见。
## 布局：台 x∈[800,1400] y∈[400,1000] h=180；坑 x∈[1000,1200] y∈[600,800] h=-40。
## 眼高：平地 20 / 台上 200 / 坑底 -20。
func _scene_c8() -> void:
	var doc := _read_cases("c8_pit")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	_ok(TerrainRules.height_at(stack, Vector2(1100, 700)) == -40.0,
		"凹坑负高度表达：坑底 height_at = -40")
	# 平地远看高台：挡在西沿 x=800 → t = 400/1600 = 0.25（高台整体阴影）
	var t1 := TerrainRules.los_block_t(stack, Vector2(400, 700), Vector2(2000, 700))
	_ok(absf(t1 - 0.25) < 0.005, "平地看高台挡在西沿 t=%.3f（期望 0.250）" % t1)
	# 台上远看坑底：视线在台面上先钻到 180 之下（近沿遮挡）→ 解析零点 20/220≈0.0909
	var t2 := TerrainRules.los_block_t(stack, Vector2(850, 700), Vector2(1100, 700))
	_ok(t2 > 0.085 and t2 < 0.095, "台上远看坑底挡在台面 t=%.3f（期望≈0.0909）" % t2)
	_ok(not TerrainRules.los_ok(stack, Vector2(850, 700), Vector2(1100, 700)),
		"台上远看坑底不可见（凹坑内依然阴影）")
	# 贴到坑沿 12px 处看坑底：入射角变陡越过坑沿 → 可见
	_ok(TerrainRules.los_ok(stack, Vector2(988, 700), Vector2(1160, 700)),
		"贴近坑沿看坑底可见（靠近凹坑边缘才能看清）")
	# 坑底看外面：远侧坑壁（竖直 180 突变）挡住一切 → 不可见
	_ok(not TerrainRules.los_ok(stack, Vector2(1100, 700), Vector2(400, 700)),
		"坑底看外面不可见（竖直坑壁遮挡，双向验证）")


## C9 黑幕地表可见距离（los_ground_reach，用户"台上台下视野差距很大"修正）。
## 地表判据：视线终点落在地表本身；台面在台上恒可见，阴影只在崖/坑沿之外。
func _scene_c9() -> void:
	var doc := _read_cases("c8_pit")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	var got: float = TerrainRules.los_ground_reach(
		stack, Vector2(400, 700), Vector2.RIGHT, 1600.0)
	_ok(absf(got - 400.0) < 0.5, "平地看高台：地表可见到西沿 %.1f（期望 400）" % got)
	got = TerrainRules.los_ground_reach(
		stack, Vector2(1150, 500), Vector2.LEFT, 1000.0)
	_ok(absf(got - 350.0) < 0.5, "台上远看西崖：阴影从崖沿起 %.1f（期望 350）" % got)
	got = TerrainRules.los_ground_reach(
		stack, Vector2(850, 700), Vector2.RIGHT, 1000.0)
	_ok(absf(got - 150.0) < 0.5, "台上远看坑：阴影从近沿起 %.1f（期望 150）" % got)
	got = TerrainRules.los_ground_reach(
		stack, Vector2(988, 700), Vector2.RIGHT, 1000.0)
	_ok(got == 1000.0, "台上贴坑沿 12px：探头豁免 → 全程可见（实际 %.1f）" % got)
	got = TerrainRules.los_ground_reach(
		stack, Vector2(850, 700), Vector2.LEFT, 1000.0)
	_ok(got == 1000.0, "台上贴西崖 50px：探头豁免 → 崖下平地亮起（实际 %.1f）" % got)
	got = TerrainRules.los_ground_reach(
		stack, Vector2(1100, 700), Vector2.LEFT, 1000.0)
	_ok(absf(got - 100.0) < 0.5,
		"坑底看外：失效在坑壁基部 %.1f（期望 100，向上遮挡不豁免）" % got)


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
					got = TerrainRules.los_ok(stack, a, b)
				else:
					got = TerrainRules.los_ok(stack, a, b,
						float(c.get("eye_a", TerrainRules.EYE_H)),
						float(c.get("eye_b", TerrainRules.EYE_H)))
				_ok(got == want, "%s（实际 %s）"
					% [label, "可见" if got else "不可见"])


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
		var got: float = TerrainRules.los_ground_reach(stack, a, dir,
			float(c.get("reach", 1600.0)), float(c.get("eye", TerrainRules.EYE_H)))
		var want: float = float(c.get("expect", 0.0))
		_ok(absf(got - want) < 0.5, "%s（实际 %.1f）" % [String(c.get("name", "?")), got])
	# 黑幕多边形复核（真实 Perception 链路：扇面 + 端点射线 + 地表判据）：
	# 站坡正南 eye20，±10° 锥内（射线全部真正越过坡面）最近顶点应在崖沿
	# ≈400（坡面亮到坡顶）。±20° 会把掠过坡东缘的射线也算进来——坡东崖
	# 挡住坡后方平地是正确阴影（c11 复核教训：顶点在东缘 d≈327 是对的）。
	var perc := PerceptionScript.new(get_world_2d().direct_space_state)
	perc.nature = stack
	var poly := perc.polygon(Vector2(-50, 900), 1600.0, Vector2(0, -1), 0.2, 1.5, 20.0)
	var worst := INF
	for v in poly:
		var dv := v - Vector2(-50, 900)
		if dv.length() < 1.0:
			continue
		var ang := absf(angle_difference(dv.angle(), -PI * 0.5))
		if ang < deg_to_rad(10.0) and dv.length() < worst:
			worst = dv.length()
	_ok(worst > 395.0, "黑幕正前 ±10° 锥内最近顶点 %.1f（期望 ≈400 崖沿，坡面亮）" % worst)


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
				var gr: float = TerrainRules.los_ground_reach(stack, a, dir,
					float(c.get("reach", 1600.0)),
					float(c.get("eye", TerrainRules.EYE_H)))
				var wr: float = float(c.get("expect", 0.0))
				_ok(absf(gr - wr) < 0.5, "%s（实际 %.1f）"
					% [String(c.get("name", "?")), gr])
			"los":
				# 行为级：两端都在/贴边界，判据用支撑高后可见性正确。
				var la: Array = c.get("a", [])
				var lb: Array = c.get("b", [])
				if la.size() < 2 or lb.size() < 2:
					continue
				var l_ok: bool = TerrainRules.los_ok(stack,
					Vector2(float(la[0]), float(la[1])),
					Vector2(float(lb[0]), float(lb[1])))
				_ok(l_ok == bool(c.get("expect", true)), "%s（实际 %s）"
					% [String(c.get("name", "?")),
					"可见" if l_ok else "不可见"])


## C6 两档同源（DESIGN §3398）：同一组点分别喂 Perception.line_blocked
## （nature 接入后）与 TerrainRules.los_ok，断言结论一致——没有第二套判定。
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
		var by_los: bool = TerrainRules.los_ok(stack, a, b)
		var by_perc: bool = not p.line_blocked(a, b)
		_ok(by_los == want and by_perc == want and by_los == by_perc,
			"%s → los_ok=%s line_blocked=%s（期望 %s）"
				% [String(c.get("name", "?")),
					"可见" if by_los else "不可见",
					"可见" if by_perc else "不可见",
					"可见" if want else "不可见"])


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[terrain] PASS  %s" % what)
	else:
		_fail += 1
		print("[terrain] FAIL  %s" % what)
