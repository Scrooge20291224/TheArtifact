class_name ModuleAbility
extends RefCounted

## 模块能力基类。
## 每个能力对象挂在 ModuleDef 上，模块被烘焙进装配体时由 AssemblyBody 收集。
## 装配体不复制能力，只持有"能力对象 + 对应模块"的配对，
## 调用时把整车状态和该模块一起传进来，所以能力里始终能读到模块自身的位置/速度。

## 地形高度/底盘查询的唯一来源（静态共用段需要它）。
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")


# ---------------------------------------------------------------- 能力查找
#
# "这块模块有没有 X 能力 / 它的实例是什么"全引擎只有一个出口。
# 各处不再自己写 `for ab in def.abilities: if ab is Abilities.X`——
# 那种写法每处一个循环，迟早有人漏掉子类或写错过滤条件。

## 返回**能力表**（ModuleDef.abilities）里第一个 `type` 类（或其子类）的实例，没有则 null。
## 用法：`ModuleAbility.first_of(def, Abilities.Capture)`。
## （不叫 find_in：LearningAI 已有一个语义不同的静态 `find_in(assembly)`。）
static func first_of(def, type: Variant) -> Variant:
	if def == null:
		return null
	for ab in def.abilities:
		if is_instance_of(ab, type):
			return ab
	return null


## 模块上是否有该类能力。语义与 `first_of(...) != null` 相同，读起来更直白。
static func has(module, type: Variant) -> bool:
	return first_of(module.def if module != null else null, type) != null


# ---------------------------------------------------------------- 多家共用的静态实现
#
# 能力对象是 def 级共享的（一个 def 一份实例），所以这些"纯函数"性质的公共段
# 放基类静态，全体系一处实现、子类裸名即可调用——而不是每家抄一份。

## 出膛眼高：发射车心地表 + 底盘身高。直射剖面与榴弹解算同一条
## （与 combat_service 出膛 altitude 同源），Weapon/Howitzer/TurretAI 共用。
static func muzzle_eye_z(body) -> float:
	return TerrainRulesScript.height_at(body.nature, body.global_position) \
		+ TerrainRulesScript.chassis_eye(body.chassis)


## 直射水平弹速：3D 弹速沿 (z0→z1, aim_dist) 剖面的水平分量。
static func shot_vh(speed: float, z0: float, z1: float, aim_dist: float) -> float:
	return speed * cos(atan2(z1 - z0, aim_dist))


## 误差 → 舵量（MouseAim / Goto / UavDrive 三家同一条）：
## 死区外按比例给，贴近时给一个小的起步值；damping > 0 时叠加 ω 阻尼。
static func steer_value(err: float, body, deadzone_deg: float, full_deg: float,
		min_output: float, damping: float) -> float:
	var mag := absf(err)
	if mag < deg_to_rad(deadzone_deg):
		return 0.0
	var v := clampf(
		inverse_lerp(deg_to_rad(deadzone_deg), deg_to_rad(full_deg), mag), 0.0, 1.0
	)
	v = lerpf(min_output, 1.0, v)
	var s := signf(err) * v
	if damping > 0.0:
		s -= body.angular_velocity * damping
	return s


## 目标位姿 → 力与力矩的公共落段。PoseServo / ShieldRail / HingeArm 三家
## 同一机制（各自注释都承认"与盾同一套口径"）：限幅位置环 + 姿态环。
static func servo_force(body, a_cmd: Vector2, max_accel: float) -> void:
	body.apply_central_force(a_cmd.limit_length(max_accel) * body.mass)


static func servo_torque(body, rot_target: float, host_w: float,
		k_theta: float, k_omega: float, max_alpha: float) -> void:
	var err: float = wrapf(rot_target - body.rotation, -PI, PI)
	var alpha: float = k_theta * err + k_omega * (host_w - body.angular_velocity)
	body.apply_torque(clampf(alpha, -max_alpha, max_alpha) * body.inertia)


## ω × r 的二维写法（逆时针为正）。目标点锁在宿主上时，目标速度 = 宿主速度 + 本项。
static func spin(r: Vector2, w: float) -> Vector2:
	return Vector2(-w * r.y, w * r.x)

## 是否"自带动力源"：不看整车输入，按自己的节律动作。
## 强制对接焊上来的模块归它的核心管，一律不登记吃本车输入的推进器与武器；
## 只有这一类会放行——它还在按自己核心的意志挣扎，正是"没被制服"的样子。
var self_driven := false

## 弹体白名单键（§29.3/§29.4，2026-12-31 阶段 4）：
## 弹体装配体上只自动执行 `bullet_` 前缀能力——判据就是本键以 `bullet_` 开头。
## 基类返回空 = 普通（载具侧）能力，弹体上不登记；阶段 5 起的 bullet_xxx
## 能力类各自返回自己的键（&"bullet_homing" 等），同一键也是武器
## `bullet_schedule` 引信装定表的查找键。空键在装定表里永远查不到 → delay 视为 0。
func bullet_key() -> StringName:
	return &""


# ---------------------------------------------------------------- 注册表元数据（§29.14/§29.15，2027-01-01）
#
# 三份"能力类自己声明"的元数据：叠加策略、消费的输入口、产出的输出口。
# 旧世界它们住在 modules.json 的手写 wiring 与锻造间 build_entry 的手工拼装里
# ——同一件事三处写，迟早互相漂移；现在唯一事实来源在能力类上，
# ModuleDefs._auto_wire 在构建时聚合（手写 wiring 同 id 显式声明仍优先）。

## 同类型多实例怎么处理（29.14，2027-01-02 用户定案收敛为二元）：
## **唯一的机制区别是 unique 拦截**——同一块模块上第二个同类型能力在构建期
## 被丢弃（黑客/手刹这类"一个就够"的）。其余一律 `&"multi"` 并存：效果怎么
## 合（相加/独立出力/互相覆盖）**不是这里的机制**，完全看能力自己的触发函数
## 与参数读法做了什么——油箱相加是 Fuel 的 param_value 走 PARAM_POLICY 的
## sum 读法，武器独立出力是各自把力丢进物理层，都不归 stacking 管。
func stacking() -> StringName:
	return &"multi"


## 这类能力**消费**的输入口（29.15）：构建时聚合进 ModuleDef.input_ports。
## 每条 {id, semantic, shape, default}，与 SignalPort 构造参数同一套词汇；
## shape/default 缺省 level / 空（按语义推导 player.<semantic>）。
## 声明以"能用"为准（override 路由、面板行）：level 口缺省路径本就不需要口，
## 声明它是为了信号面板能重接、接管能落到这个槽上。
func input_wiring() -> Array:
	return []


## 这类能力**产出**的输出口（29.15）：构建时聚合进 ModuleDef.output_ports。
func output_wiring() -> Array:
	return []

## 每帧调用（已按模块活跃状态过滤）。
func tick(_body, _module, _delta: float) -> void:
	pass


# ---------------------------------------------------------------- 参数表（§29.27，2027-01-01 方略）
#
# 能力是对象：功能参数 = 它的成员。每个类用 `param_meta()` 声明"哪些成员是参数"
# ——白名单语义：没在表里的成员（接线口名、模块状态键、内部缓存）不是参数，
# JSON 与锻造面板都不许改它。表值 = {label, unit, min, max, step, enum}，
# 缺省值就是成员变量的初始值（唯一事实来源，不另抄一份常量）。

## 参数表声明。返回 `{成员名: 元数据}`；基类空表 = 这个能力没有可配参数。
## 子类覆写时用 `super.param_meta()` 合父类表（Weapon → Howitzer/Fulton）。
func param_meta() -> Dictionary:
	return {}


## 这个实例的参数白名单（名字列表）。
func param_names() -> Array:
	return param_meta().keys()


## 当前实例的参数值快照（只含白名单里的成员）。
func param_values() -> Dictionary:
	var out := {}
	for k in param_meta():
		if k in self:
			out[k] = get(k)
	return out


## 出厂默认参数快照：新建一个同类的空实例，读同一张白名单。
## 默认值来自成员初始值——类里改默认值，面板与校验跟着走，不会两处漂移。
func param_defaults() -> Dictionary:
	var proto = get_script().new()
	var out := {}
	for k in param_meta():
		if k in proto:
			out[k] = proto.get(k)
	return out


# 功能参数读取（§29.27 S2）：模块层不再寄存功能字段，读取一律从能力对象拿。
# 同一模块多条能力时的合并策略集中这一张表（与 stacking() 同一思路），
# 免得每个读取点各写一遍循环、各定一遍口径。
const PARAM_POLICY := {
	"fuel_seconds": [&"sum", 0.0],
	"bank_size": [&"sum", 0.0],
	"wireless_range": [&"max", 620.0],
	"jam_power": [&"sum", 0.0],
	"active_signal": [&"max", 0.0],
	"tx_power": [&"min", 1.0],
	"jam_resist": [&"max", 0.0],
}

## 读一块模块上某功能参数的聚合值。只认能力 `param_meta()` 白名单内的成员
## （与 JSON/锻造面板同一张白名单）；没有任何能力携带时返回出厂缺省值。
static func param_value(def, key: String) -> float:
	var pol: Array = PARAM_POLICY.get(key, [&"sum", 0.0])
	var mode: StringName = pol[0]
	var acc: float = float(pol[1])
	var found := false
	if def != null:
		for ab in def.abilities:
			if ab == null or not (key in ab.param_meta()) or not (key in ab):
				continue
			var v := float(ab.get(key))
			if not found:
				acc = v
				found = true
			else:
				match mode:
					&"sum": acc += v
					&"max": acc = maxf(acc, v)
					&"min": acc = minf(acc, v)
	return acc


## 按键触发。key 是本次按下的键，能力自己决定是否响应。返回 true 表示生效。
func trigger(_body, _module, _key: int) -> bool:
	return false


## 这类能力的**出厂默认触发键**（0 = 不监听键盘）。改键面板用它枚举
## "哪些模块能改键、默认是什么"；实际生效键 = `Keybinds.key_of(def_id, 这里)`。
func listens_key(_module = null) -> int:
	return 0


## 这个键按下去**干什么**（键位面板的说明列，2026-12-31 用户定案）：
## 面板是唯一的按键说明书，装了什么模块就列什么条目、写什么说明——
## 不再维护一份写死在 HUD 上的按键表（会漏、会挡视线）。
func key_desc() -> String:
	return ""


## 按模块当前出力系数拉长一个基础冷却：出力越低 → 冷却越长（= 射速下降）。
## 性能随损的武器统一走这一条，免得每把武器各写一遍除法与钳位。
## 系数下限 0.05：曲线把出力压到 0 时冷却变成 20 倍，而不是除零。
func scaled_cooldown(module, base: float) -> float:
	return base / maxf(module.output_scale(), 0.05)


## 该能力当前对整车抓地力的乘数。只有"会被玩家触发"的能力才需要实现它，
## 例如悬浮模式开启时把抓地降到 0.3。模块固有的物理属性不走这里。
func grip_multiplier(_body, _module) -> float:
	return 1.0


## 向装配体登记推进器规格。推进器本身也是一种能力，走同一条收集通道。
func collect_thrusters(_body, _module) -> Array:
	return []


## 对某个推进器输出的推力乘数。步态的"锯齿脉冲"走这里：
## 能力按自己的相位返回 0..N 的倍数，装配体直接把该规格的推力乘上它。
## spec 传进来是为了让能力能挑通道——例如只脉冲平移、不脉冲转向。
func thrust_multiplier(_body, _module, _spec) -> float:
	return 1.0


## 该能力在其模块的某个输出口上当前产出的值。
## 输出口是扇出的，同语义的多个口在装配体里按求和聚合，所以这里返回带符号的值：
## 正向口给 +1、反向口给 -1，聚合结果自然就是那根轴。
func output_value(_body, _module, _port_id: StringName) -> float:
	return 0.0


## 该能力在其模块的某个输出口上当前产出的**点**（point 形态的信号，如瞄准点、锁定目标）。
## 点信号单源、不求和：多个源同时接管没有物理意义。
## 返回 Vector2.INF 表示"这个口现在没有有效输出"，装配体会继续往下找。
func output_point(_body, _module, _port_id: StringName) -> Vector2:
	return Vector2.INF


## 世界点击被派发到能力上（雷达锁定这类"选目标"的动作）。
## hit 是点击命中的模块，点空白时为 null。返回 true 表示这次点击被消费了。
func on_click(_body, _module, _hit) -> bool:
	return false

## 世界点击被派发到"下命令"的能力上（指挥点这类"去那儿"的动作）。
## world_point 是点击处的世界坐标。返回 true 表示这条命令被消费了。
func on_command_click(_body, _module, _world_point: Vector2) -> bool:
	return false


# ---------------------------------------------------------------- 伤害账本回调
#
# 血量只有一个写入者（`LifecycleService`），所以"谁打了谁、打了多少"也只在那里算一次。
# 需要按战果记账的能力（目前只有 `LearningAI`）实现下面两条即可，
# **不要**自己在 `tick` 里逐帧比对 hp：那会多出一份基线状态，最后一下打瘫时还必然漏记。

## 自己这块模块的血量变了。`delta_hp` 带符号：负数 = 掉了多少，正数 = 补回多少；
## `reason` 是伤害类别（`Types.DMG_*`）或 `&"repair"`；`by_module` 是打它的那一块（修复时为 null）。
func on_hp_changed(_body, _module, _delta_hp: float, _reason: StringName, _by_module) -> void:
	pass


## 自己这块模块对别人造成了 `amount` 的实伤（已经扣掉对方的溢出部分）。
func on_damage_dealt(_body, _module, _target_module, _amount: float, _reason: StringName) -> void:
	pass


# ---------------------------------------------------------------- 弹体命中回调
#
# **只由抛射体的撞击结算调用**，而且只在"正面打上"（impact）时调用——蹭开（ricochet）
# 与穿透（pierce）不算打上。归属用的是同一条 `striker_of()`：命中事件与伤害归属
# 天然是同一个"谁打中了谁"，所以不需要第二条通道。
#
# 与 `on_damage_dealt` 的分工：那条只在**真掉血**时来（战果记账用），
# 这一条不要求造成任何伤害（富尔顿弹头几乎打不动东西，但贴上了就该算抓住）。

## 自己这块模块发射的弹体正面打中了 `target_module` 所在的车。
func on_hit(_body, _module, _target_module, _kind: StringName) -> void:
	pass


# ---------------------------------------------------------------- 跨关状态
#
# 模块实例上的 `state_data` 混着两种东西：**场上临时量**（富尔顿窗口进度、采样累加器）
# 与**永久量**（学习型 AI 的经验 / 解锁 / 形态 / 加成）。哪些算永久只有能力自己知道，
# 所以由能力自己声明，账本只搬它给出来的那份字典——账本不认识任何具体能力。
#
# 两个回调都带 `assembly`：有些状态是**相对整车**的（"原生体是哪几块"），只给一块模块讲不清。

## 要跨关保存的状态。键用 `String`（JSON 里没有 StringName），值必须可 JSON 化。
## 默认什么都不存：一次性状态归这一类，不需要任何人来清理。
func persistent_state(_module, _assembly) -> Dictionary:
	return {}


## 把账本里的状态装回模块。`data` 的形状与 `persistent_state` 返回值一致（已过一遍 JSON）。
## 调用时机在整车的模块都建好之后，所以这里可以按 `assembly` 反查别的模块。
func restore_state(_module, _data: Dictionary, _assembly) -> void:
	pass
