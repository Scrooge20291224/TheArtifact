class_name Bullet
extends Area2D

## 子弹不是"弹药威力"，而是一小块硬芯 Artifact：命中时与目标按撞击规则分摊总伤害，
## 自己承担的那一份通常直接把它打爆，所以它是一次性的。
## 命中检测仍用触发器（避免高速隧穿），但伤害结算和装配体互撞完全同一条路。

## 撞击参与参数：质量极小、装甲偏高（硬芯）、血量极低。
var mass := 0.02
var armor := 30.0
var hp := 0.6

var direction := Vector2.RIGHT
var speed := 950.0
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
		if module == null or lifecycle == null:
			queue_free()
			return
		# 相对速度取"子弹速度 − 目标速度"，与装配体互撞的口径一致
		var v_rel := (direction * speed - asm.linear_velocity).length()
		var r := ImpactRules.split(mass, armor, asm.mass, module.def.armor, v_rel)
		lifecycle.damage(asm, module, r["b"])
		# 子弹自己承担的那一份：撞得越硬、装甲比例越吃亏，碎得越彻底
		hp -= r["a"]
		if hp <= 0.0:
			queue_free()
		return
	if body is NatureBlocker:
		# 撞在不会动的硬东西上：子弹直接变形，不产生伤害
		queue_free()


func _draw() -> void:
	draw_circle(Vector2.ZERO, 4.0, Color(1.0, 0.55, 0.2))
	draw_circle(Vector2.ZERO, 2.0, Color(1.0, 0.96, 0.72))
