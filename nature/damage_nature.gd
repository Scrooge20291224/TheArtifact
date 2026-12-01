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

## 线段型伤害区（激光）的两个端点，世界坐标。
## 被墙挡住时终点会被截断到墙最近的边上。
var origin := Vector2.ZERO
var end := Vector2.ZERO

var _age := 0.0
var _tick := 0.0
var _size := Vector2.ZERO
var _radius := 0.0
var _shape_node: CollisionShape2D = null


## 爆炸：一片寿命极短的圆形伤害区
static func explosion(
	parent: Node,
	at: Vector2,
	radius: float,
	p_dps: float,
	p_lifetime: float,
	p_lifecycle
) -> DamageNature:
	var d := DamageNature.new()
	d.dps = p_dps
	d.lifetime = p_lifetime
	d._radius = radius
	d.lifecycle = p_lifecycle
	d.position = at
	var shape := CircleShape2D.new()
	shape.radius = radius
	d._add_shape(shape)
	parent.add_child(d)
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
	collision_mask = Types.LAYER_ARTIFACT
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
	if lifecycle == null:
		return
	for b in get_overlapping_bodies():
		if not (b is AssemblyBody) or b == owner_assembly:
			continue
		for m in b.modules:
			if m.is_active():
				lifecycle.damage(b, m, dps * dt)


func _draw() -> void:
	if _size != Vector2.ZERO:
		draw_rect(Rect2(-_size * 0.5, _size), color)
	elif _radius > 0.0:
		draw_circle(Vector2.ZERO, _radius, color)
