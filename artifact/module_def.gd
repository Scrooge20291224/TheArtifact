class_name ModuleDef
extends RefCounted

## 模块定义（数据层）。只描述"是什么"，不持有任何运行时状态。

## 控制通道：决定"这个喷口跟随哪一路输入"以及"和谁同时开启"。
## - TANK：差速型，跟随本舷油门（左右舷差动产生力矩）
## - FORWARD：线性型，跟随前进轴原值（不受差速影响，成对同开）
## - STRAFE：侧移型，跟随横移轴，符号决定方向
## - TVC：矢量喷口，前进轴给推力大小，转向轴给偏转角
## - TURN：纯转向喷口，只跟随转向轴（左右舷反号），**不受油门影响**
const CH_TANK := &"tank"
const CH_FORWARD := &"fwd"
const CH_STRAFE := &"strafe"
const CH_TVC := &"tvc"
const CH_TURN := &"turn"
## 倒车矢量喷口：独立通道，跟随负油门，偏转符号与前进喷口相反
const CH_TVC_REV := &"tvc_rev"

class ThrusterSpec:
	## direction 是**实际推力朝向**（不是喷气方向）。
	## reverse 只表示"负输入时启用"，不翻转推力方向；要反向推就另写一个朝反向的喷口。
	var offset := Vector2.ZERO
	var direction := Vector2.RIGHT
	var max_force := 0.0
	var side := Types.Side.LEFT
	var reverse := false
	var channel: StringName = CH_TANK
	var gimbal_deg := 0.0

	func _init(
		p_offset: Vector2,
		p_direction: Vector2,
		p_force: float,
		p_side: int,
		p_reverse := false,
		p_channel: StringName = CH_TANK,
		p_gimbal := 0.0
	) -> void:
		offset = p_offset
		direction = p_direction.normalized()
		max_force = p_force
		side = p_side
		reverse = p_reverse
		channel = p_channel
		gimbal_deg = p_gimbal

var id: StringName = &""
var polygon := PackedVector2Array()
var mass := 1.0
var grip := 0.0
var hp := 10.0
## 残骸耐久：功能血量归零后还有第二段血量，归零才彻底消失。
## 0 表示按自动值（2× 功能血量）；显著大于 hp 是为了"打瘫容易、彻底消灭难"。
var hp_wreck := 0.0
var is_core := false
var color := Color(0.62, 0.62, 0.68)
var sprite_path := ""
var thrusters: Array[ThrusterSpec] = []

## 漂移：> 0 时启用。进入需**同时**满足"速度够快"与"推力方向与速度方向夹角够大"；
## 退出需同时满足"速度够低"与"夹角够小"。两组阈值各自迟滞（trigger > restable）。
var drift_trigger := 0.0
var drift_restable := 0.0
var drift_angle_trigger := 25.0
var drift_angle_restable := 12.0
## 装甲值（硬度），与血量是两回事：它只削减每次命中的穿透威力，不参与存亡判定。
## 烘焙后每个模块仍保留自己的多边形，命中哪个形状就查哪个模块的装甲，
## 所以同一辆车不同部位抗性不同。
var armor := 0.0
## 抓地力乘数（物理属性，不是 ability）。多个模块连乘，烘焙时直接聚合。
## 物理量（质量、摩擦、惯量）一律走定义字段，不注册为 ability。
var grip_scale := 1.0
## 模块能力列表（ModuleAbility 子类实例）。一个模块可以有多个能力，例如
## 轮式底盘同时带"推进器"和"手刹漂移"。烘焙时被装配体统一收集。
var abilities: Array = []
## 推进器能力的缓存实例：推进器也走 ability 通道，同一个定义共享一个实例。
var _thruster_ability = null
## 输入组标识，空字符串 = 不接入任何输入源（野外散件的初始状态）。
## 注意：这只决定"接不接输入"，不决定"读哪些键"。
## 每个模块读哪些输入轴由推进器（或武器）的 channel 决定，全部写死在本定义里，
## 模块初始化时就定好；未来才开放给玩家自定义键位。
var input_group := &""
## 倒车速度上限：> 0 时生效。倒车推力可以比前进大，但速度不允许超过这个值。
var max_reverse_speed := 0.0
## 视觉朝向偏移（度）。统一约定：贴图的"上方"就是前进方向（+X），
## 因此默认 +90° 把贴图的 -Y 转到 +X。贴图本身已朝 +X 时才需要改回 0。
var visual_rotation_deg := 90.0

## 弹种参数（只有作为子弹的定义才用得到）。跳弹手感由弹种决定：
## 高速穿甲弹几乎不跳，跳弹枪可以擦着墙反弹。
var ricochet_limit_deg := 40.0
var ricochet_speed_keep := 0.98
var ricochet_damage_scale := 0.5
## 穿透：子弹装甲 ≥ 目标装甲 × pierce_ratio 时贯穿过去，继续飞
var pierce_ratio := 2.5
## 穿透后的速度保留：损失要小，保证穿出去还有威力
var pierce_speed_keep := 0.97

## 抛射体：靠初速飞行的 Artifact（子弹、炮弹）。不受抓地摩擦与低速死区影响。
var ballistic := false
## 抛射体寿命（秒），0 表示不限
var projectile_lifetime := 0.0
## 抛射体速度低于它自行解体，0 表示不限
var min_speed := 0.0
## 爆炸：抛射体正面命中时生成一片寿命极短的伤害性 Nature；0 表示不爆炸
var explode_radius := 0.0
var explode_dps := 0.0
var explode_lifetime := 0.1


static func make_rect(w: float, h: float) -> PackedVector2Array:
	var hw := w * 0.5
	var hh := h * 0.5
	return PackedVector2Array([
		Vector2(-hw, -hh),
		Vector2(hw, -hh),
		Vector2(hw, hh),
		Vector2(-hw, hh),
	])


## 差速型喷口（左右舷差动转向）。
func add_thruster(
	offset: Vector2,
	direction: Vector2,
	force: float,
	side: int,
	reverse := false
) -> ModuleDef:
	thrusters.append(ThrusterSpec.new(offset, direction, force, side, reverse))
	return self


## 线性喷口：跟随指定通道，不受左右舷差速影响（RCS 前进组 / 侧移组）。
func add_channel_thruster(
	offset: Vector2,
	direction: Vector2,
	force: float,
	channel: StringName,
	reverse := false
) -> ModuleDef:
	thrusters.append(
		ThrusterSpec.new(offset, direction, force, Types.Side.LEFT, reverse, channel)
	)
	return self


## 矢量喷口：前进轴给推力，转向轴给喷口偏转（±gimbal_deg）。
func add_tvc(
	offset: Vector2,
	direction: Vector2,
	force: float,
	gimbal_deg: float
) -> ModuleDef:
	thrusters.append(
		ThrusterSpec.new(offset, direction, force, Types.Side.LEFT, false, CH_TVC, gimbal_deg)
	)
	return self


## 倒车矢量喷口：跟随负油门，偏转方向自动与前向喷口相反（阿克曼反向）。
func add_tvc_rev(
	offset: Vector2,
	direction: Vector2,
	force: float,
	gimbal_deg: float
) -> ModuleDef:
	thrusters.append(
		ThrusterSpec.new(offset, direction, force, Types.Side.LEFT, false, CH_TVC_REV, gimbal_deg)
	)
	return self


## 纯转向喷口：只跟随转向轴，左舷吃 steer、右舷吃 -steer，油门不影响它。
## 步行机甲用这条通道，这样"前进脉冲"与"平滑转向"可以彻底分开。
func add_turn_thruster(
	offset: Vector2,
	direction: Vector2,
	force: float,
	side: int,
	reverse := false
) -> ModuleDef:
	thrusters.append(ThrusterSpec.new(offset, direction, force, side, reverse, CH_TURN))
	return self


## 布局合法性：**按控制通道分组**，每组满推力时净力矩必须为 0。
## 只校验物理判据（合力线过质心），不校验几何镜像——
## 镜像只是充分条件，会误杀"力臂不等但力矩配平"这种合法设计。
## TVC 只校验零偏；偏转产生的力矩是功能，不在此拦。
## TURN 是纯转向通道，净力矩就是它的功能，整组跳过校验。
func layout_error() -> String:
	const EPS := 0.01
	var com := AssemblyBody.polygon_centroid(polygon)
	var torques := {}
	for t in thrusters:
		if t.channel == CH_TURN:
			continue
		# direction 就是实际推力朝向，reverse 只是"负输入时启用"的开关
		var tau: float = (t.offset - com).cross(t.direction * t.max_force)
		var key := "%s/%s" % [t.channel, "rev" if t.reverse else "fwd"]
		torques[key] = torques.get(key, 0.0) + tau
	for key in torques:
		if absf(torques[key]) > EPS:
			return "控制组 %s 满推力净力矩 %.2f ≠ 0，合力线不过质心" % [key, torques[key]]
	return ""
