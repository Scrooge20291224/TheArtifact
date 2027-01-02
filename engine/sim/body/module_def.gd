class_name ModuleDef
extends RefCounted

## 材质表（密度 / 基色 / 贴图）在 `content/data/artifact_materials.json`。
## 用 preload 而不是 class_name：headless 跑起来时新文件还不在全局类缓存里。
const ArtifactMaterialsScript = preload("res://game/prefabs/artifact_materials.gd")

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
## 底盘/抓地/漂移/推进器规格等参数归能力对象（§29.27 S3）：
## 下面这些属性是透明代理——读写直接落到 Chassis / Handbrake / Thruster 能力，
## ModuleDef 自身不存值；主表、demo_defs、联机序列化与全部读取点零改动。
var grip: float: get = _get_grip, set = _set_grip
## 底盘 flag（§29.28 执行器）：**派生量，不是参数**——取本模块所有执行器
## （Thruster.act_type）中通行系数最差的一档，没有执行器申报 = NONE。
## 整车 flag 由装配体在所有模块里再取最差（assembly._rebuild_chassis），
## 只喂通行/眼高/跌落三张表，不干预任何执行器的发力。
## 空字符串 = 没有底盘（枪、弹、散件），不参与通行判定。
const CHASSIS_NONE := &""
const CHASSIS_WHEEL := &"wheel"
const CHASSIS_TRACK := &"track"
const CHASSIS_WALKER := &"walker"
const CHASSIS_HOVER := &"hover"
var chassis: StringName: get = _get_chassis
## 不生成碰撞形状：这块模块物理上不存在（车能开过去、子弹也穿过），
## 但仍贡献质量与惯性、仍在逻辑树里、仍可被对接/夺取/EMP。
## 用途 = "可通行甲板"：一块大模块当地板，车能压上去而不是被挡住。
## 注意：Godot 的 layer 是刚体级的，做不到"同一刚体里有的形状挡、有的不挡"，
## 所以"通行"只能靠"有没有形状"来落——这是唯一的实现路径，不是省事。
var no_collision := false
## 船体件（DESIGN §25.11）：为真时运行时生成 `HullArtifact` 而不是 `ArtifactModule`。
## 墙 / 地板仍由 `no_collision` 区分——**一个类、一个 flag**，不派生两个空壳类。
var hull := false
## 炮基座（外装甲）：为真时运行时生成 `HullGunMount`，它带**自己的正向**，
## 装进去的武器件按基座正向求值（§25.11 ⑦）。必须同时 `hull = true`。
var gun_mount := false
## 转向输入增益：缩放 `tank` 差速与 `turn` 纯转向通道的转向轴，不动油门。
## 重型/高抓地载具可以 <1，做出"加速快、转向沉"的手感，不必用质量同时兼顾两件事。
var steer_gain: float: get = _get_steer_gain, set = _set_steer_gain
## 功能血量。2026-12-10 起由**多边形面积**推出（面积 × `hp_per_area`），与材质无关；
## 手写的值只在抛射体 / 可通行地形这类豁免件上生效。
var hp := 10.0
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
var performance_scaling: bool: get = _get_performance_scaling, set = _set_performance_scaling
## 性能曲线：`[{"hp": 0.5, "scale": 0.75}, …]`。
## `hp` = **血量降到这个比例（含）以下就进入这一档**，`scale` = 该档的出力系数。
## 所以 `{"hp": 1.0, "scale": 1.0}` 是满血基准：半血（≤0.5）掉到 0.75，四分之一血（≤0.25）掉到 0.5。
## 血量比例低于所有档时按最低档算——归零时模块本来就死了，不必再写 0 档。
## 用字典而不是小类：JSON 可以直接把这个数组按字段名写进来，不需要中间转换层。
var performance_curve: Array: get = _get_performance_curve, set = _set_performance_curve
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
var thrusters: Array: get = _get_thrusters, set = _set_thrusters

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
var drift_trigger: float: get = _get_drift_trigger, set = _set_drift_trigger
var drift_restable: float: get = _get_drift_restable, set = _set_drift_restable
var drift_angle_trigger: float: get = _get_drift_angle_trigger, set = _set_drift_angle_trigger
var drift_angle_restable: float: get = _get_drift_angle_restable, set = _set_drift_angle_restable
## 装甲值（硬度），与血量是两回事：它只削减每次命中的穿透威力，不参与存亡判定。
## 2026-12-10 起由**材质密度**推出（密度 × `armor_per_density`），不再逐模块手写；
## 手写的值只在抛射体 / 可通行地形这类豁免件上生效。
## 烘焙后每个模块仍保留自己的多边形，命中哪个形状就查哪个模块的装甲，
## 所以同一辆车不同部位抗性不同——抗性差异现在来自"这一块是什么材料"。
var armor := 0.0
var grip_scale: float: get = _get_grip_scale, set = _set_grip_scale
var fallback_grip: float: get = _get_fallback_grip, set = _set_fallback_grip
var spin_grip: float: get = _get_spin_grip, set = _set_spin_grip
var surface_grip: float: get = _get_surface_grip, set = _set_surface_grip
## 模块能力列表（ModuleAbility 子类实例）。一个模块可以有多个能力，例如
## 轮式底盘同时带"推进器"和"手刹漂移"。烘焙时被装配体统一收集。
var abilities: Array = []
## 推进器能力的缓存实例：推进器也走 ability 通道，同一个定义共享一个实例。
var _thruster_ability = null
## 功能参数（bank_size / wireless_range / tx_power / jam_power / jam_resist /
## active_signal / fuel_seconds）已归各自能力对象（§29.27 S2），
## 模块层只留物理实体属性；读取统一走 `ModuleAbility.param_value(def, 键)`。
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

## §29.10（2027-01-01 阶段 7）：ricochet_limit_deg/speed_keep/damage_scale 与
## pierce_ratio/pierce_speed_keep 弹种字段退役——穿透/跳弹从入射几何 × 材质硬度
## 物理推导（ImpactRules.resolve_penetration），零配置。JSON 里的旧键按
## "字段化"机制静默跳过（_apply_field 的 fallback），主表清理见 modules.json。
## EMP：命中时给被打的模块累加的干扰条（0..1）。大于 0 就是干扰弹——
## 只加条、不打实体伤害，打满即该模块 offline，回落归零才复活。
var emp_charge: float: get = _get_emp_charge, set = _set_emp_charge
## EMP 免疫：被打干扰时完全不加条。
## 没有"浮游组件"这个类别——浮游件也是普通装配体，没有任何字段能标出它的用途，
## 所以免疫只能逐个模块定义来设：真的会拿来当浮动件的那些，由数据作者自己声明。
var emp_immune := false
## 油漆弹（DESIGN EW 第 10 条）：引爆时在 explode_radius 圈内给**全模块**涂
## stealth coating（`apply_coating()`，构造即检：功能血量 ≤ 90% 涂不上）。
## > 0 即油漆弹——零伤害（explode_dps/impulse 填 0），涂料不分敌我、幂等、
## 无倒计时，失效是血量驱动的（模块 < 90% 自动掉漆）。
var paint_charge: float: get = _get_paint_charge, set = _set_paint_charge

## 抛射体：靠初速飞行的 Artifact（子弹、炮弹）。不受抓地摩擦与低速死区影响。
var ballistic := false
## 空中平面：为 true 时整块烘焙到 Types.LAYER_AIR，只与同平面的东西结算。
## 用来表达"对空 / 对地两套射击平面"，对空弹与空中单位共用这一个标记。
var air_plane := false
## 抛射体寿命（秒），0 表示不限。
## 2026-12-22 定音：直射弹**不再配寿命**——减速来自空气阻力，速度跌破
## ImpactRules.MIN_SPEED（伤害公式零伤线）由引擎按"物理上无害"析构。
## 寿命仅剩特种弹在用（富尔顿弹的射程包线、巡航导弹的自毁引信）。
var projectile_lifetime: float: get = _get_projectile_lifetime, set = _set_projectile_lifetime
## 已废弃：析构阈值统一为 ImpactRules.MIN_SPEED，弹种自配的析构线不再生效。
## 空气阻力系数（1/s）：直射弹的减速只来自这里，
## Godot 按指数衰减 v(t) = v0·e^(−air_drag·t)。榴弹恒为 0——真空抛体
## 才有闭式射程解（Howitzer.solve_lob）与精确预览线。
## ⚠️ §29.9 阶段 6（2027-01-01）已退役：字段不再从数据读，drag 从**形状**
## 自然涌现（`shape_drag()` = 基础系数 × 投影宽/√面积）。字段保留只为兼容
## 旧测试/旧数据平滑迁移，新内容不要再写。
var air_drag := 0.0

## —— §29.30 统一移动阻力（2027-01-02 用户定案）——
## 空气阻力与地面摩擦合并为**一个**库仑滑动摩擦：F = μ·N，N = mass·FRICTION_G
## （正压力），μ = 底盘系数 × 等效摩擦面（投影宽/√面积）。弹体不再是特例：
## 它的 flag 就是空串 = 无接地结构 = 第五档，比悬浮还小；尖细形状（摩擦面小）
## 与极低质量（正压力小）让弹的摩擦力天然趋近于零——和真子弹一样。
## 旧的 v² 空气阻力（SHAPE_DRAG_COEF/FLOOR）随特例一并退役。
const SHAPE_DRAG_COEF := 0.0011  # 已退役：仅供旧测试兼容期引用
const SHAPE_DRAG_FLOOR := 0.5    # 已退役：仅供旧测试兼容期引用

## 多边形面积（鞋带公式，取绝对值）。
func polygon_area() -> float:
	var pts := polygon
	var a := 0.0
	for i in pts.size():
		var p := pts[i] as Vector2
		var q := pts[(i + 1) % pts.size()] as Vector2
		a += p.x * q.y - q.x * p.y
	return a * 0.5


## 形状比（无量纲）：以 dir 为视线看过去，多边形在垂直方向轴上的投影宽度
## 除以特征长（√面积）。长边朝前飞比值小、翻滚横过来比值暴增——失稳减速
## 是涌现行为。正方形全向 1.0；长条 12×4 朝长轴 0.58 / 横向 1.73。
## 特征长用 √面积而不取绝对宽度：比值与绝对大小无关，弹（8px）和车（70px）
## 共用一个系数天然成立，各自只要形状比相近就阻力相近。
func shape_ratio(dir: Vector2) -> float:
	var pts := polygon
	if pts.size() < 3:
		return 1.0
	var n := dir.normalized().rotated(PI * 0.5) if dir.length_squared() > 0.0001 else Vector2.UP
	var lo := INF
	var hi := -INF
	for p in pts:
		var d: float = (p as Vector2).dot(n)
		lo = minf(lo, d)
		hi = maxf(hi, d)
	var width := hi - lo
	if width <= 0.0:
		return 1.0
	return width / sqrt(absf(polygon_area()))


## 迎风宽（§29.10 穿透物理层）：以 dir 为视线，多边形在垂直轴上的**绝对**
## 投影宽度。与 shape_ratio 的差别：不除以 √面积——穿甲压力 = 动能 ÷ 口径，
## 口径必须随尺寸增长（细长的穿甲杆口径小压力大，"长杆设计"白赚）。
func frontal_width(dir: Vector2) -> float:
	var pts := polygon
	if pts.size() < 3:
		return 1.0
	var n := dir.normalized().rotated(PI * 0.5) if dir.length_squared() > 0.0001 else Vector2.UP
	var lo := INF
	var hi := -INF
	for p in pts:
		var d: float = (p as Vector2).dot(n)
		lo = minf(lo, d)
		hi = maxf(hi, d)
	return maxf(hi - lo, 0.001)


## 该模块作为弹种飞行（朝 +X，局部正向）时的**等效线性阻尼**（1/s）：
## §29.30 统一阻力下弹体走恒减速库仑口径（a = μ·FRICTION_G·形状比，与速度
## 无关），这里把它线性化为 damp = a/velocity 供闭式解沿用（damp·v = a）。
## 形状比取 def 局部系朝 +X 的投影——弹沿自身正向飞，自洽无旋转二义。
## `def` 为 null 视为无阻力。
static func air_drag_of(def: ModuleDef, speed: float) -> float:
	if def == null:
		return 0.0
	return chassis_mu(CHASSIS_NONE) * FRICTION_G * def.shape_ratio(Vector2.RIGHT) \
		/ maxf(speed, 1.0)
## 榴弹：抛射体带一个连续高度 altitude，每帧按 gravity 积分。
## 高度只参与"越墙 / 进空中层 / 落地引爆"的判定，不进 2D 刚体物理。
var grenade: bool: get = _get_grenade, set = _set_grenade
## 榴弹的抛射重力。只有 grenade 为真时读。
var gravity: float: get = _get_gravity, set = _set_gravity
## 爆炸：抛射体正面命中时生成一片寿命极短的伤害性 Nature；0 表示不爆炸
var explode_radius: float: get = _get_explode_radius, set = _set_explode_radius
var explode_dps: float: get = _get_explode_dps, set = _set_explode_dps
var explode_lifetime: float: get = _get_explode_lifetime, set = _set_explode_lifetime
## 冲击波强度：爆炸中心向外的总冲量（N·s）。0 = 纯伤害，不推任何东西。
## 实际施加时按 (1 - d/r)² 衰减，所以贴中心的目标会被推得最狠。
var explode_impulse: float: get = _get_explode_impulse, set = _set_explode_impulse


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


## 跌落伤害减免（B5，DESIGN §786-788）：悬浮 0 / 步行 ×0.5 / 履带 ×0.75 / 轮式 ×1.0。
## 与通行系数（chassis_scale）是两张表：悬浮通行不吃亏但跌落完全免疫，
## 轮式通行最差跌落也最疼。未知底盘保守取 1.0（全额伤害）。
static func chassis_fall_factor(c: StringName) -> float:
	match c:
		CHASSIS_HOVER:
			return 0.0
		CHASSIS_WALKER:
			return 0.5
		CHASSIS_TRACK:
			return 0.75
		CHASSIS_WHEEL:
			return 1.0
	return 1.0


## 底盘适应通行档位（2026-12-22 用户拍板：悬浮2 机甲2 履带1 轮式1）。
## 静态邻差通行模型的载具侧唯一参数：跨区域边界的落差档位
## （50/档）≤ 适应档位才放行。未知底盘保守取 1 档（宁挡勿穿）。
static func chassis_max_tier(c: StringName) -> int:
	match c:
		CHASSIS_HOVER, CHASSIS_WALKER:
			return 2
		CHASSIS_TRACK, CHASSIS_WHEEL:
			return 1
	return 1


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


## —— §29.30 统一移动阻力（2027-01-02 用户定案）——
## 底盘摩擦系数（第五张底盘表）：**接地方式决定摩擦系数**，与正压力
## （FRICTION_G × mass）和等效摩擦面（投影宽/√面积）在同一个公式里合成。
## 排序 = 用户定案：机甲蹬地抓地最强 > 履带 > 轮式（滚动）> 悬浮（几乎
## 不接地）> 空串 = 无接地结构（弹体/纯喷气散件，第五档比悬浮还小）。
## 弹体尖细（摩擦面小）+ 质量极低（正压力小）→ 摩擦力天然趋近零，
## 与真子弹一致——不再需要 grip_scale=0 之类的数据特例。
static func chassis_mu(c: StringName) -> float:
	# §29.30 debug：主菜单摩擦滑条的运行时覆盖（键 = 底盘 flag，含 CHASSIS_NONE）。
	# 滑条写这里、正式版撤掉滑条与本届即回到常数表；装配体摩擦权威每帧刷新，
	# 改值对局内即时生效。
	if mu_override.has(c):
		return float(mu_override[c])
	match c:
		CHASSIS_WALKER:
			return 1.4
		CHASSIS_TRACK:
			return 1.0
		CHASSIS_WHEEL:
			return 0.7
		CHASSIS_HOVER:
			return 0.15
	return 0.02


## 五档摩擦系数的调试覆盖表（主菜单滑条写入；空表 = 全用常数表）。
static var mu_override: Dictionary = {}


## 等效正压力系数（N per unit mass）：F = μ · mass · FRICTION_G。
## 标定锚：锻造执行器圆的匀速推力（640 N @ 320×2）必须推得动 mass≈5、
## face≈1.2 的步行机甲（1.4×1.2×5×70 ≈ 588 N < 640 N），脉冲 2.4× 负责
## 起步爆发——步行机甲"脉冲蹬地起步"的手感由此涌现。
const FRICTION_G := 70.0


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
	ensure_thruster_ability().specs.append(ThrusterSpec.new(offset, direction, force, side, reverse))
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
	ensure_thruster_ability().specs.append(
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
	ensure_thruster_ability().specs.append(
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
	ensure_thruster_ability().specs.append(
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
	ensure_thruster_ability().specs.append(ThrusterSpec.new(offset, direction, force, side, reverse, CH_TURN))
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


# ---------------------------------------------------------------- 结构对接端口
#
# DESIGN §23：装配的连接**只认端口**，几何上碰到一起不算连接（两块模块在拐角压住是正常搭法）。
# 端口只用**一个角度**描述，位置与朝向都由多边形现算：
#   角度 → 从射线原点（默认质心）打一条射线，与边界的**最近交点** = 端口位置；
#   那个交点所在的边 → **朝外法线** = 端口朝向。
# 好处：`overrides.polygon` 换了壳，端口自动跟着新轮廓走，不会飘到车体外。
# 与 `SignalPort`（inputs/outputs）是两回事：那个管"收发信号"，这里管"焊在哪儿"。

## 一个结构对接端口。`angle` 是作者写的，`pos/normal` 是 `solve_ports()` 算出来的。
class MountPort:
	var id: StringName = &""
	## 模块局部角度（度）：0° = 局部 +X（车头方向），**顺时针为正**（与 Godot `rotation` 同向）
	var angle := 0.0
	## 派生量：模块局部坐标下的位置与朝外法线
	var pos := Vector2.ZERO
	var normal := Vector2.RIGHT

var ports: Array = []
## 射线原点覆盖：凹多边形（C 形装甲）的面积质心可能落在轮廓外，从那儿打射线会从外面穿进来。
## 写了就用它，没写用质心；质心在轮廓外又没写，`solve_ports()` 会报错而不是静默猜。
var mount_origin := Vector2.ZERO
var has_mount_origin := false
## 这份定义是镜像派生出来的（只给调试/界面看，不参与任何逻辑）
var mirrored := false
## 镜像轴（DESIGN §23.8）：`&""` = 没镜像，`&"y"` = 关于局部 Y 轴**左右翻**，
## `&"x"` = 关于局部 X 轴**上下翻**。两个轴都要有，因为"挂到对面"有两种对面：
##   * 左右对面（左舷 ↔ 右舷）：关于 Y 轴翻；
##   * 上下对面（车顶 ↔ 车底）：**只有关于 X 轴翻能让 +X 前进方向保持不变**——
##     拿左右翻的件去挂车底，端口法线是反的，吸附公式会把它转 180°，炮管就朝后了。
var mirror_axis: StringName = &""
## 轴对称件（45 卡）：这份定义自身关于哪条轴对称（`&""` = 非轴对称，
## `&"x"` = 关于 X 轴前后对称，`&"y"` = 关于 Y 轴左右对称）。
## 由锻造台「轴对称编辑」落盘；装配台按 H 镜像时**不改变自身**（镜像一个
## 轴对称件得到的是它自己，派生副本毫无意义且会白白翻转推进器/舷别）。
var symmetric_axis: StringName = &""


func add_mount_port(id: StringName, angle_deg: float) -> MountPort:
	var p := MountPort.new()
	p.id = id
	p.angle = angle_deg
	ports.append(p)
	return p


func port(id: StringName) -> MountPort:
	for p in ports:
		if p.id == id:
			return p
	return null


## 求所有端口的 `pos` / `normal`。返回 "" = 都算出来了，否则是错误说明。
## 必须在多边形定稿之后调用（`get_module()` 在应用 overrides 之后、镜像之后各调一次）。
## 没有端口不报错：弹药、雷达这类本来就不装配，编辑器那边按"有没有端口"筛托盘即可。
func solve_ports() -> String:
	if ports.is_empty():
		return ""
	var origin := mount_origin if has_mount_origin else polygon_centroid()
	if polygon.size() >= 3 and not Geometry2D.is_point_in_polygon(origin, polygon):
		return "模块 %s 的射线原点落在轮廓外（凹形件请写 mount.origin）" % String(id)
	for p in ports:
		var dir := Vector2(cos(deg_to_rad(p.angle)), sin(deg_to_rad(p.angle)))
		var hit := ray_hit(origin, dir)
		if hit.is_empty():
			return "模块 %s 的端口 %s（%.1f°）打不到多边形边界" % [String(id), String(p.id), p.angle]
		p.pos = hit["pos"]
		p.normal = hit["normal"]
	return ""


## 射线与多边形边界求交：`{"pos": Vector2, "normal": Vector2}`，打不到返回 {}。
## 射线正好穿过顶点时会同时命中两条边：把"距离几乎一样"的命中一起收集、法线取平均
## （此时两条边都算合理，平均不会偏到哪一侧）。
func ray_hit(origin: Vector2, dir: Vector2) -> Dictionary:
	var n := polygon.size()
	if n < 3:
		return {}
	var hits: Array = []
	for i in n:
		var a := polygon[i]
		var b := polygon[(i + 1) % n]
		var e := b - a
		var den := dir.cross(e)
		if absf(den) < 1e-9:
			continue  # 与这条边平行，没有唯一交点
		var diff := a - origin
		var t := diff.cross(e) / den
		var s := diff.cross(dir) / den
		if t <= 1e-6 or s < -1e-6 or s > 1.0 + 1e-6:
			continue
		hits.append({"t": t, "pos": origin + dir * t, "edge": i})
	if hits.is_empty():
		return {}
	hits.sort_custom(func(x, y): return float(x["t"]) < float(y["t"]))
	var best: Dictionary = hits[0]
	var acc := Vector2.ZERO
	var count := 0
	for h in hits:
		if absf(float(h["t"]) - float(best["t"])) > 0.05:
			break
		acc += _edge_normal(int(h["edge"]), origin)
		count += 1
	if count <= 0:
		return {"pos": best["pos"], "normal": dir}
	return {"pos": best["pos"], "normal": (acc / float(count)).normalized()}


## 第 i 条边的**朝外**法线：方向用"边中点相对射线原点"定向，
## 所以顺时针、逆时针写的多边形都能得到朝外的法线（不依赖顶点绕向）。
func _edge_normal(i: int, origin: Vector2) -> Vector2:
	var n := polygon.size()
	var a := polygon[i]
	var b := polygon[(i + 1) % n]
	var nrm := (b - a).orthogonal().normalized()
	if nrm.dot((a + b) * 0.5 - origin) < 0.0:
		nrm = -nrm
	return nrm


## 面积质心（鞋带公式；与 `area()` 同一套顶点）。退化成一条线时退回顶点平均。
func polygon_centroid() -> Vector2:
	var n := polygon.size()
	if n < 3:
		return Vector2.ZERO
	var a2 := 0.0
	var acc := Vector2.ZERO
	for i in n:
		var p := polygon[i]
		var q := polygon[(i + 1) % n]
		var cr := p.cross(q)
		a2 += cr
		acc += (p + q) * cr
	if absf(a2) < 1e-6:
		var s := Vector2.ZERO
		for p in polygon:
			s += p
		return s / float(n)
	return acc / (3.0 * a2)


## 求"把自己的 `port` 插到目标端口上"时的位姿：**端口点重合、法线相反**（DESIGN §23.4）。
## 配置器与以后的自动拼装共用这一处，避免两边各写一遍公式走样。
static func mated_xform(port: MountPort, target_pos: Vector2, target_normal: Vector2) -> Transform2D:
	var rot := (-target_normal).angle() - port.normal.angle()
	return Transform2D(rot, target_pos - port.pos.rotated(rot))


## 就地镜像（DESIGN §23.8）。`axis`：`&"y"` = 关于局部 Y 轴左右翻（默认），
## `&"x"` = 关于局部 X 轴上下翻。
##
## 为什么不是"转到另一侧就行"：反射是反定向变换，旋转是保向的。只有本身对称的模块
## （例如菱形侧裙）旋转 180° 才等价于镜像；L 形首上、偏置炮塔这类**有手性**的件，
## 旋转过去是另一个形状。
##
## 为什么翻"定义"而不是给 `local_xform` 塞反射：`local_xform` 在引擎里被当作**纯旋转**用
## （推进器 `basis_xform`、炮管 `get_rotation()`、炮塔视觉、绘制），负行列式会把这些
## 一处一处在只有装了镜像件时才错；`CollisionShape2D` 也不接受负缩放。
## 所以镜像只发生在数据层，引擎拿到的永远是一份"普通模块"。
##
## 两个轴的分工（用户口径："上面一根翅膀、下面一根一模一样的翅膀，炮管都朝前"）：
##   * 左右翻（Y）用于**左舷 ↔ 右舷**：件挂在车体两侧，+X 前进方向天然不变；
##   * 上下翻（X）用于**车顶 ↔ 车底**：只有它能让 +X 保持不变。
##     拿左右翻的件去挂车底，端口法线是反的，`mated_xform` 会把它转 180°，炮管朝后。
func mirror_in_place(axis: StringName = &"y") -> void:
	if mirrored:
		return
	mirrored = true
	mirror_axis = &"x" if String(axis) == "x" else &"y"
	var about_x := mirror_axis == &"x"
	# 多边形：翻一个轴 + 反转点序（保绕向，否则凸包形状会退化）
	var flipped := PackedVector2Array()
	for i in range(polygon.size() - 1, -1, -1):
		var v := polygon[i]
		flipped.append(Vector2(v.x, -v.y) if about_x else Vector2(-v.x, v.y))
	polygon = flipped
	# 推进器：受力点与推力方向一起翻；舷别只跟左右翻有关（上下翻不改舷别）
	for t in thrusters:
		if about_x:
			t.offset = Vector2(t.offset.x, -t.offset.y)
			t.direction = Vector2(t.direction.x, -t.direction.y).normalized()
		else:
			t.offset = Vector2(-t.offset.x, t.offset.y)
			t.direction = Vector2(-t.direction.x, t.direction.y).normalized()
			t.side = Types.Side.RIGHT if t.side == Types.Side.LEFT else Types.Side.LEFT
	# 枪口偏移也是模块局部坐标里的一个点，跟着翻；不翻的话偏置炮会"枪口留在另一边"
	for ab in abilities:
		if ab is Abilities.Weapon:
			var m: Vector2 = ab.muzzle_offset
			ab.muzzle_offset = Vector2(m.x, -m.y) if about_x else Vector2(-m.x, m.y)
	# 射线原点（写死的那种）同理，它也是一个局部坐标点
	if has_mount_origin:
		mount_origin = Vector2(mount_origin.x, -mount_origin.y) if about_x \
			else Vector2(-mount_origin.x, mount_origin.y)
	# 贴图朝向跟着翻，否则两件看起来一模一样
	visual_rotation_deg = -visual_rotation_deg
	# 端口角度：关于 Y 轴翻 → 180° - angle；关于 X 轴翻 → -angle（位置由多边形现算，自动跟上）
	for p in ports:
		p.angle = fposmod(-p.angle if about_x else 180.0 - p.angle, 360.0)
	# 多边形换了，交点也换了：必须重解
	solve_ports()


# ---------------------------------------------------------------- 能力参数代理（§29.27 S3）
#
# 底盘/漂移/推进器规格的参数归能力对象；下面这些属性是 ModuleDef 上的透明代理。
# 读只查能力，写时懒创建对应能力——主表、demo_defs、联机序列化、视图与全部
# 读取点都不必改一行，而能力对象是唯一事实来源（锻造间按能力参数生成即可）。

func _chassis_ability(create: bool):
	for ab in abilities:
		if ab is Abilities.Chassis:
			return ab
	if not create:
		return null
	var ab := Abilities.Chassis.new()
	abilities.append(ab)
	return ab


func _handbrake_ability(create: bool):
	for ab in abilities:
		if ab is Abilities.Handbrake:
			return ab
	if not create:
		return null
	var ab := Abilities.Handbrake.new()
	abilities.append(ab)
	return ab


func _thruster_ab(create: bool):
	for ab in abilities:
		if ab is Abilities.Thruster:
			return ab
	if not create:
		return null
	var ab := Abilities.Thruster.new()
	abilities.append(ab)
	return ab


## 供构建期追加推进器规格用（读路径不创建能力，避免给每个空模块塞空能力）。
func ensure_thruster_ability():
	return _thruster_ab(true)


func _get_grip() -> float:
	var ab = _chassis_ability(false)
	return ab.grip if ab != null else 0.0

func _set_grip(v) -> void:
	_chassis_ability(true).grip = float(v)

## 底盘 flag 派生（§29.28）：本模块所有执行器申报类型中通行最差的一档。
## 多个执行器（履带+悬浮混装在一块模块里）取最差——模块级判决；
## 整车再在模块之间取最差（assembly._rebuild_chassis）。
func _get_chassis() -> StringName:
	var worst := -1.0
	var out := CHASSIS_NONE
	for ab in abilities:
		if ab is Abilities.Thruster and StringName(ab.act_type) != CHASSIS_NONE:
			var s: float = chassis_scale(StringName(ab.act_type))
			if worst < 0.0 or s < worst:
				worst = s
				out = StringName(ab.act_type)
	return out

func _get_steer_gain() -> float:
	var ab = _chassis_ability(false)
	return ab.steer_gain if ab != null else 1.0

func _set_steer_gain(v) -> void:
	_chassis_ability(true).steer_gain = float(v)

func _get_grip_scale() -> float:
	var ab = _chassis_ability(false)
	return ab.grip_scale if ab != null else 1.0

func _set_grip_scale(v) -> void:
	_chassis_ability(true).grip_scale = float(v)

func _get_fallback_grip() -> float:
	var ab = _chassis_ability(false)
	return ab.fallback_grip if ab != null else 150.0

func _set_fallback_grip(v) -> void:
	_chassis_ability(true).fallback_grip = float(v)

func _get_spin_grip() -> float:
	var ab = _chassis_ability(false)
	return ab.spin_grip if ab != null else 0.0

func _set_spin_grip(v) -> void:
	_chassis_ability(true).spin_grip = float(v)

func _get_surface_grip() -> float:
	var ab = _chassis_ability(false)
	return ab.surface_grip if ab != null else 0.0

func _set_surface_grip(v) -> void:
	_chassis_ability(true).surface_grip = float(v)

func _get_drift_trigger() -> float:
	var ab = _handbrake_ability(false)
	return ab.drift_trigger if ab != null else 0.0

func _set_drift_trigger(v) -> void:
	_handbrake_ability(true).drift_trigger = float(v)

func _get_drift_restable() -> float:
	var ab = _handbrake_ability(false)
	return ab.drift_restable if ab != null else 0.0

func _set_drift_restable(v) -> void:
	_handbrake_ability(true).drift_restable = float(v)

func _get_drift_angle_trigger() -> float:
	var ab = _handbrake_ability(false)
	return ab.drift_angle_trigger if ab != null else 25.0

func _set_drift_angle_trigger(v) -> void:
	_handbrake_ability(true).drift_angle_trigger = float(v)

func _get_drift_angle_restable() -> float:
	var ab = _handbrake_ability(false)
	return ab.drift_angle_restable if ab != null else 12.0

func _set_drift_angle_restable(v) -> void:
	_handbrake_ability(true).drift_angle_restable = float(v)

func _get_thrusters() -> Array:
	var ab = _thruster_ab(false)
	return ab.specs if ab != null else []

func _set_thrusters(v) -> void:
	_thruster_ab(true).specs = v


# ---------------------------------------------------------------- 弹道参数代理（§29.27 S5）
#
# 弹种的"怎么飞/炸/干扰/涂漆"归 bullet_* 能力对象（§29.3）；下面九个字段是
# ModuleDef 上的透明代理，读只查能力、写时懒创建。旧弹道字段写法、demo_defs
# 与巡航导弹工装、assembly._rebuild_projectile 全部零改动。

func _bullet_ability(create: bool, key: StringName):
	for ab in abilities:
		if ab.has_method("bullet_key") and ab.bullet_key() == key:
			return ab
	if not create:
		return null
	var ab = null
	match key:
		&"bullet_flight": ab = Abilities.BulletFlight.new()
		&"bullet_detonate": ab = Abilities.BulletDetonate.new()
		&"bullet_emp": ab = Abilities.BulletEmp.new()
		&"bullet_paint": ab = Abilities.BulletPaint.new()
	if ab != null:
		abilities.append(ab)
	return ab

func _get_projectile_lifetime() -> float:
	var ab = _bullet_ability(false, &"bullet_flight")
	return ab.lifetime if ab != null else 0.0

func _set_projectile_lifetime(v) -> void:
	_bullet_ability(true, &"bullet_flight").lifetime = float(v)

func _get_grenade() -> bool:
	var ab = _bullet_ability(false, &"bullet_flight")
	return ab.lob if ab != null else false

func _set_grenade(v) -> void:
	_bullet_ability(true, &"bullet_flight").lob = bool(v)

func _get_gravity() -> float:
	var ab = _bullet_ability(false, &"bullet_flight")
	return ab.gravity if ab != null else 800.0

func _set_gravity(v) -> void:
	_bullet_ability(true, &"bullet_flight").gravity = float(v)

func _get_explode_radius() -> float:
	var ab = _bullet_ability(false, &"bullet_detonate")
	return ab.radius if ab != null else 0.0

func _set_explode_radius(v) -> void:
	_bullet_ability(true, &"bullet_detonate").radius = float(v)

func _get_explode_dps() -> float:
	var ab = _bullet_ability(false, &"bullet_detonate")
	return ab.dps if ab != null else 0.0

func _set_explode_dps(v) -> void:
	_bullet_ability(true, &"bullet_detonate").dps = float(v)

func _get_explode_lifetime() -> float:
	var ab = _bullet_ability(false, &"bullet_detonate")
	return ab.lifetime if ab != null else 0.1

func _set_explode_lifetime(v) -> void:
	_bullet_ability(true, &"bullet_detonate").lifetime = float(v)

func _get_explode_impulse() -> float:
	var ab = _bullet_ability(false, &"bullet_detonate")
	return ab.impulse if ab != null else 0.0

func _set_explode_impulse(v) -> void:
	_bullet_ability(true, &"bullet_detonate").impulse = float(v)

func _get_emp_charge() -> float:
	var ab = _bullet_ability(false, &"bullet_emp")
	return ab.charge if ab != null else 0.0

func _set_emp_charge(v) -> void:
	_bullet_ability(true, &"bullet_emp").charge = float(v)

func _get_paint_charge() -> float:
	var ab = _bullet_ability(false, &"bullet_paint")
	return ab.charge if ab != null else 0.0

func _set_paint_charge(v) -> void:
	_bullet_ability(true, &"bullet_paint").charge = float(v)


func _performance_ability(create: bool):
	for ab in abilities:
		if ab is Abilities.PerformanceScaling:
			return ab
	if not create:
		return null
	var ab := Abilities.PerformanceScaling.new()
	abilities.append(ab)
	return ab

func _get_performance_scaling() -> bool:
	var ab = _performance_ability(false)
	return ab.scaling if ab != null else false

func _set_performance_scaling(v) -> void:
	_performance_ability(true).scaling = bool(v)

func _get_performance_curve() -> Array:
	var ab = _performance_ability(false)
	return ab.curve if ab != null else []

func _set_performance_curve(v) -> void:
	_performance_ability(true).curve = v
