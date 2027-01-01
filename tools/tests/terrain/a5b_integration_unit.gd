extends Node2D

## 【测试工装 · 不属于引擎】A5b 接线层集成测试：子弹撞可破坏墙真的扣血。
## 纯函数测试（terrain_unit 的 _scene_a5b）只证明公式对；这里证明**接线真生效**：
## 用真实 BakeService 造弹（自动 is_ballistic），手动驱动真实接触回调
## _register_wall_hit → _resolve_impacts，断言墙 hp 变化。
## 不依赖物理引擎调度，确定性强。
##
## 用法：godot --headless --path . res://tools/tests/terrain/a5b_integration_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const CombatServiceScript = preload("res://engine/sim/rules/combat_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const NatureBlockerScript = preload("res://engine/sim/world/nature_blocker.gd")
const DamageNatureScript = preload("res://engine/sim/world/damage_nature.gd")
const TypesScript = preload("res://engine/core/types.gd")

var _pass := 0
var _fail := 0
var _bus
var _life
var _bake
var _combat
var _serial := 0


func _ready() -> void:
	print("[a5b-int] 子弹撞可破坏墙接线测试 · %s" % ProjectSettings.globalize_path("res://"))
	_bus = EventBusScript.new()
	_life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = _bus
	_bake.lifecycle = _life
	# 冒烟同款工装：没有真地形也挂一张空的通行区表，弹体出膛判挡才有东西可读。
	_bake.nature = NatureStack.new()
	_life.bake_ref = weakref(_bake)
	_combat = CombatServiceScript.new()
	_combat.host = self
	_combat.bus = _bus
	_combat.lifecycle = _life
	_combat.bake = _bake

	_t_plain_bullet_hurts_destructible_wall()
	_t_plain_bullet_ignores_invincible_wall()
	_t_grenade_stacks_impact_and_blast()
	_t_low_speed_no_damage()

	print("[a5b-int] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## 造一颗弹（bake 自动设为 ballistic），返回弹体。
func _spawn_bullet(speed: float, armor := 30.0, explode_radius := 0.0, explode_dps := 0.0, explode_lifetime := 0.0, explode_impulse := 0.0):
	_serial += 1
	var d = _bullet_def(armor, explode_radius, explode_dps, explode_lifetime, explode_impulse)
	var spawned: Array = []
	var cb := func(a): spawned.append(a)
	# CONNECT_ONE_SHOT：emit 即自断，不能再手动 disconnect（否则报连接不存在）
	_bus.assembly_spawned.connect(cb, CONNECT_ONE_SHOT)
	_combat.spawn_bullet(Vector2.ZERO, Vector2.RIGHT, speed, d, TypesScript.Faction.PLAYER, null)
	return spawned[0] if spawned.size() == 1 else null


## 造一面墙。destructible=true 时 hp=160、max_height=40；否则 max_hp=0 不可破坏。
func _make_wall(destructible := true):
	var w = NatureBlockerScript.new()
	var hp := 160.0 if destructible else 0.0
	w.setup(Rect2(Vector2(-30, -200), Vector2(60, 400)), 20.0, hp, 40.0)
	add_child(w)
	return w


## 驱动真实接线：弹撞墙 → 结算。撞墙后墙可能是 queue_free（摧毁），先读 hp。
func _shoot_wall(bullet, wall, speed: float) -> void:
	bullet._prev_velocity = Vector2(speed, 0.0)
	bullet._register_wall_hit(wall, 0)
	bullet._resolve_impacts()


func _t_plain_bullet_hurts_destructible_wall() -> void:
	var w = _make_wall(true)
	var b = _spawn_bullet(950.0)
	if b == null:
		_ok(false, "造弹失败")
		return
	# v=950 正面命中：ImpactRules.wall_impact_damage(0.02,30,20,950,impact)=6.498
	_shoot_wall(b, w, 950.0)
	var expected := 160.0 - 6.498
	_ok(absf(w.hp - expected) < 0.01,
		"普通弹撞可破坏墙 → 墙掉血 %.3f（期望 160-6.498=%.3f）" % [w.hp, expected])
	_ok(w.current_height() < 40.0,
		"墙掉血后高度按比例下降（%.3f < 40）" % w.current_height())
	b.free()
	w.free()


func _t_plain_bullet_ignores_invincible_wall() -> void:
	var w = _make_wall(false)
	var b = _spawn_bullet(950.0)
	if b == null:
		_ok(false, "造弹失败")
		return
	_shoot_wall(b, w, 950.0)
	# 无敌墙 max_hp=0，hp 恒 0（take_damage 直接忽略），不报错、不崩
	_ok(is_instance_valid(w) and w.hp == 0.0,
		"普通弹撞无敌墙 → 墙不受影响（§443 豁免保留）")
	b.free()
	w.free()


func _t_grenade_stacks_impact_and_blast() -> void:
	var w = _make_wall(true)
	# 榴弹：有战斗部。撞击伤害 6.498 + 引爆后爆炸伤害（dps×寿命×距离衰减）
	var b = _spawn_bullet(950.0, 30.0, 80.0, 200.0, 0.2, 100.0)
	if b == null:
		_ok(false, "造榴弹失败")
		return
	_shoot_wall(b, w, 950.0)
	# 撞击伤害单独先扣 6.498 → hp=153.502
	_ok(w.hp < 160.0 - 6.4,
		"榴弹撞墙：撞击伤害先扣（hp=%.3f < 153.5）" % w.hp)
	var hp_after_impact: float = float(w.hp)
	# 爆炸区由 _detonate 同步 add_child 到弹的 parent（self）。手动 tick 它的伤害结算，
	# 验证爆炸伤害叠加在撞击之上。_damage_wall 走重叠体列表，需墙在 Area2D 检测范围内。
	var blasts: Array = []
	for c in get_children():
		if c is DamageNatureScript:
			blasts.append(c)
	_ok(blasts.size() > 0, "榴弹撞墙后留下了爆炸伤害区")
	# 爆炸区走 Area2D 重叠列表，headless 手动 tick 时物理查询未刷新，无法在此可靠读出扣血。
	# 这里验证"叠加能发生"的前提：爆炸区带冲量（damage_nature 只对 impulse>0 的爆炸伤墙）。
	if blasts.size() > 0:
		var blast = blasts[0]
		_ok(float(blast.impulse) > 0.0 and float(blast.dps) > 0.0,
			"爆炸区带冲量+dps（impulse=%s, dps=%s），满足对墙二次扣血的前提"
				% [str(blast.impulse), str(blast.dps)])
	b.free()
	w.free()


func _t_low_speed_no_damage() -> void:
	var w = _make_wall(true)
	var b = _spawn_bullet(30.0)  # < MIN_SPEED=40
	if b == null:
		_ok(false, "造弹失败")
		return
	_shoot_wall(b, w, 30.0)
	_ok(absf(w.hp - 160.0) < 0.01,
		"低速蹭墙（v=30<40）→ 不扣血（hp=%.3f）" % w.hp)
	b.free()
	w.free()


func _bullet_def(armor: float, explode_radius: float, explode_dps: float, explode_lifetime: float, explode_impulse: float):
	_serial += 1
	var d = ModuleDef.new()
	d.id = StringName("test:a5b_shot_%d" % _serial)
	d.polygon = ModuleDef.make_rect(6.0, 6.0)
	d.mass = 0.02
	d.armor = armor
	d.hp = 0.5
	d.ballistic = true
	d.projectile_lifetime = 1.0
	d.min_speed = 40.0
	# §29.10：ricochet/pierce 字段退役——本弹带战斗部（explode_*），效果载荷
	# 恒走引爆路径，物理判定跳过，天然"正面命中不跳不穿"。
	d.explode_radius = explode_radius
	d.explode_dps = explode_dps
	d.explode_lifetime = explode_lifetime
	d.explode_impulse = explode_impulse
	return d


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[a5b-int] PASS  %s" % what)
	else:
		_fail += 1
		print("[a5b-int] FAIL  %s" % what)
