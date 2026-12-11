extends Node2D

## 「第七码头」概念示例关：一关三区，兼做教学局。
## 这里只做"内容装配 + 流程判定"：所有物体都由 DemoDefs 的现有预设拼出来，
## 不新增机制、不改物理。材质与光放在 S3，这一版先用几何占位。
##
## 教学节奏：压矮障碍 → 看见锥形视野 → 切对空 → 绕后/捡散件 → 打核心带组件 → 撤离。
## 数值刻意放松（扫描半径、开火间隔、重炮台血量都比测试场低），第一次玩能活着学完。

var host = null
var bake = null

## 会动的敌车：用与玩家同一套感知的 AI（阶段 56 的实现），看见才追、看见才打。
const VisionAI = preload("res://content/ai/vision_ai.gd")
## 战斗音效（内容层）：只订阅事件，不改机制
const SfxScript = preload("res://content/audio/sfx.gd")
var _sfx = null

var _sentries: Array = []       # 哨戒 / 守望 / 侧翼：射程短、会锁定你
var _heavies: Array = []        # 重炮台：射程最远、隔墙抛榴弹，是压制来源
## 会动的敌车：`_hunters` 存 AI（读得到 sees_target），`_hunter_asms` 存车体
var _hunters: Array = []
var _hunter_asms: Array = []
## 本关敌人总数（一次摆齐，清完即胜）
var _foe_total := 0
## 空中无人机：只有对空模式的弹能打到
var _air_asm = null

var _exposed := 0.0
var _elapsed := 0.0
var _state := 0                 # 0 进行中 / 1 成功 / 2 失败
var _fail_reason := ""
var _pulse := 0.0

var _task_label: Label = null   # 任务指引单独一行，永远不被其它提示覆盖
var _tip_label: Label = null    # 鼠标指到模块时显示它的名字
## 试玩引导层：只给第一次上手的人看（按任意键收起）。调试分支不生成。
var _intro = null
## 引导看过一次就不再出现。静态的，所以 Enter 重载场景后仍然有效。
static var _intro_seen := false

## 阶段 26 调试场景的样本引用与自检状态
var _dock_paired = null
var _remote_foe = null          # 阶段 39：远程入侵的敌件
var _dock_free = null
var _dock_last := ""

## 调试开关：只留两台墙后重炮，用来测"被发现 → 同时挨两种弹 → 半路拦截"。
## 关掉（改 false）即恢复完整关卡。
const DEBUG_HOWITZER_TEST := false

## 调试开关：阶段 26「无线配对与对接豁免」。
## 三个样本并排：已配对件 / 自由散件 / 玩家自带的盾，
## 用来自检"配对成功 ⇔ 链路占用 ⇔ 不可对接"这三条是否同步。
const DEBUG_DOCK_TEST := false

## 调试开关：阶段 27「EMP 干扰条」。
## 一台只会打干扰弹的炮台在 (620,0)，命中累加干扰条，打满即模块 offline。
const DEBUG_EMP_TEST := false

## 调试开关：阶段 34「敌方登舰」。
## 一台会自己开过来的登舰者：贴上强制对接（发起方是它，你解不开），然后反过来敲你的核心。
const DEBUG_BOARDING_TEST := false
## 调试开关：阶段 37「模块级入侵」。
## 沿用阶段 31 的两台敌件：用 U 连上，鼠标指着 B 的紫色黑客模块连打 K 先把它黑掉。
const DEBUG_HOSTILE_DOCK_TEST := false
## 调试开关：阶段 39「远程入侵」。
## 敌件站在 (460,0)，**不接触**，靠无线链路敲你的核心。单条入侵＝单场对抗的基准。
const DEBUG_REMOTE_HACK_TEST := false
## 调试开关：阶段 41「多目标均摊」。
## 同一台敌件挂 4 块黑客，**分别**盯我两块模块：两条入侵关系、两场对抗同时开打。
## 判据：① 场上同时有两条读条，各挂在被夺的那块模块上；② 两场各自推进/结算；③ 连打 K 每场只分到一半推进量。
const DEBUG_MULTI_HACK_TEST := false
## 调试开关：阶段 48「多台敌车同时入侵」。
## 两台敌车各带「核心 + 无线 + 2 块黑客」，**关系一条都不手写**，全靠敌方 AI 自己挂（阶段 47）。
## 判据：① 两条读条分属两台车、各挂在一块模块上；② 不管它 → 各夺各的、夺完自动换下一块；
##       ③ 把一台开出链路 → 只剩一条，剩下的每下回到 0.234。
const DEBUG_MULTI_FOE_HACK_TEST := false

## 调试开关：阶段 50「夺来的炮归你」。
## 复用阶段 48 的两台电子战车，另给每台焊一门炮：赢下那门炮所在的一场，
## 它就归你——鼠标瞄准、左键开火，和本车武器同一套操作（只是炮塔挂在别人的车壳上）。
## 判据：① 夺下后炮塔朝鼠标转；② 按住左键按它自己的射速连发；③ 被抢回立刻停火。
const DEBUG_TURNCOAT_TEST := false

## 调试开关：阶段 28「强夺对接第一段」。
## 一台有核的敌件 + 一台挂在它无线链路上的僚机：贴上去连打 K 读条，
## 读满只禁用核心（不摧毁、不掉血），两块都变成普通可对接件。
## 阶段 31/32/35/37 都复用这个场景（A 无黑客 / B 带黑客模块）。

## 调试场景里两台重炮的探测/射程：**必须一致**。
## 加农炮弹速 700，比榴弹的 650 更快，同样的距离下留给近防塔的提前量更少——
## 所以它不能比榴弹炮打得近，否则出场就贴脸，根本来不及拦。
const HEAVY_VISION := 1300.0


## 玩家出生点：箱庭最左侧（场地内沿 ±1500），车头朝 +X 正对敌方战场。
## 敌人最西的一台在 x≈760，两边相距 1900px 以上，远大于任何一台的视野半径。
const PLAYER_SPAWN := Vector2(-1180.0, 0.0)


func setup(h) -> void:
	host = h
	bake = h.bake
	# 视野限制（DESIGN §19）：本关是 demo，黑幕是它的表现手法；
	# 验收场不开，避免黑幕挡住判据。关掉这一行 = 全图可见（敌人也会变成全知）。
	if host.caps != null:
		host.caps.limit_player_vision = true
	_build_task_label()
	# 自动拦截塔：近防炮 + 只认榴弹的火控合成一体，装在车尾。
	# 它只打飞行中的榴弹，玩家只管用半自动炮打点目标。
	# 测 EMP 时不能带车尾近防塔：它会把这些慢速干扰弹全打下来，测出来的是近防不是干扰条
	# 测远程入侵时也不要：它正好装在行走模块的位置上，两块叠在一起，读条看起来像挂在近防塔上
	if not (DEBUG_EMP_TEST or DEBUG_HOSTILE_DOCK_TEST or DEBUG_REMOTE_HACK_TEST \
			or DEBUG_MULTI_HACK_TEST or DEBUG_MULTI_FOE_HACK_TEST or DEBUG_TURNCOAT_TEST):
		if host._install_on_player(DemoDefs.ciws_turret(), Vector2(-46.0, 0.0)) == null:
			print("[ciws] 车尾装不上，检查车身几何")
	if DEBUG_HOWITZER_TEST:
		# 调试期先拆掉盾：盾挂在车身两侧，会挡住近防塔的出弹口
		for s in host._shield_asms:
			if is_instance_valid(s):
				s.queue_free()
		host._shield_asms.clear()
		_test_player_tough()
		_build_howitzer_test()
	elif DEBUG_DOCK_TEST:
		_test_player_tough()
		_build_dock_test()
	elif DEBUG_EMP_TEST:
		_test_player_tough()
		_build_emp_test()
	elif DEBUG_BOARDING_TEST:
		_test_player_tough()
		_build_boarding_test()
	elif DEBUG_HOSTILE_DOCK_TEST:
		_build_hostile_dock_test()
	elif DEBUG_REMOTE_HACK_TEST:
		_test_player_tough()
		_build_remote_hack_test()
	elif DEBUG_MULTI_HACK_TEST:
		_test_player_tough()
		_build_multi_hack_test()
	elif DEBUG_MULTI_FOE_HACK_TEST or DEBUG_TURNCOAT_TEST:
		_test_player_tough()
		_build_multi_foe_hack_test()
	else:
		# 出生点：整张箱庭的最左侧。敌人全部在右侧由厂房墙围出来的战场里，
		# 两边相距 1900px 以上、中间还隔着厂房与压载带——开场谁也看不见谁，
		# 玩家必须先穿过 A/B 两段地形才会被发现。
		var pa = host.player_assembly
		if is_instance_valid(pa):
			pa.global_position = PLAYER_SPAWN
			pa.rotation = 0.0
		_build_terrain()
		# 2026-12-11 临时：炮塔与空中靶全部撤掉，场上只剩两台会动的敌车——
		# 用来单独看"移动敌人"的追击/停步/绕墙表现。恢复时把下面两行取消注释即可。
		# _spawn_enemies()
		_spawn_hunters()
		# _spawn_air()
		# 一次摆齐：敌人总数在这里定格，之后不再增援，清完即胜
		_foe_total = _foe_list().size()
		_build_intro()
	host._hint = "W/S 油门 · 鼠标转向（信号面板可切回 A/D）· 左键开火 · X 切对空 · V 近防塔开关 · H 打残骸 · Y 修复 · Enter 重开"
	_sfx = SfxScript.new()
	host.add_child(_sfx)
	_sfx.setup(host)
	_refresh_task()


## 调试期不死：只拉血量，装甲保持原样，便于反复观察弹道。
func _test_player_tough() -> void:
	var p = host.player_assembly
	if not is_instance_valid(p):
		return
	for m in p.modules:
		m.def.hp = 1.0e6
		m.hp = 1.0e6


## 调试场景：玩家右侧远处并排两台紫炮（没有掩体）——
## 一台抛榴弹（带高度，近防要切对空弹），一台平射穿甲弹（快、贴地）。
## 摆在 1400 外、视野 1300：玩家往右开进去，正好在探测圈最外缘被发现，
## 两台同时开火，用来看近防塔能不能在最大距离上把两种弹都拦下来。
func _build_howitzer_test() -> void:
	var lobber = _spawn_heavy(Vector2(1400.0, -150.0), PI)
	_tune_vision(lobber, HEAVY_VISION)
	# 抛射要够得着 1400：最大抛射距离 = v0²/g，1150 对应 1653，留出余量。
	for ab in lobber.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.bullet_speed = 1150.0
	_heavies.append(lobber)
	var gunner = _spawn_heavy(Vector2(1400.0, 150.0), PI)
	_tune_vision(gunner, HEAVY_VISION)
	for ab in gunner.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.lob = false
			ab.bullet_def = DemoDefs.shell_heavy()
			ab.bullet_speed = 700.0
	_heavies.append(gunner)


## 把一台炮台的探测与射程同时拉到指定距离（视野和射程一致）。
func _tune_vision(asm, r: float) -> void:
	for ab in asm.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.scan_radius = r
			ab.range_max = r


## 每帧自检：`remote_host` 是每帧派生的缓存（`step_physics` 里刷新），
## 所以不能在 setup 里立刻读，得等控制源刷新过一轮；只在结果变化时打印。
func _dock_selfcheck() -> void:
	var cands: Array = host._docking_candidates()
	var shield_hit := false
	for s in host._shield_asms:
		if cands.has(s):
			shield_hit = true
	var line := "[dockcheck] 候选=%d · 已配对件入选=%s · 自由件入选=%s · 盾入选=%s" % [
		cands.size(),
		str(is_instance_valid(_dock_paired) and cands.has(_dock_paired)),
		str(is_instance_valid(_dock_free) and cands.has(_dock_free)),
		str(shield_hit),
	]
	if line != _dock_last:
		_dock_last = line
		print(line)


# ---------------------------------------------------------------- 阶段 27 调试场景

## 一台只打干扰弹的炮台。干扰条累加/回落/复活全部由模块自己管，
## 这里只需要"打得中、打得慢"，让玩家看清条子在涨、满了以后车失控。
func _build_emp_test() -> void:
	var t = _spawn_heavy(Vector2(620.0, 0.0), PI)
	if t == null:
		print("[emp] 炮台没生成出来")
		return
	_tune_vision(t, 900.0)
	for ab in t.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.bullet_def = DemoDefs.emp_bullet()
			ab.bullet_speed = 520.0
			ab.fire_interval = 0.55
			ab.lob = false
			ab.aim_tolerance_deg = 4.0
	_heavies.append(t)


## 干扰条画在模块正上方：黄色是还在累加，满条转红并加一圈红环（= offline）。
func _draw_jam() -> void:
	for a in host.assemblies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		for m in a.modules:
			if m.jam <= 0.0:
				continue
			var p: Vector2 = a.module_world_position(m) + Vector2(0.0, -26.0)
			var w := 36.0
			draw_rect(Rect2(p - Vector2(w * 0.5, 3.0), Vector2(w, 6.0)), Color(0.08, 0.08, 0.10, 0.85))
			var fill: Color = Color(0.95, 0.75, 0.2) if m.jam < 1.0 else Color(0.95, 0.28, 0.22)
			draw_rect(Rect2(p - Vector2(w * 0.5, 3.0), Vector2(w * m.jam, 6.0)), fill)
			if m.jam >= 1.0:
				draw_circle(a.module_world_position(m), 22.0, Color(0.95, 0.28, 0.22, 0.9), false, 2.0)


# ---------------------------------------------------------------- 阶段 26 调试场景

## 三样本并排 + 一台低血"上游核心"。判据只有一条：
## **配对中的件绝不能出现在 `_docking_candidates()` 里。**
## 上游核心活着 = 链路有效；把它打掉 = 链路自然失效、该件应恢复可对接。
func _build_dock_test() -> void:
	var hub_core := DemoDefs.spar_core()
	hub_core.hp = 6.0
	hub_core.armor = 4.0
	var hub = bake.spawn_component([
		{"def": hub_core, "xform": Transform2D(0.0, Vector2(-20.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(20.0, 0.0)), "faction": Types.Faction.HOSTILE},
	])
	hub.position = Vector2(520.0, 0.0)
	hub.controller_module = hub.modules[0]
	host.assemblies.append(hub)

	# 样本 1：装甲 + 无线，peer 指向上游的无线模块 → 链路占用 → 不可对接
	var paired = _spawn_wireless_sample(Vector2(150.0, -90.0))
	var pw = paired.wireless_module()
	if pw != null:
		pw.set_state(&"peer", hub.wireless_module())

	# 样本 2：两片装甲，无核无无线 → 应该能整块捡走
	var free = bake.spawn_component([
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(-20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	])
	free.position = Vector2(150.0, 90.0)
	host.assemblies.append(free)

	# 样本 3 就是玩家自己身上的两块盾，不用另建
	_dock_paired = paired
	_dock_free = free


func _spawn_wireless_sample(pos: Vector2):
	var asm = bake.spawn_component([
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(-20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	])
	asm.position = pos
	host.assemblies.append(asm)
	return asm


# ---------------------------------------------------------------- 阶段 34 调试场景

## 判据：**敌方也能发起对接，而且发起方才能解除**。
## 登舰者从 (620,0) 自己开过来 → 贴上就强焊你（`dock_by` 是它的核心，你按 G 解不开）
## → 它开始按 5 下/秒敲你的核心。你唯一的出路是连打 K 制服它的核心（手速够快就赢）。
var _boarder = null


func _build_boarding_test() -> void:
	var b = bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "xform": Transform2D(0.0, Vector2(-40.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.thruster_pod(), "xform": Transform2D(0.0, Vector2.ZERO), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(45.0, 0.0)), "faction": Types.Faction.HOSTILE},
	])
	b.position = Vector2(620.0, 0.0)
	host.assemblies.append(b)
	_boarder = b


# ---------------------------------------------------------------- 阶段 29 调试场景

## 判据：**强制对接 = 焊得上、但先不听你的**，而且"制服前后"必须看得出来。
## 判据：**网络攻防是双向的**——没有黑客模块的敌人只能被慢慢夺，有黑客模块的会反过来夺你。
##   A（300, −90）：无黑客（挣扎核心 + 推进器 + 装甲）→ 安全的单向强夺。
##   B（300,  90）：带 `hack_unit`（黑客模块）→ 满血时它的反制压过你的推进：
##      硬按住 K 只会一路推到 −1，你的核心被反制瘫痪；先打掉黑客模块/打虚核心才反过来赢。
var _hostile_piece = null
var _hostile_hacker = null
var _hostile_last := ""


func _build_hostile_dock_test() -> void:
	# A 不放推进器：它的推进器在这台不动的敌件上本来就是死重，
	# 留着只会在"黑哪块模块"的测试里当诱饵——上下浮动来自核心的自主震荡，不是推进器。
	var piece = bake.spawn_component([
		{"def": DemoDefs.hostile_oscillator(), "xform": Transform2D(0.0, Vector2(-45.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.HOSTILE},
	])
	piece.position = Vector2(300.0, -90.0)
	host.assemblies.append(piece)

	var hacker = bake.spawn_component([
		{"def": DemoDefs.hostile_oscillator(), "xform": Transform2D(0.0, Vector2(-50.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2.ZERO), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(40.0, 0.0)), "faction": Types.Faction.HOSTILE},
	])
	hacker.position = Vector2(300.0, 90.0)
	host.assemblies.append(hacker)

	_hostile_piece = piece
	_hostile_hacker = hacker


## 阶段 39：远程入侵。敌件站在 (460,0)，自己带两块黑客模块（强度 0.8 × 2），
## 靠无线链路**不接触**敲你的核心：4 × 1.6 = 6.4 下/秒 = 0.576/秒，
## 减掉你满血核心的 0.333 抵抗，净 −0.243/秒——站着不动约 4 秒就丢车。
## 三条解法：打掉它的无线模块 / 把车开出 620 / 顺着同一条链路反黑它的核心。
func _build_remote_hack_test() -> void:
	var c := DemoDefs.spar_core()
	c.hp = 40.0
	c.armor = 6.0
	var foe = bake.spawn_component([
		{"def": c, "xform": Transform2D(0.0, Vector2(-110.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(-55.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(0.0, -22.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(0.0, 22.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(70.0, 0.0)), "faction": Types.Faction.HOSTILE},
	])
	foe.position = Vector2(460.0, 0.0)
	host.assemblies.append(foe)
	_remote_foe = foe

	# 阶段 40：玩家车上只有**一块行走模块**出力——核心的推进器关掉。
	# 这样"敌人要夺你的行走模块"才是有分量的：丢了它，整车立刻不听使唤。
	var me = host.player_assembly
	var core = me.controller_module
	if core != null:
		core.def.thrusters.clear()
	var legs = host._install_on_player(DemoDefs.walker_unit(), Vector2(-58.0, 0.0))
	if is_instance_valid(legs):
		me.bake(me.modules)
	# 关系写在**被入侵者**身上：谁在推我、它要夺我哪一块。链路成不成立每帧现算。
	me.add_intrusion(foe, legs)


## 阶段 41：**一个键 + 均摊**。
## 同一台敌件挂 4 块黑客（强度合计 3.2），分两条入侵关系盯我两块模块，
## 每条只摊到一半（`share` 0.5）：
##   每条 = 3 × 3.2 × 0.5 = 4.8 下/秒 = 0.432/秒。
## **裸手是打不过两场的**：我方算力 1.0 时每下只有 0.09/2 = 0.045，
## 要顶住 0.432/秒 得敲 9.6 下/秒——人类按不出来，所以条子只会往下走。
## 这不是 bug，是 capacity 的用处：车上每块黑客模块都给"这一下"加算力。
## 本场景给你装 2 块（+1.6）→ 算力 2.6 → 每场每下 0.117，约 3.7 下/秒就能顶回来。
func _build_multi_hack_test() -> void:
	var c := DemoDefs.spar_core()
	c.hp = 40.0
	c.armor = 6.0
	var foe = bake.spawn_component([
		{"def": c, "xform": Transform2D(0.0, Vector2(-110.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(-55.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(0.0, -46.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(0.0, -14.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(0.0, 18.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(0.0, 50.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(70.0, 0.0)), "faction": Types.Faction.HOSTILE},
	])
	foe.position = Vector2(460.0, 0.0)
	host.assemblies.append(foe)
	_remote_foe = foe

	# 玩家：核心的推进器关掉，两块模块各管一件事——丢了哪一块都一眼看得出来
	var me = host.player_assembly
	var core = me.controller_module
	if core != null:
		core.def.thrusters.clear()
	var legs = host._install_on_player(DemoDefs.walker_unit(), Vector2(-58.0, 0.0))
	if is_instance_valid(legs):
		me.bake(me.modules)
	var plate = host._install_on_player(DemoDefs.armor_plate(), Vector2(0.0, -52.0))
	if is_instance_valid(plate):
		me.bake(me.modules)
	else:
		print("[multi] 第二块模块装不上，检查车身几何")
	# 两块自己的黑客模块：**这就是"多目标要带黑客"的教学**。没有它们，两条一起开必输。
	var h1 = host._install_on_player(DemoDefs.hack_unit(), Vector2(0.0, 52.0))
	if is_instance_valid(h1):
		me.bake(me.modules)
	var h2 = host._install_on_player(DemoDefs.hack_unit(), Vector2(0.0, 86.0))
	if is_instance_valid(h2):
		me.bake(me.modules)
	print("[multi] 我方算力=%.2f · 两场时每下=%.3f · 单场时每下=%.3f" % [
		host._hack_capacity(), host.HIJACK_TAP * host._hack_capacity() / 2.0,
		host.HIJACK_TAP * host._hack_capacity(),
	])
	# 两条入侵关系，各摊一半：同一台敌件的算力被两块分掉
	me.add_intrusion(foe, legs, 0.5)
	me.add_intrusion(foe, plate, 0.5)


## 阶段 48：**多台敌车同时入侵**。两台敌车各自带「核心 + 无线 + 2 块黑客」，
## 谁盯我哪一块不由脚本指定——由敌方 AI 自己挑（非核心优先、两块不重复）。
## 每台推力 = 3.0 × 1.6 = 4.8 下/秒 = 0.432/秒；两场并行时我方每下只有 0.117，
## 想两边同时顶住要 7.4 下/秒——所以正确解法还是"先集中结算一路"。
func _build_multi_foe_hack_test() -> void:
	_spawn_hacker_foe(Vector2(430.0, -150.0))
	_spawn_hacker_foe(Vector2(430.0, 150.0))
	# 玩家：核心无推进器，行走模块 + 装甲 + 2 块黑客（算力 2.6）
	var me = host.player_assembly
	var core = me.controller_module
	if core != null:
		core.def.thrusters.clear()
	if is_instance_valid(host._install_on_player(DemoDefs.walker_unit(), Vector2(-58.0, 0.0))):
		me.bake(me.modules)
	if is_instance_valid(host._install_on_player(DemoDefs.armor_plate(), Vector2(0.0, -52.0))):
		me.bake(me.modules)
	for off in [Vector2(0.0, 52.0), Vector2(0.0, 86.0)]:
		if is_instance_valid(host._install_on_player(DemoDefs.hack_unit(), off)):
			me.bake(me.modules)
	print("[multi2] 我方算力=%.2f · 两台各 %.3f/秒 · 两场时每下=%.3f · 单场时每下=%.3f" % [
		host._hack_capacity(), host.HIJACK_TAP * host.REMOTE_TAP_PER_POWER * 1.6,
		host.HIJACK_TAP * host._hack_capacity() / 2.0, host.HIJACK_TAP * host._hack_capacity(),
	])
	# **不写任何 add_intrusion**：两条关系由敌方 AI 自己挂（阶段 47）


## 一台会自己发起入侵的敌车（核心 + 无线 + 2 块黑客 + 装甲）。
func _spawn_hacker_foe(pos: Vector2):
	var c := DemoDefs.spar_core()
	c.hp = 40.0
	c.armor = 6.0
	var parts := [
		{"def": c, "xform": Transform2D(0.0, Vector2(-110.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(-55.0, 0.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(0.0, -22.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.hack_unit(), "xform": Transform2D(0.0, Vector2(0.0, 22.0)), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(70.0, 0.0)), "faction": Types.Faction.HOSTILE},
	]
	if DEBUG_TURNCOAT_TEST:
		# 车头焊一门炮：敌车自己没有输入，所以它本来一炮不放——它是**奖品**。
		# 赢下它那一场以后，这门炮归你：鼠标瞄准、左键开火（`_captured_gun_step`）。
		parts.append({"def": DemoDefs.weapon_cannon(), "xform": Transform2D(0.0, Vector2(140.0, 0.0)), "faction": Types.Faction.HOSTILE})
	var foe = bake.spawn_component(parts)
	foe.position = pos
	host.assemblies.append(foe)
	return foe


## 还在替原主人干活、而且**不需要输入**的模块（自主能力）。
## 这类模块自己就有动力源：你黑掉推进器/装甲不会让它停下，
## 只能黑掉它本身（模块级）或者它那颗核心（整组）——这条提示就是解释"为什么还在晃"。
func _foreign_active_modules() -> Array:
	var out: Array = []
	var me = host.player_assembly
	if not is_instance_valid(me):
		return out
	for a in host.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if not m.is_live():
				continue
			var _r0 = a.owner_root(m)
			if a == me and (_r0 == null or _r0 == me.controller_module):
				continue
			for ab in m.def.abilities:
				if ab.self_driven:
					out.append(m)
					break
	return out


func _core_of(asm):
	for m in asm.modules:
		if m.def.is_core:
			return m
	return null


## 这一块是不是**已经被我方夺取**：归属指向我方的核心（不要求那颗核心还活着——
## 打完仗车瘫了，"谁拿了这块"这个事实不会因此消失）。
## 用"owner_root 落在我方哪台车"判断，而不是"归属 == 当前控制核心"：
## 核心一旦 DISABLED，`controller_module` 会变 null，标记就会凭空消失。
func _captured_by_player(m) -> bool:
	if not is_instance_valid(host.player_assembly) or not is_instance_valid(m) or not is_instance_valid(m.assembly):
		return false
	var root = m.assembly.owner_root(m)
	return root != null and root.def.is_core and root.assembly == host.player_assembly


func _state_name(m) -> String:
	if not is_instance_valid(m):
		return "无"
	return ["ACTIVE", "WRECK", "DESTROYED", "DISABLED"][int(m.state)]


## 每帧自检：只在结果变化时打印，headless 冒烟直接看这一行。
func _hostile_selfcheck() -> void:
	if not is_instance_valid(_hostile_piece) or not is_instance_valid(_hostile_hacker):
		return
	var a_core = _core_of(_hostile_piece)
	var b_core = _core_of(_hostile_hacker)
	if a_core == null or b_core == null:
		return
	var me = host.player_assembly
	var line := "[hijackcheck] 无黑客核=%s 回拽%.2f · 黑客核=%s 血%.0f%% 回拽%.2f · 我方核=%s · 对抗%d 场 %s" % [
		_state_name(a_core), host._hijack_pull(a_core),
		_state_name(b_core), b_core.hp / maxf(b_core.def.hp, 0.001) * 100.0,
		host._hijack_pull(b_core),
		_state_name(me.controller_module) if is_instance_valid(me) else "无",
		host.duels.size(), _duel_lines(),
	]
	if line != _hostile_last:
		_hostile_last = line
		print(line)


## 每场一行："谁在夺哪一块 · 进度"。一个模块一根条，几场就几行。
func _duel_lines() -> String:
	var lines: Array = []
	for d in host.duels:
		if not is_instance_valid(d.target):
			continue
		var tag := ""
		if d.is_attack():
			tag = "我夺【%s】" % host.module_name(d.target)
		else:
			tag = "它在夺【%s】" % host.module_name(d.target)
		if not d.contributes():
			tag += "（停手）"
		if _captured_by_foe(d.target):
			tag += " · 已被夺走"
		lines.append("%s %+.0f%%" % [tag, d.progress * 100.0])
	if lines.is_empty():
		lines.append("场上没有对抗")
	return " | ".join(lines)


## 入侵链路画成暗红虚线：两端分别是两台车的无线模块。
## **每一段虚线都是一支箭头，箭头指向被入侵的那一方**——所以"这条链是谁发起的"不用猜：
## 箭头朝谁，谁就在挨打。同一对车互相打时画两条（各偏 5px），两串箭头方向相反。
## 阶段 41 起可以有多条：敌方每个黑客单位各画一条，谁在推谁一眼分明。
## 链路断了（超距 / 无线模块被打瘫 / 某端没核）就不画，玩家一眼知道"现在没人在推"。
func _draw_intrusion_links() -> void:
	# 先按"无线模块对"分组：同一条链可能只画一次，也可能正反各一条
	var groups := {}
	for a in host.assemblies:
		if not is_instance_valid(a):
			continue
		for e in a.intrusions:
			var attacker = e["by"]
			if not is_instance_valid(attacker) or not a.intrusion_live(attacker):
				continue
			var mine = a.wireless_module()
			var theirs = attacker.wireless_module()
			if mine == null or theirs == null:
				continue
			var key := "%d-%d" % [mini(mine.uid, theirs.uid), maxi(mine.uid, theirs.uid)]
			if not groups.has(key):
				groups[key] = []
			# [被入侵方无线, 攻方无线, 偏移方向]；方向符号由 uid 决定，正反两条必然相反
			groups[key].append([
				a.module_world_position(mine),
				attacker.module_world_position(theirs),
				1.0 if theirs.uid < mine.uid else -1.0,
			])
	var col := Color(0.95, 0.32, 0.28, 0.55)
	for key in groups:
		var list: Array = groups[key]
		var side := 0.0 if list.size() == 1 else 5.0
		for item in list:
			var p0: Vector2 = item[0]
			var p1: Vector2 = item[1]
			# 整条链平移开，两条反向链就不会叠在一起；箭头仍然指向 p0
			var nrm: Vector2 = (p1 - p0).normalized().orthogonal() * side * float(item[2])
			_draw_arrow_chain(p0 + nrm, p1 + nrm, col)


## 把一段"虚线"画成一串小箭头：箭头尖落在 `to` 那一端。
func _draw_arrow_chain(to: Vector2, from: Vector2, col: Color) -> void:
	var n := int(to.distance_to(from) / 14.0)
	for i in n:
		if i % 2 == 0:
			continue
		var a0: Vector2 = to.lerp(from, float(i) / maxf(float(n), 1.0))
		var a1: Vector2 = to.lerp(from, float(i + 1) / maxf(float(n), 1.0))
		draw_line(a0, a1, col, 2.0)
		# 箭头尖在靠目标的那一端，两臂朝来源方向张开
		var back := (a1 - a0).normalized()
		draw_line(a0, a0 + back.rotated(0.5) * 6.0, col, 2.0)
		draw_line(a0, a0 + back.rotated(-0.5) * 6.0, col, 2.0)


## 不受控的模块打红斜线（焊在你车上，但不听你的）；目标核心头顶画**双向**读条：
## 中间刻度 = 平手，右侧橙 = 你在夺它，左侧红 = 它在夺你。
func _draw_hijack() -> void:
	_draw_intrusion_links()
	for a in host.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if m.state == Types.State.DISABLED:
				draw_rect(Rect2(a.module_world_position(m) - Vector2(13.0, 13.0), Vector2(26.0, 26.0)),
					Color(0.55, 0.92, 1.0, 0.75), false, 2.0)
			# 已经被你夺取的那一块（归属指向你方核心）：蓝框 + 头顶插一面小旗。
			# 只描边不够用——边框跟"禁用"的青框、跟选中框都太像，远处根本分不出；
			# 旗是"占领"的通用记号，扫一眼就知道这块已经易主，而不是坏在原车主手里。
			if _captured_by_player(m):
				var cp: Vector2 = a.module_world_position(m)
				draw_rect(Rect2(cp - Vector2(16.0, 16.0), Vector2(32.0, 32.0)),
					Color(0.35, 0.78, 1.0, 0.9), false, 2.0)
				var foot := cp + Vector2(13.0, -13.0)
				var head := foot + Vector2(0.0, -17.0)
				# 杆先画深色打底，旗面再压上去，压在敌方底色上也不会糊成一团
				draw_line(foot, head, Color(0.08, 0.13, 0.18, 0.95), 3.0)
				draw_colored_polygon(PackedVector2Array([
					head, head + Vector2(15.0, 5.0), head + Vector2(0.0, 10.0),
				]), Color(0.35, 0.78, 1.0, 0.98))
			if _captured_by_foe(m):
				# 被敌人夺走的：红框 + 红旗。与你夺来的蓝旗正好一对，
				# 玩家扫一眼就能分清"这块归谁"。
				var ep: Vector2 = a.module_world_position(m)
				draw_rect(Rect2(ep - Vector2(16.0, 16.0), Vector2(32.0, 32.0)),
					Color(0.95, 0.42, 0.32, 0.9), false, 2.0)
				var efoot := ep + Vector2(13.0, -13.0)
				var ehead := efoot + Vector2(0.0, -17.0)
				draw_line(efoot, ehead, Color(0.10, 0.08, 0.08, 0.95), 3.0)
				draw_colored_polygon(PackedVector2Array([
					ehead, ehead + Vector2(15.0, 5.0), ehead + Vector2(0.0, 10.0),
				]), Color(0.95, 0.42, 0.32, 0.98))
			var _r1 = a.owner_root(m)
			if _r1 == null or _r1 == a.controller_module or not _r1.is_live():
				continue
			var p: Vector2 = a.module_world_position(m)
			var r := 18.0
			draw_line(p + Vector2(-r, -r), p + Vector2(r, r), Color(0.95, 0.42, 0.32, 0.85), 2.0)
			draw_line(p + Vector2(-r, r), p + Vector2(r, -r), Color(0.95, 0.42, 0.32, 0.85), 2.0)
	# 自主运作中的敌方模块：脉动圈说明"它自己有动力源，黑别处不会停"
	var pulse_r := 20.0 + 2.0 * sin(_pulse * 6.0)
	for m in _foreign_active_modules():
		draw_arc(m.assembly.module_world_position(m), pulse_r, 0.0, TAU, 28,
			Color(0.98, 0.62, 0.25, 0.85), 2.0)
	# 右键选中的下手目标：黄框，**多选**就画好几个。它只是"下一拳打谁"，还没开打，
	# 所以画得比读条轻——一旦按 K 开打，这圈就换成一条挂在该模块上的读条，并且再也取消不了。
	for sel in host.hijack_sel:
		if not is_instance_valid(sel) or not is_instance_valid(sel.assembly):
			continue
		var sp: Vector2 = sel.assembly.module_world_position(sel)
		draw_rect(Rect2(sp - Vector2(22.0, 22.0), Vector2(44.0, 44.0)),
			Color(0.98, 0.85, 0.35, 0.95), false, 2.0)
	# 反过来：**敌人也在我车上选目标**（`intrusions[].target`），一样要画出来。
	# 用"四角括号"而不是实心框：实心框在这套画里已经是"归属/夺走"的记号，
	# 角标才是"瞄准了、还没结算"，和我的黄框天然区分得开。
	if is_instance_valid(host.player_assembly):
		for e in host.player_assembly.intrusions:
			var attacker = e["by"]
			if not is_instance_valid(attacker) or not host.player_assembly.intrusion_live(attacker):
				continue
			var tgt = e["target"] if is_instance_valid(e["target"]) else host.player_assembly.controller_module
			if not is_instance_valid(tgt) or not is_instance_valid(tgt.assembly):
				continue
			var tp: Vector2 = tgt.assembly.module_world_position(tgt)
			var c := Color(0.95, 0.42, 0.32, 0.95)
			for corner in [Vector2(-28.0, -28.0), Vector2(28.0, -28.0),
					Vector2(-28.0, 28.0), Vector2(28.0, 28.0)]:
				draw_line(tp + corner, tp + corner - Vector2(signf(corner.x) * 12.0, 0.0), c, 3.0)
				draw_line(tp + corner, tp + corner - Vector2(0.0, signf(corner.y) * 12.0), c, 3.0)
	# 拔河条：**一条挂在被夺的那一块上**。我攻 = 条在敌人模块上；我守 = 条在我自己的模块上。
	# 几场同时开就几组，各自独立、互不干扰。
	for d in host.duels:
		var tgt = d.target
		if not is_instance_valid(tgt) or not is_instance_valid(tgt.assembly):
			continue
		var tp: Vector2 = tgt.assembly.module_world_position(tgt)
		_draw_tug_bar(tp, d.progress, 0.95 if d.contributes() else 0.40)
		# 守方的自动抵抗强度：红条越长顶得越狠（满血 + 黑客模块时会超过 1.0 = 净推进为负）
		var rel: float = clampf(host._hijack_pull(tgt, host._duel_defender_core(d)) * host.HIJACK_TIME, 0.0, 1.0)
		draw_rect(Rect2(tp - Vector2(32.0, 25.0), Vector2(64.0 * rel, 4.0)),
			Color(0.95, 0.32, 0.28, 0.9))


## 一条拔河条：中间刻度 = 平手，右侧橙 = 你在赢，左侧红 = 你在输。
## 停手的场用低透明度画——条子和进度都还在，只是这一侧不出力。
func _draw_tug_bar(c: Vector2, prog: float, alpha := 1.0) -> void:
	var w := 64.0
	var half := w * 0.5
	draw_rect(Rect2(c - Vector2(half, 34.0), Vector2(w, 7.0)), Color(0.06, 0.07, 0.09, 0.85))
	if prog > 0.0:
		draw_rect(Rect2(c - Vector2(0.0, 34.0), Vector2(half * prog, 7.0)),
			Color(0.95, 0.55, 0.30, alpha))
	else:
		draw_rect(Rect2(c - Vector2(half * -prog, 34.0), Vector2(half * -prog, 7.0)),
			Color(0.95, 0.32, 0.28, alpha))
	draw_line(c + Vector2(0.0, 32.0), c + Vector2(0.0, 43.0), Color(0.85, 0.9, 1.0, 0.8), 1.0)


## 被敌人夺走的模块：还挂在**你的车**上，但归属是别的车的活核心。
## 和 `_captured_by_player` 正好相反，所以画成红旗——一眼分得清是谁的。
func _captured_by_foe(m) -> bool:
	var me = host.player_assembly
	if not is_instance_valid(me) or not is_instance_valid(m) or not is_instance_valid(m.assembly):
		return false
	var root = m.assembly.owner_root(m)
	return root != null and root.def.is_core and root.is_live() and root.assembly != me


# ---------------------------------------------------------------- HUD

## 任务指引独立成一个标签：主 HUD 那串读数每帧重写、提示行也会被增援之类的消息顶掉，
## 只有这里保证"现在该干什么"永远看得见。
func _build_task_label() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 2
	host.add_child(layer)
	_task_label = Label.new()
	_task_label.position = Vector2(16.0, 548.0)
	_task_label.add_theme_font_size_override("font_size", 20)
	_task_label.add_theme_color_override("font_color", Color(0.93, 0.96, 1.0, 0.95))
	_task_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.85))
	_task_label.add_theme_constant_override("shadow_offset_x", 1)
	_task_label.add_theme_constant_override("shadow_offset_y", 1)
	layer.add_child(_task_label)
	# 悬停提示：跟着鼠标走，指到哪块模块就显示它叫什么
	_tip_label = Label.new()
	_tip_label.visible = false
	_tip_label.add_theme_font_size_override("font_size", 15)
	_tip_label.add_theme_color_override("font_color", Color(0.98, 0.99, 1.0, 0.96))
	_tip_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	_tip_label.add_theme_constant_override("outline_size", 4)
	layer.add_child(_tip_label)


## 试玩引导：开局铺一层说明，按任意键收起。
## 只做在正式关卡里——调试分支一进去就该看到判据文字，不需要这一层。
## `_intro_seen` 是静态的：Enter 重开会重建整个关卡，第二次起不再挡屏。
func _build_intro() -> void:
	if _intro_seen:
		return
	_intro_seen = true
	var layer := CanvasLayer.new()
	# 盖在右下角信号面板（layer 10）之上：引导期只该看见这一块说明。
	layer.layer = 11
	host.add_child(layer)
	var bg := ColorRect.new()
	bg.color = Color(0.03, 0.05, 0.09, 0.84)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(bg)
	var tl := Label.new()
	tl.set_anchors_preset(Control.PRESET_FULL_RECT)
	tl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	tl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	tl.add_theme_font_size_override("font_size", 19)
	tl.add_theme_constant_override("line_spacing", 9)
	tl.add_theme_color_override("font_color", Color(0.93, 0.96, 1.0))
	tl.text = "\n".join(PackedStringArray([
		"《第七码头》· 肃清",
		"",
		"你 = 左边那台带发光核心的车。目标：**打光场上所有敌人的核心**。",
		"打掉核心那台就失去控制、主炮立刻停火——不用追着残骸补枪。",
		"",
		"WASD 移动 · 鼠标瞄准 · 左键开火 · X 切对空/对地 · V 近防塔开关",
		"H 打残骸 · Y 修复 · Enter 重开",
		"",
		"黑幕之外你看不见；敌人也一样——它们的视野圈画在场上，青色是没看见你，红色是看见了。",
		"",
		"按任意键开始",
	]))
	layer.add_child(tl)
	_intro = layer


## 收起引导：任意键或鼠标按下都算。用 _unhandled_input 而不是 _input，
## 是为了让游戏自己的按键处理先跑完，引导只是个遮罩，不抢输入。
func _unhandled_input(event: InputEvent) -> void:
	if _intro == null:
		return
	var pressed := false
	if event is InputEventKey:
		pressed = event.pressed
	elif event is InputEventMouseButton:
		pressed = event.pressed
	if pressed:
		_intro.queue_free()
		_intro = null


## 电子战是否被内容层屏蔽。`host` 既可能是引擎本体（老路径 `game._demo.setup(self)`），
## 也可能是内容 API——两边都提供这个查询（本体是 `_ew_blocked()`，API 是 `ew_blocked()`），
## 这里只做一次适配，免得每个画标记的地方各写一遍。
func _ew_blocked() -> bool:
	if host == null:
		return false
	if host.has_method("ew_blocked"):
		return host.ew_blocked()
	return host._ew_blocked()


## 每帧更新悬停提示：鼠标在哪个模块多边形里就显示哪个名字。
func _refresh_tip() -> void:
	if _tip_label == null:
		return
	var m = host.module_at(host.get_global_mouse_position())
	if m == null:
		_tip_label.visible = false
		return
	_tip_label.visible = true
	_tip_label.text = host.module_name(m)
	# 血量跟名字一起显示：打模块时要能看出"还差几发"
	_tip_label.text += "  HP %d/%d" % [
		int(round(maxf(float(m.hp), 0.0))),
		int(round(maxf(float(m.def.hp), 0.0))),
	]
	# 电子战被屏蔽时，悬停只报名字与血量：归属、夺取、自主运作这些词都会把玩家
	# 引向按不出来的键（右键/K/U 全被内容层挡掉），所以整段一起收掉。
	if not _ew_blocked():
		# 已被夺取的模块：名字后直接写清楚归属，别让人以为"它只是坏了"
		if _captured_by_player(m):
			_tip_label.text += "（已被夺取）"
		elif _captured_by_foe(m):
			_tip_label.text += "（已被敌方夺取）"
		# 入侵交互：悬停只负责"告诉你这是什么"，选中必须靠右键点一下——
		# 悬停选目标太容易误操作，而第一次按 K 是不可逆的。
		if _is_enemy_target(m):
			_tip_label.text += "（敌方正夺它 · 右键停手/接回，算力让给别处）"
		elif host._duel_on(m) != null:
			_tip_label.text += "（我在夺它 · 进攻不能取消）"
		elif host._is_hijackable(m):
			_tip_label.text += "（右键选为夺取目标）"
		# 悬停时直接说清"它为什么不听你的"：这类模块自己有动力源，黑掉别的模块不会让它停
		for busy in _foreign_active_modules():
			if busy == m:
				_tip_label.text += "（自主运作中）"
				break
	_tip_label.position = get_viewport().get_mouse_position() + Vector2(16.0, 10.0)


## 这块模块是不是正被敌人选中（它的一条入侵关系指定了我这一块）。
func _is_enemy_target(m) -> bool:
	var me = host.player_assembly
	if not is_instance_valid(me) or not is_instance_valid(m):
		return false
	for e in me.intrusions:
		if e["target"] == m and is_instance_valid(e["by"]) and me.intrusion_live(e["by"]):
			return true
	return false


func _refresh_task() -> void:
	if _task_label == null:
		return
	if DEBUG_HOWITZER_TEST:
		_task_label.text = "调试：往右开进视野圈（1300）→ 榴弹 + 加农炮同时开火 → 看近防塔拦截\n累计暴露 %.1fs" % _exposed
		return
	if DEBUG_DOCK_TEST:
		_task_label.text = "阶段 26：样本在 (150,±90) · 上游核心 (520,0) 血 6\nF 对接 / U 配对 · 判据：已配对件不能出现在对接候选里"
		return
	if DEBUG_EMP_TEST:
		_task_label.text = "阶段 27：EMP 炮台 (620,0) 连射干扰弹 · 命中 3 发打满干扰条\n打满后该模块整条能力链停摆 · 停火 0.6s 后回落，归零才复活"
		return
	if DEBUG_BOARDING_TEST:
		var head := "阶段 36：敌方登舰 · 它会自己开过来强焊你（按 G 解不开）"
		if is_instance_valid(host.player_assembly) and host.player_assembly.controller_module != null \
				and not host.player_assembly.controller_module.is_live():
			head = "✕ 你的核心被夺走 · 它正开着你的车离开（Enter 重开）"
		_task_label.text = "%s\n两根条各画各的：它夺你的核心一条（挂在你的核心上）、你夺它一条（挂在它的核心上）\n它那条会自己推；你那条要右键选中它的核心再连打 K\n%s" % [
			head, _duel_lines(),
		]
		return
	if DEBUG_HOSTILE_DOCK_TEST:
		var head := "阶段 37：模块级入侵 · 右键选目标，连打 K 才开打 · A(300,−90) 无黑客 · B(300,90) 带黑客模块"
		if is_instance_valid(host.player_assembly) and host.player_assembly.controller_module != null \
				and not host.player_assembly.controller_module.is_live():
			head = "✕ 对抗失败 · 你的核心被反制瘫痪（Enter 重开）"
		var busy: Array = []
		for m in _foreign_active_modules():
			busy.append(host.module_name(m))
		var live_line := ""
		if not busy.is_empty():
			live_line = "\n⚠ 仍在自主运作（不听输入、只能黑它本身或它的核心）：%s" % "、".join(busy)
		_task_label.text = "%s\n① F 强焊 B → 右键点紫色黑客模块选中 → 连打 K 黑掉它（它的回拽会降）\n② 再右键选举它的核心 → 连打 K → 整组归你 · 黑掉的模块会插蓝旗\n%s%s" % [
			head, _duel_lines(), live_line,
		]
		return
	if DEBUG_REMOTE_HACK_TEST:
		var head := "阶段 40：单向渗透信道 · 敌件在 (460,0)，不接触就来夺你的行走模块"
		var rate: float = host._remote_tap_hz()
		var state := "链路有效 · 入侵速率 %.1f 下/秒" % rate
		if rate <= 0.0:
			state = "链路已断 —— 条子会自己回落"
		_task_label.text = "%s\n条子挂在**被夺的那块**上：它夺你的行走模块 → 条在你这一块上 · 你反击 → 另开一条挂在它的模块上\n它那条信道是单向的，反渗透不过去：要反击先按 U 用自己的黑客模块另建一条\n%s · %s" % [
			head, state, _duel_lines(),
		]
		return
	if DEBUG_MULTI_HACK_TEST:
		var n: int = maxi(host.duels.size(), 1)
		var cap: float = host._hack_capacity()
		var head := "阶段 41：多目标均摊 · 敌件在 (460,0)，4 块黑客分两条链路盯你的行走模块与装甲"
		_task_label.text = "%s\n%d 场同时开打 · 我方算力 %.1f（1.0 手 + 2 块黑客）· 每下均摊 %.3f（单场 %.3f）· 已选 %d 块\n%s\n右键它的一块 = 选中它作为**新的**夺取目标（可多选，先夺黑客它推得就慢）；右键自己被打的块 = 停手/接回，条子和进度都留着" % [
			head, host.duels.size(), cap, host.HIJACK_TAP * cap / float(n),
			host.HIJACK_TAP * cap, host.hijack_sel.size(), _duel_lines(),
		]
		return
	if DEBUG_MULTI_FOE_HACK_TEST or DEBUG_TURNCOAT_TEST:
		var me = host.player_assembly
		var lost: Array = []
		var core_ok := false
		if is_instance_valid(me):
			core_ok = me.controller_module != null and me.controller_module.is_live()
			for m in me.modules:
				if not me.owns_module(m):
					lost.append(host.module_name(m))
		var head := "阶段 48：两台电子战车各自建链（关系一条都没手写）· 连打 K 顶住"
		var how := "右键自己被打的块 = 停手/接回（条子留着）· 右键它的一块 = 选中它作为新的夺取目标 · 链路箭头指向挨打的一方"
		if DEBUG_TURNCOAT_TEST:
			head = "阶段 50：赢下它车头那门炮 → 归你，鼠标瞄准 + 左键开火（炮身不转，子弹朝鼠标飞）"
			how = "右键敌车车头那块炮 = 选中它为目标 · 打赢就归你 · 夺下后按住左键朝鼠标打 · 被抢回立刻停火"
		if not core_ok:
			head = "✕ 载具被夺 · 核心被反制，它正开着你的车离开（Enter 重开）"
		_task_label.text = "%s\n对抗 %d 场 · 我方算力 %.1f · 已被夺 %d 块%s\n%s\n%s" % [
			head, host.duels.size(), host._hack_capacity(), lost.size(),
			("（%s）" % "、".join(lost)) if not lost.is_empty() else "",
			_duel_lines(), how,
		]
		return
	if _state == 1:
		_task_label.text = "★ 全部肃清 · 评级 %s · 用时 %.0fs · 暴露 %.1fs\n按 Enter 重开" % [
			_rating(), _elapsed, _exposed
		]
		return
	if _state == 2:
		_task_label.text = "✕ 载具损毁 · 已清 %d/%d · 用时 %.0fs\n按 Enter 重开" % [
			_foe_total - _alive_count(), _foe_total, _elapsed
		]
		return
	_task_label.text = "%s\n已清 %d/%d · 用时 %.0fs · 累计暴露 %.1fs" % [
		_objective_line(), _foe_total - _alive_count(), _foe_total, _elapsed, _exposed
	]


## 分步指引：只按"人在哪一区"给下一步，不做成固定文案。
## 通关条件只有一个：**打掉所有敌人的核心**（打掉核心 = 那台车失去控制、主炮停火）。
func _objective_line() -> String:
	var p = host.player_assembly
	if not is_instance_valid(p):
		return "✕ 载具损毁"
	var x: float = p.global_position.x
	if x < 400.0:
		# 慢速段只教"压过去"，这一段唯一的活靶是空中那台
		return "① 往东走：压载带上没有火力。空中无人机按 X 切对空再打"
	if x < 700.0:
		return "② 厂房只有南北两道门；守望塔背对北门，从背后摸过去（打核心）"
	if x < 980.0:
		return "② 门外是两侧交叉火力：按 V 把盾合拢成尖顶，冲过去"
	return "③ 核心舱：重炮有掩体挡正面，绕侧翼；两台会动的敌车只有看见你才追、才开火"


# ---------------------------------------------------------------- 场地

## 三个区。原则只有一条：**难度不叠加**。
## 路难走的地方不安排火力，有火力的地方一定留得出机动空间。
##   A 压载带：慢 = 安全。出生点正前方一条横贯的矮障碍带，一个会打的敌人都没有。
##   B 厂房双门：从背后接近守望塔（锥形视野的教学），出门才是侧翼交叉火力——
##     这一段是给"盾合拢成尖顶"用的冲锋段。
##   C 核心舱：掩体后的榴弹重炮（逼你绕后）+ 目标件近卫。这里是唯一的难度峰值。
func _build_terrain() -> void:
	# 场地边界：一圈**无敌墙**（armor 999，子弹一律打不穿）。
	# 目的是把整块场地关起来：玩家和会动的敌车都跑不出去，也不会一路开出地面贴图之外。
	# 内沿在 ±1500，正好是玩家视野半径——站在场地中央时，边界就是"看得见的尽头"。
	const RING_INNER := 1500.0
	const RING_THICK := 60.0
	const RING_ARMOR := 999.0
	var off: float = RING_INNER + RING_THICK * 0.5
	var span: float = RING_INNER * 2.0 + RING_THICK * 2.0
	host._add_wall(Vector2(0.0, -off), Vector2(span, RING_THICK), RING_ARMOR)
	host._add_wall(Vector2(0.0, off), Vector2(span, RING_THICK), RING_ARMOR)
	host._add_wall(Vector2(-off, 0.0), Vector2(RING_THICK, span), RING_ARMOR)
	host._add_wall(Vector2(off, 0.0), Vector2(RING_THICK, span), RING_ARMOR)
	# A 压载带：两侧只用低矮围挡标出场地边界，不做成隧道——窄和慢不能同时加在玩家身上
	host._add_wall(Vector2(150.0, -300.0), Vector2(360.0, 40.0))
	host._add_wall(Vector2(150.0, 300.0), Vector2(360.0, 40.0))
	host._add_low_obstacle(Vector2(260.0, 0.0), Vector2(260.0, 420.0))
	# B 厂房正面：一堵墙 + 南北两道 80px 的门。门窄，但门外是开阔地
	host._add_wall(Vector2(620.0, 0.0), Vector2(60.0, 300.0))
	host._add_wall(Vector2(620.0, -320.0), Vector2(60.0, 180.0))
	host._add_wall(Vector2(620.0, 320.0), Vector2(60.0, 180.0))
	# C 掩体：只挡重炮台正西方向。正面硬顶会被压制，绕到侧后才打得着它
	host._add_wall(Vector2(1030.0, -190.0), Vector2(240.0, 40.0))


# ---------------------------------------------------------------- 敌人

func _spawn_enemies() -> void:
	# A：过带之后才会进射程的弱炮。血 12 甲 8，一炮点掉——
	# "压载带上被打"是最糟糕的组合：又慢又要打，所以它 240 的射程刚好够不到带尾。
	var dud_def := DemoDefs.enemy_turret()
	dud_def.id = &"enemy_dud"
	dud_def.color = Color(0.78, 0.46, 0.30)
	_bulk(dud_def, 1.5)
	for ab in dud_def.abilities:
		if ab is Abilities.TurretAI:
			ab.use_radar = true
			ab.scan_radius = 240.0
			ab.scan_interval = 0.8
			ab.fire_interval = 4.5
			ab.bullet_speed = 480.0
	_sentries.append(_spawn_one(dud_def, Vector2(760.0, 250.0), PI))

	# B：守望塔背对北门。背面接近安全——这是"锥形视野"的第一课
	var watcher_def := DemoDefs.enemy_watcher()
	_bulk(watcher_def, 1.5)
	var watcher = _spawn_one(watcher_def, Vector2(780.0, -260.0), 0.0)
	_tune(watcher, 320.0, 0.6, 2.8, 650.0)
	for ab in watcher.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.patrol_speed_deg = 8.0
	_sentries.append(watcher)

	# C：掩体后的重炮台。它是这一段的压制核心，两种火力距离不同，不会同时压上来
	_heavies.append(_spawn_heavy(Vector2(1150.0, -300.0), PI))


## 炮台"压舱"：质量靠**换更大面积的模块 + 更高密度的材质**间接加上去，
## 不手写 `mass`——面积 × 密度才是唯一权威，手写的值会在烘焙时被物理模型覆盖。
## 代价是血量与装甲也按同一套模型一起涨，所以这一版炮台**数量减半、单体变沉变硬**：
## 挨玩家几发炮弹也推不动、打不散，不再出现"被一炮崩飞半张地图"。
func _bulk(def: ModuleDef, scale: float) -> void:
	var poly := PackedVector2Array()
	for p in def.polygon:
		poly.append(p * scale)
	def.polygon = poly
	# 装甲钢的密度（7.8）> 武器钢（7.0），是"同体积更沉"的那一半来源
	def.material = ModuleDef.MAT_ARMOR


## 教学局的炮台统一调软：扫描慢一点、开火慢一点、弹速低一点。
## 弹速同时决定撞击伤害（伤害来自动量），所以压低弹速比改血量更直观。
func _tune(asm, radius: float, scan_interval: float, fire_interval: float, bullet_speed: float) -> void:
	for ab in asm.modules[0].def.abilities:
		if ab is Abilities.TurretAI:
			ab.scan_radius = radius
			ab.scan_interval = scan_interval
			ab.fire_interval = fire_interval
			ab.bullet_speed = bullet_speed


## 重炮台：壳沿用 enemy_turret，只换血/甲/弹种与射程。
## 血 70 / 甲 35：轻甲车正面也打得动，不至于逼玩家只能走一条路。
func _spawn_heavy(pos: Vector2, rot: float):
	var d := DemoDefs.enemy_turret()
	d.id = &"enemy_heavy"
	d.color = Color(0.66, 0.34, 0.72)
	_bulk(d, 1.75)
	for ab in d.abilities:
		if ab is Abilities.TurretAI:
			ab.use_radar = true
			ab.scan_radius = 460.0
			ab.scan_interval = 0.6
			ab.noise_window = 2.0
			ab.fire_interval = 5.5
			# 榴弹 + 抛射：按距离解高低角，能越过墙砸落点；血只有 2，可以在半路打掉。
			# 看不见你、但听到枪声时照样隔墙抛——掩体挡视线，不挡弹道。
			ab.bullet_def = DemoDefs.grenade()
			ab.bullet_speed = 650.0
			ab.lob = true
			ab.range_max = 850.0
	return _spawn_one(d, pos, rot)


## 空中无人机：AIR 层的静止目标。对地弹从它下面穿过去，只有 X 切到对空才打得到。
func _spawn_air() -> void:
	_air_asm = bake.spawn_component([{
		"def": DemoDefs.air_drone(),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}])
	_air_asm.position = Vector2(380.0, -160.0)
	_air_asm.controller_module = _air_asm.modules[0]
	host.assemblies.append(_air_asm)


# ---------------------------------------------------------------- 会动的敌车

## 六台"有人操作的敌车"，直接用 `VehiclePrefabs` 的六种模板各生成一台：
## 车体 + 侧裙 + 首上 + 引擎舱 + 炮塔，和玩家的车同一级别的模块精细度。
## 位置是绕场地一圈的六个点（都离墙 ≥100px，墙表见 `_build_terrain()`），
## 车头一律朝向场地中心——玩家出生就在它们的视野边缘，出门即多点接触。
## 它们用**与玩家完全相同的那套感知**（`content/ai/vision_ai.gd`）：
##   · 车头看得见你 → 转正、靠近；你一躲到墙后 → 立刻停火停步（没有记忆追踪）；
##   · **炮塔独立旋转**：车头没对准也能把炮口转过去打，射界全向。
## 车体自己不再扣扳机（can_fire = false），所有火力都从炮塔出——
## 否则会出现"车身炮与炮塔炮"两套瞄准，难以解释也难平衡。
func _spawn_hunters() -> void:
	for spec in [
		# 东北：侦察车（视野最远，负责先发现你）
		{"id": &"scout", "pos": Vector2(820.0, 100.0)},
		# 正东：步战车（高射速机炮压制）
		{"id": &"ifv", "pos": Vector2(820.0, -120.0)},
		# 东南：主战坦克（重炮，最硬）
		{"id": &"mbt", "pos": Vector2(1000.0, 260.0)},
		# 西北：自行火炮（隔墙抛榴弹，逼你去切对空/走位）
		{"id": &"spg", "pos": Vector2(1000.0, -330.0)},
		# 西南：防空车（炮塔甩得最快，贴脸也甩得掉）
		{"id": &"aa", "pos": Vector2(1270.0, 150.0)},
		# 正北：突击车（短射程厚甲，逼你保持距离）
		{"id": &"bulwark", "pos": Vector2(1300.0, -400.0)},
	]:
		var prefab: Dictionary = VehiclePrefabs.get_prefab(spec["id"])
		var asm = bake.spawn_component(prefab["specs"])
		if asm == null:
			continue
		asm.position = spec["pos"]
		# 车头（+X）朝向场地中心
		asm.rotation = (Vector2.ZERO - spec["pos"]).angle()
		asm.controller_module = asm.modules[int(prefab["hull_index"])]
		host.assemblies.append(asm)

		var ai = VisionAI.new()
		ai.setup(asm, host.player_assembly, host.nature_rects())
		ai.can_fire = false
		var cfg: Dictionary = prefab["ai"]
		ai.radius = float(cfg.get("vision", 1400.0))
		ai.stop_distance = float(cfg.get("stop", 340.0))
		ai.brake_band = float(cfg.get("brake", 170.0))
		# 车上炮塔正常上班：车头负责"往哪开"、炮塔负责"打谁"，两者解耦。
		var turret = VehiclePrefabs.turret_of(asm, int(prefab["turret_index"]))
		if turret != null:
			ai.add_turret(turret)
		var ctrl := Controller.new()
		ctrl.slot = host.players.claim_slot()
		ctrl.players = host.players
		ctrl.source = ai
		ctrl.assemblies = [asm]
		host.controllers.append(ctrl)

		_hunters.append(ai)
		_hunter_asms.append(asm)


# ---------------------------------------------------------------- 每帧

func tick(delta: float) -> void:
	_pulse += delta
	_refresh_tip()
	# 引擎声跟着油门走；结算之后也要继续响（车还在怠速），所以放在状态判断之前
	if _sfx != null:
		var th := 0.0
		var p = host.player_assembly
		if is_instance_valid(p) and p.input_frame != null:
			th = p.input_frame.throttle
		_sfx.tick(delta, th)
	if _state != 0:
		_refresh_task()
		queue_redraw()
		return
	_elapsed += delta
	_tick_exposure(delta)
	if DEBUG_DOCK_TEST:
		_dock_selfcheck()
	if DEBUG_HOSTILE_DOCK_TEST:
		_hostile_selfcheck()
	# 调试场景只测单一机制：不判胜负，免得弹窗打断观察
	if not (DEBUG_HOWITZER_TEST or DEBUG_DOCK_TEST or DEBUG_EMP_TEST or DEBUG_HOSTILE_DOCK_TEST \
			or DEBUG_MULTI_FOE_HACK_TEST or DEBUG_TURNCOAT_TEST):
		_check_result()
	_refresh_task()
	queue_redraw()


## 暴露：任意一台炮台（哨戒 / 守望 / 重炮台）锁着玩家，或者任意一台会动的敌车
## 的可见多边形里有玩家，就计时。"被看见"这件事不该取决于看见你的那台东西叫什么名字。
func _tick_exposure(delta: float) -> void:
	for a in _sentries + _heavies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		for ab in a.modules[0].def.abilities:
			if ab is Abilities.TurretAI and ab.is_locked():
				_exposed += delta
				return
	for b in _hunters:
		if b != null and b.sees_target:
			_exposed += delta
			return


# ---------------------------------------------------------------- 胜负

## 本关全部敌对装配体（炮台 + 会动的敌车 + 空中无人机）。
func _foe_list() -> Array:
	var out: Array = []
	out.append_array(_sentries)
	out.append_array(_heavies)
	out.append_array(_hunter_asms)
	if is_instance_valid(_air_asm):
		out.append(_air_asm)
	return out


## 一台敌人"还算活着"的判据是**它还有活核心**，不是"节点还在"。
## 打掉核心 → 整组失去控制、主炮立刻停火（`Weapon.tick` 要求 body.controlled）；
## 剩下带炮的残骸不该继续算进"待清目标"，否则玩家得追着碎片补枪。
func _foe_alive(a) -> bool:
	if not is_instance_valid(a):
		return false
	return a.control_core() != null


func _alive_count() -> int:
	var n := 0
	for a in _foe_list():
		if _foe_alive(a):
			n += 1
	return n


func _check_result() -> void:
	if _foe_total <= 0:
		return
	if not is_instance_valid(host.player_assembly):
		_finish(2, "载具损毁")
		return
	if _alive_count() == 0:
		_finish(1, "")


func _finish(state: int, reason: String) -> void:
	_state = state
	_fail_reason = reason
	host._hint = ""
	_refresh_task()


func _rating() -> String:
	if _exposed <= 0.05:
		return "S"
	if _exposed <= 3.0:
		return "A"
	if _exposed <= 8.0:
		return "B"
	return "C"


# ---------------------------------------------------------------- 绘制

## **所有炮台的视野必须画出来**：玩家要靠"锥形/整圆 → 背后安全"来决策，
## 只靠开火暴露去猜，第一次玩的人根本不知道自己在谁的视线里。
## 会动的敌车再画它的可见多边形——它看没看见你，必须是能读出来的信息。
func _draw() -> void:
	_draw_cones()
	_draw_hunters()
	_draw_links()
	_draw_jam()
	# 电子战被内容层屏蔽（当前 demo 就是如此）：归属旗、拔河条、入侵链路、
	# 下手选中框一律不画。只关"画"，机制与验收场景都还在——
	# `capabilities.block_electronic_warfare` 置回 false 就整套回来。EMP 的干扰条不属于电子战。
	if not _ew_blocked():
		_draw_hijack()
	_draw_hint_arrow()


## 会动的敌车：**一条视线**——青色 = 通（但它可能还没发现你，取决于方向衰减），
## 红色 = 被墙挡住。看见了就再拉一条线到你的车上。
## 这层是本关最重要的可读性来源——"躲墙后"这条战术必须靠眼睛能验证，不能靠猜。
func _draw_hunters() -> void:
	for b in _hunters:
		if b == null or not is_instance_valid(b.self_assembly):
			continue
		# 核心死了/瘫了 = 这台车没有驾驶员：感知线整条撤掉。
		# 残骸继续飘是物理的事，不该再挂着一条"它在看谁"的线（玩家会以为它还活着）。
		if not _hunter_has_core(b):
			continue
		if b.sees_target:
			draw_line(b.eye_now, b.los_to, Color(1.0, 0.45, 0.35, 0.55), 1.5)
			if is_instance_valid(host.player_assembly):
				draw_line(b.self_assembly.global_position, host.player_assembly.global_position,
					Color(1.0, 0.35, 0.30, 0.40), 1.5)
		else:
			# 看不见：只画"它朝哪儿看"的一小段，**绝不把线拉到玩家身上**。
			# `los_to` 永远指向目标质心，照抄会变成"蓝色追踪线指着你"——
			# 那是用 UI 把对手的实时位置漏出来，和 DESIGN §19 的"NPC 不许凭空知道"直接冲突。
			var f: Vector2 = b.self_assembly.get_control_forward()
			draw_line(b.eye_now, b.eye_now + f * 90.0, Color(0.35, 0.85, 1.0, 0.35), 1.5)


## 这台车还有没有驾驶员：有活着的核心才算。
## 判据与"失去控制"一致——核心被打死/打瘫之后，输入进不去，感知也不该再画。
func _hunter_has_core(b) -> bool:
	var a = b.self_assembly
	if a == null or not is_instance_valid(a):
		return false
	for m in a.modules:
		if m.def.is_core and m.is_live():
			return true
	return false


## 无线配对：两块无线模块之间拉一条直线段。
## 只在**一端**画（peer 互为反向引用，两端都画会重影），判据是模块 uid 小的一侧。
## 颜色区分三种状态：亮青 = 链路有效；暗灰 = peer 还在但链路已断（超距/对端没核/被并体）；
## 不画 = 根本没配对。端点画一个小方点，方便看清是哪块模块在发信。
func _draw_links() -> void:
	if host == null:
		return
	for a in host.assemblies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		var wl = a.wireless_module()
		if wl == null:
			continue
		var peer = wl.get_state(&"peer", null)
		if not is_instance_valid(peer) or not is_instance_valid(peer.assembly):
			continue
		# 两端互为引用时只画一次；只有单端写了 peer 的（例如调试里手工挂的）照常画
		var back = peer.get_state(&"peer", null)
		if is_instance_valid(back) and back == wl and peer.uid < wl.uid:
			continue
		var p0: Vector2 = a.module_world_position(wl)
		var p1: Vector2 = peer.assembly.module_world_position(peer)
		var live: bool = peer.is_active() \
			and peer.assembly.has_active_core() != a.has_active_core() \
			and a.wireless_in_range(wl, peer)
		if live:
			draw_line(p0, p1, Color(0.45, 0.95, 1.0, 0.75), 2.0)
			draw_circle(p0, 4.0, Color(0.45, 0.95, 1.0, 0.95))
			draw_circle(p1, 4.0, Color(0.45, 0.95, 1.0, 0.95))
		else:
			draw_line(p0, p1, Color(0.65, 0.65, 0.70, 0.35), 1.5)
			draw_circle(p0, 3.0, Color(0.65, 0.65, 0.70, 0.55))
			draw_circle(p1, 3.0, Color(0.65, 0.65, 0.70, 0.55))


## 视野圈：和潜行关（场景 17/18）同一套画法——整圆是天性 360°，扇形是 ±60°，
## 锁定时变红。重炮台也画，玩家才知道"墙后面那台正盯着哪个方向"。
func _draw_cones() -> void:
	for a in _sentries + _heavies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		var radius := 0.0
		var half := 180.0
		var locked := false
		for ab in a.modules[0].def.abilities:
			if ab is Abilities.TurretAI:
				radius = ab.scan_radius
				half = ab.scan_half_angle_deg
				locked = ab.is_locked()
		if radius <= 0.0:
			continue
		var col := Color(1.0, 0.35, 0.30, 0.60) if locked else Color(0.90, 0.75, 0.25, 0.30)
		if half >= 179.0:
			draw_circle(a.global_position, radius, Color(col.r, col.g, col.b, 0.055))
			draw_arc(a.global_position, radius, 0.0, TAU, 64, col, 2.0)
			continue
		var pts := PackedVector2Array()
		pts.append(a.global_position)
		var base: float = a.get_control_forward().angle()
		var steps := 20
		for i in steps + 1:
			var ang: float = base - deg_to_rad(half) + deg_to_rad(half * 2.0) * float(i) / float(steps)
			pts.append(a.global_position + Vector2.from_angle(ang) * radius)
		draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.10))
		draw_polyline(pts, col, 2.0)


## 目标方向箭头：贴在车头前方 110px，指向**最近的一台还活着的敌人**。
## 小地图和路径点都没有，这个箭头是最省事的指路方式；
## "全部敌人"这种目标没有单一目的地，就近指向是唯一说得通的版本。
func _draw_hint_arrow() -> void:
	var p = host.player_assembly
	if not is_instance_valid(p) or _state != 0:
		return
	var goal := Vector2.ZERO
	var best := INF
	for a in _foe_list():
		if not _foe_alive(a):
			continue
		var d: float = a.global_position.distance_to(p.global_position)
		if d < best:
			best = d
			goal = a.global_position
	if best == INF:
		return
	var dir: Vector2 = (goal - p.global_position)
	if dir.length() < 40.0:
		return
	dir = dir.normalized()
	var at: Vector2 = p.global_position + dir * 110.0
	var side := dir.rotated(PI * 0.5)
	var tip: Vector2 = at + dir * 18.0
	var a1: Vector2 = at - dir * 6.0 + side * 12.0
	var a2: Vector2 = at - dir * 6.0 - side * 12.0
	var col := Color(0.55, 0.85, 1.0, 0.55)
	draw_line(a1, tip, col, 3.0)
	draw_line(a2, tip, col, 3.0)


# ---------------------------------------------------------------- 工具

func _spawn_one(def: ModuleDef, pos: Vector2, rot: float):
	var asm = bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE,
	}])
	asm.position = pos
	asm.rotation = rot
	asm.controller_module = asm.modules[0]
	host.assemblies.append(asm)
	return asm
