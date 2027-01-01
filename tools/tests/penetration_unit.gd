extends Node2D

## 【测试工装 · 不属于引擎】穿透/跳弹物理层（§29.10，2027-01-01 阶段 7）。
##
## ricochet_*/pierce_* 弹种字段退役，结局从入射几何 × 材质硬度物理推导：
## 穿甲压力 P = m·v_n²/口径（迎风投影宽），三分支
##   P ≥ PEN_K·A → 穿透；掠射角 ≤ θ_c（sinθ_c=sqrt(BOUNCE_K·A·w/(m·v²))）→ 跳弹；
##   其余正面撞击。修饰器栈（ImpactMods）是结算的临时参数。
##
## 用法：godot --headless --path . res://tools/tests/penetration_unit.tscn

const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")

var _pass := 0
var _fail := 0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[penetration] PASS  ", msg)
	else:
		_fail += 1
		print("[penetration] FAIL  ", msg)


func _def(id: StringName) -> ModuleDef:
	return ModuleDefs.get_module(id)


func _ready() -> void:
	var right := Vector2.RIGHT
	var head_on := Vector2(-1.0, 0.0)   # 弹朝 +X 飞，迎面法线朝 -X

	# ---- 0) 常数与口径 ----
	_ok(ImpactRules.PEN_K > 0.0 and ImpactRules.BOUNCE_K > 0.0,
		"物理常数在位（PEN_K=%.0f BOUNCE_K=%.0f）" % [ImpactRules.PEN_K, ImpactRules.BOUNCE_K])
	var zeus := _def(&"core:zeus_slug")
	_ok(zeus != null and absf(zeus.frontal_width(right) - 5.0) < 0.01
		and absf(zeus.frontal_width(Vector2.UP) - 12.0) < 0.01,
		"迎风宽取绝对投影（Zeus 朝前 %.0f / 横过来 %.0f，口径即穿深）" % [
		zeus.frontal_width(right), zeus.frontal_width(Vector2.UP)])

	# ---- 1) 三分支：穿甲压力层级（820 速正对装甲钢 62.4）----
	var hull := 62.4
	var zeus_v: String = ImpactRules.resolve_penetration(
		zeus.mass, zeus.frontal_width(right), hull,
		Vector2(820.0, 0.0), head_on)
	_ok(zeus_v == "pierce", "Zeus 杆弹判穿装甲钢（P=%.0f 裕度 %.2f，%s）" % [
		zeus.mass * 820.0 * 820.0 / zeus.frontal_width(right),
		zeus.mass * 820.0 * 820.0 / zeus.frontal_width(right) / (ImpactRules.PEN_K * hull),
		zeus_v])
	var pellet := _def(&"core:shell_pellet")
	var pellet_v: String = ImpactRules.resolve_penetration(
		pellet.mass, pellet.frontal_width(right), hull,
		Vector2(600.0, 0.0), head_on)
	_ok(pellet_v == "impact",
		"轻霰弹正面打装甲钢 = 撞击（θ_c=46°，正面 90° 压不进去）")
	# 同样低速掠射 45°：θ_c 覆盖 → 弹开（轻软弹擦硬面弹飞）
	var v_g45 := Vector2(sin(deg_to_rad(45.0)), cos(deg_to_rad(45.0))).normalized() * 600.0
	var pellet_g: String = ImpactRules.resolve_penetration(
		pellet.mass, pellet.frontal_width(v_g45.normalized()), hull,
		v_g45, Vector2(-1.0, 0.0))
	_ok(pellet_g == "ricochet", "霰弹 45° 掠装甲钢弹开（%s）" % pellet_g)
	var semiauto := _def(&"core:shell_semiauto")
	var sema_v: String = ImpactRules.resolve_penetration(
		semiauto.mass, semiauto.frontal_width(right), hull,
		Vector2(820.0, 0.0), head_on)
	_ok(sema_v == "pierce", "semiauto 820 速判穿装甲钢（%s）" % sema_v)

	# ---- 2) 掠射跳弹：临界角物理涌现 ----
	# semiauto 1000 速 12° 掠射岩崖（ground 装甲 60）：θ_c=13.4° ≥ 12° → 弹开
	# （c_sight 回归锚：贴崖掠射的弹折返）
	var rock := 60.0
	var v_graze := Vector2(sin(deg_to_rad(12.0)), cos(deg_to_rad(12.0))).normalized() * 1000.0
	# 迎崖面（崖面朝 -X），掠射角 = asin(|v·n|/|v|) = 12°
	var graze_v: String = ImpactRules.resolve_penetration(
		semiauto.mass, semiauto.frontal_width(v_graze.normalized()), rock,
		v_graze, Vector2(-1.0, 0.0))
	_ok(graze_v == "ricochet", "semiauto 1000 速 12° 掠崖弹开（θ_c=%.1f°，%s）" % [
		rad_to_deg(asin(sqrt(ImpactRules.BOUNCE_K * rock
			* semiauto.frontal_width(Vector2(sin(deg_to_rad(12.0)), cos(deg_to_rad(12.0)))))
			/ (semiauto.mass * 1000.0 * 1000.0))), graze_v])
	# 同样姿态对砖墙（A=20）：θ_c 更小（软面吃弹硬面弹弹），但 12° 仍在其带内
	# → 也弹开；断言改为"硬崖的临界角必须大于软墙"（装甲进公式的方向性）
	var graze_wall: String = ImpactRules.resolve_penetration(
		semiauto.mass, semiauto.frontal_width(v_graze.normalized()), 20.0,
		v_graze, Vector2(-1.0, 0.0))
	var thc_rock: float = rad_to_deg(asin(minf(sqrt(
		ImpactRules.BOUNCE_K * rock * semiauto.frontal_width(v_graze.normalized())
		/ (semiauto.mass * 1000.0 * 1000.0)), 1.0)))
	var thc_wall: float = rad_to_deg(asin(minf(sqrt(
		ImpactRules.BOUNCE_K * 20.0 * semiauto.frontal_width(v_graze.normalized())
		/ (semiauto.mass * 1000.0 * 1000.0)), 1.0)))
	_ok(graze_v == "ricochet" and graze_wall == "ricochet"
		and thc_rock > thc_wall * 1.5,
		"12° 掠射崖/墙都弹开，且硬崖临界角显著更大（%.1f° vs %.1f°）" % [thc_rock, thc_wall])
	# bouncer 跳弹枪：500 速 20° 掠射砖墙 → 弹开（跳弹枪身份保留）
	var bouncer := _def(&"core:shell_bouncer")
	var v_b := Vector2(sin(deg_to_rad(20.0)), cos(deg_to_rad(20.0))).normalized() * 500.0
	var bounce_v: String = ImpactRules.resolve_penetration(
		bouncer.mass, bouncer.frontal_width(v_b.normalized()), 20.0,
		v_b, Vector2(-1.0, 0.0))
	_ok(bounce_v == "ricochet", "bouncer 20° 掠砖墙弹开（%s，跳弹枪身份）" % bounce_v)

	# ---- 3) 穿透速度保留：穿得越勉强掉速越多 ----
	var keep_zeus: float = ImpactRules.pierce_speed_keep_of(
		zeus.mass, zeus.frontal_width(right), hull, 820.0)
	var keep_marginal: float = ImpactRules.pierce_speed_keep_of(
		0.02, 8.0, hull, 120.0)  # 压线穿透：法向动能面密度刚好够
	_ok(keep_zeus > 0.8 and keep_zeus < 1.0,
		"Zeus 轻松穿透几乎不掉速（keep=%.2f）" % keep_zeus)
	_ok(keep_marginal <= keep_zeus and keep_marginal >= 0.5,
		"压线穿透掉速更多且不破下限（keep=%.2f ≥ 0.5）" % keep_marginal)

	# ---- 4) 修饰器栈（buff 层入口）：临时参数、结算即撤 ----
	var mods := ImpactRules.ImpactMods.new()
	# 被帽穿甲：目标装甲"转正"（armor_scale 0.5）→ 原本穿不动的变成穿得动
	var ciws := _def(&"core:ciws_bullet")
	var plain: String = ImpactRules.resolve_penetration(
		ciws.mass, ciws.frontal_width(right), hull,
		Vector2(820.0, 0.0), head_on)
	mods.armor_scale = 0.5
	var capped: String = ImpactRules.resolve_penetration(
		ciws.mass, ciws.frontal_width(right), hull,
		Vector2(820.0, 0.0), head_on, mods)
	_ok(plain == "impact" and capped == "pierce",
		"被帽转正 buff：近防弹打装甲钢 %s → 带修饰 %s" % [plain, capped])
	# 易跳弹涂装：临界角加成 → 原本撞击的变弹开
	var mods2 := ImpactRules.ImpactMods.new()
	mods2.bounce_bonus_deg = 60.0
	var soft := _def(&"core:shell_pellet")
	var paint_plain: String = ImpactRules.resolve_penetration(
		soft.mass, soft.frontal_width(right), hull,
		Vector2(600.0, 0.0), head_on)
	var paint_modded: String = ImpactRules.resolve_penetration(
		soft.mass, soft.frontal_width(right), hull,
		Vector2(600.0, 0.0), head_on, mods2)
	_ok(paint_plain == "impact" and paint_modded == "ricochet",
		"易跳弹涂装 buff：临界角上修后 %s → %s" % [paint_plain, paint_modded])

	# ---- 5) 效果载荷豁免（assembly 侧）：战斗部弹恒走引爆路径 ----
	var sim = ArenaSimScript.new()
	add_child(sim)
	var dt := 1.0 / 60.0
	# a1_flat 平地图：spawn 榴弹（带战斗部）与油漆弹，查 _has_battlehead 豁免闸
	sim.load_level(&"a1_flat")
	var grenade := _def(&"core:grenade")
	sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 400.0,
		grenade, Types.Faction.PLAYER)
	var g = sim.assemblies.back()
	var paint_b = null
	var pr = _def(&"core:paint_round")
	if pr != null:
		sim.combat.spawn_bullet(Vector2(-500.0, 100.0), Vector2.RIGHT, 500.0,
			pr, Types.Faction.PLAYER)
		paint_b = sim.assemblies.back()
	_ok(is_instance_valid(g) and g._has_battlehead(),
		"榴弹带效果载荷 → 物理判定豁免（恒引爆路径）")
	_ok(paint_b != null and is_instance_valid(paint_b) and paint_b._has_battlehead(),
		"油漆弹带效果载荷 → 同上（碰上就涂，不弹开）")
	if is_instance_valid(g):
		g.free()
	if paint_b != null and is_instance_valid(paint_b):
		paint_b.free()

	print("[penetration] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)
