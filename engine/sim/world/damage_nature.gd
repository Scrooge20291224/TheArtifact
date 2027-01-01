class_name DamageNature
extends Area2D

## 伤害性 Nature：一片持续存在的伤害区域。
## 它只表达 Nature 的 damage 属性，没有 blocking / friction，
## 所以叠在地面上时不会改变通行与阻力（按属性独立的覆盖规则）。
##
## 爆炸 = 寿命极短的 DamageNature；
## 激光 = 由开火标志每帧维持的 DamageNature，停止开火立刻析构。
## 视觉统一交给 `net/fx.gd`（见 `_emit_fx`），本类不再自己画。
const Fx = preload("res://engine/net/view/fx.gd")

## 每秒伤害。持续伤害不走撞击分摊，直接按 dps × 时间扣血。
var dps := 0.0
## 冲击波：爆炸中心向外的总冲量（N·s），按距离平方衰减后施加给被波及的装配体。
## 0 表示纯伤害（激光、持续区域默认如此），不会推任何东西。
var impulse := 0.0
## 已经吃过冲击波的目标：同一次爆炸只推一次，避免按结算间隔反复推
var _pushed := {}
## 已经吃过爆炸伤害的墙：同一次爆炸只结算一次（否则 0.1s 一跳会把墙啃穿）
var _wall_hit := {}
## 寿命（秒），0 表示不限；激光用 0，靠来源模块的存活状态维持
var lifetime := 0.0
## 结算间隔：按固定步长扣血，避免每帧调用生命周期的开销
var interval := 0.1
## 排除的装配体（发射者自己）
var owner_assembly = null
	# 来源：模块还在、还活跃，这片区域才继续存在（激光用）
var source_body = null
## 来源模块。两个用途，同一条事实：激光用它做"还在开火吗"的存活判据，
## 爆炸用它记**伤害归属**（打出去的那块枪，在 `_detonate` 里从弹体抄过来）。
var source_module = null
var lifecycle = null
var color := Color(1.0, 0.55, 0.2, 0.22)
## 平面：继承弹体的 air_plane。爆炸只与同平面的目标结算，跨平面不伤。
var air_plane := false
## 遮挡标定：从爆心射向某模块的那条线上，每穿过一块装甲 > 0 的模块，
## 剂量份额就断崖下降 `armor / block_scale`。装甲 80 的板挡掉 0.4，
## 装甲 20 的蒙皮只挡 0.1——厚板能替内部挡炮，薄皮挡不住；叠两块厚板才接近全挡。
var block_scale := 200.0

## 线段型伤害区（激光）的两个端点，世界坐标。
## 被墙挡住时终点会被截断到墙最近的边上。
var origin := Vector2.ZERO
var end := Vector2.ZERO
## 剂量遮挡原点开关（2027-01-01 hitscan 伤害束）：true = 遮挡与排序从
## **束起点**（origin）算——穿透挂装甲值沿弹道结算；false（缺省）= 从节点
## 位置（爆炸 = 爆心、持续激光 = 束中点）算，历史行为不变。
var dose_origin_is_start := false
## 一次性预算（hitscan 伤害层，2027-01-01）：> 0 = 第一跳把这笔预算按
## 剂量份额一次打完并立刻析构，绕开 dps×dt 的帧量化（误差可达 ±10%）。
var instant_damage := 0.0
var _did_dose := false

## 剂量几何原点：爆炸/持续激光用节点位置，hitscan 伤害束用束起点。
func _dose_src() -> Vector2:
	return origin if dose_origin_is_start else global_position

var _age := 0.0
var _tick := 0.0
var _size := Vector2.ZERO
var _radius := 0.0
var _shape_node: CollisionShape2D = null


## 爆炸：一片寿命极短的圆形伤害区。
## air 继承弹体的平面：对空爆炸只伤空中目标，对地爆炸只伤地面目标。
static func explosion(
	parent: Node,
	at: Vector2,
	radius: float,
	p_dps: float,
	p_lifetime: float,
	p_lifecycle,
	air: bool = false,
	p_impulse: float = 0.0
) -> DamageNature:
	var d := make_explosion(at, radius, p_dps, p_lifetime, p_lifecycle, air, p_impulse)
	parent.add_child(d)
	return d


## 只构造、不入树。接触回调里不能直接建 Area2D，而"延后一帧"又不能挂在弹体自己身上
## （弹体可能在同一帧就被打没，延后调用会静默丢失），所以调用方拿到节点后
## 用 parent.call_deferred("add_child", d) 延后挂到"活得比弹体久"的父节点上。
static func make_explosion(
	at: Vector2,
	radius: float,
	p_dps: float,
	p_lifetime: float,
	p_lifecycle,
	air: bool = false,
	p_impulse: float = 0.0
) -> DamageNature:
	var d := DamageNature.new()
	d.dps = p_dps
	d.lifetime = p_lifetime
	d._radius = radius
	d.lifecycle = p_lifecycle
	d.air_plane = air
	d.impulse = p_impulse
	d.position = at
	var shape := CircleShape2D.new()
	shape.radius = radius
	d._add_shape(shape)
	return d


## 激光：一条长条伤害区，由发射者每帧更新位置与朝向
static func beam(parent: Node, p_dps: float, size: Vector2, p_lifecycle) -> DamageNature:
	var d := DamageNature.new()
	d.dps = p_dps
	d._size = size
	d.lifetime = 0.0
	d.lifecycle = p_lifecycle
	var shape := RectangleShape2D.new()
	shape.size = size
	d._add_shape(shape)
	parent.add_child(d)
	return d


func _ready() -> void:
	monitoring = true
	# 伤害区自己不参与任何碰撞解算，只负责"谁在我里面"。
	# 爆炸额外叠一层 NATURE：墙体不是装配体，得靠重叠体列表才找得到可破坏墙。
	var mask: int = Types.LAYER_AIR if air_plane else Types.LAYER_ARTIFACT
	if _radius > 0.0:
		mask |= Types.LAYER_NATURE
	collision_layer = 0
	collision_mask = mask
	queue_redraw()


func _add_shape(shape: Shape2D) -> void:
	var cs := CollisionShape2D.new()
	cs.shape = shape
	add_child(cs)
	_shape_node = cs


## 把这条伤害区重设为"从 origin 到 end 的一道线段"（激光用）。
## 端点由发射者算好（可能被墙截断），这里只负责摆正形状与绘制。
func set_segment(p_origin: Vector2, p_end: Vector2, width: float) -> void:
	origin = p_origin
	end = p_end
	var d := end - origin
	var len := maxf(d.length(), 1.0)
	_size = Vector2(len, width)
	global_position = origin + d * 0.5
	global_rotation = d.angle()
	if _shape_node != null and _shape_node.shape is RectangleShape2D:
		(_shape_node.shape as RectangleShape2D).size = _size
	queue_redraw()


## 本帧全部伤害区（爆炸 / 激光）的耗时（微秒），由 game.gd 的性能探针读走并清零。
## Area2D 的 `_physics_process` 是独立节点在跑，不经过 game.gd 的 `_physics_process`，
## 所以不单独计时，它的开销会全部落进"渲染及其它"这个黑盒里。
## 一次爆炸每 0.1s 要对所有重叠刚体的所有模块做遮挡计算（O(车×模块²)），
## 多台敌人同时开火、爆炸叠在一起时，这里是头号嫌疑。
static var frame_us := 0


func _physics_process(delta: float) -> void:
	var _t := Time.get_ticks_usec()
	_physics_tick(delta)
	frame_us += Time.get_ticks_usec() - _t


func _physics_tick(delta: float) -> void:
	_age += delta
	_emit_fx()
	if lifetime > 0.0 and _age >= lifetime:
		queue_free()
		return
	# 无伤害束（hitscan 轨迹层，2027-01-01）：只负责 _emit_fx 的视觉续命，
	# 剂量为 0 就别做重叠扫描——它一跳 0.1s 要对所有重叠刚体算遮挡，白烧。
	# 一次性预算束（hitscan 伤害层）不在此列：它 dps=0 但要结算一次预算。
	if dps <= 0.0 and instant_damage <= 0.0:
		return
	# 激光：来源模块解除对接或被打瘫，这片区域立刻消失
	if source_body != null:
		if not is_instance_valid(source_body) or source_module == null \
				or not source_body.modules.has(source_module) \
				or not source_module.is_active():
			queue_free()
			return
	_tick += delta
	# 墙按"这一发爆炸的总剂量"一次结算，不跟着 interval 走：
	# 爆炸寿命常常只有 0.1~0.2s，按间隔结算可能一次都轮不到。
	if _radius > 0.0 and impulse > 0.0:
		for bb in get_overlapping_bodies():
			if bb is NatureBlocker:
				_damage_wall(bb)
	if _tick < interval:
		return
	var dt := _tick
	_tick = 0.0
	# 一次收集：伤害目标与遮挡池都来自"和这片区域重叠的装配体"。
	# 遮挡是**跨装配体**的——挡在中间的那台会替后面那台吃掉一部分剂量；
	# 它自己被冲击波推过来砸到谁，是撞击结算的事（次生伤害），不在这里特判。
	var bodies: Array = []
	var pool: Array = []
	for bb in get_overlapping_bodies():
		if not (bb is AssemblyBody) or bb == owner_assembly:
			continue
		bodies.append(bb)
		for m in bb.modules:
			pool.append(m)
	# 按"到爆心的近表面距离"排序：近的先挡，份额掉到 0 就能立刻收工
	pool.sort_custom(_pool_nearer)
	for b in bodies:
		# 先推后伤：冲击波比伤害先到，而且目标可能在这一跳被打没，
		# 打没之后它的 step_physics 就不再跑，缓冲的冲量会被丢掉。
		_push_blast(b)
	if lifecycle == null:
		return
	# 预算：持续束 = dps × 累积 dt（帧量化，总量守恒）；一次性预算束
	# （hitscan 伤害层，2027-01-01）= instant_damage 原额，绕开帧量化，
	# "一跳打满预算"才精确。预算打完立刻析构，不许第二次结算。
	var budget := dps * dt
	var once := instant_damage > 0.0
	if once:
		if _did_dose:
			return
		_did_dose = true
		budget = instant_damage
	# 先算完全场份额、再统一结算：一边算一边扣血会让后算的模块看到已被削弱的遮挡者，
	# 跨装配体时结算顺序还会直接影响"谁挡谁"。
	var plan: Array = []
	for b in bodies:
		for m in b.modules.duplicate():
			var frac: float = _dose_fraction(b, m, pool)
			if frac > 0.0:
				plan.append([b, m, budget * frac])
	for e in plan:
		# 范围伤害：地板/船体对它的豁免与动能不同（§25.11 ③），所以要带类别。
		# 归属一并带下去：激光/炮弹打出来的伤害记在发光/开枪的那块模块上。
		lifecycle.damage(e[0], e[1], e[2], Types.DMG_AREA, source_module)
	if once:
		queue_free()


## 某块模块这一跳能吃到的剂量份额（0..1）。
## 爆炸：按质心距离线性递减；激光：在光束范围内就是满份额。
## 两种情况都按"模块表面是否被碰到"决定进不进结算。
func _dose_fraction(b, m, pool: Array) -> float:
	var p: Vector2 = b.module_world_position(m)
	if _module_distance(b, m) > 0.0:
		return 0.0
	var src := _dose_src()
	var dist: float = p.distance_to(src)
	var frac := 1.0
	if _radius > 0.0:
		frac = clampf(1.0 - dist / maxf(_radius, 0.001), 0.0, 1.0)
		if frac <= 0.0:
			return 0.0
	# 从剂量原点射向本模块质心：沿途每穿过一块带装甲的模块，份额就断崖掉一截。
	# pool 已按距离升序，所以"更远的模块不可能夹在中间"可以直接 break，
	# 份额一旦 ≤ 0 更是立刻返回——不必把整条线算完。
	for other in pool:
		if other == m:
			continue
		if _blast_distance(other) >= dist:
			break
		var block: float = _block_amount(other)
		if block <= 0.0:
			continue
		if not _segment_hits_module(b, src, p, other):
			continue
		frac -= block
		if frac <= 0.0:
			return 0.0
	return frac


## 模块质心到剂量原点的距离再减去它的外接圆半径：这是"它最近的那一点离爆心有多远"。
## 排序与提前收工都用这个值，比质心距离保守（不会漏掉细长的遮挡件）。
func _blast_distance(m) -> float:
	return _module_center(m).distance_to(_dose_src()) - _bound_radius(m)


## 模块的世界质心。遮挡池里可能装着别的装配体的模块，所以跟着模块自己的装配体走。
func _module_center(m) -> Vector2:
	var host = m.assembly
	if host != null and is_instance_valid(host):
		return host.module_world_position(m)
	return global_position


## 外接圆半径（取多边形顶点最大长度，不打对折）。
## 只用于"它在不在两点之间"的保守剔除，不参与伤害数值。
func _bound_radius(m) -> float:
	var r := 0.0
	for v in m.def.polygon:
		r = maxf(r, v.length())
	return r


func _pool_nearer(a, b) -> bool:
	return _blast_distance(a) < _blast_distance(b)


## 一块模块能挡掉多少剂量份额（0..1）。
## 装甲 80 的板满血挡 0.4；被打到半血只剩 0.2——装甲被打烂就挡不住了。
## 残骸是一堆碎片，再打三折，但仍占着位置（不会凭空让出通道）。
func _block_amount(m) -> float:
	var armor: float = m.def.armor
	if armor <= 0.0:
		return 0.0
	var ratio := 0.0
	if m.is_wreck():
		var wmax: float = m.def.hp_wreck if m.def.hp_wreck > 0.0 else m.def.hp * 2.0
		ratio = clampf(m.wreck_hp / maxf(wmax, 0.001), 0.0, 1.0) * 0.35
	elif m.hp > 0.0:
		ratio = clampf(m.hp / maxf(m.def.hp, 0.001), 0.0, 1.0)
	return clampf(armor / maxf(block_scale, 0.001) * ratio, 0.0, 1.0)


## 世界坐标线段是否穿过某模块的多边形。
## 在模块局部坐标里判：把线段的两个端点变换进去，多边形本身就不用逐点变换。
func _segment_hits_module(b, a: Vector2, c: Vector2, m) -> bool:
	var poly: PackedVector2Array = m.def.polygon
	if poly.size() < 3:
		return false
	# 模块可能在这一跳里被重烘焙到别的分量：以它自己的装配体为准
	var host = m.assembly if m.assembly != null and is_instance_valid(m.assembly) else b
	var xf: Transform2D = host.module_world_xform(m)
	var inv: Transform2D = xf.affine_inverse()
	var p0: Vector2 = inv * a
	var p1: Vector2 = inv * c
	# 爆心就在这块模块体内：它是"被炸的那一块"，不是"夹在中间"的挡板。
	# 否则贴脸/穿甲爆炸会被自己炸的那块板把四周全遮黑，连旁边的独立目标都吃不到伤害。
	if Geometry2D.is_point_in_polygon(p0, poly):
		return false
	if Geometry2D.is_point_in_polygon(p1, poly):
		return true
	var n: int = poly.size()
	for i in n:
		var q0: Vector2 = poly[i]
		var q1: Vector2 = poly[(i + 1) % n]
		if Geometry2D.segment_intersects_segment(p0, p1, q0, q1) != null:
			return true
	return false


## 伤害区到某模块的"表面距离"（负数 = 已经插进伤害区里）。
## 模块按"质心 + 自身半径"折成一个圆：240 长的杆被炸到端头时质心还在 100px 外，
## 按质心判会把伤害判给旁边一块根本没被碰到的短模块。
func _module_distance(b, m) -> float:
	var p: Vector2 = b.module_world_position(m)
	var d: float
	if _radius > 0.0:
		d = p.distance_to(global_position) - _radius
	else:
		d = _segment_distance(p)
	return d - _module_radius(m)


## 点到线段 origin→end 的距离。激光的形状是长条，按整条线算最近点。
func _segment_distance(p: Vector2) -> float:
	var ab := end - origin
	var len2 := ab.length_squared()
	if len2 <= 0.0001:
		return p.distance_to(origin)
	var t: float = clampf((p - origin).dot(ab) / len2, 0.0, 1.0)
	return p.distance_to(origin + ab * t)


## 模块自身的半径（多边形外接圆的一半）。只用来把质心距离折成表面距离，
## 不参与任何伤害数值——爆炸伤害仍然是 dps × 时间，不看装甲。
func _module_radius(m) -> float:
	var r := 0.0
	for v in m.def.polygon:
		r = maxf(r, v.length())
	return r * 0.5


## 爆炸对可破坏墙的伤害：按"这一发爆炸的总剂量"（dps × 寿命）× 距离衰减算一次。
## 只有真爆炸（有冲量）才炸墙：持续伤害区（核辐射）冲量为 0，不慢慢啃墙。
func _damage_wall(w) -> void:
	if _radius <= 0.0 or impulse <= 0.0:
		return
	var id: int = w.get_instance_id()
	if _wall_hit.has(id):
		return
	_wall_hit[id] = true
	var dist: float = w.global_position.distance_to(global_position)
	var frac: float = clampf(1.0 - dist / maxf(_radius, 0.001), 0.0, 1.0)
	if frac <= 0.0:
		return
	w.take_damage(dps * maxf(lifetime, 0.08) * frac)


## 冲击波：从爆炸中心指向目标的一条推力，越近推得越狠。
## 权重用 (1 - d/r)：边缘归零、中心最狠，线性衰减比平方衰减更"够得着"，
## 中距离的目标也能被推一下，而不是只有贴脸才会动。
## 同一次爆炸只推一次（按结算间隔反复推会把车推成火箭）。
## 冲量作用在装配体原点：方向纯径向，偶尔带一点力矩，这正是偏心爆炸该有的样子。
##
## **超极限受力的当场析构**（DESIGN §6.2.1）：冲量是按"整车"标定的绝对量（榴弹 500），
## 直接按质量除，0.012 质量的拦截弹会拿到 4 万 px/s——那不是"被炸飞"，是"被炸碎"。
## 判据和撞击共用 `ImpactRules.BREAK_DV`：Δv 超过极限的 Artifact 直接析构，不再被推。
func _push_blast(b) -> void:
	if impulse <= 0.0:
		return
	var id: int = b.get_instance_id()
	if _pushed.has(id):
		return
	var off: Vector2 = b.global_position - global_position
	var dist: float = off.length()
	var falloff: float = clampf(1.0 - dist / maxf(_radius, 1.0), 0.0, 1.0)
	if dist < 0.001 or falloff <= 0.0:
		return
	_pushed[id] = true
	var j: float = impulse * falloff
	if j / maxf(b.mass, 0.0001) > ImpactRules.BREAK_DV:
		_break_body(b)
		return
	b.add_impulse(off / dist * j, b.global_position, "blast")


## 整块当场析构。正常情况下 `lifecycle` 由发射方带进来；
## 没有服务时退回 queue_free——至少不会留下一具以几万 px/s 乱飞的空壳。
func _break_body(b) -> void:
	if lifecycle != null:
		lifecycle.destroy(b)
	elif is_instance_valid(b):
		b.queue_free()


## 视觉不再自己画：交给 `net/fx.gd` 的统一特效入口（scope = GLOBAL）。
## 这样爆炸圈 / 激光束在服务端和客户端走同一条绘制路径，
## 服务端不会"只有我这边看得见"，客户端也不会各写一套。
func _emit_fx() -> void:
	var key := int(get_instance_id() & 0x7FFFFFFF)
	if _size != Vector2.ZERO:
		# 激光：寿命为 0 的区域每帧续命，ttl 只比一帧长一点，
		# 光源一断（区域被释放）客户端的束也会自然消失
		Fx.beam(global_position, rotation, _size, color, 0.15, Fx.GLOBAL, key)
	elif _radius > 0.0:
		Fx.blast(global_position, _radius, color, maxf(lifetime - _age, 0.03), Fx.GLOBAL, key)
