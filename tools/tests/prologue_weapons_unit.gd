extends Node

## 【测试工装 · 不属于引擎】序章武器能力定义验收（2026-12-30）。
##
## 链路：tools/add_prologue_weapons.py 把 12 条定义写进 modules.json →
## 本测试走真实加载链（ModuleDefs.has / get_module），逐条验收：
##   1) 12 条 id 全部可解析；
##   2) 能力类型落位（weapon/laser/howitzer/turret_ai）；
##   3) 关键参数在 host_rules 护栏内（ cooldown/bullet_speed/explode_* ）；
##   4) chem_turret 的 lob=true + 化学弹 grenade=true（NPC 抛射链成立）；
##   5) 弹种引用闭合（abilities 里 bullet 指向的 id 都存在）。
##
## 用法：godot --headless --path . res://tools/tests/prologue_weapons_unit.tscn

const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const ForgeRules = preload("res://game/prefabs/forge_rules.gd")

var _fails := 0
var _passes := 0

func _t(ok: bool, msg: String) -> void:
	if ok:
		_passes += 1
		print("PASS  ", msg)
	else:
		_fails += 1
		print("FAIL  ", msg)

func _ready() -> void:
	print("==== 序章武器定义验收 ====")
	var weapons := {
		&"core:abbot": &"weapon",
		&"core:lockdown": &"weapon",
		&"core:zeus": &"weapon",
		&"core:bonesaw": &"weapon",
		&"core:thunderclap": &"laser",
		&"core:faker": &"howitzer",
		&"core:carlos": &"weapon",
		&"core:chem_turret": &"turret_ai",
	}
	var shells := [&"core:abbot_shell", &"core:zeus_slug", &"core:carlos_sabot", &"core:chem_shell"]

	# ---- 1) 全部可解析 ----
	for id: StringName in weapons:
		_t(ModuleDefs.has(id), "%s 可解析" % id)
	for id: StringName in shells:
		_t(ModuleDefs.has(id), "%s 弹种可解析" % id)

	# ---- 2) 能力类型落位 ----
	for id: StringName in weapons:
		var d := ModuleDefs.get_module(id)
		if d == null or d.abilities.is_empty():
			_t(false, "%s 能力缺失" % id)
			continue
		var ab = d.abilities[0]
		var t := ModuleDefs._ability_type(ab)
		_t(t == weapons[id], "%s 能力类型 %s == %s" % [id, t, weapons[id]])

	# ---- 3) 关键参数 ----
	var abbot := ModuleDefs.get_module(&"core:abbot")
	if abbot != null and not abbot.abilities.is_empty():
		var w = abbot.abilities[0]
		_t(w.bullet_def != null and String(w.bullet_def.id).ends_with("abbot_shell"), "abbot 发射 abbot_shell")
		_t(w.cooldown >= 0.02 and w.cooldown <= 60.0, "abbot 冷却 %.2f 在护栏内" % w.cooldown)
	var carlos := ModuleDefs.get_module(&"core:carlos")
	if carlos != null and not carlos.abilities.is_empty():
		var w2 = carlos.abilities[0]
		_t(absf(w2.cooldown - 2.5) < 0.01, "carlos 栓动单发 2.5s/发（原作口径）")
	var zeus := ModuleDefs.get_module(&"core:zeus_slug")
	if zeus != null:
		# §29.10 物理判定：pierce_ratio 字段退役——穿甲压力 = m·v_n²/口径。
		# Zeus 细长杆（12×5，m≈0.094）820 速打装甲钢 62.4：P≈12600 裕度 1.55 → 判穿。
		var v: String = ImpactRules.resolve_penetration(
			zeus.mass, zeus.frontal_width(Vector2.RIGHT), 62.4,
			Vector2(820.0, 0.0), Vector2(-1.0, 0.0))
		_t(v == "pierce", "zeus_slug 物理判穿装甲钢（%s，一杆穿一列）" % v)
	var chem := ModuleDefs.get_module(&"core:chem_shell")
	if chem != null:
		_t(chem.grenade, "chem_shell grenade=true（抛射弹体）")
		_t(chem.explode_lifetime <= 2.0, "chem_shell 毒云 lifetime %.1fs ≤ host_rules 上限" % chem.explode_lifetime)
		_t(chem.explode_dps > 0.0, "chem_shell 毒云 dps %.0f > 0" % chem.explode_dps)

	# ---- 4) chem_turret 的 NPC 抛射链 ----
	var ct := ModuleDefs.get_module(&"core:chem_turret")
	if ct != null and not ct.abilities.is_empty():
		var t = ct.abilities[0]
		_t(t.lob, "chem_turret lob=true（隔墙抛射）")
		_t(t.bullet_def != null and t.bullet_def.grenade, "chem_turret 弹种是 grenade（lob 解算前提）")
		_t(t.turret_mount, "chem_turret 炮塔模式（全向索敌）")

	# ---- 5) 弹种引用闭合 ----
	for id: StringName in [&"core:abbot", &"core:lockdown", &"core:zeus", &"core:bonesaw", &"core:carlos"]:
		var d := ModuleDefs.get_module(id)
		if d == null or d.abilities.is_empty():
			continue
		var b = d.abilities[0].bullet_def
		_t(b != null, "%s 的弹种引用存在" % id)
	var fk := ModuleDefs.get_module(&"core:faker")
	if fk != null and not fk.abilities.is_empty():
		var f = fk.abilities[0]
		_t(f.bullet_def != null, "faker 高抛弹存在")
		_t(String(f.bullet_def.id) == "core:grenade",
			"faker 单弹种：退化直射也用主弹（bullet_direct 退役 2026-12-31）")

	# ---- 6) 锻造间武器能力预设链（2026-12-30 用户需求）----
	# build_entry 带预设 → 产物条目复制预设 abilities/inputs → ModuleDefs 造得出。
	var rect := PackedVector2Array([Vector2(-30, -14), Vector2(30, -14),
		Vector2(30, 14), Vector2(-30, 14)])
	var entry_w := ForgeRules.build_entry("试制炮", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"weapon", "at": Vector2.ZERO, "preset": "core:abbot"}])
	var abs_w: Array = entry_w.get("sim", {}).get("abilities", [])
	_t(not abs_w.is_empty(), "预设锻造：weapon 圆带 preset 产出了 abilities")
	if not abs_w.is_empty():
		var a0: Dictionary = abs_w[0]
		_t(String(a0.get("bullet", "")) == "core:abbot_shell",
			"预设锻造：产物发 abbot_shell（数据同源主表）")
		_t(absf(float(a0.get("cooldown", 0)) - 1.3) < 0.01,
			"预设锻造：冷却 1.3 与 Abbot 主表一致")
	var d_w = ModuleDefs._build(ModuleDefs.flatten(entry_w), "test:forged_abbot")
	_t(d_w != null and not d_w.abilities.is_empty() and d_w.abilities[0] is Abilities.Weapon,
		"预设锻造：ModuleDefs 解析产物 → Weapon 能力")
	var entry_t := ForgeRules.build_entry("试制炮塔", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"turret", "at": Vector2.ZERO, "preset": "core:chem_turret"}])
	var d_t = ModuleDefs._build(ModuleDefs.flatten(entry_t), "test:forged_chem_turret")
	_t(d_t != null and not d_t.abilities.is_empty() and d_t.abilities[0] is Abilities.TurretAI,
		"预设锻造：chem_turret 预设 → TurretAI 能力")
	if d_t != null and not d_t.abilities.is_empty():
		var tai = d_t.abilities[0]
		_t(tai.lob and tai.bullet_def != null and tai.bullet_def.grenade,
			"预设锻造：化学炮塔 lob+grenade 链成立（玩家锻造也能隔墙抛毒云）")
		_t(tai.use_radar, "预设锻造：use_radar=true（不接线也自己索敌）")
	# 无预设回落：不写 preset 时还是通用硬编码数值
	var entry_g := ForgeRules.build_entry("通用炮", rect, &"weapon",
		[{"id": "front", "angle": 0}], [{"type": &"weapon", "at": Vector2.ZERO}])
	var abs_g: Array = entry_g.get("sim", {}).get("abilities", [])
	_t(not abs_g.is_empty() and String(abs_g[0].get("bullet", "")) == "core:bullet",
		"预设锻造：无 preset 回落通用机炮（core:bullet）")

	print("==== %d 通过 / %d 失败 ====" % [_passes, _fails])
	get_tree().quit(1 if _fails > 0 else 0)
