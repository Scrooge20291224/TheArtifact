class_name ModuleDef
extends RefCounted

## 材质表（密度 / 基色 / 贴图）在 `content/data/artifact_materials.json`。
## 用 preload 而不是 class_name：headless 跑起来时新文件还不在全局类缓存里。
const ArtifactMaterialsScript = preload("res://content/prefabs/artifact_materials.gd")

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
	## 受力点落在哪一层。LOCAL = 本模块的 offset；ASSEMBLY = 装配体质心（不产生寄生力矩）。
	## 默认 LOCAL：尾部发力就该产生力矩，那是功能。
	var scope := Types.Scope.LOCAL

	func _init(
		p_offset: Vector2 = Vector2.ZERO,
		p_direction: Vector2 = Vector2.RIGHT,
		p_force := 0.0,
		p_side := Types.Side.LEFT,
		p_reverse := false,
		p_channel: StringName = CH_TANK,
		p_gimbal := 0.0,
		p_scope := Types.Scope.LOCAL
	) -> void:
		offset = p_offset
		direction = p_direction.normalized()
		max_force = p_force
		side = p_side
		reverse = p_reverse
		channel = p_channel
		gimbal_deg = p_gimbal
		scope = p_scope

var id: StringName = &""
var polygon := PackedVector2Array()
var mass := 1.0
## 血的来源在"面积"：生成模块时 `apply_physical_model()` 会按 `polygon` 重算，
## 这里的值只在抛射体 / 可通行地形这两类豁免件上生效。
var grip := 0.0
## 底盘类型：决定"怎么过矮障碍"。障碍本身不区分谁在过它，
## 四档差异全部写在底盘这一侧——同一块碎石堆对履带是 0.35、对机甲 0.6，
## 换底盘只改这一行数据，不给障碍写多套。
## 空字符串 = 没有底盘（枪、弹、散件），不参与通行判定。
const CHASSIS_NONE := &""
const CHASSIS_WHEEL := &"wheel"
const CHASSIS_TRACK := &"track"
const CHASSIS_WALKER := &"walker"
const CHASSIS_HOVER := &"hover"
var chassis: StringName = CHASSIS_NONE
## 不生成碰撞形状：这块模块物理上不存在（车能开过去、子弹也穿过），
## 但仍贡献质量与惯性、仍在逻辑树里、仍可被对接/夺取/EMP。
## 用途 = "可通行甲板"：一块大模块当地板，车能压上去而不是被挡住。
## 注意：Godot 的 layer 是刚体级的，做不到"同一刚体里有的形状挡、有的不挡"，
## 所以"通行"只能靠"有没有形状"来落——这是唯一的实现路径，不是省事。
var no_collision := false
## 转向输入增益：缩放 `tank` 差速与 `turn` 纯转向通道的转向轴，不动油门。
## 重型/高抓地载具可以 <1，做出"加速快、转向沉"的手感，不必用质量同时兼顾两件事。
var steer_gain := 1.0
## 功能血量。2026-12-10 起由**多边形面积**推出（面积 × `hp_per_area`），与材质无关；
## 手写的值只在抛射体 / 可通行地形这类豁免件上生效。
var hp := 10.0
## 燃料箱容量：**满出力可持续的秒数**（不是焦耳）。0 = 这块模块不是油箱。
## 用"秒"作单位有两个好处：玩家一眼能读懂续航；换更大功率的推进器时，
## 不必重算能量，油箱口径自然跟着载具规模走。
## 没有任何能力的模块也可以有油箱——油量不是 ability，是这块模块的存量。
var fuel_seconds := 0.0
## 残骸耐久：功能血量归零后还有第二段血量，归零才彻底消失。
## 0 表示按自动值（2× 功能血量）；显著大于 hp 是为了"打瘫容易、彻底消灭难"。
var hp_wreck := 0.0
## 性能随损（可选，默认关）。关着 = 旧逻辑：只有"功能血量 > 0 / = 0"两档，
## 中间不掉任何性能。开着 = 出力按 `performance_curve` 分阶下降。
##
## "出力"是什么由**消费方**定义，定义层不关心：
##   推进器 → 乘额定推力（满血 200N，半血 150N）
##   武器   → 除冷却（满血 1 秒一发，半血 1.33 秒一发）
## 以后新加的耗力部件读 `ArtifactModule.output_scale()` 即可，不必再改这里。
var performance_scaling := false
## 性能曲线：`[{"hp": 0.5, "scale": 0.75}, …]`。
## `hp` = **血量降到这个比例（含）以下就进入这一档**，`scale` = 该档的出力系数。
## 所以 `{"hp": 1.0, "scale": 1.0}` 是满血基准：半血（≤0.5）掉到 0.75，四分之一血（≤0.25）掉到 0.5。
## 血量比例低于所有档时按最低档算——归零时模块本来就死了，不必再写 0 档。
## 用字典而不是小类：JSON 可以直接把这个数组按字段名写进来，不需要中间转换层。
var performance_curve: Array = []
var is_core := false
var color := Color(0.62, 0.62, 0.68)
## 材质类别（DESIGN §21.2）：外形仍由 `polygon` 决定，这一项只决定"表面长什么样"。
## 六类各自一张可平铺纹理，按模块类型分配——武器归武器、装甲归装甲、
## 骨架归骨架、机械归机械、电路归电路、发动机归发动机，一眼能读出功能。
const MAT_ARMOR := &"armor"
const MAT_WEAPON := &"weapon"
const MAT_FRAME := &"frame"
const MAT_MACHINE := &"machine"
const MAT_ELECTRIC := &"electric"
const MAT_ENGINE := &"engine"
var material: StringName = MAT_ARMOR
var sprite_path := ""
## 炮管**只是画出来的动画**：模块本身不转、不参与碰撞（DESIGN §22）。
## 炮塔模块只有底座一个 Artifact，炮管长度/宽度只影响 `AssemblyBody._draw`。
## 0 = 不画炮管。
var barrel_len := 0.0
var barrel_width := 0.0
var thrusters: Array[ThrusterSpec] = []

## 信号口：模块对外的"命令接口"。与结构对接端口（dock port）是两回事，
## 这里只管"收发刺激"，不参与拓扑、没有占用位。
## 每个口有语义（semantic），语义一致才允许直连；字符串而不是枚举，方便以后扩展。
class SignalPort:
	var id: StringName = &""
	## 语义：throttle / steer / strafe / fire / damaged / destroyed ...
	var semantic: StringName = &""
	## 形态：level（持续量）或 pulse（一次性）
	var shape: StringName = &"level"
	## 默认来源。空字符串表示按语义推导为 player.<semantic>。
	## 这是"什么都不配置也能动"的原因：默认来源由端口自己声明。
	var default_source: StringName = &""

	func _init(p_id: StringName, p_semantic: StringName, p_shape: StringName = &"level") -> void:
		id = p_id
		semantic = p_semantic
		shape = p_shape


## 输入口列表（能收哪些命令）。空表示这个模块不接受任何命令。
var input_ports: Array = []
## 输出口列表（会发哪些刺激）。输出是扇出的，一个口可以被任意多个输入口接收，
## 所以运行时不需要记录"它输出给了谁"——那只是后台记录，不是机制。
var output_ports: Array = []

## 漂移：> 0 时启用。进入需**同时**满足"速度够快"与"推力方向与速度方向夹角够大"；
## 退出需同时满足"速度够低"与"夹角够小"。两组阈值各自迟滞（trigger > restable）。
var drift_trigger := 0.0
var drift_restable := 0.0
var drift_angle_trigger := 25.0
var drift_angle_restable := 12.0
## 装甲值（硬度），与血量是两回事：它只削减每次命中的穿透威力，不参与存亡判定。
## 2026-12-10 起由**材质密度**推出（密度 × `armor_per_density`），不再逐模块手写；
## 手写的值只在抛射体 / 可通行地形这类豁免件上生效。
## 烘焙后每个模块仍保留自己的多边形，命中哪个形状就查哪个模块的装甲，
## 所以同一辆车不同部位抗性不同——抗性差异现在来自"这一块是什么材料"。
var armor := 0.0
## 抓地力乘数（物理属性，不是 ability）。多个模块连乘，烘焙时直接聚合。
## 物理量（质量、摩擦、惯量）一律走定义字段，不注册为 ability。
var grip_scale := 1.0
## 整车没有任何模块提供抓地力时的兜底摩擦（力）。
## 悬浮件把本字段置 0，摩擦权威就是 0，物理层整段跳过摩擦与低速死区——
## 不用"挂着某个能力"这种类型判断来跳过。
var fallback_grip := 150.0
## 自转阻尼（独立于抓地）。悬浮没有平移摩擦，但完全不阻尼的自转会让
## 转向喷口变成开环控制——永远在瞄准点两侧来回震荡。
## 默认 0：其它底盘靠抓地摩擦派生角阻尼，不需要这一项。
var spin_grip := 0.0
## 支撑面摩擦下限（力，与 grip 同单位）：**本模块作为"地面/甲板"被别人踩住时**，
## 踩它的那个载具的摩擦权威至少是这个值。摩擦是"接触双方"的属性，只看车的抓地，
## 甲板表面就没有任何话语权——同车踩在裸地和踩在防滑魔毯上打滑程度完全一样。
## 用**下限**而不是乘数：乘数会把高抓地的车一起放大，履带/机甲反而在甲板上推不动自己。
## 0 = 不改变（默认）；只有 `no_collision` 的可通行模块会作为支撑面被查询。
var surface_grip := 0.0
## 模块能力列表（ModuleAbility 子类实例）。一个模块可以有多个能力，例如
## 轮式底盘同时带"推进器"和"手刹漂移"。烘焙时被装配体统一收集。
var abilities: Array = []
## 推进器能力的缓存实例：推进器也走 ability 通道，同一个定义共享一个实例。
var _thruster_ability = null
## 无线链路：模块上 tx/rx 槽的个数，0 表示这不是无线模块。
## 可用槽数 = min(本端, 对端)；多出来的槽无效。档位只改这个数字，核心不认识"初级/高级"。
var bank_size := 0
## 链路半径（像素）：超过即失效。0 表示不限距。
## 两端都写半径时取较小值——任何一端够不着，链路都不成立。
var wireless_range := 620.0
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
## EMP：命中时给被打的模块累加的干扰条（0..1）。大于 0 就是干扰弹——
## 只加条、不打实体伤害，打满即该模块 offline，回落归零才复活。
var emp_charge := 0.0
## EMP 免疫：被打干扰时完全不加条。
## 没有"浮游组件"这个类别——浮游件也是普通装配体，没有任何字段能标出它的用途，
## 所以免疫只能逐个模块定义来设：真的会拿来当浮动件的那些，由数据作者自己声明。
var emp_immune := false

## 抛射体：靠初速飞行的 Artifact（子弹、炮弹）。不受抓地摩擦与低速死区影响。
var ballistic := false
## 空中平面：为 true 时整块烘焙到 Types.LAYER_AIR，只与同平面的东西结算。
## 用来表达"对空 / 对地两套射击平面"，对空弹与空中单位共用这一个标记。
var air_plane := false
## 抛射体寿命（秒），0 表示不限
var projectile_lifetime := 0.0
## 抛射体速度低于它自行解体，0 表示不限
var min_speed := 0.0
## 榴弹：抛射体带一个连续高度 altitude，每帧按 gravity 积分。
## 高度只参与"越墙 / 进空中层 / 落地引爆"的判定，不进 2D 刚体物理。
var grenade := false
## 榴弹的抛射重力。只有 grenade 为真时读。
var gravity := 800.0
## 爆炸：抛射体正面命中时生成一片寿命极短的伤害性 Nature；0 表示不爆炸
var explode_radius := 0.0
var explode_dps := 0.0
var explode_lifetime := 0.1
## 冲击波强度：爆炸中心向外的总冲量（N·s）。0 = 纯伤害，不推任何东西。
## 实际施加时按 (1 - d/r)² 衰减，所以贴中心的目标会被推得最狠。
var explode_impulse := 0.0


## 矮障碍通行系数：1 = 完全不受影响，0 = 过不去（由碰撞层硬挡，不是"更慢"）。
## 这是**稳态速度**的比例，不是推力的比例：实现上推力与库仑抓地同乘这个系数，
## 所以"履带 0.35"就是过碎石堆时最高速度只剩平地的 35%。
static func chassis_scale(c: StringName) -> float:
	match c:
		CHASSIS_WHEEL:
			return 0.0
		CHASSIS_TRACK:
			return 0.35
		CHASSIS_WALKER:
			return 0.6
		CHASSIS_HOVER:
			return 1.0
	return 1.0


## HUD 用的中文名。系数写在一起，读屏就能核对"这一档到底多少"。
static func chassis_name(c: StringName) -> String:
	match c:
		CHASSIS_WHEEL:
			return "轮式（0 过不去）"
		CHASSIS_TRACK:
			return "履带（0.35）"
		CHASSIS_WALKER:
			return "步行（0.6）"
		CHASSIS_HOVER:
			return "悬浮（1.0）"
	return "无底盘（1.0）"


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
## scope 传 ASSEMBLY 时，这组喷口的力一律作用在装配体质心上：
## 无论整机其他模块怎么配重、质心挪到哪里，它都只平移不产生寄生力矩。
func add_channel_thruster(
	offset: Vector2,
	direction: Vector2,
	force: float,
	channel: StringName,
	reverse := false,
	scope := Types.Scope.LOCAL
) -> ModuleDef:
	thrusters.append(
		ThrusterSpec.new(offset, direction, force, Types.Side.LEFT, reverse, channel, 0.0, scope)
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


## 声明一个输入口（这个模块能收哪种命令）。
## default_source 留空即按语义推导成 player.<semantic>；
## 传 &"none" 表示"这个口没有默认来源"——不接线就什么都收不到（导弹的锁定口就是这样）。
func add_input_port(
	id: StringName,
	semantic: StringName,
	shape: StringName = &"level",
	default_source: StringName = &""
) -> ModuleDef:
	var p := SignalPort.new(id, semantic, shape)
	p.default_source = default_source
	input_ports.append(p)
	return self


## 声明一个输出口（这个模块会发哪种刺激）。输出是扇出的，不需要记录连给了谁。
func add_output_port(id: StringName, semantic: StringName, shape: StringName = &"pulse") -> ModuleDef:
	output_ports.append(SignalPort.new(id, semantic, shape))
	return self


# ---------------------------------------------------------------- 材质物理模型
#
# **材质决定密度**，其余物理量全部由"密度 × 面积"推出，不逐个模块手写。规则只有三条：
#   装甲 = 密度 × armor_per_density   （硬度只看材料，不看大小）
#   血量 = 面积 × hp_per_area         （结构量只看大小，不看材料）
#   质量 = 面积 × 密度 × mass_per_area_density
# 密度与三个系数都住在 `content/data/artifact_materials.json`，改那里即可，
# 这个文件只保留公式——公式是机制，材质数值是内容。
#
# 两个豁免（它们不是"车体结构件"，数值是各自玩法的参数，不能被公式覆盖）：
#   · 抛射体（`ballistic`）：质量/装甲是弹道与撞击分摊参数，`_bake_mass` 本来就不缩放它们；
#   · 可通行地形（`no_collision`）：甲板质量决定"被蹬了会不会滑"，是关卡手感参数。


## 材质密度。未登记的材质按钢（装甲）算，保证总有值。
func density() -> float:
	return ArtifactMaterialsScript.density(material)


## 性能随损：给定血量比例（0..1），返回这块模块的出力系数。
## 纯函数——状态在模块实例上（ArtifactModule.output_scale），定义只描述曲线。
##
## 取档规则：在曲线里找 "hp ≥ 当前比例" 的**最小**一档（= 刚好还没跌破的那一档）。
## 例：曲线 {1.0→1.0, 0.5→0.75, 0.25→0.5}，当前 75% 血 → 仍在 1.0 档；50% 血 → 0.75 档。
## 当前比例比所有档都高时（曲线没写 1.0 基准）取最高档；曲线不必手写排序。
func perf_scale_at(hp_ratio: float) -> float:
	if not performance_scaling:
		return 1.0
	var picked := -1.0
	var picked_hp := 2.0
	var top := 1.0
	var top_hp := -1.0
	for e in performance_curve:
		if not (e is Dictionary):
			continue
		var h := float(e.get("hp", 1.0))
		var s := float(e.get("scale", 1.0))
		if h >= hp_ratio and h < picked_hp:
			picked_hp = h
			picked = s
		if h > top_hp:
			top_hp = h
			top = s
	return top if picked_hp >= 2.0 else picked


## 多边形面积（鞋带公式，与绘制形状完全一致）。
func area() -> float:
	var n := polygon.size()
	if n < 3:
		return 0.0
	var acc := 0.0
	for i in n:
		acc += polygon[i].cross(polygon[(i + 1) % n])
	return absf(acc) * 0.5


## 按材质物理模型重算三个派生量。由 `bake_service.make_module` 在生成模块前调用，
## 所以"手写的 mass/hp/armor"只在豁免件上有效，结构件一律以本函数为准。
func apply_physical_model() -> void:
	if ballistic or no_collision:
		return
	var a := area()
	var d := density()
	mass = a * d * ArtifactMaterialsScript.mass_per_area_density()
	armor = d * ArtifactMaterialsScript.armor_per_density()
	hp = a * ArtifactMaterialsScript.hp_per_area()
