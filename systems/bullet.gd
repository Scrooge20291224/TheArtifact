class_name Bullet
extends Area2D

## 子弹不是"弹药威力"，而是一小块硬芯 Artifact：命中时与目标按撞击规则分摊总伤害，
## 自己承担的那一份通常直接把它打爆，所以它是一次性的。
## 命中检测仍用触发器（避免高速隧穿），但伤害结算和装配体互撞完全同一条路。

## 撞击参与参数：质量极小、装甲偏高（硬芯）、血量极低。
var mass := 0.02
var armor := 30.0
var hp := 0.6

## 跳弹：速度矢量与碰撞边的夹角小于这个极限（掠射）就反弹，正面撞不跳。
## 数值偏大一点跳弹才看得见：40° 以内都算掠射，玩家打在墙面上能明显看到弹开。
## 0 表示永远不跳。
var ricochet_limit_deg := 40.0
## 跳弹后速度保留比例，模拟每次擦过的能量损失
var ricochet_speed_keep := 0.92
## 跳弹这一下施加的力（伤害）强度系数，乘在撞击结算结果上；
## 掠射能量交换本来就小，所以默认远小于正面命中
var ricochet_damage_scale := 0.5

var direction := Vector2.RIGHT
var speed := 950.0
var lifetime := 1.8
var faction := Types.Faction.NEUTRAL
var ignored_assembly = null
var lifecycle = null
var bus = null

var _prev_position := Vector2.ZERO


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
	_prev_position = global_position
	queue_redraw()


func _physics_process(delta: float) -> void:
	_prev_position = global_position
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
	if body is AssemblyBody and body == ignored_assembly:
		return
	# 跳弹判定要看"撞上的那条边"：取被撞形状最近的一条边，拿它的外法线算掠射角
	var shape_node := _shape_node_of(body, body_shape_index)
	if shape_node != null:
		var hit := _edge_hit(shape_node)
		if not hit.is_empty() and _grazing_angle(hit["normal"]) <= ricochet_limit_deg:
			_ricochet(hit, body, body_shape_index)
			return
	if body is AssemblyBody:
		var asm := body as AssemblyBody
		var v_rel := (direction * speed - asm.linear_velocity).length()
		_apply_hit(asm, body_shape_index, v_rel, 1.0)
		if hp <= 0.0:
			queue_free()
		return
	if body is NatureBlocker:
		# 正面撞在不会动的硬东西上：子弹直接变形，不产生伤害
		queue_free()


## 触发器回调只给形状索引，不给节点：先取回被撞的 CollisionShape2D。
func _shape_node_of(body: Node2D, shape_index: int) -> CollisionShape2D:
	if not (body is CollisionObject2D):
		return null
	var owner_id := (body as CollisionObject2D).shape_find_owner(shape_index)
	if owner_id < 0:
		return null
	return (body as CollisionObject2D).shape_owner_get_owner(owner_id) as CollisionShape2D


## 求"撞在哪个面上"：在被撞形状的所有边里找离子弹最近的一条，
## 外法线用"多边形中心指向边中点"近似（对凸多边形正确，不受顶点绕向影响）。
## 不用射线：掠过时接触点离表面只有一个半径，射线很容易差几像素够不到。
func _edge_hit(shape_node: CollisionShape2D) -> Dictionary:
	var shape := shape_node.shape
	var pts := PackedVector2Array()
	if shape is ConvexPolygonShape2D:
		pts = (shape as ConvexPolygonShape2D).points
	elif shape is RectangleShape2D:
		var h: Vector2 = (shape as RectangleShape2D).size * 0.5
		pts = PackedVector2Array([
			Vector2(-h.x, -h.y), Vector2(h.x, -h.y),
			Vector2(h.x, h.y), Vector2(-h.x, h.y),
		])
	elif shape is CircleShape2D:
		var n := global_position - shape_node.global_position
		if n.length_squared() < 0.0001:
			n = -direction
		return {"position": global_position, "normal": n.normalized()}
	else:
		return {}
	if pts.size() < 3:
		return {}
	var local_center := Vector2.ZERO
	for p in pts:
		local_center += p
	local_center /= float(pts.size())
	var xf := shape_node.global_transform
	var center_world: Vector2 = xf * local_center

	var best := INF
	var best_point := global_position
	var best_normal := -direction
	for i in pts.size():
		var a: Vector2 = xf * pts[i]
		var b: Vector2 = xf * pts[(i + 1) % pts.size()]
		var seg := b - a
		var t := clampf((global_position - a).dot(seg) / maxf(seg.length_squared(), 0.0001), 0.0, 1.0)
		var p := a + seg * t
		var d := global_position.distance_squared_to(p)
		if d < best:
			best = d
			best_point = p
			# 法线取"中心 → 这条边的中点"，不能取"中心 → 最近点"：
			# 最近点落在边的一端时，后者会被拉成斜向，角度判定就全错了。
			var outward := (a + b) * 0.5 - center_world
			if outward.length_squared() > 0.0001:
				best_normal = outward.normalized()
	return {"position": best_point, "normal": best_normal}


## 速度与碰撞边的夹角（掠射角）：0° 是贴着边滑过，90° 是正面撞。
## 由速度与法线夹角的余弦反推：|v̂·n| = sin(掠射角)。
func _grazing_angle(normal: Vector2) -> float:
	var c := clampf(absf(direction.dot(normal)), 0.0, 1.0)
	return rad_to_deg(asin(c))


## 全反射：法向分量翻向、切向不变，再乘保留比当作能量损失。
## 只以法向速度参与撞击结算——掠射本来就没多少能量换出去，
## 再乘 ricochet_damage_scale 作为"跳弹这一下的力强度"。
func _ricochet(hit: Dictionary, body: Node2D, body_shape_index: int) -> void:
	var n: Vector2 = hit["normal"]
	var v := direction * speed
	var v_normal := absf(v.dot(n))
	_apply_hit(body, body_shape_index, v_normal, ricochet_damage_scale)

	var reflected := v - 2.0 * v.dot(n) * n
	if reflected.length_squared() < 1.0:
		queue_free()
		return
	speed = reflected.length() * ricochet_speed_keep
	direction = reflected.normalized()
	# 推离表面一点：否则下一次接触还在原来的重叠里，判定不干净
	global_position = hit["position"] + n * 3.0
	_prev_position = global_position
	if hp <= 0.0:
		queue_free()


## 把子弹当成一个撞击参与方结算：与装配体互撞用同一个规则函数。
## scale 是这一下施加的力强度系数（正面命中 1.0，跳弹远小于 1）。
func _apply_hit(body: Node2D, body_shape_index: int, v_rel: float, scale: float) -> void:
	if not (body is AssemblyBody):
		# Nature 不可破坏：撞上去只有子弹自己承担后果
		return
	var asm := body as AssemblyBody
	if asm == ignored_assembly:
		return
	var owner_id := asm.shape_find_owner(body_shape_index)
	var shape_node := asm.shape_owner_get_owner(owner_id)
	var module = asm.find_module_by_shape_node(shape_node)
	if module == null or lifecycle == null:
		return
	var r := ImpactRules.split(mass, armor, asm.mass, module.def.armor, v_rel)
	lifecycle.damage(asm, module, r["b"] * scale)
	# 子弹自己承担的那一份：撞得越硬、装甲比例越吃亏，碎得越彻底
	hp -= r["a"] * scale


func _draw() -> void:
	draw_circle(Vector2.ZERO, 4.0, Color(1.0, 0.55, 0.2))
	draw_circle(Vector2.ZERO, 2.0, Color(1.0, 0.96, 0.72))
