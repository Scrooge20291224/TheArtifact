class_name BakeService
extends RefCounted

## 烘焙服务。输入是"一个连通分量"的模块清单，产出一个 AssemblyBody。
## 现阶段 demo 里所有分量都是单模块，连通性/对接尚未接入；
## 接入对接时在这里加"先加边 → 重算连通分量 → 每分量整体重烘"。

var host: Node
var bus = null
var nature = null
var lifecycle = null

var _next_uid := 1


func _init(p_host: Node) -> void:
	host = p_host


func make_module(def: ModuleDef, faction := Types.Faction.NEUTRAL) -> ArtifactModule:
	var m := ArtifactModule.new(def, _next_uid)
	_next_uid += 1
	m.faction = faction
	return m


## specs: [{ "def": ModuleDef, "xform": Transform2D, "faction": int }]
func spawn_component(specs: Array) -> AssemblyBody:
	var body := AssemblyBody.new()
	body.nature = nature
	body.bus = bus
	body.lifecycle = lifecycle
	var mods: Array = []
	for spec in specs:
		var def: ModuleDef = spec["def"]
		var m := make_module(def, spec.get("faction", Types.Faction.NEUTRAL))
		m.local_xform = spec.get("xform", Transform2D.IDENTITY)
		mods.append(m)
	# 建造约束：单模块必须关于前向轴对称，发力点强制在质心
	if mods.size() == 1:
		var err: String = mods[0].def.layout_error()
		if err != "":
			push_error("单模块布局不合法 [%s]：%s" % [mods[0].def.id, err])
	host.add_child(body)
	body.bake(mods)
	for m in mods:
		if bus != null:
			bus.module_spawned.emit(m)
	return body


func _has_active_core(body) -> bool:
	for m in body.modules:
		if m.has_active_core():
			return true
	return false


func _poly_centroid(poly: PackedVector2Array) -> Vector2:
	var c := Vector2.ZERO
	if poly.is_empty():
		return c
	for v in poly:
		c += v
	return c / float(poly.size())


## 对接对齐：在 host 的所有边与 donor 的所有边里找最近的一对，
## 把 donor 那条边贴合到 host 那条边上（面对面，方向相反）。
## 拼出来的形状天然贴边，不需要手工指定吸附偏移。
## 当前假设 donor 是单模块分量（local_xform 为单位变换），多模块 donor 需扩展。
func find_dock_transform(host_body, module) -> Transform2D:
	var donor_body = module.assembly
	if donor_body != null and not is_instance_valid(donor_body):
		donor_body = null
	var donor_xf: Transform2D = donor_body.global_transform if donor_body != null else Transform2D.IDENTITY

	var dh: PackedVector2Array = module.def.polygon
	var best := INF
	var ha := Vector2.ZERO
	var hb := Vector2.ZERO
	var h_norm := Vector2.ZERO
	var d_norm := Vector2.ZERO
	var donor_local_mid := Vector2.ZERO

	var dc: Vector2 = _poly_centroid(dh)
	for hm in host_body.modules:
		var hp: PackedVector2Array = hm.def.polygon
		var hxf: Transform2D = host_body.global_transform * hm.local_xform
		var hc: Vector2 = _poly_centroid(hp)
		for i in hp.size():
			var i2: int = (i + 1) % hp.size()
			var a: Vector2 = hxf * hp[i]
			var b: Vector2 = hxf * hp[i2]
			var hmid: Vector2 = (a + b) * 0.5
			# 外法线用"质心指向边中点"，避免受顶点绕向影响
			var hn: Vector2 = hxf.basis_xform(((hp[i] + hp[i2]) * 0.5 - hc).normalized()).normalized()
			for j in dh.size():
				var j2: int = (j + 1) % dh.size()
				var d0: Vector2 = donor_xf * dh[j]
				var d1: Vector2 = donor_xf * dh[j2]
				var dist: float = hmid.distance_to((d0 + d1) * 0.5)
				if dist < best:
					best = dist
					ha = a
					hb = b
					h_norm = hn
					d_norm = donor_xf.basis_xform(((dh[j] + dh[j2]) * 0.5 - dc).normalized()).normalized()
					donor_local_mid = (dh[j] + dh[j2]) * 0.5

	if best == INF:
		return Transform2D(0.0, Vector2(46.0, 0.0))

	# 外法线相对（面对面），两块才会肩并肩而不是互相插入
	var rot: float = wrapf((-h_norm).angle() - d_norm.angle(), -PI, PI)
	var host_mid: Vector2 = (ha + hb) * 0.5
	var new_rot: float = donor_xf.get_rotation() + rot
	var new_basis := Transform2D(new_rot, Vector2.ZERO)
	var new_origin: Vector2 = host_mid - new_basis * donor_local_mid
	var new_world := Transform2D(new_rot, new_origin)
	return host_body.global_transform.affine_inverse() * new_world


## 对接：把一个外部模块并入 host。
## 动量守恒在合并瞬间一次算完：线速度取质量加权，角速度取总角动量 / 合并后惯量。
## 关键是角动量必须含轨道项 r × p，漏掉就会出现"合并瞬间凭空自转或停转"。
func dock(host_body, module, local_xform = null) -> bool:
	if not is_instance_valid(host_body) or module == null:
		return false
	# 前置检查：发起方必须连到活跃核心
	if not _has_active_core(host_body):
		return false
	var donor = module.assembly
	if donor != null and not is_instance_valid(donor):
		donor = null
	if local_xform == null:
		local_xform = find_dock_transform(host_body, module)

	var items: Array = []
	# 刚体的 linear_velocity 是质心速度，所以求各模块速度时旋转中心必须取质心，
	# 取原点会让偏置模块的速度算错，合并/分裂的动量都不守恒。
	var com_world: Vector2 = host_body.global_transform * host_body.center_of_mass
	for m in host_body.modules:
		var wp: Vector2 = host_body.global_transform * m.centroid_local()
		var r: Vector2 = wp - com_world
		var v: Vector2 = host_body.linear_velocity + host_body.angular_velocity * Vector2(-r.y, r.x)
		items.append({"m": m, "pos": wp, "vel": v, "spin": host_body.angular_velocity})
	var wp2: Vector2 = host_body.global_transform * local_xform.origin
	var v2 := Vector2.ZERO
	var spin2 := 0.0
	if donor != null:
		v2 = donor.linear_velocity
		spin2 = donor.angular_velocity
	items.append({"m": module, "pos": wp2, "vel": v2, "spin": spin2})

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

	# 模块对象跨烘焙存活：只解除原刚体归属，不析构
	if donor != null:
		donor.modules.erase(module)
		if donor.modules.is_empty():
			donor.queue_free()
		else:
			donor.bake(donor.modules)

	host_body.linear_velocity = v_new
	host_body.angular_velocity = w_new
	host_body.add_module(module, local_xform)
	# 接入后继承载具的输入组：野外散件初始是"不接输入"，接上控制 hub 才开始读键。
	# 这只决定"接不接输入"，读哪些键仍由模块自己的通道定义写死，对接不改绑定。
	if module.def.input_group == &"":
		var ref = host_body.get_reference_module()
		if ref != null:
			module.def.input_group = ref.def.input_group
	return true


## 解除对接：把一个模块拆成独立刚体，速度 = v_C + ω × r。
func undock(body, module) -> AssemblyBody:
	if not is_instance_valid(body) or module == null:
		return null
	if body.modules.size() <= 1:
		return null
	var com_world: Vector2 = body.global_transform * body.center_of_mass
	var r_world: Vector2 = (body.global_transform * module.centroid_local()) - com_world
	var v: Vector2 = body.linear_velocity + body.angular_velocity * Vector2(-r_world.y, r_world.x)
	var w: float = body.angular_velocity
	var world_xf: Transform2D = body.global_transform * module.local_xform

	body.remove_module(module)

	var nb := AssemblyBody.new()
	nb.nature = nature
	nb.bus = bus
	nb.lifecycle = lifecycle
	host.add_child(nb)
	nb.global_transform = world_xf
	module.local_xform = Transform2D.IDENTITY
	nb.linear_velocity = v
	nb.angular_velocity = w
	nb.bake([module])
	return nb


## 生存检查：分量内没有活跃核心就整块析构。只在拓扑变化后调用。
func check_survival(body) -> void:
	if not is_instance_valid(body):
		return
	if _has_active_core(body):
		return
	if lifecycle != null:
		lifecycle.destroy(body)
