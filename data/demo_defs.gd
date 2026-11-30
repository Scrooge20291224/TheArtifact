class_name DemoDefs
extends RefCounted

## 重制版 demo 的载具型号库。
## 约束：单模块 Artifact 的推进器布局必须关于前向轴（y = 0）成镜像，
## 满油门直行的合力作用线必然穿过质心，不允许自发偏航。
## 不对称型号要等多模块烘焙（配重）可用之后再做。

const MODEL_NAMES := [
	"T-001 坦克履带",
	"T-002 单推进器直飞",
	"T-004 无抓地滑行",
	"T-005 RCS 横移",
	"T-006 TVC 矢量",
	"T-007 轮式漂移",
]

const PLAYER_THRUST := 620.0
const MINOTAUR_THRUST := 260.0


static func model_count() -> int:
	return MODEL_NAMES.size()


static func model_name(index: int) -> String:
	if index < 0 or index >= MODEL_NAMES.size():
		return "未知型号"
	return MODEL_NAMES[index]


static func model_def(index: int) -> ModuleDef:
	match index:
		1:
			return single_thruster()
		2:
			return slipper()
		3:
			return rcs()
		4:
			return tvc()
		5:
			return wheeled()
		_:
			return tank_tread()


## 子弹：不是"弹药威力"，而是一小块硬芯 Artifact——质量极小、装甲偏高、血量极低。
## 命中时按撞击规则与目标分摊总伤害，自己承担的那一份通常直接把它打爆，因此是一次性的。
static var _bullet_def: ModuleDef = null

static func bullet() -> ModuleDef:
	if _bullet_def != null:
		return _bullet_def
	var d := ModuleDef.new()
	d.id = &"bullet"
	d.polygon = ModuleDef.make_rect(8.0, 8.0)
	d.mass = 0.02
	d.armor = 30.0
	d.hp = 0.6
	d.grip_scale = 0.0
	d.color = Color(1.0, 0.72, 0.25)
	_bullet_def = d
	return d


## T-001 坦克履带：左右舷各一组主推/反推，差速转向，可原地掉头。
static func tank_tread() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t001_tank"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 800.0
	d.hp = 80.0
	d.is_core = true
	d.color = Color(0.30, 0.58, 0.95)
	_add_four_thrusters(d, PLAYER_THRUST, 15.0)
	# 履带边缘碾压：只有履带模块有，单方面伤害，自身不吃反馈
	d.abilities.append(Abilities.Crush.new(10.0))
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
	d.color = Color(0.35, 0.72, 0.45)
	d.add_thruster(Vector2.ZERO, Vector2.RIGHT, 900.0, Types.Side.LEFT)
	return d


## T-004 无抓地滑行：抓地力为 0，制动回落到本体的兜底摩擦，惯性极大。
static func slipper() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"t004_slip"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 0.0
	d.hp = 80.0
	d.is_core = true
	d.color = Color(0.62, 0.55, 0.85)
	_add_four_thrusters(d, 520.0, 15.0)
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
	d.color = Color(0.95, 0.62, 0.20)
	d.add_tvc(Vector2(-24, 0), Vector2.RIGHT, 1200.0, 15.0)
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
	return d


static func _add_four_thrusters(d: ModuleDef, force: float, half_h: float) -> void:
	d.add_thruster(Vector2(0, -half_h), Vector2.RIGHT, force, Types.Side.LEFT)
	d.add_thruster(Vector2(0, half_h), Vector2.RIGHT, force, Types.Side.RIGHT)
	d.add_thruster(Vector2(0, -half_h), Vector2.LEFT, force * 0.8, Types.Side.LEFT, true)
	d.add_thruster(Vector2(0, half_h), Vector2.LEFT, force * 0.8, Types.Side.RIGHT, true)
