extends RefCounted

## 锻造间规则（DESIGN §24）：**纯函数，不建节点、不读场景**。
## 所以单测能直接喂多边形进来，跑的就是玩家真正会走的那一份代码。
##
## 四件事，一件一段：
##   1. 形状：只允许凸。凹角**画的时候就削掉**（§24.1），自交轮廓拒收；
##   2. 正向：保存时把多边形与端口角度一起转到模块局部 +X（§24.2）；
##   3. 功能：一个圆一个功能，整圆在内 + 圆与圆不相交（§24.3）；
##   4. 产物：一条与 `modules.json` 同 schema 的条目，id = `forged:<名字>`（§24.4）。
##
## **这里不碰文件**：写盘在 `forge_file.gd`，本文件只回答"这形状合不合法 / 这条目长什么样"。

## 面积下限已删（2026-12-31 用户定案）：导弹/小弹药件本来就该很小，
## 「看不见的碎块」的担忧由**功能圆占位**天然把关——圆有半径，形状太小
## 就放不下任何功能；不放功能的裸小片也只是块轻 debris，无害。
## 顶点合并距离：屏幕上手抖这两个点就是同一个点。
const MERGE_EPS := 2.5
## 共线判定（夹角小于这个度数 = 三点一线，中间那个点删掉）
const COLLINEAR_DEG := 3.0
## 削角最多转多少轮。凸包化每轮至少少一个点，多边形本来就有上界，这里只是防呆。
const CARVE_GUARD := 64

## 功能类型 → 占位圆半径（§24.3）。**能不能放由几何回答，不再有数值预算。**
const FUNCTION_RADII := {
	&"turret": 8.0,
	&"weapon": 4.0,
	&"missile": 6.0,
	&"radar": 4.0,
	&"fuel": 3.0,
	&"thruster": 2.0,
	&"chassis": 6.0,
}

## 界面上功能按钮的顺序（从"最占地方"到"最省地方"）
const FUNCTION_ORDER: Array = [&"turret", &"weapon", &"missile", &"chassis", &"radar", &"fuel", &"thruster"]

const FUNCTION_LABELS := {
	&"turret": "炮塔",
	&"weapon": "直射炮",
	&"missile": "导弹",
	&"radar": "雷达",
	&"fuel": "油箱",
	&"thruster": "推进器",
	&"chassis": "底盘",
}

const ArtifactMaterialsScript = preload("res://game/prefabs/artifact_materials.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")

## 锻造件的命名空间（与 `ModuleDefs.FORGED_PREFIX` 同一个字符串，那边扫目录时用）
const ID_PREFIX := "forged:"

## 武器能力预设（2026-12-30 用户需求：武器数据放到锻造界面的能力里）。
## 锻造间放「炮塔/直射炮」功能圆时可以从这份清单挑一件——产物直接**复制
## 该模块的 abilities + wiring 输入**（数据同源、随主表更新），形状/多边形
## 还是玩家自己画的。空选择 = 老行为（通用硬编码数值）。
## 清单 = 已定档的六件确认武器 + 树屋化学炮塔 + Carlos + 通用机炮。
const WEAPON_PRESETS: Array[String] = [
	"core:w1_cannon",        # 通用机炮（老默认的正式版）
	"core:abbot",            # Abbot 105mm 高爆加农炮（玩家主炮）
	"core:lockdown",         # Lockdown 15mm 电荷放射机枪（EMP）
	"core:zeus",             # Zeus 穿甲炮
	"core:bonesaw",          # Bonesaw 骨锯机枪（Arlo 双持同款）
	"core:thunderclap",      # Thunderclap 电震激光
	"core:faker",            # Faker 小臼炮（Howitzer 抛射）
	"core:carlos",           # Carlos 84mm 无后坐力炮（派对客车）
	"core:chem_turret",      # 化学迫击炮塔（树屋，TurretAI lob 毒云）
	"core:m2_missile_gun",   # 导弹炮（连发导弹测试工具，lock 接雷达拐弯）
]

## 导弹预设（2026-12-31 用户需求：锻造间出导弹圆，玩家能自己装导弹测试）。
## 放「导弹」圆 = 整组复制该模块的 abilities + wiring 输入（同源主表）。
## 一个导弹圆 = 一枚导弹：同一件模块上放几个圆就带几枚，解除挂载（G）齐射。
const MISSILE_PRESETS: Array[String] = [
	"core:m1_missile",       # 导弹（挂载）——Homing 追踪 + 落点爆炸
]


static func label_of(t: StringName) -> String:
	return String(FUNCTION_LABELS.get(t, String(t)))


static func radius_of(t: StringName) -> float:
	return float(FUNCTION_RADII.get(t, 3.0))


# ---------------------------------------------------------------- 1. 形状

## 有符号面积（鞋带公式）。符号 = 绕向，绝对值 = 面积。
static func signed_area(poly: PackedVector2Array) -> float:
	var n := poly.size()
	if n < 3:
		return 0.0
	var acc := 0.0
	for i in n:
		acc += poly[i].cross(poly[(i + 1) % n])
	return acc * 0.5


## 定稿前的整理：去重合点、去首尾重复、去共线点。
## 这三件事都要做，否则"点到起点闭合"会留下一个重合点，`solve_ports()` 会拿它当一条零长边。
static func clean(poly: PackedVector2Array) -> PackedVector2Array:
	var p := PackedVector2Array()
	for v in poly:
		if p.is_empty() or p[p.size() - 1].distance_to(v) > MERGE_EPS:
			p.append(v)
	while p.size() >= 2 and p[0].distance_to(p[p.size() - 1]) <= MERGE_EPS:
		p.remove_at(p.size() - 1)
	# 共线点会一直存在（删掉一个可能让邻居变成共线），所以反复扫到没有为止
	var changed := true
	while changed and p.size() >= 3:
		changed = false
		var out := PackedVector2Array()
		var n := p.size()
		for i in n:
			var a := p[(i + n - 1) % n]
			var b := p[i]
			var c := p[(i + 1) % n]
			var v1 := b - a
			var v2 := c - b
			if v1.length() < 1e-6 or v2.length() < 1e-6:
				changed = true
				continue
			if v1.normalized().dot(v2.normalized()) > cos(deg_to_rad(COLLINEAR_DEG)):
				changed = true
				continue
			out.append(b)
		p = out
	return p


## 绕向：+1 / -1（0 = 退化）。
static func winding(poly: PackedVector2Array) -> float:
	var a := signed_area(poly)
	if absf(a) < 1e-6:
		return 0.0
	return 1.0 if a > 0.0 else -1.0


## 第一个凹角的下标（-1 = 已经是凸的）。判据是**叉积符号与绕向相反**，
## 所以顺/逆时针画出来的轮廓都认（玩家不会关心自己是怎么绕的）。
static func reflex_index(poly: PackedVector2Array) -> int:
	var n := poly.size()
	if n < 4:
		return -1  # 三角形一定凸
	var w := winding(poly)
	if w == 0.0:
		return -1
	for i in n:
		var a := poly[(i + n - 1) % n]
		var b := poly[i]
		var c := poly[(i + 1) % n]
		if (b - a).cross(c - b) * w < -1e-6:
			return i
	return -1


## 自交的边对：`[[i, j], …]`（i/j 是边的起点下标）。空 = 简单多边形。
## 相邻边不算（它们本来就共用一个顶点）。
static func crossings(poly: PackedVector2Array) -> Array:
	var n := poly.size()
	var out: Array = []
	if n < 4:
		return out
	for i in n:
		var a1 := poly[i]
		var a2 := poly[(i + 1) % n]
		for j in range(i + 1, n):
			if j == i or j == (i + 1) % n or (j + 1) % n == i:
				continue
			var hit = Geometry2D.segment_intersects_segment(
				a1, a2, poly[j], poly[(j + 1) % n])
			if hit != null:
				out.append([i, j])
	return out


## 削角：把凹角的前后两个顶点连一条弦、删掉该顶点，循环到没有凹角。
## 这是 §24.1 的核心——**不是拒绝，是自动绷直**：玩家手一抖多画一个凹口，形状自己变凸。
static func carve(poly: PackedVector2Array) -> PackedVector2Array:
	var p := clean(poly)
	for _i in CARVE_GUARD:
		if p.size() < 4:
			break
		var r := reflex_index(p)
		if r < 0:
			break
		p = clean(_without(p, r))
	return p


static func _without(p: PackedVector2Array, skip: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in p.size():
		if i != skip:
			out.append(p[i])
	return out


## 画一笔之后的统一入口：整理 → 拒收自交 → 削角。
## 返回 `{polygon, carved, crossings, area, error}`：
##   `polygon`  = **可以直接用**的凸轮廓（削过角）；
##   `carved`   = 这一笔削掉了几个凹角（界面用来提示"已自动绷直"）；
##   `crossings`= 自交边对（非空 = 这条轮廓没法用，`error` 里是给人看的原因）；
##   `error`    = "" 表示能闭合/能锻造。
static func fix_shape(poly: PackedVector2Array) -> Dictionary:
	var p := clean(poly)
	var carved := 0
	var bad := crossings(p)
	# 先拒收自交：削角救不了自交（削它只会把形状削成别的样子）
	if bad.is_empty():
		for _i in CARVE_GUARD:
			if p.size() < 4:
				break
			var r := reflex_index(p)
			if r < 0:
				break
			p = clean(_without(p, r))
			carved += 1
			bad = crossings(p)
			if not bad.is_empty():
				break
	var a := absf(signed_area(p))
	var err := ""
	if p.size() < 3:
		err = "至少点出 3 个点"
	elif not bad.is_empty():
		err = "轮廓自交（%d 处交叉），这条线用不了" % bad.size()
	return {"polygon": p, "carved": carved, "crossings": bad, "area": a, "error": err}


# ---------------------------------------------------------------- 2. 正向

## 把形状与端口一起转到模块局部 +X（§24.2 方案 A：数据里不留方向字段）。
## `forward_deg` = 玩家指的正向（局部角度，0 = +X）。返回
## `{"polygon": PackedVector2Array, "ports": [{"id", "angle"}, …]}`。
## 引擎那一侧一行不改：它的唯一约定本来就是"局部 +X = 前进方向"。
static func normalize_forward(poly: PackedVector2Array, ports: Array,
		forward_deg: float) -> Dictionary:
	var rot := -deg_to_rad(forward_deg)
	var out := PackedVector2Array()
	for v in poly:
		out.append(v.rotated(rot))
	var ps: Array = []
	for p in ports:
		ps.append({
			"id": String(p.get("id", "")),
			"angle": snappedf(fposmod(float(p.get("angle", 0.0)) - forward_deg, 360.0), 0.01),
		})
	return {"polygon": out, "ports": ps}


## 端口角度 → 轮廓上的位置。**复用 `ModuleDef.ray_hit()`**：端口位置在引擎里就是
## "质心射线与边界的最近交点"，界面要是自己再写一遍，迟早与进场后的实际位置对不上。
static func port_pos(poly: PackedVector2Array, angle_deg: float) -> Vector2:
	var d := ModuleDef.new()
	d.polygon = poly
	var dir := Vector2(cos(deg_to_rad(angle_deg)), sin(deg_to_rad(angle_deg)))
	var hit := d.ray_hit(d.polygon_centroid(), dir)
	return hit.get("pos", Vector2.ZERO)


## 面积质心（复用 `ModuleDef` 那一份，界面与引擎算出来的必须是同一个点）。
static func centroid(poly: PackedVector2Array) -> Vector2:
	var d := ModuleDef.new()
	d.polygon = poly
	return d.polygon_centroid()


# ---------------------------------------------------------------- 3. 功能圆
## 整圆在多边形内：圆心在里面，且圆心到每条边（线段）的距离都 ≥ 半径。
## 凸多边形下等价于"圆的内切"，用线段距离而不是直线距离是为了斜边/钝角处也不误判。
static func circle_inside(poly: PackedVector2Array, center: Vector2, radius: float) -> bool:
	var n := poly.size()
	if n < 3:
		return false
	if not Geometry2D.is_point_in_polygon(center, poly):
		return false
	for i in n:
		var near := Geometry2D.get_closest_point_to_segment(center, poly[i], poly[(i + 1) % n])
		if center.distance_to(near) < radius - 0.001:
			return false
	return true


## 这个圆能不能落在这儿：整圆在内，且与已放的圆**不相交**（圆心距 ≥ r + r'）。
## `placed` = `[{"at": Vector2, "radius": float}, …]`（也可以用 `type`，半径由此表推）。
static func circle_fits(poly: PackedVector2Array, placed: Array, center: Vector2,
		radius: float) -> bool:
	if not circle_inside(poly, center, radius):
		return false
	for it in placed:
		var other: Vector2 = it.get("at", Vector2.ZERO)
		var r := float(it.get("radius", radius_of(StringName(String(it.get("type", ""))))))
		if center.distance_to(other) < radius + r - 0.001:
			return false
	return true


# ---------------------------------------------------------------- 4. 产物条目

## 功能圆里记的武器能力预设：同类型第一个圆的 preset（"" = 用通用数值）。
static func _fn_preset(functions: Array, t: StringName) -> String:
	for f in functions:
		if f is Dictionary and StringName(String(f.get("type", ""))) == t:
			return String(f.get("preset", ""))
	return ""


## 复制预设模块的 abilities + wiring 输入（数据同源于主表，锻造件不自带数值副本）。
## 返回 {} = 预设为空/不存在/没有能力——调用方回落到通用硬编码数值。
static func _preset_copy(preset: String) -> Dictionary:
	if preset.is_empty():
		return {}
	var raw := ModuleDefsScript.raw_entry(preset)
	if raw.is_empty():
		return {}
	var abilities = raw.get("abilities", [])
	if not (abilities is Array) or (abilities as Array).is_empty():
		return {}
	var inputs = raw.get("inputs", [])
	return {
		"abilities": (abilities as Array).duplicate(true),
		"inputs": ((inputs as Array).duplicate(true) if inputs is Array else []),
	}


## 造一条可存盘的模块定义（与 `modules.json` 的条目同 schema）。
## `poly` / `ports` 必须是**已经归一化**的那份（`normalize_forward()` 的输出）；
## `functions` = `[{"type": &"turret", "at": Vector2}, …]`（at 只作记录，§24.3）。
## `is_core` = 核心零件开关（2026-12-30 用户需求）：勾上后条目带 `"is_core": true`，
## 与内置核心件走同一条字段化解析（`ModuleDefs._apply_field` 键名即字段名）——
## 装配间「每侧至少一核」、舰队 `create_vehicle` 从核心起步这些下游判据一行不改。
static func build_entry(name: String, poly: PackedVector2Array, material: StringName,
		ports: Array, functions: Array, symmetric_axis: StringName = &"",
		is_core := false) -> Dictionary:
	var count := {}
	for f in functions:
		var t := StringName(String(f.get("type", "")))
		if FUNCTION_RADII.has(t):
			count[t] = int(count.get(t, 0)) + 1
	var sim: Dictionary = {}
	var draw: Dictionary = {}
	var wiring: Dictionary = {}
	var abilities: Array = []
	var thrusters: Array = []
	var inputs: Array = []
	# 雷达圆带出的标准输出口（target/locked），落 wiring.outputs 时并进去
	var radar_outputs: Array = []

	if int(count.get(&"turret", 0)) > 0:
		# 炮塔分支：选了武器能力预设 → 整组复制预设数据（原汁原味）；
		# 没选 → 落回通用硬编码数值。
		var pc := _preset_copy(_fn_preset(functions, &"turret"))
		if not pc.is_empty():
			abilities += pc["abilities"]
			for inp in pc["inputs"]:
				inputs.append(inp)
		else:
			# 炮塔自带中控 AI：不接线也能自己打，这是"一个功能一个圆"最省事的那种。
			# **`use_radar` 必须是 true**：写 false 时 `TurretAI.tick()` 只在"外部塞了 target"
			# 时才动（那是 AI 车的 `vision_ai` 干的活），玩家车上没人塞 target，表现就是
			# "炮塔不转也不开火"（2026-12-13 修）。自己扫雷达 = 有敌人靠近就转过去打。
			# `scan_radius` 跟 `range_max` 对齐：看得见的距离就是打得着的距离，不会"看着不打"。
			abilities.append({
				"type": "turret_ai",
				"turret_mount": true,
				"turret_rate_deg": 360.0,
				"use_radar": true,
				"scan_radius": 620.0,
				"scan_interval": 0.35,
				"bullet": "core:bullet",
				"bullet_speed": 900.0,
				"fire_interval": 0.5,
				"range_max": 620.0,
				"aim_tolerance_deg": 3.0,
				"spread_deg": 1.2,
			})
			# 两条线分开：**瞄**走 `aim_point`（默认来源 = 玩家 hub 的鼠标世界坐标，
			# 所以玩家车上是"鼠标指哪打哪"；AI 车拿不到鼠标，自动落到雷达），
			# **打**走 `fire`（和直射炮同一条扳机语义）。不接线时两条都按默认来源走，
			# 所以玩家装上去就能用；以后要改成雷达接管，只改接线，不改这条数据。
			inputs.append({"id": "aim", "semantic": "aim_point"})
			inputs.append({"id": "trigger", "semantic": "fire"})
		draw["barrel_len"] = 22.0
		draw["barrel_width"] = 7.0
	if int(count.get(&"weapon", 0)) > 0:
		# 直射炮分支：同炮塔——预设优先，通用数值兜底。
		var pcw := _preset_copy(_fn_preset(functions, &"weapon"))
		if not pcw.is_empty():
			abilities += pcw["abilities"]
			for inp in pcw["inputs"]:
				inputs.append(inp)
		else:
			# 直射炮：扳机口按语义默认接 `player.fire`，所以装上去就能开火
			abilities.append({
				"type": "weapon",
				"bullet": "core:bullet",
				"bullet_speed": 950.0,
				"cooldown": 0.22,
				"spread_deg": 1.0,
			})
			inputs.append({"id": "trigger", "semantic": "fire"})
		if not draw.has("barrel_len"):
			draw["barrel_len"] = 26.0
			draw["barrel_width"] = 6.0
	if int(count.get(&"missile", 0)) > 0:
		# 导弹分支（2026-12-31）：一个导弹圆 = 一枚导弹。整组复制预设的
		# abilities + lock 输入（数据同源主表 core:m1_missile）；没选预设时
		# 兜底落默认弹（core:m1_missile_fly）。多个圆 = 多条 Missile 能力 =
		# 解除挂载时齐射多发（发射路径按能力逐发出弹，见 arena_view）。
		for _i in int(count[&"missile"]):
			var pcm := _preset_copy(_fn_preset(functions, &"missile"))
			if not pcm.is_empty():
				abilities += pcm["abilities"]
				if _i == 0:
					for inp in pcm["inputs"]:
						inputs.append(inp)
			else:
				abilities.append({"type": "missile", "launched_def": "core:m1_missile_fly"})
				if _i == 0:
					inputs.append({"id": "lock", "semantic": "aim_point",
						"shape": "point", "default": "none"})
		# 导弹挂在车上不改变整车弹道判据：它自己不是武器，不出炮管
	if int(count.get(&"radar", 0)) > 0:
		abilities.append({"type": "radar"})
		# 出厂接线同源 r1_radar（2026-12-31 用户实测踩坑）：光有雷达能力没有
		# target 输出口，导弹的 lock 在信号面板里就没源可接——雷达成了摆设。
		# inputs aim（默认鼠标）/ muzzle（默认无）；outputs target / locked
		# 与主表 core:r1_radar 的 wiring 逐字段一致（数据同源，主表改了跟着走）。
		inputs.append_array([
			{"id": "aim", "semantic": "aim_point", "shape": "point"},
			{"id": "muzzle", "semantic": "muzzle_speed", "shape": "point",
				"default": "none"},
		])
		var rw := ModuleDefsScript.raw_entry("core:r1_radar")
		radar_outputs = ((rw.get("wiring", {}).get("outputs", []).duplicate(true))
			if not rw.is_empty() else [])
		if radar_outputs.is_empty():
			radar_outputs = [
				{"id": "target", "semantic": "aim_point", "shape": "point"},
				{"id": "locked", "semantic": "fire", "shape": "level"},
			]
	if int(count.get(&"fuel", 0)) > 0:
		# 油箱不是能力，是这块模块自己的存量（满出力可持续秒数）
		sim["fuel_seconds"] = 18.0 * float(count[&"fuel"])
	if int(count.get(&"thruster", 0)) > 0:
		# 每个推进器功能 = 一对左右喷口，走 `fwd` 线性通道：成对同开、不受差速干扰，
		# 这是最"不用调"的一种（玩家只画了形状，没给舷别和角度）
		for _i in int(count[&"thruster"]):
			thrusters.append({"offset": [0.0, -6.0], "direction": [1.0, 0.0],
				"max_force": 320.0, "side": "left", "channel": "fwd"})
			thrusters.append({"offset": [0.0, 6.0], "direction": [1.0, 0.0],
				"max_force": 320.0, "side": "right", "channel": "fwd"})
	if int(count.get(&"chassis", 0)) > 0:
		# 底盘决定"怎么过矮障碍"，抓地值给一个中等偏上的数（数值一本在这里）
		sim["chassis"] = "track"
		sim["grip"] = 500.0

	if not abilities.is_empty():
		sim["abilities"] = abilities
	if not thrusters.is_empty():
		sim["thrusters"] = thrusters
		# 推力全由这块模块出：残血就该掉推力，与内置底盘同一套曲线
		sim["performance_scaling"] = true
		sim["performance_curve"] = [
			{"hp": 1.0, "scale": 1.0},
			{"hp": 0.75, "scale": 0.8},
			{"hp": 0.5, "scale": 0.6},
			{"hp": 0.25, "scale": 0.35},
		]
		inputs.append({"id": "drive", "semantic": "throttle"})
	if not inputs.is_empty():
		wiring["inputs"] = inputs
	if not wiring.is_empty() or not abilities.is_empty():
		var outs: Array = [
			{"id": "damaged", "semantic": "damaged"},
			{"id": "destroyed", "semantic": "destroyed"},
		]
		outs.append_array(radar_outputs)
		wiring["outputs"] = outs

	# 安装端口兜底（2026-12-31 用户实测踩坑「导弹炮连接口都没有，我怎么装」）：
	# 装配间托盘跳过无端口的件（弹药/雷达口径），玩家漏放端口 = 锻出来的件
	# 装不上车、托盘里根本不出现。显式放的端口优先；自动补的端口朝后
	# （相对正向 180°），想要别的位置/数量在锻造间自己放。
	if (ports as Array).is_empty():
		ports = [{"id": "p1", "angle": 180.0}]

	var entry := {
		"id": ID_PREFIX + name,
		"label": name,
		"comment": "锻造间产物（DESIGN §24）：形状/功能/端口由玩家定，正向已归一化到模块局部 +X。",
		"material": String(material),
		"draw": draw,
		"mount": {"ports": ports},
	}
	entry["draw"]["polygon"] = _poly_json(poly)
	entry["draw"]["color"] = _color_json(ArtifactMaterialsScript.color(material))
	if not sim.is_empty():
		entry["sim"] = sim
	if not wiring.is_empty():
		entry["wiring"] = wiring
	# 功能圆的位置只作记录（§24.3：运行时一律按模块中心 + 正向工作）；
	# 预设 id 一起落盘（2026-12-31「重新编辑」）：没有它，改一件预设件再锻
	# 就会退化成通用数值。
	var ats: Array = []
	for f in functions:
		var at: Vector2 = f.get("at", Vector2.ZERO)
		var rec := {"type": String(f.get("type", "")),
			"at": [snappedf(at.x, 0.01), snappedf(at.y, 0.01)]}
		var ps := String(f.get("preset", ""))
		if not ps.is_empty():
			rec["preset"] = ps
		ats.append(rec)
	entry["forge"] = {"functions": ats, "unit": "radius"}
	# 轴对称件（45 卡）：落盘记轴，装配台 H 镜像据此不改变自身
	if not String(symmetric_axis).is_empty():
		entry["symmetric_axis"] = String(symmetric_axis)
	# 核心零件：与内置核心件同一个布尔位，缺省不写键（条目保持干净）
	if is_core:
		entry["is_core"] = true
	return entry


static func _poly_json(poly: PackedVector2Array) -> Array:
	var out: Array = []
	for v in poly:
		out.append([snappedf(v.x, 0.01), snappedf(v.y, 0.01)])
	return out


static func _color_json(c: Color) -> Array:
	return [snappedf(c.r, 0.001), snappedf(c.g, 0.001), snappedf(c.b, 0.001)]
