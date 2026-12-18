extends Node2D

## 【测试工装 · 不属于引擎】富尔顿回收结算单测（构想见 `docs/IDEAS.md` §5A）。
##
## 测六组：
##   1) 归一化：绝对参考常数、钳位、威胁度换算；
##   2) 反抗能力 C：无核 / 有核但停机 / 没油 / 正常 四档；
##   3) 四层概率：任意输入下和恒为 1、每项在 [0,1]；
##   4) EMP 加成：有利度上升、每一层都往有利侧偏、损伤预算减半；
##   5) 抽签：同 seed 同结果、分布贴合概率、窗口被打断按"未挂上"；
##   6) 损伤分配：先功能血后结构血、材质权重、核心结构血量保底。
##
## 用法：godot --headless --path . res://tools/tests/fulton_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

## 用 preload 而不是全局类名：新文件在 headless 首次运行时还不在
## `.godot/global_script_class_cache.cfg` 里，写 `FultonRules` 会解析失败。
const Fulton = preload("res://engine/sim/rules/fulton_rules.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[test] 富尔顿结算 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_t_normalize()
	_t_resist()
	_t_probs_sum()
	_t_emp_helps()
	_t_struggle()
	_t_threat()
	_t_draw()
	_t_damage_order()
	_t_damage_weight()
	_t_core_guard()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- ① 归一化

func _t_normalize() -> void:
	var m := Fulton.measure({"speed": Fulton.V_REF})
	_ok(absf(float(m["v"]) - 1.0) < 1e-6, "速度参考值 = 1.0（600 px/s）")

	m = Fulton.measure({"speed": 300.0})
	_ok(absf(float(m["v"]) - 0.5) < 1e-6, "半速 = 0.5")

	m = Fulton.measure({"speed": 99999.0, "accel": 99999.0, "spin": 999.0})
	_ok(absf(float(m["v"]) - 1.0) < 1e-6 and absf(float(m["a"]) - 1.0) < 1e-6
		and absf(float(m["w"]) - 1.0) < 1e-6, "超参考值一律钳到 1.0")

	m = Fulton.measure({"spin": -Fulton.W_REF})
	_ok(absf(float(m["w"]) - 1.0) < 1e-6, "角速度取绝对值（左转右转一样挣扎）")

	_ok(absf(Fulton.threat_of(Fulton.THREAT_REF) - 1.0) < 1e-6,
		"威胁度参考值 = 1.0")
	_ok(absf(Fulton.threat_of(-5.0)) < 1e-6, "负威胁钳到 0")


# ---------------------------------------------------------------- ② 反抗能力

func _t_resist() -> void:
	var raw := {"core_live": false}
	_ok(absf(Fulton.resist_of(raw) - Fulton.C_NONE) < 1e-6,
		"没有活着的核心 → 0.10（只剩惯性）")

	raw = {"core_live": true, "core_active": false}
	_ok(absf(Fulton.resist_of(raw) - Fulton.C_IDLE) < 1e-6,
		"核心还在但被打停机（EMP 满条）→ 0.30")

	raw = {"core_live": true, "core_active": true, "fuel": 0.0}
	_ok(absf(Fulton.resist_of(raw) - Fulton.C_IDLE) < 1e-6,
		"核心好但没油 → 0.30")

	raw = {"core_live": true, "core_active": true, "fuel": 0.6}
	_ok(absf(Fulton.resist_of(raw) - Fulton.C_FULL) < 1e-6,
		"核心活着、有油、听使唤 → 1.00")

	raw = {"core_live": true, "core_active": true}
	_ok(absf(Fulton.resist_of(raw) - Fulton.C_FULL) < 1e-6,
		"没有油箱的载具按满油算（缺省不惩罚）")


# ---------------------------------------------------------------- ③ 概率和为 1

func _t_probs_sum() -> void:
	var bad_sum := 0
	var bad_range := 0
	for r in [0.0, 0.1, 0.35, 0.5, 0.8, 1.0]:
		for e in [0.0, 0.25, 0.5, 0.75, 1.0]:
			for d in [0.0, 0.4, 1.0]:
				var p := Fulton.layer_probs({"R": r, "E": e, "D": d})
				var s := float(p["miss"]) + float(p["ruin"]) + float(p["damaged"]) + float(p["clean"])
				if absf(s - 1.0) > 1e-9:
					bad_sum += 1
				for k in ["miss", "ruin", "damaged", "clean"]:
					if float(p[k]) < -1e-9 or float(p[k]) > 1.0 + 1e-9:
						bad_range += 1
	_ok(bad_sum == 0, "90 组输入的四层概率和恒为 1（越界 %d 组）" % bad_sum)
	_ok(bad_range == 0, "每一层概率都在 [0,1]（越界 %d 次）" % bad_range)

	var worst := Fulton.layer_probs({"R": 1.0, "E": 0.0, "D": 1.0})
	_ok(float(worst["clean"]) < 0.6,
		"满挣扎 + 满威胁时完好收容明显低于 60%%（实际 %.3f）" % float(worst["clean"]))
	var best := Fulton.layer_probs({"R": 0.0, "E": 1.0, "D": 0.0})
	_ok(float(best["clean"]) > 0.6,
		"零挣扎 + 满 EMP 时完好收容明显高于 60%%（实际 %.3f）" % float(best["clean"]))


# ---------------------------------------------------------------- ④ EMP 加成

func _t_emp_helps() -> void:
	var cold := Fulton.layer_probs({"R": 0.6, "E": 0.0, "D": 0.4})
	var jammed := Fulton.layer_probs({"R": 0.6, "E": 1.0, "D": 0.4})
	_ok(float(jammed["miss"]) < float(cold["miss"]), "EMP 满条：① 未挂上 变少")
	_ok(float(jammed["ruin"]) < float(cold["ruin"]), "EMP 满条：② 摔毁丢失 变少")
	_ok(float(jammed["damaged"]) < float(cold["damaged"]), "EMP 满条：③ 带损收容 变少")
	_ok(float(jammed["clean"]) > float(cold["clean"]), "EMP 满条：④ 完好收容 变多")

	var f0 := float(Fulton.measure({"speed": Fulton.V_REF, "core_live": true,
		"core_active": true})["F"])
	var f1 := float(Fulton.measure({"speed": Fulton.V_REF, "core_live": true,
		"core_active": true, "jam": 1.0})["F"])
	_ok(absf((f1 - f0) - Fulton.EMP_FAVOR) < 1e-6,
		"有利度 F 的 EMP 加成正好是 %.2f（实际 %.4f）" % [Fulton.EMP_FAVOR, f1 - f0])

	var b0 := Fulton.budget_of({"R": 0.5, "E": 0.0, "D": 0.5})
	var b1 := Fulton.budget_of({"R": 0.5, "E": 1.0, "D": 0.5})
	_ok(absf(b1 - b0 * (1.0 - Fulton.EMP_BUDGET)) < 1e-9,
		"EMP 满条把损伤预算压到 %.0f%%（%.4f → %.4f）"
			% [(1.0 - Fulton.EMP_BUDGET) * 100.0, b0, b1])


# ---------------------------------------------------------------- ⑤ 挣扎

func _t_struggle() -> void:
	var still := Fulton.measure({})
	_ok(absf(float(still["S"])) < 1e-9, "一动不动 → 挣扎 0")
	_ok(absf(float(still["F"]) - 1.0) < 1e-9, "一动不动 → 有利度满")

	var full := Fulton.measure({
		"speed": Fulton.V_REF, "accel": Fulton.A_REF, "spin": Fulton.W_REF,
	})
	_ok(absf(float(full["S"]) - 1.0) < 1e-6, "三项都到参考值 → 挣扎 1.0")

	var weak := Fulton.layer_probs({"R": 0.1, "E": 0.0, "D": 0.3})
	var strong := Fulton.layer_probs({"R": 0.9, "E": 0.0, "D": 0.3})
	_ok(float(strong["miss"]) > float(weak["miss"]), "挣扎越强越容易挂不上")
	_ok(float(strong["damaged"]) > float(weak["damaged"]), "挣扎越强越容易收容带损")
	_ok(float(strong["clean"]) < float(weak["clean"]), "挣扎越强越不可能完好")

	# 有效挣扎 = S × C：同一个 S，核心没了只剩一成
	var alive := Fulton.measure({
		"speed": 300.0, "core_live": true, "core_active": true,
	})
	var dead := Fulton.measure({
		"speed": 300.0, "core_live": false,
	})
	_ok(absf(float(dead["R"]) - float(alive["R"]) * Fulton.C_NONE) < 1e-6,
		"有效挣扎 R = S × C（无核只剩 %.0f%%）" % (Fulton.C_NONE * 100.0))


# ---------------------------------------------------------------- ⑥ 威胁度

## 威胁度只进"收容有多暴力"这一层，不该影响"挂不挂得上"。
## 否则玩家会以为"把它打瘫武器能提高挂上率"，而实际上那条归挣扎管。
func _t_threat() -> void:
	var low := Fulton.layer_probs({"R": 0.4, "E": 0.0, "D": 0.0})
	var high := Fulton.layer_probs({"R": 0.4, "E": 0.0, "D": 1.0})
	_ok(absf(float(low["miss"]) - float(high["miss"])) < 1e-9, "威胁度不影响 ①")
	_ok(absf(float(low["ruin"]) - float(high["ruin"])) < 1e-9, "威胁度不影响 ②")
	_ok(float(high["damaged"]) > float(low["damaged"]), "威胁越高越容易在收容中被暴力处理")
	_ok(Fulton.budget_of({"R": 0.4, "E": 0.0, "D": 1.0})
		> Fulton.budget_of({"R": 0.4, "E": 0.0, "D": 0.0}), "威胁越高损伤预算越大")


# ---------------------------------------------------------------- ⑦ 抽签

func _t_draw() -> void:
	var ctx := {
		"speed": 120.0, "accel": 60.0, "spin": 0.4, "jam": 0.2,
		"threat_raw": 4000.0, "core_live": true, "core_active": true, "fuel": 0.8,
		"seed": 7,
	}
	var a := Fulton.resolve(ctx)
	var b := Fulton.resolve(ctx)
	_ok(a["layer"] == b["layer"], "同一份 ctx + 同一个 seed → 同一层结果")
	_ok(a["budget"] == b["budget"], "同一份 ctx + 同一个 seed → 同一份预算")

	# 分布：2000 次抽样应当贴合概率（单层误差 < 0.05）
	var p: Dictionary = a["p"]
	var hit := {1: 0, 2: 0, 3: 0, 4: 0}
	var n := 2000
	for i in n:
		var c := ctx.duplicate()
		c["seed"] = 1000 + i
		var r := Fulton.resolve(c)
		hit[int(r["layer"])] += 1
	_ok(absf(float(hit[1]) / float(n) - float(p["miss"])) < 0.05, "① 的频率贴合概率")
	_ok(absf(float(hit[2]) / float(n) - float(p["ruin"])) < 0.05, "② 的频率贴合概率")
	_ok(absf(float(hit[3]) / float(n) - float(p["damaged"])) < 0.05, "③ 的频率贴合概率")
	_ok(absf(float(hit[4]) / float(n) - float(p["clean"])) < 0.05, "④ 的频率贴合概率")

	# 只有 ③ 带损伤清单：① 什么都没发生，② 整台没了，④ 什么都没坏
	var bad_clean := 0
	for i in 400:
		var c2 := ctx.duplicate()
		c2["seed"] = i
		c2["modules"] = [_row(&"weapon", 100.0, 200.0, false, 100.0)]
		var r2 := Fulton.resolve(c2)
		if int(r2["layer"]) != Fulton.LAYER_DAMAGED and not (r2["damage"] as Array).is_empty():
			bad_clean += 1
	_ok(bad_clean == 0, "只有 ③ 带损收容才产出损伤清单（越界 %d 次）" % bad_clean)

	var cut := ctx.duplicate()
	cut["attached"] = false
	var r3 := Fulton.resolve(cut)
	_ok(int(r3["layer"]) == Fulton.LAYER_MISS, "窗口被打断 → 按 ① 未挂上处理")
	_ok((r3["damage"] as Array).is_empty() and float(r3["budget"]) == 0.0,
		"未挂上既不扣血也不扣预算")


# ---------------------------------------------------------------- ⑧ 损伤顺序

func _t_damage_order() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	_ok(Fulton.damage_plan([], 1.0, rng).is_empty(), "没有模块 → 空清单")
	_ok(Fulton.damage_plan([_row(&"armor", 100.0, 300.0, false, 100.0)], 0.0, rng).is_empty(),
		"预算 0 → 零损伤")

	# 总功能血 100，预算 0.6 = 60：先扣功能血 50，再扣结构血 10
	var plan := Fulton.damage_plan(
		[_row(&"armor", 100.0, 300.0, false, 50.0)], 0.6, rng)
	_ok(plan.size() == 1, "预算只够一块 → 清单一行")
	if plan.size() == 1:
		var row: Dictionary = plan[0]
		_ok(absf(float(row["hp_loss"]) - 50.0) < 1e-6, "功能血先被打光（50）")
		_ok(absf(float(row["wreck_loss"]) - 10.0) < 1e-6, "余下的才进结构血（10）")

	# 预算超过总容量：打穿就停，不会溢出成无限伤害
	var gulp := Fulton.damage_plan(
		[_row(&"armor", 100.0, 300.0, false, 100.0)], 99.0, rng)
	_ok(gulp.size() == 1, "超量预算只产出这块自己那一行")
	if gulp.size() == 1:
		var g: Dictionary = gulp[0]
		_ok(absf(float(g["hp_loss"]) - 100.0) < 1e-6
			and absf(float(g["wreck_loss"]) - 300.0) < 1e-6,
			"容量打穿即停（100 + 300，不多打）")


# ---------------------------------------------------------------- ⑨ 材质权重

## 制服一台车先拆牙齿：武器/动力/电子比装甲更容易在收容中被打坏。
## 权重读的是已有的 `material` 分类，不是新造的"模块角色"字段。
func _t_damage_weight() -> void:
	var weapon_first := 0
	var n := 300
	for i in n:
		var rng := RandomNumberGenerator.new()
		rng.seed = i
		# 两块容量相同、预算只够一块：谁先被抽中谁全吃
		var mods := [
			_row(&"weapon", 100.0, 300.0, false, 100.0),
			_row(&"armor", 100.0, 300.0, false, 100.0),
		]
		var plan := Fulton.damage_plan(mods, 1.0, rng)
		if plan.size() == 1 and int(plan[0]["index"]) == 0:
			weapon_first += 1
	var ratio := float(weapon_first) / float(n)
	# 4 : 1 → 期望 80%
	_ok(ratio > 0.70 and ratio < 0.90,
		"武器被先打的比例 ≈ 4:1 权重（实际 %.3f）" % ratio)

	var core_first := 0
	for i in n:
		var rng := RandomNumberGenerator.new()
		rng.seed = i
		var mods := [
			_row(&"machine", 100.0, 300.0, true, 100.0),
			_row(&"armor", 100.0, 300.0, false, 100.0),
		]
		var plan := Fulton.damage_plan(mods, 1.0, rng)
		if plan.size() == 1 and int(plan[0]["index"]) == 0:
			core_first += 1
	var core_ratio := float(core_first) / float(n)
	_ok(core_ratio < 0.30, "核心最难被抽中（0.2 权重，实际 %.3f）" % core_ratio)


# ---------------------------------------------------------------- ⑩ 核心保底

## 预算没超过总血一半时，核心的结构血量至少留 `CORE_WRECK_FLOOR` 那一份：
## ③ 的语义是"缺胳膊少腿"，不该把核心也打没（那是 ② 摔毁丢失的语义）。
func _t_core_guard() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	# 满结构 300、当前只剩 100：保底 60，所以最多再打掉 40
	var core := _row(&"machine", 100.0, 300.0, true, 0.0, 100.0)
	var plan := Fulton.damage_plan([core], 0.45, rng)
	var lost := 0.0
	for r in plan:
		lost += float(r["hp_loss"]) + float(r["wreck_loss"])
	_ok(absf(lost - 40.0) < 1e-6,
		"预算 %.2f < 50%%：核心结构血量保底 20%%（实际只打掉 %.2f，应 40）"
			% [0.45, lost])

	# 同样的行但预算 ≥ 50%：保底解除，可以打穿
	var rng2 := RandomNumberGenerator.new()
	rng2.seed = 3
	var plan2 := Fulton.damage_plan([_row(&"machine", 100.0, 300.0, true, 0.0)], 0.9, rng2)
	var lost2 := 0.0
	for r in plan2:
		lost2 += float(r["hp_loss"]) + float(r["wreck_loss"])
	_ok(lost2 > 40.0, "预算 ≥ 50%%：核心保底解除（打掉 %.2f）" % lost2)

	# 非核心件没有保底
	var rng3 := RandomNumberGenerator.new()
	rng3.seed = 3
	var plain := Fulton.damage_plan([_row(&"machine", 100.0, 300.0, false, 0.0)], 0.45, rng3)
	var lost3 := 0.0
	for r in plain:
		lost3 += float(r["hp_loss"]) + float(r["wreck_loss"])
	_ok(absf(lost3 - 45.0) < 1e-6, "非核心件没有保底，预算多少就打多少（%.2f）" % lost3)


# ---------------------------------------------------------------- 工装

## 造一行 `damage_plan` 的输入。`wreck_max` 是出厂结构血量，`wreck_hp` 是当前值。
func _row(material: StringName, hp_max: float, wreck_max: float, core: bool,
		hp: float, wreck_hp := -1.0) -> Dictionary:
	return {
		"material": material, "core": core,
		"hp": hp, "hp_max": hp_max,
		"wreck_hp": wreck_max if wreck_hp < 0.0 else wreck_hp, "wreck_max": wreck_max,
	}


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
