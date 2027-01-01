class_name AssemblyBody
extends RigidBody2D

## 一个连通分量的烘焙产物：单个 RigidBody2D + N 个模块形状。
## 不做多边形并集，同一刚体的多个形状之间不互相碰撞。
## 节点被复用：重烘焙只换形状与质量参数，不新建节点。

const MASS_EPS := 0.0001
## 油漆弹引爆圈的视觉色（DESIGN EW 第 10 条）
const PAINT_COLOR := Color(0.75, 0.55, 0.95, 0.5)
## 材质表（基色 / 贴图）在 `content/data/artifact_materials.json`。
## 用 preload 而不是 class_name：headless 跑起来时新文件还不在全局类缓存里。
const ArtifactMaterialsScript = preload("res://game/prefabs/artifact_materials.gd")
## 地形规则（Δ 档位表等）。用 preload 而非全局类名：headless 首跑时新文件不在类缓存。
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
## 信号场 / RCS 扫描 / 视线判据（EW 补充设计 L1 纯函数层，2026-12-27 冻结版）。
const SignalFieldScript = preload("res://engine/sim/rules/signal_field.gd")
## 玩家自定义键位（改键面板/能力 trigger 共用同一份覆盖表）。
const KeybindsScript = preload("res://engine/sim/input/keybinds.gd")
const RcsScanScript = preload("res://engine/sim/rules/rcs_scan.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
## 首触 Δ 每档对应的高度（DESIGN §766-771 判据，§810 待拍数值）。
## 60px：手工关外圈高地 60=1 档、内圈台地 120=2 档、墙 40 不足 1 档不触发爬坡减速。
## 每档高度（DESIGN §810 待拍，2026-12-21 用户定）：50px。
## 用户要求"180 高差必须当墙挡住"：50 档距下 60→1档 / 120→2档 / 180→3档，
## 三个台阶档位分布与 60 档距完全一致，但 ≥150 的高差全部落入 3 档 = 挡，
## 给"接近但不到 180"的高差留出安全余量（60 档距时 150~179 是 2 档放行）。
const SLOPE_TIER_HEIGHT := 50.0
## 前方探测距离：车心向操控前向探出这段距离查地形高度差。
## 取半个车身长量级——太近车头撞上台地才判（太晚），太远提前太多减速（像撞空气）。
const SLOPE_PROBE_DIST := 56.0
## B6 首触接触采样数：车心 + 车周均布采样点落进层 area 即接触
const TOUCH_SAMPLE_N := 12
## 跌落伤害（B5，DESIGN §786-788/§810 待拍）：每模块基准量（建议 20 HP）
## 与同段冷却（防停在崖边反复蹭）。走 lifecycle.damage 通用口径。
const FALL_DAMAGE_PER_MODULE := 20.0
const FALL_DAMAGE_COOLDOWN := 0.3
## 跌落提示（用户 12-21 定）：跌落结算的同时以车心为圆心放一圈**零伤害**爆炸，
## 复用 DamageNature.explosion 的视觉路径（Fx.blast 圆圈）提示"这次掉血是摔的"。
## dps=0 且 impulse=0：伤害结算、冲击波、炸墙三条路径全部短路——纯视觉，0.5s 自灭。
const FALL_HINT_LIFE := 0.5
const FALL_HINT_COLOR := Color(1.0, 0.85, 0.4, 0.35)
## 手感旋钮：整机质量缩放。模块定义的 mass 是"标称值"，烘焙时统一乘这个系数。
## 抛射体（子弹、炮弹）不缩放——弹道、后坐、伤害都按它们自己的质量标定过。
const MASS_SCALE := 0.6
## 抛射体离原点超过这个距离直接回收（场地半边长约 820）
const CULL_RADIUS := 3000.0
## 调试开关：关掉碰撞伤害（碰撞本身仍然生效，只是不结算伤害）。
## 由 game.gd 的 DEBUG_MODE 在 _ready 里设置；测试期间保护无线模块这类易碎件。
static var collision_damage_enabled := true
const LINEAR_DRAG_K := 0.7
const ANGULAR_GRIP_K := 0.1
const TORQUE_DEADZONE_RATIO := 0.12
const STEER_INPUT_EPS := 0.05
const LOW_SPEED_DEADZONE := 1.5
const LOW_SPIN_DEADZONE := 0.02
## 漂移时线性摩擦与角阻尼同时减半：车会滑出去，且转向更松、更容易甩尾
const DRIFT_FRICTION_SCALE := 0.5

var modules: Array = []
## 联机实体 id：按**创建顺序**发放。两端读同一份关卡、同样的摆场顺序，
## 于是"同一个 id 指同一台车"，快照里只传 id 不用传整棵树。
## 引擎逻辑一律不读它——物理/战斗永远按对象本身走，这个号只在 net/ 下用。
var net_id := 0
static var _net_seq := 0
## 整块染色：多模块装配体统一一个颜色，单模块保留各自的模块配色。
## 目的是一眼看出"贴着的东西到底是一块还是两块"——颜色相同就是同一刚体。
var tint := Color.WHITE
static var _tint_seq := 0
## 控制权：分量内有活跃核心才受控。失控的分量仍然存在（残骸/散件），
## 只是不响应输入、不能主动对接，AI 也不把它当威胁。
var controlled := true
var controller_module = null
## 外部控制源（无线连接）：由无线模块的 peer 派生，不单独存一份状态。
## 它不改变拓扑——不合并、不共享刚体，只把"控制权"从核心换成一条无线链路，
## 所以无核浮动件也能被驱动；链路一断就自然失速飘走。
var remote_host = null
## 支撑：我踩在谁身上（null = 世界）。与 dock / remote_control 并列的第三种关系：
## 不合并刚体、不转移控制权，只继承运动参考系——摩擦按相对速度算（而不是相对世界），
## 于是 Platforms 拖着车跑时车不会"被世界刹停"。
## 由 `_refresh_support` 每帧重算：某个模块的质心落在别人某块可通行模块的多边形内，就算踩上。
var support = null
## 支撑参考点（世界坐标）：**本车质心在甲板上的投影**，不是"某一块模块的质心"。
## 甲板自转时不同位置的甲板速度差是 ω×r，取哪块模块当参考全看遍历顺序，
## 参考点会随车挪动而跳变；用质心（全车唯一、与顺序无关的点）才稳定。
## 平台在这个点的速度含 ω×r，是摩擦参考系与动量反作用的共同着力点。
var _support_point := Vector2.ZERO
## 本刚体哪些模块正踩在支撑上（模块 → true）。蹬地反作用按模块判：
## 只有真踩住的那几个模块才给甲板反作用力，悬空的车尾不会凭空蹬地。
var _on_support := {}
## 当前踩中的支撑面能提供的摩擦下限（`ModuleDef.surface_grip` 的最大值，没踩=0）。
## 摩擦是"接触双方"的属性：只用车自己的抓地，甲板表面就没有任何话语权。
var _support_grip := 0.0
## 场上所有装配体。支撑判定必须问"还有谁"，否则遍历场景树会更贵且不稳定。
static var _all_bodies: Array = []
## 帧级性能埋点（2026-12-29 排查工装）：设 ARTIFACT_NET_DEBUG=1 时按段累计
## µs 到 _prof（key → 累计），perf_frame_probe 结束时读出分布；关闭时全程零开销。
static var _prof: Dictionary = {}
static var _prof_on: bool = OS.get_environment("ARTIFACT_NET_DEBUG") == "1"

func _prof_seg(key: String, t0: int) -> void:
	_prof[key] = float(_prof.get(key, 0.0)) + float(Time.get_ticks_usec() - t0)
## 入侵链路：攻方装配体（由攻方的无线模块对上本体的无线模块建立）。
## 它**不转移控制权**，只给"强夺/入侵读条"提供物理依据——有链路才推得动进度，
## 链路一断（超距 / 任一无线模块被打瘫 / 本体核心没了）就当帧断开。
## 与 peer 的区别：peer 传的是控制量，入侵链路传的是"我要把你的核心弄停"。
##
## 阶段 41：**可以同时有多条**——敌方每个黑客单位各盯本体的一块模块，互不相干。
## 每条 = {by 攻方装配体, target 被指定的模块（空 = 核心）, share 该攻方摊给这条的份额}。
## 份额是"一台车同时打几块"的摊薄系数：不摊的话多开一路等于凭空多一份算力。
## 拔河是"一次有方向的夺取"：攻方在夺 `target`（空 = 核心），守方是它所属的那一组。
## 对攻方来说是进攻、对守方来说就是防守，同一场两种视角。
## 进度不存这里：读条是攻方的事（`game.duels`），本体只负责"链路还成不成立"。
var intrusions: Array = []
var input_frame = null
## 本帧原始帧（控制器给的，未经输入槽解析）。能力读输入一律走 `module_axes`，
## 按模块自己的写入者取默认值——不能直接读 `input_frame`，那是"整块刚体一个帧"的旧口径。
var _raw_frame: InputFrame = null
## 玩家 hub 的鼠标世界坐标（point 信号的默认来源 player.mouse_world）。
## INF = 没注入，实际取 get_global_mouse_position()；探针/无鼠标环境靠它注入。
var mouse_world := Vector2.INF
var friction_authority := 0.0
var angular_authority := 0.0
## 底盘类型：多模块时取**最差**的一档（轮式 0 最差）——过不去的短板由整车承担。
## 由 bake 时汇总模块定义得到，运行时只读。
var chassis: StringName = ModuleDef.CHASSIS_NONE
## 矮障碍通行系数：1 = 平地上（不受影响），0.35 / 0.6 = 正压在矮障碍上。
## 只有"能过"的底盘会小于 1；轮式为 0，它在掩码层就被挡住，永远进不到软减速里。
var low_obstacle_scale := 1.0
## 首触 Δ 档位通过系数（B1，DESIGN §766-771）：0/1/2 档 ×1.0/×0.75/×0.5。
## ≥3 档的"挡"由 B6 碰撞例外负责（引擎挡住不偷油门），系数恒 1.0 不额外减速。
## 与 low_obstacle_scale 同一模式：推力与库仑抓地同乘，稳态速度严格按系数缩放。
var slope_scale := 1.0
## 下坡阻力系数（B4，DESIGN §766-771 表外语义）：下坡永不阻挡，档位只削摩擦
## 不碰推力——车永远能下坡，高差越大越"滑"。平地/上坡恒 1.0。
var downhill_drag := 1.0
## 静态邻差通行判定（2026-12-22 用户定，取代 B6 首触 Δ 制）：
## value = 该通行区域本回合是否被本车挡（true = 例外已收，引擎阻挡）。
## 区域对象是关卡静态数据，作 key 安全；只在判决翻转时动引擎例外。
var _pass_blocked := {}
## 碰撞例外是否已初始化（惰性，首次跑到时对全部高度区域保持例外=默认放行）。
var _terrain_exceptions_ready := false
## 跌落伤害检测（B5）：上一帧车心地形高度；INF = 尚未采样。
var _prev_center_h := INF
## 跌落伤害冷却计时（同段 0.3s）。
var _fall_cd := 0.0
## 矮障碍重叠查询用的临时形状（复用，避免每帧 new）。
var _low_query_shape: ConvexPolygonShape2D = null
var nature = null
## 仿真宿主（ArenaSim）：干扰噪声源从这里枚举（全场干扰机 + EMP 脉冲场）。
## 测试里可以直接给 null——没有宿主就没有外部噪声源，链路照算。
var sim = null

# ---------------------------------------------------------------- 电子战链路（DESIGN §28）
# 本刚体对外那条无线上行链路。只写读数，不消费——消费方（Human 延迟队列、
# 黑客拔河）在后续步骤接，接之前这些值没有任何行为影响。
const LINK_REFRESH := 0.25              # 刷新节流（秒）；建链/断链时立即刷一次
var link_quality: float = 0.0           # 0 = 不走无线或未配对；1 = 满质量
var uplink_latency: float = 0.0         # 毫秒；-1 = 断链
var downlink_latency: float = 0.0       # 毫秒；预留（目前无模块消费）
var _link_t: float = 0.0                # 刷新计时
## 是否被**远端**遥控（舰桥 / 联机客户端 / 配对接管时置位）。
## 延迟只作用于这种端：本车本地驾驶没有这条链路，`uplink_latency` 有值也不生效。
var remote_controlled := false
var lifecycle = null
var bus = null
## 玩家槽位表：默认输入源要沿逻辑树找根核心，再取它绑定的槽位帧。
var players = null

var _baked_nodes: Array = []
var _shape_to_module := {}
var _thrusters: Array = []
var _torque_capacity := 0.0
var _thrusting := false

## 出力控制台（DESIGN §17）：总控与分模块限幅都只是**乘在推力上的系数**，
## 不参与输入解析——所以转向、差速、步态脉冲的形状全部保持原样，
## 玩家拧滑条得到的是"同样的动作，出力小一点"，而不是另一套手感。
## 总控上限。当前 **不开放超载**：滑条只做 0–100% 的限幅，
## "更有力"这条走推进器的**额定推力**（ModuleDef.thrusters[].max_force），
## 不靠乘数把同一台引擎吹到额定之上——额定值才是可校验、可对比的那个数。
const MAX_OUTPUT_SCALE := 1.0
var output_scale := 1.0
## 分模块限幅：key = 模块 uid，value = 0..1。没有登记的模块按 1.0。
var module_output := {}
## 模块开关（DESIGN §25.18）：被关掉的模块**不再响应任何输入口**——油门、转向、开火
## 一律读 0；但模块本身还是"活的"（血量、导电、能被夺取/焊接），只是不听信号了。
## 这是**玩家按出来的动作**（信号面板一行一个 ⏻ / 驻车键一次关全车），
## 不是引擎替谁做的判断：一人开两台时，先把自己那台关掉，WASD 就完全归另一台。
var halted_modules := {}
## 本帧的实际出力比例（0..1）：Σ(amount×max_force) / Σ(max_force)，只统计本帧出力的推进器。
## 满油门前进 = 1.0；只打转向 = 转向喷口的实际比例。油耗按它算。
var _output_fraction := 0.0
## 本帧是否因为油箱见底而整台禁止出力（每帧重算，不落盘）。
var _fuel_starved := false
## 上一帧的出力比例，供控制台/ HUD 读，不受本帧重算顺序影响。
var output_fraction_shown := 0.0

## 漂移状态：双重阈值 + 各自迟滞。
## 进入：速度 > trigger 且 滑移角 > angle_trigger
## 退出：速度 < restable 且 滑移角 < angle_restable
## 只看速度会让"直线高速"也误判成漂移；加上滑移角后，只有真正甩出去才进。
var drifting := false
var drift_trigger := 0.0
var drift_restable := 0.0
var drift_angle_trigger := 0.0
var drift_angle_restable := 0.0
var max_reverse_speed := 0.0
var _net_thrust_dir := Vector2.ZERO
var _reversing := false

## 对接后的短时速度护栏（帧数）。合并会瞬间改写碰撞形状与质心，
## 解算器偶尔会把"新形状与场景的重叠"当成穿透，给整车一个巨大的分离速度。
## 护栏只在合并后的 20 帧内生效，把速度钳回合并前的量级，避免"对接被甩飞并解体"。
var dock_guard_frames := 0
var dock_guard_speed := 0.0
var dock_guard_spin := 0.0


func _ready() -> void:
	gravity_scale = 0.0
	can_sleep = false
	# 联机实体 id：在 ready 里发号（此时场上的创建顺序已经定下来）
	_net_seq += 1
	net_id = _net_seq
	# 材质 UV 会跨过 0 与 1，必须允许平铺，否则模块边缘会拉出一条被钳住的色带。
	texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	collision_layer = Types.LAYER_ARTIFACT
	# LAYER_TERRAIN（B6）：地形高度区域的真实碰撞体。默认靠碰撞例外放行，
	# 首触判决失败时移除例外 → 引擎接管阻挡（见 _refresh_terrain_touch）。
	collision_mask = Types.LAYER_NATURE | Types.LAYER_ARTIFACT | Types.LAYER_TERRAIN
	var mat := PhysicsMaterial.new()
	mat.friction = 0.2
	physics_material_override = mat
	# 撞击伤害需要知道"谁撞了谁、撞在哪个形状上"
	contact_monitor = true
	max_contacts_reported = 8
	body_shape_entered.connect(_on_body_shape_entered)
	body_shape_exited.connect(_on_body_shape_exited)
	if not _all_bodies.has(self):
		_all_bodies.append(self)


func _exit_tree() -> void:
	_all_bodies.erase(self)


## 物理不变量（在 `_integrate_forces` 里执行，那是物理步内唯一能合法写位姿的地方）：
## 任何刚体都不许飞出场地、也不许出现天文数字的速度/角速度。
## 实测：激烈交战时偶尔会有一帧把某台车的 **位置** 直接写到 1e6~1e9 量级，
## 而同一帧速度只有 0.04 px/s——也就是说它不是被冲量推的，是解算/状态同步里的一次异常写入。
## 结果就是玩家"突然飞到角落"、敌人"突然消失"。这里在物理步内把它按上一帧位姿拉回来，
## 位置和速度一起复位，比事后从 `_physics_process` 抢着改 transform 可靠得多。
const PHYS_BOUND := 6000.0
const PHYS_MAX_V := 3000.0
const PHYS_MAX_W := 30.0
var _good_xf := Transform2D.IDENTITY
var _good_valid := false


## 对接护栏：合并后的若干帧把速度/角速度钳在合并前的量级。
## 只在解算器给出异常冲量时起作用，正常驾驶碰不到上限。
func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	var xf: Transform2D = state.transform
	var pos: Vector2 = xf.origin
	var bad: bool = not (pos.is_finite() and is_finite(xf.get_rotation()))
	if not bad and pos.length() > PHYS_BOUND:
		bad = true
	if bad:
		print("[phys] 位姿异常已回退：%s 模块=%d pos=%s → %s v=%s" % [
			(String(modules[0].def.id) if not modules.is_empty() else "?"),
			modules.size(), str(pos),
			str(_good_xf.origin if _good_valid else Vector2.ZERO),
			str(state.linear_velocity)])
		state.transform = _good_xf if _good_valid else Transform2D(0.0, Vector2.ZERO)
		state.linear_velocity = Vector2.ZERO
		state.angular_velocity = 0.0
		return
	_good_xf = xf
	_good_valid = true
	# 速度上限：解算器偶尔会给出远超物理可能的数字，超了先压住，别让它变成位移
	var v: Vector2 = state.linear_velocity
	if v.length() > PHYS_MAX_V:
		state.linear_velocity = v.normalized() * PHYS_MAX_V
	if absf(state.angular_velocity) > PHYS_MAX_W:
		state.angular_velocity = signf(state.angular_velocity) * PHYS_MAX_W
	if dock_guard_frames <= 0:
		return
	dock_guard_frames -= 1
	var dv := state.linear_velocity
	if dock_guard_speed > 0.0 and dv.length() > dock_guard_speed:
		state.linear_velocity = dv.normalized() * dock_guard_speed
	var w := state.angular_velocity
	if dock_guard_spin > 0.0 and absf(w) > dock_guard_spin:
		state.angular_velocity = signf(w) * dock_guard_spin


## 烘焙用的质量：统一缩放，抛射体除外（见 MASS_SCALE）。
func _bake_mass(m) -> float:
	return m.def.mass * (1.0 if m.def.ballistic else MASS_SCALE)


# ---------------------------------------------------------------- 烘焙

func bake(p_modules: Array) -> void:
	var v := linear_velocity
	var w := angular_velocity

	# RCS 形状曲线作废（冻结版裁决③：装配体形状变化 → 完整重扫）。
	_rcs_dirty = true
	modules = p_modules.duplicate()
	modules.sort_custom(func(a, b): return a.uid < b.uid)
	_clear_baked_nodes()
	# 形状被重建，旧的接触登记（形状索引）全部作废；仍在接触的会重新触发 entered
	_crush_contacts.clear()

	var total_mass := 0.0
	var com := Vector2.ZERO
	var inertia_sum := 0.0
	for m in modules:
		total_mass += _bake_mass(m)
		com += m.centroid_local() * _bake_mass(m)
	total_mass = maxf(total_mass, MASS_EPS)
	com /= total_mass
	for m in modules:
		var m_mass := _bake_mass(m)
		inertia_sum += polygon_inertia(m_mass, m.def.polygon)
		var d: float = (m.centroid_local() - com).length()
		inertia_sum += m_mass * d * d

	# 多模块 = 一个颜色（每次烘焙换一种，合并后能立刻看出"已经变成一块了"）；
	# 单模块保留模块自己的配色，和"已绑定"的整块区分开。
	if modules.size() > 1:
		_tint_seq += 1
		tint = Color.from_hsv(fmod(float(_tint_seq) * 0.137, 1.0), 0.5, 0.92)
	else:
		tint = Color.WHITE

	# 弹体不作为被撞目标（弹体互拦走 _tick_interceptions），不建模块代理：
	# 否则弹体掩码含 MODULE_PROXY 时会撞上自己的代理而原地自锁。
	# 判据 = 发射打标（§29.12）：is_ballistic 只由发射路径设置
	# （spawn_component 的 "launch" 提示），不再看模块数据。
	var is_projectile := is_ballistic

	# 形状先建，再写自定义质量属性，否则引擎会按形状重算覆盖。
	for m in modules:
		m.assembly = self
		# 可通行模块：不建形状。它仍然计入质量与惯性、仍然画出来、仍在逻辑树里，
		# 只是物理上没有这一块——车和子弹都能穿过去。
		# 碰撞层是刚体级的，做不到"同一刚体里有的形状挡、有的不挡"，
		# 所以"通行"只能靠"有没有形状"来落。
		# 问**实例**而不是定义：船体墙被打穿后会就地变成地板（§25.11 ③）。
		if not m.is_passable():
			var cs := CollisionShape2D.new()
			var shape := ConvexPolygonShape2D.new()
			# 显式拷贝：形状点必须是模块局部坐标，且不能与 ModuleDef 共用同一份数据
			shape.points = m.def.polygon.duplicate()
			cs.shape = shape
			cs.transform = m.local_xform
			add_child(cs)
			_baked_nodes.append(cs)
			_shape_to_module[cs] = m
			# 逐模块碰撞代理：Godot 的碰撞例外只能加在 CollisionObject2D 上，
			# 同一刚体里两块模块无法各自开关碰撞。每块模块一具独立代理后，
			# 弹体按模块加例外即可实现「只豁免发射器逻辑树上的模块」——
			# 普通炮弹、富尔顿、夺来的炮塔全部走同一条统一路径。
			if not is_projectile:
				var proxy := StaticBody2D.new()
				proxy.collision_layer = Types.LAYER_MODULE_PROXY
				proxy.transform = m.local_xform
				var pcs := CollisionShape2D.new()
				var pshape := ConvexPolygonShape2D.new()
				pshape.points = m.def.polygon.duplicate()
				pcs.shape = pshape
				proxy.add_child(pcs)
				proxy.set_meta("assembly", self)
				proxy.set_meta("module", m)
				add_child(proxy)
				_baked_nodes.append(proxy)
				_module_proxies[m] = proxy
		_add_visual(m)

	mass = total_mass
	# 形状总数：退出接触的回调可能落在下一次烘焙之后，用它挡住越界索引
	_shape_count = 0
	for _oid in get_shape_owners():
		_shape_count += shape_owner_get_shape_count(_oid)
	center_of_mass_mode = RigidBody2D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = com
	inertia = maxf(inertia_sum, 0.001)

	# 逻辑树（connected_by）必须赶在 _rebuild_abilities 之前重建：
	# 能力登记会问 owns_module / signal_source，它们沿 connected_by 上溯。
	_rebuild_connected_by()
	_rebuild_abilities(com)
	# 链路两端都在本刚体上（外部控制器被并进本刚体）时自动失效：
	# 控制源永远派生自"另一块刚体上的某个模块"，同体不算。
	_refresh_control()
	_rebuild_friction()
	_rebuild_drift()
	_rebuild_projectile()
	_prune_overrides()
	_rebuild_chassis()
	_apply_plane()

	# 例外：烘焙/分裂继承动量。形状变了但运动状态不该变。
	linear_velocity = v
	angular_velocity = w
	queue_redraw()
	if bus != null:
		bus.assembly_baked.emit(self)


## 这台装配体的局部包围盒（AABB，所有模块按当前位姿算）。
## 摆放 / 落点判定要"它到底占多大"：外接圆会把空心母舰算成半径 1273 px 的圆，
## 而账本里的包围盒（`PlayerFleet.footprint_box`）在"内容层往车上外挂了模块"之后就不准了。
func local_aabb() -> Rect2:
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for m in modules:
		if m == null or not is_instance_valid(m) or m.def == null:
			continue
		var xf: Transform2D = m.local_xform
		for p in m.def.polygon:
			var q: Vector2 = xf * p
			lo = lo.min(q)
			hi = hi.max(q)
	if not (lo.is_finite() and hi.is_finite()):
		return Rect2()
	return Rect2(lo, hi - lo)


## 接入顺序栈（后进先出）。解除对接必须用它，不能用 uid：
## uid 是模块的创建顺序，与"什么时候接上来的"无关。
## 例如场景里最后生成的散件 uid 最大，但它可能最先被接上，
## 按 uid 挑就会先拆掉最早接入的那块。
var dock_order: Array = []
## 合并历史：每次合并记录"当时并进来的那整组模块"。
## 单模块装配体就是长度为 1 的组，所以解除对接只有一种实现——整组拆出去。
var dock_groups: Array = []
## 每次合并的**发起方**（按了对接键的那台装配体），与 `dock_groups` 一一对应。
## 对接是一份契约：只有发起方能主动解除，被并进来的一方解不开；
## 发起方的核心一旦被 disable，这份契约就锁死了（拆不开，也接不上新的）。
var dock_by: Array = []
## 强制对接 / 捕获的「可夺取候选集合」（scope / frontier）：
## - 强制对接：初始 = [被贴住的那块敌方模块]（D2 起手点不许跳）；
## - EMP 断链：游离树已归我，初始 = 游离树的物理邻接中尚未夺取的节点；
## - 每次夺下一块后，把它物理邻接里仍属敌方的节点补进集合（frontier 推进）。
## 夺取只能从这些候选里选；不在集合里的模块不可选。
var capture_scope: Array = []
## 强制对接 / 捕获的「攻方锚点」：贴住敌方的那块**捕获模块**（seam 的 host_module）。
## §16 D4 夺取胜利时，被夺模块的 connected_by 要挂到这个锚点（不是核心）——
## 这样打爆捕获模块，被夺模块就失锚，按 A4 自愈就近重挂、抢回原主。
var capture_anchor = null
## 载具级能力登记表：[{ability, module}]。推进器、被动、主动技能全部走这一条通道，
## 每次烘焙时按当前活跃模块重建，所以模块解除或打瘫后能力自动失效。
var abilities: Array = []
## 模块固有属性汇总出的基准抓地，能力乘数在此基础上叠加
var _base_friction := 0.0
## 手刹强制漂移标志，由 Handbrake 能力每帧写入
var force_drift := false
## 撞击式：相对速度低于这个值算"蹭"，只让物理弹开。真正的公式在 ImpactRules。
const IMPACT_COOLDOWN_MS := 200
## 撞击时用于取"碰撞前速度"，物理引擎解算完速度就变了
var _prev_velocity := Vector2.ZERO
## 开火噪声：最近一次开火的时间戳（秒，单调时钟）。
## 哨戒雷达在噪声窗口内不需要视线也能发现——"开一枪就暴露"由这一条派生，
## 不是给某把枪写特例：任何 Weapon 开火都会打上这个时间戳。
var last_noise_time := -1000.0


## 开火/撞击发声。窗口长度由探测方决定，这里只记"什么时候响过"。
func mark_noise() -> void:
	last_noise_time = float(Time.get_ticks_msec()) / 1000.0


func is_loud(window: float = 2.0) -> bool:
	return float(Time.get_ticks_msec()) / 1000.0 - last_noise_time < window


## 「静音」：这台装配体**暂时不参与世界**（布场阶段还没放下的主控车、以后的开场过场）。
##
## 为什么放在刚体上而不是调用方：静音要同时改 visible / collision_layer / collision_mask /
## freeze / 速度五个字段，而"解除时必须原样还回去"——以前是调用方（`deploy_place`）各存一份
## 副本，于是"谁改的谁还原"散在内容层，多一个调用方就会互相踩（A 存的值被 B 的还原覆盖）。
## 现在谁来静音都只说一句 `set_dormant(true)`，原值由刚体自己记。
var _dormant := false
var _dormant_saved := {}


## 静音 / 解除。同一档重复调用无副作用。
func set_dormant(on: bool) -> void:
	if on == _dormant:
		return
	_dormant = on
	if on:
		_dormant_saved = {
			"visible": visible, "layer": collision_layer,
			"mask": collision_mask, "freeze": freeze,
		}
		visible = false
		collision_layer = 0
		collision_mask = 0
		linear_velocity = Vector2.ZERO
		angular_velocity = 0.0
		freeze = true
		return
	if _dormant_saved.is_empty():
		return
	visible = bool(_dormant_saved["visible"])
	collision_layer = int(_dormant_saved["layer"])
	collision_mask = int(_dormant_saved["mask"])
	freeze = bool(_dormant_saved["freeze"])
	_dormant_saved = {}


func is_dormant() -> bool:
	return _dormant

## 同一对刚体的撞击冷却，防止弹开再撞被连续结算
var _impact_cooldown := {}
## 待施加的外部冲量（后坐力等），本帧末尾统一 flush
var _pending_impulses: Array = []
## 待结算的撞击。接触回调在物理步内触发，此时不能改拓扑/重烘焙，
## 所以只登记，等下一帧 step_physics 开头统一结算。
var _pending_impacts: Array = []
## 碾压接触：{key: {other, other_module, module}}，由形状接触的进/出回调维护。
## 只登记"本模块边缘压住外部 Artifact"的那些，用于 Crush 能力持续结算。
var _crush_contacts := {}
## 碾压结算冷却，按 (对方, 本模块) 计时：退出重入不会立刻再吃一次
var crush_cooldown := {}

## 抛射体：整块由"靠初速飞行的模块"构成（子弹、炮弹）。
## 它同样是 Artifact，只是不吃抓地摩擦，并多了跳弹/穿透/寿命这些飞行规则。
var is_ballistic := false
## 引信装定表（§29.4，2026-12-31 阶段 4）：能力键 → delay 秒，发射器在
## spawn 时复制进来。弹体上 bullet_ 能力按它武装——缺键 0 = 立即，
## 显式 -1 = 永不执行；到点前完全惯性飞行。普通装配体恒为空。
var bullet_schedule := {}


## 引信武装判定（§29.4）：能力键对应的那份装定到点了没有。tick 循环与
## 测试共用这一个出处——普通装配体恒武装；弹体上缺键 = 0（立即），
## 显式 -1 = 永不，delay 未满 = 完全惯性飞行。
func fuse_armed(key: StringName) -> bool:
	if not is_ballistic:
		return true
	var d: float = float(bullet_schedule.get(key, 0.0))
	return d >= 0.0 and _age >= d
## 抛射体的"己方"判据：这一发子弹不伤**写入者是 ignore_core** 的模块。
## 不豁免整块刚体——强制对接后敌我同体，整块豁免会让焊上来的东西变成无敌。
var ignore_core = null
## 抛射体的**伤害归属**：这一发打出来的伤害算谁的模块（开枪的那一块）。
## 没有它的话，被子弹打中的一方只知道"被一颗弹头撞了"——而弹头在命中那一帧就没了，
## 战果会记到一个已经消失的模块上。只在抛射体上有值，普通装配体为 null（= 算自己）。
var damage_source = null
var projectile_lifetime := 0.0
## 聚合里有曲射弹种（§29.9）：退化直射（剖面指定的榴弹弹种）翻直射后仍保持
## 真空抛体——闭式剖面解按恒速推进，吃阻力会在渐近线内永远走不完。
var has_lob_def := false
## §29.10（阶段 7）：ricochet_limit_deg/speed_keep/damage_scale 与
## pierce_ratio/speed_keep 弹种聚合字段退役——穿透/跳弹从入射几何 × 材质
## 硬度物理推导（ImpactRules.resolve_penetration），不再有弹种字段。
## EMP：命中时给被打的模块累加这么多干扰条，**不结算实体伤害**。
## 与穿透/跳弹互不干扰——干扰看的是"打没打到"，不是"打进去多深"。
var emp_charge := 0.0
## 油漆弹（DESIGN EW 第 10 条）：引爆时在 explode_radius 圈内涂 stealth coating。
var paint_charge := 0.0
## 战斗部聚合（§29.3，2026-12-31 阶段 5）：爆炸参数从弹种聚合而来——
## 能力优先（bullet_detonate），def 旧字段回落（兼容期双轨：旧弹种 JSON
## 还写着 explode_*，未迁移）。引爆读点（_explodes/_spawn_explosion/
## _detonate）只认这里的聚合值，能力/字段谁提供的不再关心。
var explode_radius := 0.0
var explode_dps := 0.0
var explode_lifetime := 0.1
var explode_impulse := 0.0
var _age := 0.0
## 发射车中心高度（车心地表 + chassis_eye），由 CombatService.spawn_bullet 注入。
## -1 = 无发射车（测试直发弹体），回落到旧的炮口取样。
var origin_center_h := -1.0

## 直射弹的**瞄准高度剖面**（2026-12-22 用户定：直射与曲射底层机制完全相同，
## 炮弹都具有高度；差别只在轨迹——曲射是带减速斜抛，直射是带减速直线）。
## 侧视截面：从发射车中心高度 aim_z0 沿直线到瞄准点高度 aim_z1（对地 =
## 瞄准点地表高、对空 = Types.H_SKY），水平距离 aim_dist。弹的高度 =
## aim_z0 + slope × 已飞水平距离——水平速度被空气阻力衰减时竖直分量同步
## 衰减，侧视直线保持是直线。
## -1 = 未指定（测试直发弹体），回落为"从出膛点平飞"（起点高恒定）。
var aim_z0 := -1.0
var aim_z1 := -1.0
var aim_dist := -1.0

## 弹体的连续高度（像素，绝对高度）。不参与 2D 刚体物理，决定四件事：
## 能不能飞越正常墙与地形、什么时候落地/撞面引爆、与别的弹相不相撞
## （Types.INTERCEPT_TOL 高度容差）、会不会从车顶上方飞过。
## 2026-12-22 二定音：AIR 层取消——弹体不再切层，全部按高度结算。
var is_lob := false
var altitude := 0.0
var v_altitude := 0.0
var gravity := 0.0
## 模块碰撞代理：每块非通行模块一具独立 StaticBody2D（见 bake）。
## 承载弹体 vs 该模块的物理接触，使碰撞豁免能落到模块粒度而不是刚体粒度。
var _module_proxies := {}

## 弹体对模块代理的碰撞例外统一账本：key = 代理，value = 还需要的理由集合。
## 出生宽限 / 己方豁免 / 高度飞越 / 穿透四个来源共用这一张表，
## 只有所有理由都撤掉才真正恢复碰撞——避免四套例外互相误删。
var _proxy_exception_reasons: Dictionary = {}


## 接入一个新模块并整体重烘。动量守恒由调用方（BakeService.dock）先算好写回速度。
func add_module(m, local_xform: Transform2D) -> void:
	m.local_xform = local_xform
	modules.append(m)
	m.assembly = self
	dock_order.append(m)
	bake(modules)


## 拆出一个模块并整体重烘。模块对象本身不析构，只解除归属。
func remove_module(m) -> void:
	if not modules.has(m):
		return
	modules.erase(m)
	dock_order.erase(m)
	m.assembly = null
	if not modules.is_empty():
		bake(modules)


func _clear_baked_nodes() -> void:
	for n in _baked_nodes:
		if is_instance_valid(n):
			remove_child(n)
			n.free()
	_baked_nodes.clear()
	_shape_to_module.clear()
	_module_proxies.clear()


## 模块贴图开关（2026-12-10 关掉）。
## 现阶段所有 artifact 一律用**多边形本体**表现：外形就是你堆出来的那块模块，
## 不再用整机贴图遮住拼接关系。地面 / 墙体这类 Nature 仍然保留贴图。
## 想恢复：改 true 并给模块填 `sprite_path`。
const USE_MODULE_SPRITES := false


func _add_visual(m) -> void:
	if not USE_MODULE_SPRITES:
		return
	if m.def.sprite_path == "":
		return
	var tex := load(m.def.sprite_path)
	if tex == null:
		return
	var s := Sprite2D.new()
	s.texture = tex
	s.modulate = tint
	var rot := deg_to_rad(m.def.visual_rotation_deg)
	var tex_size := Vector2(float(tex.get_width()), float(tex.get_height()))
	# 贴图旋转后占据的横向宽度不是原宽：90° 旋转时等于原高。
	# 不做这一步换算，贴图会按错误的基准缩放，明显偏大或偏小。
	var eff_w := absf(tex_size.x * cos(rot)) + absf(tex_size.y * sin(rot))
	if eff_w > 0.0:
		s.scale = Vector2.ONE * (_poly_width(m.def.polygon) / eff_w)
	s.position = m.local_xform.origin
	s.rotation = m.local_xform.get_rotation() + rot
	add_child(s)
	_baked_nodes.append(s)


func _rebuild_friction() -> void:
	var auth := 0.0
	var fallback := 0.0
	for m in modules:
		if m.is_active():
			# 有抓地模块时取最大抓地；一个都没有时用模块声明的兜底摩擦。
			# 悬浮件把兜底写成 0 → 摩擦权威为 0 → 物理层整段跳过摩擦与低速死区。
			auth = maxf(auth, m.def.grip)
			fallback = maxf(fallback, m.def.fallback_grip)
	# 模块固有属性先汇总成基准值
	_base_friction = auth if auth > 0.0 else fallback
	for m in modules:
		if m.is_active():
			_base_friction *= m.def.grip_scale
	_apply_ability_friction()


## 能力对抓地的乘数每帧刷新：悬浮这类"按一下就变"的能力切换后要立刻生效。
func _apply_ability_friction() -> void:
	var scale := 1.0
	for e in abilities:
		# 干扰中的模块不该再贡献抓地乘数（悬浮被打瘫就该掉回地面）
		if not e["module"].is_active():
			continue
		scale *= e["ability"].grip_multiplier(self, e["module"])
	friction_authority = _base_friction * scale
	# 角摩擦同样由摩擦权威提供：转矩 = 力 × 回转半径
	var gyration := sqrt(maxf(inertia, 0.001) / maxf(mass, MASS_EPS))
	# 自转阻尼另走一路：悬浮的平移摩擦为 0，但仍需要一点自转阻尼，
	# 否则转向喷口只能开环控制，永远在瞄准点两边震荡。
	var spin_auth := 0.0
	for m in modules:
		if m.is_active():
			spin_auth = maxf(spin_auth, m.def.spin_grip)
	angular_authority = (friction_authority + spin_auth * scale) * gyration * ANGULAR_GRIP_K


## 统一收集能力：推进器规格也作为一种能力登记，和被动/主动技能走同一条通道。
##
## **测试专用**：`TEST_FAKE_CONTROLLER` 允许无核刚体把第一块模块当成控制核心。
## 正式规则是"没有核 = 没有控制源"，绝不能自动指认——否则"打断连接后失控"会变成
## "看模块数组顺序"。测试场里真需要控制核心的件，请显式写 `asm.controller_module = ...`。
const TEST_FAKE_CONTROLLER := false

func _rebuild_abilities(com: Vector2) -> void:
	abilities.clear()
	_thrusters.clear()
	_torque_capacity = 0.0
	if TEST_FAKE_CONTROLLER and controller_module == null and modules.size() > 0:
		controller_module = modules[0]
	for m in modules:
		# 注册闸 = is_online（不认玩家开关）：关掉的干扰机要能用 J 重开，
		# 能力条目必须在（出力闸在 tick/输入口那边）。被 EMP 打满/归属别人的照旧不放行。
		if not m.is_online():
			continue
		# 归属别人的模块（强制焊上来的敌方件）不吃本车输入：
		# 推进器与武器、被动一律不登记。放行的只有"自带动力源"的能力——
		# 它还在按自己核心的意志挣扎，这正是"没被制服"和"已制服"的区别。
		var mine: bool = owns_module(m)
		# **弹体白名单闸**（§29.3，2026-12-31 阶段 4）：弹体装配体上只自动执行
		# `bullet_` 前缀能力（bullet_key() 以 bullet_ 开头），非前缀一律不登记
		# ——过去靠"弹体没核、没人接输入"的巧合，现在是机制。推进器同理：
		# 弹体的动力要素将来由 bullet_rocket 表达，不认 thrusters 规格。
		# 普通载具不受影响（is_ballistic 恒 false）。
		var bullet_whitelist: bool = is_ballistic
		# 推进器：§29.27 S3 起 specs 归 Thruster 能力，模块定义里直接带着它，
		# 下面 for a in m.def.abilities 那条路会登记一次。这里只给"没有 Thruster
		# 能力却仍有 specs"的旧件合成兜底（绝不能双重登记，否则推力翻倍）。
		# **按写入者登记**，不按"本刚体自己的核心"：被夺到别人树上的模块照样出力，
		# 力加在它所在的刚体上（物理），驱动量取写入者那一侧的帧（逻辑）。
		# 没有写入者的游离件仍然不登记——没有主人就没有油门。
		if not m.def.thrusters.is_empty() and not bullet_whitelist \
				and (mine or signal_source(m) != null) \
				and ModuleAbility.first_of(m.def, Abilities.Thruster) == null:
			if m.def._thruster_ability == null:
				var ta := Abilities.Thruster.new()
				ta.specs = m.def.thrusters
				m.def._thruster_ability = ta
			abilities.append({"ability": m.def._thruster_ability, "module": m})
		for a in m.def.abilities:
			# 弹体白名单（§29.3）：非 bullet_ 前缀能力在弹体上不登记。
			if bullet_whitelist and not String(a.bullet_key()).begins_with("bullet_"):
				continue
			if not mine and not a.self_driven \
					and not (a is Abilities.Thruster and signal_source(m) != null):
				continue
			abilities.append({"ability": a, "module": m})
		# 船体墙的 Contain 代理（§25.11 ④）：登记的是**被装那件自己的能力**，
		# 能力求值时拿到它自己（位姿已同步到宿主）。被装件不进 modules，
		# 所以这里不登记它就等于"槽位装了炮却不响"。
		# 弹体同样不吃代理（白名单闸）。
		if mine and not bullet_whitelist:
			for e in m.proxy_abilities():
				abilities.append(e)

	for e in abilities:
		# 执行器类型标（§29.28）：蹬地反作用按执行器判，不是按模块底盘 flag——
		# 同一模块上步行执行器的推力蹬地，喷口推力不蹬，各执行器各自正常工作。
		var at: StringName = e["ability"].act_type if e["ability"] is Abilities.Thruster else &""
		for spec in e["ability"].collect_thrusters(self, e["module"]):
			var m = e["module"]
			var point: Vector2 = m.local_xform * spec.offset
			# 全局作用域：受力点整体挪到装配体质心，与模块挂在哪儿无关。
			# 这样整机配重变化（比如车头接了把重枪）不会让平移变成甩尾。
			if spec.scope == Types.Scope.ASSEMBLY:
				point = com
			var dir: Vector2 = m.local_xform.basis_xform(spec.direction).normalized()
			_thrusters.append({"module": m, "spec": spec, "point": point, "dir": dir,
				"act_type": at})
			_torque_capacity += absf((point - com).cross(dir * spec.max_force))
	_torque_capacity *= 0.5


## 触发所有能力中监听该按键的那些，返回生效数量。
## 闸是 **is_online**（state 活着且未被 EMP 打满），不是 is_active：
## 玩家关掉的模块（halted）仍要接键——否则关掉的干扰机连 J 都重开不了。
## 关掉该拦的是出力（各能力自己走输入口/tick 闸），不是触发。
func try_abilities(key: int) -> int:
	var n := 0
	for e in abilities:
		if not e["module"].is_online():
			continue
		if e["ability"].trigger(self, e["module"], key):
			n += 1
	return n


## 改键面板用：本车所有监听键盘的能力清单。
## [{module, ability, default_key, current_key}]——current_key 已含玩家覆盖。
func triggerable_abilities() -> Array:
	var out: Array = []
	for e in abilities:
		var dk: int = e["ability"].listens_key(e["module"])
		if dk <= 0:
			continue
		out.append({"module": e["module"], "ability": e["ability"],
			"default_key": dk,
			"current_key": KeybindsScript.key_of(e["module"].def.id, dk)})
	return out


## 世界点击派发给会选目标的能力（雷达）。hit 是点中的模块，点空白为 null。
## 返回 true 表示这次点击被消费（雷达的锁定状态可能变了，也可能本来就是这状态）。
func handle_click(hit) -> bool:
	var used := false
	for e in abilities:
		if not e["module"].is_active():
			continue
		if e["ability"].on_click(self, e["module"], hit):
			used = true
	return used


## 世界点击派发给会接收指挥命令的能力（指挥点）。坐标是世界系，不做隐式转换。
func handle_command_click(world_point: Vector2) -> bool:
	var used := false
	for e in abilities:
		if e["ability"].on_command_click(self, e["module"], world_point):
			used = true
	return used


func refresh_after_damage() -> void:
	bake(modules)


## 出生豁免：与"发射者那一台"的碰撞例外——见 `CombatService.spawn_bullet()`。
## 出生宽限：与某个刚体的碰撞例外，直到本弹体飞出该刚体的轮廓才解除。
## 用在"炮口埋在自家车体里"的弹体上——见 CombatService.spawn_bullet()。
## 语义上这条政策是：**武器有意不瞄准自己的模块，那就连碰撞也不发生**；
## 飞出车体之后立刻恢复普通碰撞与伤害规则（同核心的其它刚体由
## `_resolve_impacts` 的己方判据在首次接触时补豁免）。
var _birth_exceptions: Array = []
## 出生宽限实际加上例外的模块代理（key = 发射体，value = 代理数组）。
var _birth_proxy_exceptions: Dictionary = {}


## 单一例外入口：按「理由」登记/撤销某个模块代理的碰撞例外。
## 多个来源同时要求豁免时只加一次引擎例外，最后一个理由撤掉时才恢复碰撞。
func _set_proxy_exception(proxy, reason: String, want: bool) -> void:
	if not is_instance_valid(proxy):
		return
	var reasons: Array = _proxy_exception_reasons.get(proxy, [])
	if want:
		if not reasons.has(reason):
			reasons.append(reason)
			_proxy_exception_reasons[proxy] = reasons
			if reasons.size() == 1:
				add_collision_exception_with(proxy)
	elif reasons.has(reason):
		reasons.erase(reason)
		if reasons.is_empty():
			_proxy_exception_reasons.erase(proxy)
			remove_collision_exception_with(proxy)


## 给目标装配体上 `core` 逻辑树内的模块代理加碰撞例外，返回实际加上的代理。
## `core == null` 时豁免该刚体全部模块代理。所有弹体 / 导弹分离共用这一条路径。
func add_proxy_exceptions(b, core = null) -> Array:
	var proxies: Array = []
	if b == null or not is_instance_valid(b) or not (b is AssemblyBody):
		return proxies
	var bm: AssemblyBody = b
	for m in bm.modules:
		if core != null and bm.signal_source(m) != core:
			continue
		var proxy = bm._module_proxies.get(m, null)
		if is_instance_valid(proxy):
			_set_proxy_exception(proxy, "source", true)
			proxies.append(proxy)
	return proxies


## 出生宽限：只与发射器逻辑树上的**模块代理**加碰撞例外，飞出轮廓后解除。
## `owner_core` 是这一发子弹的写入者：被夺的炮与原车同体时，只豁免归我逻辑树的
## 模块，原车其余模块从第一帧起就能打中（打它自己）。所有弹头统一走这条路径。
func release_exception_when_clear(b, owner_core = null) -> void:
	if b == null or not is_instance_valid(b):
		return
	var proxies := add_proxy_exceptions(b, owner_core)
	# 记下属于哪一台发射体，飞出轮廓时只撤这些代理的 "source" 理由
	_birth_exceptions.append(b)
	_birth_proxy_exceptions[b] = proxies


## 本刚体轮廓的最大半径（到质心/原点最远的顶点），用于判断"弹体是否已经飞出去"。
func clearance_radius() -> float:
	var r := 0.0
	for m in modules:
		var d: float = m.local_xform.origin.length()
		var pr := 0.0
		for p in m.def.polygon:
			pr = maxf(pr, p.length())
		r = maxf(r, d + pr)
	return r


func _tick_birth_exceptions() -> void:
	if _birth_exceptions.is_empty():
		return
	var keep: Array = []
	for b in _birth_exceptions:
		if not is_instance_valid(b):
			_birth_proxy_exceptions.erase(b)
			continue
		# 留一点余量，避免在轮廓边缘反复进出
		if global_position.distance_to(b.global_position) > b.clearance_radius() + 8.0:
			for proxy in _birth_proxy_exceptions.get(b, []):
				_set_proxy_exception(proxy, "source", false)
			_birth_proxy_exceptions.erase(b)
		else:
			keep.append(b)
	_birth_exceptions = keep


## 分量内是否还有活跃核心（控制权的判据）。
func has_active_core() -> bool:
	for m in modules:
		if m.has_active_core():
			return true
	return false


## 本分量的控制核心：优先登记的 controller（控制器绑定的那一颗），
## 否则退到第一颗活核心。核心是拓扑的一部分——只要它活着，"同一连通分量的模块由它写"
## 就成立，不要求它被登记成 controller（战场上很多 AI 车只摆了核心、没接玩家输入）。
func control_core():
	if is_instance_valid(controller_module) and controller_module.def.is_core and controller_module.is_live():
		return controller_module
	for m in modules:
		if m.def.is_core and m.is_live():
			return m
	return null


## 归属权（= "这块模块的信号能由谁写"）：**由拓扑推导，不是存储字段**。
## 唯一判据是 `owner_root`：沿 `connected_by` 上溯、逐边校验导电（§16 F4）。
## 核心模块自己是信号源；普通模块上溯到活核心就是它的写入者；
## 无父 / 断链（EMP 打满 = 不导电 = 断）返回 null → 游离件可自由对接。
func signal_source(m):
	if not is_instance_valid(m) or not modules.has(m):
		return null
	if m.def.is_core:
		return m
	return owner_root(m)


## 开火豁免包：`{body, core}`，己方 = **这门武器自己的写入者**，不是整块刚体的控制核心。
## 夺过来的炮挂在玩家的逻辑树上、物理上却仍与敌车同体；若按刚体核心豁免，
## 原车那些"不归我"的模块会被当成己方而完全免疫（现象是"夺了炮却打不动原车"）。
## `module` 顺带把"开枪的是哪一块"交出去：弹体命中时它就是这份伤害的归属（`damage_source`）。
func fire_ignore(m) -> Dictionary:
	var c = signal_source(m)
	if c == null:
		c = control_core()
	return {"body": self, "core": c, "module": m}


## 这一下伤害算谁的模块。抛射体把开枪的那一块记在 `damage_source` 上，
## 所以战果归枪不归弹头；普通接触（不需要归属）直接返回接触的那一块自己。
func striker_of(m):
	if damage_source != null and is_instance_valid(damage_source):
		return damage_source
	return m


## 沿 connected_by 上溯，找到这块模块的根核心（主人）。导电边才会被穿过：
## 走到活核心返回它；走到无父 / 断链返回 null（无写入者）。
func owner_root(m):
	if m == null or not is_instance_valid(m):
		return null
	var cur = m
	var guard := 0
	while guard < 256:
		guard += 1
		if cur.def.is_core and cur.is_live():
			return cur
		var p = cur.connected_by
		if p == null or not is_instance_valid(p):
			return null
		if not conducts(cur, p):
			return null
		cur = p
	return null


# ---------------------------------------------------------------- 敌我识别（IFF，用户 2026-12-19 定）
#
# 规则原话：「NPC 会不会攻击一台装配体，看它是否**含有**一块模块，满足：
#   该模块所属逻辑链路的根模块 Parent = 根模块自身，且那个根模块的 IFF 是敌对。」
#
# 落地：本仓库的根不自引用（RefCounted 自引用会泄漏），根 = `connected_by` 为空的模块，
# 所以"根模块 Parent = 自己"就是"沿 connected_by 上溯到顶"。上溯必须逐边导电，
# 与 `owner_root` 同一条路——这样无线僚机的根会跨刚体落到遥控端的核心上。
# 只有核心带 IFF（`ArtifactModule.iff()`），无核装配体因此恒中立。

## 一块模块所属逻辑链路的根（沿 connected_by 上溯，穿导电边）。
## 返回的模块就是"Parent = 自己"的那个：活核，或断链后的游离根（无线模块 / 散件 / 残骸）。
static func chain_root(m):
	if m == null or not is_instance_valid(m):
		return null
	var cur = m
	var guard := 0
	while guard < 256:
		guard += 1
		var p = cur.connected_by
		if p == null or not is_instance_valid(p):
			return cur
		var a = cur.assembly
		# 边不导电（EMP 打断 / 无线超距 / 父已失效）= 链在这里断，它自己就是根。
		if a == null or not a.conducts(cur, p):
			return cur
		cur = p
	return cur


## 一块模块的 IFF：所属链路根是活核 → 它的阵营；否则中立（无主）。
## 无线僚机因此自动继承遥控端核心的 IFF——链路本身就是它的根。
static func iff_of(m) -> int:
	var r = chain_root(m)
	return r.iff() if is_instance_valid(r) else Types.Faction.NEUTRAL


## 本体自称的 IFF（"我是哪边"）：有控制核心就取它；无核无人机取链路上游的根。
## NPC 的追击 AI 用它当"我方"去筛目标。
func own_iff() -> int:
	var c = control_core()
	if c != null:
		return c.iff()
	for m in modules:
		if m.is_live():
			return iff_of(m)
	return Types.Faction.NEUTRAL


## 本体是否与给定 IFF 敌对：本体内**任一块**模块的链路根是活核、且与 `mine` 敌对。
## 无核装配体（纯无人机没配对、散件、残骸）= 没有 IFF = 谁都恨不起来。
func is_hostile_to(mine: int) -> bool:
	for m in modules:
		if not m.is_live():
			continue
		if Types.hostile(iff_of(m), mine):
			return true
	return false




## 逻辑边 u → p 是否导电（§16.2）：两端都没被 EMP 打满，且物理上还连通。
## 同刚体 = 同一物理分量（一块 RigidBody2D 就是一个分量）直接导通；
## 跨刚体 = 活着的无线配对（双向 peer 互指、在半径内）。
func conducts(u, p) -> bool:
	if u == null or p == null or not is_instance_valid(u) or not is_instance_valid(p):
		return false
	# 导电看「在线」不看「在工作」：§25.18 关掉的模块停摆但**仍导电**（is_online
	# 不认 halted）——否则串行链里关中段件会把玩家自己的逻辑树拦成两截。
	if not u.is_online() or not p.is_online():
		return false
	if u.assembly == p.assembly:
		return true
	if _wireless_edge_live(u, p):
		return true
	# 跨刚体入侵边（远程夺取 / 入侵链路）：双方装配体之间存在活入侵关系即导电。
	if is_instance_valid(u.assembly) and is_instance_valid(p.assembly):
		return u.assembly.has_intrusion_from(p.assembly) or p.assembly.has_intrusion_from(u.assembly)
	return false


## 跨刚体的无线边：两端都是无线模块、双向 peer 互指、且在半径内。



## 跨刚体的无线边：两端都是无线模块、双向 peer 互指、且在半径内。
func _wireless_edge_live(a, b) -> bool:
	if ModuleAbility.param_value(a.def, "bank_size") <= 0 or ModuleAbility.param_value(b.def, "bank_size") <= 0:
		return false
	if a.get_state(&"peer", null) != b:
		return false
	if b.get_state(&"peer", null) != a:
		return false
	return wireless_in_range(a, b)


## 物理连接图（links）变了之后，只重建逻辑树（connected_by），不重烘焙形状/质量。
## 场景装配专用：`spawn_component` 先 bake（此刻 links 还是空的），调用方再手动 `link` 边；
## 不补这一次重建，非核心模块的 connected_by 就停在 null → owner_root 上溯不到核心，
## 悬停标签误报「无写入者」。



## 物理连接图（links）变了之后，只重建逻辑树（connected_by），不重烘焙形状/质量。
## 场景装配专用：`spawn_component` 先 bake（此刻 links 还是空的），调用方再手动 `link` 边；
## 不补这一次重建，非核心模块的 connected_by 就停在 null → owner_root 上溯不到核心，
## 悬停标签误报「无写入者」。
func refresh_links() -> void:
	_rebuild_connected_by()


## §28.3 + 冻结版：链路读数的**写入侧**。0.25s 节流（LINK_REFRESH）；
## 建链/断链事件把 _link_t 顶满 → 下一个物理帧立即刷（"建链立即一次"口径）。
## 只写读数不消费——消费方（Human 延迟队列 signal_delay_unit、黑客拔河）已就位。
func _refresh_wireless_links(delta: float) -> void:
	if _link_t < LINK_REFRESH:
		_link_t += delta
		if _link_t < LINK_REFRESH:
			return
	_link_t = 0.0
	_refresh_link_now()


## 立即重算一次上行星链路（节流到期 / 建链 / 断链共用同一份）。
func _refresh_link_now() -> void:
	var m = _uplink_module()
	if m == null:
		# 不走无线：quality=0、latency=0。本地驾驶没有这条链路，控制器不读（§28.4）。
		link_quality = 0.0
		uplink_latency = 0.0
		return
	var peer = m.get_state(&"peer", null)
	var pa := module_world_position(m)
	var pb: Vector2 = module_world_position(peer)
	# §28.3：d0 = 无线量程的一半当"半功率半径"（两端限量程取较小值，与配对判定同口径）。
	var d0 := maxf(_pair_range_limit(m, peer), 1.0) * 0.5
	# 遮挡两档（§28.3）：被墙/地形挡 0.35。视线判据与感知共用（两端按车高看）。
	var occ := SignalFieldScript.OCCLUSION_CLEAR
	if nature != null and not VisibilityScript.los_ok(nature, pa, pb,
			TerrainRulesScript.EYE_H, TerrainRulesScript.EYE_H):
		occ = SignalFieldScript.OCCLUSION_BLOCKED
	# 发射端取两端较小值：链路质量受最弱发射端限制（§28.3 未细分，此为保守口径）。
	var s_raw := SignalFieldScript.signal_strength(
		minf(ModuleAbility.param_value(m.def, "tx_power"), ModuleAbility.param_value(peer.def, "tx_power")), pa.distance_to(pb), d0, occ)
	# 干扰 = 全场噪声源（干扰机模块 + EMP 脉冲场，§28.5 同一份场）；
	# 抗干扰取两端较小值——一端听不见就等于这条链路不通（§28.7）。
	var jam := _jam_at(pa, ModuleAbility.param_value(m.def, "jam_resist"), ModuleAbility.param_value(peer.def, "jam_resist"))
	link_quality = SignalFieldScript.quality(s_raw, jam)
	uplink_latency = SignalFieldScript.latency(link_quality)


## 本装配体的上行星链路模块：无线配对、对端有核、在量程内（与 _link_host 同判据）。
## 返回 null = 本端不走无线（本地驾驶没有链路，§28.4）。
func _uplink_module():
	for m in modules:
		if not m.is_active() or ModuleAbility.param_value(m.def, "bank_size") <= 0:
			continue
		var peer = m.get_state(&"peer", null)
		if not is_instance_valid(peer) or peer.state != Types.State.ACTIVE:
			continue
		var other = peer.assembly
		if other == null or other == self:
			continue
		if not other.has_active_core():
			continue
		if not wireless_in_range(m, peer):
			continue
		return m
	return null


## 位置 pa 处的干扰噪声总量（§28.3 第二行 + §28.5 EMP 脉冲场，同一份场叠加）。
## 干扰机是"常开 + 耗能"（§28.4）：只认活着的 jam_power 模块；断油停扰由
## 模块 is_active 承接（油尽 = 模块不活跃），不在这里另查燃料。
## 2026-12-27 定稿：干扰场是**全局的，含本车自己的干扰机**——自己压自己，
## 双刃剑。攻方带着干扰机入侵，自家噪声源贴脸（d≈0）反噬比敌方远距离干扰
## 更狠；干扰机制上无解，攻方反制只有靠近拉信号或加大功率（与现实物理一致）。
## 开干扰机因此是**防守行为**：守方开它压无线的攻方，守方自己走有线不吃。
func _jam_at(pa: Vector2, resist_a: float, resist_b: float) -> float:
	var sources: Array = []
	if sim != null and is_instance_valid(sim):
		# 断油停扰按**干扰机宿主**的油箱算（§28.4）：那台车油箱见底 = 它的干扰机熄火。
		for other in sim.assemblies:
			if not is_instance_valid(other):
				continue
			# 宿主断油（且真带油箱）→ 它的干扰机全部熄火，油耗与噪声一起消失。
			if other.has_fuel_tank() and other.fuel_left() <= 0.0:
				continue
			for m2 in other.modules:
				if not m2.is_active() or ModuleAbility.param_value(m2.def, "jam_power") <= 0.0:
					continue
				# 分模块出力限幅读**干扰机宿主**的那一份（出力控制台滑条只写玩家车，
				# 敌车默认全开）。EMP 脉冲场不受限幅——那是环境噪声，不是某台干扰机。
				var lim := clampf(float(other.module_output.get(int(m2.uid), 1.0)),
					0.0, MAX_OUTPUT_SCALE)
				sources.append({"power": ModuleAbility.param_value(m2.def, "jam_power") * lim,
					"dist": pa.distance_to(other.module_world_position(m2)),
					"d0": SignalFieldScript.JAM_D0})
		# EMP 脉冲场：宿主登记的短时噪声源（ttl 由宿主推进，§28.5 脉冲形状）。
		for p in sim.ew_pulses:
			sources.append({"power": p["power"],
				"dist": pa.distance_to(p["pos"]), "d0": p["d0"]})
	return SignalFieldScript.jam_noise(sources, minf(resist_a, resist_b))


## 攻方链路质量（§28.8 + 补充设计第 7 条裁决补充，L3-1 接线）：
## 本车作为**入侵发起端**对 other 的无线链路质量——与 _refresh_link_now 同一条公式、
## 同一份噪声场，只是**不要求 peer 配对**（入侵链路不是配对，§28.8 原口径）。
## 发射端 = 第一块活的无线/黑客模块（黑客是加强版无线，同表）；没有 → 0（没有发射端）。
## other == self = 物理通道（目标焊在本体上）→ 恒 1，不吃无线衰减。
## 跳板链（B3/D2′）按对目标车的直连无线口径算：同一对射频、同一份衰减。
func link_quality_to(other) -> float:
	if other == null:
		return 0.0
	if other == self:
		return 1.0
	var m = null
	for mod in modules:
		if mod.is_active() and ModuleAbility.param_value(mod.def, "bank_size") > 0:
			m = mod
			break
	if m == null:
		return 0.0
	var pa := module_world_position(m)
	var pb: Vector2 = other.global_transform * other.center_of_mass
	# §28.3：发起端无线量程的一半当半功率半径（与配对链路同口径）。
	var d0 := maxf(ModuleAbility.param_value(m.def, "wireless_range"), 1.0) * 0.5
	var occ := SignalFieldScript.OCCLUSION_CLEAR
	if nature != null and not VisibilityScript.los_ok(nature, pa, pb,
			TerrainRulesScript.EYE_H, TerrainRulesScript.EYE_H):
		occ = SignalFieldScript.OCCLUSION_BLOCKED
	var s_raw := SignalFieldScript.signal_strength(
		ModuleAbility.param_value(m.def, "tx_power"), pa.distance_to(pb), d0, occ)
	var jam := _jam_at(pa, ModuleAbility.param_value(m.def, "jam_resist"), ModuleAbility.param_value(m.def, "jam_resist"))
	return SignalFieldScript.quality(s_raw, jam)


# ---- EW 雷达回波（补充设计第 4/5/6/7 条，L3-2 接线）----

## 本车作为雷达，对目标车的回波读数：{"r" 误差圆半径, "lost" 是否视同看不见}。
##   照射路径：RADAR_TX × 遮挡 ÷ d² × 目标RCS(按方位角，第 6 条定稿公式)；
##   侦听路径：目标最强 active_signal ÷ d²（隐身挡不住发射机，第 6/7 条）；
##   干扰在接收端扣减：(1 - jam) 乘进总效应（第 4 条「还要受干扰影响」）；
##   误差圆 r = error_radius(E_eff, map_area)，r 触顶 = 盖住半张地图 = 失锁（第 5 条）。
## home-on-jam（第 7 条）不写特例：干扰机 active_signal 最强，侦听路径数值自然涌现。
## 纯读数不改状态；nature/sim 缺省时按无遮挡、默认地图面积（测试兜底）。
func echo_at(target, from: Vector2, jam_resist: float) -> Dictionary:
	var tp: Vector2 = target.global_transform * target.center_of_mass
	var d := maxf(from.distance_to(tp), 1.0)
	# 视野环初值缓存（2026-12-31 用户定案「雷达=视野×2，复用视野初值，不各自
	# 扫」）：没有 view 喂环的场合（headless 测试）get() 返回 null，全部回落
	# 真算，行为与旧版一致。
	var ring = null
	if sim != null and is_instance_valid(sim):
		ring = sim.get("vision_ring")
	# 雷达射程 = 视野半径 × 2：超出即视同看不见（第 5 条失锁口径），
	# 也给雷达一个清晰的射程语义并封顶远距回波成本。
	if ring != null and ring.usable(from) and d > ring.radius * 2.0:
		return {"r": 0.0, "lost": true}
	# 遮挡两档（§28.3，与链路刷新同一视线判据；两端按各自车高）：
	# **先查视野环初值**（黑幕环已算过"这个方向能看多远"，雷达不重扫）；
	# 初值不置信（-1：未回灌/过期/眼位漂移/贴着可见边界）才回落单射线真算
	# ——这就是"复用初值 + 修正"的那层修正。
	var occ := SignalFieldScript.OCCLUSION_CLEAR
	var verdict := -1
	if ring != null:
		verdict = ring.occlusion(from, tp)
	if verdict < 0:
		if nature != null and not VisibilityScript.los_ok(nature, from, tp,
				TerrainRulesScript.chassis_eye(chassis),
				TerrainRulesScript.chassis_eye(target.chassis)):
			occ = SignalFieldScript.OCCLUSION_BLOCKED
	elif verdict == 0:
		occ = SignalFieldScript.OCCLUSION_BLOCKED
	var aspect: float = (tp - from).angle() - target.rotation
	var e := SignalFieldScript.detect_effect(
		SignalFieldScript.RADAR_TX * occ, d, target.rcs_at(aspect))
	# 侦听：目标侧最强的主动信号（开机雷达 / 干扰机；静默目标 0）。
	var sig := 0.0
	for m2 in target.modules:
		if m2.is_active() and float(ModuleAbility.param_value(m2.def, "active_signal")) > sig:
			sig = float(ModuleAbility.param_value(m2.def, "active_signal"))
	e += SignalFieldScript.listen_effect(sig, d)
	# 干扰在接收端（雷达侧）：抗干扰用雷达自己的 jam_resist（调用方传入）。
	var jam := _jam_at(from, jam_resist, jam_resist)
	var e_eff := e * (1.0 - minf(jam, 1.0))
	var area: float = SignalFieldScript.DEFAULT_MAP_AREA
	if sim != null and is_instance_valid(sim):
		area = sim.map_area
	var r := SignalFieldScript.error_radius(e_eff, area)
	return {"r": r, "lost": SignalFieldScript.is_lost(r, area)}


## 重烘焙时重建本刚体内部的逻辑树（connected_by）。
## 显式逻辑边（跨刚体无线边 B3 / 跨树夺取边 D4）是"事件写入"的事实，重建时保留；
## 只有"物理邻接推导的默认边"（含失效让位 D9）才重算。
## 树按物理邻接（links）做**多源 BFS**（链式，非星形）：每颗活核心是各自那棵树的根，
## 每块模块被离它最近的核心划走（Voronoi），强制对接的 seam 边自然在领地中间切断（B2）。



## 重烘焙时重建本刚体内部的逻辑树（connected_by）。
## 显式逻辑边（跨刚体无线边 B3 / 跨树夺取边 D4）是"事件写入"的事实，重建时保留；
## 只有"物理邻接推导的默认边"（含失效让位 D9）才重算。
## 树按物理邻接（links）做**多源 BFS**（链式，非星形）：每颗活核心是各自那棵树的根，
## 每块模块被离它最近的核心划走（Voronoi），强制对接的 seam 边自然在领地中间切断（B2）。
func _rebuild_connected_by() -> void:
	# 物理根：活跃核心们；无核时无线模块（否则首块活模块）为游离根。
	var roots: Array = []
	for m in modules:
		if m.def.is_core and m.is_live():
			roots.append(m)
	var free_root = null
	if roots.is_empty():
		free_root = wireless_module()
		if free_root == null:
			for m in modules:
				if m.is_live():
					free_root = m
					break
		if free_root != null:
			roots = [free_root]

	# 物理根 map：每个模块沿 links 能到达的最近根（多源 BFS 领地划分）。
	var phys_root := {}
	if not roots.is_empty():
		var q: Array = []
		for r in roots:
			phys_root[r] = r
			q.append(r)
		while not q.is_empty():
			var cur = q.pop_front()
			for wr in cur.links:
				var n = wr.get_ref()
				if n == null or phys_root.has(n):
					continue
				if n.def.is_core:
					continue
				phys_root[n] = phys_root[cur]
				q.append(n)

	# 保留显式边（跨刚体 / 跨物理根），清掉物理默认边。
	for m in modules:
		var p = m.connected_by
		if p == null or not is_instance_valid(p):
			continue
		# 显式边只认两种「跨刚体活边」：无线配对（B3）与入侵（D4 无线夺取）。
		# 同刚体则认「跨物理根」（强制对接 seam / 夺取）。
		# undock 残留的夺取边（父在另一刚体，但既非无线也非入侵）必须失效，
		# 交给 _span_chain 就近重挂（D8/A4 自愈）。
		var explicit := false
		if p.assembly != null and p.assembly != self:
			explicit = _wireless_edge_live(m, p)
			if not explicit and is_instance_valid(p.assembly):
				# 夺取边看**关系还在不在**（结构），不看它还 live 不 live：
				# 被攻方核心被打掉（D6 攻根）时已经夺下的模块必须继续挂在攻方模块下，
				# 否则攻根会顺手把之前夺到的两颗也一起吐回去。
				explicit = intrusion_from(p.assembly) != null or p.assembly.intrusion_from(self) != null
		elif phys_root.has(p) and phys_root.has(m) and phys_root[p] != phys_root[m]:
			explicit = true
		if not explicit:
			m.connected_by = null

	_span_chain(roots)


## 多源 BFS：所有根同时逐层扩展，给每块模块建链式 connected_by。
## 已有显式边（跨树夺取 / 跨刚体无线）的模块不覆盖其 connected_by，只继续向下扩展。
## D9 失效让位：WRECK/DISABLED 模块退出逻辑树（parent = null），children 改挂 grandparent。
## EMP（offline）不写 null——connected_by 照旧，导电性由 conducts() 现算（jam 满 → 断）。



## 多源 BFS：所有根同时逐层扩展，给每块模块建链式 connected_by。
## 已有显式边（跨树夺取 / 跨刚体无线）的模块不覆盖其 connected_by，只继续向下扩展。
## D9 失效让位：WRECK/DISABLED 模块退出逻辑树（parent = null），children 改挂 grandparent。
## EMP（offline）不写 null——connected_by 照旧，导电性由 conducts() 现算（jam 满 → 断）。
func _span_chain(roots: Array) -> void:
	var assigned := {}
	var q: Array = []
	for root in roots:
		assigned[root] = true
		q.append({"m": root, "parent": null})
	while not q.is_empty():
		var e = q.pop_front()
		var cur = e["m"]
		var parent = e["parent"]
		var keep: bool = cur.connected_by != null  # 显式边已保留，不覆盖
		if not keep:
			var failed: bool = not cur.is_live()
			# 根（parent == null）与失效模块退出逻辑树；其余挂父节点。
			cur.connected_by = null if (parent == null or failed) else parent
		for wr in cur.links:
			var n = wr.get_ref()
			if n == null or assigned.has(n):
				continue
			if n.def.is_core:
				continue  # 别的核心：不跨，它是自己领地的根
			assigned[n] = true
			var next_parent: Variant = cur
			if not keep and not cur.is_live() and parent != null:
				next_parent = parent  # 失效让位：children 挂 grandparent
			q.append({"m": n, "parent": next_parent})


## 这块模块在本刚体里听不听本车的控制核心。直接问 `signal_source`：
## 默认（没有写入者）听；写入者是本车核心听；
## 本车没有核心（链路驱动的浮动件 / 无线僚机）时，写入者来自链路对端，也算本侧。



## 这块模块在本刚体里听不听本车的控制核心。直接问 `signal_source`：
## 默认（没有写入者）听；写入者是本车核心听；
## 本车没有核心（链路驱动的浮动件 / 无线僚机）时，写入者来自链路对端，也算本侧。
func owns_module(m) -> bool:
	var src = signal_source(m)
	if src == null:
		return true
	return src == controller_module or controller_module == null


## 是否有任何控制源：内部分量里的活跃核心，或者一条仍然有效的无线链路。
## 执行端只认这一条——"油门从哪来"与"有没有人开"是同一件事。
## 链路是派生的：peer 写在模块上，每帧现算有效性，不存"已连接"这种状态。



## 是否有任何控制源：内部分量里的活跃核心，或者一条仍然有效的无线链路。
## 执行端只认这一条——"油门从哪来"与"有没有人开"是同一件事。
## 链路是派生的：peer 写在模块上，每帧现算有效性，不存"已连接"这种状态。
func has_control_source() -> bool:
	if has_active_core():
		remote_host = null
		return true
	remote_host = _link_host()
	return remote_host != null


## 一条有效链路的宿主：对端模块所在装配体，且那一端必须还有活跃核心。
## 没有核心的一端不可能是根，所以这里只朝"有核的那一端"看。



## 一条有效链路的宿主：对端模块所在装配体，且那一端必须还有活跃核心。
## 没有核心的一端不可能是根，所以这里只朝"有核的那一端"看。
func _link_host():
	for m in modules:
		if not m.is_active() or ModuleAbility.param_value(m.def, "bank_size") <= 0:
			continue
		var peer = m.get_state(&"peer", null)
		if not is_instance_valid(peer) or peer.state != Types.State.ACTIVE:
			continue
		var other = peer.assembly
		if other == null or other == self:
			continue
		if not other.has_active_core():
			continue
		if not wireless_in_range(m, peer):
			continue
		return other
	return null


## 每帧按"控制源是否还在"刷新 controlled：链路超距/端点失效都不需要额外事件，
## 下一帧自动失速，不依赖谁记得来关。



## 每帧按"控制源是否还在"刷新 controlled：链路超距/端点失效都不需要额外事件，
## 下一帧自动失速，不依赖谁记得来关。
func _refresh_control() -> void:
	controlled = has_control_source()
	# 本车的控制核心死了就不受控：焊在车上的敌方核心还活着，不代表**你**有控制源。
	# 这正是网络对抗输掉的后果——车还在，但你已经开不动它了。
	# 注意判的是"有核且死了"，不是"没有核"：没有核的件由链路驱动（伺服浮动件、
	# 无线僚机）本来就该受控，此前靠"拿第一块模块冒充核心"才跑起来，那是测试遗留。
	if controller_module != null and not controller_module.is_live():
		controlled = false


## 入侵链路的成立条件（每帧现算，和 peer 一样不存"已连上"这种布尔量）：
## 两端都得有活跃核心（攻方自己是根，本体是目标）、两端无线模块都活着且空闲、
## 且仍在链路半径内。任一条件掉了就当帧断开。



## 入侵链路的成立条件（每帧现算，和 peer 一样不存"已连上"这种布尔量）：
## 两端都得有活跃核心（攻方自己是根，本体是目标）、两端无线模块都活着且空闲、
## 且仍在链路半径内。任一条件掉了就当帧断开。
func intrusion_live(attacker) -> bool:
	if not is_instance_valid(attacker) or attacker == self:
		return false
	# 攻方必须有核心（入侵发起根）；被攻方只要有控制源（核心，或一条正常配对遥控）。
	# 无核但被遥控（正常配对）的装配体同样能成为强制入侵目标（D11 跳板）。
	if not attacker.has_active_core():
		return false
	if not has_control_source():
		return false
	var mine = wireless_module()
	var theirs = attacker.wireless_module()
	if mine == null or theirs == null:
		return false
	if not mine.is_active() or not theirs.is_active():
		return false
	# 发起方自己的无线模块不能已经拿去遥控别人（toPeer 独占）；
	# 被攻方可以同时拥有一条正常配对——fromPeerNormal 与 fromPeerForced 互不挤占（B3）。
	if theirs.get_state(&"peer", null) != null:
		return false
	# D12 攻方失效：攻方黑客/捕获模块被 EMP 打满或 disabled → 链路当场死。
	if not _hacker_active(attacker):
		return false
	# 2026-12-26 用户定音（对 0.0.6 原文的有意偏离，已登记）：
	# 距离只管「建立连接」（U 建链 LINK_PICK_RANGE / 无线配对 wireless_in_range 与干扰）；
	# 夺取与归属（网络战）纯看逻辑/物理链路，已落盘的入侵关系不因天线拉开距离而失效。
	return true


## 攻方是否还有电子战发起能力：装了黑客模块就要求它 is_active（没装则不适用，退回 true）。



## 攻方是否还有电子战发起能力：装了黑客模块就要求它 is_active（没装则不适用，退回 true）。
func _hacker_active(a) -> bool:
	for e in a.abilities:
		if e["ability"] is Abilities.Hacker:
			return e["module"].is_active() and a.owns_module(e["module"])
	return true


## 某台车对本体的入侵关系（没有就 null）。同一台车可能挂了多条（各盯一块）。



## 某台车对本体的入侵关系（没有就 null）。同一台车可能挂了多条（各盯一块）。
func intrusion_from(attacker):
	for e in intrusions:
		if e["by"] == attacker:
			return e
	return null


## 某台车是不是正在（链路仍然成立地）入侵本体。



## 某台车是不是正在（链路仍然成立地）入侵本体。
func has_intrusion_from(attacker) -> bool:
	return intrusion_from(attacker) != null and intrusion_live(attacker)


## 登记一条入侵关系。`target` 是对方要夺走的本体模块，空 = 核心。
## `share` 由攻方分配：一台车同时打几块时，每条分到的份额加起来不超过 1。



## 登记一条入侵关系。`target` 是对方要夺走的本体模块，空 = 核心。
## `share` 由攻方分配：一台车同时打几块时，每条分到的份额加起来不超过 1。
func add_intrusion(by, target = null, share := 1.0) -> void:
	intrusions.append({"by": by, "target": target, "share": share})


## 入侵关系的**结构**是否还成立：只问两块无线模块还在不在（物理链路在不在）。
## 与 `intrusion_live` 的区别：这里**不问**被攻方是否还有控制源。
## 已夺取的模块靠这条关系维系跨刚体的父边，被攻方核心被打掉（D6 攻根）
## 不该让已经归攻方的模块跟着掉线——它们本来就是靠无线配对挂过去的。
## 2026-12-26 用户定音（对 0.0.6 原文的有意偏离，已登记）：夺取/归属纯拓扑，
## 不看天线距离；距离只管建链与正常配对（D9′）。
func intrusion_link_alive(attacker) -> bool:
	if not is_instance_valid(attacker) or attacker == self:
		return false
	var mine = wireless_module()
	var theirs = attacker.wireless_module()
	if mine == null or theirs == null:
		return false
	return true


## 链路失效就当帧断开关系。进度本身不在这里：它是攻方推的，回落也归攻方
## （`game._advance_duel` 在没有推手时按速率清），本体只负责"这条关系还成不成立"。
## 注意用**结构**判定：被攻方核心没了不等于这条线断了（见 `intrusion_link_alive`）。



## 链路失效就当帧断开关系。进度本身不在这里：它是攻方推的，回落也归攻方
## （`game._advance_duel` 在没有推手时按速率清），本体只负责"这条关系还成不成立"。
## 注意用**结构**判定：被攻方核心没了不等于这条线断了（见 `intrusion_link_alive`）。
func _tick_intrusion(_delta: float) -> void:
	if intrusions.is_empty():
		return
	var keep: Array = []
	for e in intrusions:
		if intrusion_link_alive(e["by"]):
			keep.append(e)
	intrusions = keep


## 断开一条无线配对（D9′ 第 1 条）：清双向 peer；被配对一方自己的 parent 变 null。
## children 不动（还挂它，沿它失根）。children 的清 null 是 D9′ 第 3 条
## （被配对无线模块 disabled 时的让位特例），由 `_span_chain` 处理。



## 断开一条无线配对（D9′ 第 1 条）：清双向 peer；被配对一方自己的 parent 变 null。
## children 不动（还挂它，沿它失根）。children 的清 null 是 D9′ 第 3 条
## （被配对无线模块 disabled 时的让位特例），由 `_span_chain` 处理。
func _break_wireless(m, peer) -> void:
	var other_body = null
	if is_instance_valid(peer):
		other_body = peer.assembly
	if is_instance_valid(peer) and peer.get_state(&"peer", null) == m:
		peer.set_state(&"peer", null)
		peer.set_state(&"peer_initiator", false)
	if m.connected_by == peer:
		m.connected_by = null
	elif is_instance_valid(peer) and peer.connected_by == m:
		peer.connected_by = null
	m.set_state(&"peer", null)
	m.set_state(&"peer_initiator", false)
	# 断链当帧生效（§28.3）：刷新计时顶满，两个刚体下一帧都立即重算读数。
	_link_t = LINK_REFRESH
	if is_instance_valid(other_body) and other_body != self:
		other_body._link_t = LINK_REFRESH
	# 对端刚体也要重新铺一次：它的子树原本挂在这块无线下面，
	# 而这次的断链是**我**发起方之一判定出来的，对端自己的 `_prune_dead_peers`
	# 看到 peer 已被清空就不会再处理，不在这里补一次就永远留在旧父指针上。
	if is_instance_valid(other_body) and other_body != self:
		other_body._rebuild_connected_by()


## 配对自动解除：链路成立的判据是"**只有一端有活跃核心**"（见 `_prune_dead_peers`）。
## 两端核状态一旦相同——根死了（两端都没核），或两端都有核（被并体、长出第二个根）——
## 这条链路就永远不可能再成立。D9′ 超距 / 一端 disabled 同样解除配对（不搞临时失效）。
## 断开走 D9′ 第 1 条：被配对一方自己的 parent 变 null（children 不动，沿它失根）。



## 配对自动解除：链路成立的判据是"**只有一端有活跃核心**"（见 `_prune_dead_peers`）。
## 两端核状态一旦相同——根死了（两端都没核），或两端都有核（被并体、长出第二个根）——
## 这条链路就永远不可能再成立。D9′ 超距 / 一端 disabled 同样解除配对（不搞临时失效）。
## 断开走 D9′ 第 1 条：被配对一方自己的 parent 变 null（children 不动，沿它失根）。
func _prune_dead_peers() -> void:
	var mine := has_active_core()
	var broke := false
	for m in modules:
		# 只看结构性存活：被打干扰的无线模块不该触发"配对解除"
		if not m.is_live() or ModuleAbility.param_value(m.def, "bank_size") <= 0:
			continue
		var peer = m.get_state(&"peer", null)
		if peer == null:
			continue
		var gone: bool = not is_instance_valid(peer) or peer.assembly == null or peer.assembly == self
		if not gone and not peer.is_live():
			gone = true
		if not gone and mine == peer.assembly.has_active_core():
			gone = true
		if not gone and not wireless_in_range(m, peer):
			gone = true
		if gone:
			_break_wireless(m, peer)
			broke = true
	# 断链后必须重铺一次逻辑树（D9′ 第 2/3 条）：
	# `_break_wireless` 只清被配对方自己的 parent，它的 children 仍挂在那个已经断掉的
	# 节点下面，箭头会留在画面上；残骸退出逻辑树、children 重新认父都要靠这次重建。
	if broke:
		_rebuild_connected_by()


## 模块在世界里的位姿（完整变换：位置 + 朝向）。
## 全引擎唯一的「模块局部 → 世界」出口：弹道、遮挡、捕获贴面、拆分烘焙
## 都从这里取，不要各自再写一遍 `global_transform * m.local_xform`。
## 必须用**模块自己所属装配体**的变换：跨体查询时，
## 拿本刚体的变换去乘对端模块的局部变换算出来的不是世界位姿，距离会永远偏小。
func module_world_xform(m) -> Transform2D:
	var asm = m.assembly
	if asm != null and is_instance_valid(asm):
		return asm.global_transform * m.local_xform
	return global_transform * m.local_xform


## 模块在世界里的位置（用质心，不用刚体原点）。
func module_world_position(m) -> Vector2:
	var asm = m.assembly
	if asm != null and is_instance_valid(asm):
		return asm.global_transform * m.centroid_local()
	return global_transform * m.centroid_local()


## 两端距离是否还在链路半径内。0 表示该端不限距，两端都限距时取较小值。



## 两端距离是否还在链路半径内。0 表示该端不限距，两端都限距时取较小值。
func wireless_in_range(a, b) -> bool:
	var limit := _pair_range_limit(a, b)
	if limit == INF:
		return true
	return module_world_position(a).distance_to(module_world_position(b)) <= limit


## 配对量程：两端都限量程取较小值，单端限用该端，都不限 = INF（配对判定与
## §28.3 的 d0 换算共用同一份，避免两处口径漂移）。
func _pair_range_limit(a, b) -> float:
	var ra: float = ModuleAbility.param_value(a.def, "wireless_range")
	var rb: float = ModuleAbility.param_value(b.def, "wireless_range")
	if ra > 0.0 and rb > 0.0:
		return minf(ra, rb)
	if ra > 0.0:
		return ra
	if rb > 0.0:
		return rb
	return INF


## 本装配体上第一块无线模块（没有返回 null）。
func wireless_module():
	for m in modules:
		if m.is_active() and ModuleAbility.param_value(m.def, "bank_size") > 0:
			return m
	return null


# ---------------------------------------------------------------- RCS（补充设计第 9/11/12 条，冻结版）

## 形状曲线缓存：装配体形状只在烘焙时变（模块增删/换形状）→ bake 置脏、
## 懒执行**完整重扫**（冻结版裁决③拍板：不做角度增量——丢失外部模块暴露的
## 形状会反射到更多角度，增量扫描会漏）。实时路径只剩按方位角查表。
var _rcs_curve := PackedFloat32Array()
var _rcs_area := 0.0
var _rcs_dirty := true
## 重烘计数（测试口径：装配体未变时不重烘）。
var rcs_bakes := 0


## 按装配体轮廓扫出的回波曲线（72 方位，RcsScan 口径）。懒烘焙。
func rcs_curve() -> PackedFloat32Array:
	if _rcs_dirty:
		_rcs_dirty = false
		rcs_bakes += 1
		_rcs_area = 0.0
		var poly := PackedVector2Array()
		for m in modules:
			var mp: PackedVector2Array = m.def.polygon
			# 体积系数的面积 = 模块 draw 面积求和（第 11 条裁决②：不去重、叠加就叠加）。
			_rcs_area += SignalFieldScript.polygon_area(mp)
			var local_poly := PackedVector2Array()
			for v in mp:
				local_poly.append(m.local_xform * v)
			poly = _merge_into(poly, local_poly)
		_rcs_curve = RcsScanScript.scan(poly) if poly.size() >= 3 else PackedFloat32Array()
	return _rcs_curve


## 该方位角（相对车体，弧度；世界方位角减 rotation 即可）的整车 RCS：
## 基准 × 材料 × 体积 × 形状（冻结版合成公式，材料/涂料二选一全有全无）。
func rcs_at(aspect: float) -> float:
	var curve := rcs_curve()
	var shape := 1.0
	if curve.size() > 0:
		var idx := wrapi(roundi(aspect / TAU * float(curve.size())), 0, curve.size())
		shape = clampf(curve[idx] / SignalFieldScript.SHAPE_NORM,
			SignalFieldScript.SHAPE_MIN, 2.0)
	return SignalFieldScript.rcs(stealthed(),
		SignalFieldScript.volume_coef(_rcs_area), shape)


## 整车隐身判定（第 9 条，全有全无硬跳变——任何一块不满足，整车回 1）：
## 材料路径 = 全车都是隐身材质（composite，常驻，受伤不失效）；
## 涂料路径 = 全车都带有效涂料（功能血量 > 90%，破防即失效）。
## 两条路径二选一（第 9 条裁决③不叠加）：混装（有的走材料、有的走涂料）
## 两侧都不成立 → 不隐身。
func stealthed() -> bool:
	if modules.is_empty():
		return false
	var mat := true
	var coat := true
	for m in modules:
		if m.def.material != SignalFieldScript.STEALTH_MATERIAL:
			mat = false
		if not m.is_coated():
			coat = false
	return mat or coat


## 把 local_poly 并进当前轮廓（Geometry2D 合并；合并可能出现多块，
## 取面积最大的一块当主体——凹形车体断裂的残块影响在扫描噪声以下）。
func _merge_into(cur: PackedVector2Array, add: PackedVector2Array) -> PackedVector2Array:
	if cur.size() < 3:
		return add
	var parts: Array = Geometry2D.merge_polygons(cur, add)
	var best := cur
	var best_a := -1.0
	for p in parts:
		var pa := PackedVector2Array(p)
		var a := SignalFieldScript.polygon_area(pa)
		if a > best_a:
			best_a = a
			best = pa
	return best


## 逻辑树范围：本刚体 + 沿活着的无线配对可达的其他刚体。
## 这是 §16 的 connected_by 森林落地前的临时等价物——只给信号面板/调试这类
## “看范围”的读取用，不参与控制判定（控制仍由 controlled / 核心派生）。
## 不缓存：配对随时可能断，按需现算。




## 逻辑树范围：本刚体 + 沿活着的无线配对可达的其他刚体。
## 这是 §16 的 connected_by 森林落地前的临时等价物——只给信号面板/调试这类
## “看范围”的读取用，不参与控制判定（控制仍由 controlled / 核心派生）。
## 不缓存：配对随时可能断，按需现算。
func linked_bodies(acc: Array = []) -> Array:
	if acc.has(self):
		return acc
	acc.append(self)
	for m in modules:
		if not m.is_active():
			continue
		var peer = m.get_state(&"peer", null)
		if not is_instance_valid(peer) or not peer.is_active():
			continue
		var other = peer.assembly
		if other == null or other == self:
			continue
		if not wireless_in_range(m, peer):
			continue
		other.linked_bodies(acc)
	return acc


## 两块模块之间有没有直接物理接缝（links 是双向登记的，查一端即可）。



## 两块模块之间有没有直接物理接缝（links 是双向登记的，查一端即可）。
func _physically_linked(a, b) -> bool:
	for wr in a.links:
		if wr.get_ref() == b:
			return true
	return false


## 把这颗无线模块顶成整块的**逻辑根**（配对时用，显式旋转，不依赖 bake 的隐式选根）。
## 做法：
##   ① 它原来的子节点全部跳过它，改挂到它原来的父节点上；
##   ② 原来的根反过来挂到它下面。
## 例：甲(根)→B→C→W→D  ⟹  W→甲→B→C→D（C 的子从 W 换成 D，W 的子变成甲）。
## 返回 true = 真的旋转了；false = 它本来就是根（或参数非法），无需处理。
## 边界：
##   - 它本来就是根 → 直接返回 false，调用方接着写 `connected_by` 即可；
##   - 它有多个子节点 → 全部改挂到它的父，不会漏；
##   - 它的父是 null（既不是根又不合法）→ 视为非法，不旋转，交给后续重建兜底。



## 把这颗无线模块顶成整块的**逻辑根**（配对时用，显式旋转，不依赖 bake 的隐式选根）。
## 做法：
##   ① 它原来的子节点全部跳过它，改挂到它原来的父节点上；
##   ② 原来的根反过来挂到它下面。
## 例：甲(根)→B→C→W→D  ⟹  W→甲→B→C→D（C 的子从 W 换成 D，W 的子变成甲）。
## 返回 true = 真的旋转了；false = 它本来就是根（或参数非法），无需处理。
## 边界：
##   - 它本来就是根 → 直接返回 false，调用方接着写 `connected_by` 即可；
##   - 它有多个子节点 → 全部改挂到它的父，不会漏；
##   - 它的父是 null（既不是根又不合法）→ 视为非法，不旋转，交给后续重建兜底。
func reroot_at(w) -> bool:
	if not is_instance_valid(w) or not modules.has(w):
		return false
	var p = w.connected_by
	if p == null or not is_instance_valid(p):
		return false
	# 沿父指针找旧根（防环：上限保护）。
	var old_root = w
	var guard := 0
	while is_instance_valid(old_root.connected_by) and guard < 256:
		old_root = old_root.connected_by
		guard += 1
	if old_root == w or not modules.has(old_root):
		return false
	# 硬约束（DESIGN §16 推论：每条逻辑边两端必须**直接存在物理边**）：
	# 只有"无线和旧根直接相邻"时才能让旧根挂到它下面。
	# 中间隔着一串的时候，互换会造出一条物理上不存在的逻辑边（旧根和无线并不相邻），
	# 那种情况交给物理邻接 BFS —— 结果是 无线 → 物理邻居 → … → 旧根，方向同样翻转，
	# 但每一步都踩在真实接缝上。
	if not _physically_linked(w, old_root):
		return false
	# ① 子节点跳过它
	for m in modules:
		if m != w and m.connected_by == w:
			m.connected_by = p
	# ② 旧根挂到它下面
	w.connected_by = null
	old_root.connected_by = w
	return true


## 配对：双向写 peer。只写运行时状态，不改拓扑。
## 同时记**方向**（`peer_initiator`）：这套配对是谁先伸手的。
## 配对是一份单向契约——只有发起方能主动断开；被发起方想解，只能夺下对方的无线模块。



## 配对：双向写 peer。只写运行时状态，不改拓扑。
## 同时记**方向**（`peer_initiator`）：这套配对是谁先伸手的。
## 配对是一份单向契约——只有发起方能主动断开；被发起方想解，只能夺下对方的无线模块。
func pair_wireless(other_module) -> bool:
	var mine = wireless_module()
	if mine == null or not is_instance_valid(other_module):
		return false
	if ModuleAbility.param_value(other_module.def, "bank_size") <= 0:
		return false
	mine.set_state(&"peer", other_module)
	other_module.set_state(&"peer", mine)
	mine.set_state(&"peer_initiator", true)
	other_module.set_state(&"peer_initiator", false)
	# §28.3「建链立即一次」：把两端刷新计时顶满，下一个物理帧立即重算链路读数。
	_link_t = LINK_REFRESH
	if is_instance_valid(other_module.assembly):
		other_module.assembly._link_t = LINK_REFRESH
	# B3 / D11.0：只有"正常配对"（目标是无主游离体）才写父指针——把对方根（它的无线模块）
	# 挂到己方无线模块下；己方无线模块若还没有父，挂到己方核心（保证上溯能到根核心）。
	var other_body = other_module.assembly
	if other_body != null and not other_body.has_active_core():
		# 无主游离体：先把它「旋转」成以无线为根，再把这块无线挂到我这边的无线模块下。
		# 旋转是**显式的拓扑动作**，不靠 bake 的隐式选根：
		# 无线它原来的子节点跳过它、改挂到它的父节点上；原来的根挂到它下面。
		# 结果是一条干净链：我的无线 → 对方的无线 → 旧根 → …（原方向整条翻转，正是"我通过它遥控整块"）。
		other_body.reroot_at(other_module)
		other_module.connected_by = mine
		# 收尾重算一次，保证不变量（单根 / D9 失效让位 / 多子节点不漏）。
		other_body.refresh_links()
	if mine.connected_by == null and not mine.def.is_core:
		var my_core = control_core()
		if my_core != null:
			mine.connected_by = my_core
	return true


## 断开本装配体的全部无线配对（对称清除，不留单边悬挂）。
## D9′ 第 1 条：被配对一方自己的 parent 变 null；children 不动（还挂它，沿它失根）。



## 断开本装配体的全部无线配对（对称清除，不留单边悬挂）。
## D9′ 第 1 条：被配对一方自己的 parent 变 null；children 不动（还挂它，沿它失根）。
func unpair_wireless() -> void:
	for m in modules:
		var peer = m.get_state(&"peer", null)
		if peer != null:
			_break_wireless(m, peer)


## 信号接口清单（P1 只读，不做任何执行）。
## 输入口带"当前解析到哪个来源"：本阶段还没有绑定表，所以只有两种结果——
## 默认来源（player.<semantic>），或者"未接入"（模块没接输入组 / 分量失控 / 模块已成残骸）。
## 输出口只列口本身，不记录它连给了谁：输出是扇出的，去向只是后台日志，不是机制。
## `subset` 传了模块清单就只列这些模块：面板列的是**逻辑树上的模块**，
## 而被夺取的模块可能嵌在别人的刚体里，不能把同刚体的其他模块一起列出来。



## 信号接口清单（P1 只读，不做任何执行）。
## 输入口带"当前解析到哪个来源"：本阶段还没有绑定表，所以只有两种结果——
## 默认来源（player.<semantic>），或者"未接入"（模块没接输入组 / 分量失控 / 模块已成残骸）。
## 输出口只列口本身，不记录它连给了谁：输出是扇出的，去向只是后台日志，不是机制。
## `subset` 传了模块清单就只列这些模块：面板列的是**逻辑树上的模块**，
## 而被夺取的模块可能嵌在别人的刚体里，不能把同刚体的其他模块一起列出来。
func signal_report(subset = null) -> Dictionary:
	var inputs: Array = []
	var outputs: Array = []
	var list: Array = modules if subset == null else subset
	for m in list:
		if m.state == Types.State.DESTROYED:
			continue
		for p in m.def.input_ports:
			var r: Dictionary = resolve_source(m, p)
			inputs.append({
				"module": m,
				"port": p.id,
				"pdef": p,
				"semantic": port_semantic(m, p),
				"shape": port_shape(m, p),
				"source": r["label"],
				"state": r["state"],
				"default_label": _default_label(m, p),
			})
		for p in m.def.output_ports:
			outputs.append({
				"module": m,
				"port": p.id,
				"semantic": port_semantic(m, p),
				"shape": port_shape(m, p),
			})
	return {"inputs": inputs, "outputs": outputs}


# ---------------------------------------------------------------- 信号路由

## 端口的当前语义/形态：generic 口绑定源之后由模块的运行时状态给出，
## 平时就回落到定义里的值。核心只按"这个口现在是什么"分派，不按模块类型分派。

# ---------------------------------------------------------------- 信号路由

## 端口的当前语义/形态：generic 口绑定源之后由模块的运行时状态给出，
## 平时就回落到定义里的值。核心只按"这个口现在是什么"分派，不按模块类型分派。
func port_semantic(m, p) -> StringName:
	return m.live_semantic(p.id, p.semantic)


func port_shape(m, p) -> StringName:
	return m.live_shape(p.id, p.shape)


## 输入槽的显式覆盖：键 "<模块uid>:<端口id>"，值 {module, semantic}。
## 覆盖是**接管**不是叠加：一旦有覆盖，该槽的默认来源整条不再读取。
## 删除覆盖即回落到默认，不需要"恢复默认"这种额外动作。
var signal_overrides := {}


func _override_key(m, port_id: StringName) -> String:
	return "%d:%s" % [m.uid, String(port_id)]


## 把一个输入槽改接到某模块的同语义词输出组；src_module 传 null 即取消覆盖。
func set_signal_override(m, port_id: StringName, src_module, semantic: StringName) -> void:
	var key := _override_key(m, port_id)
	if src_module == null:
		signal_overrides.erase(key)
	else:
		signal_overrides[key] = {"module": src_module, "semantic": semantic}


func get_signal_override(m, port_id: StringName):
	return signal_overrides.get(_override_key(m, port_id))


func _default_label(_m, p) -> String:
	if p.default_source == &"none":
		return "未接入"
	if p.default_source != &"":
		return String(p.default_source)
	return "player.%s" % String(p.semantic)


## 某个输入槽当前解析到哪个来源。返回 {state, label, module, semantic}。
## state：override（被接管）/ broken（接管的源失效，已回落）/ default / off（未接入）。
func resolve_source(m, p) -> Dictionary:
	var ov = signal_overrides.get(_override_key(m, p.id))
	if ov != null:
		var src = ov["module"]
		# 跨刚体源额外要求**同一棵逻辑树**（无线配对把两棵树接成一棵）：
		# 链路一断就显示"源失效→默认"，与实际求值口径保持一致。
		if is_instance_valid(src) and src.is_active() and (modules.has(src) or (controlled and _same_tree(m, src))):
			return {
				"state": &"override",
				"label": "%s·%s" % [_short_id(src), String(ov["semantic"])],
				"module": src,
				"semantic": ov["semantic"],
			}
		return {
			"state": &"broken",
			"label": "%s（源失效→默认）" % _default_label(m, p),
			"module": null,
			"semantic": p.semantic,
		}
	# 只看控制权与模块状态：UAV 没有输入组，它的输入全部来自零件信号，照样要解析
	if not (controlled and m.is_active()):
		return {"state": &"off", "label": "（未接入）", "module": null, "semantic": p.semantic}
	return {
		"state": &"default",
		"label": _default_label(m, p),
		"module": null,
		"semantic": p.semantic,
	}


## 可选的接管来源：本装配体里**其他**模块上、语义相同的输出组。
## 语义相同才允许直连，不做隐式转换——跨语义要显式映射器（未实现）。
## 排除自身：把自己的输出接回自己的输入是死循环，对任何形态都没有意义。
func signal_source_options(m_self, p) -> Array:
	var out: Array = []
	# generic 槽是"未定型"：可以接任何叶子形态的输出，接上之后继承源的语义与形态。
	# 叶子输入口仍只接受同语义、同形态的输出，不做隐式转换。
	var generic: bool = p.shape == &"generic"
	for m in modules:
		if not m.is_active():
			continue
		# 点信号与 generic 槽不能自接：点信号自接会自激，槽自接是死循环。
		# level 可以自接——核心把自己算出来的 steer 接回自己的 turn，正是鼠标瞄准的标准接法。
		if m == m_self and (generic or p.shape == &"point"):
			continue
		# 禁止跨链转发：无线模块的 rx 不能再当别人的槽源，否则一条链路能接力。
		if generic and ModuleAbility.param_value(m.def, "bank_size") > 0:
			continue
		for q in m.def.output_ports:
			var qsem := port_semantic(m, q)
			var qshape := port_shape(m, q)
			if qsem == &"generic" or qshape == &"generic":
				continue
			if not generic:
				if qsem != p.semantic:
					continue
				if qshape != p.shape:
					continue
			var dup := false
			for e in out:
				if e["module"] == m and e["semantic"] == qsem and e["shape"] == qshape:
					dup = true
					break
			if dup:
				continue
			out.append({
				"label": "%s·%s" % [_short_id(m), String(qsem)],
				"module": m,
				"semantic": qsem,
				"shape": qshape,
			})
	return out


func _short_id(m) -> String:
	return String(m.def.id).substr(0, 12)


## 两个模块是否在**同一棵逻辑树**上。可以跨刚体：无线配对会把两棵树接成一棵，
## parent（connected_by）指针越过刚体边界，所以这里只看 parent 链，不看 assembly。
## 跨刚体的信号接管必须先过这一关——否则"链路断了信号还在流"，
## 拆开/断开的件等于白拆（游离态应当什么也收不到）。
func _same_tree(a, b) -> bool:
	if not is_instance_valid(a) or not is_instance_valid(b):
		return false
	return _tree_root(a) == _tree_root(b)


func _tree_root(m):
	var cur = m
	var guard := 0
	while guard < 256:
		guard += 1
		var up = cur.connected_by
		if up == null or not is_instance_valid(up):
			break
		cur = up
	return cur


## 按输入槽重算这一帧真正生效的控制量。
## 没有任何端口声明该语义时直接透传原始输入，所以 AI 载具不受影响。
func _resolve_input(raw: InputFrame) -> InputFrame:
	var acc := {}
	var seen := {}
	for m in modules:
		if not m.is_active():
			continue
		for p in m.def.input_ports:
			# 点形态与 generic 槽不参与"这一帧的油门/转向"解析：
			# 点信号由 point_value() 按需查询；generic 槽只负责把值送过链路。
			if p.shape == &"point" or p.shape == &"generic":
				continue
			var sem := port_semantic(m, p)
			seen[sem] = true
			acc[sem] = float(acc.get(sem, 0.0)) + _port_value(m, p, raw)
	var out := InputFrame.new()
	out.handbrake = raw.handbrake
	out.throttle = _pick(acc, seen, &"throttle", raw.throttle)
	out.steer = _pick(acc, seen, &"steer", raw.steer)
	out.strafe = _pick(acc, seen, &"strafe", raw.strafe)
	out.fire = _pick(acc, seen, &"fire", 1.0 if raw.fire else 0.0) > 0.5
	return out


func _pick(acc: Dictionary, seen: Dictionary, semantic: StringName, fallback: float) -> float:
	if not seen.has(semantic):
		return fallback
	return clampf(float(acc.get(semantic, 0.0)), -1.0, 1.0)


func _port_value(m, p, raw: InputFrame) -> float:
	# 结构开关 + 玩家显式关掉的模块（§25.18）：连"被接线接管"的口也一起停——开关就是开关。
	if not module_enabled(m):
		return 0.0
	var ov = signal_overrides.get(_override_key(m, p.id))
	if ov != null:
		var src = ov["module"]
		if is_instance_valid(src) and src.is_active():
			# 跨刚体：输出的"求值主体"必须是源所在的刚体（Goto 之类会读体自身的位姿）。
			if modules.has(src):
				return _module_output(src, ov["semantic"])
			var sasm = src.assembly
			# 跨刚体还要求**同一棵逻辑树 + 本件受控**：链路一断就当帧失效，
			# 不再继续吃对端的信号。
			if controlled and _same_tree(m, src) and sasm != null and is_instance_valid(sasm):
				return sasm._module_output(src, ov["semantic"])
		# 源失效 → 回落到默认，而不是把这一路掐死
	if not controlled:
		return 0.0
	return _raw_channel(_default_frame(m, raw), p.semantic)


## 共享的全零帧：写入者没有绑定槽位（无人兵器、敌方核心）时，默认输入就是零。
## 每帧每模块都 new 一个 InputFrame 纯属浪费，这里复用一个常量帧。
static var _ZERO_FRAME: InputFrame = null
func _zero_frame() -> InputFrame:
	if _ZERO_FRAME == null:
		_ZERO_FRAME = InputFrame.new()
	return _ZERO_FRAME


## 默认源的输入帧：沿逻辑树找到写这块模块的**根核心**，取它绑定的玩家槽位帧。
## 这就是"夺取之后被夺模块的默认输入听我的"那条链：模块 → 写入者核心 → 该核心的槽位。
## 没有绑定（无人兵器 / 敌方核心）就是**零帧**，绝不回落到本刚体的帧——
## 强制对接时同一刚体上挂着两套输入，回落等于把敌人的模块接到我的油门上。
func _default_frame(m, raw: InputFrame) -> InputFrame:
	if players == null:
		return raw
	var src = signal_source(m)
	var f = players.frame_of_core(src) if is_instance_valid(src) else null
	return f if f != null else _zero_frame()


## 对外：一块模块这一帧的三个轴 + 扳机。能力（推进 / 武器 / 激光）**只能**从这里读输入，
## 读 `body.input_frame` 等于把整块刚体的输入混成一锅——强制对接时就会串到别人的油门上。
func module_axes(m) -> Dictionary:
	return _module_axes(m, _raw_frame if _raw_frame != null else InputFrame.new())


## 一块模块自己这一帧的三个轴：**只解析它自己的输入口**。
## 没有任何口声明某一路时，用它的写入者核心绑定的槽位帧（不是本刚体的帧）。
func _module_axes(m, raw: InputFrame) -> Dictionary:
	var acc := {}
	var seen := {}
	for p in m.def.input_ports:
		if p.shape == &"point" or p.shape == &"generic":
			continue
		var sem := port_semantic(m, p)
		seen[sem] = true
		acc[sem] = float(acc.get(sem, 0.0)) + _port_value(m, p, raw)
	var base := _default_frame(m, raw)
	return {
		"throttle": _pick(acc, seen, &"throttle", base.throttle),
		"steer": _pick(acc, seen, &"steer", base.steer),
		"strafe": _pick(acc, seen, &"strafe", base.strafe),
		"fire": _pick(acc, seen, &"fire", 1.0 if base.fire else 0.0) > 0.5,
	}


## 某模块在指定语义上的输出总和。同语义的多个口按求和聚合，
## 所以"一正一反两个口"合起来就是一根完整的轴。
func _module_output(src, semantic: StringName) -> float:
	var sum := 0.0
	for q in src.def.output_ports:
		if port_semantic(src, q) != semantic:
			continue
		for a in src.def.abilities:
			sum += a.output_value(self, src, q.id)
	return sum


## 供能力内部使用：按语义读某模块的输出（无线槽取源值时走这里）。
func output_value_of(src, semantic: StringName) -> float:
	return _module_output(src, semantic)


# ---------------------------------------------------------------- 模块开关（§25.18）

## 一块模块的输入开关。关掉 = 它的所有输入口读 0（`_port_value` 最先看这个），
## 模块仍在场、仍导电、仍能被夺，只是"不听信号"。
func set_module_halted(uid: int, on: bool) -> void:
	if on:
		halted_modules[uid] = true
	else:
		halted_modules.erase(uid)


func module_halted(uid: int) -> bool:
	return halted_modules.has(uid)


## 结构闸（派生，不掺玩家开关）：逻辑链路的根必须是**活核**，根用并查集口径（`_tree_root`，
## 沿 connected_by 上溯到顶，不看导电）。根是核 = 这个东西有人在控制和操作。
## 游离体（散件、刚拆下来的件、没配对的无核无人机、核被打残的残骸）→ false：
## **里面的一切都不工作**——推进、雷达、车尾近防塔这些"自己会动"的部件也一样，
## 因为它们不靠输入、只靠能力自己 tick（用户 2026-12-19：任意游离体未配对时不许工作）。
func structural_live(m) -> bool:
	if not is_instance_valid(m):
		return false
	# 弹体不是"游离体"：它本身就是一颗独立飞行物（无核、靠自己飞），
	# 走的就是炮弹逻辑——智能炮弹同理，不该被这道闸停掉。
	# 判据 = 发射打标（§29.12）：is_ballistic 是装配体级标志，只认被发射出来的；
	# 数据层的 def.ballistic 从此只管弹种引用合法性与库存闸门。
	if is_ballistic:
		return true
	var r = _tree_root(m)
	return r != null and r.def.is_core and r.is_live()


## 这块模块现在是否"开"（用户 2026-12-19 定）：结构闸 + 玩家显式开关。
## 游离件（根不是核）一律关闭；对接成车后根变成核 → 自动全部开启，不存"已开启"状态。
## 玩家显式关掉的（`halted_modules`）仍然保持关闭——开关是玩家的动作，引擎不替玩家清。
func module_enabled(m) -> bool:
	if not is_instance_valid(m) or not modules.has(m):
		return false
	if halted_modules.has(int(m.uid)):
		return false
	return structural_live(m)


## 整车一起关/开——"停车/熄火"那一个显式动作（信号面板与驻车键都走这里）。
## 返回动过的模块数。关掉的是**本刚体**的模块：已配对/夺取到别的刚体上的那些不在此列。
func halt_all(on: bool) -> int:
	var n := 0
	for m in modules:
		if not is_instance_valid(m):
			continue
		set_module_halted(int(m.uid), on)
		n += 1
	return n


func all_halted() -> bool:
	if modules.is_empty():
		return false
	for m in modules:
		if is_instance_valid(m) and not module_halted(int(m.uid)):
			return false
	return true


func output_point_of(asker, src, semantic: StringName) -> Vector2:
	return _module_point_output(asker, src, semantic)


# ---------------------------------------------------------------- 点信号（point）

## 点形态的输入槽：不走 InputFrame，单独按帧查询。
## 与 level 的区别是**单源、不求和**——两个源各给一个坐标，加起来没有任何意义。
func point_value(m, port_id: StringName) -> Vector2:
	for p in m.def.input_ports:
		if p.id == port_id:
			return _port_point(m, p)
	return Vector2.INF


func _port_point(m, p) -> Vector2:
	var ov = signal_overrides.get(_override_key(m, p.id))
	if ov != null:
		var src = ov["module"]
		if is_instance_valid(src) and src.is_active():
			# 同一刚体直接求值；跨刚体（无线配对 / 夺取边建立的逻辑链路）也一样能求，
			# 只是求值主体要换成源所在的刚体——否则能力里的 global_transform 会用错。
			if modules.has(src):
				return _module_point_output(m, src, ov["semantic"])
			var sasm = src.assembly
			# 跨刚体要求"仍在同一条链路里"：**同树 + 受控**。
			# 链路一断，本件既不 controlled、上溯也够不到同一个根，这一路当场失效。
			if controlled and _same_tree(m, src) and sasm != null and is_instance_valid(sasm):
				return sasm._module_point_output(m, src, ov["semantic"])
		# 源失效 → 回落到默认，和 level 一样，不把这一路掐死
	if not controlled:
		return Vector2.INF
	return _default_point(m, p)


## 某个输入口现在的默认点。目前只有一种来源：玩家 hub 的鼠标世界坐标。
## default_source 为 none 的口没有默认值——不接线就什么都收不到（导弹锁定口）。
## **鼠标只属于玩家自己那棵树**：必须沿逻辑树找到一块绑定到玩家槽位的核心，
## 否则游离件/敌方件会凭端口语义白拿玩家的鼠标（断开链路后它就该什么都收不到）。
func _default_point(m, p) -> Vector2:
	if p.default_source == &"none":
		return Vector2.INF
	if p.default_source == &"player.mouse_world" or p.semantic == &"aim_point":
		if players != null:
			var owner_core = signal_source(m)
			if not is_instance_valid(owner_core) or players.frame_of_core(owner_core) == null:
				return Vector2.INF
		return mouse_world if mouse_world.is_finite() else get_global_mouse_position()
	return Vector2.INF


## 某模块在指定语义上的点输出。单源：取第一个有效值返回。
## 跳过 asker 自己，否则"雷达的 aim 接到自己的 target"会当场自激。
func _module_point_output(asker, src, semantic: StringName) -> Vector2:
	if src == asker:
		return Vector2.INF
	for q in src.def.output_ports:
		if port_semantic(src, q) != semantic:
			continue
		for a in src.def.abilities:
			var v: Vector2 = a.output_point(self, src, q.id)
			if v.is_finite():
				return v
	return Vector2.INF


## 某个输入槽上"锁定的是哪个模块"。点坐标说不出身份，导弹要追的是一个会动的实体，
## 所以最终目标取自源雷达**自己的锁**（锁在模块状态 `radar_lock` 里，def 共享
## 的能力实例不携带逐实体状态）。没接线、源失效、或源现在没锁 → null，调用方据此拒绝发射。
func lock_target(m, port_id: StringName) -> Variant:
	var ov = signal_overrides.get(_override_key(m, port_id))
	if ov == null:
		return null
	var src = ov["module"]
	# 跨刚体源（无线配对 / 夺取边）同样可以锁：锁在源模块自己的状态里，与刚体归属无关。
	# 但必须是同一棵逻辑树——断开之后不该还能锁着别人的目标。
	if not is_instance_valid(src) or not src.is_active():
		return null
	if not modules.has(src) and not _same_tree(m, src):
		return null
	var radar = ModuleAbility.first_of(src.def, Abilities.Radar)
	if radar != null:
		var lm = radar.locked_of(src)
		if lm != null and is_instance_valid(lm) and lm.state != Types.State.DESTROYED:
			return lm
	return null


## 这一槽**有没有接线**（覆盖表里有这条绑定就算，源死活/锁没锁另说）。
## 给发射拒绝提示分诊用：没接线（去面板连线）和接了线但源没锁（右键点敌人）
## 是两个不同动作，混成一句"没锁定"玩家就无从下手（2026-12-31 用户实测）。
func slot_wired(m, port_id: StringName) -> bool:
	return signal_overrides.has(_override_key(m, port_id))


func _raw_channel(raw: InputFrame, semantic: StringName) -> float:
	match semantic:
		&"throttle":
			return raw.throttle
		&"steer":
			return raw.steer
		&"strafe":
			return raw.strafe
		&"fire":
			return 1.0 if raw.fire else 0.0
	return 0.0


## 最近一次烘焙时有几路输入因为源不在本装配体而被迫回落到默认。
## 解除对接时接在它上面的输入槽会因此恢复默认，这个数字给界面提示用。
var last_released := 0


## 覆盖只在两端都还活着时才有效；分裂/解除对接后自动丢弃跨分量的绑定。
## **跨刚体合法**：无线配对 / 夺取边建立的逻辑链路天然跨刚体，
## 只要源模块还在（is_instance_valid + 活跃），绑定就保留。
func _prune_overrides() -> void:
	var dropped := 0
	for k in signal_overrides.keys():
		var e = signal_overrides[k]
		var src = e["module"]
		# 源允许在别的刚体（逻辑链路跨刚体），只要它还活着；目标端必须仍在本体。
		var keep: bool = is_instance_valid(src) and src.is_active()
		if keep:
			var uid := int(String(k).split(":")[0])
			keep = false
			for m in modules:
				if m.uid == uid:
					keep = true
					break
		if not keep:
			signal_overrides.erase(k)
			dropped += 1
	last_released = dropped


# ---------------------------------------------------------------- 撞击伤害

## 烘焙提交的形状总数。退出接触的回调可能比烘焙晚一步到达（形状刚被删掉），
## 那时物理层给的索引已经越界，`shape_find_owner` 会直接报错刷屏。
## 用它做一次边界检查，越界就当"这块模块已经不在了"。
var _shape_count := 0


## 形状索引 → 模块。物理回调只给索引，不能直接给节点，
## 所以走 shape owner 拿到对应的 CollisionShape2D，再查烘焙账本。
func module_for_shape(shape_index: int):
	if shape_index < 0 or shape_index >= _shape_count:
		return null
	var owner_id := shape_find_owner(shape_index)
	if owner_id < 0:
		return null
	return find_module_by_shape_node(shape_owner_get_owner(owner_id))


## 接触回调：只记录，不结算。这里的相对速度取的是"碰撞前"的上一帧末速度，
## 等物理解算完两个刚体已经被弹开了，读当前速度会明显偏小。
func _on_body_shape_entered(_rid: RID, other: Node, other_shape: int, local_shape: int) -> void:
	if other != null and other.has_meta("assembly"):
		# 弹体撞到的是某块模块的独立代理：解包出所属装配体与那一块模块，
		# 结算与伤害/豁免/能力触发全部按模块走（不按整块刚体）。
		var o = other.get_meta("assembly")
		var om = other.get_meta("module")
		if o is AssemblyBody and is_instance_valid(o) and o != self and om != null:
			_record_impact(o, other_shape, local_shape, om, other)
		return
	if not (other is AssemblyBody):
		# 撞墙：普通 Artifact 不结算伤害；抛射体要判跳弹/穿透/撞碎
		if not (other is CollisionObject2D):
			return
		var wall := other as CollisionObject2D
		if is_ballistic:
			_register_wall_hit(wall, other_shape)
			return
		# 非弹道体撞墙只判"极限受力"：墙按无限质量算，Δv 就是法向速度本身
		_register_wall_break(wall, other_shape, local_shape)
		return
	var o := other as AssemblyBody
	if o == self:
		return
	_register_crush(o, other_shape, local_shape)
	_record_impact(o, other_shape, local_shape)


## 出生即同步"上一帧速度"。子弹可能在**生成当帧**就撞上东西——
## 例如夺下来的炮转回原车方向，炮口埋在对方的轮廓里，第一帧就接触。
## 那时 `_prev_velocity` 还是零，撞击动能会按 0 相对速度算，伤害恒为 0
## （现象：子弹停在对方模块边界上，血条一动不动）。
func prime_motion() -> void:
	_prev_velocity = linear_velocity
	if is_ballistic:
		# 弹体统一高度模型（2026-12-22 二定音）：所有弹体都有高度。
		# 起点 = 发射车中心高（车心地表 + 底盘身高，2026-12-22 用户定——
		# 长车炮管探出崖沿时炮口悬空，按炮口取样会判错；车心不受炮管朝向影响）。
		# 无发射车的回落（测试直发弹体）：榴弹按出膛点地表、直射弹按地表 + 眼高
		# 平飞——两条回落口径与既有测试（arc / ballistic_terrain）一致。
		if origin_center_h >= 0.0:
			altitude = origin_center_h
		elif is_lob:
			altitude = TerrainRulesScript.height_at(nature, global_position)
		else:
			altitude = TerrainRulesScript.height_at(nature, global_position) \
				+ TerrainRulesScript.EYE_H
		# 瞄准剖面未指定（测试直发）：回落为"从出膛高度平飞"。
		if aim_z0 < 0.0:
			aim_z0 = altitude
			aim_z1 = altitude
			aim_dist = 1.0
		v_altitude = 0.0
		# 出生当帧就按弹道高度设好地形例外：否则站在高台上开炮，
		# 子弹会在第一个物理步撞进自己脚下的台体（例外要等下一帧才刷新）。
		_refresh_ballistic_terrain()


## 非弹道体撞墙：只判极限受力。墙按无限质量算，一次撞击的 Δv 就是法向速度，
## 所以"失控高速撞墙"会把撞上去的那块模块当场撞碎。判定在接触回调，执行在帧首。
func _register_wall_break(wall: CollisionObject2D, wall_shape: int, local_shape: int) -> void:
	var module = module_for_shape(local_shape)
	if module == null:
		return
	var normal := _face_normal_at(wall, wall_shape, global_position)
	if normal == Vector2.ZERO:
		return
	var v_n: float = absf(_prev_velocity.dot(normal))
	if v_n > ImpactRules.BREAK_DV:
		_pending_impacts.append({"kind": "break_wall", "other": wall, "module": module})


## 抛射体撞静态体：决定子弹的结局；若墙可破坏，同时按撞击口径记一次墙伤害。
## 无敌墙（max_hp<=0）不记伤害——§443 对 Nature 的豁免对它仍然成立，
## 只有 A5 之后出现的"可破坏墙"才解除这条豁免（DESIGN §533 的"目前不可摧毁"已过期）。
func _register_wall_hit(wall: CollisionObject2D, wall_shape: int) -> void:
	var normal := _face_normal_at(wall, wall_shape, global_position)
	if normal == Vector2.ZERO:
		return
	var v_pre := _prev_velocity
	var kind := "destroy"
	var module = modules[0] if not modules.is_empty() else null
	var wall_armor := 20.0
	if wall is NatureBlocker:
		wall_armor = (wall as NatureBlocker).armor
	# 地形高度区（高台/斜坡/凹坑）恒不可贯穿：只有跳弹或解体，不吃装甲比穿透。
	var is_terrain := (wall.collision_layer & Types.LAYER_TERRAIN) != 0
	# §29.10 物理判定（阶段 7）：穿透/跳弹从入射几何 × 材质硬度推导。
	# 带效果载荷的弹不进判定——引信碰炸优先，撞什么都是炸（grenade/高爆/EMP/油漆）。
	# 地形恒不可穿：判穿也落到解体（旧语义保持）。
	var fw := 1.0
	if module != null and not _has_battlehead():
		var vdir := v_pre.normalized() if v_pre.length_squared() > 0.0001 else Vector2.RIGHT
		fw = module.def.frontal_width(vdir)
		var verdict := ImpactRules.resolve_penetration(
			mass, fw, wall_armor, v_pre, normal, _impact_mods())
		if verdict == "pierce" and not is_terrain:
			kind = "pierce"
		elif verdict == "ricochet":
			kind = "ricochet"
	# 可破坏墙：撞击伤害走 §6.2 同一口径（ImpactRules.wall_impact_damage），不新增公式。
	# 跳弹只用法向速度分量参与结算（§520）；贯穿与正面命中用入射全速。
	var wall_damage := 0.0
	if module != null and wall is NatureBlocker \
			and (wall as NatureBlocker).destructible():
		var v_rel := v_pre.length()
		if kind == "ricochet":
			v_rel = absf(v_pre.dot(normal))
		wall_damage = ImpactRules.wall_impact_damage(
			mass, module.def.armor, wall_armor, v_rel, kind,
			ImpactRules.RICOCHET_DAMAGE_SCALE)
	_pending_impacts.append({
		"kind": kind + "_wall",
		"other": wall,
		"normal": normal,
		"wall_damage": wall_damage,
		# §29.10：穿透速度保留按穿甲裕度现算（穿得越勉强掉速越多）
		"speed_keep": ImpactRules.pierce_speed_keep_of(
			mass, fw, wall_armor, absf(v_pre.dot(normal)), _impact_mods())
			if kind == "pierce" else 1.0,
	})


func _on_body_shape_exited(_rid: RID, other: Node, _other_shape: int, local_shape: int) -> void:
	if not (other is AssemblyBody):
		return
	var module = module_for_shape(local_shape)
	if module == null:
		return
	_crush_contacts.erase(crush_key(other, module))


## 把子弹撞墙的撞击伤害打到可破坏墙上。
## 无敌墙（max_hp<=0）与已摧毁墙由 NatureBlocker.take_damage 自己忽略，这里不重复判。
## 走 collision_damage_enabled 开关：调试模式屏蔽伤害时，这也不该扣血。
func _apply_wall_impact_damage(e: Dictionary) -> void:
	if not collision_damage_enabled:
		return
	var amount := float(e.get("wall_damage", 0.0))
	if amount <= 0.0:
		return
	var wall = e.get("other")
	if wall is NatureBlocker and is_instance_valid(wall):
		(wall as NatureBlocker).take_damage(amount)


## 进入接触时判断"这条边能不能碾"：只有本模块带 Crush 能力才登记。
## 方向和速度留到结算时再判，因为这里拿不到稳定的接触法线。
func _register_crush(other: AssemblyBody, other_shape: int, local_shape: int) -> void:
	var module = module_for_shape(local_shape)
	if module == null or crush_ability(module) == null:
		return
	_crush_contacts[crush_key(other, module)] = {
		"other": other,
		"other_module": other.module_for_shape(other_shape),
		"module": module,
	}


## 某个模块当前压住的目标（供 Crush 能力每帧结算）
func crush_targets(module) -> Array:
	var out: Array = []
	for k in _crush_contacts:
		var c = _crush_contacts[k]
		if c["module"] == module:
			out.append(c)
	return out


## 这个模块上有没有碾压能力（没有就完全不必登记接触）
func crush_ability(module):
	for e in abilities:
		if e["module"] == module and e["ability"] is Abilities.Crush:
			return e["ability"]
	return null


## 碾压冷却的键：同一块带碾压的模块对同一个目标共用一条计时
func crush_key(other, module) -> String:
	return "%d:%d" % [other.get_instance_id(), module.uid]


## 是否满足"正在碾"：速度够快，且速度方向指向被压住的那个物体。
## 侧蹭、被顶住、原地转向都不算，不然停着贴上去也能白嫖伤害。
func is_crushing(other, module, min_speed: float, aim_dot: float) -> bool:
	var v := linear_velocity
	if v.length() < min_speed:
		return false
	var my_pos: Vector2 = module_world_xform(module).origin
	var to_other: Vector2 = other.global_position - my_pos
	if to_other.length_squared() < 1.0:
		return false
	return v.normalized().dot(to_other.normalized()) > aim_dot


## 撞击伤害的登记部分。一次接触两侧都会收到回调。
## 弹道体必须自己记账（它要拿命中的面判跳弹/穿透），其余按 instance_id 小的一方记账，
## 避免同一碰撞被结算两次。
func _record_impact(o: AssemblyBody, other_shape: int, local_shape: int,
		other_module_override = null, other_shape_owner = null) -> void:
	if modules.is_empty() or o.modules.is_empty():
		return
	# 弹道体自己记账（它要拿命中的面判跳弹/穿透）；
	# 两个弹道体相撞只让 id 小的记；其余按 id 小的一方记，保证一次碰撞只结算一次。
	if o.is_ballistic:
		if not is_ballistic or get_instance_id() > o.get_instance_id():
			return
	elif not is_ballistic and get_instance_id() > o.get_instance_id():
		return
	var my_module = module_for_shape(local_shape)
	var other_module = other_module_override if other_module_override != null \
		else o.module_for_shape(other_shape)
	if my_module == null or other_module == null:
		return
	# 冷却按「目标模块」计：一次撞击同一刚体上的两块模块应各自独立结算。
	var now := Time.get_ticks_msec()
	var key := "%d:%d" % [o.get_instance_id(), other_module.uid]
	if now - int(_impact_cooldown.get(key, -1000000)) < IMPACT_COOLDOWN_MS:
		return
	var v_rel := (_prev_velocity - o._prev_velocity).length()
	if v_rel < ImpactRules.MIN_SPEED:
		return
	_impact_cooldown[key] = now

	var kind := "impact"
	var normal := Vector2.ZERO
	var use_speed := v_rel
	var speed_keep := 1.0
	if is_ballistic:
		var n_xf = o.module_world_xform(other_module) if other_shape_owner != null else null
		normal = _face_normal_at(other_shape_owner if other_shape_owner != null else o,
			other_shape, global_position, n_xf)
		if normal != Vector2.ZERO:
			# §29.10 物理判定（阶段 7）：穿透/跳弹从入射几何 × 材质硬度推导。
			# **弹体对弹体恒正面撞击**：拦截弹的职责是引爆目标，穿透会让拦截
			# 变成"穿过去不炸"——拦截语义优先于穿甲物理（ciws 引爆导弹）。
			# 带效果载荷的弹不进判定：碰上就起效（爆炸/EMP/油漆）。
			if not o.is_ballistic and not _has_battlehead():
				var vdir := _prev_velocity.normalized() \
					if _prev_velocity.length_squared() > 0.0001 else Vector2.RIGHT
				var verdict := ImpactRules.resolve_penetration(
					mass, my_module.def.frontal_width(vdir),
					other_module.def.armor, _prev_velocity, normal, _impact_mods())
				if verdict == "ricochet":
					kind = "ricochet"
					use_speed = absf(_prev_velocity.dot(normal))
				elif verdict == "pierce":
					kind = "pierce"
					speed_keep = ImpactRules.pierce_speed_keep_of(
						mass, my_module.def.frontal_width(vdir),
						other_module.def.armor, absf(_prev_velocity.dot(normal)),
						_impact_mods())

	var r := ImpactRules.split(mass, my_module.def.armor, o.mass, other_module.def.armor, use_speed)
	var my_damage: float = r["a"]
	var other_damage: float = r["b"]
	if kind == "pierce":
		my_damage = 0.0
	elif kind == "ricochet":
		my_damage *= ImpactRules.RICOCHET_DAMAGE_SCALE
		other_damage *= ImpactRules.RICOCHET_DAMAGE_SCALE
	# 干扰弹的物理伤害不特殊处理：它质量与装甲都很低，`ImpactRules.split` 自然给出很小的数。
	# 系统里没有"预设伤害值"，所以也不该为干扰弹写一条"伤害清零"的特例。
	# 极限受力：同一份冲量给两侧各自造成的 Δv，超过极限的那一侧当场析构。
	# 判定在这里、执行在 `_resolve_impacts`——物理回调里不能改拓扑。
	# 穿透时子弹自身不吃这一份（与伤害的豁免同源），否则所有穿甲弹都会自碎。
	var j: float = ImpactRules.impulse(mass, o.mass, use_speed)
	var break_my = my_module if j / maxf(mass, 0.0001) > ImpactRules.BREAK_DV else null
	var break_other = other_module if j / maxf(o.mass, 0.0001) > ImpactRules.BREAK_DV else null
	if kind == "pierce":
		break_my = null
	_pending_impacts.append({
		"kind": kind,
		"other": o,
		"other_proxy": other_shape_owner,
		"my_module": my_module,
		"other_module": other_module,
		"normal": normal,
		"my_damage": my_damage,
		"other_damage": other_damage,
		"emp": emp_charge,
		"ignore_core": ignore_core if is_ballistic else null,
		"break_my": break_my,
		"break_other": break_other,
		# §29.10：穿透速度保留按穿甲裕度现算
		"speed_keep": speed_keep,
	})
	# 爆炸：弹头正面命中时炸开一片寿命极短的伤害性 Nature
	# （跳弹与穿透不炸，只有真正"打在东西上"才炸）
	if collision_damage_enabled and kind == "impact" and _explodes():
		# 平面按引爆瞬间的实际高度：榴弹在地面高度炸开就只伤地面目标
		_spawn_explosion(_airborne_altitude())


## 在当前位置生成一片爆炸伤害区。它只表达 damage 属性，不改通行与摩擦。
## 接触回调发生在物理查询刷洗中，这时直接建 Area2D 会被引擎拒绝
## （"Can't change this state while flushing queries"），所以必须延后一帧再建。
## 参数读**聚合值**（§29.3 阶段 5：能力优先聚合，见 _rebuild_projectile），
## 不再直接读 def 字段。
func _spawn_explosion(air: bool) -> void:
	var parent := get_parent()
	if parent == null:
		return
	# 延后调用必须挂在父节点上，不能挂在弹体自己身上：
	# 弹体可能在同一次接触里就被打没，挂在它身上的延后调用会静默丢失爆炸。
	var e := DamageNature.make_explosion(
		global_position,
		explode_radius,
		explode_dps,
		explode_lifetime,
		lifecycle,
		air,
		explode_impulse
	)
	e.owner_assembly = self
	parent.call_deferred("add_child", e)


## 帧首结算撞击：伤害可能把模块打成 disabled 并触发重烘焙，
## 必须在物理步之外做，不能在接触回调里做。
func _resolve_impacts() -> void:
	if _pending_impacts.is_empty():
		return
	var pending := _pending_impacts
	_pending_impacts = []
	for e in pending:
		if e["kind"] == "break_wall":
			if collision_damage_enabled and lifecycle != null:
				lifecycle.break_module(self, e["module"])
			continue
		if e["kind"] == "ricochet_wall":
			_apply_wall_impact_damage(e)
			_ricochet_off(e["normal"])
			continue
		if e["kind"] == "pierce_wall":
			_apply_wall_impact_damage(e)
			add_collision_exception_with(e["other"])
			linear_velocity = _prev_velocity * float(e.get("speed_keep", 1.0))
			continue
		if e["kind"] == "destroy_wall":
			# 撞击伤害先打（§443 对可破坏墙解除豁免）；无敌墙由 take_damage 自己忽略。
			_apply_wall_impact_damage(e)
			# 调试模式只屏蔽伤害：整块析构也属于碰撞后果，一并跳过
			if collision_damage_enabled:
				# 带战斗部的弹撞墙不是"消失"，是撞在墙上炸开——贴墙开炮的惩罚就从这里来。
				# 判据是"有没有爆炸半径"，不是"有没有高度"：退化直射的平射弹也应该炸。
				# 用户 12-20 拍板：榴弹撞击伤害 + 引爆伤害叠加（墙掉血更快，是有意选择）。
				# 引信保险（§29.4 阶段 5）：装定 delay 未到 = 哑弹——撞墙照常碎，不炸。
				# 解保的意义就是这一条：出膛 X 秒内撞到任何东西都不殉爆。
				if _explodes() and fuse_armed(&"bullet_detonate"):
					_detonate()
				else:
					_destroy_self()
			continue

		var o = e["other"]
		if not is_instance_valid(o):
			continue
		# 己方模块不吃这一发的伤害：判据是"谁写得动这块"，不是"在不在同一个刚体"。
		# 强制对接后敌我同体，按刚体整块豁免会把焊上来的敌件变成无敌。
		var ig = e.get("ignore_core")
		if ig != null and e["other_module"] != null and o.signal_source(e["other_module"]) == ig:
			# 己方模块：**连碰撞都不发生**，且只豁免这一块模块的代理，
			# 同一刚体上其余模块照常可命中（不按整块刚体豁免）。
			var proxy = e.get("other_proxy", null)
			if is_ballistic and is_instance_valid(proxy):
				_set_proxy_exception(proxy, "friendly", true)
			continue
		# 极限受力：一击的 Δv 超过极限的那一侧直接析构。先析构再结算伤害——
		# 析构后模块 state 已是 DESTROYED，`lifecycle.damage` 会自己跳过，不会二次扣血。
		if collision_damage_enabled and lifecycle != null and e.get("break_my") != null:
			lifecycle.break_module(self, e["break_my"])
		if collision_damage_enabled and is_instance_valid(o) and o.lifecycle != null \
				and e.get("break_other") != null:
			o.lifecycle.break_module(o, e["break_other"])
		if collision_damage_enabled and e["my_damage"] > 0.0 and lifecycle != null:
			lifecycle.damage(self, e["my_module"], e["my_damage"], Types.DMG_KINETIC,
				o.striker_of(e["other_module"]))
		# 上面可能已经把本体重烘焙（甚至析构），对方仍要独立结算
		if collision_damage_enabled and is_instance_valid(o) and e["other_damage"] > 0.0 and o.lifecycle != null:
			o.lifecycle.damage(o, e["other_module"], e["other_damage"], Types.DMG_KINETIC,
				striker_of(e["my_module"]))
		if collision_damage_enabled and e["emp"] > 0.0 and is_instance_valid(o) and o.lifecycle != null:
			o.lifecycle.jam(o, e["other_module"], e["emp"])
		# 弹体正面命中：把"谁打中了谁"交给开枪那块模块的能力（富尔顿靠它在弹头贴上时起窗口）。
		# 与伤害归属同一条 `striker_of()`：这一条**不要求造成伤害**——慢而轻的弹头
		# 常常打不掉血，但贴上了就是贴上了。蹭开 / 穿透不算打上。
		if is_ballistic and e["kind"] == "impact":
			var shooter = striker_of(e["my_module"])
			if shooter != null and is_instance_valid(shooter) and shooter.def != null:
				for ab in shooter.def.abilities:
					ab.on_hit(shooter.assembly, shooter, e["other_module"], e["kind"])
		if is_queued_for_deletion() or not is_instance_valid(o):
			continue
		if e["kind"] == "ricochet":
			_ricochet_off(e["normal"])
		elif e["kind"] == "pierce":
			# 穿透：只豁免被打穿的那一块模块代理，同体其余模块照常挡弹
			var proxy = e.get("other_proxy", null)
			if is_instance_valid(proxy):
				_set_proxy_exception(proxy, "pierce", true)
			linear_velocity = _prev_velocity * float(e.get("speed_keep", 1.0))
		elif e["kind"] == "impact":
			# 对方被打没了（整块析构）就不再阻挡：恢复入射速度继续飞。
			# 只是模块被打瘫的话，死重仍在，物理上照样挡着，不恢复。
			if not is_instance_valid(o) or o.is_queued_for_deletion():
				linear_velocity = _prev_velocity


## 全反射：法向分量翻向、切向不变，乘保留比（§29.10：引擎常数 RICOCHET_KEEP，
## 理想反射不损失，常数代表撞击面的塑性耗散）。
func _ricochet_off(normal: Vector2) -> void:
	var reflected := (_prev_velocity - 2.0 * _prev_velocity.dot(normal) * normal) \
		* ImpactRules.RICOCHET_KEEP
	# 反射后跌破零伤线 = 这颗弹已经物理上无害（ImpactRules.MIN_SPEED 之下
	# 命中恒为 0 伤害），就地析构——与飞行中的无害析构同一口径。
	if reflected.length() < ImpactRules.MIN_SPEED:
		_destroy_self()
		return
	linear_velocity = reflected


func _destroy_self() -> void:
	if lifecycle != null:
		lifecycle.destroy(self)
	else:
		queue_free()


func _rebuild_drift() -> void:
	drift_trigger = 0.0
	drift_restable = 0.0
	drift_angle_trigger = 0.0
	drift_angle_restable = 0.0
	max_reverse_speed = 0.0
	drifting = false
	for m in modules:
		if not m.is_active():
			continue
		max_reverse_speed = maxf(max_reverse_speed, m.def.max_reverse_speed)
		# 轮式执行器内建漂移档（§29.28）：轮式天生"速度超限会漂移"，
		# 不需要玩家再配手刹圆（手刹圆给的是按空格强漂的输入通道）。
		# 数值取自轮式载具实测手感，写死在 Thruster 类型上，不是参数。
		for ab in m.def.abilities:
			if ab is Abilities.Thruster and ab.act_type == ModuleDef.CHASSIS_WHEEL \
					and not (ab.specs as Array).is_empty():
				if Abilities.Thruster.WHEEL_DRIFT_TRIGGER > drift_trigger:
					drift_trigger = Abilities.Thruster.WHEEL_DRIFT_TRIGGER
					drift_restable = Abilities.Thruster.WHEEL_DRIFT_RESTABLE
					drift_angle_trigger = Abilities.Thruster.WHEEL_DRIFT_ANGLE_TRIGGER
					drift_angle_restable = Abilities.Thruster.WHEEL_DRIFT_ANGLE_RESTABLE
		if m.def.drift_trigger > drift_trigger:
			drift_trigger = m.def.drift_trigger
			drift_restable = m.def.drift_restable
			drift_angle_trigger = m.def.drift_angle_trigger
			drift_angle_restable = m.def.drift_angle_restable


## 抛射体参数汇总：**is_ballistic 由发射路径打标**（§29.12，2026-12-31 用户定音
## ——被 spawn 出来的才是弹体，不在 bake 时从 d.ballistic 聚合），本函数只负责：
## —— §29.9 drag 物理化（2027-01-01 阶段 6，DESIGN 29.9）——
## 空气阻力从**形状**自然涌现：真实阻力 ∝ v²（F = COEF·形状比·v²），引擎用
## 线性阻尼实现——返回**等效线性 damp** = COEF × 投影宽/√面积 × 速度（线性
## damp × v = v² 阻力）。以 dir 为视线看多边形：长边朝前飞阻力小、翻滚横过来
## 阻力暴增——失稳减速是涌现行为，白赚。低速自保护（v² 在低速时几乎为零）
## 让弹（900 速）与车（300 速）共用一个系数天然可行。`air_drag` 字段退役
## （数据不再读），本方法取而代之。
## 聚合口径（2027-01-01 用户实测纠偏：长串 vs 宽排读数一样，逐模块取最大
## 根本不随摆放变）：**整装配体**投影宽 ÷ √总面积——所有活模块的多边形经
## local_xform 摆进装配体坐标系，取整体在垂直于 dir 轴上的投影宽度；面积取
## 活模块面积之和。同样的装甲，码成沿速度的长条阻力小、摊成宽排阻力大，
## 排布本身参与物理。曲射弹保持真空（返回 0）——闭式射程解依赖真空弹道。
func shape_drag(dir: Vector2, speed: float) -> float:
	if is_lob or modules.is_empty():
		return 0.0
	var nd := dir.normalized() if dir.length_squared() > 0.0001 else Vector2.RIGHT
	var n := nd.rotated(PI * 0.5)
	var lo := INF
	var hi := -INF
	var area := 0.0
	var any := false
	for m in modules:
		if m.state == Types.State.DESTROYED:
			continue
		any = true
		area += absf(m.def.polygon_area())
		var xf: Transform2D = m.local_xform
		for p in m.def.polygon:
			var d: float = (xf * (p as Vector2)).dot(n)
			lo = minf(lo, d)
			hi = maxf(hi, d)
	if not any or area <= 0.0:
		return 0.0
	var width := hi - lo
	var ratio := 1.0 if width <= 0.0 else width / sqrt(area)
	return ModuleDef.SHAPE_DRAG_COEF * ratio * maxf(speed, 0.0)


## ① 从弹种定义聚合碎片的物理性质（寿命/EMP/涂装/曲射）——
##    弹道属性是"这块碎片的物理性质"，跟它还能不能用无关：功能血量打空
##    （WRECK）之后它仍是一块会飞的碎片，寿命与低速自毁必须继续生效，
##    否则残骸会永远留在场上——这正是"打中后停住的子弹堆成一片"的成因；
##    （§29.10 阶段 7：跳弹/穿透聚合段退役，判定物理化见 ImpactRules.resolve_penetration）
## ② 撤标：模块全灭（DESTROYED）翻回 false，对齐旧聚合语义。残骸（WRECK）
##    不算灭——标志保持，行为不变。
func _rebuild_projectile() -> void:
	projectile_lifetime = 0.0
	emp_charge = 0.0
	paint_charge = 0.0
	explode_radius = 0.0
	explode_dps = 0.0
	explode_lifetime = 0.1
	explode_impulse = 0.0
	is_lob = false
	gravity = 0.0
	has_lob_def = false
	for m in modules:
		if m.state == Types.State.DESTROYED:
			continue
		var d = m.def
		# 曲射弹：高度由重力积分（直射弹的高度沿瞄准剖面推进，见 _tick_altitude）。
		# 重力按弹种取，武器不参与积分。
		if d.grenade:
			is_lob = true
			has_lob_def = true
			gravity = d.gravity
		projectile_lifetime = maxf(projectile_lifetime, d.projectile_lifetime)
		# §29.27 S5：弹道字段群已归 bullet_* 能力对象，模块层九个字段是透明代理
		# ——兼容期双轨退场，这里统一读代理（旧弹道 JSON 写法也落到同一个能力）。
		emp_charge = maxf(emp_charge, d.emp_charge)
		paint_charge = maxf(paint_charge, d.paint_charge)
		explode_radius = maxf(explode_radius, d.explode_radius)
		explode_dps = maxf(explode_dps, d.explode_dps)
		explode_lifetime = maxf(explode_lifetime, d.explode_lifetime)
		explode_impulse = maxf(explode_impulse, d.explode_impulse)
	# 撤标判据（§29.12）：没有一块活着的模块 = 全灭，翻回 false。
	var live := false
	for m in modules:
		if m.state != Types.State.DESTROYED:
			live = true
			break
	if not live:
		is_ballistic = false
	# 抛射体的线性阻尼改由 **形状阻力** 每帧供给（§29.9 阶段 6，2027-01-01）：
	# 不再读弹种 air_drag 字段（已退役），初值按正向飞行取一次，step_physics
	# 每帧按当前速度方向重算。曲射弹保持真空抛体——闭式射程解与预览线依赖
	# 真空弹道，不进这一条。
	if is_ballistic:
		linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
		linear_damp = 0.0 if (is_lob or has_lob_def) \
			else shape_drag(Vector2.RIGHT, linear_velocity.length())
		# 连续碰撞：拦截弹 1500 对炮弹 820，闭合速度 2300 px/s；
		# 60Hz 物理帧走 38px，比两个形状半径之和还大，不开 CCD 会互相穿过去。
		continuous_cd = RigidBody2D.CCD_MODE_CAST_SHAPE
	else:
		continuous_cd = RigidBody2D.CCD_MODE_DISABLED


## 射击平面：弹体统一占 LAYER_BULLET（2026-12-22 二定音）。
## 掩码含 NATURE/TERRAIN（撞墙/地形）与 MODULE_PROXY（逐模块打载具与空中单位），
## **不含 ARTIFACT / AIR**——弹体不再撞装配体主刚体，改由每块模块各自的代理
## 承担接触，这样碰撞例外才能逐模块生效；**也不含 BULLET**——弹体之间没有
## 物理碰撞，拦截改由高度容差的互撞检查负责（`_tick_interceptions`）。
func _apply_plane() -> void:
	var air := false
	if is_ballistic:
		collision_layer = Types.LAYER_BULLET
		collision_mask = Types.LAYER_NATURE | Types.LAYER_MODULE_PROXY \
			| Types.LAYER_TERRAIN
		return
	for proxy in _module_proxies.values():
		(proxy as StaticBody2D).collision_mask = Types.LAYER_BULLET
	for m in modules:
		if m.def.air_plane:
			air = true
			break
	if air:
		collision_layer = Types.LAYER_AIR
		collision_mask = Types.LAYER_AIR
	else:
		collision_layer = Types.LAYER_ARTIFACT
		# LAYER_TERRAIN 必须在（B6）：地形高度区域的真实碰撞体在这里等着——
		# 本函数在每次装配重建时都会覆盖 _ready 的 mask，漏了它例外移除
		# 也不会有任何碰撞（车直接开上 180 崖，用户 12-21 实测）。
		# 挡与不挡由 _refresh_terrain_touch 的碰撞例外决定，掩码只负责"能检测"。
		collision_mask = Types.LAYER_NATURE | Types.LAYER_ARTIFACT | Types.LAYER_TERRAIN
		# 矮障碍只挡"爬不上去"的底盘。四档里只有轮式的系数是 0，
		# 所以只有它把矮障碍层放进掩码——其余三档物理上直接穿过，改走软减速。
		if ModuleDef.chassis_scale(chassis) <= 0.0:
			collision_mask |= Types.LAYER_LOW_OBSTACLE


## 汇总底盘类型：取所有活跃模块里**最差**的一档。
## 为什么取最差：矮障碍挡的是"整车能不能爬上去"，履带车头接了块轮式底盘不会变强。
func _rebuild_chassis() -> void:
	chassis = ModuleDef.CHASSIS_NONE
	var worst := -1.0
	for m in modules:
		if not m.is_active() or m.def.chassis == ModuleDef.CHASSIS_NONE:
			continue
		var s: float = ModuleDef.chassis_scale(m.def.chassis)
		if worst < 0.0 or s < worst:
			worst = s
			chassis = m.def.chassis


## 每帧刷新支撑关系。判定用**模块级**而不是整车级：
## 车头悬空时，车尾的腿不该凭空蹬地，也不该吃到甲板的摩擦。
## 命中规则很简单——某个模块的世界质心落在别人某块"可通行模块"的多边形内。
## 不做射线、不做接触回调：可通行模块根本没有碰撞形状，物理层看不见它。
## 简化：同时压在两块甲板上时只认最后命中的那个；现在的关卡不会重叠。
func _refresh_support() -> void:
	_on_support.clear()
	support = null
	# 支撑面自身能提供的摩擦下限：踩中多个面时取最涩的那个，没踩任何面时为 0。
	var grip_floor := 0.0
	for other in _all_bodies:
		if other == self or not is_instance_valid(other):
			continue
		for om in other.modules:
			# 同样问实例：船体墙被打穿后变地板，才应该成为可踩的支撑面。
			if not om.is_passable() or not om.is_active():
				continue
			var inv: Transform2D = other.module_world_xform(om).affine_inverse()
			var poly: PackedVector2Array = om.def.polygon
			var hit := false
			for m in modules:
				if _on_support.has(m) or not m.is_active():
					continue
				var world_pt: Vector2 = module_world_position(m)
				if Geometry2D.is_point_in_polygon(inv * world_pt, poly):
					support = other
					_on_support[m] = true
					hit = true
			if hit:
				grip_floor = maxf(grip_floor, om.def.surface_grip)
	# 参考点用**整车质心**的世界投影，不是"最后命中的那块模块的质心"。
	# 甲板在自转时，不同位置上的甲板速度差别是 ω×r；取哪一块当参考全看遍历顺序，
	# 车一挪动参考点就跳一下，摩擦会把整车往"那一块的甲板速度"上拽——
	# 表现就是被魔毯甩下去。质心是全车唯一、与遍历顺序无关的点。
	if support != null:
		_support_point = global_transform * center_of_mass
	_support_grip = grip_floor


## 世界点在"我的"运动参考系里的速度（含 ω×r）。
## 摩擦参考系与动量反作用都读这一个函数，保证"平台平移"和"平台旋转"用同一套公式。
##
## **参考点必须是质心**：RigidBody2D 的 `linear_velocity` 是质心速度，自转也是绕质心转的，
## 所以刚体速度场是 v(p) = v_质心 + ω × (p − 质心)。
## 原来拿 `global_position`（刚体原点）当参考点时，质心偏离原点的刚体（母舰这种
## 墙/甲板/舰桥不对称拼出来的）会多算一项 ω × (质心 − 原点)——一个**恒定**的假速度。
##
## **ω×r 的方向**：Transform2D 的旋转是 [[cosθ, −sinθ], [sinθ, cosθ]]，对 θ 求导在 θ=0 处是
## `(−y, x)`，所以角速度贡献 = ω·(−r.y, r.x)。
## 注意 Godot 的 `Vector2.orthogonal()` 返回的是 `(y, −x)`——正好**反过来**，
## 拿它当 ω×r 会得到一个方向相反的点速度。船自转时车就会以 2·|ω×r| 的速度
## 相对甲板往后滑（实测 24 px/s，几秒就滑出无线半径，这正是用户报的"转向被甩出去"）。
func velocity_at_world(p: Vector2) -> Vector2:
	var r := p - (global_transform * center_of_mass)
	return linear_velocity + Vector2(-r.y, r.x) * angular_velocity


## 本刚体有几块模块正踩在支撑上（HUD 与探针用）。
func support_count() -> int:
	return _on_support.size()


## 每帧刷新"当前压在矮障碍上"的系数。
## 系数为 0 的底盘（轮式）不进这条：它被掩码挡住，压根不会有重叠。
## 重叠用形状查询逐模块判定，而不是让矮障碍和车产生物理接触——
## 能过的底盘本来就不该被它挡住，"重叠"在这里只是减速判定。
func _refresh_low_obstacle() -> void:
	var s: float = ModuleDef.chassis_scale(chassis)
	low_obstacle_scale = s if (s > 0.0 and s < 1.0 and _touching_low_obstacle()) else 1.0


## 每帧刷新首触 Δ 档位通过系数（B1+B2，DESIGN §766-771）。
## 接触点以前方三个探测点近似（B2 多接触点）：车心沿操控前向探出 SLOPE_PROBE_DIST，
## 再向左右各偏 0.6×clearance_radius（半车宽量级）——车头即将接触地面的三个采样。
## Δ = 探测点地形高度 − 车心地形高度（§766 判据，首触状态机 B6 再上）。
## 多点取最小 Δ 判决（对通过最有利的接触点代表整车）→ 量化档位 → 通过系数；
## 档 3+ 由 B6 碰撞例外挡（碰撞时不偷油门），系数恒 1.0；斜坡连续爬升时
## 探测点与车心的高差只有几 px，恒档 0，全速——斜坡速度效应归 B4。
func _refresh_slope_scale(delta: float) -> void:
	slope_scale = 1.0
	downhill_drag = 1.0
	_fall_cd = maxf(_fall_cd - delta, 0.0)
	if nature == null:
		return
	var fwd := get_control_forward()
	if fwd.length() < 0.001:
		return
	var fwd_n := fwd.normalized()
	var perp := Vector2(-fwd_n.y, fwd_n.x)
	var half_w: float = clearance_radius() * 0.6
	var center_h: float = TerrainRulesScript.height_at(nature, global_position)
	var deltas: Array = []
	var min_d := INF
	for off: float in [0.0, half_w, -half_w]:
		var probe := global_position + fwd_n * SLOPE_PROBE_DIST + perp * off
		var d: float = TerrainRulesScript.height_at(nature, probe) - center_h
		deltas.append(d)
		min_d = minf(min_d, d)
	var tier := TerrainRulesScript.slope_tier_min(deltas, SLOPE_TIER_HEIGHT)
	# 底盘维度（DESIGN §806）：悬浮 0-2 档不减速，≥3 档仍挡；其余底盘走标准表
	slope_scale = TerrainRulesScript.slope_pass_factor(tier, chassis == ModuleDef.CHASSIS_HOVER)
	# 下坡阻力（B4）：探测点比车心低 = 车头朝下坡，档位只削摩擦（手感），推力不动
	downhill_drag = TerrainRulesScript.slope_downhill_drag(min_d, SLOPE_TIER_HEIGHT)
	# 跌落伤害（B5）：车心高度骤降 ≥3 档 = 从上不去的坡"硬下来"，按底盘减免结算；
	# 斜坡连续下降每帧只有几 px，永远不会触发——"能上去的坡下来不伤"自动成立。
	# 弹头类豁免（2026-12-21 用户定）：抛射体的落地本来就是引爆/结算终点，
	# 不再有"载具从崖上摔下来"的语义——不扣血、不出跌落提示圈。
	if not is_ballistic and _fall_cd <= 0.0 and _prev_center_h < INF:
		var drop := _prev_center_h - center_h
		if drop >= SLOPE_TIER_HEIGHT * 3.0:
			_apply_fall_damage(drop)
			_fall_cd = FALL_DAMAGE_COOLDOWN
	_prev_center_h = center_h


## 跌落伤害结算（B5，DESIGN §786-788）：每块模块受同样伤害（总伤害随模块数
## 自然增长，等价于随质量增长），底盘减免在 ModuleDef.chassis_fall_factor。
## 弹头类（is_ballistic）不进本函数——触发点已豁免（2026-12-21 用户定）。
## 走 lifecycle.damage 通用口径；量级待拍（§810 建议每模块 20 HP）。
func _apply_fall_damage(drop: float) -> void:
	if lifecycle == null or is_ballistic:
		return
	var tier := TerrainRulesScript.slope_tier(drop, SLOPE_TIER_HEIGHT)
	var amount: float = TerrainRulesScript.fall_damage_per_module(
		tier, ModuleDef.chassis_fall_factor(chassis), FALL_DAMAGE_PER_MODULE)
	if amount <= 0.0:
		return
	# 零伤害提示圈（用户 12-21）：爆炸机制的视觉复用，伤害数值 0。
	# 半径略大于车体轮廓，让圈贴着车周而不是缩在模块之间。
	var parent := get_parent()
	if parent != null and is_instance_valid(parent):
		var hint = DamageNature.explosion(parent, global_position,
			clearance_radius() + 12.0, 0.0, FALL_HINT_LIFE, null)
		hint.color = FALL_HINT_COLOR
		hint.owner_assembly = self
	for m in modules:
		lifecycle.damage(self, m, amount, Types.DMG_KINETIC)


## ---- 静态邻差通行判定（2026-12-22 用户定，取代 B6 首触 Δ 制）----
## 判定数据全部静态预计算（NatureStack.pass_regions）：地形按"Nature 与
## 邻居的落差"分解为子区域；斜坡沿自身线性结构自然分档——纵向条走相对
## 落差（梯度门控），横向带走绝对落差 = 带高 − 行进方向带外平地高（"斜坡
## 侧面与侧面平地的高度差超阈值的位置，不能从侧面进入"，阶梯爬顶也被封死）。
## 载具侧唯一参数 = 底盘适应档位（ModuleDef.chassis_max_tier）。
## 每帧只做：环形探针区域归属查询 + 跨界档位比较 + 例外翻转切换——
## 不采样连续高度差，无状态机、无滞回、无"车心在层内"特判；
## 墙只存在于向上的边上（向下永远放行，跳崖自由，跌落伤害 B5 照旧）。
## 环形探针语义延续（2026-12-21 用户定）：判定永远领先于碰撞，360° 覆盖
## 转向/倒车/贴边横移都稳定；半径 = 轮廓 + 余量 + 约 3 帧位移的速度项。
func _refresh_terrain_touch() -> void:
	if nature == null:
		return
	# 弹体不走载具的通行档位：一旦中心进入高台区域，车用例外会把台体重新放行，
	# 子弹便从台体内部直接穿过去。弹体按**当前高度**对每条地形区域独立判挡：
	# 入射点当地地面高 > 弹体高度才实体挡弹（崖面），低于弹道的区段保持例外飞越。
	# 榴弹与直射弹走同一条规则（2026-12-22 二定音：AIR 层取消，全部按高度结算）。
	if is_ballistic:
		_refresh_ballistic_terrain()
		return
	# 惰性初始化：对所有通行区域保持碰撞例外（默认态 = 不碰撞，车自由行驶）。
	# no_climb 区域（墙砖）跳过：车的阻挡由砖块 NatureBlocker 本体承担，
	# 车不爬墙，例外状态归弹体判挡独占（墙=地形子类 2026-12-22）。
	if not _terrain_exceptions_ready:
		_terrain_exceptions_ready = true
		for reg in nature.pass_regions:
			if reg.body != null and not reg.no_climb:
				add_collision_exception_with(reg.body)
	var radius: float = clearance_radius()
	var ring_r: float = radius + maxf(8.0, radius * 0.12) + linear_velocity.length() * 0.05
	var center = nature.region_at(global_position)
	var max_tier := ModuleDef.chassis_max_tier(chassis)
	var blocked := {}
	# 驶离方向基准（2026-12-29 用户报"跳崖被拍回"实修）：有速度用速度
	# （含倒车驶离），近静止用车头朝向（刹车停在边缘时车尾仍放行、
	# 车头对着墙仍挡）。纯侧向探针不豁免——沿崖平行行驶侧面仍要挡。
	var exit_dir := linear_velocity
	if exit_dir.length_squared() > 1.0:
		exit_dir = exit_dir.normalized()
	else:
		exit_dir = get_control_forward()
		if exit_dir.length_squared() < 0.000001:
			exit_dir = Vector2.ZERO
	for i in TOUCH_SAMPLE_N:
		var ang := TAU * float(i) / float(TOUCH_SAMPLE_N)
		var probe := global_position + Vector2(cos(ang), sin(ang)) * ring_r
		var reg = nature.region_at(probe)
		if reg == null or reg == center or reg.no_climb:
			continue
		# 向下跨界放行（§"向下永远放行，跳崖自由"）：探针在运动方向背后
		# 看到的高区域 = 车刚离开/正驶离的那块——环形探针半径大于车体
		# 半宽，车心出界后尾探针仍罩着它若干帧，例外若此刻恢复，砖块/
		# 地形本体就当墙把车拍回台内（弹回重跨还会被坠落冷却吞掉第二次
		# 结算）。车尾侧永远放行；正对区域的车头探针照常门控，倒车撞崖
		# 与迎面爬墙不受影响。
		if exit_dir != Vector2.ZERO \
				and exit_dir.dot(probe - global_position) < 0.0:
			continue
		var gate: float
		if center != null and center.band >= 0 and reg.band >= 0 \
				and center.layer == reg.layer and center.band != reg.band \
				and center.t_range == reg.t_range:
			# 同一纵向段内的横向跨带（从侧面爬上坡）：绝对门控 = 带高 − 行进方向带外平地高。
			# 必须限定"同一纵向段"：否则沿坡纵向爬升时，环形探针扫到前方两格、
			# 相邻横向带的高代表高度，会被误判成侧向阶梯登顶而把车顶在坡中段。
			var s_c: float = (global_position - center.o).dot(center.n)
			var s_p: float = (probe - reg.o).dot(reg.n)
			var side := 0 if s_p < s_c else 1
			gate = reg.height - reg.side_ground[side]
		else:
			# 外层进入 / 纵向步进 / 跨纵向段 / 常数层：相对落差（向下为负 → 放行）
			var h_center := 0.0 if center == null else float(center.height)
			gate = reg.height - h_center
		if gate <= 0.0:
			continue
		var tier := TerrainRulesScript.slope_tier(gate, SLOPE_TIER_HEIGHT)
		if tier > max_tier:
			blocked[reg] = true
	# 切换碰撞例外：只在判决翻转时动引擎（防每帧重复加删）。
	# no_climb 区域（墙砖）跳过：车的阻挡由砖块本体承担，例外归弹体判挡。
	for reg2 in nature.pass_regions:
		if reg2.body == null or reg2.no_climb:
			continue
		var want: bool = blocked.has(reg2)
		var was: bool = _pass_blocked.get(reg2, false)
		if want != was:
			_pass_blocked[reg2] = want
			if want:
				remove_collision_exception_with(reg2.body)
			else:
				add_collision_exception_with(reg2.body)


## 弹体 vs 地形高度区（2026-12-22 用户定；二定音后曲射与直射共用）：判挡
## 看**当前位置出发的弹道射线**，
## 不看目标区域的静态代表高度。邻接式判定（载具的 PassRegion 档位）暗含
## "进入者必从相邻区域进入"的假定——对载具成立，对子弹不成立：子弹能否
## 到达某处取决于炮口射线沿途的地形剖面，与视野遮蔽同源（
## TerrainRules.direct_fire_reach 是同一判据的解析版）。逐区域求弹道射线
## 的入射点，入射点的**当地地形高度** > 弹体当前高度才实体挡弹（崖面接触 →
## 跳弹/解体照旧）；入射点低于弹道（坡脚、缓坡外缘）保持例外飞越，
## 飞越途中地形爬升越线由 _tick_altitude 的撞面检查就地引爆。
func _refresh_ballistic_terrain() -> void:
	# 新弹体默认没有任何例外：先全量加一遍，再由下面的差分收回"入射点
	# 高于弹道高度"的那些。墙砖（no_climb 通行区域，body = NatureBlocker）
	# 也在同一张表里——墙=地形子类，判挡与地形同一个循环（2026-12-22）。
	if not _terrain_exceptions_ready:
		_terrain_exceptions_ready = true
		for reg in nature.pass_regions:
			if reg.body != null:
				add_collision_exception_with(reg.body)
				_pass_blocked[reg] = false
	var dir := linear_velocity
	if dir.length_squared() < 0.0001:
		return
	dir = dir.normalized()
	var from := global_position
	for reg in nature.pass_regions:
		if reg.body == null:
			continue
		var want_blocked: bool = _ray_entry_ground(reg, from, dir) > altitude + 0.001
		var was := bool(_pass_blocked.get(reg, false))
		if want_blocked != was:
			_pass_blocked[reg] = want_blocked
			if want_blocked:
				remove_collision_exception_with(reg.body)
			else:
				add_collision_exception_with(reg.body)


## 弹道射线进入某地形区域处的当地地面高；射线不经过该区域 → -INF（永不挡）。
## 已在区域内 → 取当前位置的地面高（飞越坡面途中的帧）。
func _ray_entry_ground(reg, from: Vector2, dir: Vector2) -> float:
	if reg.contains(from):
		return TerrainRulesScript.height_at(nature, from)
	var best := INF
	var poly: PackedVector2Array = reg.poly
	var n := poly.size()
	for i in n:
		var hit = Geometry2D.segment_intersects_segment(
			from, from + dir * 100000.0, poly[i], poly[(i + 1) % n])
		if hit != null:
			var t := from.distance_to(Vector2(hit))
			if t < best:
				best = t
	if best == INF:
		return -INF
	# 入射点沿弹道再进 1px 采样：贴边界处 height_at 才落到区域内侧。
	return TerrainRulesScript.height_at(nature, from + dir * (best + 1.0))


func _touching_low_obstacle() -> bool:
	var space := get_world_2d().direct_space_state
	if space == null:
		return false
	if _low_query_shape == null:
		_low_query_shape = ConvexPolygonShape2D.new()
	var q := PhysicsShapeQueryParameters2D.new()
	q.shape = _low_query_shape
	q.collision_mask = Types.LAYER_LOW_OBSTACLE
	q.collide_with_areas = false
	var xf := global_transform
	# 整车 AABB 预筛（2026-12-29 帧率批）：矮障碍在场上是稀疏物，绝大多数帧
	# 整车根本不在任何矮障碍附近——先用一个整车包围盒查一次，miss 直接判否，
	# 免掉逐模块十几连查（悬浮/履带车此前每帧每模块一次 intersect_shape）。
	# 命中才进逐模块精查：AABB 比模块并集大，精度不损失，语义不变。
	var lo := Vector2.INF
	var hi := -Vector2.INF
	for m0 in modules:
		if not m0.is_active():
			continue
		var mxf: Transform2D = xf * m0.local_xform
		for pt in m0.def.polygon:
			var wp: Vector2 = mxf * pt
			lo = lo.min(wp)
			hi = hi.max(wp)
	if lo.x > hi.x:
		return false
	_low_query_shape.points = PackedVector2Array([
		lo, Vector2(hi.x, lo.y), hi, Vector2(lo.x, hi.y)])
	q.transform = Transform2D.IDENTITY
	if space.intersect_shape(q, 1).is_empty():
		return false
	for m in modules:
		if not m.is_active():
			continue
		_low_query_shape.points = m.def.polygon
		q.transform = xf * m.local_xform
		if not space.intersect_shape(q, 1).is_empty():
			return true
	return false


## 弹体当前所在点的地表高度（统一高度模型 terrain_height_at）。
func _ground_altitude() -> float:
	return TerrainRulesScript.height_at(nature, global_position)


## 弹体是否处于"空中层"：判据是**相对地表**高度 ≥ H_AIR。
## AIR 层取消后（2026-12-22 二定音），这个判据只剩一个消费者：
## 引爆瞬间的爆炸平面（空中的爆炸只伤空中平面单位）。
func _airborne_altitude() -> bool:
	return altitude - _ground_altitude() >= Types.H_AIR


## 弹体高度推进。返回 true 表示本帧已经引爆、调用方必须停止处理。
## **所有弹体统一走这里**（2026-12-22 二定音：AIR 层取消，全部按高度结算）：
##   * 曲射（is_lob）：重力积分——v_altitude -= g·dt，真空抛体，闭式解有效；
##   * 直射：瞄准剖面推进——高度 = aim_z0 + slope × 已飞水平距离。水平速度
##     被空气阻力衰减时竖直分量同步衰减（每帧从水平速度现算），侧视直线
##     保持是直线；对空模式的剖面爬向 (瞄准点, H_SKY)，仰角随瞄准远近增减。
## 撞面/落地判据统一为 `altitude ≤ 当地地表高`：崖面/坡面/高台顶面/墙高
## 都从同一个高度模型出，撞面即炸、反斜面可越。已在物理判挡的区域跳过
## （接触结算管着，这里抢跑会把接触伤害一起吞掉）。
func _tick_altitude(delta: float) -> bool:
	if is_lob:
		v_altitude -= gravity * delta
	else:
		# 直射：竖直分量 = 水平速度 × 剖面斜率。水平减速 → 竖直同步减速，
		# 侧视轨迹始终是那条瞄准直线。
		if aim_dist > 1.0:
			v_altitude = linear_velocity.length() \
				* (aim_z1 - aim_z0) / aim_dist
	altitude += v_altitude * delta
	if nature != null:
		var reg = nature.region_at(global_position)
		# 已判挡的区域（含墙砖，墙=地形子类）跳过：交给接触结算
		# （跳弹/解体/撞伤墙），这里抢跑会把墙伤害和跳弹一起吞掉。
		var gated: bool = reg != null and bool(_pass_blocked.get(reg, false))
		if not gated and altitude <= TerrainRulesScript.height_at(nature, global_position):
			# 落地引爆（引信保险同撞墙：未解保的哑弹落地哑火销毁，不炸）
			if fuse_armed(&"bullet_detonate"):
				_detonate()
			else:
				_destroy_self()
			return true
	return false


## 下一帧坐标（2026-12-23 用户定音：物理只算一遍）：单步积分的只读窥视，
## 返回 Vector3(平面x, 平面y, 高度)。火控雷达两帧差分（当前帧 ↔ 下一帧）
## 求速度、解末端瞄准坐标——预测与真实积分共用同一份方程，永不分叉。
## 方程与上面 _tick_altitude + Godot 线性阻尼（DAMP_MODE_REPLACE，每步
## v *= 1 − damp·dt）逐条一致；不改任何状态。
func peek_next_frame() -> Vector3:
	var dt := 1.0 / 60.0
	var v: Vector2 = linear_velocity
	if not is_lob and linear_damp > 0.0:
		v *= maxf(0.0, 1.0 - linear_damp * dt)
	var v_alt_next := v_altitude
	if is_lob:
		v_alt_next -= gravity * dt
	elif aim_dist > 1.0:
		v_alt_next = v.length() * (aim_z1 - aim_z0) / aim_dist
	var p: Vector2 = global_transform * center_of_mass
	return Vector3(p.x + v.x * dt, p.y + v.y * dt, altitude + v_alt_next * dt)


## 弹体互相拦截（2026-12-22 用户定音第 6 条）：**高度差在 Types.INTERCEPT_TOL
## 以内、且俯视投影相遇**的弹体互相撞击——不管各自是怎么打出来的（曲射、
## 直射、对空、对地一视同仁）。被撞的双方就地引爆（有战斗部真炸，没有就地
## 消失），半路拦掉榴弹的拦截因此成立；高度差超出容差就是从头顶/脚下飞过。
## 弹体之间没有物理碰撞（层掩码不含 BULLET），拦截完全由本检查负责。
## 扫掠余量 = 相对速度 × 本帧时长：高速对撞（合速 2300px/s）一帧走 38px，
## 不放余量就会互相穿过。出生保护与同源豁免防止枪口自拦。
const INTERCEPT_BIRTH := 0.06

func _tick_interceptions(delta: float) -> bool:
	if _age < INTERCEPT_BIRTH:
		return false
	for other in _all_bodies:
		if other == self or not is_instance_valid(other) or other.is_queued_for_deletion():
			continue
		if not other.is_ballistic:
			continue
		# 同一对弹只由 instance_id 小的一方结算，避免双重引爆
		if other.get_instance_id() < get_instance_id():
			continue
		if other._age < INTERCEPT_BIRTH:
			continue
		# 同一台车打出来的弹互不拦截（2026-12-23 用户实测）：判据是"谁写得动这一发"
		# （`ignore_core`），不是枪的实例。两座近防炮一左一右装在车尾，出膛后弹道
		# 汇聚到同一点——按"同一把枪"判会让同车的两串弹在半空互撞自毁，
		# 观感就是"拦截弹在自己车前方一点消失"。
		if ignore_core != null and ignore_core == other.ignore_core:
			continue
		if damage_source != null and damage_source == other.damage_source:
			continue
		var rel_speed: float = (linear_velocity - other.linear_velocity).length()
		var reach: float = clearance_radius() + other.clearance_radius() \
			+ rel_speed * maxf(delta, 0.0)
		if global_position.distance_to(other.global_position) > reach:
			continue
		if absf(altitude - other.altitude) > Types.INTERCEPT_TOL:
			continue
		# 互相撞击：双方就地引爆（有战斗部真炸，没有就地消失）。
		other._detonate()
		_detonate()
		return true
	return false


## 弹体的"飞越目标"例外刷新：**命中区间判据**（2026-12-23 用户定音）——
## 弹高落在命中区间内才算打中（接触、撞击伤害、跳弹/贯穿都只发生在这个区间里）；
## 区间外一律例外飞掠。区间本体在 `TerrainRules.hit_band`：
##   * 地面载具：区间 [地表, 地表+底盘身高]。上界之外从车顶掠过（直射下潜的
##     弹降回区间 → 移除例外交给物理结算砸中车顶）；下界之外从车体正下方
##     的 2D 投影穿过，不算打中——从高台下方自下而上的对空攻击爬进玩家
##     所在地面~底盘区间时自然进入区间被击中，同一份判据无需特判。
##   * **悬浮车：下界抬到 车顶−20**——车体只厚 20，下面是悬浮高度，
##     从悬浮间隙里打过去的弹直接穿行（2026-12-23 用户：厚 20 的车体不该
##     被地面高度飞来的弹蹭到）。**只豁免撞击**：爆炸伤害是 2D 距离剂量
##     （`DamageNature.explosion`），与高度轴无关，悬浮车照样掉血。
##   * 空中单位（AIR 层且带高度，如巡航导弹）：高度差超容差 → 飞过；
##     进容差带 → 物理结算（打中）。
## 差分维护例外；离开邻近范围时必须把例外还回去，否则之后低飞会无声穿过。
func _refresh_shell_overheads() -> void:
	var near := {}
	var my_r := clearance_radius()
	for other in _all_bodies:
		if other == self or not is_instance_valid(other):
			continue
		if other.is_ballistic:
			continue
		if other.collision_layer & (Types.LAYER_ARTIFACT | Types.LAYER_AIR) == 0:
			continue
		var d := global_position.distance_to(other.global_position)
		if d > other.clearance_radius() + my_r + 24.0:
			continue
		var want_over := false
		if other.collision_layer == Types.LAYER_AIR and other.altitude > 0.0:
			want_over = absf(altitude - other.altitude) > Types.INTERCEPT_TOL
		else:
			# 命中区间（2026-12-23 用户定音）：弹高 ∈ [区间下界, 区间上界] 才算
			# 打中；区间外（车顶上方掠过 / 从车体正下方的 2D 投影穿过）飞掠。
			# 区间由 `TerrainRules.hit_band` 给出：普通底盘 = [地表, 地表+身高]；
			# **悬浮车 = [车顶−20, 车顶]**——车下有一条悬浮高度，从下面打过去的弹
			# 从悬浮间隙穿过，不命中（用户：厚 20 的车体不该被地面高度的弹蹭到）。
			var ground: float = TerrainRulesScript.height_at(nature, other.global_position)
			var band: Vector2 = TerrainRulesScript.hit_band(other.chassis, ground)
			want_over = not (altitude >= band.x and altitude <= band.y)
		for m in other.modules:
			var proxy = other._module_proxies.get(m, null)
			if is_instance_valid(proxy):
				near[proxy] = want_over
	# 离开邻近范围的代理撤掉 "over" 理由；若还有 "source"/"friendly"/"pierce"
	# 理由，统一账本会继续保留引擎例外，不会互相误删。
	for proxy in _proxy_exception_reasons.keys():
		if not near.has(proxy):
			_set_proxy_exception(proxy, "over", false)
	for proxy in near:
		_set_proxy_exception(proxy, "over", bool(near[proxy]))


## 这枚弹有没有战斗部：判据是"聚合的爆炸半径 > 0"（§29.3 阶段 5 能力优先
## 聚合，见 _rebuild_projectile），不是"有没有高度"。
## 退化直射的平射弹没有高度，但同样是会炸的炮弹。
## 战斗部还在不在：模块被打成残骸（WRECK）之后就不该再炸。
## 否则近防塔把它打没血了，它照样落地开花——"拦下来了"和"没拦住"看起来完全一样，
## 近防塔就白装了。已经炸开的伤害区不受影响（那是独立的 Nature）。
func _explodes() -> bool:
	if modules.is_empty():
		return false
	var m = modules[0]
	return explode_radius > 0.0 and m.state == Types.State.ACTIVE


## 落地/撞墙/引信到点的统一引爆：爆炸平面取引爆瞬间的实际高度，不取弹种常量。
## 只排除弹体自身，所以发射者在爆炸范围内照样吃伤害——贴墙开炮自炸是合法结果。
## 这里必须**同步**建伤害区：引爆后弹体立刻析构，如果像接触回调那样延后一帧，
## 延后调用的接收者（弹体自己）已经被释放，爆炸会静默丢失。
func _detonate() -> void:
	if _explodes():
		var parent := get_parent()
		if parent != null and is_instance_valid(parent):
			var d = DamageNature.explosion(
				parent,
				global_position,
				explode_radius,
				explode_dps,
				explode_lifetime,
				lifecycle,
				_airborne_altitude(),
				explode_impulse
			)
			# 爆炸的伤害同样归开枪的那一块（弹体已经要没了，不归它）
			if d != null:
				d.source_module = striker_of(modules[0])
				if paint_charge > 0.0:
					# 油漆弹（DESIGN EW 第 10 条）：零伤害的 nature 圈是涂装范围。
					# 圈内装配体全模块涂 stealth coating——构造即检（血量 ≤ 90%
					# 涂不上）、幂等、无倒计时、失效血量驱动；**不分敌我**：
					# 油漆落在谁身上谁变色，与干扰同款裁决。
					d.color = PAINT_COLOR
					_apply_paint(global_position, explode_radius)
	_destroy_self()


## 油漆弹涂装：圈内（同 explode_radius）装配体的全部 ACTIVE 模块尝试涂装。
func _apply_paint(at: Vector2, radius: float) -> int:
	var n := 0
	if sim == null or not is_instance_valid(sim):
		return 0
	for other in sim.assemblies:
		if not is_instance_valid(other):
			continue
		if other.global_position.distance_to(at) > radius:
			continue
		for m in other.modules:
			if m != null and is_instance_valid(m) and m.state == Types.State.ACTIVE \
					and m.apply_coating():
				n += 1
	print("[paint] 油漆弹引爆：半径 %.0f · 涂上 %d 块模块" % [radius, n])
	return n


## 推力方向与速度方向的夹角（滑移角）。没有推力时用控制器前向代替。
func _slip_angle() -> float:
	var v := linear_velocity
	if v.length() < 1.0:
		return 0.0
	var dir_world: Vector2
	if _net_thrust_dir.length_squared() > 1e-6:
		dir_world = global_transform.basis_xform(_net_thrust_dir).normalized()
	else:
		dir_world = get_control_forward()
	return acos(clampf(dir_world.dot(v.normalized()), -1.0, 1.0))


## 是否已经满足"恢复稳定"的两个条件（速度够低且滑移角够小）。
## 手刹用它来判定"现在按空格还有没有意义"。
func drift_can_recover() -> bool:
	if drift_trigger <= 0.0:
		return true
	return linear_velocity.length() < drift_restable \
		and _slip_angle() < deg_to_rad(drift_angle_restable)


func _update_drift() -> void:
	if drift_trigger <= 0.0:
		drifting = false
		return
	# 倒车不漂移：倒车是低速精确机动，不该甩尾
	if _reversing:
		drifting = false
		return
	var speed := linear_velocity.length()
	var angle := _slip_angle()
	var enter_angle := deg_to_rad(drift_angle_trigger)
	var exit_angle := deg_to_rad(drift_angle_restable)
	# 手刹：只要还没进入"可恢复"状态，按住就强制漂移，不看进入阈值。
	# 已经满足恢复条件时按手刹无效，否则就变成"原地无限甩尾"了。
	if force_drift and not (speed < drift_restable and angle < exit_angle):
		drifting = true
		return
	if drifting:
		if speed < drift_restable and angle < exit_angle:
			drifting = false
	elif speed > drift_trigger and angle > enter_angle:
		drifting = true


# ---------------------------------------------------------------- 每帧驱动

func step_physics(delta: float) -> void:
	if modules.is_empty():
		return
	var _pt := Time.get_ticks_usec()
	# §29.9 drag 物理化：每帧按当前速度方向重算形状阻力写进 linear_damp——
	# 长边朝前阻力小、翻滚横过来暴增（方向差是涌现的）。Godot 引擎路径与
	# 手动积分路径（peek_next_frame 同式）都吃这同一个值。速度太低方向不稳
	# 时保持上一帧值（速度≈0 衰减无效果，值是多少都不动弹）；曲射弹恒真空。
	if is_lob or has_lob_def:
		# 曲射弹/曲射弹种翻直射（退化直射）：真空抛体——闭式剖面解按恒速推进，
		# 阻力会让剖面在渐近线内永远走不完（intercept 退化直射锚实证）。
		linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
		linear_damp = 0.0
	elif linear_velocity.length_squared() > 1.0:
		linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
		var sd := shape_drag(linear_velocity.normalized(),
			linear_velocity.length())
		# 低速基底只归弹体：v² 低速自保护会让直射弹在零伤线附近"永远差一点"，
		# 无害析构永不触发；载具本来就在低速区工作，不吃基底。
		if is_ballistic:
			sd = maxf(sd, ModuleDef.SHAPE_DRAG_FLOOR)
		linear_damp = sd
	_tick_birth_exceptions()
	# 干扰条回落：只有真被打过的模块才走这段，正常模块零开销
	for m in modules:
		m.tick_jam(delta)
	# 配对自动解除：根一死链路就永远不可能再成立，先把 peer 清掉再算控制源
	_prune_dead_peers()
	if _prof_on: _prof_seg("01_misc_pre", _pt); _pt = Time.get_ticks_usec()
	# 入侵链路同一套哲学：条件不成立就当场断开，进度按速率回落
	_tick_intrusion(delta)
	if _prof_on: _prof_seg("02_intrusion", _pt); _pt = Time.get_ticks_usec()
	# 链路超距/端点失效要当帧就生效：失控立刻停出力，不等谁发事件
	_refresh_control()
	if _prof_on: _prof_seg("03_control", _pt); _pt = Time.get_ticks_usec()
	# 链路读数写入（§28.3 + 冻结版）：quality/latency 只写不读，消费方已就位
	# （Human 延迟队列、黑客拔河攻方乘子），这里不写它们就永远吃到 0。
	_refresh_wireless_links(delta)
	if _prof_on: _prof_seg("04_wireless", _pt); _pt = Time.get_ticks_usec()
	_resolve_impacts()
	if _prof_on: _prof_seg("05_impacts", _pt); _pt = Time.get_ticks_usec()
	# 无害析构（2026-12-22 用户定音）：直射弹的消亡不看时钟，看物理能力。
	# ImpactRules.MIN_SPEED 是伤害公式的零伤线——低于它的命中恒为 0 伤害。
	# 空气阻力把速度衰减到这条线以下的当帧，引擎析构弹体：此后它不存在，
	# 不可能再对任何 Artifact 造成伤害。析构原因是"无害"，不是"寿命到了"。
	# 快速目标撞上低速弹的伤害来自目标自己的动能（与撞任何残骸同口径），
	# 不算这颗弹在"打"。榴弹豁免——它由重力保证落地引爆（_tick_altitude）。
	if is_ballistic:
		_age += delta
	# 无害析构（2026-12-22 用户定音）：直射弹的消亡不看时钟，看物理能力。
	# ImpactRules.MIN_SPEED 是伤害公式的零伤线——低于它的命中恒为 0 伤害。
	# 空气阻力把速度衰减到这条线以下的当帧，引擎析构弹体：此后它不存在，
	# 不可能再对任何 Artifact 造成伤害。析构原因是"无害"，不是"寿命到了"。
	# 曲射弹豁免——它由重力保证落地引爆（_tick_altitude）。
	if is_ballistic and not is_lob \
			and linear_velocity.length() < ImpactRules.MIN_SPEED:
		_destroy_self()
		return
	# 寿命仅剩特种弹在用（富尔顿弹的射程包线、巡航导弹自毁引信）；
	# 直射弹一律不配寿命，榴弹的兜底引信同样未配置。
	if is_ballistic and projectile_lifetime > 0.0 and _age >= projectile_lifetime:
		# 兜底引信到点：带高度的弹仍然是"炸开"，而不是凭空消失
		# （引信保险：未解保的哑弹兜底时哑火销毁）
		if is_lob and fuse_armed(&"bullet_detonate"):
			_detonate()
		else:
			_destroy_self()
		return
	if is_ballistic:
		# 兜底：飞出场地的弹一律回收。参数写错（寿命为 0）也不至于永久留场
		if global_position.length_squared() > CULL_RADIUS * CULL_RADIUS:
			_destroy_self()
			return
		# 高度推进必须在撞击结算之后：本帧的引爆以最新高度为准。
		# 曲射与直射统一走 _tick_altitude（2026-12-22 二定音）：撞面/落地
		# 引爆（altitude ≤ 当地地表高）全在里面，已在物理判挡的区域跳过——
		# 崖面接触交给碰撞结算，抢跑会把接触伤害一起吞掉。
		if _tick_altitude(delta):
			return
		# 弹体互拦（高度容差）与"飞越目标"例外：全弹体一致。
		# 拦截成立即双方就地引爆，本帧到此为止。
		if _tick_interceptions(delta):
			return
		_refresh_shell_overheads()
	if _prof_on: _prof_seg("06_ballistic", _pt); _pt = Time.get_ticks_usec()
	_prev_velocity = linear_velocity
	# 先按输入槽解析这一帧的实际控制量，再推进能力：
	# 武器/激光读的是 body.input_frame，必须在它们 tick 之前就换成解析后的结果。
	# 没有操作者的装配体（UAV、自动炮台）也要按全零帧解析一遍：
	# 它们的动作全部来自零件信号，不能因为没人开车就整条信号链不跑。
	# 原始帧留一份：每个模块的默认源要按**自己的写入者**去查，
	# 不能共用"本刚体一个帧"——强制对接的车里同时挂着两套输入。
	var raw: InputFrame = input_frame if input_frame != null else InputFrame.new()
	_raw_frame = raw
	if controlled:
		input_frame = _resolve_input(raw)
	else:
		# 失控时输入归零：不能留下上一帧的油门/舵量被外部读到（断链当场"没信号"）。
		input_frame = InputFrame.new()
	if _prof_on: _prof_seg("07_input", _pt); _pt = Time.get_ticks_usec()
	# 能力按帧推进（冷却等），并刷新能力带来的抓地乘数。
	# 干扰条打满的模块整条能力链停摆——不需要给每种能力单独写"被打瘫"的特例，
	# 因为能力唯一的入口就是这里（外加推力/触发/点击三个派发口）。
	# 结构闸同一处落地：游离体（链路根不是活核）的模块**一条能力都不跑**——
	# 近防塔 / 雷达 / 伺服这些不读输入、自己会动的部件，靠的就是这一道闸。
	# **弹体例外**：抛射体本来就没有核，它要靠自己的能力飞（导弹制导）与落点逻辑。
	# 这也是无人机的第二条合法形态（用户 2026-12-19）：不带遥控的无人机要么自带核心 = NPC，
	# 要么走炮弹逻辑当"智能炮弹"——后者本来就没有核，不该被这道闸停掉；
	# 两条都不占的无核机体就该是死物。
	for e in abilities:
		if not e["module"].is_active():
			continue
		# 弹体在 structural_live 里直接放行（大炮逻辑），这里只管"游离体"。
		if not structural_live(e["module"]):
			continue
		# 引信武装时刻（§29.4，2026-12-31 阶段 4）：弹体上的 bullet_ 能力按
		# 发射器装定到点才 tick——语义全在 fuse_armed（缺键 0 = 立即、-1 =
		# 永不执行、未到点 = 完全惯性飞行）。只挡自动执行（tick）；
		# 触发/点击派发弹体上本就没有入口（白名单闸已挡非 bullet 能力）。
		if not fuse_armed(e["ability"].bullet_key()):
			continue
		e["ability"].tick(self, e["module"], delta)
	if _prof_on: _prof_seg("08_abilities", _pt); _pt = Time.get_ticks_usec()
	_apply_ability_friction()
	_refresh_low_obstacle()
	if _prof_on: _prof_seg("09a_low_obs", _pt); _pt = Time.get_ticks_usec()
	_refresh_slope_scale(delta)
	if _prof_on: _prof_seg("09b_slope", _pt); _pt = Time.get_ticks_usec()
	_refresh_terrain_touch()
	if _prof_on: _prof_seg("10_terrain_touch", _pt); _pt = Time.get_ticks_usec()
	# 支撑关系必须在推力与摩擦之前刷新：这一帧的蹬地反作用和摩擦参考系都读它
	_refresh_support()
	if _prof_on: _prof_seg("11_support", _pt); _pt = Time.get_ticks_usec()
	var throttle := 0.0
	var steer := 0.0
	var strafe := 0.0
	# 失控分量不读输入：核心被打瘫/打没之后，剩下的散件只能被推、不能自己动。
	if controlled and input_frame != null:
		throttle = input_frame.throttle
		steer = input_frame.steer
		strafe = input_frame.strafe
	# 平移是两路独立输入，直接叠加会让斜向比直线快 √2 倍。
	# 按输入向量的模归一：斜向时每路各退到 1/√2，合力大小与单路相同。
	# 只削超过 1 的部分，摇杆类推一半的输入保持原样。
	var mag := sqrt(throttle * throttle + strafe * strafe)
	if mag > 1.0:
		throttle /= mag
		strafe /= mag
	_reversing = throttle < -0.01
	_thrusting = false
	_apply_thrust(raw)
	# 油耗按**这一帧实际出了多少力**扣（见 `_burn_fuel`）。放在施力之后：
	# 本帧的力已经按上一帧"还有没有油"放行，扣完见底的下一帧才真正停。
	_burn_fuel(delta)
	output_fraction_shown = _output_fraction
	var terrain := 1.0
	if nature != null:
		terrain = nature.friction_multiplier_at(global_position)
	_apply_friction(delta, terrain, steer)
	_limit_reverse_speed(delta)
	_flush_impulses(delta)
	if _prof_on: _prof_seg("12_thrust_friction", _pt)


## 本帧收到的最大一记冲量的来源标记与它带来的 Δv（J/m），只用于排查"突然被甩飞"。
## 冲量走的通道多（爆炸、后坐力、拦截弹后坐力），不出事时这些字段没人读。
var impulse_tag := ""
var impulse_dv := 0.0


## 外部冲量（后坐力、爆炸冲击波）必须先缓冲、在本帧末尾再施加。
## 摩擦的低速死区会把速度直接写零，若冲量在同一帧更早施加，会被这一次写零吞掉。
## `tag` 只是记账用的来源名，便于出问题时定位是谁推的。
func add_impulse(impulse: Vector2, point: Vector2, tag := "") -> void:
	_pending_impulses.append({"impulse": impulse, "point": point})
	var dv: float = impulse.length() / maxf(mass, MASS_EPS)
	if dv > impulse_dv:
		impulse_dv = dv
		impulse_tag = tag


## 冲量按"一帧的力"结算：J = F·dt → F = J / dt。
## 不能直接用 apply_impulse：在本机 Godot 版本上，物理步之外调用它不生效
## （apply_central_impulse / apply_impulse 都不会改变速度，只有 apply_force 会进积分）。
## 力在 _physics_process 里加、本帧物理步就积分，语义与一次冲量等价，
## 而且偏心施力照样产生力矩（爆炸把车掀翻的那一点惯性保留）。
func _flush_impulses(delta: float) -> void:
	if _pending_impulses.is_empty() or delta <= 0.0:
		return
	for e in _pending_impulses:
		apply_force(e["impulse"] / delta, e["point"] - global_position)
	_pending_impulses.clear()


## 倒车限速：倒车推力比前进大，但不允许倒出更高速度。
## 只施加与速度反向的力，不直接写速度。
func _limit_reverse_speed(delta: float) -> void:
	if max_reverse_speed <= 0.0 or mass < MASS_EPS:
		return
	var fwd := get_control_forward()
	var rev := -linear_velocity.dot(fwd)
	if rev <= max_reverse_speed:
		return
	var accel := minf((rev - max_reverse_speed) / delta, 5000.0)
	apply_central_force(fwd * mass * accel)


## 能力对该推进器的推力乘数（步态的锯齿脉冲走这里，默认恒为 1）。
func _thrust_scale(spec: ModuleDef.ThrusterSpec) -> float:
	var s := 1.0
	for e in abilities:
		s *= e["ability"].thrust_multiplier(self, e["module"], spec)
	return maxf(s, 0.0)


# ---------------------------------------------------------------- 燃料（DESIGN §17）

## 活着的油箱。油箱被打爆 → 这块模块不再算，油量跟着消失（不是掉在地上）。
func fuel_tanks() -> Array:
	var out: Array = []
	for m in modules:
		if ModuleAbility.param_value(m.def, "fuel_seconds") > 0.0 and m.is_active():
			out.append(m)
	return out


## **所有**油箱（含被打爆的）。判"这台车是不是吃燃料规则"与"额定容量"用这一份：
## 打掉唯一的油箱必须变成"断油"，而不是"没有油箱 → 不限燃料"——
## 后者会让"打油箱"变成给对手加油，规则直接反向。
func all_fuel_tanks() -> Array:
	var out: Array = []
	for m in modules:
		if ModuleAbility.param_value(m.def, "fuel_seconds") > 0.0:
			out.append(m)
	return out


func has_fuel_tank() -> bool:
	for m in modules:
		if ModuleAbility.param_value(m.def, "fuel_seconds") > 0.0:
			return true
	return false


## 额定总容量（秒，满推口径）。被打爆的油箱仍计入分母，
## 所以 HUD 的百分比会跟着掉——玩家能直接看到"我少了一个油箱"。
func fuel_capacity() -> float:
	var s := 0.0
	for m in all_fuel_tanks():
		s += ModuleAbility.param_value(m.def, "fuel_seconds")
	return s


## 剩余（秒）
func fuel_left() -> float:
	var s := 0.0
	for m in fuel_tanks():
		s += maxf(m.fuel, 0.0)
	return s


func fuel_ratio() -> float:
	var cap := fuel_capacity()
	if cap <= 0.0:
		return 1.0
	return clampf(fuel_left() / cap, 0.0, 1.0)


## 加满（补给点 / 测试用）。只补活着的油箱。
func refuel() -> void:
	for m in fuel_tanks():
		m.fuel = ModuleAbility.param_value(m.def, "fuel_seconds")


## 出力许可。**没有油箱 = 不启用燃料限制**：老场景与所有没装油箱的载具照旧，
## 只有主动装了油箱的车才吃这套规则。有油箱但见底 = 0，整台禁止出力。
func _fuel_gate() -> float:
	if not has_fuel_tank():
		return 1.0
	return 1.0 if fuel_left() > 0.0 else 0.0


## 干扰机的燃料负载（§28.4，2026-12-27 落地）：Σ 有效 jam_power（封顶 1.0），
## 只认活着的干扰机，并吃**这一块自己的出力限幅**（出力控制台分模块滑条）。
## 加进 _burn_fuel 的出力比例——与推进共用同一个燃料桶、同一条超线性油耗曲线；
## 带干扰机就得带油箱，代价可算，不引入新资源。
func jam_load() -> float:
	var s := 0.0
	for m in modules:
		if m.is_active() and ModuleAbility.param_value(m.def, "jam_power") > 0.0:
			s += ModuleAbility.param_value(m.def, "jam_power") * clampf(float(module_output.get(int(m.uid), 1.0)),
				0.0, 1.0)
	return minf(s, 1.0)


## 油耗：按**实际出力比例**扣，且超线性（0.25x + 0.45x²）。
## 满推 1 秒烧 0.7 秒油；两成出力只烧 0.068 秒/秒，续航约 10 倍。
## 多油箱按各自余量等比例抽：不按容量摊，否则空箱先被抽干、满箱一直满着，
## 总量看着正常，各箱状态其实早就分离了。
func _burn_fuel(delta: float) -> void:
	var tanks := fuel_tanks()
	if tanks.is_empty():
		return
	# 出力比例 = 推进与干扰机取大（§28.4）：干扰机常开耗能，车停着也在烧。
	var out := maxf(_output_fraction, jam_load())
	if out <= 0.0:
		return
	var burn := (0.25 * out + 0.45 * out * out) * delta
	var total := 0.0
	for m in tanks:
		total += maxf(m.fuel, 0.0)
	if total <= 0.0:
		return
	for m in tanks:
		m.fuel = maxf(0.0, m.fuel - burn * (maxf(m.fuel, 0.0) / total))

func _apply_thrust(raw: InputFrame) -> void:
	var applied: Array = []
	var net_torque := 0.0
	var steer_active := false
	_net_thrust_dir = Vector2.ZERO
	# 油箱见底：整台禁止出力。放在最前面，连转向喷口一起停——
	# 没有能量就没有姿态控制，这是 §17 的定稿，不给"还能转"的例外。
	var gate := _fuel_gate()
	_fuel_starved = gate <= 0.0
	_output_fraction = 0.0
	if _fuel_starved:
		return
	var force_sum := 0.0
	var force_cap := 0.0
	for t in _thrusters:
		# 干扰条打满的推进器不出力：EMP 打瘫一台引擎，车就会偏着走
		if not t["module"].is_active():
			continue
		var spec: ModuleDef.ThrusterSpec = t.spec
		# **每个模块自己的轴**：同一刚体上可能同时挂着两棵树的模块，
		# 敌人焊上来的发动机按它自己核心的输出出力，和我的力顶着干。
		var ax := _module_axes(t["module"], raw)
		var mthr: float = ax["throttle"]
		var msteer: float = ax["steer"]
		var mstrafe: float = ax["strafe"]
		if absf(msteer) >= STEER_INPUT_EPS:
			steer_active = true
		# 只看控制权：失控的装配体整块不响应输入，受控的照样解析（UAV 没有输入组也能跑）
		var dir: Vector2 = t.dir
		var demand := 0.0
		match spec.channel:
			ModuleDef.CH_TVC:
				# 前进矢量：正油门给推力，转向轴给偏转
				demand = maxf(mthr, 0.0)
				dir = dir.rotated(-msteer * deg_to_rad(spec.gimbal_deg))
			ModuleDef.CH_TVC_REV:
				# 倒车矢量：负油门给推力。偏转取正号，因为推力本身朝车尾，
				# 反号后正好得到与前进相反的阿克曼转向（按 D 车头左转）。
				demand = maxf(-mthr, 0.0)
				dir = dir.rotated(msteer * deg_to_rad(spec.gimbal_deg))
			ModuleDef.CH_FORWARD:
				# 线性推进组：成对同开，不参与左右舷差速
				demand = mthr
			ModuleDef.CH_STRAFE:
				demand = mstrafe
			ModuleDef.CH_TURN:
				# 纯转向：左舷吃转向轴、右舷吃反号，油门完全不参与。
				# 这样"脉冲前进"和"平滑转向"用的是两组独立喷口，互不污染。
				# 转向轴同样按模块增益缩放，重甲/高抓地载具可以单独调沉。
				var sg: float = t.module.def.steer_gain
				demand = (msteer if spec.side == Types.Side.LEFT else -msteer) * sg
			_:
				# 差速：左右舷 = 油门 ± 转向轴 × 模块增益，再钳位。
				# 增益按模块取，重车可以把转向调沉而不牺牲直线推力。
				var b: float = msteer * t.module.def.steer_gain
				if spec.side == Types.Side.LEFT:
					demand = clampf(mthr + b, -1.0, 1.0)
				else:
					demand = clampf(mthr - b, -1.0, 1.0)
		var amount := 0.0
		if spec.reverse:
			if demand < 0.0:
				amount = -demand
		elif demand > 0.0:
			amount = demand
		amount *= _thrust_scale(spec)
		# 矮障碍：驱动与库仑抓地同乘这一系数，稳态速度因此严格按系数缩放
		# （只削推力的话，库仑摩擦那一段不跟着降，履带会直接停在碎石堆上）
		amount *= low_obstacle_scale
		# 首触 Δ 档位（B1）：爬坡通过系数同样乘推力，抓地在 _apply_friction 同乘。
		# 档 3+ 的挡由 B6 碰撞例外负责（引擎挡住不偷油门），系数恒 1.0。
		amount *= slope_scale
		# 出力控制台：总控 × 这一路的分模块限幅。乘在最后一步，
		# 所以通道形状（步态脉冲、差速、舵量）全部保持原样。
		# 上限放到 MAX_OUTPUT_SCALE：>1 就是超载档，推力可以超出额定值。
		var lim: float = output_scale * float(module_output.get(t["module"].uid, 1.0))
		amount *= clampf(lim, 0.0, MAX_OUTPUT_SCALE)
		# 性能随损：开了 performance_scaling 的模块按**自己**的血量比例掉额定出力。
		# 乘在 demand 之后，所以残血时的满油门就是"75% 的力"，输入波形完全不变。
		amount *= t["module"].output_scale()
		if amount <= 0.0:
			continue
		var f_local: Vector2 = dir * (amount * spec.max_force)
		force_sum += amount * spec.max_force
		force_cap += spec.max_force
		_net_thrust_dir += f_local
		net_torque += (t.point - center_of_mass).cross(f_local)
		applied.append({"f": f_local, "p": t.point, "m": t["module"],
			"act_type": t.get("act_type", &"")})
	if force_cap > 0.0:
		# 不封顶：超载档的出力比例会 > 1，油耗按平方项继续涨（见 `_burn_fuel`）。
		_output_fraction = maxf(force_sum / force_cap, 0.0)
	if applied.is_empty():
		return
	_thrusting = true

	# 力矩死区：只在无转向输入、且净力矩小于"最大可用转向力矩 × 比例"时掐断
	var cancel := 0.0
	if not steer_active and _torque_capacity > 0.0:
		if absf(net_torque) < _torque_capacity * TORQUE_DEADZONE_RATIO:
			cancel = net_torque

	for e in applied:
		var world_f: Vector2 = global_transform.basis_xform(e.f)
		apply_force(world_f, global_transform.basis_xform(e.p))
		# 蹬地反作用：只有"靠摩擦力做功"的执行器才蹬（轮式 / 履带 / 步行）。
		# 悬浮不接触地面；纯喷气的反作用由上面的摩擦耦合自然带走，
		# 这里不再施力，否则同一股力会被算两遍。
		# 判定按**执行器**（§29.28）：同一模块上步行执行器的推力蹬地、
		# 喷口推力不蹬——各执行器各自正常工作，没有组合特例。
		# 支撑接触仍是模块级的：车尾还悬在甲板外时，它的推力不该凭空蹬在甲板上。
		if support != null and is_instance_valid(support) and _on_support.has(e.m):
			var at: StringName = e.get("act_type", &"")
			if at == ModuleDef.CHASSIS_WHEEL or at == ModuleDef.CHASSIS_TRACK \
					or at == ModuleDef.CHASSIS_WALKER:
				var pt: Vector2 = global_transform * e.p
				support.apply_force(-world_f, pt - support.global_position)
	if absf(cancel) > 0.0:
		apply_torque(-cancel)


func _apply_friction(delta: float, terrain: float, steer: float) -> void:
	# 抛射体不吃抓地摩擦：它靠初速飞，减速只来自空气阻力（air_drag）与碰撞；
	# 速度跌破 ImpactRules.MIN_SPEED 零伤线由引擎无害析构（step_physics）。
	if is_ballistic:
		return
	# 摩擦权威为 0（悬浮件）：不施加摩擦与反作用。
	# 但「不按就停」这条仍要生效——否则低速归零整段被跳过，
	# 任何微小残余速度都抹不掉，车会一直自己往前漂。
	if friction_authority <= 0.0:
		var b2: Vector2 = support.velocity_at_world(_support_point) if (support != null and is_instance_valid(support)) else Vector2.ZERO
		var bw2: float = support.angular_velocity if (support != null and is_instance_valid(support)) else 0.0
		# 没有平移摩擦，但自转阻尼照常生效：悬浮前进仍是滑行，刹车/转向后自转会衰减。
		# 不施加任何反作用给支撑面——悬浮不接触地面，力不该传下去。
		var w2 := angular_velocity - bw2
		if angular_authority > 0.0 and absf(w2) > 0.0001:
			var mag_a2: float = angular_authority * (1.0 + 0.6 * absf(w2))
			mag_a2 = minf(mag_a2, inertia * absf(w2) / delta)
			apply_torque(-signf(w2) * mag_a2)
		if not _thrusting:
			if linear_velocity.distance_to(b2) < LOW_SPEED_DEADZONE:
				linear_velocity = b2
			if absf(angular_velocity - bw2) < LOW_SPIN_DEADZONE:
				angular_velocity = bw2
		return
	_update_drift()
	var scale := (DRIFT_FRICTION_SCALE if drifting else 1.0) * low_obstacle_scale * slope_scale * downhill_drag
	# 支撑参考系：踩在甲板上时，"安静"指的是**相对甲板**不动，而不是相对世界。
	# 不改这一条，甲板拖着车跑时摩擦会把车按世界坐标刹停——车会从甲板上往后溜。
	var on_deck: bool = support != null and is_instance_valid(support)
	var base: Vector2 = support.velocity_at_world(_support_point) if on_deck else Vector2.ZERO
	var v := linear_velocity - base
	var speed := v.length()
	# 支撑面的摩擦下限（甲板这类表面比车自己更涩时，按支撑面算）。
	# 用"下限"而不是"乘数"：乘数会把高抓地的车一起放大，履带/机甲反而推不动自己。
	var surf := 1.0
	if _support_grip > 0.0 and friction_authority > 0.0:
		surf = maxf(1.0, _support_grip / friction_authority)
	var mu := friction_authority * terrain * scale * surf
	# 甲板受到的切向力 = -(车受到的切向合力)：蹬地给 -F，摩擦反作用给 -f_car。
	# 稳态时两者相加归零（车匀速、整体无净外力，甲板不该继续加速），
	# 加速段与"被外力推动"的情况下不为零，甲板就跟着走。
	var recoil: bool = on_deck
	if speed > 0.0001:
		# 库仑型恒定阻力 + 少量粘性；钳到"本帧最多把速度刹到 0"，不允许反向。
		var mag := mu + mass * LINEAR_DRAG_K * speed
		mag = minf(mag, mass * speed / delta)
		var f := -v / speed * mag
		apply_central_force(f)
		# 摩擦反作用只在"车相对甲板真的在滑"时施加。
		# 不滑动（静摩擦）时不能算：否则匀速段/顶墙段的蹬地力会被等大反向的摩擦反作用抵消，
		# 平台永远收不到净力——表现就是"只被推一下就停，不会持续被蹬着走"。
		if recoil and speed > LOW_SPEED_DEADZONE:
			support.apply_force(-f, _support_point - support.global_position)
	# 例外：低速死区归零。库仑摩擦只会无限逼近 0，不写速度就永远停不下来。
	# 写回的是**相对速度为零**——也就是跟着甲板走，而不是世界静止。
	if not _thrusting and speed < LOW_SPEED_DEADZONE:
		linear_velocity = base

	var base_w: float = support.angular_velocity if on_deck else 0.0
	var w := angular_velocity - base_w
	if absf(w) > 0.0001:
		var mag_a := (angular_authority * terrain + angular_authority * 0.6 * absf(w)) * scale * surf
		mag_a = minf(mag_a, inertia * absf(w) / delta)
		apply_torque(-signf(w) * mag_a)
		# 角冲量的反作用同理：只有真在相对打滑时才传。
		if recoil and absf(w) > LOW_SPIN_DEADZONE:
			support.apply_torque(signf(w) * mag_a)
	if absf(steer) < STEER_INPUT_EPS and absf(w) < LOW_SPIN_DEADZONE:
		angular_velocity = base_w


# ---------------------------------------------------------------- 查询

func get_reference_module():
	if controller_module != null and controller_module.state == Types.State.ACTIVE:
		return controller_module
	for m in modules:
		if m.is_active():
			return m
	return null


func get_control_forward() -> Vector2:
	var m = get_reference_module()
	if m == null:
		return Vector2.RIGHT
	var xf: Transform2D = module_world_xform(m)
	return xf.basis_xform(Vector2.RIGHT).normalized()


func get_muzzle_position() -> Vector2:
	var m = get_reference_module()
	if m == null:
		return global_position
	var xf: Transform2D = module_world_xform(m)
	return xf.origin + get_control_forward() * (_poly_width(m.def.polygon) * 0.5 + 8.0)


func find_module_by_shape_node(node: Node):
	return _shape_to_module.get(node)


## 取某个碰撞体的第 index 个形状节点（用于求命中面的法线）。
## 可能是 CollisionShape2D（墙/模块），也可能是 CollisionPolygon2D（地形高度区）。
func _shape_node_of(body: CollisionObject2D, shape_index: int) -> Node2D:
	var owner_id := body.shape_find_owner(shape_index)
	if owner_id < 0:
		return null
	return body.shape_owner_get_owner(owner_id) as Node2D


## 目标形状上"离给定世界点最近的一条边"的外法线。
## 取"多边形中心 → 边中点"，不能取"中心 → 最近点"：
## 最近点落在端点附近时会被拉成斜向，掠射角判定就全错了。
func _face_normal_at(body: CollisionObject2D, shape_index: int, world_point: Vector2,
		xf_override = null) -> Vector2:
	var node := _shape_node_of(body, shape_index)
	if node == null:
		return Vector2.ZERO
	var pts := PackedVector2Array()
	if node is CollisionPolygon2D:
		# 地形高度区的阻挡体是 CollisionPolygon2D（nature_stack._build_region_bodies）；
		# 不支持它的话法线恒为 ZERO，子弹撞高台连跳弹/解体都不会登记。
		pts = (node as CollisionPolygon2D).polygon
	elif node is CollisionShape2D:
		var shape := (node as CollisionShape2D).shape
		if shape is CircleShape2D:
			var n := world_point - node.global_position
			return n.normalized() if n.length_squared() > 0.0001 else Vector2.ZERO
		if shape is ConvexPolygonShape2D:
			pts = (shape as ConvexPolygonShape2D).points
		elif shape is RectangleShape2D:
			var h: Vector2 = (shape as RectangleShape2D).size * 0.5
			pts = PackedVector2Array([
				Vector2(-h.x, -h.y), Vector2(h.x, -h.y),
				Vector2(h.x, h.y), Vector2(-h.x, h.y),
			])
		else:
			return Vector2.ZERO
	else:
		return Vector2.ZERO
	if pts.size() < 3:
		return Vector2.ZERO
	var center_local := Vector2.ZERO
	for p in pts:
		center_local += p
	center_local /= float(pts.size())
	var xf: Transform2D = xf_override if xf_override != null else node.global_transform
	var center_world: Vector2 = xf * center_local
	var best := INF
	var best_normal := Vector2.ZERO
	for i in pts.size():
		var a: Vector2 = xf * pts[i]
		var b: Vector2 = xf * pts[(i + 1) % pts.size()]
		var seg := b - a
		var t := clampf((world_point - a).dot(seg) / maxf(seg.length_squared(), 0.0001), 0.0, 1.0)
		var d := world_point.distance_squared_to(a + seg * t)
		if d < best:
			best = d
			var outward := (a + b) * 0.5 - center_world
			if outward.length_squared() > 0.0001:
				best_normal = outward.normalized()
	return best_normal


## 带效果载荷（§29.10 阶段 7）：爆炸战斗部 / EMP / 油漆——这些弹的语义是
## **碰上就起效**（引信碰炸、贴上就涂），不该被物理判定弹开或穿过去：
## 撞墙恒引爆/解体，撞车恒正面撞击（命中即结算效果）。
func _has_battlehead() -> bool:
	return _explodes() or emp_charge > 0.0 or paint_charge > 0.0


## 瞬时修饰器收集（§29.10 buff 层入口，阶段 7 只建口子）：结算一次撞击前，
## 从双方能力里收集临时修饰（易跳弹涂装 / 被帽穿甲转正等），作为结算函数
## 参数传入，结算完即撤、不留状态。没有 buff 时返回 null（零开销主路径）。
## 29.11 涂装与后续弹药能力从注册表接入：ability 声明 `impact_mods(target)`
## 返回 ImpactRules.ImpactMods 或 null，本函数负责并成一个栈。
func _impact_mods() -> ImpactRules.ImpactMods:
	return null


## 掠射角：旧私有实现退役——统一走 ImpactRules.grazing_angle（§29.10）。


func active_core_count() -> int:
	var n := 0
	for m in modules:
		if m.has_active_core():
			n += 1
	return n


# ---------------------------------------------------------------- 绘制

## 模块用**多边形 + 材质纹理**绘制（DESIGN §21.2）：
## 外形仍然完全由 `ModuleDef.polygon` 决定，纹理只贴在多边形内部，不改变形状。
## 六类材质各一张可平铺灰度图，最终颜色 = 模块配色 lerp 材质基色，
## 所以"武器 / 装甲 / 骨架 / 机械 / 电路 / 发动机"能一眼分开，同时又保留阵营色。
## 倒角：在轮廓内侧描一圈 1px 亮线，让每块模块有厚度，不改变形状与判定。
const MODULE_EDGE_LIGHT := Color(1.0, 1.0, 1.0, 0.12)

## UV 密度：局部坐标每 64px 走完一张纹理。数值越小纹理越细。
const MAT_UV_TILE := 64.0
## 材质基色住在 `artifact_materials.json`，这里只管"基色怎么用"。
## 模块配色对材质的让步比例：0.65 时材质主导演色，原 color 只提供倾向。
const MAT_COLOR_BLEND := 0.65

static var _mat_tex_cache := {}


## 材质贴图：路径由材质表给（默认 `assets/tex/mat_<material>.png`）。
## 加载失败返回 null，退回纯色块。
static func material_texture(mat: StringName) -> Texture2D:
	if _mat_tex_cache.has(mat):
		return _mat_tex_cache[mat]
	var path := ArtifactMaterialsScript.texture_path(mat)
	if path.is_empty():
		path = "res://assets/tex/mat_%s.png" % String(mat)
	var tex: Texture2D = load(path) if ResourceLoader.exists(path) else null
	_mat_tex_cache[mat] = tex
	return tex


## 一块模块的最终颜色：模块配色 → 材质基色 → 多模块再轻微并入整机 tint。
func _module_draw_color(m, multi: bool) -> Color:
	var col: Color = m.def.color
	var mat: Color = ArtifactMaterialsScript.color(m.def.material)
	col = col.lerp(mat, MAT_COLOR_BLEND)
	if multi:
		col = col.lerp(tint, 0.15)
	if not m.is_active():
		col = Color(0.30, 0.30, 0.33)
	return col


## 本帧全部装配体的绘制耗时（微秒）。由 game.gd 的性能探针读走并清零。
## 装配体是每帧重绘的（`_draw` 走 draw_* 逐块重建画布命令），弹丸一多就是成百上千次，
## 这块开销发生在 `_physics_process` 之外，不走这个计数器就看不见。
static var frame_draw_us := 0


func _draw() -> void:
	var _t := Time.get_ticks_usec()
	_draw_body()
	frame_draw_us += Time.get_ticks_usec() - _t


func _draw_body() -> void:
	var multi := modules.size() > 1
	for m in modules:
		var poly := PackedVector2Array()
		for p in m.def.polygon:
			poly.append(m.local_xform * p)
		var col := _module_draw_color(m, multi)
		var tex := material_texture(m.def.material)
		if tex != null and m.is_active():
			var cols := PackedColorArray()
			var uvs := PackedVector2Array()
			for p in poly:
				cols.append(col)
				uvs.append(p / MAT_UV_TILE)
			draw_polygon(poly, cols, uvs, tex)
		else:
			draw_colored_polygon(poly, col)
		var outline := poly.duplicate()
		outline.append(poly[0])
		draw_polyline(outline, Color(0, 0, 0, 0.65), 2.0)
		# 内侧亮线：把多边形朝质心收 1px 再描一遍，做出"上表面 + 侧壁"的廉价体积感
		var c := Vector2.ZERO
		for p in poly:
			c += p
		c /= float(poly.size())
		var inner := PackedVector2Array()
		for p in poly:
			var d: Vector2 = p - c
			inner.append(p - d.normalized() * 1.0)
		inner.append(inner[0])
		draw_polyline(inner, MODULE_EDGE_LIGHT, 1.0)
		if m.def.is_core:
			draw_circle(m.local_xform * Vector2.ZERO, 3.0, Color(1.0, 0.85, 0.2))
		# Contain 的外形（§25.11 ④）：被装件不进 modules，所以它不会被上面那段画到。
		# 用**它自己的 local_xform**（不是宿主的）：炮基座会给它一份"基座正向"的朝向，
		# 画出来必须和它实际开火/瞄准的方向一致（§25.11 ⑦）。
		var proxy = m.display_proxy()
		if proxy != null and proxy.def.polygon.size() >= 3:
			var prox_poly := PackedVector2Array()
			for p in proxy.def.polygon:
				prox_poly.append(proxy.local_xform * p)
			draw_colored_polygon(prox_poly, _module_draw_color(proxy, multi))
			var prox_line := prox_poly.duplicate()
			prox_line.append(prox_poly[0])
			draw_polyline(prox_line, Color(0, 0, 0, 0.5), 1.5)
			# 炮管也是"外形"的一部分：被装件不在 modules 里，上面那段炮管逻辑碰不到它。
			_draw_barrel(proxy.local_xform, proxy)
		# 炮管：纯动画。模块本身不转，只有这条画的矩形跟着 `turret_vis` 转，
		# 受击判定始终是上面那块底座多边形。
		_draw_barrel(m.local_xform, m)


## 画一根炮管（装配体局部坐标）。`xf` 是这根炮管所属件（模块或它的 Contain 件）的位姿，
## 零位就是那块件的 **+X**：普通炮塔是底座朝向，炮基座里的炮是**基座正向**（§25.11 ⑦）。
func _draw_barrel(xf: Transform2D, m) -> void:
	if m.def.barrel_len <= 0.0:
		return
	var ang: float = xf.get_rotation() + m.turret_vis
	var dirv := Vector2.RIGHT.rotated(ang)
	var perp := dirv.orthogonal()
	var base: Vector2 = xf.origin
	var hl: float = m.def.barrel_len
	var hw: float = m.def.barrel_width * 0.5
	var bp := PackedVector2Array([
		base + perp * hw,
		base + dirv * hl + perp * hw,
		base + dirv * hl - perp * hw,
		base - perp * hw,
	])
	draw_colored_polygon(bp, Color(0.34, 0.35, 0.38))
	bp.append(bp[0])
	draw_polyline(bp, Color(0, 0, 0, 0.65), 1.5)


# ---------------------------------------------------------------- 几何工具

static func polygon_centroid(poly: PackedVector2Array) -> Vector2:
	if poly.size() < 3:
		return Vector2.ZERO
	var area2 := 0.0
	var acc := Vector2.ZERO
	var n := poly.size()
	for i in n:
		var a := poly[i]
		var b := poly[(i + 1) % n]
		var cr := a.cross(b)
		area2 += cr
		acc += (a + b) * cr
	if absf(area2) < 1e-9:
		return Vector2.ZERO
	return acc / (3.0 * area2)


## 均匀密度多边形绕自身质心的转动惯量（标量，二维）。
static func polygon_inertia(m: float, poly: PackedVector2Array) -> float:
	if poly.size() < 3:
		return 0.0
	var area2 := 0.0
	var j_origin := 0.0
	var n := poly.size()
	for i in n:
		var a := poly[i]
		var b := poly[(i + 1) % n]
		var cr := a.cross(b)
		area2 += cr
		j_origin += cr * (a.dot(a) + a.dot(b) + b.dot(b))
	var area := absf(area2) * 0.5
	if area < 1e-9:
		return 0.0
	j_origin /= 12.0
	var rho := m / area
	var i_origin := rho * j_origin
	var centroid := polygon_centroid(poly)
	return maxf(i_origin - m * centroid.length_squared(), 0.0)


static func _poly_width(poly: PackedVector2Array) -> float:
	var min_x := INF
	var max_x := -INF
	for p in poly:
		min_x = minf(min_x, p.x)
		max_x = maxf(max_x, p.x)
	return max_x - min_x
