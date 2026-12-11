class_name VehiclePrefabs
extends RefCounted

## 敌方载具 Prefab（模板库）。
##
## 一套 prefab = 一辆"和玩家同级别精细度"的车：
##   车体（核心）+ 左右侧裙 + 首上装甲 + 尾部引擎舱 + 炮塔底座
## 全部由**多边形模块**拼出来，材质按功能分配（装甲 / 引擎 / 武器），
## 质量 / 装甲 / 血量由材质物理模型自动推出（见 ModuleDef.apply_physical_model）。
##
## 炮塔模块**只有底座一个 Artifact**：模块本身不转、不算碰撞；
## 视觉上的炮管旋转只是 `module.turret_vis` 驱动的一条动画（`AssemblyBody._draw`），
## 子弹从模块中心朝目标点射出，射击是全向的（车头视野决定"看不看得见"）。
##
## 用法：
##   var p := VehiclePrefabs.get_prefab(&"mbt")
##   var asm := bake.spawn_component(p["specs"])
##   var ai := VisionAI.new(); ai.setup(asm, player, rects)
##   ai.add_turret(VehiclePrefabs.turret_of(asm, p["turret_index"]))
##
## specs 的阵营由 `get_prefab` 的第二个参数决定（默认 HOSTILE）。

const IDS := [&"scout", &"mbt", &"ifv", &"spg", &"aa", &"bulwark"]

const LABELS := {
	&"scout": "S-1 侦察车",
	&"mbt": "M-7 主战坦克",
	&"ifv": "I-3 步战车",
	&"spg": "H-9 自行火炮",
	&"aa": "A-5 防空车",
	&"bulwark": "B-2 突击车",
}


static func ids() -> Array:
	return IDS.duplicate()


static func label(id: StringName) -> String:
	return String(LABELS.get(id, String(id)))


## 取一套载具模板。返回：
##   specs        → 直接喂给 `bake.spawn_component`
##   hull_index   → 车体模块下标（核心，控制器挂它）
##   turret_index → 炮塔模块下标；-1 = 没有炮塔
##   ai           → VisionAI 参数：vision / stop / brake
static func get_prefab(id: StringName, faction := Types.Faction.HOSTILE) -> Dictionary:
	match id:
		&"scout":
			return _scout(faction)
		&"mbt":
			return _mbt(faction)
		&"ifv":
			return _ifv(faction)
		&"spg":
			return _spg(faction)
		&"aa":
			return _aa(faction)
		&"bulwark":
			return _bulwark(faction)
	return _mbt(faction)


## 从已烘焙的装配体里取出炮塔能力（喂给 VisionAI.add_turret）。
static func turret_of(asm, turret_index: int):
	if not is_instance_valid(asm) or turret_index < 0 or turret_index >= asm.modules.size():
		return null
	for ab in asm.modules[turret_index].def.abilities:
		if ab is Abilities.TurretAI:
			return ab
	return null


# ---------------------------------------------------------------- 六种载具

## 侦察车：小、快、轻甲，短管机炮炮塔。视野最远，负责先发现你。
static func _scout(faction: int) -> Dictionary:
	var hull := _hull(
		PackedVector2Array([
			Vector2(-30.0, -14.0), Vector2(22.0, -14.0), Vector2(30.0, -7.0),
			Vector2(30.0, 7.0), Vector2(22.0, 14.0), Vector2(-30.0, 14.0),
		]),
		Color(0.86, 0.48, 0.30))
	var turret := _turret(
		PackedVector2Array([
			Vector2(-14.0, -10.0), Vector2(12.0, -10.0), Vector2(16.0, 0.0),
			Vector2(12.0, 10.0), Vector2(-14.0, 10.0), Vector2(-16.0, 0.0),
		]),
		faction,
		{"bullet": DemoDefs.bullet(), "speed": 900.0, "interval": 0.40, "range": 560.0,
			"rate": 360.0, "barrel": Vector2(24.0, 7.0)})
	return _assemble(hull, 52.0, turret, faction,
		{"vision": 1350.0, "stop": 270.0, "brake": 150.0})


## 主战坦克：大车体、宽侧裙、长管重炮。走得慢、打得疼。
static func _mbt(faction: int) -> Dictionary:
	var hull := _hull(
		PackedVector2Array([
			Vector2(-38.0, -19.0), Vector2(26.0, -19.0), Vector2(38.0, -11.0),
			Vector2(38.0, 11.0), Vector2(26.0, 19.0), Vector2(-38.0, 19.0),
		]),
		Color(0.78, 0.28, 0.24))
	var turret := _turret(
		PackedVector2Array([
			Vector2(-20.0, -14.0), Vector2(16.0, -14.0), Vector2(22.0, 0.0),
			Vector2(16.0, 14.0), Vector2(-20.0, 14.0), Vector2(-22.0, 0.0),
		]),
		faction,
		{"bullet": DemoDefs.shell_heavy(), "speed": 820.0, "interval": 2.0, "range": 760.0,
			"rate": 150.0, "barrel": Vector2(34.0, 9.0)})
	return _assemble(hull, 68.0, turret, faction,
		{"vision": 1400.0, "stop": 390.0, "brake": 180.0})


## 步战车：中车体 + 高射速机炮，压制的来源。
static func _ifv(faction: int) -> Dictionary:
	var hull := _hull(
		PackedVector2Array([
			Vector2(-32.0, -16.0), Vector2(20.0, -16.0), Vector2(32.0, -8.0),
			Vector2(32.0, 8.0), Vector2(20.0, 16.0), Vector2(-32.0, 16.0),
		]),
		Color(0.74, 0.36, 0.42))
	var turret := _turret(
		PackedVector2Array([
			Vector2(-17.0, -12.0), Vector2(13.0, -12.0), Vector2(19.0, 0.0),
			Vector2(13.0, 12.0), Vector2(-17.0, 12.0), Vector2(-19.0, 0.0),
		]),
		faction,
		{"bullet": DemoDefs.bullet(), "speed": 1000.0, "interval": 0.42, "range": 620.0,
			"rate": 420.0, "barrel": Vector2(28.0, 7.0)})
	return _assemble(hull, 62.0, turret, faction,
		{"vision": 1380.0, "stop": 340.0, "brake": 160.0})


## 自行火炮：长车体、短粗炮塔、抛射榴弹。停在远处隔墙砸你。
static func _spg(faction: int) -> Dictionary:
	var hull := _hull(
		PackedVector2Array([
			Vector2(-41.0, -16.0), Vector2(30.0, -16.0), Vector2(41.0, -9.0),
			Vector2(41.0, 9.0), Vector2(30.0, 16.0), Vector2(-41.0, 16.0),
		]),
		Color(0.62, 0.34, 0.66))
	var turret := _turret(
		PackedVector2Array([
			Vector2(-15.0, -12.0), Vector2(13.0, -12.0), Vector2(17.0, 0.0),
			Vector2(13.0, 12.0), Vector2(-15.0, 12.0), Vector2(-17.0, 0.0),
		]),
		faction,
		{"bullet": DemoDefs.grenade(), "speed": 650.0, "interval": 3.5, "range": 900.0,
			"rate": 110.0, "lob": true, "barrel": Vector2(16.0, 12.0)})
	return _assemble(hull, 66.0, turret, faction,
		{"vision": 1500.0, "stop": 540.0, "brake": 200.0})


## 防空车：双联速射炮，炮塔转得最快——贴近了也甩得掉。
static func _aa(faction: int) -> Dictionary:
	var hull := _hull(
		PackedVector2Array([
			Vector2(-32.0, -17.0), Vector2(24.0, -17.0), Vector2(32.0, -10.0),
			Vector2(32.0, 10.0), Vector2(24.0, 17.0), Vector2(-32.0, 17.0),
		]),
		Color(0.82, 0.58, 0.24))
	var turret := _turret(
		PackedVector2Array([
			Vector2(-17.0, -12.0), Vector2(13.0, -12.0), Vector2(19.0, 0.0),
			Vector2(13.0, 12.0), Vector2(-17.0, 12.0), Vector2(-19.0, 0.0),
		]),
		faction,
		{"bullet": DemoDefs.bullet(), "speed": 1100.0, "interval": 0.16, "range": 640.0,
			"rate": 540.0, "barrel": Vector2(26.0, 8.0)})
	return _assemble(hull, 60.0, turret, faction,
		{"vision": 1360.0, "stop": 320.0, "brake": 170.0})


## 突击车：低矮楔形车体、正面厚甲、短管霰射炮。贴脸最危险。
static func _bulwark(faction: int) -> Dictionary:
	var hull := _hull(
		PackedVector2Array([
			Vector2(-36.0, -20.0), Vector2(18.0, -20.0), Vector2(36.0, -10.0),
			Vector2(36.0, 10.0), Vector2(18.0, 20.0), Vector2(-36.0, 20.0),
		]),
		Color(0.70, 0.30, 0.34))
	var turret := _turret(
		PackedVector2Array([
			Vector2(-15.0, -11.0), Vector2(13.0, -11.0), Vector2(17.0, 0.0),
			Vector2(13.0, 11.0), Vector2(-15.0, 11.0), Vector2(-17.0, 0.0),
		]),
		faction,
		{"bullet": DemoDefs.bullet(), "speed": 780.0, "interval": 1.2, "range": 430.0,
			"rate": 200.0, "spread": 5.0, "barrel": Vector2(18.0, 11.0)})
	return _assemble(hull, 72.0, turret, faction,
		{"vision": 1260.0, "stop": 230.0, "brake": 140.0})


# ---------------------------------------------------------------- 部件工厂

## 车体：物理参数照抄履带底盘（推力、抓地、差速转向一个不改），
## 只换多边形与颜色。多边形必须**关于 y = 0 对称**——履带布局的净力矩才为零。
static func _hull(poly: PackedVector2Array, color: Color) -> ModuleDef:
	var d := DemoDefs.tank_tread()
	d.id = &"veh_hull"
	d.polygon = poly
	d.material = ModuleDef.MAT_ARMOR
	d.color = color
	return d


## 炮塔底座：**只有底座**（凸多边形，引擎直接拿去做碰撞形状）。
## 炮管是纯动画（`def.barrel_len`），模块不转也不算命中；`turret_mount`
## 只推进 `module.turret_vis`，子弹从模块中心朝目标射出，射界全向。
static func _turret(
		poly: PackedVector2Array,
		faction: int,
		cfg: Dictionary) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"veh_turret"
	d.polygon = poly
	d.material = ModuleDef.MAT_WEAPON
	d.color = Color(0.42, 0.40, 0.38)
	var barrel: Vector2 = cfg.get("barrel", Vector2(24.0, 8.0))
	d.barrel_len = barrel.x
	d.barrel_width = barrel.y
	var t := Abilities.TurretAI.new()
	t.turret_mount = true
	t.turret_rate_deg = float(cfg.get("rate", 360.0))
	t.use_radar = false
	t.bullet_def = cfg.get("bullet", DemoDefs.bullet())
	t.bullet_speed = float(cfg.get("speed", 900.0))
	t.fire_interval = float(cfg.get("interval", 0.5))
	t.range_max = float(cfg.get("range", 620.0))
	t.aim_tolerance_deg = float(cfg.get("tolerance", 3.0))
	t.spread_deg = float(cfg.get("spread", 1.2))
	t.bullet_faction = faction
	t.lob = bool(cfg.get("lob", false))
	d.abilities.append(t)
	return d


## 侧裙：贴车体上下边缘，长度略短于车体，做出"履带护板"的轮廓。
static func _skirt(length: float) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"veh_skirt"
	var hl := length * 0.5
	d.polygon = PackedVector2Array([
		Vector2(-hl, 0.0), Vector2(-hl + 5.0, -4.5), Vector2(hl - 5.0, -4.5),
		Vector2(hl, 0.0), Vector2(hl - 5.0, 4.5), Vector2(-hl + 5.0, 4.5),
	])
	d.material = ModuleDef.MAT_ARMOR
	d.color = Color(0.46, 0.48, 0.52)
	return d


## 首上装甲：车头斜板。前缘窄、后缘宽，俯视图一眼能读出车头方向。
static func _glacis() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"veh_glacis"
	d.polygon = PackedVector2Array([
		Vector2(-6.0, -13.0), Vector2(4.0, -8.0), Vector2(4.0, 8.0), Vector2(-6.0, 13.0),
	])
	d.material = ModuleDef.MAT_ARMOR
	d.color = Color(0.54, 0.56, 0.60)
	return d


## 尾部引擎舱：整车唯一的发动机件，材质决定它看起来就是"动力段"。
static func _engine_deck() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"veh_engine"
	d.polygon = ModuleDef.make_rect(16.0, 22.0)
	d.material = ModuleDef.MAT_ENGINE
	d.color = Color(0.58, 0.40, 0.30)
	return d


## 拼一台完整的车：车体 → 两侧侧裙 → 首上 → 尾部引擎舱 → 炮塔。
## 所有部件贴边（≤1px）或微量重叠，`spawn_component` 的"构建即对接"会把它们连成一棵树。
static func _assemble(hull: ModuleDef, skirt_len: float, turret: ModuleDef, faction: int, ai: Dictionary) -> Dictionary:
	var specs: Array = [{"def": hull, "xform": Transform2D.IDENTITY, "faction": faction}]
	var half_h := 0.0
	var half_w := 0.0
	for p in hull.polygon:
		half_h = maxf(half_h, absf(p.y))
		half_w = maxf(half_w, absf(p.x))
	# 侧裙：中心在 y = ±(半高 + 4.5)，正好贴边
	specs.append({"def": _skirt(skirt_len), "xform": Transform2D(0.0, Vector2(0.0, -(half_h + 4.5))), "faction": faction})
	specs.append({"def": _skirt(skirt_len), "xform": Transform2D(0.0, Vector2(0.0, half_h + 4.5)), "faction": faction})
	# 首上：贴在车头，覆盖 y = ±13
	specs.append({"def": _glacis(), "xform": Transform2D(0.0, Vector2(half_w + 1.0, 0.0)), "faction": faction})
	# 引擎舱：车尾外侧，压住 1px 保证连接
	specs.append({"def": _engine_deck(), "xform": Transform2D(0.0, Vector2(-half_w - 7.0, 0.0)), "faction": faction})
	# 炮塔：压在车体上（重叠即连接），最后一块便于用下标取能力
	specs.append({"def": turret, "xform": Transform2D(0.0, Vector2(2.0, 0.0)), "faction": faction})
	return {
		"specs": specs,
		"hull_index": 0,
		"turret_index": specs.size() - 1,
		"ai": ai,
	}
