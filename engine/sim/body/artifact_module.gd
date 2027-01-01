class_name ArtifactModule
extends RefCounted

## 模块实例（运行时）。模块不是节点：它没有本体变换，
## local_xform 是"相对所属装配体原点"的位置，真正移动的是 AssemblyBody。
## 打散/重组只改 local_xform 与归属，模块对象本身存活。

var uid := 0
var def: ModuleDef
var local_xform := Transform2D.IDENTITY
## 炮塔朝向（相对装配体，弧度）。**纯动画**：不写 `local_xform`、不参与碰撞，
## 命中判定永远是底座那块多边形。只有带炮管（`def.barrel_len > 0`）的模块才用。
var turret_vis := 0.0
var state := Types.State.ACTIVE
var hp := 0.0
## 出厂血量（性能随损的分母）。只在构造时写一次：
## 损伤只会把 hp 往下打，所以"当前 / 出厂"就是这块模块的完好度。
var hp_max := 0.0
## 残骸耐久（第二段血量），功能血量归零后才开始扣
var wreck_hp := 0.0
## 燃料余量（秒，满推口径）。只有带 Fuel 能力的模块（param_value(def, "fuel_seconds") > 0）才有意义。
## 存在模块实例上而不是能力上：油箱被打爆 = 这块模块的油跟着没了，
## 不需要任何"把油从能力里摘出来"的清理逻辑。
var fuel := 0.0
## 出处标签：这块模块是谁造的 / 这一发是谁打的（弹体归属用）。
## **它不是敌我识别**——IFF 只在核心上成立，见 `iff()`。
var faction := Types.Faction.NEUTRAL
var assembly = null
## 逻辑父指针（§16 唯一事实源，F4）：非核心指向它的逻辑父模块；核心为 null（无父）。
## 根判断 = is_core（核心即根）；无主游离体 = 非核心且 connected_by == null。
## 归属 / 导电 / 子树一律从这里上溯现算，不另存派生状态（owner 已删除，F4）。
## 核心不自引用（RefCounted 自引用会泄漏）。
var connected_by = null
## 连接图（邻接表）。对接时建立，只有模块被彻底打没才断开；
## 它是"割点"玩法的依据：打掉枢纽模块，分量会沿连接图分裂成几块。
var links: Array = []
## 模块实例的私有状态（冷却、开关、锁定目标等）。
## 能力对象挂在 ModuleDef 上、def 可以复用，所以任何"跟着这个模块走"的量
## 都必须存在这里，不能存在能力对象里，否则两个模块实例会串成一份。
var state_data: Dictionary = {}
## 端口的运行时语义/形态。generic 口在绑定源之前是未定型，绑定后继承源的语义与形态，
## 断链/换源时再退回 generic。这是**运行时状态**，绝不写回 ModuleDef——
## 定义可以被多个模块实例共享，写回去会串成一份。
var live_ports: Dictionary = {}
## 信号干扰（EMP）：0..1 的"干扰条"。没打满不生效，满条即 offline；
## 停火一段时间后按速率回落，归零才恢复。它是**临时**状态，不改 `state`——
## 所以残骸判定、割点分裂、配对关系这些结构性逻辑完全不受它影响。
var jam := 0.0
## 干扰条回落前的静默时间（秒）与回落速率（条/秒）
var jam_hold := 0.6
var jam_decay := 0.45
var _jam_quiet := 0.0
## 打满之后是否处于"停机"状态：**置位在打满那一刻，清位在干扰条归零那一刻**。
## 不能只看 `jam < 1.0`——那样一开始回落就立刻恢复，停机只持续静默期（0.6 秒），
## 与"干扰条降回 0 才恢复连接"这条规则不符。
var _jam_offline := false
## EMP 打满时的「去父」效果（C1′）：非核心模块被打满后 connected_by 临时写成 null，
## 该模块连同下游成为游离树根；归零不复原，触发 UpdateParent 自动认物理邻接父。
var emp_effect = null
## D12 目标锁：守方反推满后给该模块（连同子树）一个 k 秒定时锁。
## 锁期间不能被选作攻击目标；已在攻击中的自动取消。
## 锁是子树级的：判定时沿 connected_by 上溯，目标或其任一祖先被锁即拒绝。
## 锁带守方核心引用（引用失效时锁按时间照常到期，退化成普通锁）。
var hack_lock_remaining := 0.0
var hack_lock_core = null
## 隐身涂料 buff（补充设计第 10 条）：喷涂器打上的**永久**状态，没有倒计时。
## 唯一失效触发是血量：功能血量 ≤ 90% 即失效（与构造即检同一阈值）。
## 不挂事件——阈值是常量，读取时按血量现判（is_coated）；战场内血量不会回升
## （战术层无维修，§裁决③），所以「破防后需重涂」的语义由它自然成立。
var coated := false


## 喷涂：构造即检——残血（≤90%）模块涂了也立即失效，涂不出隐身。
## 返回是否真的涂上（调用方给反馈用）。
func apply_coating() -> bool:
	coated = hp_ratio() > 0.9
	return coated


## 涂料是否有效：flag × 血量阈值（第 9 条：功能血量 > 90% 涂料才有效）。
func is_coated() -> bool:
	return coated and hp_ratio() > 0.9


## EMP 去父的标记：非 null = 正被 EMP 去父（connected_by 已写成 null）。
## 析构不再复原 parent，交给 UpdateParent（重建逻辑树）自动认物理邻接父。
class EmpEffect:
	pass


## 打一发干扰：累加干扰条并重置静默计时（持续受击时不会回落）。
## 免疫是模块定义上的属性，在这里统一拦掉——不需要每个调用点各判一次。
func add_jam(x: float) -> void:
	if def.emp_immune or jam >= 1.0:
		return
	jam = minf(1.0, jam + x)
	if jam >= 1.0:
		_jam_offline = true
		# C1：打满即去父（写 null + 记原父）。只构造一次，持续受击不新建。
		if emp_effect == null:
			emp_effect = EmpEffect.new()
			connected_by = null
	_jam_quiet = jam_hold


## 每个物理帧推进一次干扰条。没受过干扰的模块不进这段逻辑。
func tick_jam(delta: float) -> void:
	if jam <= 0.0:
		_jam_offline = false
		_release_emp(true)
		return
	if _jam_quiet > 0.0:
		_jam_quiet = maxf(0.0, _jam_quiet - delta)
		return
	jam = maxf(0.0, jam - jam_decay * delta)
	if jam <= 0.0:
		_jam_offline = false
		_release_emp(true)


## 模块 DISABLED / DESTROYED：递归析构 buff（含 EmpEffect，不回放）。
func release_buffs() -> void:
	_release_emp(false)


## 归零 / 失效的统一出口。不复原原父（C1 修订）：保持 connected_by = null，
## 触发 UpdateParent（重建逻辑树）自动认物理邻接父；失效（disable/destroy）不触发。
func _release_emp(do_restore: bool) -> void:
	if emp_effect == null:
		return
	emp_effect = null
	if do_restore and is_instance_valid(assembly):
		assembly.refresh_links()


## 对接挂载时移除去父标记并清空干扰条：模块已被接管，不再受 EMP 停机影响，
## 立刻恢复 is_active（否则 owner_root 会被它自己的 is_active=false 拦断，误判成无主）。
func detach_emp_effect() -> void:
	emp_effect = null
	jam = 0.0
	_jam_offline = false
	_jam_quiet = 0.0


func _init(p_def: ModuleDef, p_uid: int) -> void:
	def = p_def
	uid = p_uid
	hp = p_def.hp
	hp_max = hp
	wreck_hp = p_def.hp_wreck if p_def.hp_wreck > 0.0 else p_def.hp * 2.0
	fuel = ModuleAbility.param_value(p_def, "fuel_seconds")


## 这块模块现在还出多少力（系数）。没开 `performance_scaling` 的模块恒为 1.0——
## 旧逻辑就是"活着满出力、死了不出力"，中间没有过渡。
##
## 谁该乘它：**一切按这块模块算的出力**——推进器乘额定推力，武器除冷却（降射速）。
## 谁不该乘它：结构量（装甲、质量、血量上限）不受损；那是材质的属性，不是出力。
func output_scale() -> float:
	return def.perf_scale_at(hp_ratio())


## 功能血量比例（0..1）。出厂血量未设置时按满血算，避免除零。
func hp_ratio() -> float:
	return clampf(hp / maxf(hp_max, 0.0001), 0.0, 1.0)


## 读私有状态，没有就用给定的默认值。
func get_state(key: StringName, fallback = null):
	return state_data.get(key, fallback)


func set_state(key: StringName, value) -> void:
	state_data[key] = value


## 「活着且在工作」总闸（2026-12-27 升格）：除了 state 与干扰条，还认
## **玩家的显式开关**（§25.18 halted_modules）。此前开关只让输入口读 0
## （`_port_value` 那一道），对干扰机这类**无输入口的常开件**关了等于没关——
## 现在关掉 = 整块模块停摆：不出力、不干扰、不 tick、不触发，但仍导电、
## 仍能被夺（结构性语义走 is_live，不看这里）。
func is_active() -> bool:
	if state != Types.State.ACTIVE or _jam_offline:
		return false
	var a = assembly
	if a != null and is_instance_valid(a) and a.module_halted(int(uid)):
		return false
	return true


## 导电在线（§16.2 conducts 用，2026-12-27 回归修复）：is_active 但**不认 halted**。
## is_active 升格认玩家的显式开关（§25.18）后，conducts 里的 is_active 被连带收紧——
## 关掉链路中段的模块（串行车体→干扰机→黑客里关干扰机）会把整棵逻辑树拦断，
## 被夺模块与下游黑客全部失根变「无写入者」，违背「关掉 = 停摆但**仍导电**」的定稿。
## 口径：state ACTIVE 且没被 EMP 打满；开关（halted）不参与导电。
func is_online() -> bool:
	return state == Types.State.ACTIVE and not _jam_offline


## 结构上是否活着：只认 state，**不认干扰条**。
## 配对判定、"有没有核"这类结构性语义必须走它——否则一次 EMP 就会把配对关系拆掉，
## 而干扰只是暂时的，关系不该被临时状态改写。
func is_live() -> bool:
	return state == Types.State.ACTIVE


func is_wreck() -> bool:
	return state == Types.State.WRECK


func has_active_core() -> bool:
	return def.is_core and is_live()


## 敌我识别（IFF）：**只有活着的核心模块带阵营**，其它模块一律中立。
## 用户 2026-12-19 定：全场能"认敌"的只有核心，所以无核装配体（纯无人机 / 散件 / 残骸）
## 谁都恨不起来。判"这台车是不是敌对"不在这里，在 `AssemblyBody.is_hostile_to()`——
## 那里按逻辑链路的根算，无线僚机会因此继承遥控端核心的 IFF。
func iff() -> int:
	return faction if def.is_core and is_live() else Types.Faction.NEUTRAL


func centroid_local() -> Vector2:
	return local_xform * AssemblyBody.polygon_centroid(def.polygon)


## 端口的运行时语义（没有运行时覆盖时回落到定义里的那个）。
func live_semantic(port_id: StringName, fallback: StringName) -> StringName:
	var e = live_ports.get(port_id)
	return e["semantic"] if e != null else fallback


## 端口的运行时形态（level / point / pulse）。
func live_shape(port_id: StringName, fallback: StringName) -> StringName:
	var e = live_ports.get(port_id)
	return e["shape"] if e != null else fallback


func set_live_port(port_id: StringName, semantic: StringName, shape: StringName) -> void:
	live_ports[port_id] = {"semantic": semantic, "shape": shape}


func clear_live_port(port_id: StringName) -> void:
	live_ports.erase(port_id)


# ---------------------------------------------------------------- 船体钩子（DESIGN §25.11）
#
# 下面四个默认实现就是"普通模块"的行为，只有 `HullArtifact` 会改写它们。
# 放在基类而不是到处写 `is HullArtifact`：调用点各判一次类型，等于把
# "墙变地板"这条规则散进物理、伤害、绘制三处，迟早有一处漏掉。

## 是否可通行（不出碰撞形状）。默认读定义的 `no_collision`。
## **形态是实例的、定义是共享的**，所以墙→地板的就地转化只能改写这里，
## 绝不能回写 `def.no_collision`——那份定义被所有同型号模块共用。
func is_passable() -> bool:
	return def.no_collision


## 结构伤害入口。返回 true = 这块模块自己结算完了，通用的两段血量不再执行。
## `kind` 取 `Types.DMG_KINETIC` / `Types.DMG_AREA`，只用于"吃不吃这类伤害"。
func absorb_structural_damage(_assembly, _amount: float, _kind: StringName) -> bool:
	return false


## 额外能力登记：[{ability, module}]。船体墙用它把 `Contain` 那件的能力代理出来，
## 所以能力求值时拿到的是**真件自己**（位置/朝向已同步到宿主，血量与冷却留在它身上）。
func proxy_abilities() -> Array:
	return []


## 外形代理：额外画出来的那一件（Contain）。默认没有。
func display_proxy():
	return null

