class_name Bullet
extends Area2D

## 触发器式子弹：命中时把形状索引翻译成模块 id，交给 LifecycleService 归因。
## 同一帧多个触发器竞争时，析构必须幂等（LifecycleService 用状态判断）。

var direction := Vector2.RIGHT
var speed := 950.0
var damage := 14.0
var lifetime := 1.8
var faction := Types.Faction.NEUTRAL
var ignored_assembly = null
var lifecycle = null
var bus = null


func _ready() -> void:
	collision_layer = Types.LAYER_BULLET
	collision_mask = Types.LAYER_NATURE | Types.LAYER_ARTIFACT
	monitoring = true
	var cs := CollisionShape2D.new()
	var circle := CircleShape2D.new()
	circle.radius = 4.0
	cs.shape = circle
	add_child(cs)
	body_shape_entered.connect(_on_body_shape_entered)
	queue_redraw()


func _physics_process(delta: float) -> void:
	global_position += direction * speed * delta
	lifetime -= delta
	if lifetime <= 0.0:
		queue_free()


func _on_body_shape_entered(
	_body_rid: RID,
	body: Node2D,
	body_shape_index: int,
	_local_shape_index: int
) -> void:
	if body is AssemblyBody:
		var asm := body as AssemblyBody
		if asm == ignored_assembly:
			return
		var owner_id := asm.shape_find_owner(body_shape_index)
		var shape_node := asm.shape_owner_get_owner(owner_id)
		var module = asm.find_module_by_shape_node(shape_node)
		if module != null and lifecycle != null:
			lifecycle.damage(asm, module, damage)
		queue_free()
		return
	if body is NatureBlocker:
		queue_free()


func _draw() -> void:
	draw_circle(Vector2.ZERO, 4.0, Color(1.0, 0.55, 0.2))
	draw_circle(Vector2.ZERO, 2.0, Color(1.0, 0.96, 0.72))
