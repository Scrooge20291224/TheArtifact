extends RefCounted

## 锻造间规则（DESIGN §24）：**纯函数，不建节点、不读场景**。
## 所以单测能直接喂多边形进来，跑的就是玩家真正会走的那一份代码。
##
## 四件事，一件一段：
##   1. 形状：只允许凸。凹角**画的时候就削掉**（§24.1），自交轮廓拒收；
##   2. 正向：保存时把多边形与端口角度一起转到模块局部 +X（§24.2）；
##   3. 功能：一个圆一个功能，整圆在内 + 圆与圆不相交（§24.3）；
##   4. 产物：一条与统一模块目录同 schema 的条目，id = `forged:<名字>`（§24.4）。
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
	&"thruster": "执行器",
	&"chassis": "抓地",
}

## §29.27 S4：能力全量清单的界面名。与 `ModuleDefs.ABILITY_TYPES` 一一对应；
## 上面七个旧功能组名优先用 FUNCTION_LABELS（保持老按钮文案不动）。
const ABILITY_LABELS := {
	&"turret_ai": "炮塔 AI",
	&"weapon": "直射炮",
	&"howitzer": "迫击炮",
	&"laser": "激光",
	&"crush": "碾压",
	&"hacker": "黑客",
	&"capture": "占领",
	&"fulton": "富尔顿回收",
	&"boarding_ai": "登舰 AI",
	&"boost": "冲刺",
	&"hover": "悬停",
	&"jam_toggle": "干扰开关",
	&"handbrake": "手刹漂移",
	&"mouse_aim": "鼠标瞄准",
	&"radar": "雷达",
	&"missile": "导弹",
	&"homing": "追踪",
	&"bullet_rocket": "火箭弹体",
	&"bullet_flight": "弹体飞行",
	&"bullet_detonate": "爆破弹体",
	&"bullet_emp": "EMP 弹体",
	&"bullet_paint": "油漆弹体",
	&"wireless": "无线电台",
	&"fuel": "燃料",
	&"sensor": "传感器",
	&"pose_report": "姿态报告",
	&"pose_servo": "姿态伺服",
	&"orbit": "环绕",
	&"shield_rail": "盾轨",
	&"hinge_arm": "铰链臂",
	&"uav_drive": "无人机驱动",
	&"command_point": "指挥点",
	&"goto": "航点",
	&"oscillate": "振荡",
	&"learning_ai": "学习 AI",
	&"chassis": "抓地",
	&"thruster": "执行器",
	&"performance_scaling": "随损性能",
}

## 落盘/面板里允许的参数翻译键（`ModuleDefs._apply_ability_params` 的同一套）。
## 它们映射到能力成员，不在 `param_meta()` 白名单里。
const TRANSLATE_KEYS: Array[String] = [
	"bullet", "bullet_def", "payload", "launched_def", "faction",
]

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
	if FUNCTION_LABELS.has(t):
		return String(FUNCTION_LABELS[t])
	return String(ABILITY_LABELS.get(t, String(t)))


## 旧功能组（炮塔/直射炮/导弹/雷达/油箱/推进器/底盘）才走预设与硬编码分支；
## 其余能力类型按注册表逐个落 `abilities[]`（§29.27 S4）。
static func is_legacy_group(t: StringName) -> bool:
	return FUNCTION_RADII.has(t)


static func is_ability_type(t: StringName) -> bool:
	return t in ModuleDefsScript.ABILITY_TYPES


static func is_function_type(t: StringName) -> bool:
	return is_legacy_group(t) or is_ability_type(t)


## 能力圆半径由参数表规模派生（参数越多，圆越大），确定性、不另抄一张表。
static func ability_radius_of(t: StringName) -> float:
	var n := ModuleDefsScript.ability_param_schema(t).size()
	return clampf(2.0 + 0.5 * sqrt(float(n)), 2.0, 6.0)


static func radius_of(t: StringName) -> float:
	if FUNCTION_RADII.has(t):
		return float(FUNCTION_RADII[t])
	if is_ability_type(t):
		return ability_radius_of(t)
	return 3.0


## 圆是不是「能力圆」（kind=ability，或类型不在旧功能组里）。
## 与七个旧功能组同名的能力（fuel/radar/weapon/...）靠 kind 区分：
## 旧组圆走预设/硬编码分支，能力圆逐个落 abilities[] 并各配各的参数。
static func is_ability_circle(f: Dictionary) -> bool:
	var t := StringName(String(f.get("type", "")))
	if String(f.get("kind", "")) == "ability":
		return is_ability_type(t)
	return is_ability_type(t) and not is_legacy_group(t)


## 圆对应的能力类型列表（配置面板与叠加提示都走这里，不手写第二张表）。
static func circle_ability_types(t: StringName, preset: String = "", kind: String = "") -> Array:
	if is_ability_type(t) and (kind == "ability" or not is_legacy_group(t)):
		return [t]
	if not is_legacy_group(t):
		return []
	if not preset.is_empty():
		var raw := ModuleDefsScript.raw_entry(StringName(preset))
		var alist = raw.get("abilities", [])
		if alist is Array:
			var out: Array = []
			for a in alist:
				if a is Dictionary:
					var at := StringName(String(a.get("type", "")))
					if not out.has(at):
						out.append(at)
			return out
	match t:
		&"turret": return [&"turret_ai"]
		&"weapon": return [&"weapon"]
		&"missile": return [&"missile"]
		&"radar": return [&"radar"]
		&"fuel": return [&"fuel"]
		&"chassis": return [&"chassis"]
		&"thruster": return [&"thruster"]
	return []


## 参数白名单校验 + 范围钳制（与 `ModuleDefs._apply_ability_params` 同一张表）。
## 落盘前先过一遍，避免伪造的键/越界值写进 forged 文件。
static func sanitize_params(t: StringName, params: Dictionary) -> Dictionary:
	var sc: Dictionary = ModuleDefsScript.ability_param_schema(t)
	var out := {}
	for k in params:
		var key := String(k)
		if key == "type":
			continue
		# 旧键迁移（2027-01-02）：燃料参数「续航秒数」→「容量（升）」，1:1 换算，
		# 旧锻造模板/存盘圆的 fuel_seconds 不丢值。
		if key == "fuel_seconds":
			key = "fuel_liters"
		if key in TRANSLATE_KEYS:
			out[key] = params[k]
			continue
		if not sc.has(key):
			continue
		var row: Dictionary = sc[key]
		var v = params[k]
		match int(row.get("type", -1)):
			TYPE_INT:
				if not (v is int or v is float):
					continue
				v = int(roundf(float(v)))
				if row.has("min"):
					v = maxi(v, int(roundf(float(row["min"]))))
				if row.has("max"):
					v = mini(v, int(roundf(float(row["max"]))))
			TYPE_FLOAT:
				if not (v is int or v is float):
					continue
				v = float(v)
				if row.has("min"):
					v = maxf(v, float(row["min"]))
				if row.has("max"):
					v = minf(v, float(row["max"]))
			TYPE_BOOL:
				if not (v is bool or v is int):
					continue
				v = bool(v)
			TYPE_STRING, TYPE_STRING_NAME:
				v = String(v)
				if row.has("enum") and row["enum"] is Array and not (v in row["enum"]):
					continue
				if int(row.get("type", -1)) == TYPE_STRING_NAME:
					v = StringName(v)
			TYPE_VECTOR2:
				# 落盘统一成 [x, y]（与 modules.json 同风格）：JSON.stringify 直接
				# 序列化 Vector2 会写成 {"x":…,"y":…}，读回还得额外兼容一层。
				if v is Vector2:
					v = [v.x, v.y]
				elif v is Dictionary and v.has("x") and v.has("y"):
					v = [float(v["x"]), float(v["y"])]
				elif v is Array and (v as Array).size() >= 2:
					v = [float(v[0]), float(v[1])]
				else:
					continue
			TYPE_ARRAY, TYPE_DICTIONARY:
				if typeof(v) != int(row["type"]):
					continue
				# JSON 往返会把 Array[StringName] 变成 Array[String]；按默认值元素类型还原
				if int(row["type"]) == TYPE_ARRAY and v is Array and row.get("default") is Array:
					var def_arr: Array = row["default"]
					if not def_arr.is_empty() and def_arr[0] is StringName:
						var sn_arr: Array = []
						for elem in v:
							sn_arr.append(StringName(String(elem)))
						v = sn_arr
		out[key] = v
	return out


## 第一个带该类型的功能圆上的自定义参数（旧功能组沿用同一口径）。
static func _fn_params(functions: Array, t: StringName) -> Dictionary:
	for f in functions:
		if f is Dictionary and StringName(String(f.get("type", ""))) == t:
			var p = f.get("params", {})
			return p if p is Dictionary else {}
	return {}


## 把圆上的自定义参数叠到该圆产出的能力字典上（预设参数作底，圆参数覆盖）。
static func _apply_circle_params(abilities: Array, params: Dictionary) -> void:
	if params.is_empty():
		return
	for a in abilities:
		if not (a is Dictionary):
			continue
		var t := StringName(String(a.get("type", "")))
		var sp := sanitize_params(t, params)
		for k in sp:
			a[k] = sp[k]


## 能力圆 → abilities[]。§29.28 起不再合并 Thruster：一条 Thruster 能力 =
## 一个执行器，同一模块放两个执行器圆就是两个执行器（履带+悬浮混装从这里来）。
static func _append_ability(abilities: Array, item: Dictionary) -> void:
	abilities.append(item)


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


## 复制预设模块的 abilities（数据同源于主表，锻造件不自带数值副本）。
## §29.15（2027-01-01）接线声明归能力类后，**inputs 不再复制**——构建时
## 从能力声明自动聚合，手写 wiring 层退役。返回 {} = 预设为空/不存在/没有
## 能力——调用方回落到通用硬编码数值。
static func _preset_copy(preset: String) -> Dictionary:
	if preset.is_empty():
		return {}
	var raw := ModuleDefsScript.raw_entry(preset)
	if raw.is_empty():
		return {}
	var abilities = raw.get("abilities", [])
	if not (abilities is Array) or (abilities as Array).is_empty():
		return {}
	return {"abilities": (abilities as Array).duplicate(true)}


## 造一条可存盘的模块定义（与统一模块目录单文件的条目同 schema）。
## `poly` / `ports` 必须是**已经归一化**的那份（`normalize_forward()` 的输出）；
## `functions` = `[{"type": &"turret", "at": Vector2}, …]`（at 只作记录，§24.3）。
## `is_core` = 核心零件开关（2026-12-30 用户需求）：勾上后条目带 `"is_core": true`，
## 与内置核心件走同一条字段化解析（`ModuleDefs._apply_field` 键名即字段名）——
## 装配间「每侧至少一核」、舰队 `create_vehicle` 从核心起步这些下游判据一行不改。
static func build_entry(name: String, poly: PackedVector2Array, material: StringName,
		ports: Array, functions: Array, symmetric_axis: StringName = &"",
		is_core := false) -> Dictionary:
	var count := {}
	var extra_abilities: Array = []
	for f in functions:
		var t := StringName(String(f.get("type", "")))
		# §29.27 S4：能力圆逐个落 abilities[]，参数经白名单校验后随圆落盘
		if f is Dictionary and is_ability_circle(f):
			var p = f.get("params", {})
			var item: Dictionary = {"type": String(t)}
			if p is Dictionary:
				item.merge(sanitize_params(t, p))
			_append_ability(extra_abilities, item)
		elif is_function_type(t):
			count[t] = int(count.get(t, 0)) + 1
	var sim: Dictionary = {}
	var draw: Dictionary = {}
	var abilities: Array = []
	var has_actuator := false  # §29.28：执行器圆落的是 abilities[]，不在平铺 thrusters

	if int(count.get(&"turret", 0)) > 0:
		# 炮塔分支：选了武器能力预设 → 整组复制预设数据（原汁原味）；
		# 没选 → 落回通用硬编码数值。接线全部自动聚合（§29.15）。
		var pc := _preset_copy(_fn_preset(functions, &"turret"))
		var turret_from := abilities.size()
		if not pc.is_empty():
			abilities += pc["abilities"]
		else:
			# 炮塔自带中控 AI：不接线也能自己打，这是"一个功能一个圆"最省事的那种。
			# **`use_radar` 必须是 true**：写 false 时 `TurretAI.tick()` 只在"外部塞了 target"
			# 时才动（那是 AI 车的 `vision_ai` 干的活），玩家车上没人塞 target，表现就是
			# "炮塔不转也不开火"（2026-12-13 修）。自己扫雷达 = 有敌人靠近就转过去打。
			# **`manual_aim` 开着**（§29.15）：TurretAI 据此声明 aim/trigger 两个输入口
			# ——玩家车上鼠标指哪打哪；AI 炮塔不落这个开关，照旧雷达自扫。
			abilities.append({
				"type": "turret_ai",
				"manual_aim": true,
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
		_apply_circle_params(abilities.slice(turret_from), _fn_params(functions, &"turret"))
		draw["barrel_len"] = 22.0
		draw["barrel_width"] = 7.0
	if int(count.get(&"weapon", 0)) > 0:
		# 直射炮分支：同炮塔——预设优先，通用数值兜底。扳机口由 Weapon
		# 能力声明自动聚合（§29.15），这里只落能力参数。
		var pcw := _preset_copy(_fn_preset(functions, &"weapon"))
		var weapon_from := abilities.size()
		if not pcw.is_empty():
			abilities += pcw["abilities"]
		else:
			abilities.append({
				"type": "weapon",
				"bullet": "core:bullet",
				"bullet_speed": 950.0,
				"cooldown": 0.22,
				"spread_deg": 1.0,
			})
		_apply_circle_params(abilities.slice(weapon_from), _fn_params(functions, &"weapon"))
		if not draw.has("barrel_len"):
			draw["barrel_len"] = 26.0
			draw["barrel_width"] = 6.0
	if int(count.get(&"missile", 0)) > 0:
		# 导弹分支（2026-12-31）：一个导弹圆 = 一枚导弹。整组复制预设的
		# abilities（数据同源主表 core:m1_missile）；没选预设时兜底落默认弹
		# （core:m1_missile_fly）。lock 口由 Missile 能力声明自动聚合。
		# 多个圆 = 多条 Missile 能力 = 解除挂载时齐射多发。
		var mp := _fn_params(functions, &"missile")
		for _i in int(count[&"missile"]):
			var pcm := _preset_copy(_fn_preset(functions, &"missile"))
			var mfrom := abilities.size()
			if not pcm.is_empty():
				abilities += pcm["abilities"]
			else:
				abilities.append({"type": "missile", "launched_def": "core:m1_missile_fly"})
			_apply_circle_params(abilities.slice(mfrom), mp)
		# 导弹挂在车上不改变整车弹道判据：它自己不是武器，不出炮管
	if int(count.get(&"radar", 0)) > 0:
		var radar_ab := {"type": "radar"}
		radar_ab.merge(sanitize_params(&"radar", _fn_params(functions, &"radar")))
		abilities.append(radar_ab)
		# 出厂接线同源 r1_radar（§29.15 后由 Radar 能力声明自动聚合）：
		# inputs aim（默认鼠标）/ muzzle（默认无）；outputs target / locked。
	if int(count.get(&"fuel", 0)) > 0:
		# 油箱是 accumulative 型能力（用户定案）：**每个燃料圆单独一条 Fuel**，
		# 参数按圆取——第 5 个圆设续航 100 只有它自己是 100，其余圆用默认 18；
		# 载具 fuel_cap 在运行时遍历（once 型）时由各条 Fuel 自行累加自己的一份
		# （param_value 的 sum 策略）。不能再折叠成一条（18×N）后被首个圆的
		# 参数整体覆盖：那正是"放好几个 100 秒油箱、总时长不变"的根因——
		# _fn_params 只认第一个圆，N 个圆永远共享一个值。
		for f in functions:
			if not (f is Dictionary) or StringName(String(f.get("type", ""))) != &"fuel":
				continue
			var fab := {"type": "fuel", "fuel_liters": 18.0}
			var p = f.get("params", {})
			if p is Dictionary and not (p as Dictionary).is_empty():
				fab.merge(sanitize_params(&"fuel", p))
			abilities.append(fab)
	if int(count.get(&"thruster", 0)) > 0:
		# 每个执行器圆 = 一条 Thruster 能力（§29.28），**参数按圆取**（逐能力圆
		# 定案）：类型/步行脉冲/规格都跟随各自的圆，不再全体共享首个圆的参数
		# （_fn_params 只认第一个圆的同一类坑）。同一模块放多个执行器圆 =
		# 多个执行器（履带+悬浮混装从这里来），各自绑定同一输入组发力，
		# 力在物理层自然求和。drive 输入由推进器通道声明自动聚合（§29.15）。
		for f in functions:
			if not (f is Dictionary) or StringName(String(f.get("type", ""))) != &"thruster":
				continue
			var p = f.get("params", {})
			var tp := sanitize_params(&"thruster", p if p is Dictionary else {})
			var act := {"type": "thruster"}
			if tp.has("specs") and tp["specs"] is Array and not (tp["specs"] as Array).is_empty():
				act["specs"] = tp["specs"]
			else:
				act["specs"] = [
					{"offset": [0.0, -6.0], "direction": [1.0, 0.0],
						"max_force": 320.0, "side": "left", "channel": "fwd"},
					{"offset": [0.0, 6.0], "direction": [1.0, 0.0],
						"max_force": 320.0, "side": "right", "channel": "fwd"},
				]
			for k in ["act_type", "period", "peak", "trough"]:
				if tp.has(k):
					act[k] = tp[k]
			abilities.append(act)
		has_actuator = true
	if int(count.get(&"chassis", 0)) > 0:
		# 抓地圆（§29.28 改版）：底盘类型退役进执行器（act_type）；
		# §29.30 统一移动阻力：平移摩擦由引擎单点公式决定（底盘系数×重量×
		# 摩擦面），本圆只管转向/支撑面手感参数（steer_gain 等）
		for k in sanitize_params(&"chassis", _fn_params(functions, &"chassis")):
			sim[k] = _fn_params(functions, &"chassis")[k]

	abilities.append_array(extra_abilities)

	if not abilities.is_empty():
		sim["abilities"] = abilities
	if has_actuator:
		# 推力全由这块模块出：残血就该掉推力，与内置底盘同一套曲线
		sim["performance_scaling"] = true
		sim["performance_curve"] = [
			{"hp": 1.0, "scale": 1.0},
			{"hp": 0.75, "scale": 0.8},
			{"hp": 0.5, "scale": 0.6},
			{"hp": 0.25, "scale": 0.35},
		]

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
	# 接线不落盘（§29.15，2027-01-01）：inputs/outputs 由能力声明与推进器通道
	# 在构建时自动聚合——锻造产物与内置件走同一条聚合路径，不再有手写 wiring 层。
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
		if f is Dictionary and is_ability_circle(f):
			rec["kind"] = "ability"
		var fp = f.get("params", {})
		if fp is Dictionary and not (fp as Dictionary).is_empty():
			rec["params"] = sanitize_params(StringName(String(f.get("type", ""))), fp)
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
