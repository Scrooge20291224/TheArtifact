class_name DamageNature
extends Area2D

## 伤害性 Nature：一片持续存在的伤害区域。
## 它只表达 Nature 的 damage 属性，没有 blocking / friction，
## 所以叠在地面上时不会改变通行与阻力（按属性独立的覆盖规则）。
##
## 爆炸 = 寿命极短的 DamageNature；
## 激光 = 由开火标志每帧维持的 DamageNature，停止开火立刻析构。

## 每秒伤害。持续伤害不走撞击分摊，直接按 dps × 时间扣血。
var dps := 0.0
## 冲击波：爆炸中心向外的总冲量（N·s），按距离平方衰减后施加给被波及的装配体。
## 0 表示纯伤害（激光、持续区域默认如此），不会推任何东西。
var impulse := 0.0
## 已经吃过冲击波的目标：同一次爆炸只推一次，避免按结算间隔反复推
var _pushed := {}
## 寿命（秒），0 表示不限；激光用 0，靠来源模块的存活状态维持
var lifetime := 0.0
## 结算间隔：按固定步长扣血，避免每帧调用生命周期的开销
var interval := 0.1
## 排除的装配体（发射者自己）
var owner_assembly = null
## 来源：模块还在、还活跃，这片区域才继续存在（激光用）
var source_body = null
var source_module = null
var lifecycle = null
var color := Color(1.0, 0.55, 0.2, 0.22)
## 平面：继承弹体的 air_plane。爆炸只与同平面的目标结算，跨平面不伤。
var air_plane := false

## 线段型伤害区（激光）的两个端点，世界坐标。
## 被墙挡住时终点会被截断到墙最近的边上。
var origin := Vector2.ZERO
var end := Vector2.ZERO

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
	# 伤害区自己不参与任何碰撞解算，只负责"谁在我里面"
	collision_layer = 0
	collision_mask = Types.LAYER_AIR if air_plane else Types.LAYER_ARTIFACT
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


func _physics_process(delta: float) -> void:
	_age += delta
	if lifetime > 0.0 and _age >= lifetime:
		queue_free()
		return
	# 激光：来源模块解除对接或被打瘫，这片区域立刻消失
	if source_body != null:
		if not is_instance_valid(source_body) or source_module == null \
				or not source_body.modules.has(source_module) \
				or not source_module.is_active():
			queue_free()
			return
	_tick += delta
	if _tick < interval:
		return
	var dt := _tick
	_tick = 0.0
	for b in get_overlapping_bodies():
		if not (b is AssemblyBody) or b == owner_assembly:
			continue
		# 先推后伤：冲击波比伤害先到，而且目标可能在这一跳被打没，
		# 打没之后它的 step_physics 就不再跑，缓冲的冲量会被丢掉。
		_push_blast(b)
		if lifecycle == null:
			continue
		# 一次结算只打一块模块：伤害是"这一发落在这台车上"，
		# 不是"这一发同时砸了它身上的每一块"。
		var m = _pick_module(b)
		if m != null:
			lifecycle.damage(b, m, dps * dt)


## 同一次结算里只挑一块模块：离伤害区最近的那块。
## 不这么做的话，多模块大车吃一发会按模块数成倍扣血（5 块 ≈ 5 倍伤害）。
func _pick_module(b):
	var best = null
	var best_d := INF
	for m in b.modules:
		if not m.is_active():
			continue
		var d: float = _module_distance(b, m)
		if d < best_d:
			best_d = d
			best = m
	return best


## 伤害区到某模块的"表面距离"（负数 = 已经插进伤害区里，越负吃得越正）。
## 模块按"质心 + 自身半径"折成一个圆：240 长的杆被炸到端头时质心还在 100px 外，
## 按质心挑会把伤害判给旁边一块根本没被碰到的短模块。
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


## 冲击波：从爆炸中心指向目标的一条推力，越近推得越狠。
## 权重用 (1 - d/r)：边缘归零、中心最狠，线性衰减比平方衰减更"够得着"，
## 中距离的目标也能被推一下，而不是只有贴脸才会动。
## 同一次爆炸只推一次（按结算间隔反复推会把车推成火箭）。
## 冲量作用在装配体原点：方向纯径向，偶尔带一点力矩，这正是偏心爆炸该有的样子。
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
	b.add_impulse(off / dist * impulse * falloff, b.global_position)


func _draw() -> void:
	if _size != Vector2.ZERO:
		draw_rect(Rect2(-_size * 0.5, _size), color)
	elif _radius > 0.0:
		draw_circle(Vector2.ZERO, _radius, color)
