extends RefCounted

## 模块定义表（数据层）：`game/data/modules/` 统一目录，一文件一条（2027-01-01）。
##
## 一条模块 = 一块 Artifact 的完整静态描述（形状 / 材料 / 底盘 / 推进器 / 能力）。
##
## **JSON 的键就是 ModuleDef 的字段名**，这是本文件唯一的约定：
##   引擎拿字符串去模块里找字段，**有就写进去，没有就什么也不做**。
##   所以这里没有字段白名单——ModuleDef 加一个字段，JSON 立刻能写，不用回来登记。
##
## 字段按用途分三段写（`draw` / `sim` / `wiring`），加载时合并成同一份扁平表：
##   draw   → 形状、涂装、炮管长度（客户端只要这一段就能画）
##   sim    → 质量/抓地/底盘/推进器/能力（只有跑逻辑的一端需要）
##   wiring → inputs / outputs 信号口
## `id` / `label` / `material` / `base` 留在顶层：material 同时决定"多沉"和"基色"。
##
## `base` 是"以另一条模块为底，本条目只写差异"（同一条可以套多层）。
##
## 只有四类键必须特判，因为它们要造对象或调方法，不是"往字段里塞值"：
##   thrusters      → 逐条造 ThrusterSpec（每条同样按字段名填）
##   abilities      → 按 type 选出能力类，其余键按能力字段名填
##   inputs/outputs → add_input_port / add_output_port
##   ability        → 只改已有能力的一段参数（可选 type 选改哪一种，默认炮塔）
##
## 三件容易混的事，也在这里划清楚：
##   1. `material` 只写 id，质量/装甲/血量由材质密度推（artifact_materials.gd）；
##   2. 弹药引用的是**模块 id**（`"bullet": "core:shell_heavy"`），不是内置枚举——
##      mod 在 modules.json 里登记一个新弹种，炮塔就能直接引用；
##   3. `id` / `label` 是身份与显示名，不是字段。内置内容一律带 `core:` 前缀，
##      mod 内容用 `<mod_id>:<name>`，命名空间不同就不会撞 id。
##
## 单条不合法只跳过那一条并报错，不牵连整份文件。

## 统一模块目录（2027-01-01 用户定案）：**所有模块一个路径、一文件一条**，
## 不再区分只读主表与玩家自定义——出厂件（`core:` id 写在条目里）和玩家锻造件
## （`forged:<名字>`）在同一目录里同一套加载/校验/编辑/删除。
const MODULES_DIR := "data/modules"
## 旧版玩家件目录（迁移前）：一次性把里面的文件拷进统一目录，旧文件不再被扫。
const LEGACY_FORGED_DIR := "data/forged"
## 锻造件的命名空间前缀（出厂件是 `core:`）
const FORGED_PREFIX := "forged:"

## 材质表只用来校验 material id；共用同一份预加载，避免两处各读一遍文件。
const ArtifactMaterialsScript = preload("res://game/prefabs/artifact_materials.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentCache = preload("res://engine/net/content/content_cache.gd")

static var _db: Dictionary = {}
static var _loaded := false


static func ids() -> Array:
	_ensure()
	return _db.keys()


## 命名空间：内置内容一律 `core:` 前缀，mod 用 `<mod_id>:`。
## 已经带命名空间的 id 原样返回——所以调用点写不写前缀都能查到同一条，
## 只有跨端传的 id（快照 def id）一定带前缀。
static func qualify(id: StringName) -> StringName:
	var s := String(id)
	if s.is_empty() or s.contains(":"):
		return id
	return StringName("core:" + s)


static func has(id: StringName) -> bool:
	_ensure()
	return _db.has(String(qualify(id)))


static func label(id: StringName) -> String:
	_ensure()
	var e: Dictionary = _db.get(String(qualify(id)), {})
	return String(e.get("label", String(id)))


## 摊平后的原始条目（锻造间「武器能力」预设用它复制 abilities/inputs）。
## 返回的是**内部字典的引用**：只读，要改先 duplicate(true)。
## 不存在/未加载 = 空字典。
static func raw_entry(id: StringName) -> Dictionary:
	_ensure()
	return _db.get(String(qualify(id)), {})


## 这个模块是不是抛射体（弹种）。炮塔的弹药白名单按这条判定：
## 登记的模块只有真正写了 `ballistic` 的才能被当弹药用。
static func is_ballistic(id: StringName) -> bool:
	_ensure()
	var e: Dictionary = _db.get(String(qualify(id)), {})
	return bool(e.get("ballistic", false))


## 造一个模块实例。**每次调用都新建**：载具/炮塔的覆盖参数只作用在这一份上，
## 不会污染表里的原始数据（这也让"同一底盘、不同涂装"可以共存）。
## overrides 的键和 JSON 一样是字段名，规则也一样：有就写，没有就跳过。
## faction ≥ 0 时把所有炮塔的开火归属改成它（子弹不能打自己人）。
## mirror 返回**镜像派生件**：就地翻面，不落盘、不登记、不进内容清单（DESIGN §23.8）。
## 两侧各自从同一份 JSON 派生，结果必然一致。三种写法都收：
##   false / ""  = 不翻；true / "y" = 左右翻；"x" = 上下翻（挂到车底用这个）。
static func get_module(id: StringName, overrides: Dictionary = {}, faction: int = -1,
		mirror: Variant = false) -> ModuleDef:
	_ensure()
	var key := String(qualify(id))
	if not _db.has(key):
		push_error("[module] 没有登记模块 id=%s（%s）" % [key, MODULES_DIR])
		return null
	var d := _build(_db[key], key)
	if d == null:
		return null
	for k in overrides:
		_apply_field(d, String(k), overrides[k])
	if faction >= 0:
		_apply_faction(d, faction)
	# 接线自动聚合（§29.15，2027-01-01）：能力声明 + 推进器通道 + 面板口，
	# 放在 overrides 之后——覆盖参数可能换弹种/加能力，声明随最终状态走。
	_auto_wire(d)
	# 端口位置依赖**最终**多边形（overrides 可能换壳），所以放在最后解；
	# 镜像则必须在解之后，因为它自己会改多边形与端口角度。
	var perr := d.solve_ports()
	if not perr.is_empty():
		push_error("[module] %s" % perr)
	var axis := mirror_axis_of(mirror)
	# 轴对称件按 H 镜像不改变自身（45 卡）：镜像它得到的是它自己，
	# 派生一次反而会白白翻掉推进器方向/舷别。直接返回原定义。
	if not String(d.symmetric_axis).is_empty():
		return d
	if not String(axis).is_empty():
		d.mirror_in_place(axis)
	return d


## 镜像件吸附时该翻哪个轴（§23.8）：两个轴里选"贴上去之后自身旋转最小"的那个，
## 也就是让模块的 +X 尽量与车体前进方向一致——**炮管朝后就是这里选错了轴**。
##
## 为什么不给玩家两个键让他自己记：正确答案由**插座法线 + 自身端口角度**共同决定，
## 同一个件挂车顶和挂车底答案正好相反。让人记这个等于让人记住旋转矩阵。
## "" = 这个 id 或端口不存在（调用方原样不动）。
static func upright_axis(id: StringName, port_id: StringName, socket_normal: Vector2) -> StringName:
	var best := &""
	var best_deg := INF
	for axis in [&"y", &"x"]:
		var d := get_module(id, {}, -1, axis)
		var p = d.port(port_id) if d != null else null
		if p == null:
			continue
		# 与 `ModuleDef.mated_xform` 同一个公式：端口法线转到与插座法线相反所需的角
		var deg := absf(wrapf(rad_to_deg((-socket_normal).angle() - p.normal.angle()), -180.0, 180.0))
		if deg < best_deg:
			best_deg = deg
			best = axis
	return best


## 镜像参数的三种写法 → 轴。`true` 沿用老语义 = 左右翻（`"y"`），老数据不用改。
static func mirror_axis_of(v) -> StringName:
	if v is bool:
		return &"y" if v else &""
	if v is String or v is StringName:
		var s := String(v).strip_edges()
		if s == "x" or s == "X" or s == "上下":
			return &"x"
		if s == "y" or s == "Y" or s == "true" or s == "左右":
			return &"y"
	return &""


## 把炮弹的开火归属改成 faction。TurretAI 默认 HOSTILE，玩家侧的炮塔必须显式改，
## 否则会在自己车上开火。
static func _apply_faction(d: ModuleDef, faction: int) -> void:
	for ab in d.abilities:
		if ab is Abilities.TurretAI:
			ab.bullet_faction = faction


# ---------------------------------------------------------------- 构建

static func _build(e: Dictionary, id: String) -> ModuleDef:
	var d: ModuleDef
	if e.has("base"):
		# 继承：先造出底座那一条，再把本条目写的差异盖上去。
		d = get_module(StringName(String(e["base"])))
		if d == null:
			push_error("[module] %s 的 base=%s 造不出来（已跳过）" % [id, String(e["base"])])
			return null
	else:
		d = ModuleDef.new()
	d.id = StringName(id)
	# 能力先装（§29.27 S3）：底盘/漂移/推进器参数已归能力对象，ModuleDef 上的
	# 同名字段是代理；先有能力，后面的顶层字段（含 overrides）才能落到同一个能力上，
	# 而不是先建一个能力再被 unique 去重丢掉参数。
	if e.has("abilities"):
		_apply_field(d, "abilities", e["abilities"])
	for k in e:
		var key := String(k)
		if key == "id" or key == "base" or key == "abilities":
			continue
		_apply_field(d, key, e[k])
	# 接线自动聚合（§29.15）：直调 _build 的路径（测试/局部解析）也要聚合；
	# get_module 在 overrides 之后会再跑一次（幂等，同 id 去重）。
	_auto_wire(d)
	return d


## 一个 JSON 键 → 一个字段。不认识的键什么都不做（字段化：键名即字段名）。
static func _apply_field(d: ModuleDef, key: String, v) -> void:
	match key:
		"thrusters":
			_add_thrusters(d, v)
		"chassis":
			pass  # 已退役（§29.28）：flatten 迁移后不应再出现，兜底忽略防报错
		"abilities":
			_add_abilities(d, v)
		"inputs":
			_add_ports(d, v, true)
		"outputs":
			_add_ports(d, v, false)
		"ability":
			_patch_ability(d, v)
		"mount":
			_add_mount(d, v)
		_:
			if key in d:
				d.set(key, _coerce(d.get(key), v))


## 推进器：每条都是「ThrusterSpec 的字段名 → 值」，不另设 at/dir/force 这类缩写。
## 两个字符串枚举仍然要翻译：side（left/right）、scope（local/assembly）。
static func _add_thrusters(d: ModuleDef, v) -> void:
	if not (v is Array):
		return
	for raw in v:
		var t = _make_thruster_spec(raw, String(d.id))
		if t != null:
			d.ensure_thruster_ability().specs.append(t)


## 单条推进器规格构造（sim.thrusters 与能力圆 thruster.specs 共用同一条路径）。
static func _make_thruster_spec(raw, owner_id: String = ""):
	if not (raw is Dictionary):
		return null
	var t := ModuleDef.ThrusterSpec.new()
	for k in raw:
		var key := String(k)
		match key:
			"side":
				t.side = Types.Side.RIGHT if String(raw[k]) == "right" else Types.Side.LEFT
			"scope":
				t.scope = Types.Scope.ASSEMBLY if String(raw[k]) == "assembly" else Types.Scope.LOCAL
			_:
				if key in t:
					t.set(key, _coerce(t.get(key), raw[k]))
	# 方向在构造时被归一化，走 set 就绕过了那一步，这里补回来。
	t.direction = t.direction.normalized()
	if t.max_force <= 0.0:
		push_error("[module] %s 的推进器 max_force 必须大于 0（已跳过）" % owner_id)
		return null
	return t


static func _add_abilities(d: ModuleDef, v) -> void:
	if not (v is Array):
		return
	for raw in v:
		if not (raw is Dictionary):
			continue
		var ab = _new_ability(StringName(String(raw.get("type", ""))))
		if ab == null:
			continue
		# 唯一型去重（§29.14）：同一块模块上第二个同类型 unique 能力是多余的，
		# 丢弃并提示。块级（per-module）不是车级——两块模块各挂一个手刹照常并存。
		# 判同型用脚本引用而不是 _ability_type 名字表（后者只登记了少数常用型）。
		if ab.stacking() == &"unique":
			var dup := false
			for had in d.abilities:
				if had.get_script() == ab.get_script():
					dup = true
					break
			if dup:
				push_warning("[module] %s 的 unique 能力重复，多余实例已丢弃"
					% String(d.id))
				continue
		_apply_ability_params(ab, raw)
		d.abilities.append(ab)


## 信号口：id / semantic / shape / default 四个键是口自己的构造参数，不是模块字段。
## default 是"没接线时的默认来源"，空 = 按语义推导成 player.<semantic>。
static func _add_ports(d: ModuleDef, v, is_input: bool) -> void:
	if not (v is Array):
		return
	for raw in v:
		if not (raw is Dictionary):
			continue
		var pid := StringName(String(raw.get("id", "")))
		var sem := StringName(String(raw.get("semantic", "")))
		var shape := StringName(String(raw.get("shape", "level" if is_input else "pulse")))
		if is_input:
			d.add_input_port(pid, sem, shape, StringName(String(raw.get("default", ""))))
		else:
			d.add_output_port(pid, sem, shape)


# ---------------------------------------------------------------- 接线自动聚合（§29.15，2027-01-01）
#
# 模块级手写 inputs/outputs 数组退役：端口从**能力类声明 + 推进器通道 + 面板口**
# 三处聚合。手写 wiring（JSON inputs/outputs）仍被接受——同 id 的口显式声明
# 优先，这里只补缺；端口 id 冲突时自动侧让位，数据作者的意图不被覆盖。

## 构建收尾：把能力声明与推进器通道聚合进 ModuleDef 的信号口。
static func _auto_wire(d: ModuleDef) -> void:
	# ⓪ 执行器内建通道补齐（§29.28 补丁）：先补规格再聚合，否则步行/履带件
	# 只有 fwd 通道 → 聚合不出 steer/strafe 口 → 转不了向、平移不了。
	_augment_actuators(d)
	var want_in: Array = []
	var want_out: Array = []
	# ① 推进器通道 → 油门/转向/平移输入（id 沿用数据层习惯名 drive/turn）。
	# 推进器不是能力类，它的通道就是它消费的输入语义——声明住在通道常量上。
	# 注意 tank（差速坦克）通道**同时**消费油门与转向：左右舷喷口按转向轴
	# 差速出力（_apply_thrust 的 TANK 分支），漏掉 turn 出厂接线就没地方落。
	var ch := {}
	# §29.28：一条 Thruster 能力 = 一个执行器，通道要跨**所有**执行器聚合
	for ab in d.abilities:
		if ab is Abilities.Thruster:
			for t in ab.specs:
				ch[t.channel] = true
	if ch.has(ModuleDef.CH_TANK) or ch.has(ModuleDef.CH_FORWARD) \
			or ch.has(ModuleDef.CH_TVC) or ch.has(ModuleDef.CH_TVC_REV):
		want_in.append({"id": "drive", "semantic": "throttle"})
	if ch.has(ModuleDef.CH_TANK) or ch.has(ModuleDef.CH_TURN):
		want_in.append({"id": "turn", "semantic": "steer"})
	if ch.has(ModuleDef.CH_STRAFE):
		want_in.append({"id": "strafe", "semantic": "strafe"})
	# ② 能力类声明（§29.15：消费什么、产出什么，能力自己最清楚）。
	for ab in d.abilities:
		want_in.append_array(ab.input_wiring())
		want_out.append_array(ab.output_wiring())
	for w in want_in:
		var pid := StringName(String(w.get("id", "")))
		if pid.is_empty() or _has_port(d.input_ports, pid):
			continue
		d.add_input_port(pid, StringName(String(w.get("semantic", ""))),
			StringName(String(w.get("shape", "level"))),
			StringName(String(w.get("default", ""))))
	for w in want_out:
		var pid2 := StringName(String(w.get("id", "")))
		if pid2.is_empty() or _has_port(d.output_ports, pid2):
			continue
		d.add_output_port(pid2, StringName(String(w.get("semantic", ""))),
			StringName(String(w.get("shape", "pulse"))))
	# ③ 面板口：带功能件（能力/推进器）的模块都会受损/被毁，damaged/destroyed
	# 自动补齐——按**语义**去重，手写了别的 id 的同语义口就不再补。
	if not d.abilities.is_empty() or not d.thrusters.is_empty():
		if not _has_semantic(d.output_ports, &"damaged"):
			d.add_output_port(&"damaged", &"damaged")
		if not _has_semantic(d.output_ports, &"destroyed"):
			d.add_output_port(&"destroyed", &"destroyed")


static func _has_port(ports: Array, pid: StringName) -> bool:
	for p in ports:
		if p.id == pid:
			return true
	return false


# ---------------------------------------------------------------- 执行器内建通道补齐（§29.28 补丁，2027-01-02）
#
# 执行器类型自带通道语义（用户定案原文）：步行「脉冲加速，自带侧向移动」，
# 履带/轮式/悬浮要能转向。锻造圆只发一对 fwd 喷口，缺的通道组**由引擎按模块
# 几何 + 自身正车推力比例补齐**（demo 步行模板同款布局）——运行时行为，
# 不写回 JSON，旧存盘件（Buckmaster底盘）装上车即自动修好。
# 不补的对象：纯喷气("")（通道全由数据决定）、无喷口的 flag 申报件
# （没喷口的风扇不吹风）、通道已齐的（幂等，重跑零改动）。

static func _augment_actuators(d: ModuleDef) -> void:
	for ab in d.abilities:
		if not (ab is Abilities.Thruster):
			continue
		var act := String(ab.act_type)
		if act.is_empty() or ab.specs.is_empty():
			continue
		var ch := {}
		var fwd_f := 0.0
		var has_rev := false
		for t in ab.specs:
			ch[t.channel] = true
			if t.channel == ModuleDef.CH_FORWARD:
				if t.reverse:
					has_rev = true
				else:
					fwd_f += t.max_force
		# 没有正车推力 = 纯 flag 申报件，不补
		if fwd_f <= 0.0:
			continue
		# 包围盒半宽/半高：补齐规格的落点（布局从 demo 步行/平台模板同源）
		var hw := 8.0
		var hh := 8.0
		for p in d.polygon:
			hw = maxf(hw, absf(p.x))
			hh = maxf(hh, absf(p.y))
		# 反推组：负油门点火。缺了只能前进，松油门滑几百像素才停。
		if not has_rev:
			ab.specs.append(_aug_spec(Vector2(0.0, -hh), Vector2.LEFT, fwd_f * 0.7,
				ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY))
			ab.specs.append(_aug_spec(Vector2(0.0, hh), Vector2.LEFT, fwd_f * 0.7,
				ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY))
		# 侧移组（步行自带侧移）：上下壁各一对，正输入推 +Y，反输入推 −Y。
		# 平移走 ASSEMBLY（力作用在装配体质心），左右对称布点不引寄生偏航。
		if act == "walker" and not ch.has(ModuleDef.CH_STRAFE):
			var sf := fwd_f * 0.5
			ab.specs.append(_aug_spec(Vector2(-hw, 0.0), Vector2.DOWN, sf,
				ModuleDef.CH_STRAFE, false, Types.Scope.ASSEMBLY))
			ab.specs.append(_aug_spec(Vector2(hw, 0.0), Vector2.DOWN, sf,
				ModuleDef.CH_STRAFE, false, Types.Scope.ASSEMBLY))
			ab.specs.append(_aug_spec(Vector2(-hw, 0.0), Vector2.UP, sf,
				ModuleDef.CH_STRAFE, true, Types.Scope.ASSEMBLY))
			ab.specs.append(_aug_spec(Vector2(hw, 0.0), Vector2.UP, sf,
				ModuleDef.CH_STRAFE, true, Types.Scope.ASSEMBLY))
		# 转向组：上壁左右舷各一正一反、下壁同构——同一舷两条同时点火
		# 形成力偶、净力为零，净力矩就是转向功能。走 LOCAL，转向必须出力矩。
		if not ch.has(ModuleDef.CH_TURN):
			var tf := fwd_f * 0.35
			ab.specs.append(_aug_spec(Vector2(0.0, -hh), Vector2.RIGHT, tf,
				ModuleDef.CH_TURN, false, Types.Scope.LOCAL, Types.Side.LEFT))
			ab.specs.append(_aug_spec(Vector2(0.0, -hh), Vector2.LEFT, tf,
				ModuleDef.CH_TURN, true, Types.Scope.LOCAL, Types.Side.LEFT))
			ab.specs.append(_aug_spec(Vector2(0.0, hh), Vector2.RIGHT, tf,
				ModuleDef.CH_TURN, false, Types.Scope.LOCAL, Types.Side.RIGHT))
			ab.specs.append(_aug_spec(Vector2(0.0, hh), Vector2.LEFT, tf,
				ModuleDef.CH_TURN, true, Types.Scope.LOCAL, Types.Side.RIGHT))


## 补齐规格构造（与 _make_thruster_spec 的 JSON 路径分开：这是引擎内建件，
## 方向已归一、力值已标定，不需要防呆）。
static func _aug_spec(offset: Vector2, dir: Vector2, force: float,
		channel: StringName, reverse: bool,
		scope: int, side: int = Types.Side.LEFT) -> ModuleDef.ThrusterSpec:
	return ModuleDef.ThrusterSpec.new(offset, dir.normalized(), force,
		side, reverse, channel, 0.0, scope)


static func _has_semantic(ports: Array, sem: StringName) -> bool:
	for p in ports:
		if p.semantic == sem:
			return true
	return false


## 能力叠加策略访问器（§29.14）：锻造台配置面板与校验用它查某类型的合并策略。
## 类型落不到类 = 缺省独立并存。
static func ability_stacking(t: StringName) -> StringName:
	var ab = _new_ability(t, true)
	return ab.stacking() if ab != null else &"multi"


## 结构对接端口（DESIGN §23）：`{"ports": [{"id": "front", "angle": 0}, …], "origin": [x, y]}`。
## 只认两个键：端口自己的 id / angle，和可选的射线原点覆盖。位置与法线不写——
## 那是从多边形现算的，写死会在 `overrides.polygon` 换壳后飘到车体外。
static func _add_mount(d: ModuleDef, v) -> void:
	if not (v is Dictionary):
		return
	var o = v.get("origin", null)
	if o is Array and o.size() >= 2:
		d.mount_origin = Vector2(float(o[0]), float(o[1]))
		d.has_mount_origin = true
	var arr = v.get("ports", [])
	if not (arr is Array):
		return
	for raw in arr:
		if not (raw is Dictionary):
			continue
		var pid := StringName(String(raw.get("id", "")))
		if pid.is_empty():
			push_error("[module] %s 的 mount.ports 有一条缺 id（已跳过）" % String(d.id))
			continue
		if d.port(pid) != null:
			push_error("[module] %s 的端口 id=%s 重复（已跳过）" % [String(d.id), String(pid)])
			continue
		d.add_mount_port(pid, float(raw.get("angle", 0.0)))


## 覆盖已有能力的一段参数（改这一份，不新增）。
## `type` 可选：给了就只改这一类能力（weapon / radar / turret_ai …），
## 不给就按老约定只改炮塔——载具模板都是这么写的。
static func _patch_ability(d: ModuleDef, v) -> void:
	if not (v is Dictionary):
		return
	var want := StringName(String(v.get("type", "")))
	for ab in d.abilities:
		if want.is_empty():
			if ab is Abilities.TurretAI:
				_apply_ability_params(ab, v)
			continue
		if String(_ability_type(ab)) == String(want):
			_apply_ability_params(ab, v)


## 能力实例 → 类型名。只在 `ability` 覆盖时用（按 type 选目标），
## 与 `_new_ability` 那张表是一对：那边"名字 → 类"，这边"类 → 名字"。
## 能力实例 → 注册表类型名（§29.27 S5：按脚本精确反查，全量 38 类覆盖，
## 不再手写继承链顺序——Fulton/Howitzer 与 Weapon 脚本不同，天然不会误判）。
static var _type_by_script: Dictionary = {}

static func _ability_type(ab) -> StringName:
	if ab == null:
		return &""
	if _type_by_script.is_empty():
		for t in ABILITY_TYPES:
			var proto = _new_ability(t, true)
			if proto != null:
				_type_by_script[proto.get_script()] = t
	return _type_by_script.get(ab.get_script(), &"?")


# ---------------------------------------------------------------- 能力

## 能力类型注册表：JSON 的 `type` 在这里落到具体的 ModuleAbility 子类。
## 加一种新能力 = 这里多一行；能力的字段不用登记，直接写 JSON 就会 set 进去。
static func _new_ability(t: StringName, quiet := false):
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
		&"fulton":
			return Abilities.Fulton.new()
		&"boarding_ai":
			return Abilities.BoardingAI.new()
		&"boost":
			return Abilities.Boost.new()
		&"hover":
			return Abilities.Hover.new()
		&"jam_toggle":
			return Abilities.JamToggle.new()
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
		&"bullet_rocket":
			return Abilities.BulletRocket.new()
		&"bullet_flight":
			return Abilities.BulletFlight.new()
		&"bullet_detonate":
			return Abilities.BulletDetonate.new()
		&"bullet_emp":
			return Abilities.BulletEmp.new()
		&"bullet_paint":
			return Abilities.BulletPaint.new()
		&"wireless":
			return Abilities.Wireless.new()
		&"chassis":
			return Abilities.Chassis.new()
		&"thruster":
			return Abilities.Thruster.new()
		&"performance_scaling":
			return Abilities.PerformanceScaling.new()
		&"fuel":
			return Abilities.Fuel.new()
		&"sensor":
			return Abilities.Sensor.new()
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
		&"learning_ai":
			return Abilities.LearningAI.new()
	if not quiet:
		push_error("[module] 未知能力类型 type=%s（已跳过）" % String(t))
	return null


## 这个能力类型字符串在本机代码里落得到类吗？（联机进件的严格校验用）
## 代码是引擎的一部分，不同步：客户端带了服务端没有的 ability mod，
## 服务端只能"认不出 → 拒绝"，绝不能静默跳过让一台缺能力的车进场。
static func ability_known(t: StringName) -> bool:
	return _new_ability(t, true) != null


## 能力类型全量注册表（§29.27）：与 `_new_ability` 的 match 一一对应。
## 锻造间「能力全量清单」与参数表测试遍历这里——不手写第二张清单。
const ABILITY_TYPES: Array[StringName] = [
	&"turret_ai", &"weapon", &"howitzer", &"laser", &"crush", &"hacker", &"capture",
	&"fulton", &"boarding_ai", &"boost", &"hover", &"jam_toggle", &"handbrake",
	&"mouse_aim", &"radar", &"missile", &"homing", &"bullet_rocket", &"bullet_flight",
	&"bullet_detonate", &"bullet_emp", &"bullet_paint", &"wireless", &"fuel", &"sensor", &"pose_report",
	&"pose_servo", &"orbit", &"shield_rail", &"hinge_arm", &"uav_drive", &"command_point",
	&"goto", &"oscillate", &"learning_ai", &"chassis", &"thruster", &"performance_scaling",
]


## 全部已知能力类型（锻造间能力全量清单的来源）。
static func ability_types() -> Array:
	return ABILITY_TYPES


## 参数表访问器（§29.27）：锻造间放能力圆后，配置面板按这张表自动生成。
## 返回 `{参数名: {value, default, type, label, min, max, step, unit, enum}}`：
## value/default = 出厂空实例的默认值（成员初始值，唯一事实来源）；实际模块实例
## 的运行值用 `ab.param_values()`（一模块一能力实例）。
## 表里没有的成员不是参数（接线口名/状态键/内部缓存），JSON 与面板都不能改。
static func ability_param_schema(t: StringName) -> Dictionary:
	var ab = _new_ability(t, true)
	if ab == null:
		return {}
	var meta: Dictionary = ab.param_meta()
	var defaults: Dictionary = ab.param_defaults()
	var out := {}
	for k in meta:
		var key := String(k)
		if not (key in ab):
			continue
		var m = meta[k]
		var row := {
			"value": defaults.get(key),
			"default": defaults.get(key),
			"type": typeof(defaults.get(key)),
		}
		if m is String:
			row["label"] = m
		elif m is Dictionary:
			for mk in m:
				row[mk] = m[mk]
		out[key] = row
	return out


## 能力参数：键名即能力字段名。
## 只有几个键要翻译：`bullet`（模块 id → 弹种定义）、`faction`（字符串 → 阵营）。
## §29.27 起按 `param_meta()` 白名单校验：表外的成员不改（告警一次）、数值超范围
## 钳到边界（告警）——锻造面板自定义出来的值不会把仿真参数带到表外。
## 2026-12-31"一门炮一种弹"（§29.7）：bullet_aa / bullet_direct / bullet_air
## 三引用退役——对空/对地只切瞄准剖面（俯仰区间表达），退化直射用主弹。
## 旧键遇到时静默跳过（不报错：archive 里的历史数据还在引用它们）。
static func _apply_ability_params(a, p: Dictionary) -> void:
	for k in p:
		var key := String(k)
		if key == "type":
			continue
		# 旧键迁移（2027-01-02 用户定案）：燃料参数从「续航秒数」改为「容量（升）」，
		# 数值 1:1 迁移（满推 1 秒烧 0.7 升，平衡不变）——旧 forged 文件免重锻。
		if key == "fuel_seconds":
			key = "fuel_liters"
		if key in ["bullet_aa", "bullet_direct", "bullet_air"]:
			continue
		var v = p[k]
		if key == "bullet" or key == "bullet_def" or key == "payload":
			var mid := StringName(String(v))
			if not is_ballistic(mid):
				push_error("[module] 弹药 %s 没登记或不是抛射体（已忽略）" % String(mid))
				continue
			a.set("bullet_def", get_module(mid))
			continue
		if key == "launched_def":
			# 导弹载体（Missile）的飞行体引用：与 bullet 同一套「模块 id → 定义」翻译。
			# 也要求是抛射体：离体弹要走 spawn_component 的 launch 打标链路。
			var lmid := StringName(String(v))
			if not is_ballistic(lmid):
				push_error("[module] 导弹飞行体 %s 没登记或不是抛射体（已忽略）" % String(lmid))
				continue
			a.set("launched_def", get_module(lmid))
			continue
		if key == "faction":
			a.set("bullet_faction", _faction(v))
			continue
		if key in a:
			var meta: Dictionary = a.param_meta() if a.has_method("param_meta") else {}
			if not meta.is_empty() and not (key in meta):
				push_warning("[module] 能力 %s 的键 %s 不在参数表（已忽略）"
					% [String(a.get_script().resource_path.get_file()), key])
				continue
			# 能力圆上配推进器 specs 时走同一条 ThrusterSpec 构造路径
			# （方向归一化 / side·scope 翻译 / max_force 校验），不落裸字典数组。
			if key == "specs" and a is Abilities.Thruster and v is Array:
				var specs: Array = []
				for raw in v:
					var t = _make_thruster_spec(raw)
					if t != null:
						specs.append(t)
				a.set("specs", specs)
				continue
			var val = _coerce(a.get(key), v)
			var mm = meta.get(key, null)
			if mm is Dictionary:
				if (val is int or val is float) and (mm.has("min") or mm.has("max")):
					var lo: float = float(mm.get("min", val))
					var hi: float = float(mm.get("max", val))
					if float(val) < lo or float(val) > hi:
						push_warning("[module] 能力参数 %s=%s 超出范围 [%s, %s]（已钳制）"
							% [key, str(val), str(lo), str(hi)])
						val = int(clampf(float(val), lo, hi)) if val is int else clampf(float(val), lo, hi)
				if mm.has("enum") and mm["enum"] is Array and not (val in mm["enum"]):
					push_warning("[module] 能力参数 %s=%s 不在枚举 %s（已忽略）"
						% [key, str(val), str(mm["enum"])])
					continue
			a.set(key, val)


static func _bullet_ref(v) -> ModuleDef:
	# 2026-12-31 三引用退役后已无调用方，保留给 ForgeRules 预设链临时兜底；
	# 阶段 11 锻造台改造时删除。
	var mid := StringName(String(v))
	if not is_ballistic(mid):
		push_error("[module] 弹药 %s 没登记或不是抛射体（已忽略）" % String(mid))
		return null
	return get_module(mid)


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
	if raw is Vector2:
		return raw
	# JSON.stringify 把 Vector2 写成 {"x":…,"y":…}，落盘读回走这条
	if raw is Dictionary and raw.has("x") and raw.has("y"):
		return Vector2(float(raw["x"]), float(raw["y"]))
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
## 直接 set 会类型不匹配（Vector2 / Color / StringName / int 字段都会报错）。
static func _coerce(current, v):
	if current is Vector2:
		return _vec2(v, current)
	if current is Color:
		return _color(v)
	if current is PackedVector2Array:
		return _poly(v)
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

## 把 `draw` / `sim` / `wiring` 三段摊平成一层：加载与校验都只认扁平表，
## 于是"分段只是写法"，运行期没有两套读取路径。
static func flatten(e: Dictionary) -> Dictionary:
	var out := {}
	for k in e:
		var key := String(k)
		if key == "draw" or key == "sim" or key == "wiring":
			var sub = e[k]
			if sub is Dictionary:
				for sk in sub:
					out[sk] = sub[sk]
			continue
		out[key] = e[k]
	_migrate_legacy_actuator(out)
	_migrate_legacy_fuel(out)
	return out


## 旧数据迁移（§29.28 执行器，2027-01-01）：底盘类型从模块参数并入执行器，
## 加载、联机进件、测试直造全部经 flatten 一站完成。三条规则：
## ① 平铺 `thrusters` 收编进第一条 Thruster 能力（一个能力 = 一个执行器）；
## ② 顶层 `chassis` 申报 → 执行器 `act_type`（键删除，flag 从此只能派生）；
## ③ `gait` 能力条目退役 → 执行器 act_type="walker"，脉冲参数并入。
## 只申报底盘而没有推进器的件（flag-only）也保留 flag：落成无喷口的执行器。
static func _migrate_legacy_actuator(e: Dictionary) -> void:
	var ch = e.get("chassis", null)
	var has_chassis: bool = ch is String and not String(ch).is_empty()
	var acts_v = e.get("abilities", null)
	var acts: Array = acts_v if acts_v is Array else []
	# ① 找到（或按需创建）执行器能力字典
	var thr: Dictionary = {}
	for a in acts:
		if a is Dictionary and String(a.get("type", "")) == "thruster":
			thr = a
			break
	var flat = e.get("thrusters", null)
	var has_flat: bool = flat is Array and not (flat as Array).is_empty()
	if thr.is_empty() and (has_flat or has_chassis):
		thr = {"type": "thruster"}
		acts.append(thr)
	if has_flat:
		var merged: Array = []
		var old = thr.get("specs", null)
		if old is Array:
			merged = old
		merged.append_array(flat)
		thr["specs"] = merged
		e.erase("thrusters")
	# ② 底盘申报 → 执行器类型
	if has_chassis and not thr.is_empty():
		thr["act_type"] = String(ch)
	e.erase("chassis")
	# ③ gait 退役 → 步行执行器
	var keep: Array = []
	var gait_seen := false
	for a in acts:
		if a is Dictionary and String(a.get("type", "")) == "gait":
			gait_seen = true
			if not thr.is_empty():
				if thr.get("act_type", "") == "":
					thr["act_type"] = "walker"
				for k in ["period", "peak", "trough"]:
					if a.has(k) and not thr.has(k):
						thr[k] = a[k]
			continue
		keep.append(a)
	if gait_seen:
		e["abilities"] = keep
	elif not (acts_v is Array) and not acts.is_empty():
		e["abilities"] = acts


## 旧数据迁移（2027-01-02 容量定案）：燃料参数「续航秒数」→「容量（升）」，
## 能力字典里的键改名、数值 1:1 迁移（满推 1 秒烧 0.7 升，平衡不变）——
## 旧 forged 文件免重锻。顶层 fuel_seconds 旧写法本就退役，这里不接。
static func _migrate_legacy_fuel(e: Dictionary) -> void:
	var acts = e.get("abilities", null)
	if not (acts is Array):
		return
	for a in acts:
		if a is Dictionary and a.has("fuel_seconds"):
			a["fuel_liters"] = a["fuel_seconds"]
			a.erase("fuel_seconds")


static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	_migrate_legacy_forged()
	var files := ContentResolver.list_files(MODULES_DIR)
	if files.is_empty():
		push_error("[module] 统一模块目录 %s 里一个文件都没有" % MODULES_DIR)
	for rel in files:
		if not rel.ends_with(".json"):
			continue
		var text := ContentResolver.read_text(rel)
		if text.strip_edges().is_empty():
			push_error("[module] %s 读不出来或内容为空（跳过）" % rel)
			continue
		var parsed = JSON.parse_string(text)
		if not (parsed is Dictionary):
			push_error("[module] %s 不是合法 JSON 对象（跳过）" % rel)
			continue
		# 允许两种写法：整条就是一个条目，或者包一层 `{"modules": [ … ]}`（取第一条）
		var raw = parsed
		if parsed.has("modules") and parsed["modules"] is Array and not (parsed["modules"] as Array).is_empty():
			raw = (parsed["modules"] as Array)[0]
		if not (raw is Dictionary):
			push_error("[module] %s 里没有模块条目（跳过）" % rel)
			continue
		var name := rel.get_file().get_basename()
		var e := flatten(raw)
		# id 一律以条目自带的 `id` 为准（出厂件 core:xxx、玩家件 forged:xxx 同一规则）；
		# 只有旧版锻造件（文件里没写 id）才回落文件名 `forged:<名字>`，保住老存档。
		var id := String(qualify(StringName(String(e.get("id", "")))))
		if id.is_empty():
			id = FORGED_PREFIX + name
		if _db.has(id):
			push_error("[module] id=%s 重复，跳过后一条（%s）" % [id, rel])
			continue
		e["id"] = id
		# 玩家件保留两条旧修补（出厂条目不参与——弹药/雷达的"无端口不装配"
		# 是设计口径，不是缺陷）。
		if id.begins_with(FORGED_PREFIX):
			_migrate_legacy_radar(e)
			_migrate_legacy_ports(e)
			if String(e.get("label", "")).is_empty():
				e["label"] = name
		var err := _validate(e)
		if not err.is_empty():
			push_error("[module] %s 不合法：%s（已跳过）" % [id, err])
			continue
		_db[id] = e


## 旧版玩家件目录（data/forged）一次性迁移：统一目录里还没有的同名件，
## 注入 `forged:<名字>` id 后拷过去。旧文件留在原地不再被扫（不删，防手滑）。
static func _migrate_legacy_forged() -> void:
	var legacy := ContentResolver.list_files(LEGACY_FORGED_DIR)
	if legacy.is_empty():
		return
	var root := ContentCache.root()
	for rel in legacy:
		var name := rel.get_file().get_basename()
		var target := root.path_join(MODULES_DIR).path_join("%s.json" % name)
		if FileAccess.file_exists(target):
			continue
		var text := ContentResolver.read_text(rel)
		if text.strip_edges().is_empty():
			continue
		var parsed = JSON.parse_string(text)
		if not (parsed is Dictionary):
			continue
		var raw = parsed
		if parsed.has("modules") and parsed["modules"] is Array and not (parsed["modules"] as Array).is_empty():
			raw = (parsed["modules"] as Array)[0]
		if not (raw is Dictionary):
			continue
		var e := flatten(raw)
		if String(e.get("id", "")).is_empty():
			e["id"] = FORGED_PREFIX + name
		DirAccess.make_dir_recursive_absolute(target.get_base_dir())
		var f := FileAccess.open(target, FileAccess.WRITE)
		if f == null:
			push_error("[module] 旧锻造件迁移失败：%s" % target)
			continue
		f.store_string(JSON.stringify(e, "\t"))
		f.close()
		print("[module] 旧锻造件已迁入统一目录：%s" % target)


## 扔掉缓存重新读一遍。锻造间写完盘之后调它，新件当场出现在装配间托盘里
## （静态缓存跨场景保留，不重读就要重启才看得见）。
static func reload() -> void:
	_db = {}
	_loaded = false
	_ensure()


## 旧锻造雷达修补（2026-12-31 用户实测踩坑）：接线修复之前锻出来的雷达件
## `wiring.outputs` 只有 damaged/destroyed，没有 target/locked——信号面板里
## 导弹的 lock 无源可接，雷达成了摆设。缺的口是我们那边漏发行的，不该让玩家
## 重锻：装载/进件时在**内存里**幂等补上标准口（与 forge_rules 出厂接线同源，
## 数值对齐 core:r1_radar）。玩家落盘文件不动，每次装载都会补。
static func _migrate_legacy_radar(e: Dictionary) -> void:
	var has_radar := false
	for a in e.get("abilities", []):
		if a is Dictionary and String(a.get("type", "")) == "radar":
			has_radar = true
			break
	if not has_radar:
		return
	var outs: Array = e.get("outputs", [])
	for o in outs:
		if o is Dictionary and String(o.get("semantic", "")) == "aim_point":
			return  # 已经有目标口（新锻的件），不重复补
	outs.append_array([
		{"id": "target", "semantic": "aim_point", "shape": "point"},
		{"id": "locked", "semantic": "fire", "shape": "level"},
	])
	e["outputs"] = outs


## 旧锻造件端口兜底（2026-12-31 用户实测踩坑）：装配间托盘跳过无端口的件，
## 端口自动补的修复只对**新锻**的件生效——之前锻出来的无端口件照样装不上车。
## 与雷达口迁移同一套思路：装载/进件时在**内存里**幂等补一个朝后的尾部端口
## （与 forge_rules 兜底同源），玩家落盘文件不动。出厂条目不参与——弹药/雷达
## 的"无端口不装配"是设计口径，不是缺陷。
static func _migrate_legacy_ports(e: Dictionary) -> void:
	var mount_v: Variant = e.get("mount", {})
	if not (mount_v is Dictionary):
		return
	var ports_v: Variant = (mount_v as Dictionary).get("ports", [])
	if ports_v is Array and not (ports_v as Array).is_empty():
		return  # 已经有端口（新锻的件/玩家显式放的），不重复补
	(mount_v as Dictionary)["ports"] = [{"id": "p1", "angle": 180.0}]
	e["mount"] = mount_v


## 联机进件（2026-12-28）：把**客户端上传**的锻造件条目直接注册进运行时注册表。
## 不落盘、不覆盖已有 id——房主据此在内存里烘出客户端自带的车；
## 落盘留档是另一条路（JoinStore，只批准才写）。返回 "" = 成功，否则是原因。
static func register_runtime(id: StringName, entry: Dictionary) -> String:
	_ensure()
	var sid := String(id)
	if sid.is_empty():
		return "id 为空"
	if _db.has(id):
		return "id=%s 已被占用" % sid
	var e := flatten(entry)
	e["id"] = id
	_migrate_legacy_radar(e)
	_migrate_legacy_ports(e)
	if String(e.get("label", "")).is_empty():
		e["label"] = sid.trim_prefix(FORGED_PREFIX)
	# 严格模式：能力代码 / 弹种 / 材质引用认不出就整条拒——客户端带 mod 的
	# 零件不会"缺能力进场"，而是拿回一句看得懂的拒绝原因。
	var err := _validate(e, true)
	if not err.is_empty():
		return err
	_db[id] = e
	return ""


## 只校验"字段化填不出来"的必要结构：形状、材质、底盘、能力类型、性能曲线。
## 其余字段要么由通用写入兜住，要么写错了也只是没人读——不在这里拦。
## `strict` = 联机进件模式：**代码与弹药引用也必须认得出**。本机内容靠
## push_error 容错（自己的机器，代码和数据总是一套），别人的机器上传来的
## 数据必须整条验过——认不出的代码引用不是"跳过"，是"拒绝"。
static func _validate(e: Dictionary, strict := false) -> String:
	# base 继承的条目本身可以只写差异（比如只换颜色），形状由底座提供。
	if not e.has("base") and _poly(e.get("polygon", [])).size() < 3:
		return "polygon 少于 3 点"
	if e.has("material") and not ArtifactMaterialsScript.has(StringName(String(e["material"]))):
		return "material=%s 没在 artifact_materials.json 里登记" % String(e["material"])
	# §29.28 执行器：底盘类型退役，act_type 由 Thruster 能力的枚举校验兜住
	# （_apply_ability_params 的 enum 检查），这里只拦顶层 `chassis` 键——
	# flatten 迁移后不应再出现，出现说明数据绕过了 flatten。
	if e.has("chassis"):
		return "chassis 键已退役（§29.28）：底盘类型写在 Thruster 能力的 act_type 上"
	if bool(e.get("performance_scaling", false)):
		var curve = e.get("performance_curve", [])
		if not (curve is Array) or curve.is_empty():
			return "performance_scaling 开着却没有 performance_curve"
	var abil = e.get("abilities", [])
	if abil is Array:
		for a in abil:
			if not (a is Dictionary):
				return "abilities 里有不是对象的条目"
			if String(a.get("type", "")).is_empty():
				return "abilities 里有条目缺 type"
			if strict:
				var err := _ability_ref_err(a)
				if not err.is_empty():
					return err
	# `ability` 覆盖段：type 选目标（认不出=无操作），strict 下同样按代码引用验
	var patches = e.get("ability", [])
	if strict and patches is Array:
		for p in patches:
			if not (p is Dictionary):
				continue
			var err := _ability_ref_err(p)
			if not err.is_empty():
				return err
	return ""


## 严格校验一条能力字典的**代码引用**：type 必须落得到本机代码注册表。
## （弹种是数据引用，不在这里拦——见 validate_ballistic_refs，那是
## "能不能凑齐"的问题，由进件侧先重写再验。）
static func _ability_ref_err(a: Dictionary) -> String:
	var t := StringName(String(a.get("type", "")))
	if not t.is_empty() and not ability_known(t):
		return "能力代码 type=%s 本机不认识（客户端 mod 与服务端不同版）" % String(t)
	return ""


## 验一条（锻造件）条目里的**弹种数据引用**：每个 bullet 键都必须是已登记
## 抛射体。调用方负责先把"引用同包上传的弹种"重写好（进件侧 _ingest_forged），
## 所以这里只做最终裁决：认不出 = 拒绝。返回 "" = 全认得出。
static func validate_ballistic_refs(e: Dictionary) -> String:
	for a in e.get("abilities", []):
		if a is Dictionary:
			var err := _ballistic_ref_err(a)
			if not err.is_empty():
				return err
	for p in e.get("ability", []):
		if p is Dictionary:
			var err := _ballistic_ref_err(p)
			if not err.is_empty():
				return err
	return ""


static func _ballistic_ref_err(a: Dictionary) -> String:
	# 2026-12-31"一门炮一种弹"：bullet_aa / bullet_direct / bullet_air 退役，
	# 不再进校验清单（apply 时静默跳过，archive 历史数据不受影响）。
	for key in ["bullet", "bullet_def", "payload"]:
		var v = a.get(key, null)
		if v is String and not String(v).is_empty() \
				and not is_ballistic(StringName(v)):
			return "弹种 %s=%s 没登记或不是抛射体" % [key, String(v)]
	return ""
