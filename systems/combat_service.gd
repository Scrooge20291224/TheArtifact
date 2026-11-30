class_name CombatService
extends RefCounted

## 生成子弹。真正的命中判定在 Bullet 里，伤害归因交给 LifecycleService。

var host: Node
var bus = null
var lifecycle = null


func spawn_bullet(
	pos: Vector2,
	dir: Vector2,
	speed: float,
	damage: float,
	faction: int,
	ignored_assembly = null
) -> void:
	var b := Bullet.new()
	b.direction = dir.normalized()
	b.speed = speed
	b.damage = damage
	b.faction = faction
	b.ignored_assembly = ignored_assembly
	b.lifecycle = lifecycle
	b.bus = bus
	b.position = pos
	host.add_child(b)
