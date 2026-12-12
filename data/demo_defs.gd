class_name DemoDefs
extends RefCounted

## 重制版 demo 的载具型号库。
## 约束：单模块 Artifact 的推进器布局必须关于前向轴（y = 0）成镜像，
## 满油门直行的合力作用线必然穿过质心，不允许自发偏航。
## 不对称型号要等多模块烘焙（配重）可用之后再做。

## 模块表（`content/data/modules.json`）：HUD 悬停名优先从那里取，
## 这样 JSON 里新加的模块不用回头补这张手写名字表。
const ModuleDefsScript = preload("res://content/prefabs/module_defs.gd")

const MODEL_NAMES := [
	"T-001 坦克履带",
	"T-002 单推进器直飞",
	"T-004 无抓地滑行",
	"T-005 RCS 横移",
	"T-006 TVC 矢量",
	"T-007 轮式漂移",
	"T-008 步行机甲",
]

## 模块显示名：id → 玩家看得懂的名字。**内容数据，不是机制**——
## 机制只认 id，名字只影响"鼠标指上去看到什么"。没登记的退回 id。
const NAMES := {
	&"t001_tank": "履带底盘",
	&"t002_single": "单推进底盘",
	&"t004_slip": "滑移底盘",
	&"t005_rcs": "姿控底盘",
	&"t006_tvc": "矢量底盘",
	&"t007_wheel": "轮式底盘",
	&"t008_walker": "步行底盘",
	&"s1_aim": "瞄准模块",
	&"r1_radar": "雷达",
	&"r2_radar_lead": "提前量雷达",
	&"wl1_link": "无线模块",
	&"wg1_hull": "车身",
	&"cmd1_command": "指挥核心",
	&"wg2_nav": "导航模块",
	&"pose_rx": "姿态接收器",
	&"p1_floater": "浮游组件",
	&"sh1_shield": "护盾",
	&"a1_arm": "机械臂",
	&"armor_plate": "装甲板",
	&"thruster_pod": "推进器",
	&"hack_unit": "黑客模块",
	&"capture_unit": "捕获模块",
	&"boarder_core": "登舰核心",
	&"hostile_osc": "敌方核心",
	&"spar_core": "哑铃核心",
	&"spar_weight": "配重",
	&"spar_rod": "哑铃杆",
	&"spar_jet_up": "上推喷口",
	&"spar_jet_down": "下推喷口",
	&"m1_missile": "导弹（挂载）",
	&"m1_missile_fly": "导弹",
	&"m1_ram": "冲撞杆",
	&"m2_plate": "装甲板",
	&"m3_ballast": "配重块",
	&"m4_grip": "抓地轮",
	&"m5_pod": "推进器",
	&"test_slug": "配重块",
	&"uav_script": "无人机核心",
	&"uav_body": "无人机机身",
	&"uav_shuttle": "无人机舱",
	&"enemy_turret": "敌方炮台",
	&"enemy_sentry": "哨戒塔",
	&"enemy_watcher": "守望塔",
	&"air_drone": "空中无人机",
	&"w1_cannon": "机炮",
	&"w1a_cannon_fast": "速射炮",
	&"w1_cannon_aa": "对空机炮",
	&"w2_ciws": "近防炮",
	&"w3_ciws_turret": "车尾近防塔",
	&"w4_semiauto": "半自动炮",
	&"w10_howitzer": "榴弹炮",
	&"w2_shotgun": "霰弹炮",
	&"w3_heavy": "重炮",
	&"w4_bouncer": "跳弹炮",
	&"w5_laser_pierce": "穿墙激光",
	&"w5_laser_block": "激光",
	&"shell_pellet": "小口径弹",
	&"shell_heavy": "穿甲弹",
	&"shell_bouncer": "跳弹",
	&"shell_grenade": "榴弹",
	&"shell_grenade_flat": "平射榴弹",
	&"emp_round": "干扰弹",
	&"ciws_bullet": "近防弹",
	&"ciws_bullet_air": "近防弹",
	&"bullet_recoil_test": "后坐测试弹",
	&"debris_core": "残骸（带核）",
	&"debris_nocore": "残骸",
	&"minotaur": "巨型载具",
	&"t009_legs": "行走模块",
}


## 模块叫什么：优先内容里登记的名字，没登记就用 id。
static func name_of(def) -> String:
	if def == null:
		return ""
	if ModuleDefsScript.has(def.id):
		return ModuleDefsScript.label(def.id)
	return String(NAMES.get(def.id, String(def.id)))

const PLAYER_THRUST := 620.0
const MINOTAUR_THRUST := 260.0
## 玩家动力倍率（2026-12-11）：玩家要求"动力 +33%，旋转与前后一起"。
## **只加在玩家车体上**：`tank_tread()` 同时被敌方 MBT 复用（`content/prefabs/vehicles.gd`），
## 直接改 `PLAYER_THRUST` 会把敌人一起强化。旋转来自同一组喷口的差速，
## 推力放大后角加速度同比放大，所以 `steer_gain` 不用动。
const PLAYER_POWER_SCALE := 1.33


static func model_count() -> int:
	return MODEL_NAMES.size()


static func model_name(index: int) -> String:
	if index < 0 or index >= MODEL_NAMES.size():
		return "未知型号"
	return MODEL_NAMES[index]


static func model_def(index: int, pose_unlocked := false) -> ModuleDef:
	var d: ModuleDef
	match index:
		1:
			d = single_thruster()
		2:
			d = slipper()
		3:
			d = rcs()
		4:
			d = tvc()
		5:
			d = wheeled()
		6:
			d = walker()
		_:
			d = tank_tread()
	_attach_mouse_aim(d)
	attach_pose_report(d, pose_unlocked)
	return d


## 核心的位姿上报（W3）：两个 point 口一直存在，值是否有效由 `unlocked` 决定。
## 默认锁定（初级核心），测试场景给玩家装的是解锁过的核心版本。
static func attach_pose_report(d: ModuleDef, unlocked := false) -> ModuleDef:
	var a := Abilities.PoseReport.new()
	a.unlocked = unlocked
	d.abilities.append(a)
	d.add_output_port(&"pos", &"pos", &"point")
	d.add_output_port(&"fwd", &"fwd", &"point")
	return d


## 鼠标瞄准是所有"能转向"的核心的标配：独立瞄准模块已取消，能力直接长在核心上。
## 只是多一个输入口和两个 steer 输出口——把 turn 接到自己的 steer 上才接管，否则仍是键盘转向。
## 没有 turn 输入的型号（比如单推进器直飞）不装，它本来就不能转。
static func _attach_mouse_aim(d: ModuleDef) -> void:
	var can_turn := false
	for q in d.input_ports:
		if q.semantic == &"steer":
			can_turn = true
			break
	if not can_turn:
		return
	var aim := Abilities.MouseAim.new()
	if d.chassis == ModuleDef.CHASSIS_HOVER:
		# 悬浮没有角摩擦（grip 0 → 角阻尼 0），纯 P 控制必然谐振。
		# 靠 MouseAim 的 D 项（角速度阻尼）收敛，死区就能回到常规档。
		aim.full_deg = 12.0
		aim.deadzone_deg = 2.5
		aim.min_output = 0.05
		aim.damping = 0.25
	else:
		# 跟瞄增益：误差 3.5° 就给满舵、死区 0.6°。
		# 原来 5°/1° 时车身稳定落后瞄准点一两度，子弹飞出去正好落在目标后面一点。
		aim.full_deg = 3.5
		aim.deadzone_deg = 0.6
	d.abilities.append(aim)
	d.add_input_port(&"aim", &"aim_point", &"point")
	d.add_output_port(&"cw", &"steer", &"level")
	d.add_output_port(&"ccw", &"steer", &"level")


## 阶段 40：独立的**行走模块**（不是核心）。玩家车上的位移全部由它出力，
## 核心不带推进器——这样"被夺走"才有分量：整台车立刻不听你，只能被对方开着走。
## 参数照抄机甲底盘的平移/转向组，只是不带 `is_core`。
static func walker_unit() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t009_legs"
	d.material = ModuleDef.MAT_MACHINE
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 3200.0
	d.hp = 80.0
	d.chassis = ModuleDef.CHASSIS_WALKER
	d.color = Color(0.48, 0.66, 0.58)
	d.abilities.append(Abilities.Gait.new())
	d.add_channel_thruster(Vector2(0, -8), Vector2.RIGHT, 1350.0, ModuleDef.CH_FORWARD, false, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(0, 8), Vector2.RIGHT, 1350.0, ModuleDef.CH_FORWARD, false, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(0, -8), Vector2.LEFT, 1250.0, ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(0, 8), Vector2.LEFT, 1250.0, ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(-20, -6), Vector2.DOWN, 1350.0, ModuleDef.CH_STRAFE, false, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(20, -6), Vector2.DOWN, 1350.0, ModuleDef.CH_STRAFE, false, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(-20, 6), Vector2.UP, 1350.0, ModuleDef.CH_STRAFE, true, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(20, 6), Vector2.UP, 1350.0, ModuleDef.CH_STRAFE, true, Types.Scope.ASSEMBLY)
	d.add_turn_thruster(Vector2(0, -16), Vector2.RIGHT, 1900.0, Types.Side.LEFT)
	d.add_turn_thruster(Vector2(0, -16), Vector2.LEFT, 1900.0, Types.Side.LEFT, true)
	d.add_turn_thruster(Vector2(0, 16), Vector2.RIGHT, 1900.0, Types.Side.RIGHT)
	d.add_turn_thruster(Vector2(0, 16), Vector2.LEFT, 1900.0, Types.Side.RIGHT, true)
	d.steer_gain = 0.18
	return d


## 阶段 54：悬浮甲板的两块地形。
## 地板是"可通行模块"——不生成碰撞形状，车能压上去而不是被挡住；
## 但它仍计入质量与惯性，所以被履带蹬时会缓慢后滑（动量守恒的另一半）。
static func deck_floor(w: float, h: float, navigable := false) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"deck_floor"
	d.polygon = ModuleDef.make_rect(w, h)
	d.mass = 2.5
	d.hp = 600.0
	d.color = Color(0.28, 0.32, 0.40)
	d.no_collision = true
	# 魔毯表面比裸地涩：摩擦是接触双方的属性，不写这一项的话踩在魔毯上
	# 和踩在空地上打滑程度完全一样，平台一转人就飞出去。
	# 900 ≈ 履带抓地（800）：轮式（260）被抬到 900 不容易甩出去，
	# 履带/机甲基本不变——不然它们会被"粘"在甲板上推不动自己。
	d.surface_grip = 900.0
	if navigable:
		# 平台自航：Goto 把"右键点地"的目标点换算成油门与舵量。
		# 目标口默认 none —— 链路没送命令时它是 INF，平台不动；
		# 否则会回落到鼠标，平台莫名其妙追着光标跑。
		var nav := Abilities.Goto.new()
		nav.stop_radius = 40.0
		nav.cruise_throttle = 0.55
		# 平台没有抓地摩擦帮忙收舵，靠 P 项会绕着目标角反复甩过头，必须带 D 项。
		nav.damping = 0.5
		# 平台很轻、推力很足，几百像素就能冲到数百 px/s；不提前几百像素开始减速，
		# 到点根本刹不住，只能整段冲过去再掉头回来。区域给足，来得及反推。
		nav.approach_distance = 320.0
		nav.cruise_speed = 260.0
		d.abilities.append(nav)
		d.add_input_port(&"drive", &"throttle")
		d.add_input_port(&"turn", &"steer")
		d.add_input_port(&"target", &"aim_point", &"point", &"none")
		d.add_output_port(&"cw", &"steer", &"level")
		d.add_output_port(&"ccw", &"steer", &"level")
		d.add_output_port(&"thrust", &"throttle", &"level")
		# 四角 RCS：前后两组平移 + 左右两组差速转向。
		# 推力按平台质量标定——平台带着车跑，力太小推不动，太大会把车甩出去。
		var hw: float = w * 0.5 - 26.0
		var hh: float = h * 0.5 - 26.0
		# 平移组走**全局作用域**：甲板质心被围墙/无线模块顶偏了，喷口按局部点施力
		# 会带出寄生偏航——一推油门平台就自己打转，越推越歪。力一律作用在质心上。
		d.add_channel_thruster(Vector2(0.0, -hh), Vector2.RIGHT, 1400.0, ModuleDef.CH_FORWARD, false, Types.Scope.ASSEMBLY)
		d.add_channel_thruster(Vector2(0.0, hh), Vector2.RIGHT, 1400.0, ModuleDef.CH_FORWARD, false, Types.Scope.ASSEMBLY)
		# 反推：负油门点火。没有它平台到点只能收油滑行——地面摩擦只有 150，
		# 滑几百像素才停，于是"冲过目标 → 掉头 → 再冲过"，在目的地上来回跑。
		d.add_channel_thruster(Vector2(0.0, -hh), Vector2.LEFT, 900.0, ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY)
		d.add_channel_thruster(Vector2(0.0, hh), Vector2.LEFT, 900.0, ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY)
		# 转向：左舷一组推 +X、右舷一组推 -X。**每组两条必须分居上下、
		# 一条正车一条反车**——转向通道上左舷吃 +steer、右舷吃 -steer，
		# 所以同一舷的两条永远是一条正车一条反车同时点火，力偶叠加、净力为零。
		# 两条都设正车（或都设反车）会力矩互相抵消：平台只能直着走，永远转不了向。
		d.add_turn_thruster(Vector2(-hw, -hh), Vector2.RIGHT, 420.0, Types.Side.LEFT)
		d.add_turn_thruster(Vector2(-hw, hh), Vector2.RIGHT, 420.0, Types.Side.LEFT, true)
		d.add_turn_thruster(Vector2(hw, -hh), Vector2.LEFT, 420.0, Types.Side.RIGHT)
		d.add_turn_thruster(Vector2(hw, hh), Vector2.LEFT, 420.0, Types.Side.RIGHT, true)
	return d


## 甲板的围墙：正常模块，照常挡人。围三面、留一面当入口。
static func deck_wall(w: float, h: float) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"deck_wall"
	d.polygon = ModuleDef.make_rect(w, h)
	d.mass = 0.3
	d.hp = 800.0
	d.color = Color(0.48, 0.52, 0.60)
	return d


## 行走式机动用的是另一套按键（WASD 全移动、Q/E 转向），主循环按型号挑输入源。
static func is_walker(index: int) -> bool:
	return index == 6


## 子弹：不是"弹药威力"，而是一小块硬芯 Artifact——质量极小、装甲偏高、血量极低。
## 它就是普通的单模块装配体，只是标记为抛射体：不吃摩擦、有寿命、低速自行解体。
## air = true 时生成对空弹种：除平面外参数完全一致，用来验证"同门炮只换平面"。
static var _bullet_def: ModuleDef = null
static var _bullet_air_def: ModuleDef = null
static var _grenade_def: ModuleDef = null
static var _grenade_direct_def: ModuleDef = null

static func bullet(air := false) -> ModuleDef:
	if air:
		if _bullet_air_def == null:
			_bullet_air_def = _make_bullet(&"bullet_air", true)
		return _bullet_air_def
	if _bullet_def != null:
		return _bullet_def
	_bullet_def = _make_bullet(&"bullet", false)
	return _bullet_def


static func _make_bullet(id: StringName, air: bool) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = id
	d.polygon = ModuleDef.make_rect(8.0, 8.0)
	d.mass = 0.008
	d.armor = 30.0
	d.hp = 0.6
	d.grip_scale = 0.0
	d.ballistic = true
	d.air_plane = air
	d.projectile_lifetime = 1.2
	# 阈值给高一点：蹭到就慢下来的弹没必要留着占场
	d.min_speed = 40.0
	d.color = Color(1.0, 0.72, 0.25) if not air else Color(0.55, 0.92, 1.0)
	return d


## T-001 坦克履带：左右舷各一组主推/反推，差速转向，可原地掉头。
static func tank_tread() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t001_tank"
	d.material = ModuleDef.MAT_FRAME
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 800.0
	d.hp = 80.0
	d.is_core = true
	d.chassis = ModuleDef.CHASSIS_TRACK
	d.color = Color(0.30, 0.58, 0.95)
	_add_four_thrusters(d, PLAYER_THRUST, 15.0)
	# 转向只靠左右舷差速。重车不能把 3000 的专用转向喷口直接挂上来：
	# 那会在 1.29 的有效质量上打出 70+ rad/s，按住 0.3 秒就转 90° 再滑 250°。
	# 用 steer_gain 把差速转向调沉，直线推力保持不变。
	d.steer_gain = 0.3
	# 履带边缘碾压：只有履带模块有，单方面伤害，自身不吃反馈
	d.abilities.append(Abilities.Crush.new(10.0))
	d.add_input_port(&"drive", &"throttle")
	d.add_input_port(&"turn", &"steer")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## T-002 单推进器直飞：推力线穿过质心，能直冲，没有任何转向能力。
static func single_thruster() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t002_single"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 260.0
	d.hp = 80.0
	d.is_core = true
	d.chassis = ModuleDef.CHASSIS_HOVER
	d.color = Color(0.35, 0.72, 0.45)
	d.add_thruster(Vector2.ZERO, Vector2.RIGHT, 900.0, Types.Side.LEFT)
	# 信号口：它是唯一一个"只能前进"的型号——没有转向喷口也没有差速，
	# 所以只声明油门这一路，不虚设一个接了也没人用的转向口。
	d.add_input_port(&"drive", &"throttle")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## T-004 无抓地滑行：抓地力为 0，制动回落到本体的兜底摩擦，惯性极大。
static func slipper() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t004_slip"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 0.0
	# 悬浮没有抓地：兜底摩擦也要置 0，否则会回落到默认 150。
	# 有摩擦权威的"悬浮"会在地面上被拖停、在甲板上拖动平台——两者都不该发生。
	d.fallback_grip = 0.0
	# 平移无摩擦，但保留一档基础自转阻尼：鼠标转向靠 MouseAim 的 D 项收敛，
	# 这一项兜住 AI 转向和"没有 D 项的输出源"（UavDrive 等）。
	d.spin_grip = 80.0
	d.hp = 80.0
	d.is_core = true
	# 无抓地 = 气垫式滑行，矮障碍对它只是地面纹理
	d.chassis = ModuleDef.CHASSIS_HOVER
	d.color = Color(0.62, 0.55, 0.85)
	_add_four_thrusters(d, 520.0, 15.0)
	# 四个喷口是差速布局，转向轴真的有去处，所以油门/转向两路都给。
	d.add_input_port(&"drive", &"throttle")
	d.add_input_port(&"turn", &"steer")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## 鼠标瞄准模块（信号路由用的测试件）：自身不参与物理，只提供信号口。
## 输入 aim_point（默认 player.mouse_world），两个 steer 输出口一正一反，
## 聚合起来就是一根完整转向轴。它只把"瞄准点与车头的夹角"换算成舵量，不碰角速度——
## 转多快由整车物理决定。对接之后把某个输入槽改接到它上面：
## 原来那一路按键立刻失效，改由瞄准点接管。
static func mouse_aim() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"s1_aim"
	d.polygon = ModuleDef.make_rect(44.0, 36.0)
	d.mass = 1.0
	d.grip = 60.0
	d.hp = 22.0
	d.armor = 6.0
	d.color = Color(0.72, 0.55, 0.95)
	var a := Abilities.MouseAim.new()
	# 增益给紧：默认 12° 满舵在跟移动瞄准点时只会输出三四成舵，永远差几度追不上
	a.full_deg = 5.0
	a.deadzone_deg = 1.0
	d.abilities.append(a)
	d.add_input_port(&"aim", &"aim_point", &"point")
	d.add_output_port(&"cw", &"steer", &"level")
	d.add_output_port(&"ccw", &"steer", &"level")
	return d


## 雷达：输入 aim_point（默认鼠标），输出 aim_point（锁定目标 / 透传瞄准点）。
## 输出语义故意和输入同语义，这样"瞄准模块的 aim ← 雷达·aim_point"能在面板里直接接上，
## 不需要跨语义映射器。锁定状态存在能力对象里，跟模块一起走。
static func radar() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"r1_radar"
	d.material = ModuleDef.MAT_ELECTRIC
	d.polygon = ModuleDef.make_rect(40.0, 34.0)
	d.mass = 1.0
	d.grip = 60.0
	d.hp = 20.0
	d.armor = 6.0
	d.color = Color(0.35, 0.85, 0.88)
	d.abilities.append(Abilities.Radar.new())
	d.add_input_port(&"aim", &"aim_point", &"point")
	# 弹速输入：默认不接（none = 读不到就是 INF，雷达回落到自己的默认值 950）
	d.add_input_port(&"muzzle", &"muzzle_speed", &"point", &"none")
	d.add_output_port(&"target", &"aim_point", &"point")
	# 锁定即开火：把武器的 trigger（fire 语义）接到这个口上就是自动炮台
	d.add_output_port(&"locked", &"fire", &"level")
	return d


## 带火控提前量的雷达：同一个模块，只是打开了 lead。
## 输出点变成"子弹飞到时会到哪"，横穿目标才打得中；静止目标结果不变。
static func radar_lead() -> ModuleDef:
	var d := radar()
	d.id = &"r2_radar_lead"
	d.color = Color(0.30, 0.62, 0.95)
	for a in d.abilities:
		if a is Abilities.Radar:
			a.lead = true
	return d



## T-005 RCS：前进组 + 侧移组，无后退喷口（尾部留给对接点）。
## 两组各自成对同开，所以两条平移轴完全解耦，但没有任何原地转向能力。
static func rcs() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t005_rcs"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 500.0
	d.hp = 80.0
	d.is_core = true
	d.chassis = ModuleDef.CHASSIS_HOVER
	d.color = Color(0.25, 0.72, 0.78)
	# 前进组：成对同开，不受左右舷差速影响
	d.add_channel_thruster(Vector2(0, -8), Vector2.RIGHT, 420.0, ModuleDef.CH_FORWARD)
	d.add_channel_thruster(Vector2(0, 8), Vector2.RIGHT, 420.0, ModuleDef.CH_FORWARD)
	# 右移组：推力朝 +Y
	d.add_channel_thruster(Vector2(-20, -6), Vector2.DOWN, 300.0, ModuleDef.CH_STRAFE)
	d.add_channel_thruster(Vector2(20, -6), Vector2.DOWN, 300.0, ModuleDef.CH_STRAFE)
	# 左移组：推力朝 -Y，负输入时启用
	d.add_channel_thruster(Vector2(-20, 6), Vector2.UP, 300.0, ModuleDef.CH_STRAFE, true)
	d.add_channel_thruster(Vector2(20, 6), Vector2.UP, 300.0, ModuleDef.CH_STRAFE, true)
	d.add_input_port(&"drive", &"throttle")
	d.add_input_port(&"move_side", &"strafe")
	# 两组平移轴完全解耦，但没有原地转向：不给转向口，免得面板上留一个死输入。
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## T-006 TVC：单个矢量喷口，挂点在车尾、零偏时推力线穿过质心。
## 转向靠喷口偏转 ±15°，代价是同时产生横向分力（转向必带侧滑）。
static func tvc() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t006_tvc"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 800.0
	d.hp = 80.0
	d.is_core = true
	d.chassis = ModuleDef.CHASSIS_HOVER
	d.color = Color(0.95, 0.62, 0.20)
	d.add_tvc(Vector2(-24, 0), Vector2.RIGHT, 1200.0, 15.0)
	# 转向靠喷口偏转 ±15°，转向轴有去处。
	d.add_input_port(&"drive", &"throttle")
	d.add_input_port(&"turn", &"steer")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## T-007 轮式漂移：驱动逻辑直接复用 TVC（后轮推力沿车头，转向靠偏转），
## 所以推力为 0 时没有力矩，不能原地转向。
## 差别只在多了漂移：速度与滑移角同时突破阈值后甩尾，摩擦与角阻尼减半。
static func wheeled() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t007_wheel"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 700.0
	d.hp = 80.0
	d.is_core = true
	d.chassis = ModuleDef.CHASSIS_WHEEL
	d.color = Color(0.85, 0.42, 0.55)
	d.drift_trigger = 380.0
	d.drift_restable = 300.0
	d.drift_angle_trigger = 15.0
	d.drift_angle_restable = 8.0
	d.max_reverse_speed = 260.0
	# 手刹漂移能力：空格强制甩尾（前提是还没回到稳定状态）
	d.abilities.append(Abilities.Handbrake.new())
	# 前进矢量喷口
	d.add_tvc(Vector2(-24, 0), Vector2.RIGHT, 1400.0, 15.0)
	# 倒车矢量喷口：独立通道，跟随负油门，偏转方向自动反向
	d.add_tvc_rev(Vector2(24, 0), Vector2.LEFT, 1500.0, 15.0)
	# 与 T-006 同一套驱动逻辑，转向轴由喷口偏转消费。
	d.add_input_port(&"drive", &"throttle")
	d.add_input_port(&"turn", &"steer")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## T-008 步行机甲：WASD 全移动（W/S 前后、A/D 侧向平移），Q/E 原地转向。
## 三个特征：
## 1. 平移推力不恒定，走 Gait 的锯齿脉冲（一次蹬地猛推、随后线性回落，再猛推）；
##    相位在松开按键时冻结，再按下从上次的相位继续，不从 0 重来。
## 2. 转向不脉冲，和履带同一套平滑差速，可原地转。
## 3. 抓地拉到很高，几乎没有惯性：松键后靠摩擦立刻停住，不滑行。
static func walker() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t008_walker"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	# 抓地是"没有惯性"的来源；代价是推力必须明显压过抓地才推得动
	d.grip = 3200.0
	d.hp = 80.0
	d.is_core = true
	d.chassis = ModuleDef.CHASSIS_WALKER
	d.color = Color(0.78, 0.80, 0.55)
	# 步态脉冲：只作用于前进/后退与侧移，转向通道不受影响
	d.abilities.append(Abilities.Gait.new())
	# 平移组全部走全局作用域：力作用在装配体质心上。
	# 机甲的腿是"整体发力"，接了重武器导致质心前移时，侧移/进退不该变成甩尾。
	# 转向组保持局部（见下），因为力矩就是它的功能。
	# 额定推力（2026-12-10，燃料系统手感验收）：平移一比一降到 75%，转向再抬 33%。
	# 目的是让"转弯"成为机甲最灵活的一轴，而直线变稳——加装甲后直线明显变肉，
	# 但不至于连转身都费劲。
	d.add_channel_thruster(Vector2(0, -8), Vector2.RIGHT, 1388.0, ModuleDef.CH_FORWARD, false, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(0, 8), Vector2.RIGHT, 1388.0, ModuleDef.CH_FORWARD, false, Types.Scope.ASSEMBLY)
	# 后退组：负油门时启用，推力朝车尾
	d.add_channel_thruster(Vector2(0, -8), Vector2.LEFT, 1275.0, ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(0, 8), Vector2.LEFT, 1275.0, ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY)
	# 右移组（推力朝 +Y）与左移组（推力朝 -Y，负输入启用）
	d.add_channel_thruster(Vector2(-20, -6), Vector2.DOWN, 1388.0, ModuleDef.CH_STRAFE, false, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(20, -6), Vector2.DOWN, 1388.0, ModuleDef.CH_STRAFE, false, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(-20, 6), Vector2.UP, 1388.0, ModuleDef.CH_STRAFE, true, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2(20, 6), Vector2.UP, 1388.0, ModuleDef.CH_STRAFE, true, Types.Scope.ASSEMBLY)
	# 转向组：纯转向通道，只吃转向轴、不吃油门（否则前进也会被转向喷口推，
	# 锯齿脉冲就被恒力稀释掉了）。左右对称，两个方向力矩相同。
	# 力矩 = 力 × 16px 力臂，实际手感由 `angular_authority` 阻尼收住，
	# 所以提高这一档不会让车"原地打转"，只是拧得更快。
	d.add_turn_thruster(Vector2(0, -16), Vector2.RIGHT, 4788.0, Types.Side.LEFT)
	d.add_turn_thruster(Vector2(0, -16), Vector2.LEFT, 4788.0, Types.Side.LEFT, true)
	d.add_turn_thruster(Vector2(0, 16), Vector2.RIGHT, 4788.0, Types.Side.RIGHT)
	d.add_turn_thruster(Vector2(0, 16), Vector2.LEFT, 4788.0, Types.Side.RIGHT, true)
	# 高抓地 + 轻量，1900 的转向喷口全开会瞬间甩头；用增益把转向压慢，
	# 鼠标指过去时是"转过去"而不是"弹过去"，同时保留平移的脉冲手感。
	d.steer_gain = 0.18
	# 信号口：WASD 三路都是持续量；受伤/被摧毁是给外部模块的脉冲输出
	d.add_input_port(&"drive", &"throttle")
	d.add_input_port(&"turn", &"steer")
	d.add_input_port(&"move_side", &"strafe")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


# ---------------------------------------------------------------- 武器与模块

## 弹种：霰弹丸。更轻更软，单颗伤害低，靠数量。
static func shell_pellet() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"shell_pellet"
	d.polygon = ModuleDef.make_rect(5.0, 5.0)
	d.mass = 0.01
	d.armor = 18.0
	d.hp = 0.25
	d.grip_scale = 0.0
	d.pierce_ratio = 2.0
	d.pierce_speed_keep = 0.95
	d.ballistic = true
	d.projectile_lifetime = 1.2
	d.min_speed = 8.0
	d.color = Color(1.0, 0.85, 0.45)
	return d


## 弹种：重炮穿甲弹。重、硬，几乎不跳弹，单发伤害高。
static func shell_heavy() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"shell_heavy"
	d.polygon = ModuleDef.make_rect(9.0, 7.0)
	d.mass = 0.05
	d.armor = 60.0
	d.hp = 1.2
	d.grip_scale = 0.0
	d.ricochet_limit_deg = 20.0
	d.ricochet_speed_keep = 0.95
	d.pierce_ratio = 3.0
	d.pierce_speed_keep = 0.99
	d.ballistic = true
	d.projectile_lifetime = 2.4
	d.min_speed = 8.0
	# 打不穿时会炸开一片伤害性 Nature：伤害不看装甲，范围伤害
	d.explode_radius = 90.0
	d.explode_dps = 500.0
	d.explode_lifetime = 0.1
	d.explode_impulse = 300.0
	d.color = Color(1.0, 0.45, 0.2)
	return d


## 弹种：跳弹弹。擦到面就能弹开，专门打墙角与狭窄空间。
static func shell_bouncer() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"shell_bouncer"
	d.polygon = ModuleDef.make_rect(5.0, 5.0)
	d.mass = 0.015
	d.armor = 40.0
	d.hp = 0.5
	d.grip_scale = 0.0
	d.ricochet_limit_deg = 65.0
	d.ricochet_speed_keep = 0.98
	d.ricochet_damage_scale = 0.4
	d.pierce_ratio = 2.0
	d.pierce_speed_keep = 0.98
	d.ballistic = true
	d.projectile_lifetime = 2.0
	d.min_speed = 8.0
	d.color = Color(0.55, 0.9, 1.0)
	return d


## W-1 机炮：射速快、单发低，硬芯弹走撞击规则。
static func weapon_cannon() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"w1_cannon"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(40.0, 30.0)
	d.mass = 1.2
	d.armor = 12.0
	d.hp = 40.0
	d.color = Color(0.95, 0.75, 0.30)
	var w := Abilities.Weapon.new(bullet(), 0.14, 950.0)
	w.spread_deg = 1.5
	w.muzzle_offset = Vector2(26.0, 0.0)
	d.abilities.append(w)
	d.add_input_port(&"trigger", &"fire")
	# 弹速上报口：给火控读，接上之后提前量就按这把枪的实际初速算
	d.add_output_port(&"muzzle", &"muzzle_speed", &"point")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## 高速机炮：同一门炮，初速 1500。和 950 那门一起摆在地上，用来对比"弹速对命中率的影响"。
## 弹速越接近目标的机动速度，提前量越大、越容易被对方甩开——这是物理，不是火控偏差。
static func weapon_cannon_fast() -> ModuleDef:
	var d := weapon_cannon()
	d.id = &"w1a_cannon_fast"
	d.color = Color(0.95, 0.86, 0.45)
	for a in d.abilities:
		if a is Abilities.Weapon:
			a.bullet_speed = 1500.0
	return d


## EMP 枪（阶段 53-9）：发 emp_bullet 的武器，命中模块加干扰条。
## 没有预设实体伤害（emp_bullet 质量 0.02 / 装甲 30 / 弹速 520 推出的伤害约 1.5/发，可忽略）。
static func emp_gun() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"emp_gun"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(40.0, 30.0)
	d.mass = 1.2
	d.armor = 12.0
	d.hp = 40.0
	d.color = Color(0.55, 0.85, 1.00)
	var w := Abilities.Weapon.new(emp_bullet(), 0.55, 520.0)
	w.spread_deg = 1.5
	w.muzzle_offset = Vector2(26.0, 0.0)
	d.abilities.append(w)
	d.add_input_port(&"trigger", &"fire")
	d.add_output_port(&"muzzle", &"muzzle_speed", &"point")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## 对空机炮（场景 19）：同一门 W-1，多一个对空模式与一份对空弹种。
## 对空是武器能力：同一套冷却、散布与弹速，只在发射瞬间换平面，不是换弹。
static func weapon_cannon_aa() -> ModuleDef:
	var d := weapon_cannon()
	d.id = &"w1_cannon_aa"
	d.color = Color(0.45, 0.88, 0.92)
	for a in d.abilities:
		if a is Abilities.Weapon:
			a.can_aa = true
			a.bullet_def_aa = bullet(true)
	return d


## 弹种：CIWS 拦截弹。快（1200）、短寿命（0.8s ≈ 960px）。
## 质量 0.012：比榴弹（0.03）/穿甲弹（0.05）轻，但已经能在撞上时把动量推回去——
## 之前 0.004 太轻，打在 700 速度的加农炮弹上只掉血、不改轨迹，弹照样飞到脸上。
## 装甲 40：撞上去自己不被啃掉，同时按反比分摊把更多伤害压到对方身上。
static func ciws_bullet(air := false) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"ciws_bullet_air" if air else &"ciws_bullet"
	# 拦截弹的碰撞截面比看起来大：4×4 对 800–1000 px/s 的来袭弹几乎打不中，
	# 而拦截是"以快打快"，本来就不该靠玩家手瞄。6×6 仍然比炮弹小。
	d.polygon = ModuleDef.make_rect(6.0, 6.0)
	d.mass = 0.012
	# 硬芯：能钻穿榴弹壳（armor 10），但撞硬装甲照样没戏——拦截弹只对"软目标"有效
	d.armor = 40.0
	d.hp = 0.3
	d.grip_scale = 0.0
	d.ricochet_limit_deg = 10.0
	d.pierce_ratio = 1.2
	d.pierce_speed_keep = 0.9
	d.ballistic = true
	d.air_plane = air
	d.projectile_lifetime = 0.8
	d.min_speed = 8.0
	d.color = Color(0.55, 0.95, 1.0) if air else Color(0.8, 1.0, 0.95)
	return d


## W-2 近防炮（CIWS）：22 发/秒、TTL 0.55 秒、弹重只有机炮的一半。
## 打静止装甲基本挠不动，专职在半路把抛射榴弹打掉；带对空模式（X 切）。
static func weapon_ciws() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"w2_ciws"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(34.0, 26.0)
	d.mass = 0.5
	d.armor = 10.0
	d.hp = 30.0
	d.color = Color(0.55, 0.95, 0.85)
	var w := Abilities.Weapon.new(ciws_bullet(), 0.045, 1200.0)
	w.spread_deg = 2.0
	w.muzzle_offset = Vector2(22.0, 0.0)
	w.can_aa = true
	w.bullet_def_aa = ciws_bullet(true)
	d.abilities.append(w)
	d.add_input_port(&"trigger", &"fire")
	d.add_output_port(&"muzzle", &"muzzle_speed", &"point")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## 自动拦截塔：近防炮 + "只认榴弹"的火控，合成一个模块。
## 不扫雷达（不看阵营、不看视野），只抓飞行中的 grenade 弹体，转到就开火。
## 自动连发不制造噪声——否则玩家一装上它，每次拦截都等于自己暴露位置。
static func ciws_turret() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"w3_ciws_turret"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(26.0, 26.0)
	# 炮管是纯动画：模块不转、不算命中；子弹从模块中心射出。
	d.barrel_len = 16.0
	d.barrel_width = 5.0
	d.mass = 0.6
	d.armor = 10.0
	d.hp = 28.0
	d.color = Color(0.50, 0.90, 0.80)
	var t := Abilities.TurretAI.new()
	t.projectile_only = true
	t.turret_mount = true
	t.turret_rate_deg = 720.0
	t.bullet_def = ciws_bullet(false)
	t.bullet_def_air = ciws_bullet(true)
	# 拦截弹比来袭弹更快才有拦截窗口：1500 vs 820/1000，闭合速度 2300–2500。
	t.bullet_speed = 1500.0
	t.bullet_faction = Types.Faction.PLAYER
	t.makes_noise = false
	t.fire_interval = 0.05
	# 探测范围要大于拦截弹的射程：先看见、先转头，才有时间打。
	# 之前 420 太短——敌人 900 外就开火，塔要等弹飞到眼前才反应，必然来不及。
	t.scan_radius = 900.0
	t.scan_interval = 0.05
	t.range_max = 900.0
	# 散布不能大：900 外 1.5° 就是 24 像素的横向误差，等于整发打空。
	# 近防靠连发密度补命中率，不靠散布。
	t.spread_deg = 0.5
	t.aim_tolerance_deg = 8.0
	# 只拦朝玩家飞来的、够快的：远离的与落地打滚的残骸一律不管。
	t.min_target_speed = 120.0
	t.turn_kp = 18.0
	t.turn_kd = 4.0
	t.max_alpha = 900.0
	d.abilities.append(t)
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## 半自动炮：低频（0.55 秒）、弹重高、初速 1000。玩家的轴向主武器——
## 一炮一个节奏，打的是"瞄准 + 时机"，把连发压制的活交给近防塔。
## 弹种：半自动炮的穿甲弹。重、硬、初速 1000。
## air 版只换平面（进 AIR 层，打空中单位），弹道参数完全一致——
## 对空/对地是"换一个平面"，不是换一种炮，这一点必须和手持武器一致。
static func shell_semiauto(air := false) -> ModuleDef:
	var b := ModuleDef.new()
	b.id = &"shell_semiauto_air" if air else &"shell_semiauto"
	b.polygon = ModuleDef.make_rect(10.0, 8.0)
	b.mass = 0.03
	b.armor = 70.0
	b.hp = 1.6
	b.grip_scale = 0.0
	b.ricochet_limit_deg = 15.0
	b.ricochet_speed_keep = 0.95
	b.pierce_ratio = 2.5
	b.pierce_speed_keep = 0.98
	b.ballistic = true
	b.air_plane = air
	b.projectile_lifetime = 1.6
	b.min_speed = 8.0
	b.color = Color(0.75, 0.90, 1.00) if air else Color(1.0, 0.80, 0.40)
	return b


## EMP 干扰弹：靠 `emp_charge` 加干扰条。**没有预设伤害值**——
## 它的物理伤害完全由质量 0.02 / 装甲 30 / 弹速 520 经 `ImpactRules.split` 推出，
## 天然就很小，不需要额外写"不打伤害"的特例。弹速压到 520 也是为了看清"贴上去"的过程。
static func emp_bullet() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"emp_round"
	d.polygon = ModuleDef.make_rect(8.0, 6.0)
	d.mass = 0.02
	d.armor = 30.0
	d.hp = 0.6
	d.grip_scale = 0.0
	d.ballistic = true
	d.emp_charge = 0.34
	d.projectile_lifetime = 2.0
	d.min_speed = 8.0
	d.color = Color(0.55, 0.85, 1.00)
	return d


static func weapon_semiauto() -> ModuleDef:
	var b := shell_semiauto(false)

	var d := ModuleDef.new()
	d.id = &"w4_semiauto"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(42.0, 30.0)
	d.mass = 1.6
	d.armor = 14.0
	d.hp = 45.0
	d.color = Color(0.98, 0.82, 0.35)
	var w := Abilities.Weapon.new(b, 0.55, 1000.0)
	w.spread_deg = 0.6
	w.muzzle_offset = Vector2(26.0, 0.0)
	# 主武器自己带对空档：X 只切这一门炮的弹种平面，不影响车尾近防塔
	w.can_aa = true
	w.bullet_def_aa = shell_semiauto(true)
	d.abilities.append(w)
	d.add_input_port(&"trigger", &"fire")
	d.add_output_port(&"muzzle", &"muzzle_speed", &"point")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## W-10 高抛榴弹炮：只有榴弹模式，够不着自动退化为直射。
## 初速决定射程上限（R_max = v0²/g ≈ 528 @ v0=650, g=800）。
## 初速刻意压低：初速越高，弹道越平、越容易越过近墙，"被墙吃掉"的分界就推到射程边缘，
## 玩家在视野里拉多远都能打中，预览也就永远没有区别。压到 650 之后，
## 拉到约 490 以外弹道在近墙处就不到 H_AIR，红线当场停在墙上——这才是这门炮的困境。
static func howitzer() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"w10_howitzer"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(48.0, 36.0)
	# 炮本身要轻：它挂在机甲前部，太重会把整车的转向/惯量拖死（"抬不动"）
	d.mass = 1.0
	d.armor = 14.0
	d.hp = 55.0
	d.color = Color(0.62, 0.48, 0.30)
	var w := Abilities.Howitzer.new(grenade(), 0.9, 650.0)
	w.gravity = Types.GRAVITY
	w.muzzle_offset = Vector2(32.0, 0.0)
	w.bullet_def_direct = grenade_direct()
	d.abilities.append(w)
	d.add_input_port(&"trigger", &"fire")
	d.add_output_port(&"muzzle", &"muzzle_speed", &"point")
	d.add_output_port(&"damaged", &"damaged")
	d.add_output_port(&"destroyed", &"destroyed")
	return d


## 榴弹：带连续高度的抛射体。高度不进 2D 物理，只决定切层、越墙与落地引爆。
## min_speed 必须是 0：高抛时水平速度可以很小，按普通弹的 40 会半路自毁。
static func grenade() -> ModuleDef:
	if _grenade_def != null:
		return _grenade_def
	var d := ModuleDef.new()
	d.id = &"shell_grenade"
	d.polygon = ModuleDef.make_rect(10.0, 10.0)
	d.mass = 0.55
	d.armor = 10.0
	# 血少：半路被对空火力打掉就不引爆，这正是"拦截"的意义
	d.hp = 2.0
	d.grip_scale = 0.0
	d.ballistic = true
	d.grenade = true
	d.gravity = Types.GRAVITY
	# 兜底引信：正常落地远比它早
	d.projectile_lifetime = 6.0
	d.min_speed = 0.0
	# 榴弹不跳弹、不穿透：撞到什么就在那里炸开
	d.ricochet_limit_deg = 0.0
	d.pierce_ratio = 0.0
	d.explode_radius = 130.0
	d.explode_dps = 260.0
	d.explode_lifetime = 0.18
	# 冲击波：榴弹是"把人和箱子从落点掀开"的武器，越贴中心掀得越狠
	d.explode_impulse = 500.0
	d.color = Color(1.0, 0.62, 0.22)
	_grenade_def = d
	return d


## 退化直射用的平射弹：地面平面、没有高度，撞上任何正常墙就炸。
## 和榴弹分开成两个定义，因为"有没有高度"是弹种性质，不是发射瞬间的开关。
static func grenade_direct() -> ModuleDef:
	if _grenade_direct_def != null:
		return _grenade_direct_def
	var d := ModuleDef.new()
	d.id = &"shell_grenade_flat"
	d.polygon = ModuleDef.make_rect(8.0, 8.0)
	d.mass = 0.18
	d.armor = 10.0
	d.hp = 0.8
	d.grip_scale = 0.0
	d.ballistic = true
	d.projectile_lifetime = 1.6
	d.min_speed = 40.0
	d.ricochet_limit_deg = 0.0
	d.pierce_ratio = 0.0
	d.explode_radius = 110.0
	d.explode_dps = 220.0
	d.explode_lifetime = 0.16
	d.explode_impulse = 360.0
	d.color = Color(0.95, 0.78, 0.42)
	_grenade_direct_def = d
	return d


## W-2 霰弹：一次 6 颗、扇形散布，近距离爆发高，远距离看脸。
static func weapon_shotgun() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"w2_shotgun"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(46.0, 34.0)
	d.mass = 1.8
	d.armor = 10.0
	d.hp = 50.0
	d.color = Color(0.98, 0.55, 0.30)
	var w := Abilities.Weapon.new(shell_pellet(), 0.75, 820.0)
	w.pellets = 6
	w.spread_deg = 16.0
	w.muzzle_offset = Vector2(29.0, 0.0)
	d.abilities.append(w)
	return d


## W-3 重炮：慢，但一发就能把装甲不算厚的目标打穿。
static func weapon_heavy() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"w3_heavy"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(44.0, 36.0)
	d.mass = 2.4
	d.armor = 16.0
	d.hp = 60.0
	d.color = Color(0.85, 0.32, 0.22)
	var w := Abilities.Weapon.new(shell_heavy(), 1.2, 1100.0)
	w.spread_deg = 0.4
	w.muzzle_offset = Vector2(29.0, 0.0)
	d.abilities.append(w)
	return d


## W-4 跳弹枪：单发轻，靠跳弹在狭窄空间里绕角度打人。
static func weapon_bouncer() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"w4_bouncer"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(44.0, 32.0)
	d.mass = 1.4
	d.armor = 10.0
	d.hp = 40.0
	d.color = Color(0.45, 0.8, 0.95)
	var w := Abilities.Weapon.new(shell_bouncer(), 0.22, 800.0)
	w.spread_deg = 2.0
	w.muzzle_offset = Vector2(28.0, 0.0)
	d.abilities.append(w)
	return d


## W-5 激光：开火期间维持一条伤害性 Nature，松开开火立刻析构。
## 光束不阻挡、不改摩擦，只作为一层伤害叠在地面上。
## pierce_walls = false：光束被墙截断；true：直接穿过墙，墙后照常吃伤害。
static func weapon_laser(pierce_walls: bool = false) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"w5_laser_pierce" if pierce_walls else &"w5_laser_block"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(44.0, 32.0)
	d.mass = 1.6
	d.armor = 10.0
	d.hp = 45.0
	# 颜色区分两种型号：红=穿墙，紫=被墙挡
	d.color = Color(0.95, 0.32, 0.28) if pierce_walls else Color(0.90, 0.35, 0.95)
	var l := Abilities.Laser.new()
	l.blocked_by_walls = not pierce_walls
	d.abilities.append(l)
	return d


# ---------------------------------------------------------------- 后坐力对照

## 后坐力对照实验：两把枪除弹丸质量外完全一致（同外形、同自质量、同 950 出膛速度）。
## 后坐冲量 = 弹丸质量 × 出膛速度，所以重的那把后座明显、轻的几乎看不出。
static func weapon_recoil_light() -> ModuleDef:
	return _recoil_test_gun(0.02, Color(0.50, 0.82, 0.95), &"w6_recoil_light")


static func weapon_recoil_heavy() -> ModuleDef:
	return _recoil_test_gun(0.40, Color(0.95, 0.45, 0.22), &"w7_recoil_heavy")


static func _recoil_test_gun(bullet_mass: float, color: Color, id: StringName) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = id
	d.polygon = ModuleDef.make_rect(44.0, 32.0)
	d.mass = 1.2
	d.armor = 12.0
	d.hp = 40.0
	d.color = color
	var w := Abilities.Weapon.new(_recoil_test_bullet(bullet_mass), 0.5, 950.0)
	w.spread_deg = 0.0
	w.muzzle_offset = Vector2(26.0, 0.0)
	d.abilities.append(w)
	return d


static func _recoil_test_bullet(bullet_mass: float) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"bullet_recoil_test"
	d.polygon = ModuleDef.make_rect(8.0, 8.0)
	d.mass = bullet_mass
	d.armor = 30.0
	d.hp = 0.6 + bullet_mass * 10.0
	d.grip_scale = 0.0
	d.ballistic = true
	d.projectile_lifetime = 1.2
	d.min_speed = 8.0
	d.color = Color(1.0, 0.72, 0.25)
	return d


# ---------------------------------------------------------------- 多模块靶子

## 旋转靶子：一根很脆的长杆，两端各一个等质量模块（一端核心、一端配重）。
## 自转靶子（哑铃/杠铃形，5 个模块串成一条链）：
##   核心 — 左喷口 — 长杆 — 右喷口 — 配重
## 两个喷口各自是一个独立模块，方向相反（左朝上、右朝下）、同属左侧通道，
## 转向输入同时点火 → 净力为零、力偶不为零 → 整块原地打转，不平移。
## 长杆没有任何功能、血量极低，被打没 → 连接图断开成两段：
## 核心端（核+左喷口）受控、喷口照常工作；配重端（右喷口+配重）没有核心 → 失控，喷口作废。
## 登舰者核心：自己会开过来强焊你，焊上之后开始敲你的核心。
## 没有黑客模块 → 它的反制只有基础档，所以"你手速够快就能反过来制服它"。
static func boarder_core() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"boarder_core"
	d.polygon = ModuleDef.make_rect(34.0, 34.0)
	d.mass = 2.2
	d.grip = 240.0
	d.hp = 30.0
	d.armor = 12.0
	d.is_core = true
	d.color = Color(0.92, 0.44, 0.30)
	d.abilities.append(Abilities.BoardingAI.new())
	return d


## 黑客模块：不推进、不开火，只提供网络反制强度。
## 装在有核装配体上 = "这台车有人会反入侵"，强夺它会被反过来压制。
static func hack_unit() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"hack_unit"
	d.material = ModuleDef.MAT_ELECTRIC
	d.polygon = ModuleDef.make_rect(30.0, 30.0)
	d.mass = 1.0
	d.grip = 60.0
	d.fallback_grip = 0.0
	d.hp = 12.0
	d.armor = 6.0
	d.color = Color(0.55, 0.45, 0.95)
	d.abilities.append(Abilities.Hacker.new())
	return d


## 捕获模块：**强制对接**专用的资格装置（把有核装配体焊上来）。
## 和黑客模块长得像、机制同构，但用途不同：黑客做远程入侵，捕获只能贴身硬接。
static func capture_unit() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"capture_unit"
	d.material = ModuleDef.MAT_ELECTRIC
	d.polygon = ModuleDef.make_rect(30.0, 30.0)
	d.mass = 1.0
	d.grip = 60.0
	d.fallback_grip = 0.0
	d.hp = 12.0
	d.armor = 6.0
	d.color = Color(0.85, 0.55, 0.35)
	d.abilities.append(Abilities.Capture.new())
	return d


## 阶段 29 的"还在挣扎"核心：带着一个往复震荡能力，原地上下摆动。
## 它没有输入口，所以完全不听任何人的油门——这正是"没被制服"的样子：
## 狠焊到你车上之后它会带着整车晃；核心被制服后能力随模块一起停摆。
static func hostile_oscillator() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"hostile_osc"
	d.polygon = ModuleDef.make_rect(34.0, 34.0)
	d.mass = 2.0
	d.grip = 200.0
	d.hp = 30.0
	d.armor = 12.0
	d.is_core = true
	d.color = Color(0.86, 0.36, 0.34)
	var osc := Abilities.Oscillate.new()
	osc.axis = Vector2.UP
	osc.force = 1400.0
	osc.period = 2.2
	d.abilities.append(osc)
	return d


static func spar_core() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"spar_core"
	d.polygon = ModuleDef.make_rect(34.0, 34.0)
	d.mass = 2.0
	d.grip = 200.0
	d.hp = 30.0
	d.armor = 12.0
	d.is_core = true
	d.color = Color(0.35, 0.85, 0.55)
	attach_pose_report(d)
	return d


static func spar_weight() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"spar_weight"
	d.polygon = ModuleDef.make_rect(34.0, 34.0)
	d.mass = 2.0
	d.grip = 200.0
	d.hp = 30.0
	d.armor = 12.0
	d.color = Color(0.60, 0.60, 0.68)
	return d


## 哑铃两端的"喷口砝码"：自己是一个模块，只有一个位于自身中心的侧向喷口。
## 放在中心是为了满推力净力矩为零（单模块校验要求合力线过质心）。
## up = true 朝上推，false 朝下推；两者方向相反才能力偶不为零。
static func spar_jet(up: bool) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"spar_jet_up" if up else &"spar_jet_down"
	d.polygon = ModuleDef.make_rect(26.0, 26.0)
	d.mass = 0.4
	d.grip = 200.0
	d.hp = 20.0
	d.armor = 8.0
	d.color = Color(0.42, 0.62, 0.95) if up else Color(0.95, 0.55, 0.42)
	d.input_group = &"dummy"
	d.add_thruster(Vector2.ZERO, Vector2.UP if up else Vector2.DOWN, 500.0, Types.Side.LEFT)
	return d


## 纯结构长杆：没有任何功能、没有喷口，只负责把两端串起来。
## hp 4 / 残骸 4：一发打空功能血量进残骸，额外伤害不下溢，所以至少两发才能打没。
static func spar_rod() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"spar_rod"
	d.polygon = ModuleDef.make_rect(240.0, 14.0)
	d.mass = 0.5
	d.grip = 120.0
	d.hp = 4.0
	d.hp_wreck = 4.0
	d.armor = 2.0
	d.color = Color(0.88, 0.78, 0.36)
	return d


# ---------------------------------------------------------------- 导弹

## 导弹（挂载态）：无核、无推进、无信号口，只是挂在车上的一块弹药。
## 它不参与弹道判据——挂上去不会让整车变成弹道体。
## 解除挂载时它不会自己飞：主循环会生成一颗飞行态弹体，再把它析构掉。
static func missile() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"m1_missile"
	d.polygon = ModuleDef.make_rect(40.0, 22.0)
	d.mass = 2.4
	d.grip = 60.0
	d.hp = 18.0
	d.armor = 6.0
	d.color = Color(0.95, 0.55, 0.25)
	var m := Abilities.Missile.new()
	m.launched_def = missile_launched()
	d.abilities.append(m)
	# 锁定输入：point 形态，没有默认来源——不接线就发射不了。
	# 面板里手动把它接到雷达的锁定输出上，接上之后"解除挂载"才有目标可追。
	d.add_input_port(&"lock", &"aim_point", &"point", &"none")
	return d


## 导弹（飞行态）：一颗特殊子弹。弹道体、从 0 加速、带制导。
## 伤害仍走 ImpactRules：质量 2.4 撞上去足够打穿轻薄目标，自己也会在同一次撞击里报废。
## 装甲压到 6（比目标低）是为了让它在分摊里多扛，天然做成一发一换。
static func missile_launched() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"m1_missile_fly"
	d.polygon = ModuleDef.make_rect(14.0, 8.0)
	d.mass = 2.4
	d.armor = 6.0
	d.hp = 6.0
	d.grip_scale = 0.0
	d.ballistic = true
	d.projectile_lifetime = 4.0
	d.min_speed = 0.0
	# 不跳弹、不穿墙：撞墙即碎
	d.ricochet_limit_deg = 0.0
	d.pierce_ratio = 0.0
	# 打中就炸一小片：导弹的伤害来自装药，不是靠弹体本身啃
	d.explode_radius = 80.0
	d.explode_dps = 420.0
	d.explode_lifetime = 0.1
	d.explode_impulse = 280.0
	d.color = Color(1.0, 0.55, 0.20)
	d.abilities.append(Abilities.Homing.new())
	return d


# ---------------------------------------------------------------- 无线链路

## 无线模块：**只负责建立逻辑链路（peer）**，不提供任何信号槽。
## 链路一成立，两端就在同一棵逻辑树上，信号直接互接——面板里把某一口的来源
## 指定成对端的输出口即可，不再需要"本端发到 tx、对端从 rx 取回"这层中转。
## `bank_size` 保留但语义已变：>0 只表示"这是一块无线模块"（多处判据在用它），
## 不再对应槽数；参数也留着，兼容既有调用点。
static func wireless(bank_size: int = 1, link_range: float = 620.0) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"wl1_link"
	d.material = ModuleDef.MAT_ELECTRIC
	d.polygon = ModuleDef.make_rect(24.0, 20.0)
	# 质量故意做小：它是装在任意位置的小通信件，质量一大就会把宿主质心拉偏，
	# 让宿主本来对称的推进器出现净力矩（表现为"装了无线模块之后开始自己偏航"）。
	d.mass = 0.15
	d.grip = 0.0
	# 通信件本身没有接地能力：它不该给"全是零抓地模块"的悬浮件兜底摩擦
	d.fallback_grip = 0.0
	d.hp = 16.0
	d.armor = 4.0
	d.color = Color(0.55, 0.85, 0.55)
	d.bank_size = bank_size
	d.wireless_range = link_range
	d.abilities.append(Abilities.Wireless.new())
	return d


## 僚机机身（W1 验收用）：无核、无决策，只负责"收到舵量就转"。
## 前进油门来自自己的脚本（UavDrive），转向来自瞄准模块——两条都是信号，不是键盘。
## 核心不在机身上，所以它必须靠一条有效无线链路才受控；链路一断就立刻失速。
static func wingman_hull() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"wg1_hull"
	d.polygon = ModuleDef.make_rect(44.0, 32.0)
	d.mass = 1.6
	# 抓地给高：它同时是角阻尼的来源。轻车抓地太低会变成"一碰就转不停"，
	# 光靠降转向推力压不住，必须让物理层自己把角速度吃掉。
	d.grip = 3200.0
	d.hp = 28.0
	d.armor = 8.0
	d.color = Color(0.55, 0.72, 0.90)
	# 固定前进：这台僚机不需要油门输入，脚本恒给 0.42，肉眼能看出它在跑。
	# 推力必须压过抓地，否则高抓地会把车"钉"在原地。
	var drive := Abilities.UavDrive.new()
	drive.throttle = 0.42
	d.abilities.append(drive)
	d.add_channel_thruster(Vector2(0.0, -8.0), Vector2.RIGHT, 4000.0, ModuleDef.CH_FORWARD)
	d.add_channel_thruster(Vector2(0.0, 8.0), Vector2.RIGHT, 4000.0, ModuleDef.CH_FORWARD)
	# 转向组：左右对称的纯转向喷口，零油门也能原地转。
	# 推力压到 380：角阻尼在 ω≈2 rad/s 时就与它打平，最高转速约 115°/s；
	# 之前 1500 时能冲到 13 rad/s，轻车会整圈甩过头。
	d.add_turn_thruster(Vector2(0.0, -14.0), Vector2.RIGHT, 380.0, Types.Side.LEFT)
	d.add_turn_thruster(Vector2(0.0, -14.0), Vector2.LEFT, 380.0, Types.Side.LEFT, true)
	d.add_turn_thruster(Vector2(0.0, 14.0), Vector2.RIGHT, 380.0, Types.Side.RIGHT)
	d.add_turn_thruster(Vector2(0.0, 14.0), Vector2.LEFT, 380.0, Types.Side.RIGHT, true)
	# 瞄准：死区放宽到 2.5°、满舵 12°，越过死区只给 5% 舵——轻车不能用玩家那套小死区，
	# 否则每帧的角速度都会直接跨过瞄准点，形成持续震荡。
	var aim := Abilities.MouseAim.new()
	aim.full_deg = 12.0
	aim.deadzone_deg = 2.5
	aim.min_output = 0.05
	d.abilities.append(aim)
	d.add_input_port(&"drive", &"throttle")
	d.add_input_port(&"turn", &"steer")
	d.add_input_port(&"aim", &"aim_point", &"point")
	d.add_output_port(&"cw", &"steer", &"level")
	d.add_output_port(&"ccw", &"steer", &"level")
	d.add_output_port(&"thrust", &"throttle", &"level")
	return d


## 指挥模块（W2）：不参与物理，只把右键点地的世界坐标锁存成一条 point 指令。
## 输出语义复用 aim_point（"去哪儿"本质上就是一个点），过无线槽与 Goto 都不需要新语义。
static func command_module() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"cmd1_command"
	d.polygon = ModuleDef.make_rect(24.0, 20.0)
	d.mass = 0.1
	d.grip = 0.0
	d.hp = 16.0
	d.armor = 4.0
	d.color = Color(0.95, 0.75, 0.35)
	d.abilities.append(Abilities.CommandPoint.new())
	d.add_output_port(&"cmd", &"aim_point", &"point")
	return d


## 僚机机身（W2 验收用）：物理参数与 W1 僚机一致，只把"固定油门 + 鼠标瞄准"
## 换成 Goto——它不再跟着你的鼠标转，而是听"去哪个点"。
## 目标口没有默认来源（&"none"）：链路没送来命令时它就是 INF，车不动；
## 否则默认 aim_point 会回落到鼠标，僚机会莫名其妙追着玩家的光标跑。
static func wingman_nav_hull() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"wg2_nav"
	d.polygon = ModuleDef.make_rect(44.0, 32.0)
	d.mass = 1.6
	d.grip = 3200.0
	d.hp = 28.0
	d.armor = 8.0
	d.color = Color(0.55, 0.82, 0.72)
	var nav := Abilities.Goto.new()
	nav.stop_radius = 40.0
	nav.cruise_throttle = 0.42
	d.abilities.append(nav)
	d.add_channel_thruster(Vector2(0.0, -8.0), Vector2.RIGHT, 4000.0, ModuleDef.CH_FORWARD)
	d.add_channel_thruster(Vector2(0.0, 8.0), Vector2.RIGHT, 4000.0, ModuleDef.CH_FORWARD)
	d.add_turn_thruster(Vector2(0.0, -14.0), Vector2.RIGHT, 380.0, Types.Side.LEFT)
	d.add_turn_thruster(Vector2(0.0, -14.0), Vector2.LEFT, 380.0, Types.Side.LEFT, true)
	d.add_turn_thruster(Vector2(0.0, 14.0), Vector2.RIGHT, 380.0, Types.Side.RIGHT)
	d.add_turn_thruster(Vector2(0.0, 14.0), Vector2.LEFT, 380.0, Types.Side.RIGHT, true)
	d.add_input_port(&"drive", &"throttle")
	d.add_input_port(&"turn", &"steer")
	d.add_input_port(&"target", &"aim_point", &"point", &"none")
	d.add_output_port(&"cw", &"steer", &"level")
	d.add_output_port(&"ccw", &"steer", &"level")
	d.add_output_port(&"thrust", &"throttle", &"level")
	return d


## 位姿回显件（W3）：无核、无动力，只声明两个 point 输入口。
## 它自己不做任何事——收到的坐标由测试场景画成十字与朝向线，用来肉眼确认
## "远处那个的位姿真的过了信号，而不是读刚体引用"。
static func pose_receiver() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"pose_rx"
	d.polygon = ModuleDef.make_rect(28.0, 22.0)
	d.mass = 0.4
	d.grip = 0.0
	d.hp = 20.0
	d.armor = 4.0
	d.color = Color(0.55, 0.85, 0.95)
	d.add_input_port(&"pos", &"pos", &"point", &"none")
	d.add_input_port(&"fwd", &"fwd", &"point", &"none")
	return d


# ---------------------------------------------------------------- 浮动部件

## 浮动件（v0）：无核、无推进器、抓地≈0 的一小块，靠位姿伺服把自己挂在宿主旁边。
## 它自己没有任何机动能力，所以链路一断就只是飘着——
## 驱动它的是"外部控制源"这条无线链路，不是模块内部的喷口。
## bearing/spin/offset 就是它的全部行为参数：相对宿主方位角、距外壳间隙、自身姿态角。
## orbit_rate > 0 时再挂一个环绕策略，让它贴着宿主转（W5）。
static func floater(bearing_deg := -35.0, spin_deg := 0.0, surface_offset := 14.0, orbit_rate := 0.0) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"p1_floater"
	d.polygon = ModuleDef.make_rect(26.0, 20.0)
	d.mass = 0.5
	d.grip = 0.0
	# 摩擦权威为 0：物理解算整段跳过摩擦与低速死区，伺服才能做慢速逼近
	d.fallback_grip = 0.0
	d.hp = 26.0
	d.armor = 4.0
	# 浮游件免疫 EMP：它靠位姿伺服跟主体保持力矩关系，
	# 一旦被干扰掉线，伺服力消失而主体还在动，两边会互相甩
	d.emp_immune = true
	d.color = Color(0.98, 0.78, 0.32)
	var servo := Abilities.PoseServo.new()
	servo.bearing_deg = bearing_deg
	servo.spin_deg = spin_deg
	servo.surface_offset = surface_offset
	# 跟踪带宽：机甲步态的加速度是锯齿状的，默认 60/14 会稳定落后 5px 以上。
	# 实测 220/32/12000 把"边走边环绕"的平均误差从 5.40 压到 3.84px，
	# 坦克原地环绕反而更稳（0.13→0.05px）；继续加力收益递减，先停在这里。
	servo.kp = 220.0
	servo.kd = 32.0
	servo.max_accel = 12000.0
	d.abilities.append(servo)
	if orbit_rate > 0.0:
		var orbit := Abilities.Orbit.new()
		orbit.rate_deg = orbit_rate
		d.abilities.append(orbit)
	# 目标位姿只从信号来：两个 point 口默认不接，必须手动接线
	d.add_input_port(&"pos", &"pos", &"point", &"none")
	d.add_input_port(&"fwd", &"fwd", &"point", &"none")
	return d


# ---------------------------------------------------------------- 实体盾（场景 16）

## 盾牌几何：一块长条，长度 84、厚 9。开态盾心在宿主两侧（局部 y = ±64），
## 闭态沿"盾心 → 前方尖顶"这条斜线滑过去，两块盾的尖端在 (72, 0) 附近重叠 4px。
## 倾角由这条线唯一确定（约 41.6°），所以滑动全程不需要旋转，尖顶形状天然成立。
## 选 41.6° 而不是更缓的 30°：太缓的话屋顶内那门枪打上去总是掠射（跳弹只扣半伤），
## "合盾走火"的惩罚会小到看不出来；41.6° 刚好让走火变成正面命中。
const SHIELD_LEN := 84.0
const SHIELD_APEX := Vector2(72.0, 0.0)
const SHIELD_SIDE_Y := 64.0
const SHIELD_OVERLAP := 4.0


## 实体悬浮盾：独立刚体（不是玩家身上的模块），装甲高于主体、无抓地、无核心。
## side = -1 是上方（屏幕左）那块，+1 是下方那块；两块镜像，倾角相反。
## 它靠 ShieldRail 伺服挂在宿主旁边：开态护侧翼，闭态合拢成尖顶挡住正前。
static func shield(side: float) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"sh1_shield"
	d.polygon = ModuleDef.make_rect(SHIELD_LEN, 9.0)
	d.mass = 1.2
	d.grip = 0.0
	# 无抓地：物理解算整段跳过摩擦与低速死区，伺服才能做慢速保持
	d.fallback_grip = 0.0
	d.hp = 30.0
	# 装甲明显高于主体（主体 20）：正面硬接时盾先扛，软的一方扛大头
	d.armor = 35.0
	# 盾是独立浮动刚体，理由同浮游件：被打瘫会让它跟本体的相对位姿失控
	d.emp_immune = true
	d.color = Color(0.60, 0.80, 1.0)
	var open_c := Vector2(0.0, SHIELD_SIDE_Y * side)
	var u := (SHIELD_APEX - open_c).normalized()
	var rail := Abilities.ShieldRail.new()
	rail.open_offset = open_c
	rail.closed_offset = SHIELD_APEX - u * (SHIELD_LEN * 0.5 - SHIELD_OVERLAP)
	# 盾的长轴就是这条滑移线：倾角固定，滑移只是沿它平移
	rail.tilt_deg = rad_to_deg(u.angle())
	d.abilities.append(rail)
	return d


## 场景 23 的铰接臂：单模块、无核、无推进器，只靠自己身上的 HingeArm 被宿主摆着走。
## 做成细长条（76×12）：摆动时扫过的弧线肉眼可见，撞到东西也一眼能看出是"臂"在撞。
## 装甲/血量都比主体低——它是可动部件，挨打扣的是它自己的血，不转嫁给车体。
static func hinge_arm() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"a1_arm"
	d.polygon = ModuleDef.make_rect(76.0, 12.0)
	d.mass = 0.8
	d.grip = 0.0
	# 无抓地：摩擦与低速死区整段跳过，伺服才能做慢速保持（与盾同一条）
	d.fallback_grip = 0.0
	d.hp = 30.0
	d.armor = 8.0
	d.color = Color(0.92, 0.78, 0.35)
	d.abilities.append(Abilities.HingeArm.new())
	return d


## 场景 16 的测试弹：比机炮重，单发就能看出盾的血量变化。
## 不爆炸——爆炸是范围伤害，会穿进间隙，污染"间隙未闭合主体 0 伤害"的判读。
static func test_slug() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test_slug"
	d.polygon = ModuleDef.make_rect(12.0, 9.0)
	d.mass = 0.02
	d.armor = 40.0
	d.hp = 1.5
	d.grip_scale = 0.0
	d.ricochet_limit_deg = 40.0
	d.ricochet_speed_keep = 0.98
	# 跳弹不扣盾血：斜面跳弹是纯收益，这是设计里"浅角反射不吃伤害"的验收点。
	# 玩家机炮的弹仍保留 0.5，所以"合盾走火"依旧能扣盾血。
	d.ricochet_damage_scale = 0.0
	d.pierce_ratio = 2.0
	d.pierce_speed_keep = 0.97
	d.ballistic = true
	d.projectile_lifetime = 3.0
	d.min_speed = 20.0
	d.color = Color(0.95, 0.35, 0.30)
	return d


# ---------------------------------------------------------------- UAV 杂兵

## UAV 脚本模块：核心兼行为脚本。
## 它不接受任何输入，只在自己的输出口上给油门，所以整机没有 Controller 也能动。
## 核心装在这里是为了"打掉它 = 整台失控"：核心和决策是同一个零件。
static func uav_script() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"uav_script"
	d.polygon = ModuleDef.make_rect(36.0, 30.0)
	d.mass = 1.2
	d.grip = 60.0
	d.hp = 24.0
	d.armor = 8.0
	d.is_core = true
	d.color = Color(0.90, 0.40, 0.38)
	d.abilities.append(Abilities.UavDrive.new())
	d.add_output_port(&"thrust", &"throttle", &"level")
	# 舵量输出：阶段 9 的"接近 → 环绕"靠它。旧的杂兵机身上这个口没接线，
	# 没接线的槽不会自己找源，所以也不会偷偷接管。
	d.add_output_port(&"turn", &"steer", &"level")
	attach_pose_report(d)
	return d


## UAV 机身：一对前进喷口 + 一对纯转向喷口 + 两个输入口。
## 它自己完全不决策——油门/舵量从哪来只由接线决定（这里是脚本模块的 thrust/turn 口）。
## 两组喷口都关于前向轴对称，合力线过质心，不会自发偏航。
static func uav_body() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"uav_body"
	d.polygon = ModuleDef.make_rect(40.0, 32.0)
	d.mass = 1.4
	d.grip = 180.0
	d.hp = 26.0
	d.armor = 8.0
	d.color = Color(0.62, 0.58, 0.64)
	d.add_channel_thruster(Vector2(0.0, -8.0), Vector2.RIGHT, 380.0, ModuleDef.CH_FORWARD)
	d.add_channel_thruster(Vector2(0.0, 8.0), Vector2.RIGHT, 380.0, ModuleDef.CH_FORWARD)
	# 转向组：纯转向喷口，零油门也能原地摆头。推力压到 260：
	# 机身比僚机轻，380 会在环绕时一次甩过头，绕不成圆。
	d.add_turn_thruster(Vector2(0.0, -14.0), Vector2.RIGHT, 260.0, Types.Side.LEFT)
	d.add_turn_thruster(Vector2(0.0, -14.0), Vector2.LEFT, 260.0, Types.Side.LEFT, true)
	d.add_turn_thruster(Vector2(0.0, 14.0), Vector2.RIGHT, 260.0, Types.Side.RIGHT)
	d.add_turn_thruster(Vector2(0.0, 14.0), Vector2.LEFT, 260.0, Types.Side.RIGHT, true)
	d.add_input_port(&"move_fwd", &"throttle")
	d.add_input_port(&"turn", &"steer")
	return d


## 圆周巡逻型 UAV 脚本：固定油门 + 固定舵量。
## 它仍然只是"给两个数"，怎么变成圆周是物理层的事——前进喷口 + 一对纯转向喷口
## 复合起来，半径 = 速度 ÷ 角速度，由推力和抓地决定，不是写死的坐标轨迹。
## 上下往返靶：单个核心模块自带上下两路推力，靠脚本方波来回跑。
## 质量刻意做重、推力同步放大：子弹撞上去几乎改不动它的轨迹，
## 撞击伤害也摊得极小，可以长时间盯着弹着点看而不会把靶打跑。
static func uav_shuttle() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"uav_shuttle"
	d.polygon = ModuleDef.make_rect(44.0, 44.0)
	d.mass = 4.0
	d.armor = 4000.0
	d.hp = 400.0
	d.grip = 200.0
	d.is_core = true
	d.color = Color(0.95, 0.72, 0.35)
	var a := Abilities.UavDrive.new()
	a.throttle = 1.0
	a.oscillate = true
	a.period = 4.0
	a.port = &"lift"
	d.abilities.append(a)
	# 两路推力都作用在质心：只平移、不产生任何寄生力矩，靶子始终保持同一朝向
	d.add_channel_thruster(Vector2.ZERO, Vector2.UP, 1000.0, ModuleDef.CH_FORWARD, false, Types.Scope.ASSEMBLY)
	d.add_channel_thruster(Vector2.ZERO, Vector2.DOWN, 1000.0, ModuleDef.CH_FORWARD, true, Types.Scope.ASSEMBLY)
	d.add_input_port(&"lift", &"throttle")
	d.add_output_port(&"lift", &"throttle", &"level")
	attach_pose_report(d)
	return d


# ---------------------------------------------------------------- 敌方炮台

## 敌方悬浮炮台：单模块 + 核心（打掉即整台失效），没有推进器，只原地转向并开火。
## 武器原本走 input_frame.fire，无人驾驶的炮台永远按不了扳机，
## 所以它用 TurretAI 直接发弹；子弹派系固定 HOSTILE。
static func enemy_turret() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"enemy_turret"
	d.material = ModuleDef.MAT_WEAPON
	d.polygon = ModuleDef.make_rect(40.0, 40.0)
	d.mass = 2.5
	# 悬浮：无抓地，被弹丸推动了会飘一点，伺服/角阻尼由 TurretAI 自己管
	d.grip = 0.0
	d.fallback_grip = 0.0
	d.hp = 45.0
	d.armor = 20.0
	d.is_core = true
	d.color = Color(0.85, 0.32, 0.26)
	var ai := Abilities.TurretAI.new()
	ai.bullet_def = bullet()
	ai.bullet_speed = 800.0
	d.abilities.append(ai)
	return d


## 哨戒炮台：和 enemy_turret 同壳，但探测走哨戒雷达（距离 + 视线 + 枪声）。
## 看不见目标时既不会转向也不会开火，所以"绕开视线"就能过。
static func enemy_sentry() -> ModuleDef:
	var d := enemy_turret()
	d.id = &"enemy_sentry"
	d.color = Color(0.95, 0.55, 0.18)
	var ai := Abilities.TurretAI.new()
	ai.bullet_def = bullet()
	ai.bullet_speed = 800.0
	ai.use_radar = true
	ai.scan_radius = 330.0
	ai.scan_interval = 0.35
	ai.noise_window = 2.0
	ai.fire_interval = 1.0
	d.abilities.clear()
	d.abilities.append(ai)
	return d


## 扇形哨戒炮台：±60° 视野，没目标时缓慢巡逻转向。
## 从背面接近不会被看见；但开一枪仍然全向暴露（枪声不看朝向）。
static func enemy_watcher() -> ModuleDef:
	var d := enemy_sentry()
	d.id = &"enemy_watcher"
	d.color = Color(0.72, 0.45, 0.95)
	var ai := Abilities.TurretAI.new()
	ai.bullet_def = bullet()
	ai.bullet_speed = 800.0
	ai.use_radar = true
	ai.scan_radius = 360.0
	ai.scan_interval = 0.3
	ai.scan_half_angle_deg = 60.0
	ai.patrol_speed_deg = 12.0
	ai.noise_window = 2.0
	ai.fire_interval = 1.0
	d.abilities.clear()
	d.abilities.append(ai)
	return d


# ---------------------------------------------------------------- 射击平面（场景 19）

## 空中靶机：悬停的空中单位。AIR 层、无推进、无抓地，只有血量与装甲。
## 它和地面单位、墙、地面弹体都不结算碰撞——对地弹会从它下方直接穿过；
## 只有对空模式的弹才能打到它。反过来它也不会被墙挡住（设计上明确接受的取舍）。
static func air_drone() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"air_drone"
	d.polygon = ModuleDef.make_rect(46.0, 34.0)
	d.mass = 2.0
	d.grip = 0.0
	# 无抓地：没有摩擦权威，悬停时不会自己飘，也不会被低速死区写零干扰
	d.fallback_grip = 0.0
	d.hp = 30.0
	d.armor = 8.0
	d.is_core = true
	d.air_plane = true
	d.color = Color(0.48, 0.82, 0.98)
	return d


# ---------------------------------------------------------------- 结构模块

## M-1 撞角：极高装甲，专门用来高速撞人（撞击时自己只分摊极小一份）。
static func ram_head() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"m1_ram"
	d.polygon = ModuleDef.make_rect(34.0, 26.0)
	d.mass = 2.4
	d.armor = 100.0
	d.hp = 80.0
	d.color = Color(0.55, 0.58, 0.64)
	return d


## M-2 反应装甲：装甲厚、血量高的纯配重块，拿来挡子弹。
static func armor_plate() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"m2_plate"
	d.polygon = ModuleDef.make_rect(40.0, 40.0)
	d.mass = 1.5
	d.armor = 80.0
	d.hp = 50.0
	d.color = Color(0.48, 0.52, 0.58)
	return d


## ---------------------------------------------------------------- 载具外形套件
##
## 目的：**不用贴图**，只靠模块形状与摆位拼出一台像载具的车。
## 规则只有一条：模块之间必须贴边（≤1px），留缝就会散成几棵树。
## 尺寸全部围绕 = 车体（68×32）对齐：
##   侧裙 62×12，挂在车体两侧 y = ±22；
##   首上 10×26 的梯形，挂在车头 x = 39；
##   主炮是从车体里伸出去的炮闩 + 炮管，炮口在 x = 34。

## 玩家侧的**性能随损**曲线（分阶，见 ModuleDef.perf_scale_at）。
## 刻意做温和：半血只掉 10%，四分之一血掉 25%——被打残是"手感变沉"，不是"动不了"。
## 敌方用的是更陡的一档（modules.json 里 hull_track/turret_base，以及 dock_demo 的炮台），
## 所以同一场战斗里，"谁先被打残谁先废"的斜率是明显偏玩家的。
static func player_perf_curve() -> Array:
	return [
		{"hp": 1.0, "scale": 1.0},
		{"hp": 0.5, "scale": 0.9},
		{"hp": 0.25, "scale": 0.75},
	]


## 给玩家自己的模块打开性能随损。敌人的同类模块走 JSON / 关卡侧，不经过这里。
static func _player_perf(d: ModuleDef) -> ModuleDef:
	d.performance_scaling = true
	d.performance_curve = player_perf_curve()
	return d


## 概念示例关的底盘：物理参数照抄履带底盘（推力、抓地、差速转向一个不改），
## 只把矩形换成车体多边形——车头收窄、车尾平直，一眼能分出前后。
static func demo_hull() -> ModuleDef:
	var d := tank_tread()
	d.id = &"demo_hull"
	d.polygon = PackedVector2Array([
		Vector2(-34.0, -16.0), Vector2(24.0, -16.0), Vector2(34.0, -8.0),
		Vector2(34.0, 8.0), Vector2(24.0, 16.0), Vector2(-34.0, 16.0),
	])
	d.material = ModuleDef.MAT_ARMOR
	d.color = Color(0.33, 0.52, 0.74)
	# 鼠标瞄准能力装在核心上（与 `model_def` 同一套）。是否接管转向由**接线**决定：
	# 信号面板里把 `turn` 的来源接成"核心自己的 steer"= 鼠标驾驶；
	# 取消这根接线 = 回到键盘 A/D。两条同时只允许一条生效（覆盖源会整路替换，不求和）。
	_attach_mouse_aim(d)
	# 动力 +33%：四个喷口（主推 + 反推）一起放大，前后与差速旋转同步变强。
	# 放在最后动手，是为了让 `tank_tread()` 保持原样——敌方 MBT 复用的是那份定义。
	for t in d.thrusters:
		t.max_force *= PLAYER_POWER_SCALE
	return _player_perf(d)


## 侧裙装甲：两头收尖的长条，贴在车体两侧。
## 用六边形而不是矩形，是为了让轮廓有前后方向的"速度感"——平头矩形看起来像砖。
static func demo_skirt() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"demo_skirt"
	d.polygon = PackedVector2Array([
		Vector2(-29.0, 0.0), Vector2(-24.0, -4.5), Vector2(24.0, -4.5),
		Vector2(29.0, 0.0), Vector2(24.0, 4.5), Vector2(-24.0, 4.5),
	])
	d.mass = 1.0
	d.armor = 70.0
	d.hp = 45.0
	d.color = Color(0.42, 0.46, 0.53)
	return d


## 首上装甲：斜板。前缘比后缘窄，俯视图里一眼能看出"这是正面"。
static func demo_glacis() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"demo_glacis"
	d.polygon = PackedVector2Array([
		Vector2(-6.0, -14.0), Vector2(4.0, -8.0), Vector2(4.0, 8.0), Vector2(-6.0, 14.0),
	])
	d.mass = 0.9
	d.armor = 90.0
	d.hp = 40.0
	d.color = Color(0.52, 0.56, 0.62)
	return d


## 主炮：炮闩宽、炮管细长。
## **多边形必须是凸的**——引擎把它直接塞进 `ConvexPolygonShape2D`，
## 凹形状会报警告并且碰撞是错的。所以"炮管"用一段长斜面收窄，不做缺口。
## `muzzle_offset` 必须跟着炮管尖走，否则子弹会从炮管中段蹦出来。
static func demo_cannon() -> ModuleDef:
	var d := weapon_semiauto()
	d.id = &"demo_cannon"
	d.polygon = PackedVector2Array([
		Vector2(-20.0, -8.0), Vector2(0.0, -8.0), Vector2(30.0, -2.5),
		Vector2(30.0, 2.5), Vector2(0.0, 8.0), Vector2(-20.0, 8.0),
	])
	for ab in d.abilities:
		if ab is Abilities.Weapon:
			ab.muzzle_offset = Vector2(40.0, 0.0)
	return _player_perf(d)


## 燃料箱（DESIGN §17）：没有任何能力的结构件，唯一的职责是**存量燃料**。
## 容量写"满推续航秒数"：油箱不是推进器，不该知道载具装了几台引擎，
## 用秒作口径后，换更大功率的推进器不需要重算任何能量换算。
## 它是普通模块：有血、有甲、可被打爆——打掉油箱就是让整车断油，这是设计想要的战术目标。
static func fuel_tank(seconds := 90.0) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"m4_fuel"
	d.material = ModuleDef.MAT_ENGINE
	d.polygon = ModuleDef.make_rect(36.0, 30.0)
	d.mass = 1.6
	d.armor = 18.0
	d.hp = 40.0
	d.color = Color(0.92, 0.74, 0.28)
	d.fuel_seconds = seconds
	return d


## M-3 配重：小体积大质量，用来把质心拉回推力线上。
static func ballast() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"m3_ballast"
	d.material = ModuleDef.MAT_FRAME
	d.polygon = ModuleDef.make_rect(22.0, 22.0)
	d.mass = 3.0
	d.armor = 50.0
	d.hp = 60.0
	d.color = Color(0.38, 0.40, 0.45)
	return d


## M-4 履带垫：把整车抓地往上拉，制动和转向都更硬。
static func grip_pad() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"m4_grip"
	d.material = ModuleDef.MAT_FRAME
	d.polygon = ModuleDef.make_rect(44.0, 40.0)
	d.mass = 0.9
	d.grip = 1400.0
	d.grip_scale = 1.35
	d.armor = 20.0
	d.hp = 30.0
	d.color = Color(0.35, 0.65, 0.42)
	return d


## M-5 推进吊舱：成对同开的前进喷口，给整车加推力但不带转向。
static func thruster_pod() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"m5_pod"
	d.material = ModuleDef.MAT_ENGINE
	d.polygon = ModuleDef.make_rect(40.0, 40.0)
	d.mass = 1.2
	d.armor = 15.0
	d.hp = 40.0
	d.color = Color(0.35, 0.52, 0.78)
	d.add_channel_thruster(Vector2(0.0, -10.0), Vector2.RIGHT, 800.0, ModuleDef.CH_FORWARD)
	d.add_channel_thruster(Vector2(0.0, 10.0), Vector2.RIGHT, 800.0, ModuleDef.CH_FORWARD)
	return d


## 测试用散件：无动力，但可被推动（符合 Artifact"可以被移动"的判据）。
## 带核心的可作为对接目标并独立存活；不带核心的用来验证"无核侧析构"。
static func debris(with_core: bool) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"debris_core" if with_core else &"debris_nocore"
	d.polygon = ModuleDef.make_rect(40.0, 40.0)
	d.mass = 1.0
	d.grip = 120.0
	d.hp = 20.0
	d.is_core = with_core
	d.color = Color(0.42, 0.72, 0.52) if with_core else Color(0.55, 0.55, 0.60)
	# 两块散件装甲差很多，用来直观验证"打不同模块伤害不同"
	d.armor = 15.0 if with_core else 2.0
	# 带核心的散件是助推器（R），灰色的是悬浮模块（T 切换低摩擦）
	if with_core:
		d.abilities.append(Abilities.Boost.new())
	else:
		d.abilities.append(Abilities.Hover.new())
	return d


## 敌人：牛头人（单模块，逃跑 AI）。
static func minotaur() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"minotaur"
	d.material = ModuleDef.MAT_FRAME
	d.polygon = ModuleDef.make_rect(60.0, 60.0)
	d.mass = 1.2
	d.grip = 180.0
	d.hp = 12.0
	d.is_core = true
	d.color = Color(0.75, 0.28, 0.24)
	d.sprite_path = "res://tank.png"
	d.input_group = &"ai"
	d.armor = 5.0
	_add_four_thrusters(d, MINOTAUR_THRUST, 12.0)
	attach_pose_report(d)
	return d


static func _add_four_thrusters(d: ModuleDef, force: float, half_h: float) -> void:
	d.add_thruster(Vector2(0, -half_h), Vector2.RIGHT, force, Types.Side.LEFT)
	d.add_thruster(Vector2(0, half_h), Vector2.RIGHT, force, Types.Side.RIGHT)
	# 反向推力 0.8 倍：倒车比前进弱，这是设计。差速转向的净余推力是它的自然结果
	# （无摩擦底盘会因此朝车头方向加速），属于机制而非缺陷，不要抹平。
	d.add_thruster(Vector2(0, -half_h), Vector2.LEFT, force * 0.8, Types.Side.LEFT, true)
	d.add_thruster(Vector2(0, half_h), Vector2.LEFT, force * 0.8, Types.Side.RIGHT, true)
