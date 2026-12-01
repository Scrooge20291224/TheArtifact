extends Node2D

## 「猎杀牛头人」重制版：用新架构的最小可跑组装。
## 玩家 = 单模块载具（核心 + 控制器 + 四推进器），牛头人 = 单模块逃跑 AI，
## 墙是 Nature 的实体阻挡层，子弹走形状归因 → 生命周期 → 析构。

const MAP_RANGE := 1200.0
## 当前是"靶子测试场"：不生成墙与敌人，把中间场地空出来，让自转靶子能自由旋转。
## 需要恢复原样时把这两个数改回 60。
const WALL_COUNT := 0
const MINOTAUR_COUNT := 0
const WALL_MIN := 40.0
const WALL_MAX := 100.0
## 世界网格：给空旷场地一个视觉参照（纯绘制，不参与碰撞）
const GRID_STEP := 200.0
const GRID_RANGE := 1600.0
const SAFE_RADIUS := 120.0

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
var _current_model := 6

var score := 0
var _rng := RandomNumberGenerator.new()
var _wall_centers: Array = []
var _label: Label
## 右下角的装配体信号面板（只读，P1）。
## 用 preload 而不是 class_name：headless 运行不会扫描全局类，class_name 解析不到。
const SignalPanelScript = preload("res://ui/signal_panel.gd")
var signal_panel = null
## 场景里可对接的散件（测试 bake 用）
var debris: Array = []
var destroyed_count := 0
var _hint := ""


func _ready() -> void:
	_rng.randomize()
	_build_services()
	_spawn_nature()
	_spawn_player()
	_spawn_reference()
	_spawn_dock_target()
	_spawn_minotaurs()
	# 当前只测"行走式机动"：靶子与试验台都先不生成，场上只留玩家自己。
	# 需要时把下面两行加回来即可（_spawn_dummy / _spawn_debris 的定义都还在）。
	# _spawn_dummy()
	# _spawn_debris()
	_build_hud()
	bus.assembly_destroyed.connect(_on_assembly_destroyed)
	bus.assembly_disassembled.connect(_on_assembly_disassembled)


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
	# 武器能力不持有战斗系统，只广播开火意图，由这里接上生成子弹
	bus.bullet_requested.connect(combat.on_bullet_request)

	bake = BakeService.new(self)
	bake.bus = bus
	bake.nature = nature
	bake.lifecycle = lifecycle
	# 解体要新建刚体，生命周期只做判定，建节点交给烘焙服务（弱引用避免引用环）
	lifecycle.bake_ref = weakref(bake)
	# 子弹也是装配体：由战斗系统烘焙生成，主循环要把它纳入逐帧驱动
	combat.bake = bake
	bus.assembly_spawned.connect(_on_assembly_spawned)


## 运行时新生成的装配体（子弹等）立刻加入驱动列表
func _on_assembly_spawned(a) -> void:
	if a != null and not assemblies.has(a):
		assemblies.append(a)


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
		_add_wall(center, size)


## 加一道墙：静态碰撞体 + Nature 阻挡层。阻挡靠碰撞体，效果靠层描述。
func _add_wall(center: Vector2, size: Vector2) -> void:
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


## 测试用：出生点下方放一个鼠标瞄准模块。按 F 接上之后，在右下角面板里点
## "turn" 那一行，把来源改成 s1_aim·steer，转向就由鼠标瞄准接管，Q/E 立刻失效。
func _spawn_dock_target() -> void:
	var asm := bake.spawn_component([{
		"def": DemoDefs.mouse_aim(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	asm.position = Vector2(0.0, 84.0)
	debris.append(asm)
	assemblies.append(asm)


## 测试场参照物：一排距离标柱 + 四角参照墙。
## 标柱沿 +X 每 200px 一根、偏在轴线一侧，不挡前进路线，用来读"跑出去多远"；
## 四角墙给出边界感，撞上去也有实体反馈。
func _spawn_reference() -> void:
	for i in 5:
		_add_wall(Vector2(200.0 * float(i + 1), -220.0), Vector2(28.0, 64.0))
	for sx in [-1.0, 1.0]:
		for sy in [-1.0, 1.0]:
			_add_wall(Vector2(sx * 820.0, sy * 820.0), Vector2(160.0, 160.0))


## 世界网格：纯视觉参照，不参与碰撞。
## 没有它，空旷场地里判断不了"转向有没有转正、横移是不是真的垂直、走直线会不会歪"。
func _draw() -> void:
	var minor := Color(1.0, 1.0, 1.0, 0.06)
	var major := Color(0.45, 0.75, 1.0, 0.18)
	var x := -GRID_RANGE
	while x <= GRID_RANGE + 0.1:
		draw_line(Vector2(x, -GRID_RANGE), Vector2(x, GRID_RANGE),
			major if absf(x) < 0.1 else minor, 1.0)
		x += GRID_STEP
	var y := -GRID_RANGE
	while y <= GRID_RANGE + 0.1:
		draw_line(Vector2(-GRID_RANGE, y), Vector2(GRID_RANGE, y),
			major if absf(y) < 0.1 else minor, 1.0)
		y += GRID_STEP


func _spawn_player() -> void:
	# 测试场固定出生在网格原点、朝向 +X，这样参照物与坐标读数才对得上
	player_assembly = _make_player_assembly(
		DemoDefs.model_def(_current_model),
		Vector2.ZERO,
		0.0
	)

	var slot := players.claim_slot()
	var ctrl := Controller.new()
	ctrl.slot = slot
	ctrl.players = players
	ctrl.source = _player_source(_current_model)
	ctrl.assemblies = [player_assembly]
	controllers.append(ctrl)

	player_slot = slot
	assemblies.append(player_assembly)


## 行走式机动用另一套按键（WASD 全移动、Q/E 转向），其余型号沿用坦克式的 A/D 转向。
func _player_source(index: int):
	return InputSources.HumanMech.new() if DemoDefs.is_walker(index) else InputSources.Human.new()


func _make_player_assembly(def: ModuleDef, pos: Vector2, rot: float) -> AssemblyBody:
	def.sprite_path = "res://mech.png"
	def.input_group = &"player"
	# 玩家载具的装甲：比默认散件硬，用来观察"打不同部位伤害不同"
	def.armor = 20.0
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
		KEY_7:
			_swap_player_model(6)
		KEY_F:
			_try_dock()
		KEY_G:
			_try_undock()
		KEY_H:
			_hurt_first_module()
		KEY_Y:
			_repair_first_module()
		KEY_R:
			_use_ability(KEY_R)
		KEY_T:
			_use_ability(KEY_T)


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
	controllers[0].source = _player_source(index)
	player_assembly = _make_player_assembly(DemoDefs.model_def(index), pos, rot)
	controllers[0].assemblies = [player_assembly]
	assemblies.append(player_assembly)
	if signal_panel != null:
		signal_panel.target = player_assembly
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


## 多模块靶子（哑铃形，5 个模块）：
##   核心 — 左喷口 — 长杆 — 右喷口 — 配重
## 两个喷口各自独立、方向相反，同时点火成力偶 → 原地缓慢自转。
## 打核心 → 失去控制权，整块解体；打杆 → 杆断，核心端直飞、配重端失控且喷口作废。
func _spawn_dummy() -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(-163, 0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.spar_jet(true), "xform": Transform2D(0.0, Vector2(-133, 0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.spar_rod(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.spar_jet(false), "xform": Transform2D(0.0, Vector2(133, 0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.spar_weight(), "xform": Transform2D(0.0, Vector2(163, 0)), "faction": Types.Faction.HOSTILE},
	])
	# 放在出生点右侧，和左侧的试验台一起构成"一进场就能看到"的测试场
	var base: Vector2 = player_assembly.global_position if is_instance_valid(player_assembly) else Vector2.ZERO
	asm.position = base + Vector2(420.0, 0.0)
	asm.controller_module = asm.modules[0]
	# 连接图：核 — 左喷口 — 杆 — 右喷口 — 配重。
	# 打掉杆就等于把这条链从中间剪断，两端各成一个分量。
	for i in asm.modules.size() - 1:
		bake.link(asm.modules[i], asm.modules[i + 1])

	var ctrl := Controller.new()
	ctrl.slot = players.claim_slot()
	ctrl.players = players
	ctrl.source = InputSources.Spin.new()
	ctrl.assemblies = [asm]
	controllers.append(ctrl)
	assemblies.append(asm)


func _spawn_debris() -> void:
	var base: Vector2 = player_assembly.global_position if is_instance_valid(player_assembly) else Vector2.ZERO
	# 测试散件统一摆在出生点旁边的一块"试验台"区域，按编号左右排开，
	# 不再散落在场地各处，避免和后续测试内容混在一起。
	_spawn_loadout(base)


## 测试散件集中放在出生点左侧的试验台，从左到右按编号排开，头顶带编号标签。
## 对接后模块继承载具的输入组，武器才会开始读开火键。
func _spawn_loadout(base: Vector2) -> void:
	var bench: Vector2 = base + Vector2(-320.0, 0.0)
	var defs: Array = [
		# 后坐力对照：橙=重弹（0.4 质量），蓝=轻弹（0.02 质量），出膛速度都是 950
		{"def": DemoDefs.weapon_recoil_heavy(), "tag": "#1 重弹 0.4"},
		{"def": DemoDefs.weapon_recoil_light(), "tag": "#2 轻弹 0.02"},
	]
	for i in defs.size():
		var asm := bake.spawn_component([{
			"def": defs[i]["def"],
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.NEUTRAL,
		}])
		asm.position = bench + Vector2(float(i) * 170.0, 0.0)
		var tag := Label.new()
		tag.text = defs[i]["tag"]
		tag.position = Vector2(-40.0, -44.0)
		tag.add_theme_font_size_override("font_size", 11)
		asm.add_child(tag)
		debris.append(asm)
		assemblies.append(asm)


## 两个装配体表面的最近距离（顶点对顶点近似）。
## 不能用刚体原点算距离：对接后形状会向外延伸，车头可能离原点很远，
## 用原点判断会变成"只有屁股附近才能对接"。
func _surface_gap(a, b) -> float:
	var best := INF
	for ma in a.modules:
		var xa: Transform2D = a.global_transform * ma.local_xform
		var pa: PackedVector2Array = ma.def.polygon
		for mb in b.modules:
			var xb: Transform2D = b.global_transform * mb.local_xform
			var pb: PackedVector2Array = mb.def.polygon
			for i in pa.size():
				var va: Vector2 = xa * pa[i]
				for j in pb.size():
					best = minf(best, va.distance_to(xb * pb[j]))
	return best


## 对接最近的散件。吸附位置由 BakeService 按最近边几何自动对齐。
func _try_dock() -> void:
	if not is_instance_valid(player_assembly):
		return
	var best = null
	var best_d := 60.0
	for d in debris:
		if not is_instance_valid(d) or d.modules.is_empty():
			continue
		var dist: float = _surface_gap(player_assembly, d)
		if dist < best_d:
			best_d = dist
			best = d
	if best == null:
		_hint = "附近没有可对接的散件"
		return
	var m = best.modules[0]
	debris.erase(best)
	if bake.dock(player_assembly, m):
		_hint = "已对接 %s" % m.def.id
	else:
		_hint = "对接被拒绝（发起方无活跃核心）"
	bake.check_control(player_assembly)


## 解除最近接入的模块（严格后进先出）。
func _try_undock() -> void:
	if not is_instance_valid(player_assembly):
		return
	if player_assembly.dock_order.is_empty():
		_hint = "没有可解除的模块"
		return
	var target = player_assembly.dock_order.back()
	if target == null:
		return
	var nb = bake.undock(player_assembly, target)
	if nb != null:
		debris.append(nb)
		assemblies.append(nb)
		_hint = "已解除 %s" % target.def.id
		# 它提供的输出原本在给别的模块供料的话，那些输入槽已经被自动恢复成默认了
		if player_assembly.last_released > 0:
			_hint += "（%d 路输入已恢复默认）" % player_assembly.last_released
	bake.check_control(player_assembly)
	if nb != null:
		bake.check_control(nb)


## H 打一下：先打成残骸，再打才彻底消失。两段血量分别验证。
func _hurt_first_module() -> void:
	if not is_instance_valid(player_assembly) or player_assembly.modules.is_empty():
		return
	var m = player_assembly.modules[0]
	if m.state == Types.State.ACTIVE:
		lifecycle.damage(player_assembly, m, m.hp + 1.0)
		_hint = "%s 被打成残骸（可修）" % m.def.id
	else:
		lifecycle.damage(player_assembly, m, m.wreck_hp + 1.0)
		_hint = "%s 彻底消失" % m.def.id


func _repair_first_module() -> void:
	if not is_instance_valid(player_assembly):
		return
	for m in player_assembly.modules:
		if m.state == Types.State.WRECK:
			if lifecycle.repair(player_assembly, m):
				_hint = "已修复 %s" % m.def.id
				return
	_hint = "没有需要修复的模块"


## 触发监听该按键的载具能力。
func _use_ability(key: int) -> void:
	if not is_instance_valid(player_assembly):
		return
	var n: int = player_assembly.try_abilities(key)
	if n > 0:
		_hint = "能力触发 ×%d" % n
	else:
		_hint = "该键没有对应能力"


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	_label = Label.new()
	_label.position = Vector2(16, 12)
	_label.add_theme_font_size_override("font_size", 18)
	layer.add_child(_label)
	# 右下角的装配体信号面板（只读）：输入口显示当前从哪儿拿输入，输出口只列口
	signal_panel = SignalPanelScript.new()
	add_child(signal_panel)
	signal_panel.target = player_assembly
	_update_hud()


func _physics_process(delta: float) -> void:
	for c in controllers:
		c.tick(delta)

	assemblies = assemblies.filter(func(a): return is_instance_valid(a))
	for a in assemblies:
		a.step_physics(delta)

	if is_instance_valid(player_assembly):
		_update_hud()


func _update_hud() -> void:
	var drift_txt := ""
	if is_instance_valid(player_assembly) and player_assembly.drifting:
		drift_txt = "    · 漂移"
	var bake_txt := ""
	if is_instance_valid(player_assembly):
		var asm = player_assembly
		var com: Vector2 = asm.center_of_mass
		bake_txt = "\n速度 %.0f px/s   模块 %d   形状 %d   质量 %.2f   质心 (%.1f, %.1f)   惯量 %.0f   ω %.2f" % [
			asm.linear_velocity.length(),
			asm.modules.size(), asm._shape_to_module.size(), asm.mass,
			com.x, com.y, asm.inertia, asm.angular_velocity
		]
	_label.text = "%s    击杀 %d / %d    析构 %d    [1-7 换型号 · F 对接 · G 解除 · 左键开火（需对接武器） · H 打残骸 · Y 修复 · R 助推 · T 悬浮 · 机甲用 WASD 移动 / QE 转向]%s%s" % [
		DemoDefs.model_name(_current_model), score, MINOTAUR_COUNT, destroyed_count, drift_txt, bake_txt
	]
	if _hint != "":
		_label.text += "\n> " + _hint


func _on_assembly_destroyed(assembly) -> void:
	if assembly == player_assembly:
		player_assembly = null
		_label.text = "载具损毁 · %s · 击杀 %d" % [DemoDefs.model_name(_current_model), score]
		return
	destroyed_count += 1
	score += 1
	_update_hud()


## 失控解体：模块没有消失，只是各自散开，所以不记击杀。
func _on_assembly_disassembled(assembly) -> void:
	assemblies.erase(assembly)
	if assembly == player_assembly:
		player_assembly = null
		_hint = "核心被打瘫，载具解体 · 模块还在场上"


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
