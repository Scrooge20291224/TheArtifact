class_name Abilities
extends RefCounted

## 具体能力实现。都只依赖传进来的 body 与 module，自身不持有外部引用，
## 所以模块被解除、重新对接、跨烘焙都不会让能力失效。

## 富尔顿的结算规则表。用 preload 而不是全局类名：新文件在 headless 首次运行时
## 可能还不在 `.godot/global_script_class_cache.cfg` 里。
const FultonRulesScript = preload("res://engine/sim/rules/fulton_rules.gd")
## 模块身份键（跨存档稳定）。原生体清单落盘时用它，理由见 `EvolutionRules.key_of`。
const EvolutionRulesScript = preload("res://engine/sim/rules/evolution_rules.gd")
## 地形高度 LOS（批 C，DESIGN §835）：雷达索敌的视线判定唯一来源。
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
## EW 信号场纯函数（补充设计第 4/5/6/7 条）：火控噪声与失锁判据的唯一来源。
const SignalFieldScript = preload("res://engine/sim/rules/signal_field.gd")
## 玩家自定义键位（user://keybinds.json）：能力 trigger 现问 `key_of`。
const KeybindsScript = preload("res://engine/sim/input/keybinds.gd")


## 推进器也是一种能力：把模块自带的推进器规格登记给装配体。
## 装配体统一收集后再做混控与施力，这样"能推"和"能放技能"走同一套通道。
## 执行器（§29.28，2027-01-01 用户定案）：推进器即作动器，type 声明它的品种，
## 行为全部**内建在类型上**——喷气匀加速、轮式超限漂移、履带高抓地、
## 步行脉冲蹬地、悬浮减摩擦。同一模块可挂多条 Thruster = 多个执行器，
## 同一台车可以履带+机械腿+悬浮混装：每条能力绑定同一输入组各自发力，
## 力全部丢进物理层自然求和，引擎里没有任何"组合特例"。
## 底盘 flag（通行/眼高/跌落）由装配体按执行器类型判决（最差档），见 assembly。
class Thruster extends ModuleAbility:
	## 参数表（§29.27 S3）：推进器规格数组是本能力的数据，不再是模块字段。
	func param_meta() -> Dictionary:
		return {
			"act_type": {"label": "执行器类型", "enum": ["", "wheel", "track", "walker", "hover"]},
			"specs": {"label": "推进器规格"},
			"period": {"label": "蹬地周期", "unit": "s", "min": 0.02, "max": 10.0},
			"peak": {"label": "峰值倍数", "min": 0.0, "max": 10.0},
			"trough": {"label": "谷值倍数", "min": 0.0, "max": 10.0},
		}

	var specs: Array = []
	## 执行器类型：空 = 纯喷气（不作动行走、不申报底盘、不参与通行判决）。
	var act_type: StringName = &""
	## —— 步行脉冲（原 Gait，内建为步行执行器的行为）——
	## 一个"蹬地—回落"周期的时长
	var period := 0.5
	## 脉冲峰值倍数（相位 0 时的推力放大）
	var peak := 2.4
	## 回落谷值倍数（相位接近 1 时的推力）
	var trough := 0.35
	## 只脉冲这些通道；转向用的差速通道保持平滑
	const PULSED_CHANNELS: Array = [ModuleDef.CH_FORWARD, ModuleDef.CH_STRAFE]
	## 悬浮执行器对整车摩擦的乘数（减摩擦 → 转向快）。没有喷口的风扇不吹风，不参与。
	const HOVER_FRICTION_SCALE := 0.35
	## 轮式执行器内建的漂移档（§29.28）：速度超限+侧滑角超限自动进漂移。
	## 数值取自轮式载具的实测手感（demo 轮式车手刹参数）。
	const WHEEL_DRIFT_TRIGGER := 380.0
	const WHEEL_DRIFT_RESTABLE := 300.0
	const WHEEL_DRIFT_ANGLE_TRIGGER := 15.0
	const WHEEL_DRIFT_ANGLE_RESTABLE := 8.0

	func collect_thrusters(_body, _module) -> Array:
		return specs

	func tick(body, module, delta: float) -> void:
		if act_type != &"walker" or body == null or not body.controlled:
			return
		# 步态相位只看**这块模块自己的**平移轴
		var ax: Dictionary = body.module_axes(module)
		# 只有真的在平移时才推进相位：停住时相位不动，等于"记住蹬到哪一步了"
		if absf(ax["throttle"]) > 0.05 or absf(ax["strafe"]) > 0.05:
			var phase: float = fposmod(
				float(module.get_state(&"gait_phase", 0.0)) + delta / maxf(period, 0.01), 1.0)
			module.set_state(&"gait_phase", phase)

	func thrust_multiplier(_body, module, spec) -> float:
		# 脉冲只作用于**本执行器自己的**平移通道：同车悬浮执行器保持匀加速，
		# 与步行的锯齿波在物理层自然叠加——谷值叠加不归零（用户定案）。
		if act_type != &"walker" or not specs.has(spec):
			return 1.0
		if not PULSED_CHANNELS.has(spec.channel):
			return 1.0
		# 相位在模块私有状态里：def 共享，两条腿不该被共享实例绑成同步蹬地
		var phase: float = float(module.get_state(&"gait_phase", 0.0)) if module != null else 0.0
		return lerpf(peak, trough, phase)

	func grip_multiplier(_body, _module) -> float:
		if act_type == &"hover" and not specs.is_empty():
			return HOVER_FRICTION_SCALE
		return 1.0


## 底盘抓地（§29.27 S3）：抓地/兜底/自转阻尼/转向增益是底盘能力的参数；
## ModuleDef 上的同名字段是透明代理，读写都落到这里，读取点零改动。
## §29.28 起本能力不再申报底盘类型——类型归执行器（Thruster.act_type），
## 底盘 flag 由装配体按执行器判决，不再是任何模块的参数。
class Chassis extends ModuleAbility:
	func param_meta() -> Dictionary:
		return {
			"grip": {"label": "抓地力", "min": 0.0, "max": 20000.0},
			"fallback_grip": {"label": "兜底摩擦", "min": 0.0, "max": 20000.0},
			"spin_grip": {"label": "自转阻尼", "min": 0.0, "max": 20000.0},
			"surface_grip": {"label": "支撑面摩擦下限", "min": 0.0, "max": 20000.0},
			"grip_scale": {"label": "抓地乘数", "min": 0.0, "max": 10.0},
			"steer_gain": {"label": "转向增益", "min": 0.0, "max": 10.0},
		}

	var grip := 0.0
	var fallback_grip := 150.0
	var spin_grip := 0.0
	var surface_grip := 0.0
	var grip_scale := 1.0
	var steer_gain := 1.0

	func stacking() -> StringName:
		return &"unique"


## 往复震荡：不看任何输入，按自己的节律在某根轴上正负交替施力（一个周期净冲量为零，
## 所以它只是原地来回，不会把自己推走）。用来表达"还在挣扎"——
## 焊在你车上但没被制服的敌人会带着整车晃；它挂在核心模块上，
## 核心一被制服（模块不再活跃）这条能力自动停摆，不需要任何额外判断。
class Oscillate extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"axis": {"label": "摇摆轴"},
			"force": {"label": "力", "min": 0.0, "max": 10000.0},
			"period": {"label": "周期", "unit": "s", "min": 0.05, "max": 20.0},
		}

	## 世界坐标下的施力轴。默认屏幕上下（±Y）
	var axis := Vector2.UP
	## 峰值力（一个周期内按正弦切换正负）
	var force := 1400.0
	## 一个完整来回的时长（秒）
	var period := 2.2

	func _init() -> void:
		self_driven = true

	func tick(body, module, delta: float) -> void:
		# 相位在模块私有状态里：def 会被多个模块共用，两台同 def 振荡件
		# 不该被共享实例绑成同步摆
		var phase: float = fposmod(
			float(module.get_state(&"osc_phase", 0.0)) + delta / maxf(period, 0.01), 1.0)
		module.set_state(&"osc_phase", phase)
		var wave: float = sin(phase * TAU)
		body.apply_central_force(axis.normalized() * force * wave)


## 黑客模块的能力：只提供一个"反制强度"，不施力、不发射。
## 装配体里只要有它，被别人入侵时就多一层抵抗；把它打掉/打瘫，抵抗立刻变弱。
## 这是"有黑客模块的敌人"和"没有的敌人"之间唯一的区别来源——不是给装配体打类别标记。
## [冻结] 电子战·入侵：连打累积入侵条，打满即夺走那块模块的控制权。
## 2026-12-12 起内容层不再提供入口（见 game.gd 顶部《冻结机制总表》），代码保留备用。
class Hacker extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"power": {"label": "反制强度", "min": 0.0, "max": 5.0},
		}

	## 反制强度：叠在守方基础回拽之上（0.6 基础 + 0.8 = 满血时净推进为负，硬推必输）
	var power := 0.8

	## 29.14 唯一型：强制无限配对是它的特性，同一块模块挂两个黑客不会有第二个特性。
	func stacking() -> StringName:
		return &"unique"

	func _init() -> void:
		# 它不是"吃你输入"的装置：焊进别人车里也照常为它的主人防守，
		# 所以必须放行，否则一被强制对接，敌人反而失去了反制能力。
		self_driven = true


## 捕获模块：唯一能**强制对接**（把有核装配体焊上来）的装置。
## 与 `Hacker` 分工不同——它不做远程入侵，只提供"硬接"的资格（DESIGN §16 D1）。
## [冻结] 电子战·夺取：把别人的模块整块收归己方（控制权转移，不重建模块）。
## 2026-12-12 起内容层不再提供入口（见 game.gd 顶部《冻结机制总表》），代码保留备用。
class Capture extends ModuleAbility:
	func _init() -> void:
		# 焊进别人车里也仍然是它主人的资格凭证，不参与任何输入
		self_driven = true


## 富尔顿回收装置（构想见 `docs/IDEAS.md` §5A）：**并列于强制对接与电子战**的第三条捕获通道。
##
## 它是一件**武器**：发射一枚又慢又近又轻的富尔顿弹头（弹种在内容层，`bullet_def`），
## 弹头正面贴上谁，就给谁起回收窗口。所以它继承 `Weapon`——开火、炮口、冷却、后坐
## 全都复用同一条路，没有任何"富尔顿专用发射逻辑"。
##
## 它只做三件事，其余全在别处：
##   1. 起窗口：`on_hit` 收到"自己打出的弹体贴上了某块模块"→ 挂上那台车；
##   2. 采样窗口：逐帧累计目标的速度 / 加速度 / 角速度，并盯着"还在不在绳子上"；
##   3. 到点结算：把窗口汇总成一份 ctx 交给 `FultonRules.resolve()`，按结果施加损伤，
##      再把结果广播出去（`bus.fulton_resolved`）。
##
## **归属不在这里发生**：和武器只广播 `bullet_requested` 是同一个分工——
## 引擎不知道"账本"是什么，捕获由接收方走同一条入库路（`engine/strategy/fleet.gd`）。
##
## 它**不新增任何状态机**：进度、采样、目标全在模块实例的 `state_data` 里，
## 模块被打掉/被禁用就自动停摆，不需要额外的清理分支；也没有"失能"flag——
## 结算需要的每一条输入都是场上现成的物理量。
class Fulton extends Weapon:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		var m := super.param_meta()
		m["window"] = {"label": "回收窗口", "unit": "s", "min": 0.1, "max": 30.0}
		m["leash_px"] = {"label": "绳长", "min": 10.0, "max": 5000.0}
		return m

	## 回收窗口（秒）。窗口内目标的一切挣扎都会折算进结算。
	var window := 3.0
	## 绳长：窗口内目标跑出这个距离就算脱钩（按"未挂上"处理，什么都没发生）
	var leash_px := 560.0
	## 结算种子。留 0 = 每次现场抽；测试把它预置成定值即可复现同一份结果。
	var seed_key: StringName = &"fulton_seed"

	## 29.15：回收钩没有炮口速度可报——muzzle 输出口不声明（与主表口径一致）。
	func output_wiring() -> Array:
		return []

	func _init() -> void:
		# 它是"打一发就吊"的装置，不吃驾驶输入；焊进别人车里也照常为它的主人工作
		self_driven = true
		# 回收装置不是速射武器：默认冷却按"一次回收"给，弹速按"贼慢"给。
		# 这两个数只是**出厂默认**，内容层的 `cooldown` / `bullet_speed` 照样能改。
		cooldown = 2.0
		bullet_speed = 280.0

	## 窗口还剩多少秒（0 = 没有窗口在跑）。HUD 与探针只读这里，不猜状态。
	func progress_of(module) -> float:
		if module == null or module.get_state(&"fulton_target", null) == null:
			return 0.0
		return maxf(0.0, float(module.get_state(&"fulton_t", 0.0))) / maxf(window, 0.01)

	## 自己打出的弹体**正面贴上**了另一块模块 → 给那台车起窗口。
	##
	## 只认这一条入口：发射是 `Weapon._shoot`，命中是引擎的撞击结算（`on_hit`），
	## 于是"抓住"就是一件物理事实，不需要射线、范围框或按键。
	## 一个装置同时只吊一台：窗口还在跑时后续命中一律不管。
	func on_hit(_body, module, target_module, _kind: StringName) -> void:
		if module == null or target_module == null:
			return
		var target = target_module.assembly
		if target == null or not is_instance_valid(target) or target.modules.is_empty():
			return
		if target == module.assembly:
			return
		# 与弹体碰撞豁免同源：发射器逻辑树 = 开火模块的 `signal_source`，
		# 命中模块归属 = `owner_root(target_module)`。夺来的炮与原车同体时，
		# 只有同属我逻辑树的模块会穿过去，其余模块一定起窗口；成功后整车离场入队，
		# 与"部分模块被控的车进入边界 Nature 离场自动加入舰队"同一口径。
		var my_core = module.assembly.signal_source(module) if module.assembly != null else null
		if my_core != null and target.owner_root(target_module) == my_core:
			return
		if module.get_state(&"fulton_target", null) != null:
			return
		_attach(module, target)

	## 起窗口：目标、剩余时间、采样累加器全部初始化在同一处。
	func _attach(module, target) -> void:
		module.set_state(&"fulton_target", target)
		module.set_state(&"fulton_t", window)
		module.set_state(&"fulton_n", 0)
		module.set_state(&"fulton_v", 0.0)
		module.set_state(&"fulton_a", 0.0)
		module.set_state(&"fulton_w", 0.0)
		# 加速度用"上一帧速度"差分，所以第一帧的基线必须现在取
		module.set_state(&"fulton_lastv", target.linear_velocity)

	func tick(body, module, delta: float) -> void:
		var target = module.get_state(&"fulton_target", null)
		if target == null:
			# 没在吊东西时它**仍然是一门武器**：冷却递减、扳机按下就发射，全部走父类那条路。
			# （漏了这一步就会"啥也射不出来"——本类只重写了"窗口里怎么算账"，
			#   发射本身是 `Weapon.tick` 的职责，必须显式转交。）
			super.tick(body, module, delta)
			return
		if not is_instance_valid(target) or target.modules.is_empty():
			_cancel(module)
			return
		# 采样：挣扎是**过程中**的量，所以哪怕最后没挂上也照采（它就是"它挣得多凶"）
		var v: Vector2 = target.linear_velocity
		var last: Vector2 = module.get_state(&"fulton_lastv", v)
		var n: int = int(module.get_state(&"fulton_n", 0)) + 1
		module.set_state(&"fulton_n", n)
		module.set_state(&"fulton_lastv", v)
		module.set_state(&"fulton_v",
			float(module.get_state(&"fulton_v", 0.0)) + v.length())
		module.set_state(&"fulton_a",
			float(module.get_state(&"fulton_a", 0.0)) + (v - last).length() / maxf(delta, 0.0001))
		module.set_state(&"fulton_w",
			float(module.get_state(&"fulton_w", 0.0)) + absf(target.angular_velocity))

		var left: float = float(module.get_state(&"fulton_t", 0.0)) - delta
		if left > 0.0:
			module.set_state(&"fulton_t", left)
			# 跑出绳长 = 脱钩：窗口**中途**被打断，按"未挂上"处理
			if _distance(body, module, target) > leash_px:
				_settle(body, module, target, false)
			return
		_settle(body, module, target, true)

	# ------------------------------------------------------------ 结算

	func _settle(body, module, target, attached: bool) -> Dictionary:
		_cancel(module)
		var mods: Array = target.modules.duplicate()
		var n: int = maxi(int(module.get_state(&"fulton_n", 1)), 1)
		var core = null
		for m in mods:
			if m.def.is_core and m.state != Types.State.DESTROYED:
				core = m
				break
		var seed_v := int(module.get_state(seed_key, 0))
		if seed_v == 0:
			seed_v = randi()
		var res: Dictionary = FultonRulesScript.resolve({
			"speed": float(module.get_state(&"fulton_v", 0.0)) / float(n),
			"accel": float(module.get_state(&"fulton_a", 0.0)) / float(n),
			"spin": float(module.get_state(&"fulton_w", 0.0)) / float(n),
			"hp": _hp_ratio_of(mods),
			"jam": _jam_of(mods),
			"threat_raw": _threat_raw_of(mods),
			"fuel": _fuel_of(mods),
			"core_live": core != null,
			"core_active": core != null and core.is_active(),
			"modules": _rows_of(mods),
			"attached": attached,
			"seed": seed_v,
		})
		var layer := int(res["layer"])
		if attached and layer == FultonRulesScript.LAYER_DAMAGED:
			_apply_damage(body, target, mods, res["damage"])
		if body != null and body.bus != null:
			body.bus.fulton_resolved.emit(body, module, target, res)
		return res

	## 施加损伤。**两段血量分开打**：`lifecycle.damage()` 只管当前那一段，
	## 一口气把总量打下去会跳过结构段（功能血归零那一下只到 WRECK 为止）。
	func _apply_damage(body, target, mods: Array, plan: Array) -> void:
		if body == null or body.lifecycle == null or plan.is_empty():
			return
		var before := {}
		for b in AssemblyBody._all_bodies:
			before[b] = true
		for row in plan:
			var i := int(row["index"])
			if i < 0 or i >= mods.size():
				continue
			var hp_loss := float(row["hp_loss"])
			var wk_loss := float(row["wreck_loss"])
			if hp_loss > 0.0:
				body.lifecycle.damage(target, mods[i], hp_loss)
			if wk_loss > 0.0:
				body.lifecycle.damage(target, mods[i], wk_loss)
		_discard_splits(target, before)

	## 析构后重算连通分量，**只保留含核心的那一段**（§5A.6）：
	## 被隔断的非核心子图整段丢弃——它们已经不是这台车的一部分，
	## 也不该留在场上变成白捡的零件。
	## 判据用"本次结算新生出来的刚体"，不猜哪一块是核心：分裂是烘焙干的活，这里只收尾。
	func _discard_splits(target, before: Dictionary) -> void:
		for b in AssemblyBody._all_bodies.duplicate():
			if b == target or before.has(b) or not is_instance_valid(b):
				continue
			if b.modules.is_empty():
				continue
			b.queue_free()

	# ------------------------------------------------------------ 采集

	## 最新一帧的原始量（HUD / 探针用）：窗口内的平均值与进度。
	func sample_of(module) -> Dictionary:
		var n: int = maxi(int(module.get_state(&"fulton_n", 0)), 1)
		return {
			"progress": progress_of(module),
			"speed": float(module.get_state(&"fulton_v", 0.0)) / float(n),
			"accel": float(module.get_state(&"fulton_a", 0.0)) / float(n),
			"spin": float(module.get_state(&"fulton_w", 0.0)) / float(n),
		}

	## 面积加权完好度：大件的话语权本来就比小件大。
	static func _hp_ratio_of(mods: Array) -> float:
		var acc := 0.0
		var area := 0.0
		for m in mods:
			if m.state == Types.State.DESTROYED:
				continue
			var a: float = maxf(m.def.area(), 0.0001)
			acc += m.hp_ratio() * a
			area += a
		return acc / area if area > 0.0 else 0.0

	## 面积加权 EMP 干扰条：结算那一刻还带着干扰的模块越多，富尔顿越顺。
	static func _jam_of(mods: Array) -> float:
		var acc := 0.0
		var area := 0.0
		for m in mods:
			if m.state == Types.State.DESTROYED:
				continue
			var a: float = maxf(m.def.area(), 0.0001)
			acc += clampf(m.jam, 0.0, 1.0) * a
			area += a
		return acc / area if area > 0.0 else 0.0

	## 动力余量：油箱按容量加权平均；没有油箱的载具按满油算（缺省不惩罚）。
	static func _fuel_of(mods: Array) -> float:
		var left := 0.0
		var cap := 0.0
		for m in mods:
			if ModuleAbility.param_value(m.def, "fuel_seconds") <= 0.0:
				continue
			left += maxf(m.fuel, 0.0)
			cap += ModuleAbility.param_value(m.def, "fuel_seconds")
		return clampf(left / cap, 0.0, 1.0) if cap > 0.0 else 1.0

	## 威胁度原值 = Σ(射速 × 射程)。射程取"弹速 × 弹体寿命"，
	## 全部读 `Weapon` 自己已有的字段，不另建一张武器表。
	static func _threat_raw_of(mods: Array) -> float:
		var total := 0.0
		for m in mods:
			if m.state == Types.State.DESTROYED:
				continue
			for ab in m.def.abilities:
				if not (ab is Weapon):
					continue
				var rate: float = 1.0 / maxf(ab.cooldown, 0.02)
				var life: float = 1.5
				var bdef = ab.current_bullet()
				if bdef != null and bdef.projectile_lifetime > 0.0:
					life = bdef.projectile_lifetime
				total += rate * ab.bullet_speed * life
		return total

	## `FultonRules.damage_plan()` 的输入行。顺序 = `body.modules` 的顺序，
	## 因为清单里的 index 就是拿它当坐标系的。
	static func _rows_of(mods: Array) -> Array:
		var rows: Array = []
		for m in mods:
			rows.append({
				"material": m.def.material,
				"core": m.def.is_core,
				"hp": float(m.hp),
				"hp_max": float(m.hp_max),
				"wreck_hp": float(m.wreck_hp),
				"wreck_max": float(m.def.hp_wreck) if m.def.hp_wreck > 0.0
					else float(m.def.hp) * 2.0,
			})
		return rows

	# ------------------------------------------------------------ 归属

	static func _distance(body, module, target) -> float:
		var from: Vector2 = body.module_world_position(module)
		return from.distance_to(target.global_transform * target.center_of_mass)

	## 放弃窗口。只清"这一次挂上"的进度，不动别的状态。
	static func _cancel(module) -> void:
		module.set_state(&"fulton_target", null)
		module.set_state(&"fulton_t", 0.0)


## 学习型 AI（构想见 `docs/IDEAS.md` §4.8）：把"打仗"本身记成经验。
##
## 它不新增任何战斗状态，只记账，每条来源都对应一个已经存在的物理事实：
##   * 自己掉血   → 受击经验（`on_hp_changed` 负数）；
##   * 自己回血   → 被修复经验（`on_hp_changed` 正数）；
##   * 打别人掉血 → 战果经验（`on_damage_dealt`）。
##
## 前两条**不是**逐帧比对 hp：血量只有一个写入者（`LifecycleService.damage/repair*`），
## 它在写完的那一帧就把实伤差值送过来。于是最后一下被打瘫不会漏记、
## 也不会因为 tick 顺序把一次修复记成两半。
##
## 总经验是**唯一**真源：等级、"还差多少升下一级"全部现算（多算少记），
## 所以解锁科技树只花经验、不花等级，两者永远对得上。
class LearningAI extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"xp_taken": {"label": "受击经验", "min": 0.0, "max": 100.0},
			"xp_repaired": {"label": "修复经验", "min": 0.0, "max": 100.0},
			"xp_dealt": {"label": "输出经验", "min": 0.0, "max": 100.0},
			"level_xp": {"label": "等级门槛"},
		}

	## 经验的折算口径：都按"占出厂功能血量的比例"给分。
	## 于是大件挨半天与小件被秒杀同价，也不会因为谁血厚谁刷分快。
	var xp_taken := 12.0
	var xp_repaired := 6.0
	var xp_dealt := 12.0
	## 等级门槛（累计经验）。等级 = 走过的门槛数；只进不退（§4.10）。
	var level_xp: Array = [0.0, 12.0, 30.0, 60.0, 100.0, 150.0]
	## 状态键。经验存在**模块实例**上，所以随模块跨烘焙、跨对接、跨铁匠铺存活。
	var xp_key: StringName = &"xp"
	var unlocked_key: StringName = &"xp_unlocked"
	## 原生体的模块 uid 清单（§4.9）。**没有记录过就只算自己**——
	## 最初的形态本来就是"一个模块"，于是这一条在单模块阶段零记账，
	## 只有进化过一次才需要写下来。
	var native_key: StringName = &"native_uids"
	## 进化形态 id（没进化过为空）。
	var form_key: StringName = &"form"
	## 随机进化的永久加成 `{属性: 倍率}`（§4.14），定向进化为空。
	var bonus_key: StringName = &"variant_bonus"

	func _init() -> void:
		# 焊进别人车里也照常为它的主人学习：它不是"吃你输入"的装置
		self_driven = true

	func xp_of(module) -> float:
		return float(module.get_state(xp_key, 0.0)) if module != null else 0.0

	## 等级由总经验现算：没有第二份"等级"要同步。
	func level_of(module) -> int:
		var xp := xp_of(module)
		var lv := 0
		for i in level_xp.size():
			if xp >= float(level_xp[i]):
				lv = i
		return lv

	## 升到下一级还差多少经验（已是最高级时返回 0）。
	func xp_to_next(module) -> float:
		var lv := level_of(module)
		if lv + 1 >= level_xp.size():
			return 0.0
		return maxf(float(level_xp[lv + 1]) - xp_of(module), 0.0)

	func unlocked_of(module) -> Array:
		return module.get_state(unlocked_key, [])

	## 花经验解锁一件（科技树的节点，见 §4.8）。经验不够返回 false 且不扣分。
	## 查重两种形状都认：内存里是 `StringName`，从账本读回来的那一份是 `String`。
	func unlock(module, what: StringName, cost: float) -> bool:
		var bag: Array = unlocked_of(module)
		if bag.has(what) or bag.has(String(what)) or xp_of(module) < cost:
			return false
		module.set_state(xp_key, xp_of(module) - cost)
		bag.append(what)
		module.set_state(unlocked_key, bag)
		return true

	## 直接给经验（投送奖励、调试这类外部入口）。正常战果走下面两条回调。
	func gain(module, amount: float) -> void:
		if module == null or amount <= 0.0:
			return
		module.set_state(xp_key, xp_of(module) + amount)

	## 自己掉血 / 回血：同一个出口，方向由符号决定。
	func on_hp_changed(_body, module, delta_hp: float, _reason: StringName, _by_module) -> void:
		if module == null or module.state == Types.State.DESTROYED:
			return
		var full: float = maxf(float(module.hp_max), 0.0001)
		if delta_hp < 0.0:
			gain(module, -delta_hp / full * xp_taken)
		elif delta_hp > 0.0:
			gain(module, delta_hp / full * xp_repaired)

	## 战果：按对方的出厂血量折算，所以"打残骸"（实伤很小）几乎不刷分。
	func on_damage_dealt(_body, module, target_module, amount: float, _reason: StringName) -> void:
		if module == null or target_module == null or amount <= 0.0:
			return
		gain(module, amount / maxf(float(target_module.hp_max), 0.0001) * xp_dealt)

	## 装配体上所有带学习型 AI 的 `{ability, module}`。
	## 账本（跨关存经验）、进化、HUD 都用这一处找法，免得各写一遍遍历。
	static func find_in(assembly) -> Array:
		var out: Array = []
		if assembly == null:
			return out
		for m in assembly.modules:
			var hit := of_module(m)
			if not hit.is_empty():
				out.append(hit)
		return out


	## 单块模块上的学习型 AI（没有就返回空字典）。
	static func of_module(module) -> Dictionary:
		if module == null:
			return {}
		for ab in module.def.abilities:
			if ab is LearningAI:
				return {"ability": ab, "module": module}
		return {}


	## 一组模块里"学习的主体"——进化时经验/解锁/形态跟着它搬到新形态对应的那一块去。
	static func of(modules: Array) -> Dictionary:
		for m in modules:
			var hit := of_module(m)
			if not hit.is_empty():
				return hit
		return {}


	## 原生体的 uid 清单。默认 = 只有自己（最初的单模块形态）。
	func native_uids_of(module) -> Array:
		var v = module.get_state(native_key, [])
		if v is Array and not (v as Array).is_empty():
			return v
		return [module.uid]


	## 原生体在**整车**里的身份键清单（`EvolutionRules.key_of`）。
	## 落盘只写这个形状：uid 是运行期计数器，重开一局就重排，存了也认不回来。
	## 找不到对应的块（这一局已经被打没 / 被拆走）就跳过，全跳空则退回"只有自己"。
	func native_keys_of(module, assembly) -> Array:
		var self_key := EvolutionRulesScript.key_of(module.def.id, module.local_xform)
		if assembly == null:
			return [self_key]
		var want := {}
		for u in native_uids_of(module):
			want[int(u)] = true
		var out: Array = []
		for m in assembly.modules:
			if m != null and m.def != null and want.has(int(m.uid)):
				out.append(EvolutionRulesScript.key_of(m.def.id, m.local_xform))
		return out if not out.is_empty() else [self_key]


	## 进化后重记原生体与形态（只有进化那一步会写）。
	func set_native(module, uids: Array, form_id: StringName = &"") -> void:
		module.set_state(native_key, uids.duplicate())
		if not String(form_id).is_empty():
			module.set_state(form_key, form_id)


	# ------------------------------------------------------------ 落盘 / 还原

	## 随机进化的永久加成 `{StringName: 倍率}`。
	## 账本里键是 `String`（JSON 没有 StringName），读到的地方一律经过这里，
	## 于是"内存里的键"和"盘上的键"不会形成两种形状。
	func bonus_of(module) -> Dictionary:
		var raw = module.get_state(bonus_key, {}) if module != null else {}
		var out := {}
		if raw is Dictionary:
			for k in (raw as Dictionary).keys():
				out[StringName(String(k))] = float(raw[k])
		return out


	## 要跨关保存的四样：经验 / 解锁 / 形态 / 加成，外加进化过的原生体清单。
	## 原生体只在**不是"只有自己"**时才写——默认形态的键清单每次读都现算，
	## 写下来反而会在"换了更大的车、自己那块挪了位置"之后变成过期数据。
	func persistent_state(module, assembly) -> Dictionary:
		var out := {
			String(xp_key): xp_of(module),
			String(unlocked_key): _as_strings(unlocked_of(module)),
			String(form_key): String(module.get_state(form_key, "")),
		}
		var bonus := bonus_of(module)
		if not bonus.is_empty():
			var flat := {}
			for k in bonus.keys():
				flat[String(k)] = float(bonus[k])
			out[String(bonus_key)] = flat
		var keys := native_keys_of(module, assembly)
		if keys.size() > 1 or String(keys[0]) != EvolutionRulesScript.key_of(
				module.def.id, module.local_xform):
			out[String(native_key)] = keys
		return out


	## 还原。原生体清单按 `assembly` 里的块**现查回 uid**——这样它在每局都是对的，
	## 不需要账本去记"哪块是哪块"。查不到任何一块时保持空 = 只有自己。
	func restore_state(module, data: Dictionary, assembly) -> void:
		if data.has(String(xp_key)):
			module.set_state(xp_key, float(data[String(xp_key)]))
		if data.has(String(unlocked_key)):
			var bag = data[String(unlocked_key)]
			module.set_state(unlocked_key, _as_strings(bag if bag is Array else []))
		if data.has(String(form_key)):
			module.set_state(form_key, StringName(String(data[String(form_key)])))
		if data.has(String(bonus_key)):
			var b = data[String(bonus_key)]
			if b is Dictionary and not (b as Dictionary).is_empty():
				module.set_state(bonus_key, (b as Dictionary).duplicate())
		if not data.has(String(native_key)) or assembly == null:
			return
		var want := {}
		for k in data[String(native_key)]:
			want[String(k)] = true
		var uids: Array = []
		for m in assembly.modules:
			if m != null and m.def != null \
					and want.has(EvolutionRulesScript.key_of(m.def.id, m.local_xform)):
				uids.append(m.uid)
		if not uids.is_empty():
			module.set_state(native_key, uids)


	static func _as_strings(bag: Array) -> Array:
		var out: Array = []
		for x in bag:
			out.append(String(x))
		return out




## 这个能力只说明"这台车会主动来焊你，并按 tap_hz 敲你的核心"。
## 之所以放在模块上而不是写死成敌人类型：把它打掉/打瘫，登舰行为就没了。
## [冻结] 敌方登舰：AI 自己开过来强焊到目标上，反过来敲核心。
## 2026-12-12 起内容层不再生成（DEBUG_BOARDING_TEST 关闭），代码保留备用。
## 复活时它是**纯服务端 AI**，不涉及客户端意图，对联网没有额外要求。
class BoardingAI extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"speed": {"label": "速度", "min": 0.0, "max": 1000.0},
			"tap_hz": {"label": "点按频率", "min": 0.1, "max": 30.0},
		}

	## 接近玩家的巡航速度（px/s）
	var speed := 240.0
	## 焊上来之后，它每秒"敲"多少下（换算成和玩家一样的离散冲量）
	var tap_hz := 4.0

	func _init() -> void:
		self_driven = true


## 步态：行走式机动的"锯齿脉冲"发力。
## 平移通道的推力不再恒定，而是每 period 秒一次蹬地：瞬间到 peak，
## 然后线性回落到 trough，再瞬间跳回 peak。转向通道不脉冲，仍是平滑匀加速。
## 相位在"没有平移输入"时冻结，所以松开再按下是从上次的相位继续，而不是从 0 重来。
## [退役 2027-01-01 §29.28] Gait 步态能力并入步行执行器：act_type=="walker" 的
## Thruster 自带锯齿脉冲（period/peak/trough 成了执行器参数），且脉冲只作用于
## 本执行器自己的 specs——多执行器混装时与悬浮的匀加速在物理层自然叠加。


## 助推：按 R 沿车头方向给整车一个冲量。默认键 R，玩家可改（按模块 id）。
class Boost extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"impulse": {"label": "冲量", "min": 0.0, "max": 10000.0},
			"cooldown": {"label": "冷却", "unit": "s", "min": 0.05, "max": 30.0},
		}

	var impulse := 1400.0
	var cooldown := 2.0

	func tick(body, module, delta: float) -> void:
		var left: float = maxf(0.0, float(module.get_state(&"boost_cd", 0.0)) - delta)
		module.set_state(&"boost_cd", left)

	func listens_key(_module = null) -> int:
		return KEY_R


	func key_desc() -> String:
		return "加速冲刺（冲拳）"

	func trigger(body, module, key: int) -> bool:
		if key != KeybindsScript.key_of(module.def.id, KEY_R) \
				or float(module.get_state(&"boost_cd", 0.0)) > 0.0:
			return false
		# 过质心的中心冲量：只改线速度，不额外制造力矩
		body.apply_central_impulse(body.get_control_forward() * impulse)
		module.set_state(&"boost_cd", cooldown)
		return true


## 强制悬浮：按 T 切换。开启期间整车抓地力按乘数下降，关掉即恢复。默认键 T，可改。
class Hover extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"multiplier": {"label": "抬升倍数", "min": 0.0, "max": 5.0},
		}

	var multiplier := 0.3

	func listens_key(_module = null) -> int:
		return KEY_T


	func key_desc() -> String:
		return "强制悬浮 开/关"

	func trigger(_body, module, key: int) -> bool:
		if key != KeybindsScript.key_of(module.def.id, KEY_T):
			return false
		module.set_state(&"hover", not bool(module.get_state(&"hover", false)))
		return true

	func grip_multiplier(_body, module) -> float:
		return multiplier if bool(module.get_state(&"hover", false)) else 1.0


## 干扰机开关（2026-12-27 用户定稿）：不再常开，默认 J，玩家可改（按模块 id）。
## 关 = §25.18 停摆口径：不出力、不干扰、不烧油，仍导电仍可被夺——
## 与信号面板的 ⏻ 是**同一把闸**（set_module_halted），不是新状态位。
class JamToggle extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"jam_power": {"label": "干扰功率", "min": 0.0, "max": 5.0},
			"active_signal": {"label": "暴露强度", "min": 0.0},
		}

	## 常开噪声源功率（§28.4）：> 0 即干扰机，按本值持续吃载具燃料、断油即停。
	var jam_power := 0.0
	## 向外发射强度：干扰机是全场最强发射源（开机即信标，被动侦听用）。
	var active_signal := 0.0

	func listens_key(_module = null) -> int:
		return KEY_J


	func key_desc() -> String:
		return "干扰机 开/关"

	func trigger(_body, module, key: int) -> bool:
		if key != KeybindsScript.key_of(module.def.id, KEY_J):
			return false
		var a = module.assembly
		if a == null or not is_instance_valid(a):
			return false
		a.set_module_halted(int(module.uid), not a.module_halted(int(module.uid)))
		return true


## 手刹漂移：按住空格强制进入漂移，松开回到正常的双阈值判定。
## 只有在"尚未满足恢复条件"时按才有效——已经稳住的车按手刹不该原地甩尾。
## 这个能力挂在轮式底盘模块上，悬浮/坦克底盘没有它就按不出手刹。
class Handbrake extends ModuleAbility:
	## 参数表（§29.27 S3）：漂移迟滞阈值是手刹能力的参数，ModuleDef 字段为透明代理。
	func param_meta() -> Dictionary:
		return {
			"drift_trigger": {"label": "漂移触发速度", "min": 0.0},
			"drift_restable": {"label": "漂移恢复速度", "min": 0.0},
			"drift_angle_trigger": {"label": "漂移触发夹角", "unit": "°", "min": 0.0, "max": 180.0},
			"drift_angle_restable": {"label": "漂移恢复夹角", "unit": "°", "min": 0.0, "max": 180.0},
		}

	var drift_trigger := 0.0
	var drift_restable := 0.0
	var drift_angle_trigger := 25.0
	var drift_angle_restable := 12.0

	## 29.14 唯一型：一块模块挂两个手刹和挂一个完全一样。
	func stacking() -> StringName:
		return &"unique"

	func tick(body, _module, _delta: float) -> void:
		var f = body.input_frame
		var held: bool = f != null and f.handbrake
		body.force_drift = held and not body.drift_can_recover()


## 碾压：只有带这个能力的模块（履带之类）才有。
## 当"本模块的边缘"压住外部 Artifact，且整车速度方向正指向被压住的那一个，
## 就按间隔持续对它造成伤害。
## 与撞击伤害是两回事：碾压是**单方面**的，攻击方不承担任何伤害，也没有反作用力。
class Crush extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"power": {"label": "碾压力", "min": 0.0, "max": 200.0},
			"interval": {"label": "间隔", "unit": "s", "min": 0.01, "max": 5.0},
			"min_speed": {"label": "触发速度", "min": 0.0, "max": 500.0},
			"aim_dot": {"label": "朝向点积", "min": -1.0, "max": 1.0},
		}

	## 碾压威力：结算时按对方装甲折扣，与子弹同一口径
	var power := 10.0
	## 结算间隔：不是每帧掉血，避免一接触就秒杀，也方便读数值
	var interval := 0.15
	## 速度下限：停着或原地转不算碾
	var min_speed := 30.0
	## 速度方向与"指向目标"的点乘阈值，必须是往对方身上开
	var aim_dot := 0.3

	func _init(p_power := 10.0, p_interval := 0.15) -> void:
		power = p_power
		interval = p_interval

	func tick(body, module, delta: float) -> void:
		# 调试模式：碰撞伤害整体关闭（含碾压），测试期不让易碎件被蹭掉
		if not AssemblyBody.collision_damage_enabled:
			return
		if body.lifecycle == null or not body.controlled:
			return
		for c in body.crush_targets(module):
			var other = c["other"]
			var target = c["other_module"]
			if not is_instance_valid(other) or target == null:
				continue
			# 目标模块可能已解除对接：伤害跟着模块走，不跟着当初那块刚体走
			var target_asm = target.assembly
			if not is_instance_valid(target_asm):
				continue
			# 直行才有碾压，侧蹭、被顶着倒退都不算
			if not body.is_crushing(other, module, min_speed, aim_dot):
				continue
			var key: String = body.crush_key(other, module)
			var left: float = float(body.crush_cooldown.get(key, 0.0)) - delta
			if left > 0.0:
				body.crush_cooldown[key] = left
				continue
			body.crush_cooldown[key] = interval
			var effective: float = maxf(1.0, power - target.def.armor)
			body.lifecycle.damage(target_asm, target, effective, Types.DMG_KINETIC, module)


## 武器：模块上的枪。开火是能力，所以枪跟着模块走——
## 模块解除对接或被打瘫，武器就不在装配体的能力表里，自然停火，不需要额外开关。
## 弹种的全部物理参数（质量、装甲、血量、跳弹）都在 bullet_def 里，
## 武器只负责"多久打一发、打几颗、散多开"。
class Weapon extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"cooldown": {"label": "冷却", "unit": "s", "min": 0.02, "max": 10.0, "step": 0.01},
			"bullet_speed": {"label": "初速", "unit": "px/s", "min": 0.0, "max": 4000.0, "step": 10.0},
			"pellets": {"label": "弹丸数", "min": 1, "max": 32, "step": 1},
			"spread_deg": {"label": "散布", "unit": "°", "min": 0.0, "max": 90.0, "step": 0.1},
			"muzzle_offset": {"label": "枪口偏移"},
			"recoil_buffer": {"label": "缓冲", "min": 0.05, "max": 10.0, "step": 0.05},
			"elev_min_deg": {"label": "仰角下限", "unit": "°", "min": -90.0, "max": 90.0},
			"elev_max_deg": {"label": "仰角上限", "unit": "°", "min": -90.0, "max": 90.0},
			"bullet_schedule": {"label": "引信装定"},
			"beam": {"label": "光束武器"},
			"beam_damage": {"label": "光束伤害", "min": 0.0, "max": 5000.0},
			"beam_range": {"label": "光束射程", "min": 0.0, "max": 8000.0},
			"beam_width": {"label": "光束宽度", "min": 0.0, "max": 60.0},
			"beam_trail": {"label": "轨迹时长", "unit": "s", "min": 0.0, "max": 5.0},
			"beam_color": {"label": "光束颜色"},
			"beam_pierce_walls": {"label": "穿墙"},
			"beam_pierce": {"label": "穿透强度", "min": 1.0, "max": 20.0, "step": 0.1},
		}

	var bullet_def: ModuleDef
	var cooldown := 0.14
	## 初速 v0（2026-12-31 用户定音哨兵语义，直射/曲射/激光由它推导）：
	## >0 实弹（> Types.DIRECT_SPEED_THRESHOLD=350 直射、≤350 低速）、
	## 0 = 地雷/炮塔放置类（零速落地）、-1 = 激光（无弹体，直接配激光参数）。
	## 引擎执行侧不合并三类（Weapon/Howitzer/Laser 照旧），本字段只是数据层的
	## 统一引用；JSON 键名不变（bullet_speed），哨兵值由锻造台/内容层产生。
	var bullet_speed := 950.0
	## 一次打出几颗弹丸、总散布角（度）。单发时按 ±spread 随机
	var pellets := 1
	var spread_deg := 2.0
	## 枪口位置（模块局部坐标）
	var muzzle_offset := Vector2(26.0, 0.0)
	## 弹速上报口：火控从武器这里取初速，而不是自己存一份常量
	var muzzle_port: StringName = &"muzzle"
	## 缓冲系统：1 = 无缓冲，按动量守恒把弹丸动量全额反推给载具；数值越大后座越小。
	## 预留给以后的缓冲模块调节，暂时固定为 1。
	var recoil_buffer := 1.0
	## 对空/对地档位（2026-12-30 用户定音：can_aa 字段退役，资格由仰角上限
	## 推导——elev_max_deg > 0° 才响应 X）。aa 是"当前模式"，不是换弹：冷却、
	## 散布全部沿用。两种模式的差别在**瞄准高度剖面**——对空瞄向
	## (瞄准点, H_SKY)、对地瞄向瞄准点的地表高度；拦截看弹体间的高度容差，
	## 不看物理层。2026-12-31 用户定音"一门炮一种弹"：bullet_def_aa 退役，
	## 切档不换弹种，弹道差异全部由俯仰区间表达。
	## 运行档位在模块状态 `aa_mode` 里（X 是逐模块按的，def 共享的两挺枪
	## 不该被一个开关一起翻）。
	var aa := false
	## 俯仰限界（2026-12-30 用户定音）：实际瞄准点受仰角区间钳制——解出的
	## 隐含仰角出界就贴边打，不报错不偏移。上限 > 0° 能对空、下限 < 0° 能对地。
	## 缺省标准值直射 [-5, +10]（榴弹炮子类给 [10, 85]）。
	var elev_min_deg := -5.0
	var elev_max_deg := 10.0
## 引信装定表（§29.4，2026-12-31 阶段 4）：能力键 → delay 秒。
## 发射时随 `bullet_requested` 传给弹体，弹体上同名 bullet_ 能力到点才武装；
## 缺键 = 0（立即），显式 -1 = 不执行。控制权全在发射器——同一弹头从不同
## 炮打出可有不同装定，弹体要素库不自带时序。JSON 键同名直通。
	var bullet_schedule := {}
	## hitscan 光束（2027-01-01 用户定音，对齐原作引擎的 laser 实现）：
	## 电磁炮/14mm 无壳弹这类超高速武器不走弹体物理——开火瞬间沿瞄准线结算，
	## 无弹体、无飞行时间、无穿模。两层 Nature：
	##   伤害层 = 超短命高 DoT 伤害束（剂量带装甲遮挡：穿透挂装甲值结算，
	##     "一杆穿一列"是遮挡模型的涌现行为）；
	##   轨迹层 = 固定在世界坐标、不随炮口转的无伤害束，存在 beam_trail 秒。
	## Zeus 慢充能（cooldown ≥2s + 高亮长轨迹）；14mm 无壳弹高射速 =
	## 轨迹极短，视觉上就是光束在那闪烁。JSON 键同名直通。
	var beam := false
	## 一次开火、一个模块在满剂量（无遮挡）下吃到的总伤害
	var beam_damage := 0.0
	var beam_range := 1800.0
	var beam_width := 6.0
	## 轨迹束存在时长（秒）。0 = 无轨迹层
	var beam_trail := 0.5
	## [r,g,b,a]，空 = 引擎默认暖橙
	var beam_color: Array = []
	## 穿墙束（2027-01-01 Zeus 定音，对齐原作表现）：true = 光束不被地形/墙
	## 截断——隔着几栋建筑一枪穿透打到目标，沿途的可破坏墙吃一份伤害但
	## 不挡光束。14mm 无壳弹这类普通直射束维持 false。
	var beam_pierce_walls := false
	## 穿透强度：剂量遮挡标定的放大倍数（block_scale = 200 × 本值）。
	## 1 = 标准口径（装甲 80 的板挡 0.4 剂量）；Zeus 给 6——装甲 80 只挡
	## 0.067，穿几块板/几栋墙剂量几乎不衰，"伤害极高"落在遮挡模型上。
	var beam_pierce := 1.0

	## 29.15 接线声明：扳机口必带；打**追踪弹**的炮再带 lock 口（发射链
	## `lock_target` 读它取锁定目标——判据与 spawn_bullet 同源：弹种带
	## bullet_homing 能力）。输出口 = muzzle（火控读出膛速度的 point 口）。
	func input_wiring() -> Array:
		var out: Array = [{"id": "trigger", "semantic": "fire"}]
		if bullet_def != null:
			for ab in bullet_def.abilities:
				if ab.has_method("bullet_key") and ab.bullet_key() == &"bullet_homing":
					out.append({"id": "lock", "semantic": "aim_point",
						"shape": "point", "default": "none"})
					break
		return out

	func output_wiring() -> Array:
		return [{"id": "muzzle", "semantic": "muzzle_speed", "shape": "point"}]

	func _init(p_def: ModuleDef = null, p_cooldown := 0.14, p_speed := 950.0) -> void:
		bullet_def = p_def
		cooldown = p_cooldown
		bullet_speed = p_speed

	## 对空资格：仰角上限推导（can_aa 字段退役）。榴弹炮子类覆写为 false
	## ——它只有曲射一种模式，X 对它没有意义。
	func aa_allowed() -> bool:
		return elev_max_deg > 0.0

	## 瞄准高度剖面的仰角钳制（贴边）。隐含仰角 = atan2(z1 − z0, 平面距离)；
	## 出界就把 z1 拉回界上——够不着的仰角自动贴边，不报错不偏移。
	## 纯函数，武器与炮塔共用，单测直接打。
	static func clamp_elev_z1(z0: float, planar: float, z1: float,
			min_deg: float, max_deg: float) -> float:
		if planar <= 1.0:
			return z1
		var implied := rad_to_deg(atan2(z1 - z0, planar))
		if implied >= min_deg and implied <= max_deg:
			return z1
		return z0 + planar * tan(deg_to_rad(clampf(implied, min_deg, max_deg)))

	## X 切换对空/对地。对空资格不成立的武器按了不响应，返回 false 让提示行
	## 说明原因。单模式武器（只有榴弹模式的炮）就是"只有一种模式不能切换"
	## 的那一类。默认键 X，玩家可改（按模块 id）。
	func listens_key(_module = null) -> int:
		return KEY_X if aa_allowed() else 0

	func key_desc() -> String:
		return "对空 / 对地 切换"

	func trigger(_body, module, key: int) -> bool:
		if key != KeybindsScript.key_of(module.def.id, KEY_X) or not aa_allowed():
			return false
		module.set_state(&"aa_mode", not mode_aa(module))
		return true

	## 这块模块当前的对空/对地档位。状态优先，缺省回落 def 预置。
	func mode_aa(module) -> bool:
		if module != null:
			return bool(module.get_state(&"aa_mode", aa))
		return aa

	## 当前模式实际打出去的弹种。2026-12-31"一门炮一种弹"：恒返主弹，
	## 对空/对地只切瞄准剖面（bullet_def_aa 退役）。
	func current_bullet(_module = null) -> ModuleDef:
		return bullet_def

	## 弹速上报：火控按需来取。
	## 用 point 形态而不是 level，是因为 level 通道会被钳到 [-1, 1]，传不了 950 这种量。
	func output_point(_body, _module, port_id: StringName) -> Vector2:
		if port_id != muzzle_port:
			return Vector2.INF
		return Vector2(bullet_speed, 0.0)

	func tick(body, module, delta: float) -> void:
		var left: float = maxf(float(module.get_state(&"fire_cd", 0.0)) - delta, 0.0)
		module.set_state(&"fire_cd", left)
		var bdef: ModuleDef = current_bullet(module)
		if bdef == null or body.bus == null:
			return
		if not body.controlled:
			return
		# 扳机按**这块模块自己的写入者**读：夺取来的炮用的是夺取者的扳机
		if not bool(body.module_axes(module)["fire"]) or left > 0.0:
			return
		var xf: Transform2D = body.module_world_xform(module)
		var muzzle: Vector2 = xf * muzzle_offset
		var forward: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
		# 弹体归属 = 这块炮所属逻辑链路根的 IFF：无核无人机的炮跟着遥控端走，
		# 近防塔才能分清"我的弹"和"飞向我的弹"。
		var faction: int = AssemblyBody.iff_of(module)
		# 只有真的打出去了才进冷却、才算"开火有声"：
		# 榴弹炮在炮管前方没有目标时会拒绝发射（空放不该上膛）。
		if not _shoot(body, module, muzzle, forward, bdef, faction):
			return
		# 射速随损：残血的炮冷却按自己模块的血量档拉长；满血系数 1.0，和原逻辑一致。
		module.set_state(&"fire_cd", scaled_cooldown(module, cooldown))
		# 开火有声：哨戒雷达靠这一条在噪声窗口内穿透掩体锁定
		body.mark_noise()

	## 发射动作，返回"这一发到底打出去没有"。
	## 默认沿炮口朝向打若干颗弹丸，并按弹丸动量反推载具；
	## 榴弹炮重写它，改成"沿炮管方向按装定距离解一条抛射弹道"。
	##
	## **瞄准高度剖面**（2026-12-22 用户定：直射瞄准采用带高度变化的对坐标点
	## 瞄准）：从发射车中心高度连一条直线到瞄准点——
	##   * 对地模式（aa = false）：瞄准点高度 = 瞄准点的地表高度，仰角 ≤ 0
	##     （瞄准点比车心低）；
	##   * 对空模式（aa = true）：瞄准点高度 = 天空高度 Types.H_SKY（固定），
	##     仰角随瞄准点远近增大/减小。
	## 3D 弹速 = bullet_speed 沿这条线：水平分量 = v0·cos(仰角)（2D 物理速度），
	## 竖直分量交给弹体沿剖面推进。瞄准点不可用（AI 车 / headless）回落平飞
	## ——旧行为，AI 炮不读玩家的鼠标。
	func _shoot(body, module, muzzle: Vector2, forward: Vector2, bdef: ModuleDef, faction: int) -> bool:
		# 光束武器：无弹体，开火即结算（见 _fire_beam）。榴弹炮子类整段重写
		# _shoot，不会走到这里；光束炮永远打得出去，不做空放拒绝。
		if beam:
			return _fire_beam(body, module, muzzle, forward)
		var recoil := Vector2.ZERO
		# 弹丸不能从**同一个点**出膛：弹头自己是有碰撞体的，同点生成会当场互相压住，
		# 而弹丸的结构血量极低（霰弹丸 hp 0.25），一碰就 disabled，伤害判定直接作废。
		# 沿各自的飞行方向按"弹头外接直径 + 1px"错开：初始必然不重叠，
		# 又不改变扇形几何（偏移沿自身方向，准星交点不动）。
		var step: float = pellet_step(bdef)
		# 瞄准高度剖面：玩家 = 鼠标沿炮管轴的投影（与榴弹炮同一口径）；
		# mouse_world 无限（AI / 探针）= 平飞，不偷真实鼠标。
		var aim: Vector2 = body.mouse_world
		var z0: float = muzzle_eye_z(body)
		var z1: float = z0
		var v_h: float = bullet_speed
		var aim_dist := 1.0
		if aim.is_finite():
			var dist: float = (aim - muzzle).dot(forward)
			aim_dist = maxf(dist, 60.0)
			var aim_point := muzzle + forward * aim_dist
			z1 = Types.H_SKY if mode_aa(module) \
				else TerrainRulesScript.height_at(body.nature, aim_point)
			# 俯仰限界（2026-12-30 用户定音）：隐含仰角出界就贴边——
			# 对空够不着天顶的炮打到上限仰角，对地够不着的（太近）贴下限。
			z1 = clamp_elev_z1(z0, aim_dist, z1, elev_min_deg, elev_max_deg)
			v_h = shot_vh(bullet_speed, z0, z1, aim_dist)
		for i in pellets:
			var offset := 0.0
			if pellets > 1:
				offset = lerpf(-spread_deg, spread_deg, float(i) / float(pellets - 1))
			else:
				offset = randf_range(-spread_deg, spread_deg)
			var dir: Vector2 = forward.rotated(deg_to_rad(offset))
			body.bus.bullet_requested.emit(
				muzzle + dir * (step * float(i)),
				dir,
				v_h,
				bdef,
				faction,
				body.fire_ignore(module),
				0.0,
				z0, z1, aim_dist,
				bullet_schedule,
				module
			)
			# 后坐力 = 弹丸带走动量的反作用。弹丸质量与出膛速度就是它的动量，
			# 这里在发射瞬间按同一份动量反向推回载具，所以后座量 = 冲量 / 载具质量，
			# 之后能滑多远由抓地力决定：轻且抓地小 → 被推飞，重或抓地大 → 几乎不动。
			recoil -= dir * bdef.mass * v_h
		if recoil != Vector2.ZERO:
			# 枪口偏心施加，偏心时同时带出力矩；缓冲系统先削弱这份冲量。
			# 走 add_impulse 而不是直接 apply_impulse：摩擦的低速死区在本帧稍后会写速度，
			# 直接施加会被它吞掉（静止开火时后座完全不生效）。
			body.add_impulse(recoil / maxf(recoil_buffer, 0.001), muzzle, "recoil_intercept")
		return true

	## hitscan 光束开火（2027-01-01 用户定音，对齐原作引擎的 laser 实现）：
	## 无弹体、无后坐（光子不带动量）——沿炮口朝向广播一道光束请求，
	## 结算与两层 Nature 全在 CombatService.on_beam_request（命中伤害、
	## 地形截断都要 sim 侧上下文，武器只管"往哪打、什么参数"）。
	## 散布沿用 spread_deg；永远打得出去（不做空放拒绝）。
	func _fire_beam(body, module, muzzle: Vector2, forward: Vector2) -> bool:
		if body.bus == null:
			return false
		var dir: Vector2 = forward.rotated(deg_to_rad(randf_range(-spread_deg, spread_deg)))
		var specs := {
			"damage": beam_damage,
			"range": beam_range,
			"width": beam_width,
			"trail": beam_trail,
			"color": beam_color,
			"pierce_walls": beam_pierce_walls,
			"pierce": beam_pierce,
		}
		body.bus.beam_requested.emit(muzzle, dir, specs, bullet_def,
			AssemblyBody.iff_of(module), body.fire_ignore(module), module)
		return true

	## 并排弹丸的初始间距：取弹头多边形的外接直径 + 1px。
	## 用几何算而不是写死数字，换弹种（霰弹丸 5×5 / 重炮 9×7）自动跟着变。
	static func pellet_step(def: ModuleDef) -> float:
		var r := 0.0
		for p in def.polygon:
			r = maxf(r, p.length())
		return r * 2.0 + 1.0


## W-10 高抛榴弹炮：**只有榴弹模式**，没有对空/对地切换。
## 仰角不由玩家拧，按瞄准距离取高抛解 θ = 90° − ½·asin(g·d/v0²)：
## 打近处时 θ 接近 90°（几乎垂直抛上去，等得久，但一定能越过墙），
## 打远处时 θ 向 45° 收敛，够到 R_max = v0²/g 就再也没有解。
## d > v0²/g（够不着）或高抛解 θ 出俯仰区间 [elev_min_deg, elev_max_deg]（缺省
## [10, 85]）时，这一炮退化为加农炮式直射：
## 地面平面、没有高度——这就是"鼠标拉太远，榴弹自动退化成对地直射"。
class Howitzer extends Weapon:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		var m := super.param_meta()
		m["gravity"] = {"label": "重力", "unit": "px/s²", "min": 0.0, "max": 3000.0}
		return m

	## 抛射重力：只参与弹体高度积分，不影响 2D 物理
	var gravity := Types.GRAVITY

	func _init(p_def: ModuleDef = null, p_cooldown := 0.8, p_speed := 1000.0) -> void:
		super(p_def, p_cooldown, p_speed)
		# 俯仰区间（2026-12-30 用户定音）：榴弹炮标准 [10, 85]——高抛解 θ 落在
		# 区间内才有效，出界（够不着 / 打太近）退化为直射。
		elev_min_deg = 10.0
		elev_max_deg = 85.0

	## 只有榴弹模式：不响应 X（覆盖基类由仰角上限推导的资格）。
	func aa_allowed() -> bool:
		return false

	## 解高抛仰角（弧度）。h0 = 发射点高于落点地面的高度（2026-12-22 用户定：
	## 原始设计只有不可通行的墙和平地，解算是平地解；现在发射点高度
	## = 车心地表 + 底盘身高（与 combat_service 出膛 altitude 同源）参与
	## 高度模型，高打低的**增程**必须进解——否则瞄准点与实际落点对不上）。
	## 无解（够不着 / 仰角出区间）返回 -1。
	## 纯函数，瞄准预览与真正开火共用同一份解，预览才不会骗人。
	func solve_elevation(dist: float, h0 := 0.0) -> float:
		return Howitzer.solve_lob(bullet_speed, gravity, dist, h0,
			elev_min_deg, elev_max_deg)

	## 高抛解算唯一入口（Howitzer 与 TurretAI.lob 共用）。数学：
	##   R(θ) = (v0·cosθ/g)·(v0·sinθ + sqrt(v0²·sin²θ + 2g·h0))
	## h0 = 0 退化为平地解 R = v0²·sin2θ/g（闭式解，历史行为零回归）。
	## h0 ≠ 0 无简洁闭式解：取高抛分支（θ > θ*，R 单调递减到 90° 的 0）二分求根。
	## 仰角出区间 [min_elevation_deg, max_elevation_deg] 一律无解（→退化直射）。
	static func solve_lob(v0: float, g: float, dist: float, h0 := 0.0,
			min_elevation_deg := 10.0, max_elevation_deg := 90.0) -> float:
		if v0 <= 0.0 or g <= 0.0 or dist <= 0.0:
			return -1.0
		if absf(h0) < 0.001:
			# 平地解：v0²/g 够不着 → -1；θ = 90° − ½·asin(g·d/v0²)
			var ratio: float = g * dist / (v0 * v0)
			if ratio > 1.0:
				return -1.0
			var flat: float = PI * 0.5 - 0.5 * asin(ratio)
			if rad_to_deg(flat) < min_elevation_deg \
					or rad_to_deg(flat) > max_elevation_deg:
				return -1.0
			return flat
		# 高打低（h0 > 0）增程 / 低打高（h0 < 0）减程。
		# v0² + 2g·h0 ≤ 0 = 抛物线够不到落点平面，无解。
		var rise2: float = v0 * v0 + 2.0 * g * h0
		if rise2 <= 0.0:
			return -1.0
		# 最大射程 R_max = (v0/g)·sqrt(v0² + 2g·h0)；最优角 tanθ* = v0/sqrt(·)
		if dist > v0 / g * sqrt(rise2):
			return -1.0
		var lo: float = atan(v0 / sqrt(rise2))
		var hi := PI * 0.5
		# R 在 (θ*, 90°] 单调递减：f(θ) = R(θ) − dist，f(θ*) ≥ 0，f(90°) = −dist < 0
		for i in 40:
			var mid: float = (lo + hi) * 0.5
			if Howitzer._lob_range(v0, g, mid, h0) >= dist:
				lo = mid
			else:
				hi = mid
		var theta: float = (lo + hi) * 0.5
		if rad_to_deg(theta) < min_elevation_deg \
				or rad_to_deg(theta) > max_elevation_deg:
			return -1.0
		return theta

	## 射程函数：以仰角 θ 发射、落点比发射点低 h0 时的水平射程。
	static func _lob_range(v0: float, g: float, theta: float, h0: float) -> float:
		var s: float = sin(theta)
		var c: float = cos(theta)
		return c * (v0 * s + sqrt(v0 * v0 * s * s + 2.0 * g * h0)) * v0 / g

	## 高抛的最大射程：h0 = 0 → v0²/g；h0 ≠ 0 → (v0/g)·sqrt(v0² + 2g·h0)。
	func max_range(h0 := 0.0) -> float:
		if gravity <= 0.0:
			return 0.0
		var rise2: float = bullet_speed * bullet_speed + 2.0 * gravity * h0
		if rise2 <= 0.0:
			return 0.0
		return bullet_speed / gravity * sqrt(rise2)

	## 某个水平距离处的弹道高度。投影线上逐点判"能不能越过墙"用得到。
	func height_at(dist: float, theta: float) -> float:
		var v_h: float = bullet_speed * cos(theta)
		if v_h <= 0.0001:
			return 0.0
		var t: float = dist / v_h
		return bullet_speed * sin(theta) * t - 0.5 * gravity * t * t

	## 朝炮管方向算一炮：能抛就抛（带竖直初速），够不着就退化为直射（地面平面）。
	## **炮管是固定的**：方向永远是模块自身的 +X，鼠标只决定"沿这条线打多远"
	## ——取瞄准点在炮管轴上的投影长度。它不是炮塔，不会朝侧面的点开炮。
	func _shoot(body, _module, muzzle: Vector2, forward: Vector2, bdef: ModuleDef, faction: int) -> bool:
		if body.bus == null:
			return false
		var aim: Vector2 = body.mouse_world
		if not aim.is_finite():
			aim = body.get_global_mouse_position()
		var dist: float = (aim - muzzle).dot(forward)
		if dist < 1.0:
			return false
		# 高差进解算（2026-12-22 用户定）：发射点 = 车心地表 + 底盘身高
		# （与 combat_service 出膛 altitude 同源），落点地面取炮管轴上
		# 投影瞄准点——弹实际沿这条线飞，增程/减程由这条线上的地面决定。
		var nature = body.nature
		var launch_z: float = muzzle_eye_z(body)
		var aim_point: Vector2 = muzzle + forward * dist
		var h0: float = launch_z - TerrainRulesScript.height_at(nature, aim_point)
		var theta: float = solve_elevation(dist, h0)
		if theta < 0.0:
			# 退化直射：沿瞄准直线（发射车中心高 → 瞄准点地表高）平推，
			# 任何爬升越线的地形都会把它拦住。2026-12-31"一门炮一种弹"：
			# bullet_def_direct 退役，用主弹（core:grenade）——轨迹由剖面
			# 参数强制平推（combat_service：轨迹跟瞄准走，不跟弹种走），
			# 榴弹的爆炸战斗部在直射时同样生效。
			body.bus.bullet_requested.emit(muzzle, forward, bullet_speed, bdef,
				faction, body.fire_ignore(_module), 0.0,
				launch_z, TerrainRulesScript.height_at(nature, aim_point), dist,
				bullet_schedule, _module)
			body.add_impulse(-forward * bdef.mass * bullet_speed / maxf(recoil_buffer, 0.001), muzzle, "recoil")
			return true
		var v_h: float = bullet_speed * cos(theta)
		var v_z: float = bullet_speed * sin(theta)
		# 水平速度 = 恒定投影速度；竖直初速只交给弹体自己积分高度。
		# 后坐只用水平动量那一份：竖直那一份被地面/车体承担，不该额外推车。
		# 瞄准剖面参数传 -1：曲射不走直射剖面，高度由抛物线自己积分。
		body.bus.bullet_requested.emit(muzzle, forward, v_h, bdef, faction,
			body.fire_ignore(_module), v_z, -1.0, -1.0, -1.0, bullet_schedule, _module)
		body.add_impulse(-forward * bdef.mass * v_h / maxf(recoil_buffer, 0.001), muzzle, "recoil")
		return true

## 激光：开火期间维持一条伤害性 Nature，停止开火立刻析构。
## 光束本身不阻挡、不改摩擦，只是叠在地面上的一层伤害。
class Laser extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"dps": {"label": "每秒伤害", "min": 0.0, "max": 5000.0},
			"length": {"label": "长度", "min": 0.0, "max": 5000.0},
			"width": {"label": "宽度", "min": 0.0, "max": 200.0},
			"muzzle_offset": {"label": "枪口偏移"},
			"blocked_by_walls": {"label": "墙体阻挡"},
		}

	var dps := 140.0
	var length := 420.0
	var width := 10.0
	var muzzle_offset := Vector2(24.0, 0.0)
	## 开关：墙体能不能挡住激光。开=终点截断到墙的最近边，关=穿过墙
	var blocked_by_walls := true

	## 29.15 接线声明：只有扳机口（激光没有炮口速度可报，不出 muzzle）。
	func input_wiring() -> Array:
		return [{"id": "trigger", "semantic": "fire"}]

	func tick(body, module, _delta: float) -> void:
		# 扳机同样按这块模块自己的写入者读
		var firing: bool = body.controlled and body.get_parent() != null \
			and bool(body.module_axes(module)["fire"])
		if not firing:
			_clear(module)
			return
		# 光束节点在模块私有状态里：def 共享，两台同 def 激光各画各的束，
		# 一台停火不该把另一台的光束 free 掉
		var beam = module.get_state(&"laser_beam", null)
		if beam == null or not is_instance_valid(beam):
			beam = DamageNature.beam(body.get_parent(), dps, Vector2(length, width), body.lifecycle)
			beam.owner_assembly = body
			beam.source_body = body
			beam.source_module = module
			module.set_state(&"laser_beam", beam)
		var xf: Transform2D = body.module_world_xform(module)
		var muzzle: Vector2 = xf * muzzle_offset
		var forward: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
		var far := muzzle + forward * length
		if blocked_by_walls:
			if body.nature != null:
				# 地形关：直射**平飞判据**（direct_fire_reach，D1 2026-12-21
				# 用户定，激光与直射实弹共用）：光束以 z = 射击起点地面高 +
				# 身高恒高平飞——地形高于 z 撞面截断，低于 z 飞过（黑幕阴影
				# 不截直射，阴影后的目标照常命中）。2D 物理射线不认识高度，
				# 会把台地/坡的碰撞体 2D 投影当墙——nature 存在时地形判据
				# 独占（与 Perception 同一原则）。无高度表达的纯物理墙
				# （边界墙）在本路径不挡激光，弹体侧分工归 D2。
				var reach: float = TerrainRulesScript.direct_fire_reach(
					body.nature, muzzle, forward, length,
					TerrainRulesScript.chassis_eye(body.chassis))
				far = muzzle + forward * reach
			else:
				var space: PhysicsDirectSpaceState2D = body.get_world_2d().direct_space_state
				var query := PhysicsRayQueryParameters2D.create(muzzle, far, Types.LAYER_NATURE)
				query.collide_with_areas = false
				var hit: Dictionary = space.intersect_ray(query)
				if not hit.is_empty():
					far = hit["position"]
		beam.set_segment(muzzle, far, width)

	func _clear(module) -> void:
		var beam = module.get_state(&"laser_beam", null) if module != null else null
		if beam != null and is_instance_valid(beam):
			beam.queue_free()
		if module != null:
			module.set_state(&"laser_beam", null)


## UAV 行为脚本：不读任何输入，只按固定策略往油门口输出。
## 它是"杂兵"那一层——没有寻路、没有避障，撞墙就顶着推，这是设定不是缺陷。
## 行为复杂化（巡航 / 追踪 / 环绕）全部写在 output_value 里，
## 装配体那一层只认"哪个口在输出多少"，不需要知道对面是脚本还是人。
##
## 两种模式，一个距离阈值（阶段 9）：
## - 远：**接近**——瞄准点就是目标本身，直冲过去；
## - 近：**环绕**——瞄准点取"以目标为心、半径 orbit_radius 的圆上、轨道前方 lead_deg 那里"。
##   机体反复去追一个绕自己转的点，轨迹自然收敛成圆：半径偏大被拉回来、偏小被推出去，
##   不需要任何 PID，也没有写死的坐标轨迹。
## 目标装配体存在**模块私有状态**里，不放在能力对象上：def 会被多个模块共用，
## 把目标挂在能力上会让两台 UAV 抢同一个目标。
class UavDrive extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"throttle": {"label": "油门", "min": 0.0, "max": 1.0},
			"steer": {"label": "舵量", "min": -1.0, "max": 1.0},
			"oscillate": {"label": "往返"},
			"period": {"label": "往返周期", "unit": "s", "min": 0.05, "max": 20.0},
			"orbit_radius": {"label": "环绕半径", "min": 10.0, "max": 3000.0},
			"orbit_release": {"label": "脱离倍数", "min": 1.0, "max": 5.0},
			"lead_deg": {"label": "环绕前移角", "unit": "°", "min": 0.0, "max": 180.0},
			"orbit_dir": {"label": "环绕方向"},
			"chase_throttle": {"label": "直冲油门", "min": 0.0, "max": 1.0},
			"orbit_throttle": {"label": "绕圈油门", "min": 0.0, "max": 1.0},
			"align_min_deg": {"label": "推进前对齐角", "unit": "°", "min": 0.0, "max": 180.0},
			"deadzone_deg": {"label": "死区", "unit": "°", "min": 0.0, "max": 45.0},
			"full_deg": {"label": "满舵角", "unit": "°", "min": 0.5, "max": 180.0},
			"min_output": {"label": "最小输出", "min": 0.0, "max": 1.0},
		}

	## 固定油门 0..1。太低推不动抓地，太高会一进场就撞墙看不清过程
	var throttle := 0.55
	var port: StringName = &"thrust"
	## 固定舵量：和油门复合就是圆周运动（半径 = 速度 ÷ 角速度，由物理决定，不写死轨迹）
	var steer := 0.0
	var turn_port: StringName = &"turn"
	## 往返：油门变成一条余弦，用来让靶子沿一条轴来回跑。
	## 用余弦而不是方波：方波的"加速半周期 = 减速半周期"会让位置单调漂移，
	## 余弦的推力始终指回起点，轨迹是有界的简谐往复，不会越跑越远。
	## 相位存在模块私有状态里，不放在能力对象上——def 会被多个实例共用。
	var oscillate := false
	var period := 2.0

	## 目标装配体所在的模块状态键。没有/失效 = 没有目标，退回上面的旧行为。
	var target_key: StringName = &"target"
	## 环绕半径：大于它接近、小于它绕圈
	var orbit_radius := 220.0
	## 退出环绕的距离倍数：留回差，免得在阈值上来回切模式
	var orbit_release := 1.25
	## 环绕瞄准点沿轨道前移的角度：越大转得越急（半径越小）
	var lead_deg := 40.0
	## 环绕方向：+1 / −1
	var orbit_dir := 1.0
	## 两档油门：直冲要高、绕圈要低，否则一圈比一圈大
	var chase_throttle := 0.8
	var orbit_throttle := 0.5
	## 航向差超过它先只摆头、不推进：带着侧向速度硬推会被甩出轨道
	var align_min_deg := 50.0
	## 与 Goto / MouseAim 同一套死区与增益，轻车不能用玩家那套小死区
	var deadzone_deg := 2.5
	var full_deg := 16.0
	var min_output := 0.05

	func tick(_body, module, delta: float) -> void:
		if not oscillate:
			return
		var t: float = fposmod(float(module.get_state(&"osc_t", 0.0)) + delta, maxf(period, 0.01))
		module.set_state(&"osc_t", t)

	func output_value(body, module, port_id: StringName) -> float:
		if port_id != port and port_id != turn_port:
			return 0.0
		var target = _target_of(module)
		if target == null:
			# 没目标：退回旧行为（固定/余弦油门 + 固定舵量）
			if port_id == turn_port:
				return steer
			if oscillate:
				var t: float = float(module.get_state(&"osc_t", 0.0))
				return throttle * cos(TAU * t / maxf(period, 0.01))
			return throttle
		var plan := _plan(body, module, target)
		# 顺带把决策结果写进模块状态：HUD 与探针只读这里，不猜行为
		module.set_state(&"uav_mode", plan["mode"])
		module.set_state(&"uav_dist", plan["dist"])
		var aim: Vector2 = plan["aim"]
		if port_id == turn_port:
			return _steer_to(body, aim)
		var origin: Vector2 = body.global_transform * body.center_of_mass
		var dir: Vector2 = aim - origin
		if dir.length() < 1.0:
			return 0.0
		if absf(angle_difference(body.get_control_forward().angle(), dir.angle())) > deg_to_rad(align_min_deg):
			return 0.0
		# 远段全油门追，快进圈（两倍半径以内）就降一档：
		# 不然带着速度一头扎进圈里，得靠环绕段再把它拉回来，看起来很莽
		if float(plan["dist"]) > orbit_radius * 2.0:
			return chase_throttle
		return orbit_throttle

	## 取目标装配体：状态里存的是刚体引用，可能已经被析构，必须每帧验活。
	func _target_of(module):
		var t = module.get_state(target_key, null)
		if t == null or not is_instance_valid(t) or t.modules.is_empty():
			return null
		return t

	## 这一帧的决策：模式 / 距离 / 瞄准点。纯计算，不写任何状态。
	func _plan(body, module, target) -> Dictionary:
		var origin: Vector2 = body.global_transform * body.center_of_mass
		var tpos: Vector2 = target.global_transform * target.center_of_mass
		var to_target := tpos - origin
		var dist := to_target.length()
		var was_orbit: bool = str(module.get_state(&"uav_mode", &"chase")) == "orbit"
		var threshold: float = orbit_radius * (orbit_release if was_orbit else 1.0)
		if dist > threshold:
			return {"mode": &"chase", "dist": dist, "aim": tpos}
		# 环绕：**目标指向机体**的方向再朝轨道前方偏 lead_deg，得到圆上的前瞻点。
		# 半径取 orbit_radius（不是当前距离）：偏在里面就被推出去、偏在外面就被拉回来。
		# 方向必须取"目标→机体"，取反会变成"穿过目标到对面"，机体会一头撞进去。
		var outward := -to_target / maxf(dist, 0.001)
		var ahead := outward.rotated(deg_to_rad(lead_deg * orbit_dir))
		return {"mode": &"orbit", "dist": dist, "aim": tpos + ahead * orbit_radius}

	## 误差 → 舵量。与 MouseAim / Goto 共用基类 `steer_value`（同一条实现）。
	func _steer_to(body, aim: Vector2) -> float:
		var to_aim: Vector2 = aim - (body.global_transform * body.center_of_mass)
		if to_aim.length() < 1.0:
			return 0.0
		var err := angle_difference(body.get_control_forward().angle(), to_aim.angle())
		return steer_value(err, body, deadzone_deg, full_deg, min_output, 0.0)


## 鼠标瞄准转向：拿"质心 → 鼠标"的方向与车头朝向的夹角当误差，输出到 steer。
## 它不是"指哪打哪"：转向仍受整车角速度上限约束，这里只是把误差换算成舵量，
## 误差大时满舵、接近对齐时按比例收小，并带死区防止在目标附近来回抖。
## 两个输出口一正一反（cw 正、ccw 负），与手动摇杆的接线方式保持一致。
class MouseAim extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"deadzone_deg": {"label": "死区", "unit": "°", "min": 0.0, "max": 45.0},
			"full_deg": {"label": "满舵角", "unit": "°", "min": 0.5, "max": 180.0},
			"min_output": {"label": "最小输出", "min": 0.0, "max": 1.0},
			"damping": {"label": "阻尼", "min": 0.0, "max": 5.0},
		}

	## 死区：误差小于它就不给输出
	var deadzone_deg := 1.5
	## 满舵角：误差大于它就给 1.0
	var full_deg := 12.0
	## 刚好越过死区时的最小输出（0..1）。死区边缘直接跳到满舵会让轻车一冲一冲；
	## 留一个小值，接近目标时只给一点点修正，配合物理阻尼自然收住。
	var min_output := 0.15
	## D 项增益（角速度阻尼）。转向是"指向控制"，误差变化率就等于 -ω，
	## 所以直接用 ω 做阻尼前馈，不必再对误差做差分。
	## 0 = 纯 P（旧行为）；无阻尼底盘（悬浮）必须 > 0，否则永远在目标两侧谐振。
	## 不做 I 项：指向控制没有稳态误差需求，积分只会带来饱和与滞后。
	var damping := 0.0
	var pos_port: StringName = &"cw"
	var neg_port: StringName = &"ccw"
	## 瞄准点输入口：默认来源是 player.mouse_world，也可以被雷达的锁定点接管
	var aim_port: StringName = &"aim"
	## 无鼠标环境（headless 探针 / AI 瞄准）可注入目标点；Inf 表示用真实鼠标
	var aim_override := Vector2.INF

	## 29.15 接线声明：aim 进（默认鼠标），cw / ccw 出（一正一反合一根转向轴）。
	func input_wiring() -> Array:
		return [{"id": "aim", "semantic": "aim_point", "shape": "point"}]

	func output_wiring() -> Array:
		return [
			{"id": "cw", "semantic": "steer", "shape": "level"},
			{"id": "ccw", "semantic": "steer", "shape": "level"},
		]

	func output_value(body, module, port_id: StringName) -> float:
		if port_id != pos_port and port_id != neg_port:
			return 0.0
		var origin: Vector2 = body.global_transform * body.center_of_mass
		# 先走信号链。信号链没给出点就**什么都不做**：
		# 真实鼠标不是兜底——鼠标只属于玩家自己那棵树，由 aim 口的默认来源
		# （player.mouse_world）提供。在这里再兜一次，等于让游离件、敌方件
		# 都能凭"端口语义"白拿玩家的鼠标，链路断了也照转。
		var aim: Vector2 = body.point_value(module, aim_port)
		if not aim.is_finite():
			aim = aim_override
		if not aim.is_finite():
			return 0.0
		var to_aim := aim - origin
		if to_aim.length() < 1.0:
			return 0.0
		var err := angle_difference(body.get_control_forward().angle(), to_aim.angle())
		var s: float = steer_value(err, body, deadzone_deg, full_deg, min_output, damping)
		# D 项已在共用实现里；两个输出口一正一反，只取自己那一侧
		return maxf(s, 0.0) if port_id == pos_port else minf(s, 0.0)


## 指挥点：右键点地时把世界坐标锁存成一条"去哪儿"的指令。
## 它是**指令**不是瞄准：不点就不动，点了才换目标；点位存在模块实例上，
## 重烘焙、断链重连都不会丢。输出语义复用 aim_point，过无线槽与 Goto 都不用新语义。
class CommandPoint extends ModuleAbility:
	var point_port: StringName = &"cmd"
	var state_key: StringName = &"cmd_point"

	func output_point(_body, module, port_id: StringName) -> Vector2:
		if port_id != point_port:
			return Vector2.INF
		var v = module.get_state(state_key, null)
		if v is Vector2 and v.is_finite():
			return v
		return Vector2.INF

	func on_command_click(_body, module, world_point: Vector2) -> bool:
		if not world_point.is_finite():
			return false
		module.set_state(state_key, world_point)
		return true


## 到达导航：把"目标点"变成转向 + 油门。它不寻路、不避障——
## 只做两件事：朝目标转、大致对准就推油门；进入停止半径立刻收油，靠抓地摩擦刹停。
## 油门用 bang-bang 而不是连续小值：高抓地的车低于约 0.4 的油根本推不动，
## 连续输出会让它"看起来在努力、其实原地不动"。
class Goto extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"stop_radius": {"label": "停止半径", "min": 1.0, "max": 2000.0},
			"stop_speed": {"label": "停止速度", "min": 0.0, "max": 1000.0},
			"align_min_deg": {"label": "推进前对齐角", "unit": "°", "min": 0.0, "max": 180.0},
			"cruise_throttle": {"label": "巡航油门", "min": 0.0, "max": 1.0},
			"approach_distance": {"label": "减速区", "min": 0.0, "max": 3000.0},
			"approach_gain": {"label": "期望速度斜率", "min": 0.0, "max": 20.0},
			"cruise_speed": {"label": "巡航速度", "min": 1.0, "max": 2000.0},
			"speed_gain": {"label": "刹车增益", "min": 0.0, "max": 30.0},
			"deadzone_deg": {"label": "死区", "unit": "°", "min": 0.0, "max": 45.0},
			"full_deg": {"label": "满舵角", "unit": "°", "min": 0.5, "max": 180.0},
			"min_output": {"label": "最小输出", "min": 0.0, "max": 1.0},
			"damping": {"label": "阻尼", "min": 0.0, "max": 5.0},
			"rearm_radius": {"label": "重装半径", "min": 0.0, "max": 200.0},
		}

	var target_port: StringName = &"target"
	var pos_port: StringName = &"cw"
	var neg_port: StringName = &"ccw"
	var thrust_port: StringName = &"thrust"
	## 进入这个距离、并且速度也压下来了，就算"到了"（见 `_arrived`）
	var stop_radius := 40.0
	## 到点时允许残余的速度（px/s）：高速穿过停止圈不算到，会继续滑到能刹住为止
	var stop_speed := 70.0
	## 航向误差超过它只转向不推进：先摆正车头，再加速
	var align_min_deg := 35.0
	## 巡航油门。低于抓地力对应阈值时车推不动，别往下调
	var cruise_throttle := 0.42
	## 终端减速区（像素）：进入这个距离开始把"剩余距离"折算成期望速度，
	## 超速就反推刹车。区外是全油门巡航——巡航段做速度闭环会让油门高频抖动。
	var approach_distance := 220.0
	## 期望速度斜率（1/s）：期望速度 = 剩余距离 × 本系数，上限 cruise_speed
	var approach_gain := 1.6
	## 巡航速度（px/s）：把期望速度折算成油门的分母
	var cruise_speed := 260.0
	## 刹车增益：超速时反推油门 = clamp(超速 / cruise_speed × 本增益, 0, 1)
	var speed_gain := 4.0
	## 与 MouseAim 同一套死区/增益：轻车用小死区会持续震荡
	var deadzone_deg := 2.5
	var full_deg := 16.0
	var min_output := 0.05
	## D 项（角速度阻尼）。转向是指向控制，误差变化率就等于 -ω，直接用 ω 做阻尼项。
	## 无抓地的载体（悬浮平台）没有摩擦帮它刹车，纯 P 会在目标角两侧反复甩过头；
	## 0 = 纯 P（旧行为，有抓地的车靠库仑摩擦收敛）。
	var damping := 0.0
	## 到点锁存：**指令是一次性的**。到达后目标点没换新的就完全不出力——
	## 否则残余速度会把车带出停止圈，控制器又把它追回来，在目标附近来回跑。
	var _arrived := false
	var _arrive_point := Vector2.INF
	## 锁存解除半径：目标点挪开这么远才算"一条新指令"
	var rearm_radius := 8.0

	func output_value(body, module, port_id: StringName) -> float:
		var target: Vector2 = body.point_value(module, target_port)
		if not target.is_finite():
			_arrived = false
			return 0.0
		# 已经到过这一处、目标点也没换：彻底静止（不再追、不再抖）
		if _arrived and target.distance_to(_arrive_point) < rearm_radius:
			return 0.0
		_arrived = false
		var origin: Vector2 = body.global_transform * body.center_of_mass
		var to_target := target - origin
		var dist := to_target.length()
		# 径向速度（正 = 还在接近）。刹车只看接近速度：横向漂移不该触发反推。
		var radial: float = body.linear_velocity.dot(to_target / maxf(dist, 0.001))
		# 到点判定看**全速**：横向还在高速滑过停止圈不算"到了"。
		if dist <= stop_radius and body.linear_velocity.length() <= stop_speed:
			_arrived = true
			_arrive_point = target
			return 0.0
		var err := angle_difference(body.get_control_forward().angle(), to_target.angle())
		if port_id == thrust_port:
			return _throttle_for(dist, radial, err)
		if port_id != pos_port and port_id != neg_port:
			return 0.0
		var s: float = steer_value(err, body, deadzone_deg, full_deg, min_output, damping)
		return maxf(s, 0.0) if port_id == pos_port else minf(s, 0.0)

	## 油门：远处全推，进减速区把"剩余距离"折算成期望速度。
	## 落后于期望速度就**全推**——库仑摩擦下低于某个油门根本推不动，
	## 给连续小值只会让车"看起来在努力、其实不动"。
	## 超前才反推刹车，力度按超速比例；没有反推喷口的载具收不到负油门，
	## 自然退化成"提前收油 + 滑停"，不会因此变差。
	func _throttle_for(dist: float, radial: float, err: float) -> float:
		if absf(err) > deg_to_rad(align_min_deg):
			return 0.0
		if dist > stop_radius + approach_distance:
			return cruise_throttle
		var want := clampf((dist - stop_radius) * approach_gain, 0.0, cruise_speed)
		if radial <= want:
			return cruise_throttle
		return -clampf((radial - want) / maxf(cruise_speed, 1.0) * speed_gain, 0.0, 1.0) * cruise_throttle


## 雷达：把"瞄准点"变成"锁定目标点"。
## 未锁定 = 透传瞄准点（跟随鼠标）；锁定 = 输出目标当前质心（每帧重算，目标会动）；
## 瞄准点也不可用（无鼠标、无人接管）时 = 输出"质心 + 车头 × 150"，同样每帧重算。
## 它自己不动、不转，只改"往哪儿看"，所以不会和物理层抢角速度。
class Radar extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"active_signal": {"label": "暴露强度", "min": 0.0},
			"jam_resist": {"label": "抗干扰", "min": 0.0, "max": 1.0},
			"fallback_ahead": {"label": "前向假目标", "min": 10.0, "max": 1000.0},
			"lead": {"label": "提前量"},
			"projectile_speed": {"label": "默认弹速", "min": 0.0, "max": 4000.0},
			"lead_accel": {"label": "二阶外推"},
			"max_lead_accel": {"label": "加速度上限", "min": 0.0, "max": 20000.0},
			"lead_iterations": {"label": "迭代次数", "min": 1, "max": 8, "step": 1},
			"auto_scan": {"label": "自动扫描"},
			"scan_radius": {"label": "扫描半径", "min": 0.0, "max": 5000.0},
			"scan_interval": {"label": "扫描间隔", "unit": "s", "min": 0.02, "max": 10.0},
			"noise_window": {"label": "枪声窗口", "unit": "s", "min": 0.0, "max": 30.0},
		}

	## 向外发射的主动信号强度（> 0 = 雷达开机即暴露；被动侦听路径的信号源）。
	var active_signal := 0.0
	## 接收端抗干扰 0–1：雷达自己的火控回波吃这一项，与 Wireless.jam_resist 合并取大。
	var jam_resist := 0.0
	var aim_port: StringName = &"aim"
	var target_port: StringName = &"target"
	## "锁定即开火"的输出口：锁着给 1、解锁给 0。武器 trigger 接上它就是自动炮台
	var fire_port: StringName = &"locked"
	## 输入不可用时给一个"正前方"的假目标，避免瞄准模块彻底没舵
	var fallback_ahead := 150.0
	## 火控提前量：锁定点不是"目标现在在哪"，而是"子弹飞到时会到哪"。
	## 它只是点输出的一层修正，不碰武器也不碰物理：换雷达模块就等于换火控水平。
	var lead := false
	## 用哪条弹速算提前量。没接线时用这个默认值；接上武器后一律用武器上报的初速。
	var projectile_speed := 950.0
	## 弹速输入口：从弹丸类武器的 muzzle 输出取值，换枪火控自动跟着变
	var muzzle_port: StringName = &"muzzle"
	## 实际参与解算的弹速
	func _speed(body, module) -> float:
		var v: Vector2 = body.point_value(module, muzzle_port)
		if v.is_finite() and v.x > 1.0:
			return v.x
		return projectile_speed

	## 二阶外推：只看瞬时速度的话，目标一加减速，预测点就会偏 ½·a·t²。
	## 这里自己记住上一帧的速度求加速度，不依赖外部注入，也不改任何别的模块。
	var lead_accel := true
	## 加速度上限：碰撞瞬间速度会跳变，不夹一下预测点会被甩出去
	var max_lead_accel := 1500.0
	## 迭代次数：加了提前量之后距离会变，距离又决定飞行时间，迭代两次足够收敛
	var lead_iterations := 2

	## 29.15 接线声明：aim（默认鼠标）/ muzzle（默认无）进，target / locked 出
	## ——与 core:r1_radar 的手写 wiring 逐字段一致（数据同源的源头搬进能力类）。
	func input_wiring() -> Array:
		return [
			{"id": "aim", "semantic": "aim_point", "shape": "point"},
			{"id": "muzzle", "semantic": "muzzle_speed", "shape": "point",
				"default": "none"},
		]

	func output_wiring() -> Array:
		return [
			{"id": "target", "semantic": "aim_point", "shape": "point"},
			{"id": "locked", "semantic": "fire", "shape": "level"},
		]

	## 锁定与运动学快照都在**模块私有状态**里：def 共享，两台同 def 雷达
	## 各锁各的，互不抢目标（与 UavDrive 同一条约定）。

	## 当前锁定的模块（没有就 null）。
	func locked_of(module):
		return module.get_state(&"radar_lock", null) if module != null else null

	func _set_lock(module, m) -> void:
		module.set_state(&"radar_lock", m)

	## 每帧只采样一次（同一个雷达一帧内可能被求值多次）
	func _accel_of(asm, mod) -> Vector2:
		var k = mod.get_state(&"radar_kin", null)
		if not (k is Dictionary):
			k = {"v": Vector2.INF, "a": Vector2.ZERO, "f": -1, "m": null}
		var f := Engine.get_physics_frames()
		if k["m"] == mod and f == int(k["f"]):
			return k["a"]
		var dt := 0.0
		if k["m"] == mod and (k["v"] as Vector2).is_finite() and int(k["f"]) >= 0:
			dt = float(f - int(k["f"])) / float(Engine.physics_ticks_per_second)
		var accel := Vector2.ZERO
		if dt > 0.0:
			accel = ((asm.linear_velocity - (k["v"] as Vector2)) / dt).limit_length(max_lead_accel)
		k["v"] = asm.linear_velocity
		k["a"] = accel
		k["f"] = f
		k["m"] = mod
		mod.set_state(&"radar_kin", k)
		return accel

	## 自动扫描（哨戒雷达）：不靠点击，按间隔在半径内找最近的敌方模块。
	## 只扫敌方、只扫受控装配体，并要求视线通畅；目标刚开过火时忽略视线（枪声暴露）。
	var auto_scan := false
	var scan_radius := 480.0
	var scan_interval := 0.35
	var noise_window := 2.0

	func tick(body, module, delta: float) -> void:
		if not auto_scan:
			return
		var left: float = maxf(float(module.get_state(&"radar_scan_cd", 0.0)) - delta, 0.0)
		module.set_state(&"radar_scan_cd", left)
		if left > 0.0:
			return
		module.set_state(&"radar_scan_cd", scan_interval)
		_set_lock(module, Radar.scan_for(body, module, scan_radius, noise_window))

	## 扫描本体：按形状查询找候选，再用射线看墙。
	## 抽成静态函数，是为了让"集成在炮台里"的探测复用同一套判定，
	## 而不是给炮台再写一份视野逻辑。
	## 敌我判定交给装配体那条唯一规则（`is_hostile_to`）：只看对方逻辑链路的根有没有
	## 敌对 IFF 的核心——不含敌对核心的（中立、无核无人机、残骸）一律不打。
	## half_angle_deg = 180 表示全向；小于 180 时只认朝向内的目标（扇形）。
	static func scan_for(body, module, radius: float, noise_window: float, half_angle_deg: float = 180.0):
		var mine: int = AssemblyBody.iff_of(module)
		var origin: Vector2 = body.global_transform * body.center_of_mass
		var forward: Vector2 = body.get_control_forward()
		var cone := deg_to_rad(half_angle_deg)
		var space: PhysicsDirectSpaceState2D = body.get_world_2d().direct_space_state
		var circle := CircleShape2D.new()
		circle.radius = radius
		var q := PhysicsShapeQueryParameters2D.new()
		q.shape = circle
		q.transform = Transform2D(0.0, origin)
		q.collision_mask = Types.LAYER_ARTIFACT
		q.collide_with_bodies = true
		var best = null
		var best_d := INF
		for h in space.intersect_shape(q, 32):
			var asm = h.get("collider")
			if not is_instance_valid(asm) or asm == body or asm.is_ballistic:
				continue
			# 无核残骸、散件、护盾不参与探测：锁上它们只会让炮台对着一块铁发呆
			if not asm.controlled:
				continue
			if not asm.is_hostile_to(mine):
				continue
			# EW 统一判定（第 5 条）：误差圆盖住半张地图的候选整车跳过——
			# 干扰下的雷达看不见远处静默目标；强信号源（干扰机）侦听路径
			# E_eff 大、r 小，天然仍可见（home-on-jam 推论，无特例分支）。
			if body.has_method("echo_at") and bool(body.echo_at(
					asm, origin, ModuleAbility.param_value(module.def, "jam_resist")).get("lost", false)):
				continue
			for m in asm.modules:
				if not m.is_active():
					continue
				var p: Vector2 = asm.module_world_position(m)
				var d := origin.distance_to(p)
				if d >= best_d or d > radius:
					continue
				var loud: bool = asm.is_loud(noise_window)
				# 枪声全向：开过火的目标不受扇形限制；没开火才要求落在视野角内
				if not loud and cone < deg_to_rad(179.0):
					var to := p - origin
					if absf(angle_difference(forward.angle(), to.angle())) > cone:
						continue
				if not loud:
					# 视线：从观察者"驾驶舱"到目标车顶（各自身高），判据只有一个
					# （Visibility.los_ok，与玩家黑幕同源，不含任何近距豁免）。
					# 高底盘目标车顶高出遮挡面的部分自然暴露（车顶被看见 = 位置被看见）。
					# loud（开过火的目标）仍全向豁免：枪声暴露与视线无关。
					if body.nature != null and not VisibilityScript.los_ok(
							body.nature, origin, p,
							TerrainRulesScript.chassis_eye(body.chassis),
							TerrainRulesScript.chassis_eye(asm.chassis)):
						continue
				best = m
				best_d = d
		return best

	func is_locked(module) -> bool:
		var m = locked_of(module)
		return is_instance_valid(m) and m.state != Types.State.DESTROYED

	## ---- EW 火控噪声（补充设计第 4/5/6/7 条，L3-2 接线）----

	## 对锁定目标的回波读数（每帧每目标只算一次，与 _accel_of 同一约定）。
	## 算法单一来源在 AssemblyBody.echo_at（照射+侦听 → E_eff → 误差圆）。
	func _echo_of(body, module, asm) -> Dictionary:
		var k = module.get_state(&"radar_echo", null)
		var f := Engine.get_physics_frames()
		if k is Dictionary and k.get("m", null) == asm and int(k.get("f", -1)) == f:
			return k
		var origin: Vector2 = body.global_transform * body.center_of_mass
		var e: Dictionary = body.echo_at(asm, origin,
				ModuleAbility.param_value(module.def, "jam_resist"))
		e["m"] = asm
		e["f"] = f
		module.set_state(&"radar_echo", e)
		return e

	## 第三种解锁条件（第 5 条定稿）：误差圆面积盖住半张地图 → 目标视同不存在。
	## 锁定框/火控数据/哨戒探测统一走这一判定；与既有「超距/视线遮挡」并列。
	func _echo_lost(body, module, lock) -> bool:
		if not is_instance_valid(lock) or not body.has_method("echo_at"):
			return false
		return bool(_echo_of(body, module, lock.assembly).get("lost", false))

	## 只表达开火许可，不碰武器冷却：打多快仍由枪自己决定。
	## 目标失核（失控）就跟输出点一样当作解锁；噪声过大失锁（第 5 条）同口径。
	func output_value(body, module, port_id: StringName) -> float:
		if port_id != fire_port:
			return 0.0
		var lock = locked_of(module)
		if lock != null and (not _valid(body, lock) or _echo_lost(body, module, lock)):
			_set_lock(module, null)
			lock = null
		return 1.0 if lock != null else 0.0

	func output_point(body, module, port_id: StringName) -> Vector2:
		if port_id != target_port:
			return Vector2.INF
		# 目标失效自动解锁：被打没、被拆下车、所在装配体失控、
		# 或回波误差圆盖住半张地图（第 5 条第三种解锁条件）。
		var lock = locked_of(module)
		if lock != null and (not _valid(body, lock) or _echo_lost(body, module, lock)):
			_set_lock(module, null)
			lock = null
		if lock != null:
			var asm = lock.assembly
			var p: Vector2 = asm.module_world_position(lock)
			if lead:
				p = _lead_point(body, module, asm, p)
			# 火控数据叠确定性噪声（冻结版裁决①）：误差圆内伪随机圆盘偏移，
			# 同 (种子, 帧, 目标) 恒同值。home-on-jam 无特例——干扰源强信号
			# → E_eff 大 → r 小，锁它天然更准（第 7 条推导链）。
			if body.has_method("echo_at"):
				var e := _echo_of(body, module, asm)
				p += SignalFieldScript.noise_offset(module.get_instance_id(),
					Engine.get_physics_frames(), lock.get_instance_id(),
					float(e.get("r", 0.0)))
			return p
		var aim: Vector2 = body.point_value(module, aim_port)
		if aim.is_finite():
			return aim
		return body.global_transform * body.center_of_mass + body.get_control_forward() * fallback_ahead

	## 火控解算：目标点 + 目标速度 × 飞行时间。飞行时间 = 距离 ÷ 弹速。
	## 速度按目标自身角速度转一下：对圆周运动的目标，"等速直线"会系统性偏后，
	## 转了 ω·t 之后切向方向就对了（直线目标 ω=0，退化回普通提前量）。
	## 注意子弹不继承母车速度（出膛就是固定 950），所以射手自己在动不需要补偿。
	func _lead_point(body, module, asm, base: Vector2) -> Vector2:
		var muzzle: Vector2 = body.global_transform * body.center_of_mass
		var speed: float = _speed(body, module)
		var v: Vector2 = asm.linear_velocity
		var w: float = asm.angular_velocity
		var a: Vector2 = _accel_of(asm, module) if lead_accel else Vector2.ZERO
		var p := base
		for i in lead_iterations:
			var t: float = p.distance_to(muzzle) / maxf(speed, 1.0)
			# 一阶项管匀速，二阶项管加减速：目标正在被加速甩开时，这里把它补回来
			p = base + v.rotated(w * t) * t + a * (0.5 * t * t)
		return p

	func _valid(body, m) -> bool:
		if not is_instance_valid(m):
			return false
		if m.state == Types.State.DESTROYED:
			return false
		var asm = m.assembly
		if not is_instance_valid(asm) or asm == body:
			return false
		return asm.controlled

	## 点敌人锁定、点空白（或点到自己）解锁。返回 true 表示这次点击归雷达处理。
	## 噪声过大（误差圆盖住半张地图）的目标点不上锁（第 5 条统一判定）。
	func on_click(body, module, hit) -> bool:
		if hit != null and is_instance_valid(hit):
			var asm = hit.assembly
			if is_instance_valid(asm) and asm != body \
					and not _echo_lost(body, module, hit):
				# 雷达射程 = 视野半径 × 2（2026-12-31 用户定案）：超出射程不锁，
				# 免得"锁上又立刻被射程判据解锁"来回抽搐。没有喂环的场合
				# （headless 测试）不设限，行为与旧版一致。
				var ring = _vision_ring_of(body)
				var origin: Vector2 = body.global_transform * body.center_of_mass
				if ring != null and ring.usable(origin):
					var tp: Vector2 = asm.module_world_position(hit)
					if origin.distance_to(tp) > ring.radius * 2.0:
						_set_lock(module, null)
						return true
				_set_lock(module, hit)
				return true
		_set_lock(module, null)
		return true

	## 视野环初值缓存（view 回灌；headless/无 view 时 null → 不设限）
	static func _vision_ring_of(body):
		if body == null or body.sim == null or not is_instance_valid(body.sim):
			return null
		return body.sim.get("vision_ring")


## 位姿上报（W3）：核心把自己的位置与朝向暴露成两个 point 口。
## 两档设计：端口永远在，只有 `unlocked` 决定值是否有效——
## 锁定（初级核心）时两个口都返回 INF，升级不改变端口表，覆盖表与面板都不用重建。
## pos = 装配体质心的世界坐标；fwd = 朝向**单位向量**（消费端 atan2(fwd.y, fwd.x) 取角度）。
## fwd 借 point 形态传输是刻意的：level 通道会被钳到 [-1,1]，单位向量与坐标一样装得下。
class PoseReport extends ModuleAbility:
	var unlocked := false
	var pos_port: StringName = &"pos"
	var fwd_port: StringName = &"fwd"

	func output_point(body, _module, port_id: StringName) -> Vector2:
		if not unlocked or body == null:
			return Vector2.INF
		if port_id == pos_port:
			return body.global_transform * body.center_of_mass
		if port_id == fwd_port:
			return body.get_control_forward()
		return Vector2.INF


## 导弹（挂载态）：只是一块挂在车上的弹药，自己不推进、不制导。
## 它只记着"发射后会变成什么弹"，以及发射瞬间被写进来的锁定目标。
## 真正的飞行体由主循环在解除挂载时生成，这块模块随即被析构——
## 所以挂载态完全不参与弹道判据，不会把整车变成弹道体。
class Missile extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"launch_speed": {"label": "出膛初速", "min": 0.0, "max": 2000.0},
			"ignition_delay": {"label": "点火延迟", "unit": "s", "min": 0.0, "max": 10.0},
			"accel": {"label": "加速度", "min": 0.0, "max": 10000.0},
			"max_speed": {"label": "最大速度", "min": 0.0, "max": 3000.0},
			"turn_rate": {"label": "转向速率", "unit": "rad/s", "min": 0.0, "max": 30.0},
			"bullet_schedule": {"label": "引信装定"},
		}

	## 发射后生成的弹体定义
	var launched_def: ModuleDef
	## 出膛装药初速（2026-12-31 用户实测踩坑）：必须 ≥ ImpactRules.MIN_SPEED。
	## 无害析构看物理能力——0 速出生的弹体第一帧就被当无害弹销毁（"按 G 直接
	## 消失"）；弹射装药给一脚越过零伤线，随后 accel 接管加速，不会再掉回去。
	## 2026-12-31 用户定案加大（原 120）：抛射段本身是弹道的一部分，
	## 初速大才像"发射出去"，也为点火延迟的惯性段攒射程。
	var launch_speed := 400.0
	## 发动机点火延迟（2026-12-31 用户定案）：抛射段纯惯性——不加速不转向，
	## 靠出膛装药直飞；倒计时走弹体模块私有状态（homing_ignition），
	## 两发同弹种各点各的火。0 = 立即点火（旧行为）。
	var ignition_delay := 0.8
	## 弹体从 0 速起步、恒定加速
	var accel := 1600.0
	var max_speed := 900.0
	## 转向速率（rad/s）。给太快会绕着目标打转

	## 29.15 接线声明：lock 口（默认无来源）——不接线就打直飞弹，接了雷达
	## 出膛就拐向锁定目标。挂载态的锁定目标走 `lock_target(&"lock")` 读取。
	func input_wiring() -> Array:
		return [{"id": "lock", "semantic": "aim_point", "shape": "point",
			"default": "none"}]
	var turn_rate := 6.0
	## 引信装定（§29.4）：离体时复制进弹体——追踪（bullet_homing）与解保
	## （bullet_detonate）都可装定，缺省全部立即。
	var bullet_schedule := {}


## 导弹（飞行态）：弹道体上的制导。
## 它就是一颗特殊子弹——从 0 速开始一直加速，每帧把速度方向往目标拧，
## 伤害完全走 ImpactRules，和普通子弹没有任何区别。
## 目标与发射参数都在**模块私有状态**里（发射瞬间写入）：def 共享，
## 两发同 def 导弹各追各的，不共享实例绑定。
## §29.3（2026-12-31 阶段 5）：白名单键 &"bullet_homing"——飞行态弹体靠它
## 登记（base 类返回空会被弹体白名单闸挡掉，导弹就再也不会追了）；
## 装定 delay 到点前完全惯性直飞（武装闸在 tick 循环，阶段 4 已落）。
class Homing extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"accel": {"label": "加速度", "min": 0.0, "max": 10000.0},
			"max_speed": {"label": "最大速度", "min": 0.0, "max": 3000.0},
			"turn_rate": {"label": "转向速率", "unit": "rad/s", "min": 0.0, "max": 30.0},
		}

	var accel := 1600.0
	var max_speed := 900.0
	## 转向率（rad/s）：决定转弯半径 = 速度 / 转向率。2027-01-01 用户实测
	## "转向力太大"定案下调——6.0 在 700 速下转弯半径才 ~117px，弹一出手就
	## 拧成麻花根本不像炮弹；3.0（砍半）给出 ~230px 的从容弧线，
	## 近距（半径内）仍能拐到位，远目标才见明显拐弯。
	var turn_rate := 3.0

	func bullet_key() -> StringName:
		return &"bullet_homing"

	func tick(body, module, delta: float) -> void:
		if body == null:
			return
		var v: Vector2 = body.linear_velocity
		var speed := v.length()
		var dir: Vector2 = v.normalized() if speed > 1.0 else body.get_control_forward()
		# 抛射段（2026-12-31 用户定案"延迟发动机点火"）：倒计时没走完之前
		# 完全惯性——不加速不转向，弹头靠出膛装药的初速直飞。倒计时写在
		# 弹体模块私有状态（发射瞬间由载体 Missile.ignition_delay 写入），
		# 两发同弹种各点各的火；状态缺省 0 = 立即点火（旧行为不变）。
		var ignite: float = float(module.get_state(&"homing_ignition", 0.0))
		if ignite > 0.0:
			module.set_state(&"homing_ignition", ignite - delta)
			body.rotation = dir.angle()
			return
		var tp := target_point(module)
		if tp.is_finite():
			var want: Vector2 = (tp - body.global_position).normalized()
			var max_turn := float(module.get_state(&"homing_turn", turn_rate)) * delta
			dir = dir.rotated(clampf(angle_difference(dir.angle(), want.angle()), -max_turn, max_turn))
			# 高度剖面跟锁定目标走（2026-12-31 导弹炮实测踩坑）：直射剖面是
			# "斜率×速度"对时间积分，拐弯路径长度 ≠ 出膛时的直线距离——朝上
			# 打再拐回来，剖面按老斜率提前触地自毁。每帧重定基：起点 = 当前
			# 高度、终点 = 目标地表、距离 = 当前距离，高度始终向目标收敛，
			# 到达时恰好落地命中。与解除对接/导弹炮同一套语义。
			if body.nature != null and body.aim_z0 >= 0.0:
				body.aim_z0 = body.altitude
				body.aim_z1 = TerrainRulesScript.height_at(body.nature, tp)
				body.aim_dist = maxf(body.global_position.distance_to(tp), 60.0)
		# 近距限速（2027-01-01 用户实测"很难命中" + 探针轨迹诊断）：极速 900 ×
		# 转向 3.0 = 转弯半径 300px，目标贴在半径内时弹永远绕着目标兜圈
		# 追不上，最后贴地磨死。收敛条件是"转弯半径 < 目标距离"：距离近时
		# 把目标速度压到 0.7·转向率·距离（半径 = 距离/0.7）——弹越近飞得越慢、
		# 拐得越急，末端是低速俯冲；远离时放开回极速。下限 200 保方向可用
		# （dir 来自速度向量，速度太低会失去指向）。
		var sp_cap: float = float(module.get_state(&"homing_vmax", max_speed))
		if tp.is_finite():
			var dist_t: float = body.global_position.distance_to(tp)
			sp_cap = minf(sp_cap, maxf(200.0,
				0.7 * float(module.get_state(&"homing_turn", turn_rate)) * dist_t))
		var acc: float = float(module.get_state(&"homing_accel", accel))
		if speed < sp_cap:
			speed = minf(speed + acc * delta, sp_cap)
		elif speed > sp_cap:
			speed = maxf(sp_cap, speed - acc * delta)
		body.linear_velocity = dir * speed
		# 弹体朝向跟着速度走，纯外观：单模块刚体没有内部力矩，不影响飞行
		body.rotation = dir.angle()

	## 目标点：目标被打没、所在装配体失控或已被释放时返回 INF（导弹改直飞）
	func target_point(module) -> Vector2:
		var tm = module.get_state(&"homing_target", null) if module != null else null
		if not is_instance_valid(tm):
			return Vector2.INF
		var asm = tm.assembly
		if not is_instance_valid(asm) or not asm.controlled:
			return Vector2.INF
		return asm.module_world_position(tm)


## 火箭（§29.3，2026-12-31 阶段 5）：发射后加速的弹体能力（②类，Boost 的弹体版）。
## 与 Homing 的差别只在"不转向"：沿当前速度方向持续加速到上限，到点前完全惯性
## （装定 delay 由武装闸管）。字段的语义与 Homing 一致，参数却各归各——
## 火箭只有动力段，没有制导段。
class BulletRocket extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"accel": {"label": "加速度", "min": 0.0, "max": 10000.0},
			"max_speed": {"label": "最大速度", "min": 0.0, "max": 3000.0},
		}

	var accel := 1600.0
	var max_speed := 900.0

	func bullet_key() -> StringName:
		return &"bullet_rocket"

	func tick(body, module, delta: float) -> void:
		if body == null:
			return
		var v: Vector2 = body.linear_velocity
		var speed: float = maxf(v.length(), 0.0)
		# 从 0 速起步的火箭没有方向可加速：沿机身朝向起步（发射瞬间炮管指向）
		var dir: Vector2 = v.normalized() if speed > 1.0 else body.get_control_forward()
		speed = minf(speed + float(module.get_state(&"rocket_accel", accel)) * delta,
			float(module.get_state(&"rocket_vmax", max_speed)))
		body.linear_velocity = dir * speed
		body.rotation = dir.angle()


## 战斗部（§29.3，2026-12-31 阶段 5）：爆炸参数的能力形态（③类，delay 即引信保险）。
## 触发仍由弹体的统一引爆路径负责（撞墙/落地/寿命兜底/被拦截）——本能力的
## 装定 delay 是**解保时刻**：到点前弹是哑弹（撞了不炸，撞击伤害照旧），
## 到点后引信武装。爆炸参数聚合进弹体字段见 `_rebuild_projectile`（能力优先，
## def 旧字段回落，兼容期双轨）。
class BulletDetonate extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"radius": {"label": "爆炸半径", "min": 0.0, "max": 1000.0},
			"dps": {"label": "每秒伤害", "min": 0.0, "max": 5000.0},
			"lifetime": {"label": "存活时长", "unit": "s", "min": 0.01, "max": 5.0},
			"impulse": {"label": "冲击力", "min": 0.0, "max": 10000.0},
		}

	var radius := 0.0
	var dps := 0.0
	## 爆炸伤害区的存活时长（秒）：缺省对齐 def.explode_lifetime 的 0.1
	var lifetime := 0.1
	var impulse := 0.0

	func bullet_key() -> StringName:
		return &"bullet_detonate"


## 干扰战斗部（§29.3）：命中累加干扰条的能力形态（③类）。聚合与回落同战斗部。
class BulletEmp extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"charge": {"label": "EMP 当量", "min": 0.0, "max": 100.0},
		}

	var charge := 0.0

	func bullet_key() -> StringName:
		return &"bullet_emp"


## 涂装战斗部（§29.3）：引爆时圈内涂 stealth coating 的能力形态（③类）。
## 零伤害弹药把它当唯一弹头：dps/impulse 全 0，radius 表达涂装范围。
class BulletPaint extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"charge": {"label": "涂装当量", "min": 0.0, "max": 100.0},
		}

	var charge := 0.0

	func bullet_key() -> StringName:
		return &"bullet_paint"


## 弹体飞行（§29.27 S5）：把弹种的"怎么飞"从模块顶层字段收进能力对象。
## lifetime = 自毁寿命（0 = 不限），lob = 带连续高度按重力积分（曲射/抛射），
## gravity = 抛射重力。三者都是离开弹体飞行就无意义的功能参数，归 bullet_ 白名单。
## ModuleDef 的 projectile_lifetime / grenade / gravity 是它的透明代理（零改动读取点）。
class BulletFlight extends ModuleAbility:
	func param_meta() -> Dictionary:
		return {
			"lifetime": {"label": "自毁寿命", "unit": "s", "min": 0.0, "max": 60.0},
			"lob": {"label": "抛射高度积分"},
			"gravity": {"label": "抛射重力", "unit": "px/s²", "min": 0.0, "max": 3000.0},
		}

	var lifetime := 0.0
	var lob := false
	var gravity := 800.0

	func bullet_key() -> StringName:
		return &"bullet_flight"


## 随损性能（§29.27 S5）：模块出力随自身血量下降的曲线。不同模块的曲线不同，
## 不可从几何/材质涌现，因此按用户总方略归能力对象参数（唯一事实来源）；
## ModuleDef 的 performance_scaling / performance_curve 是它的透明代理。
class PerformanceScaling extends ModuleAbility:
	func param_meta() -> Dictionary:
		return {
			"scaling": {"label": "随损降出力"},
			"curve": {"label": "出力曲线（hp→scale）"},
		}

	var scaling := false
	var curve: Array = []

	func stacking() -> StringName:
		return &"unique"


## 无线链路：只负责建立 peer（逻辑链路树）。**没有信号槽**。
## 链路一成立，两端就在同一棵逻辑树上，模块之间直接互接对方的输出口——
## 传输由解析层做，不需要"发到 tx、再从 rx 取回"这层中转，也就不需要这里的槽状态。
## [冻结] 电子战·无线链路：tx/rx 槽位 + 链路半径，是远程入侵与远程供电的拓扑前提。
## 2026-12-12 起内容层不再提供入口（见 game.gd 顶部《冻结机制总表》），代码保留备用。
## 油箱（§29.26）：燃料存量是**能力**，不再是模块顶层字段——29.14 预告的
## sum 叠加策略第一个消费者。一块模块可带多条 Fuel（累加秒数）；模块只提供
## 几何/材质/耐久，存量归能力。打掉模块 = 折算掉这份能力，断油语义不变。
class Fuel extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"fuel_seconds": {"label": "续航", "unit": "s", "min": 0.0, "max": 600.0},
		}

	## 满出力可持续秒数（不是焦耳）。同一模块多条 Fuel 按 sum 叠加。
	var fuel_seconds := 0.0

	func stacking() -> StringName:
		return &"sum"


## 无线链路（§29.26/§29.27 S2）：槽数、半径、发射功率、抗干扰都是本能力的参数，
## 模块层不留对应字段；读取一律走 `ModuleAbility.param_value(def, 键)`。
class Wireless extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"bank_size": {"label": "槽数", "min": 0, "max": 8, "step": 1},
			"wireless_range": {"label": "链路半径", "min": 0.0, "max": 3000.0},
			"tx_power": {"label": "发射功率", "min": 0.0, "max": 5.0},
			"jam_resist": {"label": "抗干扰", "min": 0.0, "max": 1.0},
		}

	## tx/rx 槽数：可用槽 = min(本端, 对端)。0 = 不是无线模块。
	var bank_size := 0
	## 链路半径（像素）：两端取小；620 = 出厂缺省。
	var wireless_range := 620.0
	## 发射功率：< 1 表示这台发射机被限流，信号跟着变小。
	var tx_power := 1.0
	## 抗干扰 0–1：接收端属性，1 = 完全免疫。
	var jam_resist := 0.0


## 电子传感（态势感知）：一块"眼睛"。**只提供数据，不驱动任何物理**。
##
## 谁把它接进**自己的逻辑链路**，谁就获得 `vision_radius` 的态势感知——
## 黑幕半径和滚轮缩放的上限都读这一个数（用户口径：缩放 = 感知能力的变化，
## 感知能力由母舰上的电子传感设备提供）。
##
## 判据与"武器能不能开火"完全同源（模块沿 `connected_by` 上溯到我的核心），
## 所以配对上来就生效、链路一断就失效：不需要"接管舰桥"这类船级特例，
## 也不需要给刚体打 `vision_radius` 元数据。
class Sensor extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"vision_radius": {"label": "视距", "min": 0.0, "max": 3000.0},
		}

	## 这块传感器能看多远（世界单位）。0 = 不提供视野。
	var vision_radius := 0.0


## 位姿伺服：把"相对宿主的位姿"变成持续的力与力矩。
## 目标位姿只有三个数：方位角（相对宿主朝向）、距宿主表面的偏移、自身相对姿态角。
## 目标系的位姿**只从信号来**（pos / fwd 两个 point 口），不读对端刚体的位置与运动状态；
## 速度、加速度由本能力对信号做差分，快照也存在能力里。没有信号（链路断）时完全不出力。
## 宿主外形（surface_radius）仍读对端模块多边形——那是几何，不是位姿。
## 它不推进、不导航，也不改宿主——每帧朝目标点施力，所以碰撞冲量仍然能把它撞歪，
## 只是下一帧又被拉回来。
class PoseServo extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"bearing_deg": {"label": "方位角", "unit": "°"},
			"surface_offset": {"label": "表面间隙", "min": 0.0, "max": 500.0},
			"spin_deg": {"label": "姿态角", "unit": "°"},
			"kp": {"label": "位置 P", "min": 0.0, "max": 1000.0},
			"kd": {"label": "位置 D", "min": 0.0, "max": 500.0},
			"max_accel": {"label": "加速度上限", "min": 0.0, "max": 100000.0},
			"k_theta": {"label": "姿态 P", "min": 0.0, "max": 2000.0},
			"k_omega": {"label": "姿态 D", "min": 0.0, "max": 1000.0},
			"max_alpha": {"label": "角加速度上限", "min": 0.0, "max": 5000.0},
			"predict_frames": {"label": "预测帧数", "min": 0.0, "max": 10.0},
		}

	## 输入口：目标质心世界坐标 / 朝向单位向量
	var pos_port: StringName = &"pos"
	var fwd_port: StringName = &"fwd"
	## 方位角（度）默认值：0 = 宿主正前方（+X），正值往宿主 +Y 方向偏。
	## 运行值在模块状态 `servo_bearing`（Orbit 策略逐模块改），本字段只是 def 预置。
	var bearing_deg := 0.0
	## 距宿主表面的间隙：0 = 贴着外壳，正值往外让开
	var surface_offset := 16.0
	## 自身相对姿态角（度）：与 bearing 无关，独立决定它自己的朝向
	var spin_deg := 0.0
	## 位置环增益：kp 把位置误差换成加速度，kd 抑制相对速度
	var kp := 60.0
	var kd := 14.0
	var max_accel := 2600.0
	## 姿态环增益
	var k_theta := 70.0
	var k_omega := 20.0
	var max_alpha := 45.0
	## 链路固定 1 帧延迟 + 双缓冲一拍：用速度把目标前推两帧，消掉固有滞后
	var predict_frames := 2.0

	## 逐实体状态（信号差分快照 / bearing 与间隙的前馈 / 探针）全部收在
	## **模块私有状态**的一个字典里：def 共享，两个同 def 伺服件各挂各的快照，
	## 不会互相把对方的速度差分算进自己的前馈。
	const KIN := &"servo_kin"

	func _kin(module) -> Dictionary:
		var k = module.get_state(KIN, null)
		if k is Dictionary:
			return k
		var fresh := {
			"samples": 0, "prev_pos": Vector2.ZERO, "prev_rot": 0.0,
			"prev_v": Vector2.ZERO, "prev_w": 0.0,
			"host_v": Vector2.ZERO, "host_a": Vector2.ZERO,
			"host_w": 0.0, "host_alpha": 0.0,
			"b_prev": 0.0, "b_rate": 0.0, "b_accel": 0.0,
			"b_prev_rate": 0.0, "b_samples": 0,
			"g_prev": 0.0, "g_rate": 0.0, "g_accel": 0.0,
			"g_prev_rate": 0.0, "g_samples": 0,
			"last_target": Vector2.INF, "last_error": INF,
			"last_a_cmd": Vector2.ZERO,
		}
		module.set_state(KIN, fresh)
		return fresh

	func tick(body, module, delta: float) -> void:
		if body == null or module == null:
			return
		if not body.has_control_source():
			_reset_snapshot(module)
			return
		var host = body.remote_host
		if host == null or not is_instance_valid(host) or host == body:
			_reset_snapshot(module)
			return
		var host_pos: Vector2 = body.point_value(module, pos_port)
		var fwd: Vector2 = body.point_value(module, fwd_port)
		if not host_pos.is_finite() or not fwd.is_finite() or fwd.length() < 0.5:
			_reset_snapshot(module)
			return
		var rot := fwd.angle()
		_update_snapshot(module, host_pos, rot, delta)
		_update_bearing(module, delta)
		var kin := _kin(module)
		# 信号带 1 帧延迟：按当前速度把目标位姿前推，补偿链路固有滞后
		var dt := maxf(delta, 0.0001)
		var host_v: Vector2 = kin["host_v"]
		var host_a: Vector2 = kin["host_a"]
		var host_w: float = kin["host_w"]
		var host_alpha: float = kin["host_alpha"]
		var bearing: float = float(module.get_state(&"servo_bearing", bearing_deg))
		var pos_now := host_pos + host_v * dt * predict_frames
		var rot_now := rot + host_w * dt * predict_frames

		var theta: float = rot_now + deg_to_rad(bearing)
		var gap: float = surface_radius(host, theta, rot_now) \
			+ module_radius(module) + surface_offset
		var dir: Vector2 = Vector2.from_angle(theta)
		_update_gap(module, gap, delta)
		var target: Vector2 = pos_now + dir * gap
		var r: Vector2 = target - pos_now
		# 目标点锁在宿主上，所以它自身的速度与加速度都是前馈项。
		# bearing 被策略改变时，目标还会绕质心切向移动——orbital 角速度一起算进去。
		var w_total: float = host_w + float(kin["b_rate"])
		var v_target: Vector2 = host_v + spin(r, w_total) + dir * float(kin["g_rate"])
		var a_target: Vector2 = host_a \
			+ spin(r, host_alpha + float(kin["b_accel"])) \
			- r * w_total * w_total \
			+ dir * float(kin["g_accel"])
		var self_com: Vector2 = body.global_transform * body.center_of_mass
		var a_cmd: Vector2 = a_target \
			+ (target - self_com) * kp \
			+ (v_target - body.linear_velocity) * kd
		# 位置环 + 姿态环落段与盾/铰接臂同一条（Abilities 公共核）
		servo_force(body, a_cmd, max_accel)
		kin["last_a_cmd"] = a_cmd.limit_length(max_accel)
		kin["last_target"] = target
		kin["last_error"] = (target - self_com).length()

		# 姿态：只对齐"宿主朝向 + spin"，不跟随方位角，否则侧面部件会歪着挂
		var spin_target: float = rot_now + deg_to_rad(spin_deg)
		servo_torque(body, spin_target, host_w, k_theta, k_omega, max_alpha)
		module.set_state(KIN, kin)

	func _reset_snapshot(module) -> void:
		# 整份快照作废（连前馈一起）：_kin 下次会重建一份干净基线
		module.set_state(KIN, null)

	## 信号只给位姿：速度、加速度靠连续采样差分。
	## 链路本身有 1 帧延迟，所以前馈天然晚一帧；一阶低通压住二阶差分的噪声。
	## 第一个采样只建立基准，第二个采样只差分出速度，第三个起才算加速度——
	## 否则"刚连上时宿主正在高速移动"会被算成一次巨大加速度，直接把浮动件弹飞。
	func _update_snapshot(module, pos: Vector2, rot: float, delta: float) -> void:
		var kin := _kin(module)
		var dt := maxf(delta, 0.0001)
		if int(kin["samples"]) == 0:
			kin["samples"] = 1
			kin["prev_pos"] = pos
			kin["prev_rot"] = rot
			module.set_state(KIN, kin)
			return
		var prev_pos: Vector2 = kin["prev_pos"]
		var prev_rot: float = kin["prev_rot"]
		var raw_v := (pos - prev_pos) / dt
		var raw_w := wrapf(rot - prev_rot, -PI, PI) / dt
		if int(kin["samples"]) == 1:
			kin["samples"] = 2
			kin["host_v"] = raw_v
			kin["host_w"] = raw_w
			kin["host_a"] = Vector2.ZERO
			kin["host_alpha"] = 0.0
		else:
			kin["samples"] = 3
			# 位置/朝向信号是精确值，速度直接差分，不再低通（低通会额外加一帧滞后）
			kin["host_v"] = raw_v
			kin["host_w"] = raw_w
			kin["host_a"] = (kin["host_a"] as Vector2).lerp(
				(raw_v - (kin["prev_v"] as Vector2)) / dt, 0.35)
			kin["host_alpha"] = lerpf(float(kin["host_alpha"]),
				(raw_w - float(kin["prev_w"])) / dt, 0.35)
		kin["prev_pos"] = pos
		kin["prev_rot"] = rot
		kin["prev_v"] = raw_v
		kin["prev_w"] = raw_w
		module.set_state(KIN, kin)

	## bearing 的变化率：策略（W5）每帧改 bearing，目标点切向速度由此而来。
	## 伺服不需要知道是谁在改 bearing，只对"我的方位角在变"做前馈。
	func _update_bearing(module, delta: float) -> void:
		var kin := _kin(module)
		var b := deg_to_rad(float(module.get_state(&"servo_bearing", bearing_deg)))
		var dt := maxf(delta, 0.0001)
		if int(kin["b_samples"]) == 0:
			kin["b_samples"] = 1
			kin["b_prev"] = b
			module.set_state(KIN, kin)
			return
		var raw := wrapf(b - float(kin["b_prev"]), -PI, PI) / dt
		if int(kin["b_samples"]) == 1:
			kin["b_samples"] = 2
			kin["b_rate"] = raw
			kin["b_accel"] = 0.0
		elif int(kin["b_samples"]) == 2:
			kin["b_samples"] = 3
			kin["b_rate"] = raw
			kin["b_accel"] = 0.0
		else:
			kin["b_accel"] = (raw - float(kin["b_rate"])) / dt
			kin["b_rate"] = raw
		kin["b_prev"] = b
		module.set_state(KIN, kin)

	## 目标半径的径向变化：绕矩形/机甲这种不规则外形时，半径会随方位角起伏。
	## 只做切向前馈不够——半径突变时目标点会径向跳动，必须把这部分速度也补上。
	func _update_gap(module, gap: float, delta: float) -> void:
		var kin := _kin(module)
		var dt := maxf(delta, 0.0001)
		if int(kin["g_samples"]) == 0:
			kin["g_samples"] = 1
			kin["g_prev"] = gap
			module.set_state(KIN, kin)
			return
		var raw := (gap - float(kin["g_prev"])) / dt
		if int(kin["g_samples"]) <= 2:
			kin["g_samples"] = int(kin["g_samples"]) + 1
			kin["g_rate"] = raw
			kin["g_accel"] = 0.0
		else:
			kin["g_accel"] = (raw - float(kin["g_rate"])) / dt
			kin["g_rate"] = raw
		kin["g_prev"] = gap
		module.set_state(KIN, kin)

	## 自身半径：用自身多边形外接圆，保证 surface_offset 是"外壳到外壳"的间隙
	static func module_radius(module) -> float:
		var best := 0.0
		for v in module.def.polygon:
			best = maxf(best, v.length())
		return best

	## 宿主外壳在 theta 方向上离质心多远：解析求交，不建采样表。
	## 取**最远**交点（外沿），不是最近：外挂的无线模块、炮管也是装配体的一部分，
	## 射线会先穿出主机壳、再打到外挂件；取最近会把外挂件当成不存在。
	static func surface_radius(host, theta: float, rot: float) -> float:
		var dir: Vector2 = Vector2.from_angle(theta - rot)
		var com: Vector2 = host.center_of_mass
		var best := -INF
		for m in host.modules:
			var poly := PackedVector2Array()
			for v in m.def.polygon:
				poly.append(m.local_xform * v)
			var n := poly.size()
			for i in n:
				var a: Vector2 = poly[i]
				var e: Vector2 = poly[(i + 1) % n] - a
				var denom: float = dir.cross(e)
				if absf(denom) < 0.000001:
					continue
				var t: float = (a - com).cross(e) / denom
				var s: float = (a - com).cross(dir) / denom
				if t > 0.0 and s >= -0.0001 and s <= 1.0001:
					best = maxf(best, t)
		# 一个都没打中（质心被掏空之类）：退回自身尺寸量级，别把 INF 喂进伺服
		return best if best > -INF else 30.0


## 环绕策略（W5）：只改同车 PoseServo 的 bearing，不碰物理、不改目标点。
## 伺服负责"贴住并跟随"，策略负责"贴着转"——换策略不用动伺服。
## 这是最小玩法层：恒定角速度绕宿主转；以后的状态机/选位都长在这一层。
class Orbit extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"rate_deg": {"label": "改角速率", "unit": "°/s", "min": -720.0, "max": 720.0},
		}

	## 正 = 绕宿主逆时针（屏幕上看是向左转）
	var rate_deg := 40.0

	func tick(body, module, delta: float) -> void:
		if body == null or module == null:
			return
		# bearing 是**这块伺服模块自己的**运行值（模块状态）：
		# def 共享，两个同 def 环绕件不共享实例字段
		for e in body.abilities:
			var a = e["ability"]
			if a is PoseServo:
				var b: float = float(module.get_state(&"servo_bearing",
					a.bearing_deg))
				module.set_state(&"servo_bearing",
					wrapf(b + rate_deg * delta, -180.0, 180.0))


## 实体盾滑轨（场景 16）：盾是**独立刚体**，由伺服按"宿主的两个位姿"来回摆。
## 倾角固定、只有沿盾线的位移在变，所以不需要旋转伺服，也不用做关节——
## 开态在两侧护侧翼，闭态沿各自的斜线滑到前方合拢成尖顶（`/□\` → `∧`）。
## 原型直接拿宿主引用算目标位姿；正式版应把 pos/fwd 走无线链路，和浮动件同一套。
## 力与力矩落段走 `Abilities` 公共伺服核；滑移进度在模块私有状态里（def 共享）。
class ShieldRail extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"open_offset": {"label": "开态偏移"},
			"closed_offset": {"label": "闭态偏移"},
			"tilt_deg": {"label": "倾角", "unit": "°"},
			"slide_target": {"label": "滑移目标", "min": 0.0, "max": 1.0},
			"slide_rate": {"label": "滑移速率", "min": 0.1, "max": 30.0},
			"kp": {"label": "位置 P"},
			"kd": {"label": "位置 D"},
			"max_accel": {"label": "加速度上限"},
			"k_theta": {"label": "姿态 P"},
			"k_omega": {"label": "姿态 D"},
			"max_alpha": {"label": "角加速度上限"},
		}

	var host = null
	## 宿主局部坐标下的盾心：slide = 0 是开态，slide = 1 是闭态
	var open_offset := Vector2.ZERO
	var closed_offset := Vector2.ZERO
	## 自身相对宿主的固定倾角（度）。两块盾取相反符号，合拢后自然成尖顶
	var tilt_deg := 0.0
	## 滑移目标 0..1：按键只改它；进度在模块状态里追着目标走。
	## 目标本身也进**模块状态**（rail_target）：def 共享实例，两台车的盾
	## 不该被一个开关一起翻——与 Weapon.aa_mode 同一个坑，同一套解法。
	var slide_target := 0.0
	## 每秒滑移进度：3.0 ≈ 0.33 秒走完全程
	var slide_rate := 3.0
	var kp := 260.0
	var kd := 40.0
	var max_accel := 22000.0
	var k_theta := 160.0
	var k_omega := 30.0
	var max_alpha := 120.0

	## 开/合盾切换。默认键 V，玩家可改（按模块 id）。
	func listens_key(_module = null) -> int:
		return KEY_V


	func key_desc() -> String:
		return "力场盾 开/合"

	func trigger(_body, module, key: int) -> bool:
		if key != KeybindsScript.key_of(module.def.id, KEY_V):
			return false
		module.set_state(&"rail_target",
			1.0 - float(module.get_state(&"rail_target", 0.0)))
		return true

	func tick(body, module, delta: float) -> void:
		if body == null or host == null or not is_instance_valid(host):
			return
		var tgt: float = float(module.get_state(&"rail_target", slide_target))
		var slide: float = move_toward(
			float(module.get_state(&"rail_slide", 0.0)), tgt, slide_rate * delta)
		module.set_state(&"rail_slide", slide)
		var hx: Transform2D = host.global_transform
		var target: Vector2 = hx * open_offset.lerp(closed_offset, slide)
		var target_rot: float = host.rotation + deg_to_rad(tilt_deg)
		var self_com: Vector2 = body.global_transform * body.center_of_mass
		var host_com: Vector2 = hx * host.center_of_mass
		# 目标点锁在宿主上：它的速度 = 宿主质心速度 + ω × r（公共 spin）
		var r: Vector2 = target - host_com
		var w: float = host.angular_velocity
		var v_target: Vector2 = host.linear_velocity + spin(r, w)
		var a_cmd: Vector2 = (target - self_com) * kp + (v_target - body.linear_velocity) * kd
		servo_force(body, a_cmd, max_accel)
		# 姿态：保持固定倾角，不跟着滑移方向转
		servo_torque(body, target_rot, w, k_theta, k_omega, max_alpha)


## 铰接臂（场景 23）：可动部件是**独立刚体**，由宿主身上的一个铰链角摆着走。
## 与盾同一种机制（目标位姿 + 伺服力），差别只在目标位姿的算法：
## 盾是沿一条固定斜线平移，臂是绕挂载点转一段圆弧。
## 不做关节：Godot 2D 没有焊接关节，多刚体会软、抖、穿模（DESIGN §H 的结论），
## 这里仍然是"给目标位姿，让伺服自己出力"，只是把目标从直线换成圆弧。
## 力不回传：冲击先由伺服吸收，吸不完才推动臂、去撞谁算谁的（与盾同一套取舍）。
## 力与力矩落段走 `Abilities` 公共伺服核；铰链角在模块私有状态里（def 共享）。
class HingeArm extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"mount": {"label": "挂载点"},
			"angle_target": {"label": "目标角", "unit": "°"},
			"rate_deg": {"label": "摆角速度", "unit": "°/s", "min": 1.0, "max": 1440.0},
			"reach": {"label": "臂长", "min": 1.0, "max": 500.0},
			"kp": {"label": "位置 P"},
			"kd": {"label": "位置 D"},
			"max_accel": {"label": "加速度上限"},
			"k_theta": {"label": "姿态 P"},
			"k_omega": {"label": "姿态 D"},
			"max_alpha": {"label": "角加速度上限"},
		}

	## 宿主装配体。原型直接拿引用；正式版应把这个位姿走 pos/fwd 无线链路。
	var host = null
	## 挂载点（宿主局部坐标）= 铰链位置
	var mount := Vector2(34.0, 0.0)
	## 铰链角目标（度）：0° = 顺宿主车头伸出，+90° = 转到宿主右侧
	var angle_target := 0.0
	## 摆角速度（度/秒）：225 ≈ 0.33 秒走完 75°
	var rate_deg := 225.0
	## 铰链到**臂质心**的距离。臂是对称件，所以就是半个身长 + 铰链间隙
	var reach := 44.0
	## 伺服参数：与盾同一套口径（kp/kd 管位移，k_theta/k_omega 管姿态）
	var kp := 320.0
	var kd := 46.0
	var max_accel := 16000.0
	var k_theta := 200.0
	var k_omega := 36.0
	var max_alpha := 140.0

	func tick(body, module, delta: float) -> void:
		if body == null or host == null or not is_instance_valid(host):
			return
		# 角先动，目标点由角算出来：摆的是"指令"，不是位置。
		# 当前角在模块私有状态里：def 共享，两条同 def 臂各摆各的。
		var angle_deg: float = move_toward(
			float(module.get_state(&"arm_angle", 0.0)), angle_target, rate_deg * delta)
		module.set_state(&"arm_angle", angle_deg)
		var hx: Transform2D = host.global_transform
		var pivot: Vector2 = hx * mount
		var ang: float = hx.get_rotation() + deg_to_rad(angle_deg)
		var target: Vector2 = pivot + Vector2.RIGHT.rotated(ang) * reach
		var self_com: Vector2 = body.global_transform * body.center_of_mass
		var host_com: Vector2 = hx * host.center_of_mass
		# 目标点锁在宿主上：它的速度 = 宿主质心速度 + ω × r（r 从宿主质心量到目标点）
		var r: Vector2 = target - host_com
		var w: float = host.angular_velocity
		var v_target: Vector2 = host.linear_velocity + spin(r, w)
		# 再叠一层"摆臂自身"的切向速度：目标点绕铰链转，速度 = ω_摆 × reach。
		# 不补这一项时，纯 P 控制器要靠稳定误差去撑速度（e = kd·v/kp），
		# 225°/s 摆臂会稳定落后 22px，看起来像"臂被甩在后面"。
		var w_swing: float = deg_to_rad(rate_deg) * signf(angle_target - angle_deg)
		var radial: Vector2 = target - pivot
		v_target += spin(radial, w_swing)
		var a_cmd: Vector2 = (target - self_com) * kp + (v_target - body.linear_velocity) * kd
		servo_force(body, a_cmd, max_accel)
		# 姿态：臂始终顺着铰链角指向，不额外加扭转
		servo_torque(body, ang, w, k_theta, k_omega, max_alpha)


## 敌方炮台：不读输入，自己锁着目标开火。
## 武器走的是 input_frame.fire，无人驾驶的炮台永远按不了扳机，所以这里直接发弹。
## use_radar = true 时不再接受外部直塞目标，而是自己按哨戒雷达扫描：
## 看不见（超距/被墙挡）就不转向也不开火，开过火的目标会凭枪声暴露。
## 逐实体状态（冷却 / 双份锁 / 扫描冷却 / 外部目标）全部在**模块私有状态**里：
## def 共享，两座同 def 炮塔各管各的锁与冷却，VisionAI 也是逐模块塞目标。
class TurretAI extends ModuleAbility:
	## 参数表（§29.27）：功能参数白名单——只有表内声明过的成员才是可配置参数；
	## 端口名/状态键/内部缓存不在表内，JSON 与锻造面板都不能改它们。
	func param_meta() -> Dictionary:
		return {
			"range_max": {"label": "射程", "min": 0.0, "max": 5000.0},
			"fire_interval": {"label": "开火间隔", "unit": "s", "min": 0.01, "max": 10.0, "step": 0.01},
			"aim_tolerance_deg": {"label": "瞄准容差", "unit": "°", "min": 0.0, "max": 90.0},
			"spread_deg": {"label": "散布", "unit": "°", "min": 0.0, "max": 90.0},
			"bullet_speed": {"label": "初速", "min": 0.0, "max": 4000.0},
			"muzzle_offset": {"label": "枪口偏移"},
			"turn_kp": {"label": "转向 P"},
			"turn_kd": {"label": "转向 D"},
			"max_alpha": {"label": "角加速度上限"},
			"use_radar": {"label": "雷达自扫"},
			"scan_radius": {"label": "扫描半径", "min": 0.0, "max": 5000.0},
			"scan_interval": {"label": "扫描间隔", "unit": "s", "min": 0.02, "max": 10.0},
			"noise_window": {"label": "枪声窗口", "unit": "s", "min": 0.0, "max": 30.0},
			"scan_half_angle_deg": {"label": "扫描半角", "unit": "°", "min": 1.0, "max": 180.0},
			"patrol_speed_deg": {"label": "巡逻转速", "unit": "°/s", "min": 0.0, "max": 720.0},
			"lob": {"label": "抛射模式"},
			"lob_gravity": {"label": "抛射重力"},
			"lob_min_elevation_deg": {"label": "抛射仰角下限"},
			"lob_max_elevation_deg": {"label": "抛射仰角上限"},
			"elev_min_deg": {"label": "俯仰下限"},
			"elev_max_deg": {"label": "俯仰上限"},
			"projectile_only": {"label": "近防模式"},
			"enabled": {"label": "启用"},
			"turret_mount": {"label": "炮塔模式"},
			"turret_rate_deg": {"label": "炮塔转速", "unit": "°/s", "min": 0.0, "max": 1440.0},
			"manual_aim": {"label": "手动瞄准"},
			"prioritize_warheads": {"label": "战斗部优先"},
			"makes_noise": {"label": "开火噪声"},
			"min_target_speed": {"label": "拦截门槛速度", "min": 0.0, "max": 1000.0},
			"bullet_schedule": {"label": "引信装定"},
			"bullet_faction": {"label": "弹体阵营"},
		}

	var bullet_def: ModuleDef
	## 引信装定表（§29.4）：与 Weapon.bullet_schedule 同语义，发射时随信号传给弹体。
	var bullet_schedule := {}
	var range_max := 900.0
	var fire_interval := 0.9
	var aim_tolerance_deg := 4.0
	## 出膛后略微软一点：让玩家能靠走位和盾面角度躲开一部分
	var spread_deg := 1.5
	var bullet_speed := 800.0
	var muzzle_offset := Vector2(22.0, 0.0)
	## 转向环：炮台没有推进器，直接给角加速度
	var turn_kp := 20.0
	var turn_kd := 6.0
	var max_alpha := 12.0
	## 哨戒雷达模式
	var use_radar := false
	var scan_radius := 480.0
	var scan_interval := 0.35
	var noise_window := 2.0
	## 180 = 全向；60 = ±60° 的扇形（后续敌对单位默认）
	var scan_half_angle_deg := 180.0
	## 没锁定时缓慢巡逻转向（度/秒）；0 = 保持朝向
	var patrol_speed_deg := 0.0
	## 抛射模式：弹种是 grenade 时按距离解高低角，越过墙砸落点；够不着才退化直射。
	## 这是"隔墙炮击"的来源——没有它，炮台只会平射，掩体就永远有效。
	var lob := false
	var lob_gravity: float = Types.GRAVITY
	var lob_min_elevation_deg := 20.0
	## 抛射仰角上限（2026-12-30 用户定音：区间化）：高抛解 θ 出区间 → 退化直射。
	var lob_max_elevation_deg := 85.0
	## 直射俯仰限界（2026-12-30 用户定音）：瞄准高度剖面按区间钳制（贴边）。
	## 缺省宽区间 = 不钳制（现状炮塔零回归）；内容逐件给标准值。
	## 上限 ≤ 0° 不拦空中目标，下限 ≥ 0° 不锁地面目标（见 tick 过滤）。
	var elev_min_deg := -85.0
	var elev_max_deg := 85.0
	## 近防模式：不扫雷达（不看阵营、不看视野），只抓飞行中的 grenade 弹体。
	## 和 lob 是两种完全不同的用法：lob 打人，projectile_only 打弹。
	var projectile_only := false
	## 近防塔总开关（玩家按 V 切）。关掉只是**不扣扳机**：锁定、换弹、转向照常跑，
	## 所以重新打开时不用等冷却归零，也不会因为"关着的这段时间漏了一发"而丢锁。
	## 其他炮塔不看这个字段（默认 true）。
	var enabled := true
	## 炮塔模式：只推进"画出来的炮管朝向"，**模块本身不动**（模块没有本体变换，
	## 也不参与碰撞）。射击是全向的：看见谁就转到谁，没有射界限制。
	## 车体的前向视野决定"能不能看见"，炮塔只负责补角度。
	var turret_mount := false
	var turret_rate_deg := 540.0
	## 瞄准点输入口：**玩家手动瞄的那条线**。默认来源是玩家 hub 的鼠标世界坐标
	## （`player.mouse_world`），所以玩家车上不接线也是"鼠标指哪打哪"；
	## AI 车上这个口没有默认来源（`_default_point` 会拒绝给非玩家树鼠标），
	## 返回 Inf，自然落到下面的雷达 / 外部 target 分支。
	## 触发源与瞄准源分开，正是"玩家 = 鼠标、AI = 敌人"这件事的落点。
	var aim_port: StringName = &"aim"
	## 29.15 手动瞄准开关（2027-01-01）：**只有玩家手锻的通用炮塔**落 true——
	## 声明 aim/trigger 两个输入口，鼠标接管瞄准、fire 轴扣扳机。AI 炮塔
	## （化学炮塔这类）维持缺省 false：不声明口，`point_value` 查无此口回
	## INF，照旧走雷达自扫——自动聚合不能反过来改变既有 AI 的瞄准模式。
	var manual_aim := false
	## 2026-12-31"一门炮一种弹"：bullet_def_air 退役。近防塔不需要玩家按 X
	## ——拦截弹瞄向来袭弹的**预测高度**（当前 altitude + v_altitude × 飞行
	## 时间），补下降速率的提前量；弹种恒用主弹（bullet_def），对空/对地只
	## 由 aa_mode flag 决定瞄准剖面。
	## 优先打带战斗部的东西（榴弹/火箭），普通弹药排在后面。
	## 否则两把高射速机炮扫来的子弹会永远占住炮口，致命榴弹反而轮不到。
	var prioritize_warheads := true
	## 开火归属：近防塔属于玩家时必须改，否则会打自己人。
	var bullet_faction: int = Types.Faction.HOSTILE
	## 自动连发不制造噪声：不然玩家一装近防塔，开火就等于永久暴露。
	var makes_noise := true
	## 近防门槛：低于这个速度的目标当残骸/漂移物处理，不拦。
	## 判"接近"用的是速度在"弹→我"方向上的投影——远离的、横着飞的都不算威胁。
	var min_target_speed := 90.0
	## 威胁判据（2026-12-23 用户定音，一条规则管所有弹）：来袭弹**速度矢量的
	## 俯视投影延长线**与自身**外接圆**（clearance_radius）相交 = 威胁。
	## 不按弹种分流、不闭式解弹着点、不用相对速度：
	##   * 用弹自己的速度——判据与玩家机动完全解耦，车怎么开都不会抖锁；
	##   * 外接圆是车体真实占位，命中线只要穿过车身就该拦。
	## 排序仍按"最近接近时刻"，战斗部优先（另一件事，见 prioritize_warheads）。

	## ── 模块私有状态键：def 共享，逐实体状态不落共享实例 ──
	## 外部直塞目标（VisionAI 逐模块写）/ 近防弹锁 / 炮塔锁 / 两个冷却。

	## 现在有没有锁（探针）。
	func is_locked(module) -> bool:
		if module == null:
			return false
		if projectile_only:
			return is_instance_valid(module.get_state(&"turret_proj", null))
		var l = module.get_state(&"turret_lock", null)
		return l != null and is_instance_valid(l)

	## 29.15 接线声明：manual_aim 开关打开才声明 aim/trigger（AI 炮塔零声明）。
	func input_wiring() -> Array:
		if not manual_aim:
			return []
		return [
			{"id": "aim", "semantic": "aim_point", "shape": "point"},
			{"id": "trigger", "semantic": "fire"},
		]

	## 近防目标点：解"相遇点"，不是"当前点 + 一倍提前量"。
	## 对撞速度 = 弹速 + 目标朝我飞的分量，所以只按弹速算会系统性偏后——
	## 加农炮弹快到打在身上才拦得住，就是这个偏差造成的。迭代三次收敛。
	func _proj_point(body, module) -> Vector2:
		var proj = module.get_state(&"turret_proj", null)
		if not is_instance_valid(proj):
			return Vector2.INF
		var xf: Transform2D = body.module_world_xform(module)
		var muzzle: Vector2 = body.module_world_position(module) \
			if turret_mount else xf * muzzle_offset
		var base: Vector2 = proj.global_transform * proj.center_of_mass
		var v3 := _obs_velocity(proj)
		var p := base
		# 末端瞄准坐标：拦截弹按自身阻力解飞行时间（fly_time），目标位置按
		# 两帧差分速度外推——物理只算一遍（peek_next_frame），雷达不做积分。
		# 阻力从形状涌现（§29.9，v² 口径）：按弹速取等效线性 damp 近似。
		var drag: float = ModuleDef.air_drag_of(bullet_def, bullet_speed)
		for i in 3:
			var t: float = fly_time(p.distance_to(muzzle), bullet_speed, drag)
			p = base + Vector2(v3.x, v3.y) * t
		return p

	## ── 拦截预测（2026-12-23 用户定音：威胁检测用射线-外接圆；拦截瞄准
	## **不算两遍**——弹体物理给出下一帧坐标（peek_next_frame，与真实积分
	## 同一份代码），火控雷达两帧差分出速度，解末端瞄准坐标）──

	## 拦截弹**自己**的飞行时间：s(t) = v0·(1−e^{−kt})/k 的反解（弹速边飞边衰减，
	## 纯"距离/弹速"偏短 → 提前量落后）。drag=0 退化为 dist/v0；
	## k·dist ≥ v0（渐近线外永远飞不到）返回大哨兵。
	static func fly_time(dist: float, v0: float, drag: float) -> float:
		if dist <= 0.0:
			return 0.0
		if drag <= 0.0:
			return dist / maxf(v0, 1.0)
		var x: float = 1.0 - drag * dist / maxf(v0, 1.0)
		if x <= 0.01:
			return 60.0
		return -log(x) / drag

	## 两帧差分速度 Vector3(planar.x, planar.y, v_alt)：当前坐标 ↔ 物理下一帧
	## 坐标（peek_next_frame）。因为下一帧坐标出自与真实积分同一份代码，
	## 差分出的速度天然含阻尼 / 剖面斜率 / 重力的当前值，火控不再复算物理。
	func _obs_velocity(asm) -> Vector3:
		var p: Vector2 = asm.global_transform * asm.center_of_mass
		var nxt: Vector3 = asm.peek_next_frame()
		var dt := 1.0 / 60.0
		return Vector3((nxt.x - p.x) / dt, (nxt.y - p.y) / dt,
			(nxt.z - asm.altitude) / dt)

	## 这条弹会不会打到我？返回 Vector2(最近接近时刻, 最近接近距离)。
	## 速度矢量取**弹自己的**（俯视投影延长线），不掺玩家速度——判据与
	## 玩家机动完全解耦，车怎么开都不会抖锁。延长线不朝我来（时刻 <= 0）
	## 返回 INF：那一刻起它就不再是威胁。
	## 威胁门 = body.clearance_radius()（外接圆），由调用方判。
	func _threat(body, asm) -> Vector2:
		if not is_instance_valid(asm):
			return Vector2(INF, INF)
		var me: Vector2 = body.global_transform * body.center_of_mass
		var rel: Vector2 = (asm.global_transform * asm.center_of_mass) - me
		var v: Vector2 = asm.linear_velocity
		var vv: float = v.length_squared()
		if vv < 1.0:
			return Vector2(INF, INF)
		var t: float = -rel.dot(v) / vv
		if t <= 0.0:
			return Vector2(INF, INF)
		return Vector2(t, (rel + v * t).length())

	## 近防专用：只找"朝我飞来、够快、而且真的会打到我"的弹体。
	## 命中顺序：**先按威胁性质，再按最近接近时刻**。
	## 带战斗部的（榴弹/火箭）优先，普通弹药其后；同一档里按到达时间。
	## 只按时间排的话，两把高射速机炮扫来的子弹会永远占住炮口（它们总是更近），
	## 慢一点但致命的榴弹反而没人管——这就是"对空拦截没切过去"的根因。
	func _find_incoming(body, faction: int, radius: float):
		var origin: Vector2 = body.global_transform * body.center_of_mass
		var space: PhysicsDirectSpaceState2D = body.get_world_2d().direct_space_state
		var circle := CircleShape2D.new()
		circle.radius = radius
		var q := PhysicsShapeQueryParameters2D.new()
		q.shape = circle
		q.transform = Transform2D(0.0, origin)
		# 只查 LAYER_BULLET（2026-12-23 修"间歇性开火"）。AIR 层取消后所有弹体
		# 统一占 LAYER_BULLET（assembly bake 定音）；旧的 ARTIFACT/AIR 两层只会把
		# 载具等"反正要被下面阵营/弹种过滤的物体"塞进结果集——intersect_shape
		# 超上限时返回是**任取**的，围攻弹流一起挤，来袭弹被随机挤出结果集
		# → 扫描轮空 → 锁不上 → 炮口傻站。停不停车都会发作。
		q.collision_mask = Types.LAYER_BULLET
		q.collide_with_bodies = true
		var best = null
		var best_rank := 2
		var best_t := INF
		# 上限 64（2026-12-23）：dock 围攻里双方弹流 + 近防塔自己 20 发/秒的弹，
		# 900px 查询圆里弹体轻松破 32——超限的返回结果是任取的，榴弹可能恰好被
		# 挤出结果集 → 扫描轮空 → 锁不上 → 炮口傻站，表现正是"间歇性开火"。
		for h in space.intersect_shape(q, 64):
			var asm = h.get("collider")
			# 不要求 is_ballistic：榴弹血被打到 0 之后会退化成残骸，ballistic 会翻掉，
			# 但它在落地前仍然是"朝你飞来的东西"——近防塔的职责是继续打，直到它消失。
			if not is_instance_valid(asm) or asm == body:
				continue
			if asm.modules.is_empty() or asm.modules[0].faction == faction:
				continue
			var d = asm.modules[0].def
			# 地面弹丸（机炮/穿甲弹）和对空榴弹都算：只要朝我飞来就拦
			if not (d.grenade or asm.is_ballistic):
				continue
			# 榴弹高抛时水平速度可以很小（接近垂直落下），按普通弹的门槛会被误判成"不动"
			if not d.grenade and asm.linear_velocity.length() < min_target_speed:
				continue
			var warhead: bool = d.grenade or d.explode_radius > 0.0
			# 威胁判据（一条规则管所有弹）：速度矢量俯视投影延长线与外接圆相交。
			var th := _threat(body, asm)
			if th.x == INF or th.y > body.clearance_radius():
				continue
			var t_order: float = th.x
			var rank := 0 if warhead else 1
			if not prioritize_warheads:
				rank = 0
			if rank < best_rank or (rank == best_rank and t_order < best_t):
				best_rank = rank
				best_t = t_order
				best = asm
		return best

	## 拦截目标的层判定：true = 对空。与开火决策遍同一口径——按对空弹参数
	## 估飞行时间（更快 → 保守），相遇高度在自身出膛眼高之上 = 天顶目标。
	## 曲射来袭弹补 ½g·t²。这是 CIWS 判层写 aa_mode flag 的那份判据。
	func _threat_layer(body, asm) -> bool:
		var me: Vector2 = body.global_transform * body.center_of_mass
		var p: Vector2 = asm.global_transform * asm.center_of_mass
		var v3 := _obs_velocity(asm)
		var drag: float = ModuleDef.air_drag_of(bullet_def, bullet_speed)
		var t_est := fly_time(p.distance_to(me), bullet_speed, drag)
		var z_est: float = asm.altitude + v3.z * t_est
		if asm.is_lob:
			z_est -= 0.5 * asm.gravity * t_est * t_est
		return z_est > muzzle_eye_z(body)

	func _locked_point(body, module) -> Vector2:
		if not is_locked(module):
			return Vector2.INF
		var locked = module.get_state(&"turret_lock", null)
		var asm = locked.assembly
		if not is_instance_valid(asm):
			return Vector2.INF
		var p: Vector2 = asm.module_world_position(locked)
		# 近防打的是高速榴弹，不提前量会永远打在尾迹上：按飞行时间补一段速度
		if projectile_only:
			var d := p.distance_to(body.global_transform * body.center_of_mass)
			p += asm.linear_velocity * (d / maxf(bullet_speed, 1.0))
		return p

	func tick(body, module, delta: float) -> void:
		var left: float = maxf(float(module.get_state(&"turret_cd", 0.0)) - delta, 0.0)
		module.set_state(&"turret_cd", left)
		if body.bus == null:
			return
		# ① 信号瞄准优先：玩家 hub 的鼠标点。有它 = 这一发听玩家的，下面雷达/target 全部让位。
		var sig: Vector2 = body.point_value(module, aim_port)
		var manual := sig.is_finite()
		var aim := Vector2.INF
		if manual:
			aim = sig
		elif projectile_only:
			var scan_left: float = maxf(float(module.get_state(&"turret_scan_cd", 0.0)) - delta, 0.0)
			module.set_state(&"turret_scan_cd", scan_left)
			if scan_left <= 0.0:
				module.set_state(&"turret_scan_cd", scan_interval)
				var found = _find_incoming(body, body.own_iff(), scan_radius)
				# CIWS 判层写 flag（2026-12-30 用户定音）：检测到拦截目标 →
				# 判定对空/对地 → 写**本模块**的 aa_mode flag；开火只读 flag
				# 选弹种。俯仰限界过滤同一处：上限 ≤ 0° 不拦空中目标、
				# 下限 ≥ 0° 不拦落向地面的目标——锁了也够不着，白占炮口。
				if found != null:
					var air := _threat_layer(body, found)
					if (air and elev_max_deg <= 0.0) or (not air and elev_min_deg >= 0.0):
						found = null
					if found != null:
						module.set_state(&"aa_mode", air)
				if found != null:
					module.set_state(&"turret_proj", found)
				elif not is_instance_valid(module.get_state(&"turret_proj", null)):
					module.set_state(&"turret_proj", null)
			var proj = module.get_state(&"turret_proj", null)
			# 已锁的弹飞过头/不再朝我来/延长线已离开车身，就立刻释放。
			# 判据与捕获同源（同一条射线-外接圆规则），且不掺玩家速度——
			# 无抖锁可言，不需要滞回、不需要半径快照。
			if is_instance_valid(proj):
				var th := _threat(body, proj)
				if th.x == INF or th.y > body.clearance_radius():
					module.set_state(&"turret_proj", null)
					proj = null
			aim = _proj_point(body, module)
		elif use_radar:
			var scan_left: float = maxf(float(module.get_state(&"turret_scan_cd", 0.0)) - delta, 0.0)
			module.set_state(&"turret_scan_cd", scan_left)
			if scan_left <= 0.0:
				module.set_state(&"turret_scan_cd", scan_interval)
				module.set_state(&"turret_lock", Radar.scan_for(
					body, module, scan_radius, noise_window, scan_half_angle_deg
				))
				# 俯仰限界过滤（2026-12-30 用户定音）：选目标先按区间过——
				# 上限 ≤ 0° 的炮够不着天上飞的目标（AIR 层装配体），
				# 下限 ≥ 0° 的炮够不着地面目标（瞄准点恒低于炮眼）。
				# 锁了也打不出去的层，干脆不占炮口。
				var locked = module.get_state(&"turret_lock", null)
				if locked != null and is_instance_valid(locked):
					var flying: bool = locked.assembly.collision_layer == Types.LAYER_AIR
					if (flying and elev_max_deg <= 0.0) \
							or (not flying and elev_min_deg >= 0.0):
						module.set_state(&"turret_lock", null)
			aim = _locked_point(body, module)
		else:
			# ② 外部直塞目标（VisionAI 逐模块写）：看见谁塞谁，看不见塞 null。
			var ext = module.get_state(&"turret_target", null)
			if ext != null and is_instance_valid(ext):
				aim = ext.global_transform * ext.center_of_mass
		if not aim.is_finite():
			# 没目标：按巡逻速度慢慢转，扇形视野才会扫过场地
			if patrol_speed_deg != 0.0:
				var want := deg_to_rad(patrol_speed_deg)
				var pa: float = (want - body.angular_velocity) * 3.0
				body.apply_torque(clampf(pa, -max_alpha, max_alpha) * body.inertia)
			return
		var origin: Vector2 = body.global_transform * body.center_of_mass
		var to_aim := aim - origin
		if to_aim.length() > range_max or to_aim.length() < 1.0:
			return
		var err := 0.0
		if turret_mount:
			# 炮塔模块**不动**：模块没有本体变换，也没有会转的碰撞形状。
			# 这里只推进"画出来的炮管"朝向，命中判定永远落在底座多边形上。
			#
			# 零位取**炮座自己的世界旋转**，不是整车旋转（DESIGN §25.11 ⑦）：
			# 外装甲（炮基座）可以斜着贴，它的正向不是车头方向。用整车旋转当零位，
			# 画出来的炮管会和实际出膛方向差一个基座角——看着"打偏了"，其实只是渲染错。
			# 普通炮塔的局部旋转是 0，所以这一条对它们完全等价。
			var mount_xf: Transform2D = body.module_world_xform(module)
			var raw_want := angle_difference(mount_xf.get_rotation(), to_aim.angle())
			var cur: float = module.turret_vis
			var step: float = deg_to_rad(turret_rate_deg) * delta
			var err_m := angle_difference(cur, raw_want)
			var dv := clampf(err_m, -step, step)
			if absf(dv) > 0.0005:
				module.turret_vis = wrapf(cur + dv, -PI, PI)
				body.queue_redraw()
			err = err_m
		else:
			err = angle_difference(body.get_control_forward().angle(), to_aim.angle())
			var alpha: float = turn_kp * err - turn_kd * body.angular_velocity
			body.apply_torque(clampf(alpha, -max_alpha, max_alpha) * body.inertia)
		# V 键关掉近防塔：只停在扳机这一道，前面的锁/换弹/转向全部照跑
		if not enabled:
			return
		# 手动瞄（玩家鼠标）：**转到位不等于扣扳机**。扳机走玩家自己的 `fire` 轴，
		# 和直射炮同一条语义——鼠标点哪它转哪，按左键才打。
		if manual and not bool(body.module_axes(module)["fire"]):
			return
		if absf(err) > deg_to_rad(aim_tolerance_deg) \
				or float(module.get_state(&"turret_cd", 0.0)) > 0.0:
			return
		# 射速随损：与玩家武器同一条换算（满血系数 1.0 → 冷却不变）
		module.set_state(&"turret_cd", scaled_cooldown(module, fire_interval))
		# 开火有声：被这发子弹惊动的雷达，下一轮扫描可以隔着墙锁定
		if makes_noise:
			body.mark_noise()
		# 出膛点：炮塔模块只有底座，子弹从**模块中心**射出；炮管只是动画。
		# 非炮塔武器（固定安装）仍然沿模块前向的枪口偏移出膛。
		var xf: Transform2D = body.module_world_xform(module)
		var muzzle: Vector2 = body.module_world_position(module) \
			if turret_mount else xf * muzzle_offset
		var dir: Vector2 = (aim - muzzle).normalized()
		# 出膛眼高与平面相遇距离：不依赖弹种，提到决策前先算（与 Weapon 同一条）。
		var z0: float = muzzle_eye_z(body)
		var aim_dist: float = maxf((aim - muzzle).length(), 60.0)
		# 弹种（2026-12-23 用户定音）：对空/对地的切换依据是**预期拦截位置**
		# 的高度——相遇点在自身底盘眼之上 = 天顶瞄准 → 对空弹；在地面~底盘
		# 区间（同平面瞄自己的弹、末端低于底盘的弹、打在车前地面的弹）=
		# 俯视瞄准 → 对地弹。**不是**以弹已飞到自身边界准备撞击时的当前高度
		# 决策：瞄准永远指向地形（脚下/天顶方向），一开始很高的弹实际落点
		# 可能在车前地面，半路撞地析构根本到不了边界。决策遍先按对空弹参数
		# 估 t_fly（更快 → 相遇点更近，保守）。
		var proj = module.get_state(&"turret_proj", null)
		var shot_def = bullet_def
		var has_proj := projectile_only and is_instance_valid(proj)
		var proj_v3 := Vector3.ZERO
		if has_proj:
			proj_v3 = _obs_velocity(proj)
			# 层判定走 aa_mode flag（2026-12-30 用户定音）：检测方写、武器侧读。
			# 出膛前这一遍是判据的最高频刷新（同一份公式），aa_mode 决定瞄准
			# 剖面（对空/对地）；2026-12-31"一门炮一种弹"后不再换弹种。
			module.set_state(&"aa_mode", _threat_layer(body, proj))
		# 抛射：按水平距离解高低角，竖直初速交给弹体自己积分高度。
		# 高差进解算（2026-12-22 用户定）：发射点高度 = 车心地表 + 底盘身高，
		# 与 Howitzer 同一份 solve_lob——炮台隔墙炮击也吃增程/减程。
		# 解不出来（太远/太近）才落到下面的直射分支。
		if lob and bullet_def != null and bullet_def.grenade:
			var nature = body.nature
			var launch_z: float = TerrainRulesScript.height_at(nature, body.global_position) \
				+ TerrainRulesScript.chassis_eye(body.chassis)
			var h0: float = launch_z - TerrainRulesScript.height_at(nature, aim)
			var theta := Howitzer.solve_lob(bullet_speed, lob_gravity,
				(aim - muzzle).length(), h0, lob_min_elevation_deg, lob_max_elevation_deg)
			if theta > 0.0:
				var v_h: float = bullet_speed * cos(theta)
				var v_z: float = bullet_speed * sin(theta)
				# aim 剖面三参传 -1：曲射不走剖面，高度由抛物线自己积分
				#（信号 10 参必须齐——参数不齐 Godot 运行时报错，弹出不了膛）。
				body.bus.bullet_requested.emit(
					muzzle, dir, v_h, shot_def, bullet_faction, body.fire_ignore(module),
					v_z, -1.0, -1.0, -1.0, bullet_schedule, null
				)
				return
		dir = dir.rotated(deg_to_rad(randf_range(-spread_deg, spread_deg)))
		# 直射的瞄准高度剖面（2026-12-22 用户定；2026-12-23 补两种情况）：
		#   * 近防（projectile_only）：瞄准高度 = 来袭弹的**末端相遇高度**
		#     （两帧差分速度外推，曲射补 ½g·t²，扎地夹持到落点地表）。分两种：
		#       - **天顶瞄准**：相遇高度 > 出膛眼高 → 剖面爬升（对空弹）；
		#       - **俯视瞄准**：相遇高度在地面~底盘区间（含车前落地的弹）→
		#         剖面下扎（对地弹）——对地剖面同一机制，天然支持。
		#     弹种切换见上面的决策遍；拦截弹沿剖面走向相遇高度，
		#     与 Types.INTERCEPT_TOL 容差配合。
		#   * 普通炮塔：瞄准高度 = 目标点地表高（对地，仰角 ≤ 0）。
		# 3D 弹速沿剖面：水平分量 = bullet_speed·cos(仰角)。
		var z1: float = z0
		if has_proj:
			# 第二遍：用选定弹种参数精算相遇高度（决策遍的估值只用于选弹种）
			var shot_drag: float = ModuleDef.air_drag_of(shot_def, bullet_speed)
			var t_fly := fly_time(aim_dist, bullet_speed, shot_drag)
			var z_meet: float = proj.altitude + proj_v3.z * t_fly
			if proj.is_lob:
				z_meet -= 0.5 * proj.gravity * t_fly * t_fly
			# 预测扎进地表 = 目标等不到相遇就落地了：抬到落点地表高，
			# 拦截弹至少飞向落点，而不是沿下扎剖面提前撞地自爆。
			z1 = maxf(z_meet, TerrainRulesScript.height_at(body.nature, aim))
		else:
			z1 = TerrainRulesScript.height_at(body.nature, aim)
		# 俯仰限界（2026-12-30 用户定音）：直射/拦截剖面的隐含仰角出界就贴边。
		z1 = Weapon.clamp_elev_z1(z0, aim_dist, z1, elev_min_deg, elev_max_deg)
		var v_h: float = shot_vh(bullet_speed, z0, z1, aim_dist)
		body.bus.bullet_requested.emit(
			muzzle, dir, v_h, shot_def, bullet_faction, body.fire_ignore(module),
			0.0, z0, z1, aim_dist, bullet_schedule, null
		)


