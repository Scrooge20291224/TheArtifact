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
## 场景 16：两块悬浮盾是独立刚体，不是玩家身上的模块。
## _shield_rails 存 ShieldRail 能力（按键只改它的 slide_target），_shield_asms 用来读血量与加碰撞例外。
var _shield_asms: Array = []
var _shield_rails: Array = []
var _shields_closed := false
## 测试场固定一个载具。当前切回机甲（6）验收环绕跟随；要坦克改成 0。
var _current_model := 6

var score := 0
var _rng := RandomNumberGenerator.new()
var _wall_centers: Array = []
var _label: Label
## 右下角的装配体信号面板（只读，P1）。
## 用 preload 而不是 class_name：headless 运行不会扫描全局类，class_name 解析不到。
const SignalPanelScript = preload("res://ui/signal_panel.gd")
var signal_panel = null
var destroyed_count := 0
var _hint := ""

## 测试阶段：按 TESTPLAN.md 逐条推进，改这个常量就是切换场景配置。
## 1 对接资格 · 2 打断后捡零件 · 3 UAV 会动 · 4 打掉核心后可捡 · 5 雷达自动瞄准
## 3 与 4 共用同一套场景：3 验"会动"，4 验"核心打掉后整块能捡"。
## 9 留给 UAV 环绕（未实现）；10 = 浮动件 + 位姿伺服；11 = W1 无线链路；
## 12 = W2 指挥（右键点地 → 僚机自己开过去）；13 = W3 位姿上报（核心 pos/fwd → 无线 → 回显件）；
## 14 = W4 伺服（浮动件的目标位姿改走 pos/fwd 信号）；15 = W5 环绕（策略每帧改 bearing）；
## 16 = 实体盾原型（双盾开合、跳弹、走火扣盾血）。伤害必须开，所以 DEBUG_MODE 关掉。
const TEST_STAGE := 16

## 调试模式：测试期间关掉碰撞伤害（碰撞本身仍在，只是不结算伤害）。
## 目的是保护无线模块这类一撞就碎的测试件；正式内容前改回 false。
const DEBUG_MODE := false

## 无线链路：按键能配对的装配体距离（链路本身的有效半径写在模块定义上）。
const LINK_PICK_RANGE := 260.0


## 阶段 13 的位姿回显层：画在所有装配体之上，只读 pose_rx 的输入口。
## 单独一层是为了让十字与朝向线不被车体盖住——父节点的 _draw 总是在子节点之前。
class PoseEcho extends Node2D:
	var host = null
	var recv = null

	func _process(_delta: float) -> void:
		queue_redraw()

	func _draw() -> void:
		if not is_instance_valid(host) or not is_instance_valid(recv):
			return
		var p: Vector2 = host.point_value(recv, &"pos")
		if not p.is_finite():
			return
		var c := Color(0.45, 0.90, 1.0, 0.95)
		draw_circle(p, 12.0, c, false, 2.0)
		draw_line(p - Vector2(18.0, 0.0), p + Vector2(18.0, 0.0), c, 1.5)
		draw_line(p - Vector2(0.0, 18.0), p + Vector2(0.0, 18.0), c, 1.5)
		var f: Vector2 = host.point_value(recv, &"fwd")
		if f.is_finite() and f.length() > 0.001:
			draw_line(p, p + f.normalized() * 48.0, c, 3.0)


## 哪些测试阶段需要"已解锁位姿上报"的核心：W3/W4，以及被 W4 迁移后的阶段 10。
func _player_needs_pose() -> bool:
	return TEST_STAGE == 10 or TEST_STAGE >= 13


## 不同阶段往场上放不同的对照物，玩家一侧的配置始终不动
func _apply_test_stage() -> void:
	match TEST_STAGE:
		1:
			_spawn_dock_pair()
			_spawn_armed_pair(Vector2(420.0, 0.0))
		2:
			_spawn_dummy()
		3, 4:
			_spawn_uav(Vector2(420.0, 0.0))
		5:
			_spawn_dock_target()
			_spawn_uav(Vector2(520.0, 0.0))
		6:
			_spawn_dock_target()
			_spawn_missile(Vector2(-260.0, 0.0))
			_spawn_uav(Vector2(520.0, 0.0))
		7:
			# 自动炮台：与阶段 5 同场，靠接线把"锁定"变成"开火"
			_spawn_dock_target()
			_spawn_uav(Vector2(520.0, 0.0))
		8:
			# 火控提前量：配件进场就装好（手动对接太麻烦，撞一下还会撞坏），
			# 场上只留两个观察靶
			_install_stage8_kit()
			_spawn_loose_gun(Vector2(210.0, -90.0), true)
			_spawn_loose_gun(Vector2(210.0, 90.0), false)
			_spawn_shuttle(Vector2(560.0, -340.0))
		9:
			pass
		10:
			# 浮动件：一个已经连好的 + 一个散放的（供手动连接）
			_install_stage10_floater()
		11:
			# W1 无线链路：玩家自带无线模块与雷达，场上一台无核僚机
			_install_stage11_kit()
			_spawn_wingman(Vector2(380.0, 0.0))
		12:
			# W2 指挥：玩家多一块指挥模块，僚机换 Goto 机壳
			_install_stage12_kit()
			_spawn_wingman_nav(Vector2(380.0, 0.0))
		13:
			# W3 位姿上报：核心带 pos/fwd，场上一块无动力的位姿回显件
			_install_stage13_kit()
			_spawn_pose_marker(Vector2(320.0, 0.0))
		14:
			# W4 伺服：浮动件的目标位姿走 pos/fwd 信号，进场即配对
			_install_stage14_kit()
			_spawn_servo_floater(Vector2(70.0, -70.0), -35.0, 0.0)
		15:
			# W5 环绕：同一个伺服，加一个每帧改 bearing 的策略
			_install_stage14_kit()
			_spawn_servo_floater(Vector2(70.0, -70.0), -35.0, 0.0, 35.0)
			_hint = "已自动配对：浮动件贴着外壳绕圈（35°/s）；碰撞后会自己回到轨道"
		16:
			# 场景 16：实体盾原型。玩家是机甲 + 屋顶内朝正前的枪，
			# 两块盾是独立刚体，V 切换开/闭，B 从右侧打一发测试弹。
			_install_stage14_kit()
			_spawn_shields()
			_spawn_enemies()
			_hint = "V 盾开合 · B 测试弹 · 合盾时开火会打自家盾 · 三门敌炮台朝你开火（打掉核心即失效）"
		_:
			pass
	# 每个阶段都补一把枪：射击是通用手段，不该因为换场景就缺席
	if TEST_STAGE < 8 or TEST_STAGE == 9:
		_spawn_gun(Vector2(-160.0, 0.0))


## 测试便利：把模块直接装到玩家身上。
## 合并会自己做边对齐，所以只要把散件放在车身附近，它会自己贴上去。
## 返回装好的模块对象（装不上返回 null），由调用方再接线。
func _install_on_player(def: ModuleDef, offset: Vector2):
	var asm := bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.PLAYER,
	}])
	asm.global_position = player_assembly.global_position + offset
	var m = asm.modules[0]
	assemblies.append(asm)
	if not bake.merge(player_assembly, asm):
		return null
	return m


## 阶段 8 的套装：瞄准 + r1 雷达 + r2 雷达 + 机炮，装好并接好线。
## 默认接的是 r2（带提前量），要对比就在面板把 s1_aim·aim 改接 r1。
func _install_stage8_kit() -> void:
	# 火控只装带提前量的雷达（原始雷达封存，不再进场），装在车尾
	var radar = _install_on_player(DemoDefs.radar_lead(), Vector2(-62.0, 0.0))
	var hull = player_assembly.controller_module
	if hull == null:
		return
	# 鼠标瞄准已整合进核心：核把自己的 steer 输出接回自己的 turn 输入
	player_assembly.set_signal_override(hull, &"turn", hull, &"steer")
	if radar != null:
		player_assembly.set_signal_override(hull, &"aim", radar, &"aim_point")
	# 雷达的 muzzle 插座故意留空：没接之前按默认 950 解算，
	# 玩家自己把枪对接上来、再接上这根线，提前量才会按那把枪的真实弹速算
	_hint = "F 对接车前的枪（快 1500 / 慢 950）→ 面板把 雷达·muzzle 接到 枪·muzzle_speed → 右键锁靶"


## 场上放一把没主的枪：单模块、无核，玩家开过去按 F 就能并进车体
func _spawn_loose_gun(pos: Vector2, fast: bool) -> void:
	var def: ModuleDef = DemoDefs.weapon_cannon_fast() if fast else DemoDefs.weapon_cannon()
	var asm := bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.PLAYER,
	}])
	if asm == null:
		return
	asm.position = pos
	assemblies.append(asm)


## 阶段 10 的浮动件：一个已连好（车头左前）+ 一个散放（按 U 手动连）。
## 链路本身走无线模块的 peer，浮动件不再靠"一根指针"挂到玩家身上。
func _install_stage10_floater() -> void:
	if not is_instance_valid(player_assembly):
		return
	# 玩家先装一块无线模块，配对才能成立（发起方必须有活跃核心）。
	# W4 起伺服的目标位姿走信号，所以要 2 槽：pos + fwd。
	var wl = _install_on_player(DemoDefs.wireless(2), Vector2(0.0, -56.0))
	var core = player_assembly.controller_module
	if wl != null and core != null:
		player_assembly.set_signal_override(wl, &"tx0", core, &"pos")
		player_assembly.set_signal_override(wl, &"tx1", core, &"fwd")
	var base: Vector2 = player_assembly.global_position
	var linked = _spawn_floater(base + Vector2(70.0, -70.0), -35.0, 0.0, "P-1 浮动件（已连）")
	if linked != null:
		player_assembly.pair_wireless(linked.wireless_module())
	_spawn_floater(base + Vector2(-70.0, 90.0), 140.0, 90.0, "P-2 浮动件（U 连接）")
	_hint = "U 连接 / 断开最近的浮动件"


## 场上放一块无核浮动件。它不并入玩家——无线链路只是控制权，不是拓扑。
## 伺服的目标位姿走本件无线槽：rx0 → pos、rx1 → fwd，配对后才有值。
func _spawn_floater(pos: Vector2, bearing_deg: float, spin_deg: float, text: String, orbit_rate := 0.0):
	var asm := bake.spawn_component([
		{"def": DemoDefs.floater(bearing_deg, spin_deg, 14.0, orbit_rate), "xform": Transform2D.IDENTITY, "faction": Types.Faction.PLAYER},
		{"def": DemoDefs.wireless(2), "xform": Transform2D.IDENTITY, "faction": Types.Faction.PLAYER},
	])
	asm.global_position = pos
	if is_instance_valid(player_assembly):
		asm.rotation = player_assembly.rotation + deg_to_rad(spin_deg)
	var box = null
	for m in asm.modules:
		if m.def.id == &"p1_floater":
			box = m
	var wl = asm.wireless_module()
	if box != null and wl != null:
		asm.set_signal_override(box, &"pos", wl, &"pos")
		asm.set_signal_override(box, &"fwd", wl, &"fwd")
	var tag := Label.new()
	tag.text = text
	tag.position = Vector2(-34.0, -34.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)
	return asm


## 阶段 11 套装：雷达 + 无线模块，进场就装好并接好线。
## 接线：核心·aim ← 雷达·aim_point（鼠标 → 雷达）、核心·turn ← 核心·steer（自带鼠标瞄准）、
## 无线 tx0 ← 雷达·aim_point（把同一个瞄准点送过链路）。
func _install_stage11_kit() -> void:
	var radar = _install_on_player(DemoDefs.radar_lead(), Vector2(-62.0, 0.0))
	var wl = _install_on_player(DemoDefs.wireless(), Vector2(0.0, -56.0))
	var hull = player_assembly.controller_module
	if hull == null:
		return
	player_assembly.set_signal_override(hull, &"turn", hull, &"steer")
	if radar != null:
		player_assembly.set_signal_override(hull, &"aim", radar, &"aim_point")
		if wl != null:
			player_assembly.set_signal_override(wl, &"tx0", radar, &"aim_point")
	_hint = "U 配对僚机 → 僚机舵量跟随鼠标；再按 U 断开 → 僚机失速"


## 无核僚机：机身 + 无线模块。它不并入玩家，只通过一条配对链路受控。
func _spawn_wingman(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.wingman_hull(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.wireless(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
	])
	asm.global_position = pos
	var hull = null
	for m in asm.modules:
		if m.def.id == &"wg1_hull":
			hull = m
	var wl = asm.wireless_module()
	if hull != null and wl != null:
		# 僚机自己的三条线：瞄准 ← 无线槽、转向 ← 自己的瞄准、油门 ← 自己的脚本
		asm.set_signal_override(hull, &"aim", wl, &"aim_point")
		asm.set_signal_override(hull, &"turn", hull, &"steer")
		asm.set_signal_override(hull, &"drive", hull, &"throttle")
	var tag := Label.new()
	tag.text = "WG-1 僚机（U 配对）"
	tag.position = Vector2(-30.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 12 套装：雷达 + 无线模块 + 指挥模块，进场就装好并接好线。
## 接线：核心·aim ← 雷达·aim_point、核心·turn ← 核心·steer（鼠标瞄准照旧）、
## 无线 tx0 ← 指挥·cmd（右键点地的坐标过链路，僚机才知道该去哪儿）。
func _install_stage12_kit() -> void:
	var radar = _install_on_player(DemoDefs.radar_lead(), Vector2(-62.0, 0.0))
	var wl = _install_on_player(DemoDefs.wireless(), Vector2(0.0, -56.0))
	var cmd = _install_on_player(DemoDefs.command_module(), Vector2(0.0, 56.0))
	var hull = player_assembly.controller_module
	if hull == null:
		return
	player_assembly.set_signal_override(hull, &"turn", hull, &"steer")
	if radar != null:
		player_assembly.set_signal_override(hull, &"aim", radar, &"aim_point")
	if wl != null and cmd != null:
		player_assembly.set_signal_override(wl, &"tx0", cmd, &"aim_point")
	_hint = "U 配对僚机 → 右键点地指挥；右键点敌人仍是雷达锁定"


## W2 僚机：机身（Goto）+ 无线模块。无核，必须靠配对链路才受控。
func _spawn_wingman_nav(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.wingman_nav_hull(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.wireless(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
	])
	asm.global_position = pos
	var hull = null
	for m in asm.modules:
		if m.def.id == &"wg2_nav":
			hull = m
	var wl = asm.wireless_module()
	if hull != null and wl != null:
		# 僚机自己的三条线：目标 ← 无线槽、转向 ← 自己的 Goto、油门 ← 自己的 Goto
		asm.set_signal_override(hull, &"target", wl, &"aim_point")
		asm.set_signal_override(hull, &"turn", hull, &"steer")
		asm.set_signal_override(hull, &"drive", hull, &"throttle")
	var tag := Label.new()
	tag.text = "WG-2 僚机（右键指挥）"
	tag.position = Vector2(-30.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 13 套装：玩家装一块 2 槽无线模块，把核心的 pos / fwd 送出去。
## 核心本身在 _spawn_player 里用"已解锁位姿上报"的版本生成。
func _install_stage13_kit() -> void:
	var wl = _install_on_player(DemoDefs.wireless(2), Vector2(0.0, -56.0))
	var core = player_assembly.controller_module
	if core == null or wl == null:
		return
	player_assembly.set_signal_override(wl, &"tx0", core, &"pos")
	player_assembly.set_signal_override(wl, &"tx1", core, &"fwd")
	_hint = "U 配对姿态回显件 → 十字与朝向线跟随你的车位姿（链路 620）"


## W3 位姿回显件：无核、无动力，只收 pos/fwd。
## 回显层 PoseEcho 按收到的坐标画十字与朝向线，验证"位姿真的过了信号"。
func _spawn_pose_marker(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.pose_receiver(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.PLAYER},
		{"def": DemoDefs.wireless(2), "xform": Transform2D.IDENTITY, "faction": Types.Faction.PLAYER},
	])
	asm.global_position = pos
	var recv = null
	for m in asm.modules:
		if m.def.id == &"pose_rx":
			recv = m
	var wl = asm.wireless_module()
	if recv != null and wl != null:
		asm.set_signal_override(recv, &"pos", wl, &"pos")
		asm.set_signal_override(recv, &"fwd", wl, &"fwd")
	var echo := PoseEcho.new()
	echo.host = asm
	echo.recv = recv
	echo.z_index = 5
	add_child(echo)
	var tag := Label.new()
	tag.text = "POSE-1 位姿回显（U 配对）"
	tag.position = Vector2(-34.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 14 套装：玩家装 2 槽无线，把核心 pos/fwd 送出去。
## 浮动件由 _spawn_servo_floater 生成，进门就自动配对，省去手动 U。
func _install_stage14_kit() -> void:
	# 无线已随车体内置，不再外挂；这里只负责把核心的位姿接到无线槽
	var wl = player_assembly.wireless_module()
	var core = player_assembly.controller_module
	if core == null or wl == null:
		return
	# 鼠标瞄准：核心的 steer 输出接回自己的 turn 输入，指哪转哪
	player_assembly.set_signal_override(core, &"turn", core, &"steer")
	player_assembly.set_signal_override(wl, &"tx0", core, &"pos")
	player_assembly.set_signal_override(wl, &"tx1", core, &"fwd")
	_hint = "已自动配对：浮动件贴住宿主左前方；撞歪/急转后应自己拉回（验收 静止 1px / 急转 3px）"


## W4 浮动件：伺服的目标位姿走信号（rx0→pos、rx1→fwd），生成后立即配对。
func _spawn_servo_floater(pos: Vector2, bearing_deg: float, spin_deg: float, orbit_rate := 0.0) -> void:
	var asm = _spawn_floater(pos, bearing_deg, spin_deg, "FL-1 浮动件（信号伺服）", orbit_rate)
	if asm == null or not is_instance_valid(player_assembly):
		return
	player_assembly.pair_wireless(asm.wireless_module())


## 场景 16：生成左右两块悬浮盾。
## 它们不并入玩家（独立刚体，质量与质心都不共享），只是由伺服挂靠在宿主旁边；
## 伺服直接拿宿主引用算目标位姿——正式版应改走 pos/fwd 链路，原型先省掉配对。
func _spawn_shields() -> void:
	_shield_asms.clear()
	_shield_rails.clear()
	if not is_instance_valid(player_assembly):
		return
	for side in [-1.0, 1.0]:
		var def := DemoDefs.shield(side)
		var asm := bake.spawn_component([{
			"def": def,
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.PLAYER,
		}])
		var rail = null
		for m in asm.modules:
			for a in m.def.abilities:
				if a is Abilities.ShieldRail:
					rail = a
		if rail == null:
			continue
		rail.host = player_assembly
		rail.slide = 0.0
		rail.slide_target = 0.0
		asm.global_position = player_assembly.global_transform * rail.open_offset
		asm.rotation = player_assembly.rotation + deg_to_rad(rail.tilt_deg)
		_shield_asms.append(asm)
		_shield_rails.append(rail)
		assemblies.append(asm)
	# 两块盾合拢时尖端会互相重叠 4px（防正中一条缝漏弹），
	# 所以它们之间必须免碰撞，否则伺服会被自己的几何顶开、尖顶一直抖。
	if _shield_asms.size() == 2:
		_shield_asms[0].add_collision_exception_with(_shield_asms[1])
		_shield_asms[1].add_collision_exception_with(_shield_asms[0])


## 场景 16：三台敌方悬浮炮台，围在出生点周围。
## 它们不移动，只慢慢转向并朝玩家开火；打掉核心（单模块就是整台）即失效。
func _spawn_enemies() -> void:
	if not is_instance_valid(player_assembly):
		return
	var spots := [
		Vector2(-520.0, 0.0),
		Vector2(300.0, -430.0),
		Vector2(300.0, 430.0),
	]
	for p in spots:
		var asm := bake.spawn_component([{
			"def": DemoDefs.enemy_turret(),
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.HOSTILE,
		}])
		asm.position = p
		# 出生就朝向玩家：省掉开场原地转半圈
		asm.rotation = (player_assembly.global_position - p).angle()
		asm.controller_module = asm.modules[0]
		# 原型直接塞玩家引用；正式版应改成雷达锁定 + 链路
		for a in asm.modules[0].def.abilities:
			if a is Abilities.TurretAI:
				a.target = player_assembly
		assemblies.append(asm)


## 开盾/合盾：只改伺服的目标进度，实际滑移由 ShieldRail 按 slide_rate 走完。
func _toggle_shields() -> void:
	_shields_closed = not _shields_closed
	for r in _shield_rails:
		r.slide_target = 1.0 if _shields_closed else 0.0
	_hint = "盾：%s（0.33 秒行程）" % ("合拢成尖顶" if _shields_closed else "张开护侧翼")


## 场景 16 的测试弹：从玩家右侧 520px 处朝当前质心打一发。
## 玩家转向即可改变入射角：正对时打尖顶，转过 30°/60° 后会打在斜面上。
func _test_shot() -> void:
	if not is_instance_valid(player_assembly):
		return
	var com: Vector2 = player_assembly.global_transform * player_assembly.center_of_mass
	var origin: Vector2 = player_assembly.global_position + Vector2(520.0, 0.0)
	var dir: Vector2 = (com - origin).normalized()
	combat.spawn_bullet(origin, dir, 1000.0, DemoDefs.test_slug(), Types.Faction.HOSTILE)
## 它是"无核单模块"装配体，所以天然在对接候选里。
func _spawn_gun(pos: Vector2) -> void:
	var asm := bake.spawn_component([{
		"def": DemoDefs.weapon_cannon(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	asm.position = pos
	var tag := Label.new()
	tag.text = "W-1 机炮（F 对接，按住左键开火）"
	tag.position = Vector2(-30.0, -46.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 6 的挂载态导弹：无核单模块，挂在车上就是一发弹药，G 解除即发射。
func _spawn_missile(pos: Vector2) -> void:
	var asm := bake.spawn_component([{
		"def": DemoDefs.missile(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	asm.position = pos
	var tag := Label.new()
	tag.text = "M-1 导弹（F 挂载 / G 发射）"
	tag.position = Vector2(-40.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 8 的火控雷达：和 r1 外观不同，面板里一眼能区分接的是哪一台。
func _spawn_lead_radar(pos: Vector2) -> void:
	var asm := bake.spawn_component([{
		"def": DemoDefs.radar_lead(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	asm.position = pos
	var tag := Label.new()
	tag.text = "R-2 雷达（带提前量）"
	tag.position = Vector2(-56.0, -44.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 阶段 8 的横穿靶：有核但没有任何推进，只给一个侧向初速，自己不会加速也不会转向。
## 已从测试场撤掉（妨碍视线，且往返靶已足够验证提前量），保留定义备查。
func _spawn_crosser(pos: Vector2) -> void:
	var asm := bake.spawn_component([{
		"def": DemoDefs.spar_core(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}])
	asm.position = pos
	asm.linear_velocity = Vector2(0.0, 170.0)
	var tag := Label.new()
	tag.text = "横穿靶（侧向 170）"
	tag.position = Vector2(-46.0, -40.0)
	tag.add_theme_font_size_override("font_size", 11)
	asm.add_child(tag)
	assemblies.append(asm)


## 圆周巡逻型 UAV：脚本给固定油门 + 固定舵量，机身带前进组与一对纯转向喷口。
## 前进与转向复合 = 圆周运动；半径由"速度 ÷ 角速度"决定，不是写死的轨迹。
## 场上不给它加墙：它要能一直绕圈，而不是顶在墙上推。
func _spawn_shuttle(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.uav_shuttle(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE},
	])
	if asm == null:
		return
	asm.position = pos
	asm.controller_module = asm.modules[0]
	# 靶子自己的方波油门喂给自己的推力口：模块 → 自己的输入槽，不需要外部操作者
	asm.set_signal_override(asm.modules[0], &"lift", asm.modules[0], &"throttle")
	assemblies.append(asm)


## UAV：核心兼脚本模块 + 机身，两个模块烘焙成一块。
## 关键点是它**没有 Controller**：油门全部来自脚本模块的输出口，
## 通过一条显式接线的输入槽喂给机身喷口——没有自动配对，接线必须写在这里。
## 正前方放一道墙，用来验证"撞墙不绕路"：它会一直顶着墙推。
func _spawn_uav(pos: Vector2) -> void:
	var asm := bake.spawn_component([
		{"def": DemoDefs.uav_script(), "xform": Transform2D(0.0, Vector2(-38.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.uav_body(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE},
	])
	asm.position = pos
	bake.link(asm.modules[0], asm.modules[1])

	var script_mod = null
	var body_mod = null
	for m in asm.modules:
		if m.def.id == &"uav_script":
			script_mod = m
		elif m.def.id == &"uav_body":
			body_mod = m
	asm.controller_module = script_mod
	if script_mod != null and body_mod != null:
		asm.set_signal_override(body_mod, &"move_fwd", script_mod, &"throttle")
	assemblies.append(asm)

	# 挡在航线上的一道短墙：撞上去不绕路是设定，不是缺陷
	_add_wall(pos + Vector2(280.0, 0.0), Vector2(60.0, 260.0))


## 无核两模块分量：测"整块合并"用；它在候选里，应该能被 F 选中
func _spawn_dock_pair() -> void:
	var asm = bake.spawn_component([
		{"def": DemoDefs.spar_rod(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.spar_weight(), "xform": Transform2D(0.0, Vector2(140.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	])
	# 放远一点：这根杆 240 长，贴太近会和玩家初始形状重叠
	asm.position = Vector2(260.0, 140.0)
	bake.link(asm.modules[0], asm.modules[1])
	assemblies.append(asm)


## 有核对照：它必须是"选中不了"的，用来验证对接资格
func _spawn_armed_pair(pos: Vector2) -> void:
	var asm = bake.spawn_component([{
		"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY, "faction": Types.Faction.HOSTILE,
	}])
	asm.position = pos
	asm.controller_module = asm.modules[0]
	assemblies.append(asm)


func _ready() -> void:
	AssemblyBody.collision_damage_enabled = not DEBUG_MODE
	_rng.randomize()
	_build_services()
	_spawn_nature()
	_spawn_player()
	# 火控测试要完全无遮挡的场地：网格保留（纯视觉），标柱与参照墙都不放
	if TEST_STAGE != 8:
		_spawn_reference()
	_apply_test_stage()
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
	# 瞄准模块：输入 aim_point（默认 player.mouse_world）→ 输出 steer
	var aim := bake.spawn_component([{
		"def": DemoDefs.mouse_aim(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	aim.position = Vector2(-50.0, 78.0)
	assemblies.append(aim)
	# 雷达：输入 aim_point（默认鼠标）→ 输出 aim_point（锁定点 / 透传）
	var radar := bake.spawn_component([{
		"def": DemoDefs.radar(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
	}])
	radar.position = Vector2(50.0, 78.0)
	assemblies.append(radar)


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
		DemoDefs.model_def(_current_model, _player_needs_pose()),
		Vector2.ZERO,
		0.0,
		TEST_STAGE >= 14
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


func _make_player_assembly(def: ModuleDef, pos: Vector2, rot: float, builtin_wireless := false) -> AssemblyBody:
	def.sprite_path = "res://mech.png"
	def.input_group = &"player"
	# 玩家载具的装甲：比默认散件硬，用来观察"打不同部位伤害不同"
	def.armor = 20.0
	var specs := [{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.PLAYER,
	}]
	if builtin_wireless:
		# 内置无线：和车体一起烘焙，不占对接端口、不挂在外侧。
		# 质心在车体中心，所以不会像外挂件那样把整车的惯量/质心拽偏。
		specs.append({
			"def": DemoDefs.wireless(2),
			"xform": Transform2D.IDENTITY,
			"faction": Types.Faction.PLAYER,
		})
	if TEST_STAGE == 16:
		# 屋顶内朝正前的枪：和车体一起烘焙，位姿完全可控（走对接会歪在某个端口上）。
		# 枪口 = 模块局部 x 26，模块在整机 x 16 → 枪口在 x 42，正对前方尖顶。
		specs.append({
			"def": DemoDefs.weapon_cannon(),
			"xform": Transform2D(0.0, Vector2(16.0, 0.0)),
			"faction": Types.Faction.PLAYER,
		})
	var asm := bake.spawn_component(specs)
	asm.position = pos
	asm.rotation = rot
	asm.controller_module = asm.modules[0]

	var cam := Camera2D.new()
	cam.position_smoothing_enabled = true
	cam.position_smoothing_speed = 8.0
	asm.add_child(cam)
	return asm


## 测试场只保留一个载具：型号由 _current_model 固定，不再提供换型号按键。
func _unhandled_input(event: InputEvent) -> void:
	# 右键给雷达当"选目标"：点中敌人锁定、点空白解锁。
	# 不能放在左键上——左键是开火，一开枪就会点到自己锁定的目标，顺手把自己解锁了。
	# 面板（Control）会先吃掉点到它上面的点击，所以这里只会收到战场上的点击。
	if event is InputEventMouseButton:
		if event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
			_try_right_click(get_global_mouse_position())
		return
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match event.physical_keycode:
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
		KEY_U:
			_try_wireless_link()
		KEY_V:
			_toggle_shields()
		KEY_B:
			_test_shot()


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
## 打核心 → 失去控制权，但整块还在、可被对接；打杆 → 杆断，核心端直飞、配重端失控且喷口作废。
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


## 对接最近的可并装配体。
## 候选 = 场上所有「没有活跃核心」的装配体：野外散件、被切断的分量、被打掉核心的残骸车。
## 有活跃核心的不在候选里——那是别人还在开的车。
func _try_dock() -> void:
	if not is_instance_valid(player_assembly):
		return
	var best = null
	var best_d := 60.0
	for d in _docking_candidates():
		var dist: float = _surface_gap(player_assembly, d)
		if dist < best_d:
			best_d = dist
			best = d
	if best == null:
		_hint = "附近没有可对接的装配体"
		return
	# 合并会释放对方刚体，模块数要在合并前取
	var n: int = best.modules.size()
	if bake.merge(player_assembly, best):
		_hint = "已合并 %d 个模块" % n
	else:
		_hint = "合并被拒绝"


## 可对接候选：有模块、没有活跃核心、且不是玩家自己的装配体
func _docking_candidates() -> Array:
	var out: Array = []
	for a in assemblies:
		if not is_instance_valid(a) or a == player_assembly:
			continue
		if a.modules.is_empty():
			continue
		if a.has_active_core():
			continue
		out.append(a)
	return out


## 手动无线配对：只写两块无线模块的 peer，不改拓扑。
## 资格与对接同构——发起方必须有活跃核心；被连方必须当前没有控制源（无核且没被别人连）。
## 按一次连上范围内最近的一个空闲无线模块；没有空闲的就断开最近的一条已配对链路。
func _try_wireless_link() -> void:
	if not is_instance_valid(player_assembly):
		return
	if not player_assembly.has_active_core():
		_hint = "没有活跃核心，不能发起无线配对"
		return
	var host_wl = player_assembly.wireless_module()
	if host_wl == null:
		_hint = "本车没有无线模块"
		return
	var linked: Array = []
	var free: Array = []
	for a in assemblies:
		if not is_instance_valid(a) or a == player_assembly or a.modules.is_empty():
			continue
		var wl = a.wireless_module()
		if wl == null:
			continue
		if wl.get_state(&"peer", null) == host_wl:
			linked.append(a)
			continue
		# 有主的不抢：目标必须当前没有控制源，才允许建立新链路
		if a.has_control_source():
			continue
		if wl.get_state(&"peer", null) != null:
			continue
		free.append(a)
	var target = _nearest_of(free)
	if target != null:
		if player_assembly.pair_wireless(target.wireless_module()):
			_hint = "已配对无线链路 · 共 %d 条" % (linked.size() + 1)
		return
	target = _nearest_of(linked)
	if target != null:
		target.unpair_wireless()
		_hint = "已断开无线链路 · 剩 %d 条" % maxi(linked.size() - 1, 0)
		return
	_hint = "附近没有可配对的无线模块"


## 候选里离玩家最近的一个（超出连接距离返回 null）
func _nearest_of(list: Array):
	var best = null
	var best_d := LINK_PICK_RANGE
	for a in list:
		if not is_instance_valid(a):
			continue
		var d: float = player_assembly.global_position.distance_to(a.global_position)
		if d < best_d:
			best_d = d
			best = a
	return best


## 解除最近一次合并进来的**整组**（严格后进先出）。
## 多模块一起接上来的，就一起拆下去，不逐个拆。
func _try_undock() -> void:
	if not is_instance_valid(player_assembly):
		return
	if player_assembly.dock_groups.is_empty():
		_hint = "没有可解除的模块"
		return
	var n: int = player_assembly.dock_groups.back().size()
	# 导弹"解除即发射"必须先有锁定。锁定从面板接线来，不自动去问雷达：
	# 没接线的导弹就是一块死重，按 G 只会拒绝，不会瞎飞。
	# 读锁定必须在拆分前做完——拆完模块到了新刚体上，覆盖表跟着旧刚体留在玩家这边。
	var group: Array = player_assembly.dock_groups.back()
	var targets := {}
	for m in group:
		if not is_instance_valid(m) or not player_assembly.modules.has(m):
			continue
		if _missile_carrier(m) == null:
			continue
		var t = player_assembly.lock_target(m, &"lock")
		if t == null:
			_hint = "导弹没有锁定目标：在面板把 m1_missile·lock 接到 r1_radar·aim_point"
			return
		targets[m] = t
	var nb = bake.undock_last(player_assembly)
	if nb != null:
		assemblies.append(nb)
		_hint = "已解除 %d 个模块" % n
		# 它提供的输出原本在给别的模块供料的话，那些输入槽已经被自动恢复成默认了
		if player_assembly.last_released > 0:
			_hint += "（%d 路输入已恢复默认）" % player_assembly.last_released
		var fired := _launch_missiles(nb, targets, player_assembly)
		if fired > 0:
			var ids: Array = []
			for m in targets.keys():
				ids.append(String(targets[m].def.id))
			_hint = "导弹已发射 ×%d → %s" % [fired, ", ".join(ids)]
	else:
		_hint = "解除失败"
	# 拆下来的整块保持连在一起：无核 = 无归属、不可控，不是解体。


## 模块上的挂载态导弹能力，没有则 null。
func _missile_carrier(m):
	for a in m.def.abilities:
		if a is Abilities.Missile:
			return a
	return null


## 把解除出来的挂载态导弹换成飞行态弹体：生成一颗新弹、把老模块析构。
## 导弹自己不会飞——它没有核心，失控分量不读输入；飞行体是独立的弹道体，
## 速度从 0 起步，靠 Homing 每帧加速并把方向拧向发射瞬间锁定的目标。
func _launch_missiles(group_body, targets: Dictionary, launcher) -> int:
	var fired := 0
	for m in group_body.modules.duplicate():
		var carrier = _missile_carrier(m)
		if carrier == null or carrier.launched_def == null:
			continue
		var world_xf: Transform2D = group_body.global_transform * m.local_xform
		var shot := bake.spawn_component([{
			"def": carrier.launched_def,
			"xform": Transform2D.IDENTITY,
			"faction": m.faction,
		}])
		shot.global_transform = world_xf
		shot.linear_velocity = Vector2.ZERO
		shot.angular_velocity = 0.0
		# 发射点在母车外壳边上：刚分离时它会先蹭到自己人。给它和母车、和拆下来的
		# 那个空壳加碰撞例外，否则第一帧就自撞、自己先被打成残骸，根本飞不出去。
		if is_instance_valid(launcher):
			shot.add_collision_exception_with(launcher)
		if is_instance_valid(group_body):
			shot.add_collision_exception_with(group_body)
		# 锁定在发射瞬间复制过去：之后雷达解锁或改锁都不影响已经飞出去的弹
		for a in shot.modules[0].def.abilities:
			if a is Abilities.Homing:
				a.target_module = targets.get(m, null)
				a.accel = carrier.accel
				a.max_speed = carrier.max_speed
				a.turn_rate = carrier.turn_rate
		assemblies.append(shot)
		group_body.remove_module(m)
		fired += 1
	if fired > 0 and group_body.modules.is_empty():
		lifecycle.destroy(group_body)
	return fired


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


## 右键：点中目标交给雷达锁定；点空白则下一条指挥命令（W2）。
## 点空白会顺手解锁雷达——继续对着旧目标自动开火，和"去那儿"是冲突的意图。
func _try_right_click(world_pos: Vector2) -> void:
	if not is_instance_valid(player_assembly):
		return
	var hit = _module_at(world_pos)
	player_assembly.handle_click(hit)
	if hit == null:
		if player_assembly.handle_command_click(world_pos):
			_hint = "指挥点 → (%.0f, %.0f)" % [world_pos.x, world_pos.y]
	else:
		_hint = _radar_hint()


## 世界坐标下最上层的 Artifact 模块。点空白返回 null。
func _module_at(world_pos: Vector2) -> Variant:
	var space := get_world_2d().direct_space_state
	var q := PhysicsPointQueryParameters2D.new()
	q.position = world_pos
	q.collision_mask = Types.LAYER_ARTIFACT
	q.collide_with_areas = false
	for h in space.intersect_point(q, 4):
		var body = h.get("collider")
		if body is AssemblyBody:
			var m = body.module_for_shape(int(h.get("shape", 0)))
			if m != null:
				return m
	return null


## 雷达当前是锁定还是跟随瞄准点。给提示行用（面板只显示"这一路听谁的"）。
func _radar_hint() -> String:
	for e in player_assembly.abilities:
		var a = e["ability"]
		if a is Abilities.Radar:
			if a.is_locked():
				return "雷达：锁定 %s" % String(a.locked_module.def.id)
			return "雷达：未锁定（跟随瞄准点）"
	return "没有雷达模块"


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
	var keys := "[F 对接 · G 解除 · U 无线连接 · 左键开火 · 右键点敌人=雷达锁定 · 右键点地=指挥 · H 打残骸 · Y 修复 · R 助推 · T 悬浮]"
	if TEST_STAGE == 16:
		keys = "[左键开火 · V 盾开合 · B 测试弹 · U 无线连接 · H 打残骸 · Y 修复]"
	_label.text = "%s    击杀 %d / %d    析构 %d    %s%s%s%s" % [
		DemoDefs.model_name(_current_model), score, MINOTAUR_COUNT, destroyed_count, keys, drift_txt, bake_txt, _shield_hud_text()
	]
	if _hint != "":
		_label.text += "\n> " + _hint
	if DEBUG_MODE:
		_label.text += "\n[DEBUG] 碰撞伤害关闭"


## 场景 16 的盾状态：两块盾的功能血量 + 当前开/闭。走"独立刚体"的模块血量，
## 所以打到盾上扣的是盾自己的血，不经过主体。
func _shield_hud_text() -> String:
	if _shield_asms.is_empty():
		return ""
	var names := ["盾L", "盾R"]
	var parts: Array = []
	for i in _shield_asms.size():
		var a = _shield_asms[i]
		var nm: String = names[i] if i < names.size() else "盾%d" % i
		if not is_instance_valid(a) or a.modules.is_empty():
			parts.append("%s 已毁" % nm)
			continue
		var m = a.modules[0]
		var st := "残骸" if m.state != Types.State.ACTIVE else ("闭" if _shields_closed else "开")
		parts.append("%s %.0f/%.0f %s" % [nm, m.hp, m.def.hp, st])
	return "\n" + "    ".join(parts)


func _on_assembly_destroyed(assembly) -> void:
	if assembly == player_assembly:
		player_assembly = null
		_label.text = "载具损毁 · %s · 击杀 %d" % [DemoDefs.model_name(_current_model), score]
		return
	destroyed_count += 1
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
