extends Node2D

## 【测试工装 · 不属于引擎】地形高度单测（DESIGN「地形高度 · 三块」）。
## 每个场景 = 一份 cases/*.json，读表逐条断言，抄表不抄帧。
## 推进协议：写 JSON → 跑红 → 实现纯函数转绿 → 全量回归 → 下一个场景。
##
## 用法：godot --headless --path . res://tools/tests/terrain/terrain_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

## 用 preload 而非全局类名：新文件首次 headless 运行时还不在 class cache 里。
const TerrainRules = preload("res://engine/sim/rules/terrain_rules.gd")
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


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[terrain] PASS  %s" % what)
	else:
		_fail += 1
		print("[terrain] FAIL  %s" % what)
