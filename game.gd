extends Node2D

## 「猎杀牛头人」重制版：用新架构的最小可跑组装。
## 玩家 = 单模块载具（核心 + 控制器 + 四推进器），牛头人 = 单模块逃跑 AI，
## 墙是 Nature 的实体阻挡层，子弹走形状归因 → 生命周期 → 析构。

const MAP_RANGE := 1200.0
const WALL_COUNT := 60
const MINOTAUR_COUNT := 60
const WALL_MIN := 40.0
const WALL_MAX := 100.0
const SAFE_RADIUS := 120.0
const BULLET_SPEED := 950.0
const BULLET_DAMAGE := 14.0
const FIRE_COOLDOWN := 0.14

var bus: EventBus
var nature: NatureStack
var players: Players
var bake: BakeService
var lifecycle: LifecycleService
var combat: CombatService

var controllers: Array = []
var assemblies: Array = []
var player_assembly = null
var player_slot := -1
var _current_model := 0

var score := 0
var _fire_cd := 0.0
var _rng := RandomNumberGenerator.new()
var _wall_centers: Array = []
var _label: Label


func _ready() -> void:
	_rng.randomize()
	# 强制关闭碰撞形状调试叠加层：它会把刚体形状填成半透明红色，
	# 并在两个碰撞体接触处画出红色接触区域，极易被误认成游戏里的对象。
	get_tree().debug_collisions_hint = false
	_build_services()
	_spawn_nature()
	_spawn_player()
	_spawn_minotaurs()
	_build_hud()
	bus.assembly_destroyed.connect(_on_assembly_destroyed)


func _build_services() -> void:
	bus = EventBus.new()
	nature = NatureStack.new()
	players = Players.new()

	lifecycle = LifecycleService.new()
	lifecycle.bus = bus

	combat = CombatService.new()
	combat.host = self
	combat.lifecycle = lifecycle
	combat.bus = bus

	bake = BakeService.new(self)
	bake.bus = bus
	bake.nature = nature
	bake.lifecycle = lifecycle


func _spawn_nature() -> void:
	var plain := NatureStack.Layer.new()
	plain.id = &"plain"
	plain.priority = 0
	plain.friction_multiplier = 1.0
	nature.add_layer(plain)

	for i in WALL_COUNT:
		var size := Vector2(
			_rng.randf_range(WALL_MIN, WALL_MAX),
			_rng.randf_range(WALL_MIN, WALL_MAX)
		)
		var center := Vector2(
			_rng.randf_range(-MAP_RANGE, MAP_RANGE),
			_rng.randf_range(-MAP_RANGE, MAP_RANGE)
		)
		var blocker := NatureBlocker.new()
		blocker.setup(Rect2(center - size * 0.5, size))
		add_child(blocker)
		_wall_centers.append(center)

		var wall_layer := NatureStack.Layer.new()
		wall_layer.id = &"wall"
		wall_layer.priority = 10
		wall_layer.blocking = true
		var poly := PackedVector2Array()
		for p in blocker.polygon():
			poly.append(p + center)
		wall_layer.area = poly
		nature.add_layer(wall_layer)


func _spawn_player() -> void:
	player_assembly = _make_player_assembly(
		DemoDefs.model_def(_current_model),
		_random_safe_position(),
		_rng.randf_range(-PI, PI)
	)

	var slot := players.claim_slot()
	var ctrl := Controller.new()
	ctrl.slot = slot
	ctrl.players = players
	ctrl.source = InputSources.Human.new()
	ctrl.assemblies = [player_assembly]
	controllers.append(ctrl)

	player_slot = slot
	assemblies.append(player_assembly)


func _make_player_assembly(def: ModuleDef, pos: Vector2, rot: float) -> AssemblyBody:
	def.sprite_path = "res://mech.png"
	var asm := bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.PLAYER,
	}])
	asm.position = pos
	asm.rotation = rot
	asm.controller_module = asm.modules[0]

	var cam := Camera2D.new()
	cam.position_smoothing_enabled = true
	cam.position_smoothing_speed = 8.0
	asm.add_child(cam)
	return asm


## 数字键 1/2/3 原地换型号，保留位置与朝向，方便直接对比手感。
func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match event.physical_keycode:
		KEY_1:
			_swap_player_model(0)
		KEY_2:
			_swap_player_model(1)
		KEY_3:
			_swap_player_model(2)
		KEY_4:
			_swap_player_model(3)
		KEY_5:
			_swap_player_model(4)
		KEY_6:
			_swap_player_model(5)


func _swap_player_model(index: int) -> void:
	if index == _current_model or index < 0 or index >= DemoDefs.model_count():
		return
	var pos := _random_safe_position()
	var rot := 0.0
	if is_instance_valid(player_assembly):
		pos = player_assembly.global_position
		rot = player_assembly.rotation
		assemblies.erase(player_assembly)
		controllers[0].assemblies = []
		var old = player_assembly
		player_assembly = null
		old.queue_free()
	_current_model = index
	player_assembly = _make_player_assembly(DemoDefs.model_def(index), pos, rot)
	controllers[0].assemblies = [player_assembly]
	assemblies.append(player_assembly)
	# 换型号会销毁旧载具，逃跑 AI 的目标必须重新指向新载具，否则它们会一直对着已释放对象
	for c in controllers:
		if c.source is InputSources.Flee:
			c.source.target = player_assembly
	_update_hud()

func _spawn_minotaurs() -> void:
	for i in MINOTAUR_COUNT:
		var asm := bake.spawn_component([{
			"def": DemoDefs.minotaur(),
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.HOSTILE,
		}])
		asm.position = _random_safe_position()
		asm.rotation = _rng.randf_range(-PI, PI)
		asm.controller_module = asm.modules[0]

		var src := InputSources.Flee.new()
		src.self_assembly = asm
		src.target = player_assembly

		var ctrl := Controller.new()
		ctrl.slot = players.claim_slot()
		ctrl.players = players
		ctrl.source = src
		ctrl.assemblies = [asm]
		controllers.append(ctrl)
		assemblies.append(asm)


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	_label = Label.new()
	_label.position = Vector2(16, 12)
	_label.add_theme_font_size_override("font_size", 18)
	layer.add_child(_label)
	_update_hud()


func _physics_process(delta: float) -> void:
	for c in controllers:
		c.tick(delta)

	assemblies = assemblies.filter(func(a): return is_instance_valid(a))
	for a in assemblies:
		a.step_physics(delta)

	_update_fire(delta)

	if is_instance_valid(player_assembly):
		_update_hud()


func _update_fire(delta: float) -> void:
	_fire_cd = maxf(_fire_cd - delta, 0.0)
	if not is_instance_valid(player_assembly) or player_slot < 0:
		return
	# 必须每帧从槽位取：Controller 每帧都会换成新的 InputFrame，持有旧引用会永远读到空输入
	var f := players.frame(player_slot)
	if not f.fire or _fire_cd > 0.0:
		return
	_fire_cd = FIRE_COOLDOWN
	combat.spawn_bullet(
		player_assembly.get_muzzle_position(),
		player_assembly.get_control_forward(),
		BULLET_SPEED,
		BULLET_DAMAGE,
		Types.Faction.PLAYER,
		player_assembly
	)


func _update_hud() -> void:
	var drift_txt := ""
	if is_instance_valid(player_assembly) and player_assembly.drifting:
		drift_txt = "    · 漂移"
	_label.text = "%s    击杀 %d / %d    [1-6 换型号 · Q/E 横移]%s" % [
		DemoDefs.model_name(_current_model), score, MINOTAUR_COUNT, drift_txt
	]


func _on_assembly_destroyed(assembly) -> void:
	if assembly == player_assembly:
		player_assembly = null
		_label.text = "载具损毁 · %s · 击杀 %d" % [DemoDefs.model_name(_current_model), score]
		return
	score += 1
	_update_hud()


func _random_safe_position() -> Vector2:
	var fallback := Vector2.ZERO
	for _i in 120:
		var pos := Vector2(
			_rng.randf_range(-MAP_RANGE, MAP_RANGE),
			_rng.randf_range(-MAP_RANGE, MAP_RANGE)
		)
		fallback = pos
		var ok := true
		for center in _wall_centers:
			if pos.distance_to(center) < SAFE_RADIUS:
				ok = false
				break
		if ok:
			return pos
	return fallback
