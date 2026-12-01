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
	# 记一条连接边：接到离它最近的 host 模块上，割点判定依赖这张图
	var anchor = _nearest_module(host_body, module)
	if anchor != null:
		link(anchor, module)
	# 接入后继承载具的输入组：野外散件初始是"不接输入"，接上控制 hub 才开始读键。
	# 这只决定"接不接输入"，读哪些键仍由模块自己的通道定义写死，对接不改绑定。
	if module.def.input_group == &"":
		var ref = host_body.get_reference_module()
		if ref != null:
			module.def.input_group = ref.def.input_group
	return true


## 接到 host 上之后，找离它最近的那块（按质心），作为连接边的另一端
func _nearest_module(host_body, module):
	var best = null
	var best_d := INF
	var c: Vector2 = module.centroid_local()
	for m in host_body.modules:
		if m == module:
			continue
		var d: float = m.centroid_local().distance_to(c)
		if d < best_d:
			best_d = d
			best = m
	return best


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


## 记录一条连接边。连的是"模块与模块"，不是"刚体与刚体"：
## 打掉枢纽模块后要靠这张图判断分量会裂成几块。
## 用弱引用存：模块之间互相强引用会形成引用环，RefCounted 永远不释放。
func link(a, b) -> void:
	if a == null or b == null or a == b:
		return
	a.links.append(weakref(b))
	b.links.append(weakref(a))


func _unlink(a) -> void:
	for w in a.links:
		var other = w.get_ref()
		if other != null:
			other.links = other.links.filter(func(x): return x.get_ref() != a)
	a.links.clear()


## 连接图上的连通分量（只在给定模块集合内计算）
func _components(mods: Array) -> Array:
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
				if n != null and alive.has(n) and not seen.has(n):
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
func _split_components(body, comps: Array) -> void:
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
		else:
			var nb := AssemblyBody.new()
			nb.nature = nature
			nb.bus = bus
			nb.lifecycle = lifecycle
			# 信号绑定跟着模块走：两端在同一分量里才保留，bake 时会自动剪掉跨分量的
			nb.signal_overrides = body.signal_overrides.duplicate(true)
			host.add_child(nb)
			nb.global_position = info["pos"]
			nb.linear_velocity = info["v"]
			nb.angular_velocity = w
			for m in info["mods"]:
				m.local_xform = nb.global_transform.affine_inverse() * world_xfs[m]
			nb.bake(info["mods"])
			if bus != null:
				bus.assembly_spawned.emit(nb)


## 控制权检查：分量里没有活跃核心就解体成散件。
## 注意是"解体"不是"析构"——模块对象、血量、归属全部保留，只是不再连在一起。
func check_control(body) -> void:
	if not is_instance_valid(body):
		return
	if body.has_active_core():
		return
	disassemble(body)


## 解体：把一个失控分量拆成若干单模块刚体。
## 每块继承 v = v_C + ω × r，角速度沿用原值，动量守恒。
func disassemble(body) -> void:
	if not is_instance_valid(body) or body.modules.size() <= 1:
		return
	var mods: Array = body.modules.duplicate()
	var com_world: Vector2 = body.global_transform * body.center_of_mass
	var entries: Array = []
	for m in mods:
		var world_xf: Transform2D = body.global_transform * m.local_xform
		var r: Vector2 = world_xf.origin - com_world
		var v: Vector2 = body.linear_velocity + body.angular_velocity * Vector2(-r.y, r.x)
		entries.append({"m": m, "xf": world_xf, "v": v})
	var w: float = body.angular_velocity

	# 先算完所有世界变换与速度，再拆原刚体，否则读不到原位置
	body.modules.clear()
	if bus != null:
		bus.assembly_disassembled.emit(body)
	body.queue_free()

	for e in entries:
		var nb := AssemblyBody.new()
		nb.nature = nature
		nb.bus = bus
		nb.lifecycle = lifecycle
		host.add_child(nb)
		nb.global_transform = e["xf"]
		e["m"].local_xform = Transform2D.IDENTITY
		nb.linear_velocity = e["v"]
		nb.angular_velocity = w
		nb.bake([e["m"]])
		if bus != null:
			bus.assembly_spawned.emit(nb)
