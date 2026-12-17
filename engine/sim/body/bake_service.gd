class_name BakeService
extends RefCounted

## 烘焙服务。输入是"一个连通分量"的模块清单，产出一个 AssemblyBody。
## 现阶段 demo 里所有分量都是单模块，连通性/对接尚未接入；
## 接入对接时在这里加"先加边 → 重算连通分量 → 每分量整体重烘"。

## 船体件的运行时类（墙/地板合一，见 DESIGN §25.11）。用 preload 而不是 class_name：
## 新文件在 headless 首次运行时可能还不在全局类缓存里。
const HullArtifactScript = preload("res://engine/sim/body/hull_artifact.gd")
## 炮基座：外装甲，带自己的正向（§25.11 ⑦）。
const HullGunMountScript = preload("res://engine/sim/body/hull_gun_mount.gd")
## 绘制层级表：装配体的层号只在这里读一次（见文件头）。
const DrawLayers = preload("res://engine/view/draw_layers.gd")

var host: Node
var bus = null
var nature = null
var lifecycle = null
## 玩家槽位表：新刚体要能沿逻辑树查"根核心绑了哪个槽位"（默认输入源）。
var players = null

var _next_uid := 1


func _init(p_host: Node) -> void:
	host = p_host


func make_module(def: ModuleDef, faction := Types.Faction.NEUTRAL) -> ArtifactModule:
	# 材质物理模型：质量/装甲/血量由"材质密度 × 多边形面积"统一推出（DESIGN §22）。
	# 必须赶在 ArtifactModule.new 之前——它在构造时就把 def.hp 抄成运行时血量。
	def.apply_physical_model()
	var m: ArtifactModule
	if def.gun_mount:
		m = HullGunMountScript.new(def, _next_uid)
	elif def.hull:
		m = HullArtifactScript.new(def, _next_uid)
	else:
		m = ArtifactModule.new(def, _next_uid)
	_next_uid += 1
	m.faction = faction
	return m


## specs: [{ "def": ModuleDef, "xform": Transform2D, "faction": int,
##           "forward": Vector2, "contain": ModuleDef }]
## `forward` 可选：炮基座的正向（装配体局部）。**必须早于 `contain` 生效**——
## 被装件的位姿是按基座正向对齐的。
## `contain` 可选：船体墙里装的那一件（DESIGN §25.11 ④⑦）。
func spawn_component(specs: Array) -> AssemblyBody:
	var body := AssemblyBody.new()
	body.nature = nature
	body.bus = bus
	body.lifecycle = lifecycle
	body.players = players
	var mods: Array = []
	for spec in specs:
		var def: ModuleDef = spec["def"]
		var m := make_module(def, spec.get("faction", Types.Faction.NEUTRAL))
		m.local_xform = spec.get("xform", Transform2D.IDENTITY)
		if spec.has("forward") and m is HullGunMountScript:
			m.set_mount_forward(spec["forward"])
		# 被装件由宿主代理，不进 mods：不计质量、不生成形状、不参与动力学。
		if spec.has("contain") and spec["contain"] != null and m is HullArtifactScript:
			m.set_contain(make_module(spec["contain"], spec.get("faction", Types.Faction.NEUTRAL)))
		mods.append(m)
	# 建造约束：单模块必须关于前向轴对称，发力点强制在质心
	if mods.size() == 1:
		var err: String = mods[0].def.layout_error()
		if err != "":
			push_error("单模块布局不合法 [%s]：%s" % [mods[0].def.id, err])
	host.add_child(body)
	body.bake(mods)
	# 绘制层号在这里一次定死：**所有装配体都从这条路生成**（玩家车、NPC、编队随队车、
	# 靶子、平台、子弹），所以没有哪条生成路径会"漏设"而被画到别人下面。
	# 弹体单独一档：它要飞过车顶，不能被任何载具挡住（见 `draw_layers.gd`）。
	var layer := DrawLayers.ARTIFACT
	for m in mods:
		if m.def != null and m.def.ballistic:
			layer = DrawLayers.BULLET
			break
	DrawLayers.apply(body, layer)
	# **构建即对接**：一次 spawn 出多块，等于把这几块当场焊成一台车。
	# 对接会留下 links（物理邻接），构建也必须留——否则它们在逻辑上是各自独立的树
	# （根的 parent = null），配对/接管/信号全都上溯不到同一个根。
	if mods.size() > 1:
		_link_touching(body)
	for m in mods:
		if bus != null:
			bus.module_spawned.emit(m)
	return body


## 把同刚体内**物理相邻**的模块两两连成 links。
## 判定用几何而不是"调用方记得连哪两条"：多边形相交，或最小间距 ≤ 1px
## （真正对接是边贴边，交集为空但间距为 0，所以必须补距离判据）。
## 这不是启发式补丁，而是"对接产生 link"这条规则在构建期的同一件事。
func _link_touching(body: AssemblyBody) -> void:
	var mods: Array = body.modules
	var added := false
	for i in mods.size():
		for j in range(i + 1, mods.size()):
			if _linked(mods[i], mods[j]):
				continue
			if not _polys_touch(mods[i], mods[j]):
				continue
			mods[i].links.append(weakref(mods[j]))
			mods[j].links.append(weakref(mods[i]))
			added = true
	if added:
		body.refresh_links()


func _linked(a, b) -> bool:
	for w in a.links:
		var n = w.get_ref()
		if n == b:
			return true
	return false


## 模块占位多边形（刚体局部坐标）。spawn 时整台车还没摆到世界位置，
## 用局部坐标判相交与用世界坐标等价，且不受 global_position 是否已赋值影响。
func _module_poly(m) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in m.def.polygon:
		out.append(m.local_xform * p)
	return out


func _polys_touch(a, b) -> bool:
	var pa: PackedVector2Array = _module_poly(a)
	var pb: PackedVector2Array = _module_poly(b)
	if pa.size() < 3 or pb.size() < 3:
		return false
	if not Geometry2D.intersect_polygons(pa, pb).is_empty():
		return true
	return _poly_distance(pa, pb) <= 1.0


## 两个凸多边形的最小间距（顶点对边逐条求距离；顶点数很少，够用）。
func _poly_distance(pa: PackedVector2Array, pb: PackedVector2Array) -> float:
	var best := INF
	for i in pa.size():
		best = minf(best, _point_poly_distance(pa[i], pb))
	for j in pb.size():
		best = minf(best, _point_poly_distance(pb[j], pa))
	return best


func _point_poly_distance(p: Vector2, poly: PackedVector2Array) -> float:
	var best := INF
	var n := poly.size()
	for i in n:
		var q: Vector2 = Geometry2D.get_closest_point_to_segment(p, poly[i], poly[(i + 1) % n])
		best = minf(best, p.distance_to(q))
	return best


func _has_active_core(body) -> bool:
	for m in body.modules:
		if m.has_active_core():
			return true
	return false


## 分量里第一个活跃核心（强制对接时它就是那一组的"主人"）。没有就 null。
func _active_core_of(body):
	for m in body.modules:
		if m.def.is_core and m.is_live():
			return m
	return null


func _poly_centroid(poly: PackedVector2Array) -> Vector2:
	var c := Vector2.ZERO
	if poly.is_empty():
		return c
	for v in poly:
		c += v
	return c / float(poly.size())


## 合并时的对接位置：
## 1) 在两块的所有边里找最近的一对；2) 以对方那条边的中点为轴心，把对方整体转到两条边法线反向；
## 3) 再把中点平移到重合。这样对接边共线贴合，而不是原样歪着挪过去。


## 合并两个装配体（集合运算 S₁ ∪ S₂）。
## host 是宿主，必须有活跃核心；other 默认必须没有活跃核心——
## 两边各有活跃核心就是两台还在开的车，不能并成一台。
##
## `forced = true` 是**强制对接**（非合作对接）：允许对方还开着车，直接焊上来。
## 焊上来之后那一组模块仍沿 links 挂它自己的核心（B2 不建逻辑边）→ 它们在你车里但**不听你的**，
## 直到那个核心被禁用/打掉（`owner_root` 自动把它们算回本车）。
## 双方内部的相对几何与连接边全部保留，只在接缝处补一条边。
## 动量守恒在合并瞬间一次算完：线速度取质量加权，角速度取总角动量 / 合并后惯量。
func merge(host_body, other_body, forced := false, initiator = null, emp_dock := false) -> bool:
	if not is_instance_valid(host_body) or not is_instance_valid(other_body):
		return false
	if host_body == other_body or other_body.modules.is_empty():
		return false
	if not _has_active_core(host_body):
		return false
	if not forced and _has_active_core(other_body):
		return false
	# 强制对接要求对方有活核心：焊上来后它仍按 B2 做自己那棵树的根（不建逻辑边）。
	var usurper = _active_core_of(other_body)
	if forced and usurper == null:
		return false
	# 发起方核心必须**现在**取：下面会清空对方 modules，等 append 的时候已经取不到了
	var initiator_core = host_body.controller_module
	if initiator != null:
		initiator_core = _active_core_of(initiator)

	# 合并前的运动状态：对接护栏要用它当速度上限的基准
	var v_host_before: Vector2 = host_body.linear_velocity

	# 先摆正：把对方的对接边转到与宿主对接边共线、法线反向，再平移贴合。
	# 但散件常常就摆在墙根：直接摆正会把对方整体转/推进墙里，那一帧的重叠会被
	# 解算器当成穿透，给宿主一个巨大冲量——现象是"一对接就被甩飞并解体"。
	# 所以先预演摆正后的位姿：会插进墙里就放弃摆正，就地并进来（散件本来就在手边）。
	var seam := _best_edge_pair(host_body, other_body)
	if seam.is_empty():
		return false
	# 游离片段对接（C1）：被贴住的那块必须**溯源找不到活核心**。
	# EMP 只是把 parent 临时置空，所以被切断的下游自然满足这一条，
	# 不需要再单独认 emp_effect；判据与 game 层 `_orphan_dock_target` 必须一致。
	if emp_dock:
		var d = seam.get("donor_module")
		if d == null or not is_instance_valid(d):
			return false
		if other_body.signal_source(d) != null:
			return false
	var target_xf: Transform2D = _aligned_xform(other_body, seam)
	if _xform_blocked(host_body, other_body, target_xf):
		target_xf = other_body.global_transform
	# 对齐会把对方瞬间摆到"边贴边"，两块刚体的碰撞体在这一帧必然重叠。
	# 若对方还留在碰撞层里，解算器会把重叠当成穿透，给宿主一个巨大的分离冲量。
	# 对接是"并成一块"不是"撞在一起"，从这一刻起它就不该再参与碰撞；
	# 它会在本次调用末尾被释放。
	other_body.collision_layer = 0
	other_body.collision_mask = 0
	other_body.global_transform = target_xf

	var items: Array = []
	for m in host_body.modules:
		items.append(_world_item(host_body, m))
	var incoming: Array = other_body.modules.duplicate()
	for m in incoming:
		items.append(_world_item(other_body, m))

	var total_m := 0.0
	var com := Vector2.ZERO
	for it in items:
		var mass: float = it["m"].def.mass
		total_m += mass
		com += it["pos"] * mass
	total_m = maxf(total_m, 0.0001)
	com /= total_m

	var v_new := Vector2.ZERO
	for it in items:
		v_new += it["vel"] * float(it["m"].def.mass)
	v_new /= total_m

	# 角动量必须含轨道项 r × p，漏掉就会出现"合并瞬间凭空自转或停转"
	var inertia_new := 0.0
	var angular_momentum := 0.0
	for it in items:
		var mass: float = it["m"].def.mass
		var d: Vector2 = it["pos"] - com
		var i_self: float = AssemblyBody.polygon_inertia(mass, it["m"].def.polygon)
		inertia_new += i_self + mass * d.length_squared()
		angular_momentum += i_self * float(it["spin"])
		angular_momentum += mass * d.cross(it["vel"])
	var w_new: float = angular_momentum / maxf(inertia_new, 0.001)

	# 世界变换要在摘除归属前算好
	var inv: Transform2D = host_body.global_transform.affine_inverse()
	var world_xfs := {}
	for m in incoming:
		world_xfs[m] = other_body.global_transform * m.local_xform
		m.assembly = null
	# 对方车的接线不能丢：覆盖按模块 uid 记，整体搬过来。
	# 少了这一步，强制对接会把对方的信号源全部剪断（现象：焊上来/拆下去之后它不自己动了）。
	# 两端是否还在场交给 bake 末尾的 _prune_overrides 决定。
	var incoming_overrides: Dictionary = other_body.signal_overrides.duplicate()
	other_body.modules.clear()
	other_body.queue_free()

	host_body.linear_velocity = v_new
	host_body.angular_velocity = w_new
	# 护栏：合并瞬间碰撞形状与质心同时改写，解算器偶尔会把"新形状与场景的重叠"
	# 当成穿透，回敬一个巨大的分离速度（现象：按 F 后整车被甩飞并解体）。
	# 接下来 20 帧把速度/角速度钳在合并前的量级（留 80 px/s 余量），
	# 正常驾驶碰不到这个上限，只有异常冲量会被截断。
	host_body.dock_guard_speed = maxf(v_new.length(), v_host_before.length()) + 80.0
	host_body.dock_guard_spin = 4.0
	host_body.dock_guard_frames = 45
	for m in incoming:
		m.local_xform = inv * world_xfs[m]
		host_body.modules.append(m)
		m.assembly = host_body
		# B2：强制对接只做物理并入，不写任何逻辑指针——敌方核心仍是自己那棵树的根，
		# 组内模块沿 links 挂它下面（多源 BFS 现算），本车控制核心管不到它们。
		if forced:
			continue
		# 接入后继承载具的输入组：野外散件初始不接输入，接上控制 hub 才开始读键
		if m.def.input_group == &"":
			var ref = host_body.get_reference_module()
			if ref != null:
				m.def.input_group = ref.def.input_group
	for k in incoming_overrides.keys():
		if not host_body.signal_overrides.has(k):
			host_body.signal_overrides[k] = incoming_overrides[k]
	# 接缝只补一条边（最近的一对模块），保证断口唯一。
	# 必须在 bake 之前补：逻辑树重建沿 links 走，边补晚了，刚并入的模块
	# 就赶不上这次重建——owner_root 失联，表现为"对接了却显示无输入信号"。
	var rest: Array = []
	for m in host_body.modules:
		if not incoming.has(m):
			rest.append(m)
	var pair: Array = _nearest_pair(rest, incoming)
	if pair.size() == 2:
		link(pair[0], pair[1])

	# EMP 断链对接：把游离树根（被 EMP 去父的 donor）挂到玩家对接模块（seam host）下，
	# bake 会按「跨物理根」把它保留为显式边；同时移除去父标记（不回放、不 UpdateParent）。
	# 可夺取候选（capture_scope）由 game 层在 merge 后按物理邻接 frontier 计算。
	if emp_dock:
		var emp_donor = seam.get("donor_module")
		emp_donor.connected_by = seam.get("host_module")
		emp_donor.detach_emp_effect()

	host_body.bake(host_body.modules)

	# 记下这次并进来的是"一整个集合"，解除时原样整组拆出去；
	# 同时记下发起方**核心模块**（不是刚体——发起方的刚体会在合并里被释放）。
	# 只有发起方能解掉这份对接；发起方核心被 disable 之后契约锁死。
	host_body.dock_groups.append(incoming.duplicate())
	host_body.dock_by.append(initiator_core)
	if emp_dock:
		# EMP 断链对接：游离树当场归我；可夺取候选（frontier）由 game 层在 merge 后补。
		host_body.capture_scope = []
		host_body.capture_anchor = seam.get("host_module")
	elif forced:
		# §16 D2 起手点不许跳：初始可夺候选 = 被贴住的那块敌方模块。
		host_body.capture_scope = [seam.get("donor_module")]
		# §16 D4：同时记录攻方锚点（贴住对方的那块捕获模块）。夺取胜利时被夺模块
		# 挂到这个锚点下，而不是核心——打爆它才能让被夺模块失锚、按 A4 自愈抢回。
		host_body.capture_anchor = seam.get("host_module")
	return true


## 某模块在世界系下的位置 / 速度 / 自转。
## 刚体的 linear_velocity 是质心速度，所以求偏置模块速度时旋转中心必须取质心，
## 取原点会让合并与分裂的动量都不守恒。
func _world_item(body, m) -> Dictionary:
	var com_world: Vector2 = body.global_transform * body.center_of_mass
	var wp: Vector2 = body.global_transform * m.centroid_local()
	var r: Vector2 = wp - com_world
	return {
		"m": m,
		"pos": wp,
		"vel": body.linear_velocity + body.angular_velocity * Vector2(-r.y, r.x),
		"spin": body.angular_velocity,
	}


## 找两块之间最近的一对边。外法线用"质心指向边中点"，避免受顶点绕向影响。
## 返回的两条边中点在对接后被摆到同一点、法线反向，于是对接边共线贴合。
func _best_edge_pair(host_body, other_body) -> Dictionary:
	var best := INF
	var res := {}
	for hm in host_body.modules:
		var hp: PackedVector2Array = hm.def.polygon
		var hxf: Transform2D = host_body.global_transform * hm.local_xform
		var hc: Vector2 = _poly_centroid(hp)
		for i in hp.size():
			var i2: int = (i + 1) % hp.size()
			var a: Vector2 = hxf * hp[i]
			var b: Vector2 = hxf * hp[i2]
			var hmid: Vector2 = (a + b) * 0.5
			var hn: Vector2 = hxf.basis_xform((hp[i] + hp[i2]) * 0.5 - hc).normalized()
			for om in other_body.modules:
				var op: PackedVector2Array = om.def.polygon
				var oxf: Transform2D = other_body.global_transform * om.local_xform
				var oc: Vector2 = _poly_centroid(op)
				for j in op.size():
					var j2: int = (j + 1) % op.size()
					var d0: Vector2 = oxf * op[j]
					var d1: Vector2 = oxf * op[j2]
					var dmid: Vector2 = (d0 + d1) * 0.5
					var dist: float = hmid.distance_to(dmid)
					if dist < best:
						best = dist
						res = {
							"host_mid": hmid,
							"host_norm": hn,
							"host_module": hm,
							"donor_mid": dmid,
							"donor_norm": oxf.basis_xform((op[j] + op[j2]) * 0.5 - oc).normalized(),
							"donor_module": om,
						}
	return res


## 强制对接的资格：**接触边必须落在捕获模块自己的空闲面上**。
## 接口长在模块表面——车上装了捕获模块，不代表别的模块也能去焊有主刚体：
## 把机身凑上去是不行的，必须让捕获模块那一面露出来、由它去贴。
func can_force_dock(host_body, other_body) -> bool:
	var seam := _best_edge_pair(host_body, other_body)
	if not seam.is_empty() and _is_capture_module(seam.get("host_module")):
		return true
	# 捕获模块不一定是**最靠近**的那条边（比如它装在车顶）：只要它自己贴到了对方，也算对准。
	return _capture_in_contact(host_body, other_body)


func _is_capture_module(m) -> bool:
	if m == null:
		return false
	for ab in m.def.abilities:
		if ab is Abilities.Capture:
			return true
	return false


## 捕获模块自己的多边形有没有贴到对方（边中点间距 ≤ 20px，够区分"贴着"和"隔着一块车身"）。
func _capture_in_contact(host_body, other_body) -> bool:
	var eps := 20.0
	for hm in host_body.modules:
		if not _is_capture_module(hm):
			continue
		var hxf: Transform2D = host_body.global_transform * hm.local_xform
		var hp: PackedVector2Array = hm.def.polygon
		for i in hp.size():
			var a: Vector2 = hxf * hp[i]
			var b: Vector2 = hxf * hp[(i + 1) % hp.size()]
			var hmid: Vector2 = (a + b) * 0.5
			for om in other_body.modules:
				var oxf: Transform2D = other_body.global_transform * om.local_xform
				var op: PackedVector2Array = om.def.polygon
				for j in op.size():
					var c: Vector2 = oxf * op[j]
					var d: Vector2 = oxf * op[(j + 1) % op.size()]
					if hmid.distance_to((c + d) * 0.5) <= eps:
						return true
	return false


## 预演摆正后的位姿：以 donor 那条对接边的中点为轴心旋转，使两条边面对面，
## 再把中点平移到与 host 中点重合。（只算，不写回刚体）
func _aligned_xform(other_body, seam: Dictionary) -> Transform2D:
	var p: Vector2 = seam["donor_mid"]
	var rot: float = wrapf((-seam["host_norm"]).angle() - seam["donor_norm"].angle(), -PI, PI)
	var rb := Transform2D(rot, Vector2.ZERO)
	var pivot := Transform2D(rot, p - rb.basis_xform(p))
	var t: Transform2D = pivot * other_body.global_transform
	return Transform2D(t.get_rotation(), t.origin + (seam["host_mid"] - p))


## 摆正后的位姿会不会插进静态地形（墙）。只查墙层：矮障碍本来就允许压过。
## 命中就说明"摆正会把自己塞进墙里"，这时宁可不对齐，就地合并。
func _xform_blocked(host_body, other_body, xf: Transform2D) -> bool:
	var space: PhysicsDirectSpaceState2D = host_body.get_world_2d().direct_space_state
	var params := PhysicsShapeQueryParameters2D.new()
	params.collision_mask = Types.LAYER_NATURE
	params.exclude = [host_body.get_rid(), other_body.get_rid()]
	for m in other_body.modules:
		var shape := ConvexPolygonShape2D.new()
		shape.points = m.def.polygon
		params.shape = shape
		params.transform = xf * m.local_xform
		if not space.intersect_shape(params, 1).is_empty():
			return true
	return false


## 两组模块之间最近的一对（按质心距离），用于接缝补边
func _nearest_pair(a_list: Array, b_list: Array) -> Array:
	var best := INF
	var pair: Array = []
	for a in a_list:
		var pa := _centroid_world(a)
		for b in b_list:
			var pb := _centroid_world(b)
			var d: float = pa.distance_to(pb)
			if d < best:
				best = d
				pair = [a, b]
	return pair


func _centroid_world(m) -> Vector2:
	if m.assembly == null:
		return Vector2.ZERO
	return m.assembly.global_transform * m.centroid_local()


## 解除对接：把"最近一次合并进来的整组"拆成一个独立刚体并返回。
## 单模块装配体就是长度 1 的组，所以这里只有一条路径，不区分单/多模块。
## 组内相对位置保持不变；速度取该组质心处的刚体速度 v_C + ω × r。
func undock_last(body) -> AssemblyBody:
	if not is_instance_valid(body) or body.dock_groups.is_empty():
		return null
	var group: Array = body.dock_groups.back()
	body.dock_groups.pop_back()
	if not body.dock_by.is_empty():
		body.dock_by.pop_back()
	# 组内成员可能已经有被打没的，只拆还在本刚体里的那些
	group = group.filter(func(m): return is_instance_valid(m) and body.modules.has(m))
	if group.is_empty() or body.modules.size() <= group.size():
		return null

	var com_world: Vector2 = body.global_transform * body.center_of_mass
	var world_xfs := {}
	var gc := Vector2.ZERO
	var total := 0.0
	for m in group:
		world_xfs[m] = body.global_transform * m.local_xform
		var mass: float = m.def.mass
		gc += (body.global_transform * m.centroid_local()) * mass
		total += mass
	gc /= maxf(total, 0.0001)
	var r_world: Vector2 = gc - com_world
	var v: Vector2 = body.linear_velocity + body.angular_velocity * Vector2(-r_world.y, r_world.x)
	var w: float = body.angular_velocity

	# 新刚体原点放在组质心、朝向沿用宿主：只做一次整体变换，组内相对几何不变
	var new_xf := Transform2D(body.global_transform.get_rotation(), gc)
	var inv: Transform2D = new_xf.affine_inverse()

	# 覆盖表要跟着这一组走：否则拆出去的自驱件会突然失去信号源（现象：解除对接后它不动了）。
	# 必须在这里抓，下面 body.bake 会把"源已经不在本体"的覆盖全剪掉。
	var group_uids := {}
	for m in group:
		group_uids[m.uid] = true
	var group_overrides := {}
	for k in body.signal_overrides.keys():
		var uid := int(String(k).split(":")[0])
		if group_uids.has(uid):
			group_overrides[k] = body.signal_overrides[k]
	for m in group:
		body.modules.erase(m)
		body.dock_order.erase(m)
		m.assembly = null
		m.local_xform = inv * world_xfs[m]
	# 接缝边必须断开：解除之后两侧不该还连着
	_unlink_seam(group)
	body.bake(body.modules)

	var nb := AssemblyBody.new()
	nb.nature = nature
	nb.bus = bus
	nb.lifecycle = lifecycle
	nb.players = players
	host.add_child(nb)
	nb.global_transform = new_xf
	nb.linear_velocity = v
	nb.angular_velocity = w
	# 拆出去的那一组如果自己带核心（强制对接进来的敌方件），它就得听自己的核心：
	# 否则 `controller_module` 会退化成"uid 最小的那块"，整组在脱离后全是"不受控"。
	# 必须在 bake 之前设，bake 只在它为 null 时才兜底。
	var own_core = null
	for m in group:
		if m.is_live() and m.def.is_core:
			own_core = m
			break
	nb.controller_module = own_core
	nb.signal_overrides = group_overrides
	nb.bake(group)
	return nb


## 断开"组内 ↔ 组外"的边；组内部原有的边保留，它们以后还要能正确分裂
func _unlink_seam(group: Array) -> void:
	for m in group:
		var kept: Array = []
		for wr in m.links:
			var other = wr.get_ref()
			if other == null:
				continue
			if group.has(other):
				kept.append(wr)
			else:
				other.links = other.links.filter(func(x): return x.get_ref() != m)
		m.links = kept


## 记录一条连接边。连的是"模块与模块"，不是"刚体与刚体"：
## 打掉枢纽模块后要靠这张图判断分量会裂成几块。
## 用弱引用存：模块之间互相强引用会形成引用环，RefCounted 永远不释放。
func link(a, b) -> void:
	if a == null or b == null or a == b:
		return
	# 幂等：构建期已按几何自动连过边，调用方再连一次不该产生重复邻接。
	if _linked(a, b):
		return
	a.links.append(weakref(b))
	b.links.append(weakref(a))
	# 连接图变了，逻辑树（connected_by）要跟着重建；只重建逻辑树，不重烘焙。
	# 两端已在同一块刚体上才需要；跨刚体的边由后续 merge / 无线配对统一处理。
	if a.assembly != null and a.assembly == b.assembly:
		a.assembly.refresh_links()


func _unlink(a) -> void:
	for w in a.links:
		var other = w.get_ref()
		if other != null:
			other.links = other.links.filter(func(x): return x.get_ref() != a)
	a.links.clear()


## 连接图上的连通分量（只在给定模块集合内计算）。
## `skip_a` / `skip_b` 是**预演用的假想断边**：算分量时假装 a↔b 那条边不存在，
## 但模块的 links 一个字都不改。装配间"先预演、后提交"就靠它（§26.12）。
func _components(mods: Array, skip_a = null, skip_b = null) -> Array:
	var alive := {}
	for m in mods:
		alive[m] = true
	var seen := {}
	var comps: Array = []
	for m in mods:
		if seen.has(m):
			continue
		var comp: Array = []
		var stack: Array = [m]
		seen[m] = true
		while not stack.is_empty():
			var cur = stack.pop_back()
			comp.append(cur)
			for w in cur.links:
				var n = w.get_ref()
				if n == null or not alive.has(n) or seen.has(n):
					continue
				if (cur == skip_a and n == skip_b) or (cur == skip_b and n == skip_a):
					continue
				seen[n] = true
				stack.append(n)
		comps.append(comp)
	return comps


## 模块被彻底打没：断边、按连接图重算分量。
## 只断成一块就常规重烘；断成多块就各自成为独立刚体（这就是"打割点"）。
func handle_module_destroyed(body, module) -> void:
	if not is_instance_valid(body) or not body.modules.has(module):
		return
	_unlink(module)
	module.assembly = null
	var rest: Array = []
	for m in body.modules:
		if m != module:
			rest.append(m)
	if rest.is_empty():
		body.modules.clear()
		if bus != null:
			bus.assembly_destroyed.emit(body)
		body.queue_free()
		return
	var comps: Array = _components(rest)
	if comps.size() <= 1:
		body.remove_module(module)
		return
	body.modules.erase(module)
	_split_components(body, comps)


## 把原刚体按分量拆开：原节点留给含控制器的那一块，其余新建。
## 每块继承 v = v_C + ω × r，角速度沿用，动量守恒。
## 返回**全部**拆出来的刚体（含原节点那一块，保证调用方拿得到"分裂后的两台车"）。
func _split_components(body, comps: Array) -> Array:
	var w: float = body.angular_velocity
	var com_world: Vector2 = body.global_transform * body.center_of_mass
	var base_v: Vector2 = body.linear_velocity
	var world_xfs := {}
	for m in body.modules:
		world_xfs[m] = body.global_transform * m.local_xform

	var infos: Array = []
	for comp in comps:
		var mass := 0.0
		var c := Vector2.ZERO
		for m in comp:
			mass += m.def.mass
			c += world_xfs[m].origin * m.def.mass
		c /= maxf(mass, 0.0001)
		var r: Vector2 = c - com_world
		infos.append({"mods": comp, "pos": c, "v": base_v + w * Vector2(-r.y, r.x)})

	var keep := 0
	for i in infos.size():
		if infos[i]["mods"].has(body.controller_module):
			keep = i
			break

	var out: Array = []
	for i in infos.size():
		var info = infos[i]
		if i == keep:
			body.modules.clear()
			body.global_position = info["pos"]
			body.linear_velocity = info["v"]
			body.angular_velocity = w
			for m in info["mods"]:
				m.local_xform = body.global_transform.affine_inverse() * world_xfs[m]
				body.modules.append(m)
			body.bake(body.modules)
			out.append(body)
		else:
			var nb := AssemblyBody.new()
			nb.nature = nature
			nb.bus = bus
			nb.lifecycle = lifecycle
			nb.players = players
			# 信号绑定跟着模块走：两端在同一分量里才保留，bake 时会自动剪掉跨分量的
			nb.signal_overrides = body.signal_overrides.duplicate(true)
			host.add_child(nb)
			nb.global_position = info["pos"]
			nb.linear_velocity = info["v"]
			nb.angular_velocity = w
			for m in info["mods"]:
				m.local_xform = nb.global_transform.affine_inverse() * world_xfs[m]
			# 拆出去的那一块如果自己有活核心，它就得听自己的核心（与 `undock_last` 同口径）：
			# 否则 `controller_module` 会退化成"uid 最小的那块"，整块在脱离后全是"不受控"。
			# 必须在 bake 之前设，bake 只在它为 null 时才兜底。
			nb.controller_module = _first_live_core(info["mods"])
			nb.bake(info["mods"])
			if bus != null:
				bus.assembly_spawned.emit(nb)
			out.append(nb)
	return out


## 主动按接缝分裂（装配间 P9，DESIGN §26.12）：在 `module_a ↔ module_b` 这条接缝上
## 一次切成两台。**唯一的前置条件**是"这条边是真实接缝且是割点"——
## 切开后两侧各自还是个装配体就够了，**不要求每侧有核心**（用户 2026-12-17 改）：
## 切出来的可能是一块没驾驶舱、也没无线模块的无人机裸块，它照样进舰队，
## 只是打上"不能出击"的记号（判据在 `player_fleet.can_deploy()`，与分裂无关）。
##
## "回退"不是"先拆再合"：`_components()` 是纯计算，这里先按"假想断开这条边"预演分量，
## 校验通过之后才真的断边 + 重烘焙。校验不过只返回原因，**一个模块都不动**。
##
## 返回 `{ok, reason, parts, cores, deployable, bodies}`：
##   parts      = 预演出的分量（每项一份模块数组），界面拿它做"点一下预览两块"；
##   cores      = 每个分量里的核心数（与 parts 一一对应，**只作信息**，不再是门槛）；
##   deployable = 每个分量能不能出击（有活核或有活无线模块），界面据此标感叹号；
##   bodies     = 分裂后的刚体（成功时至少两台，含原节点那一块）。
func split_at(body, module_a, module_b) -> Dictionary:
	var pre: Dictionary = preview_split(body, module_a, module_b)
	if not bool(pre["ok"]):
		return pre

	# 校验过了才动：只断这一条边。两侧**内部**的邻接原样保留，那不是接缝。
	_unlink_pair(module_a, module_b)
	var bodies: Array = _split_components(body, pre["parts"])
	# 分裂结果就是两台独立载具：合并历史（按组解除对接）与夺取候选到此作废，
	# 否则下次解除对接会去找已经不在本体的模块。
	for b in bodies:
		b.dock_groups.clear()
		b.dock_by.clear()
		b.capture_scope.clear()
		b.capture_anchor = null
	return {"ok": true, "reason": "", "parts": pre["parts"], "cores": pre["cores"],
		"deployable": pre["deployable"], "bodies": bodies}


## 只预演、不提交（装配间的"点一下预览"）：**一个模块都不动**，links 也一个字不改。
## 返回 `{ok, reason, parts, cores, deployable}`。UI 拿它对每条接缝判断"能不能切、
## 两侧各几块几核、切开后那半台能不能出击"。
func preview_split(body, module_a, module_b) -> Dictionary:
	if not is_instance_valid(body):
		return _split_refuse("装配体不存在")
	if module_a == null or module_b == null or module_a == module_b:
		return _split_refuse("请点接缝两侧的两块模块")
	if not body.modules.has(module_a) or not body.modules.has(module_b):
		return _split_refuse("这两块不在同一台装配体上")
	# 接缝必须是**真实存在**的一条物理邻接边：两块只是挨着、没有边，那不算接缝
	if not _linked(module_a, module_b):
		return _split_refuse("这两块之间没有物理邻接边（不是接缝）")

	var comps: Array = _components(body.modules, module_a, module_b)
	if comps.size() <= 1:
		return _split_refuse("这条接缝不是割点：断开后两侧还连着别的路", comps, [])
	var cores: Array = []
	var deployable: Array = []
	for comp in comps:
		var n := 0
		var remote := false
		for m in comp:
			# 核数只作信息：DISABLED / WRECK 的核心同样是核（§26.12）
			if m.def.is_core and m.state != Types.State.DESTROYED:
				n += 1
			# 能出击的另一条路：活无线模块（母舰、无人平台都是这么开的）
			if m.def.bank_size > 0 and m.is_live():
				remote = true
		cores.append(n)
		deployable.append(n > 0 or remote)
	return {"ok": true, "reason": "", "parts": comps, "cores": cores, "deployable": deployable}


## 这台装配体上的所有接缝（相邻模块对，每对只出现一次）。
## UI 把每条画成一个可点的"对接口"；能不能切由 `preview_split()` 当场判。
func seams(body) -> Array:
	var out: Array = []
	if not is_instance_valid(body):
		return out
	for a in body.modules:
		for w in a.links:
			var b = w.get_ref()
			if b == null or not body.modules.has(b):
				continue
			# 每对只收一次：按 uid 定一侧（uid 是创建顺序，稳定且唯一）
			if a.uid > b.uid:
				continue
			out.append({"a": a, "b": b})
	return out


func _split_refuse(reason: String, parts: Array = [], cores: Array = []) -> Dictionary:
	return {"ok": false, "reason": reason, "parts": parts, "cores": cores,
		"deployable": [], "bodies": []}


## 只断 a↔b 这一条边（两边其余邻接不动）。`_unlink(a)` 会把 a 的所有边都清掉，不能拿来用。
func _unlink_pair(a, b) -> void:
	a.links = a.links.filter(func(x): return x.get_ref() != b)
	b.links = b.links.filter(func(x): return x.get_ref() != a)


## 一组模块里的第一颗**活**核心（拆出去的那一半自己得有个"主人"）。
## 没有活核心返回 null——DISABLED 的核心不产生控制权，不能拿来当 controller。
func _first_live_core(mods: Array):
	for m in mods:
		if m.def.is_core and m.is_live():
			return m
	return null


## 结构断裂后的分裂由 handle_module_destroyed 负责。
## 失去核心**不再**拆散装配体：整块保持连在一起，只是失控、可被有核的一方对接。
