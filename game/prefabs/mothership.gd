extends RefCounted

## 母舰船壳加载器（DESIGN §25.11，W0 / §25.17 起可驾驶）。
##
## 数据在 `content/data/hulls.json` 的 **hulls 蓝图表**：尺寸、墙厚/分段、甲板分块、炮位，
## 以及 §25.17 加的 `drive`（两条履带）与 `bridge`（舰桥无线模块）。
## 这里只把参数摊成"墙 + 地板 + 履带 + 舰桥"的模块清单，交给 `BakeService.spawn_component`
## 焊成**一个**刚体。**没有核心**——母舰的控制权只能来自舰桥那条无线配对（§25.17）。
##
## 船**摆在哪里是关卡的事**：`content/data/levels/*.json` 里写
## `{"blueprint": "core:mothership_corvette", "pos": [0, 0]}`，由 `LevelLoader` 调 `spawn`。
## 本文件不认关卡、不认场景，只认蓝图。
##
## 四种件都是 `HullArtifact`（`ModuleDef.hull = true`）或普通模块：
##   墙   = 有碰撞、挡人挡弹；
##   地板 = 无碰撞、可通行（`no_collision`），踩上去能拿到 `surface_grip`；
##   履带 = 无碰撞、可通行，带推力与抓地（§25.17）；
##   舰桥 = 无碰撞的无线模块，是这艘船唯一的控制入口。

##
## 一份 `ModuleDef` 只带**一个**多边形，所以横墙与竖墙各建一份定义：
## 分段长度在两条边上本来就不相等，共用一份定义会让其中一条的碰撞形状是错的。

const DATA_PATH := "data/units/hulls.json"
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ArtifactMaterialsScript = preload("res://game/prefabs/artifact_materials.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const DrawLayers = preload("res://engine/view/draw_layers.gd")

const WALL_ID := &"core:hull_wall"
const FLOOR_ID := &"core:hull_floor"
const TRACK_ID := &"core:hull_track"


## 读蓝图。`id` 省略时取第一条（只有一型船时够用）；
## 找不到就是内容缺失（不是"用默认值"）：直接报错，别让半张船壳上线。
static func blueprint(id: StringName = &"") -> Dictionary:
	var text := ContentResolver.read_text(DATA_PATH)
	if text.is_empty():
		push_error("[mothership] 读不到 %s" % DATA_PATH)
		return {}
	var raw = JSON.parse_string(text)
	if not (raw is Dictionary):
		push_error("[mothership] %s 不是合法 JSON 对象" % DATA_PATH)
		return {}
	var list = raw.get("hulls", [])
	if not (list is Array) or list.is_empty():
		push_error("[mothership] %s 里没有 hulls" % DATA_PATH)
		return {}
	if id == &"":
		return list[0]
	for h in list:
		if h is Dictionary and StringName(String(h.get("id", ""))) == id:
			return h
	push_error("[mothership] 蓝图表里没有 id=%s" % String(id))
	return {}


## 发动机省油系数（**发动机 buff，不是物理机制**；用户 2026-12-17 定）：
## 别人同等能耗烧 1 单位油，母舰这类运载载具的发动机只烧 `fuel_scale`（0.01 / 0.001 级别）。
## 燃料本身的换算是纯物理（每格 = ½mv²），系数只在这个意义上打折。
static func fuel_scale_of(lay: Dictionary) -> float:
	var drive: Dictionary = lay.get("drive", {})
	return float(drive.get("fuel_scale", 1.0))


## 母舰占地（世界单位）。
static func size_of(lay: Dictionary) -> Vector2:
	var s: Array = lay.get("size", [1800.0, 1800.0])
	return Vector2(float(s[0]), float(s[1]))


## 摊成模块清单。几何全部由 `size / thickness / tiles` 推出来，
## 所以改数据里的数字就能改船的大小，不用改代码。
static func build_specs(lay: Dictionary) -> Array:
	var size := size_of(lay)
	var half := size * 0.5
	var wall_cfg: Dictionary = lay.get("wall", {})
	var floor_cfg: Dictionary = lay.get("floor", {})
	var thickness := float(wall_cfg.get("thickness", 80.0))
	var segment := maxf(float(wall_cfg.get("segment", 150.0)), 1.0)

	# 上下横墙：整条边按目标分段长度整除，段与段首尾相接（多边形边长 = seg_w）。
	var across := maxi(1, int(round(size.x / segment)))
	var seg_w := size.x / float(across)
	var wall_h := _make_def(WALL_ID, wall_cfg, Vector2(seg_w, thickness), false)
	# 左右竖墙：只填两条横墙之间的长度，横墙已经占住四角。
	var side_span := size.y - thickness * 2.0
	var down := maxi(1, int(round(side_span / segment)))
	var seg_h := side_span / float(down)
	var wall_v := _make_def(WALL_ID, wall_cfg, Vector2(thickness, seg_h), false)

	# 坞门（§25.11 ⑧）：在外壳的一条边上留一段缺口，并铺一块甲板把甲板接到船外。
	# 没有这扇门，母舰就是个封死的盒子——只能靠把外壳打穿才进得去。
	var gate_cfg: Dictionary = lay.get("gate", {})
	var gate_side := String(gate_cfg.get("side", ""))
	var gate_w := maxf(float(gate_cfg.get("width", 0.0)), 0.0)
	var gate_on_h := gate_w > 0.0 and (gate_side == "top" or gate_side == "bottom")
	var gate_on_v := gate_w > 0.0 and (gate_side == "left" or gate_side == "right")

	var specs: Array = []
	var wall_y := half.y - thickness * 0.5
	var wall_x := half.x - thickness * 0.5

	# 门洞按"段中心落在门宽内"判：宁可多拆一段，也不要在门口留半截凸出来的墙。
	# 四条边各一张跳过表——横墙两条边共用分段数，但只有一边有门。
	var skip := {"top": {}, "bottom": {}, "left": {}, "right": {}}
	var open0 := INF
	var open1 := -INF
	if gate_on_h:
		for i in across:
			var cx := -half.x + seg_w * (float(i) + 0.5)
			if absf(cx) < gate_w * 0.5 + seg_w * 0.5 - 0.001:
				skip[gate_side][i] = true
				open0 = minf(open0, cx - seg_w * 0.5)
				open1 = maxf(open1, cx + seg_w * 0.5)
	elif gate_on_v:
		for i in down:
			var cy := -side_span * 0.5 + seg_h * (float(i) + 0.5)
			if absf(cy) < gate_w * 0.5 + seg_h * 0.5 - 0.001:
				skip[gate_side][i] = true
				open0 = minf(open0, cy - seg_h * 0.5)
				open1 = maxf(open1, cy + seg_h * 0.5)

	var guns: Dictionary = lay.get("guns", {})
	var per_side := maxi(0, int(guns.get("per_side", 0)))
	var gun_id := StringName(guns.get("module", "core:turret_base"))
	var guns_top := _gun_indices(across, per_side, skip["top"])
	var guns_bottom := _gun_indices(across, per_side, skip["bottom"])
	var guns_left := _gun_indices(down, per_side, skip["left"])
	var guns_right := _gun_indices(down, per_side, skip["right"])

	# 上下横墙：正向 = 那条边的外法线（上边朝 -Y，下边朝 +Y）。
	# 外装甲就是炮基座（§25.11 ⑦），所以每一段都带自己的正向；
	# 只有被 `guns` 点到的段才真的塞一门炮（其余是空槽，等 W1 换件）。
	for i in across:
		var x := -half.x + seg_w * (float(i) + 0.5)
		for sy in [-1.0, 1.0]:
			var side_name := "top" if sy < 0.0 else "bottom"
			if skip[side_name].has(i):
				continue
			var spec := {
				"def": wall_h,
				"xform": Transform2D(0.0, Vector2(x, wall_y * sy)),
				"forward": Vector2(0.0, sy),
			}
			var here: Array = guns_top if sy < 0.0 else guns_bottom
			if here.has(i):
				spec["contain"] = _gun_def(gun_id)
			specs.append(spec)
	# 左右竖墙：正向 = ±X。
	for i in down:
		var y := -side_span * 0.5 + seg_h * (float(i) + 0.5)
		for sx in [-1.0, 1.0]:
			var side_name := "left" if sx < 0.0 else "right"
			if skip[side_name].has(i):
				continue
			var spec := {
				"def": wall_v,
				"xform": Transform2D(0.0, Vector2(wall_x * sx, y)),
				"forward": Vector2(sx, 0.0),
			}
			var here: Array = guns_left if sx < 0.0 else guns_right
			if here.has(i):
				spec["contain"] = _gun_def(gun_id)
			specs.append(spec)

	# 甲板：内圈均分成 tiles×tiles 块，正好顶到外壳内缘（间距 0 = 焊在一起）。
	var tiles := maxi(1, int(floor_cfg.get("tiles", 3)))
	var inner := size - Vector2(thickness, thickness) * 2.0
	var tile := inner / float(tiles)
	var floor_def := _make_def(FLOOR_ID, floor_cfg, tile, true)
	_apply_floor_stats(floor_def, floor_cfg)
	for ix in tiles:
		for iy in tiles:
			var x := -inner.x * 0.5 + tile.x * (float(ix) + 0.5)
			var y := -inner.y * 0.5 + tile.y * (float(iy) + 0.5)
			specs.append({"def": floor_def, "xform": Transform2D(0.0, Vector2(x, y))})

	# 门口那块甲板：正好补上被拆掉的那圈墙厚，把内甲板接到船外——
	# 宽度按**实际拆掉的跨度**算（比数据要求的那段宽），中间不会留没支撑的缝。
	if open1 > open0:
		var span := open1 - open0
		var mid := (open0 + open1) * 0.5
		var gw := Vector2(thickness, span) if gate_on_v else Vector2(span, thickness)
		var gate_def := _make_def(FLOOR_ID, floor_cfg, gw, true)
		_apply_floor_stats(gate_def, floor_cfg)
		var gp := Vector2(wall_x * (-1.0 if gate_side == "left" else 1.0), mid) if gate_on_v \
			else Vector2(mid, wall_y * (-1.0 if gate_side == "top" else 1.0))
		specs.append({"def": gate_def, "xform": Transform2D(0.0, gp)})

	specs.append_array(_drive_specs(lay, inner, thickness))
	return specs


## 履带 + 舰桥（§25.17）。两条履带贴着甲板左右内缘各一条，舰桥是甲板上的一块无线模块。
##
## 三件事必须这么写：
##   1. 履带是 `no_collision` 的**可通行件**：它得在甲板层里（车压过去而不被挡住），
##      但仍要计入质量/惯性，所以 mass / hp 显式给（豁免件不过"面积 × 密度"）。
##   2. 直行推力走 `CH_FORWARD` + `Scope.ASSEMBLY`：力一律作用在质心，
##      整船配重怎么变都只平移不甩尾（魔毯那条经验，悬浮换成履带不变）。
##   3. 转舷走 `CH_TURN` 的首尾横推**力偶**：二维刚体里"左履带正转、右履带反转"
##      的净效果就是一个纯力偶（r×F 里纵向力乘横向偏置恒为零），
##      所以不要去摆"左右各一台纵向喷口"——那只会得到零转矩。
##
## 几何上必须和甲板**重叠**：`spawn_component` 按多边形接触补 links，
## 不接触就是一棵独立的游离树，配对/信号全都上溯不到这艘船。
static func _drive_specs(lay: Dictionary, inner: Vector2, thickness: float) -> Array:
	var out: Array = []
	var drive: Dictionary = lay.get("drive", {})
	if not bool(drive.get("enabled", false)):
		return out
	var width := maxf(float(drive.get("track_width", 70.0)), 8.0)
	var length := maxf(inner.y - 80.0, 40.0)
	var def := _make_track_def(drive, Vector2(width, length))
	var x := inner.x * 0.5 - 8.0 - width * 0.5
	for sx in [-1.0, 1.0]:
		out.append({"def": def, "xform": Transform2D(0.0, Vector2(x * sx, 0.0))})

	var bridge: Dictionary = lay.get("bridge", {})
	var bridge_id := StringName(String(bridge.get("module", "")))
	if bridge_id != &"":
		var bd := ModuleDefs.get_module(bridge_id, {
			"no_collision": bool(bridge.get("no_collision", true)),
		})
		if bd == null:
			push_error("[mothership] 舰桥模块 %s 造不出来（这艘船将没有控制入口）" % String(bridge_id))
		else:
			# 舰桥同时是**电子传感设备**（§25.17 ⑥）：视野/缩放是模块 ability，
			# 不是船级元数据。接进玩家逻辑链路就有、解链就没有，判据与开火同源。
			# `get_module` 每次都现造一份定义，所以往这里加能力不会串到别的船上。
			var vision := maxf(float(bridge.get("vision", 0.0)), 0.0)
			if vision > 0.0:
				var sensor := Abilities.Sensor.new()
				sensor.vision_radius = vision
				bd.abilities.append(sensor)
			var off: Array = bridge.get("offset", [0.0, 0.0])
			out.append({"def": bd, "xform": Transform2D(0.0,
				Vector2(float(off[0]), float(off[1])))})
	return out


## 一条履带的定义。`wh` 是这条履带的多边形尺寸（宽 × 长，长沿舰体纵轴）。
static func _make_track_def(drive: Dictionary, wh: Vector2) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = TRACK_ID
	d.polygon = ModuleDef.make_rect(wh.x, wh.y)
	d.material = ModuleDef.MAT_FRAME
	var col: Array = drive.get("track_color", [])
	d.color = Color(float(col[0]), float(col[1]), float(col[2])) if col.size() >= 3 \
		else Color(0.22, 0.24, 0.28)
	d.no_collision = true  # 履带压在甲板层里：可通行，不计碰撞
	d.mass = maxf(float(drive.get("track_mass", 45.0)), 0.1)
	d.hp = maxf(float(drive.get("track_hp", 1400.0)), 1.0)
	d.grip = maxf(float(drive.get("grip", 0.0)), 0.0)
	d.ensure_thruster_ability().act_type = ModuleDef.CHASSIS_TRACK
	d.steer_gain = clampf(float(drive.get("steer_gain", 0.1)), 0.0, 1.0)

	var thrust := maxf(float(drive.get("thrust", 0.0)), 1.0)
	var back := thrust * clampf(float(drive.get("reverse", 0.6)), 0.0, 1.0)
	var half := wh.y * 0.5 - 60.0
	if half < 1.0:
		half = 1.0
	# 直行 / 倒车：前后两台**平分**一条履带的额定推力（数据里的 thrust 是"每条履带"的数，
	# 两台各半），力走整机作用域（作用点 = 质心，只平移不甩尾）。
	for sy in [-1.0, 1.0]:
		d.add_channel_thruster(Vector2(0.0, half * sy), Vector2.RIGHT, thrust * 0.5,
			ModuleDef.CH_FORWARD, false, Types.Scope.ASSEMBLY)
		d.add_channel_thruster(Vector2(0.0, half * sy), Vector2.LEFT, back * 0.5,
			ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY)
	# 转舷：首尾一对横向力偶（净力为零，只出转矩），两侧履带各登记一份 → 合起来 ×2。
	# **两个舷都要有**：`CH_TURN` 的 `side` 只是符号门（LEFT 吃 +steer、RIGHT 吃 −steer），
	# 只摆 LEFT 的话舵量一为负（按 A）就整组不点火 —— 船只会往一边转。
	# 两舷的方向必须相反（一舷推 +Y、另一舷推 −Y），才是一对反向力偶。
	var turn := maxf(float(drive.get("turn_thrust", 0.0)), 0.0)
	if turn > 0.0:
		d.add_turn_thruster(Vector2(half, 0.0), Vector2.DOWN, turn, Types.Side.LEFT)
		d.add_turn_thruster(Vector2(-half, 0.0), Vector2.UP, turn, Types.Side.LEFT)
		d.add_turn_thruster(Vector2(half, 0.0), Vector2.UP, turn, Types.Side.RIGHT)
		d.add_turn_thruster(Vector2(-half, 0.0), Vector2.DOWN, turn, Types.Side.RIGHT)
	d.add_input_port(&"drive", &"throttle")
	d.add_input_port(&"turn", &"steer")
	return d


## 按蓝图建一艘船并返回那个刚体。不给 `lay` 就用第一张蓝图。
## **落点由调用方摆**：关卡文件里的 `hulls` 条目负责 pos / rot（`LevelLoader`）。
static func spawn(bake, lay: Dictionary = {}, skip := []) -> AssemblyBody:
	var data: Dictionary = lay if not lay.is_empty() else blueprint()
	if data.is_empty():
		return null
	var specs: Array = build_specs(data)
	var total := specs.size()
	var remap := {}
	if skip is Array and not skip.is_empty():
		var drop := {}
		for v in skip:
			drop[int(v)] = true
		var kept: Array = []
		for i in specs.size():
			if drop.has(i):
				continue
			remap[i] = kept.size()
			kept.append(specs[i])
		specs = kept
	var body: AssemblyBody = bake.spawn_component(specs)
	if body == null:
		return null
	apply_blueprint_meta(body, data)
	# 每块模块记"原始出生规格下标"：持久化算 missing / damage 必须用它，
	# 模块被彻底打没后会被从 modules 里摘掉，当前下标会前移。
	var inv: Array = []
	for k in remap.keys():
		var v := int(remap[k])
		while inv.size() <= v:
			inv.append(-1)
		inv[v] = int(k)
	for i in inv.size():
		if int(inv[i]) < 0:
			inv[i] = i
	body.set_meta(&"level_spec_count", total)
	for j in body.modules.size():
		var orig: int = j
		if j < inv.size():
			orig = int(inv[j])
		body.modules[j].set_meta(&"spec_index", orig)
	# 船壳是"地板"，必须画在开上来的载具**下面**——按层级表给号，不看生成顺序。
	# 用负 z 是不行的：地面是宿主自己 `_draw()` 画的，负 z 会掉到地面底下（船整个看不见）。
	DrawLayers.apply(body, DrawLayers.HULL)
	return body


## 把"船级许可"挂到刚体上（§25.17）。**任何生成母舰的路径都必须调它**：
##   * `drivable`      = 玩家可以和它配对后直接开（舰桥无线是它唯一的控制入口）；
##   * `out_of_bounds` = 它允许驶出地图边界（整舰 1800，玩家的车停在舰体中后部时，
##                       舰体前半截必然已经越过边界墙，不给这个许可玩家就永远开不出去）。
##
## **视野不在这里**：它已经是模块能力（`Abilities.Sensor`，挂在舰桥模块上，见 `_drive_specs`）。
## 早先给刚体打 `vision_radius` 元数据，等于只认"母舰舰桥"这一种船，是船级特例。
##
## 为什么必须抽成一个函数：除了 `spawn()`，还有两条"只按模块行摊开"的生成路径——
## 出击编队随队车（`arena._spawn_deploy_escorts`）和关卡副本里的无主载具
## （`level_loader._spawn_loose`）。它们不走蓝图建造，于是 meta 一个都没有：
## 结果是母舰配不上对、舰桥接管不了。
static func apply_blueprint_meta(body, lay: Dictionary) -> void:
	if body == null or not is_instance_valid(body) or lay.is_empty():
		return
	var drive: Dictionary = lay.get("drive", {})
	if bool(drive.get("enabled", false)):
		body.set_meta(&"drivable", true)
		body.set_meta(&"out_of_bounds", true)


## 按蓝图 id 打船级许可（只拿得到 id、拿不到蓝图字典的路径用）。
static func apply_meta_by_id(body, blueprint_id: String) -> void:
	if blueprint_id.is_empty():
		return
	var lay: Dictionary = blueprint(StringName(blueprint_id))
	if lay.is_empty():
		push_warning("[mothership] 没有这张蓝图：%s（船级许可没打上）" % blueprint_id)
		return
	apply_blueprint_meta(body, lay)


## 一件船体件的定义。`passable` 决定它是地板还是墙，其余参数两边共用。
static func _make_def(id: StringName, cfg: Dictionary, wh: Vector2, passable: bool) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = id
	d.hull = true
	# 外装甲一律是炮基座（§25.11 ⑦）：它带自己的正向，装进去的炮按基座正向求值。
	# 地板是甲板，不是基座。
	d.gun_mount = not passable
	d.no_collision = passable
	d.polygon = ModuleDef.make_rect(wh.x, wh.y)
	d.material = StringName(cfg.get("material", "frame" if passable else "armor"))
	d.color = ArtifactMaterialsScript.color(d.material)
	# 墙的抓地 = 母舰的摩擦权威（力）。船体没有推进器，这一项只用来
	# 把"被打出来的那点速度"迅速吃掉——数值按"几乎不动"标定，不是手感参数。
	d.grip = float(cfg.get("grip", 0.0))
	return d


## 地板的非几何参数：豁免件不会被"面积 × 密度"覆盖，所以这三项按数据写。
static func _apply_floor_stats(d: ModuleDef, cfg: Dictionary) -> void:
	d.mass = float(cfg.get("mass", 8.0))
	d.hp = float(cfg.get("hp", 260.0))
	d.surface_grip = float(cfg.get("surface_grip", 900.0))


## 每条边要装炮的分段下标：把 `per_side` 门炮均分到这条边上（0 = 不装）。
## `skip` 是门洞拆掉的那些段——炮位只在剩下的段里挑，否则炮会浮在门口的空气里。
## 用"段中心均分"而不是随机：船壳是数据生成的，炮位必须每次都一样。
static func _gun_indices(count: int, per_side: int, skip: Dictionary) -> Array:
	var out: Array = []
	if per_side <= 0 or count <= 0:
		return out
	var avail: Array = []
	for i in count:
		if not skip.has(i):
			avail.append(i)
	if avail.is_empty():
		return out
	var n := mini(per_side, avail.size())
	for k in n:
		var at := mini(avail.size() - 1, int(floor(float(avail.size()) * (float(k) + 0.5) / float(n))))
		out.append(avail[at])
	return out


## 每一门炮都要**独立一份定义**：定义上的 ability 实例是共享的，
## 四门炮共用一份 → 冷却与锁定目标会串成一份（§25.11 ④ 的"能力留在它自己身上"）。
static func _gun_def(id: StringName) -> ModuleDef:
	return ModuleDefs.get_module(id)
