extends RefCounted

## 模块定义表（数据层）：`res://content/data/modules.json`。
##
## 一条模块 = 一块 Artifact 的完整静态描述（形状 / 材料 / 底盘 / 推进器 / 能力）。
## 这里只做"JSON → ModuleDef"，不含任何装配布局：布局是**载具**的事（见 vehicles.gd），
## 一块模块不知道自己会焊在谁身上。
##
## 三件容易混的事，在这里划清楚：
##   1. `material` 只写 id，质量/装甲/血量由材质密度推（artifact_materials.gd）；
##   2. `abilities` 用 `type` 选类型，其余键**直接是能力对象的字段名**，
##      所以加一个新玩法不需要改本文件，只要那个字段在能力类里存在；
##   3. 弹药引用的是**模块 id**（`"bullet": "shell_heavy"`），不是内置枚举——
##      mod 只要在 modules.json 里登记一个新弹种，就能被炮塔直接引用。
##
## 单条不合法只跳过那一条并报错，不牵连整份文件。

const DATA_PATH := "res://content/data/modules.json"

## 材质表只用来校验 material id；共用同一份预加载，避免两处各读一遍文件。
const ArtifactMaterialsScript = preload("res://content/prefabs/artifact_materials.gd")

## 逐字段照抄的数值属性（JSON 键名 = ModuleDef 字段名）。
const FLOAT_FIELDS := [
	&"grip", &"steer_gain", &"gravity", &"projectile_lifetime", &"min_speed",
	&"ricochet_limit_deg", &"ricochet_speed_keep", &"ricochet_damage_scale",
	&"pierce_ratio", &"pierce_speed_keep", &"emp_charge",
	&"explode_radius", &"explode_dps", &"explode_lifetime", &"explode_impulse",
	&"hp", &"hp_wreck", &"armor", &"grip_scale", &"fallback_grip", &"spin_grip",
	&"surface_grip", &"max_reverse_speed", &"visual_rotation_deg", &"fuel_seconds",
	&"wireless_range", &"mass",
]
const BOOL_FIELDS := [
	&"is_core", &"no_collision", &"ballistic", &"air_plane", &"grenade", &"emp_immune",
]
const INT_FIELDS := [&"bank_size"]

static var _db: Dictionary = {}
static var _loaded := false


static func ids() -> Array:
	_ensure()
	return _db.keys()


static func has(id: StringName) -> bool:
	_ensure()
	return _db.has(id)


static func label(id: StringName) -> String:
	_ensure()
	var e: Dictionary = _db.get(String(id), {})
	return String(e.get("label", String(id)))


## 这个模块是不是抛射体（弹种）。炮塔的弹药白名单按这条判定：
## 登记的模块只有真正写了 `ballistic` 的才能被当弹药用。
static func is_ballistic(id: StringName) -> bool:
	_ensure()
	var e: Dictionary = _db.get(String(id), {})
	return bool(e.get("ballistic", false))


## 造一个模块实例。**每次调用都新建**：载具/turret 的覆盖参数只作用在这一份上，
## 不会污染表里的原始数据（这也让"同一底盘、不同涂装"可以共存）。
## overrides 的键可以是任意 ModuleDef 字段；`turret` 是特例，见 `_apply_field`。
## faction ≥ 0 时把所有炮塔的开火归属改成它（子弹不能打自己人）。
static func get_module(id: StringName, overrides: Dictionary = {}, faction: int = -1) -> ModuleDef:
	_ensure()
	var key := String(id)
	if not _db.has(key):
		push_error("[module] 没有登记模块 id=%s（%s）" % [key, DATA_PATH])
		return null
	var d := _build(_db[key])
	for k in overrides:
		_apply_field(d, String(k), overrides[k])
	if faction >= 0:
		_apply_faction(d, faction)
	return d


## 把炮弹的开火归属改成 faction。TurretAI 默认 HOSTILE，玩家侧的炮塔必须显式改，
## 否则会在自己车上开火。
static func _apply_faction(d: ModuleDef, faction: int) -> void:
	for ab in d.abilities:
		if ab is Abilities.TurretAI:
			ab.bullet_faction = faction


# ---------------------------------------------------------------- 构建

static func _build(e: Dictionary) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = StringName(String(e.get("id", "")))
	d.polygon = _poly(e.get("poly", []))
	if e.has("material"):
		d.material = StringName(String(e["material"]))
	if e.has("color"):
		d.color = _color(e["color"])
	if e.has("chassis"):
		d.chassis = StringName(String(e["chassis"]))
	if e.has("sprite_path"):
		d.sprite_path = String(e["sprite_path"])
	if e.has("barrel"):
		var b := _vec2(e["barrel"], Vector2.ZERO)
		d.barrel_len = b.x
		d.barrel_width = b.y
	for k in FLOAT_FIELDS:
		if e.has(k):
			d.set(k, float(e[k]))
	for k in BOOL_FIELDS:
		if e.has(k):
			d.set(k, bool(e[k]))
	for k in INT_FIELDS:
		if e.has(k):
			d.set(k, int(e[k]))
	var drift = e.get("drift", null)
	if drift is Dictionary:
		d.drift_trigger = float(drift.get("trigger", 0.0))
		d.drift_restable = float(drift.get("restable", 0.0))
		d.drift_angle_trigger = float(drift.get("angle_trigger", 25.0))
		d.drift_angle_restable = float(drift.get("angle_restable", 12.0))
	var ths = e.get("thrusters", [])
	if ths is Array:
		for t in ths:
			if t is Dictionary:
				_add_thruster(d, t)
	var abil = e.get("abilities", [])
	if abil is Array:
		for a in abil:
			if not (a is Dictionary):
				continue
			var ab = _new_ability(StringName(String(a.get("type", ""))))
			if ab == null:
				continue
			_apply_ability_params(ab, a)
			d.abilities.append(ab)
	var ins = e.get("inputs", [])
	if ins is Array:
		for p in ins:
			if p is Dictionary:
				d.add_input_port(
					StringName(String(p.get("id", ""))),
					StringName(String(p.get("semantic", ""))),
					StringName(String(p.get("shape", "level"))))
	var outs = e.get("outputs", [])
	if outs is Array:
		for p in outs:
			if p is Dictionary:
				d.add_output_port(
					StringName(String(p.get("id", ""))),
					StringName(String(p.get("semantic", ""))),
					StringName(String(p.get("shape", "pulse"))))
	return d


static func _add_thruster(d: ModuleDef, t: Dictionary) -> void:
	var at := _vec2(t.get("at", []), Vector2.ZERO)
	var dir := _vec2(t.get("dir", []), Vector2.RIGHT)
	var force := float(t.get("force", 0.0))
	if force <= 0.0:
		push_error("[module] %s 的推进器 force 必须大于 0（已跳过）" % String(d.id))
		return
	var side := Types.Side.LEFT
	if String(t.get("side", "left")) == "right":
		side = Types.Side.RIGHT
	d.thrusters.append(ModuleDef.ThrusterSpec.new(
		at,
		dir,
		force,
		side,
		bool(t.get("reverse", false)),
		StringName(String(t.get("channel", ModuleDef.CH_TANK))),
		float(t.get("gimbal", 0.0)),
		Types.Scope.ASSEMBLY if String(t.get("scope", "local")) == "assembly" else Types.Scope.LOCAL
	))


## 覆盖参数：任意 ModuleDef 字段名都行；`turret` 是特例，写给炮塔的开火参数。
static func _apply_field(d: ModuleDef, key: String, v) -> void:
	match key:
		"poly":
			d.polygon = _poly(v)
		"color":
			d.color = _color(v)
		"material":
			d.material = StringName(String(v))
		"chassis":
			d.chassis = StringName(String(v))
		"barrel":
			var b := _vec2(v, Vector2.ZERO)
			d.barrel_len = b.x
			d.barrel_width = b.y
		"turret":
			if not (v is Dictionary):
				return
			for ab in d.abilities:
				if ab is Abilities.TurretAI:
					_apply_ability_params(ab, v)
		_:
			if key in d:
				d.set(key, _coerce(d.get(key), v))
			else:
				push_error("[module] %s 没有字段 %s，覆盖被忽略" % [String(d.id), key])


# ---------------------------------------------------------------- 能力

## 能力类型注册表：JSON 的 `type` 在这里落到具体的 ModuleAbility 子类。
## 加一种新能力 = 这个 match 多一行；字段不用登记，直接写 JSON 就会 set 进去。
static func _new_ability(t: StringName):
	match t:
		&"turret_ai":
			return Abilities.TurretAI.new()
		&"weapon":
			return Abilities.Weapon.new()
		&"howitzer":
			return Abilities.Howitzer.new()
		&"laser":
			return Abilities.Laser.new()
		&"crush":
			return Abilities.Crush.new()
		&"hacker":
			return Abilities.Hacker.new()
		&"capture":
			return Abilities.Capture.new()
		&"boarding_ai":
			return Abilities.BoardingAI.new()
		&"gait":
			return Abilities.Gait.new()
		&"boost":
			return Abilities.Boost.new()
		&"hover":
			return Abilities.Hover.new()
		&"handbrake":
			return Abilities.Handbrake.new()
		&"mouse_aim":
			return Abilities.MouseAim.new()
		&"radar":
			return Abilities.Radar.new()
		&"missile":
			return Abilities.Missile.new()
		&"homing":
			return Abilities.Homing.new()
		&"wireless":
			return Abilities.Wireless.new()
		&"pose_report":
			return Abilities.PoseReport.new()
		&"pose_servo":
			return Abilities.PoseServo.new()
		&"orbit":
			return Abilities.Orbit.new()
		&"shield_rail":
			return Abilities.ShieldRail.new()
		&"hinge_arm":
			return Abilities.HingeArm.new()
		&"uav_drive":
			return Abilities.UavDrive.new()
		&"command_point":
			return Abilities.CommandPoint.new()
		&"goto":
			return Abilities.Goto.new()
		&"oscillate":
			return Abilities.Oscillate.new()
	push_error("[module] 未知能力类型 type=%s（已跳过）" % String(t))
	return null


## 能力参数：`bullet` / `payload` 是模块 id（造一个新弹种实例），
## `faction` 落到 `bullet_faction`，其余按字段类型自动转（Vector2 / bool / StringName）。
static func _apply_ability_params(a, p: Dictionary) -> void:
	for k in p:
		var key := String(k)
		if key == "type":
			continue
		var v = p[k]
		if key == "bullet" or key == "bullet_def" or key == "payload":
			var mid := StringName(String(v))
			if not is_ballistic(mid):
				push_error("[module] 弹药 %s 没登记或不是抛射体（已忽略）" % String(mid))
				continue
			a.set("bullet_def", get_module(mid))
			continue
		if key == "faction":
			a.set("bullet_faction", _faction(v))
			continue
		if key in a:
			a.set(key, _coerce(a.get(key), v))
		else:
			push_error("[module] 能力参数 %s 在该能力上不存在（已忽略）" % key)


# ---------------------------------------------------------------- 取值

static func _poly(raw) -> PackedVector2Array:
	var out := PackedVector2Array()
	if not (raw is Array):
		return out
	for p in raw:
		if p is Array and p.size() >= 2:
			out.append(Vector2(float(p[0]), float(p[1])))
	return out


static func _vec2(raw, fallback: Vector2) -> Vector2:
	if raw is Array and raw.size() >= 2:
		return Vector2(float(raw[0]), float(raw[1]))
	return fallback


static func _color(raw) -> Color:
	if raw is Array and raw.size() >= 3:
		var a := 1.0
		if raw.size() >= 4:
			a = float(raw[3])
		return Color(float(raw[0]), float(raw[1]), float(raw[2]), a)
	return Color(0.62, 0.62, 0.68)


static func _faction(v) -> int:
	if v is String:
		match String(v):
			"player":
				return Types.Faction.PLAYER
			"hostile", "enemy":
				return Types.Faction.HOSTILE
			"neutral":
				return Types.Faction.NEUTRAL
		return Types.Faction.HOSTILE
	return int(v)


## 按"目标字段现在的类型"把 JSON 值转过去。JSON 只有 float/bool/array/string，
## 直接 set 会类型不匹配（Vector2 / StringName / int 字段都会报错）。
static func _coerce(current, v):
	if current is Vector2:
		return _vec2(v, current)
	if current is Color:
		return _color(v)
	if current is StringName:
		return StringName(String(v))
	if current is bool:
		return bool(v)
	if current is int:
		return int(v)
	if current is float:
		return float(v)
	return v


# ---------------------------------------------------------------- 加载与校验

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	var f := FileAccess.open(DATA_PATH, FileAccess.READ)
	if f == null:
		push_error("[module] 打不开 %s" % DATA_PATH)
		return
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	if not (parsed is Dictionary):
		push_error("[module] %s 不是合法 JSON 对象" % DATA_PATH)
		return
	var arr = parsed.get("modules", [])
	if not (arr is Array):
		push_error("[module] %s 缺 modules 数组" % DATA_PATH)
		return
	for i in arr.size():
		var e = arr[i]
		if not (e is Dictionary):
			push_error("[module] 第 %d 条不是对象，跳过" % i)
			continue
		var id := String(e.get("id", ""))
		if id.is_empty():
			push_error("[module] 第 %d 条缺 id，跳过" % i)
			continue
		if _db.has(id):
			push_error("[module] id=%s 重复，跳过后一条" % id)
			continue
		var err := _validate(e)
		if not err.is_empty():
			push_error("[module] %s 不合法：%s（已跳过）" % [id, err])
			continue
		_db[id] = e
	if _db.is_empty():
		push_error("[module] %s 里一条合法模块都没有" % DATA_PATH)


static func _validate(e: Dictionary) -> String:
	if _poly(e.get("poly", [])).size() < 3:
		return "poly 少于 3 点"
	if e.has("material") and not ArtifactMaterialsScript.has(StringName(String(e["material"]))):
		return "material=%s 没在 artifact_materials.json 里登记" % String(e["material"])
	if e.has("chassis"):
		var c := StringName(String(e["chassis"]))
		if not [ModuleDef.CHASSIS_NONE, ModuleDef.CHASSIS_WHEEL, ModuleDef.CHASSIS_TRACK,
				ModuleDef.CHASSIS_WALKER, ModuleDef.CHASSIS_HOVER].has(c):
			return "chassis=%s 不是合法底盘" % String(c)
	var abil = e.get("abilities", [])
	if abil is Array:
		for a in abil:
			if not (a is Dictionary):
				return "abilities 里有不是对象的条目"
			if String(a.get("type", "")).is_empty():
				return "abilities 里有条目缺 type"
	return ""


