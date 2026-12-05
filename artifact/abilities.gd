class_name Abilities
extends RefCounted

## 具体能力实现。都只依赖传进来的 body 与 module，自身不持有外部引用，
## 所以模块被解除、重新对接、跨烘焙都不会让能力失效。


## 推进器也是一种能力：把模块自带的推进器规格登记给装配体。
## 装配体统一收集后再做混控与施力，这样"能推"和"能放技能"走同一套通道。
class Thruster extends ModuleAbility:
	var specs: Array = []

	func collect_thrusters(_body, _module) -> Array:
		return specs


## 往复震荡：不看任何输入，按自己的节律在某根轴上正负交替施力（一个周期净冲量为零，
## 所以它只是原地来回，不会把自己推走）。用来表达"还在挣扎"——
## 焊在你车上但没被制服的敌人会带着整车晃；它挂在核心模块上，
## 核心一被制服（模块不再活跃）这条能力自动停摆，不需要任何额外判断。
class Oscillate extends ModuleAbility:
	## 世界坐标下的施力轴。默认屏幕上下（±Y）
	var axis := Vector2.UP
	## 峰值力（一个周期内按正弦切换正负）
	var force := 1400.0
	## 一个完整来回的时长（秒）
	var period := 2.2
	var phase := 0.0

	func _init() -> void:
		self_driven = true

	func tick(body, _module, delta: float) -> void:
		phase = fposmod(phase + delta / maxf(period, 0.01), 1.0)
		var wave: float = sin(phase * TAU)
		body.apply_central_force(axis.normalized() * force * wave)


## 黑客模块的能力：只提供一个"反制强度"，不施力、不发射。
## 装配体里只要有它，被别人入侵时就多一层抵抗；把它打掉/打瘫，抵抗立刻变弱。
## 这是"有黑客模块的敌人"和"没有的敌人"之间唯一的区别来源——不是给装配体打类别标记。
class Hacker extends ModuleAbility:
	## 反制强度：叠在守方基础回拽之上（0.6 基础 + 0.8 = 满血时净推进为负，硬推必输）
	var power := 0.8

	func _init() -> void:
		# 它不是"吃你输入"的装置：焊进别人车里也照常为它的主人防守，
		# 所以必须放行，否则一被强制对接，敌人反而失去了反制能力。
		self_driven = true


## 捕获模块：唯一能**强制对接**（把有核装配体焊上来）的装置。
## 与 `Hacker` 分工不同——它不做远程入侵，只提供"硬接"的资格（DESIGN §16 D1）。
class Capture extends ModuleAbility:
	func _init() -> void:
		# 焊进别人车里也仍然是它主人的资格凭证，不参与任何输入
		self_driven = true


## 登舰 AI 的参数牌：行为在 `game._foe_boarding_step` 里（它才看得到场上所有装配体），
## 这个能力只说明"这台车会主动来焊你，并按 tap_hz 敲你的核心"。
## 之所以放在模块上而不是写死成敌人类型：把它打掉/打瘫，登舰行为就没了。
class BoardingAI extends ModuleAbility:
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
class Gait extends ModuleAbility:
	## 一个"蹬地—回落"周期的时长
	var period := 0.5
	## 脉冲峰值倍数（相位 0 时的推力放大）
	var peak := 2.4
	## 回落谷值倍数（相位接近 1 时的推力）
	var trough := 0.35
	## 只脉冲这些通道；转向用的差速通道保持平滑
	var pulsed_channels: Array = [ModuleDef.CH_FORWARD, ModuleDef.CH_STRAFE]
	## 0..1 的步态相位。松开按键时冻结在这里，下次按下接着走。
	var phase := 0.0

	func tick(body, _module, delta: float) -> void:
		if body == null or not body.controlled:
			return
		# 步态相位只看**这块模块自己的**平移轴
		var ax: Dictionary = body.module_axes(_module)
		# 只有真的在平移时才推进相位：停住时相位不动，等于"记住蹬到哪一步了"
		if absf(ax["throttle"]) > 0.05 or absf(ax["strafe"]) > 0.05:
			phase = fposmod(phase + delta / maxf(period, 0.01), 1.0)

	func thrust_multiplier(_body, _module, spec) -> float:
		if not pulsed_channels.has(spec.channel):
			return 1.0
		return lerpf(peak, trough, phase)


## 助推：按 R 沿车头方向给整车一个冲量。
class Boost extends ModuleAbility:
	var impulse := 1400.0
	var cooldown := 2.0

	func tick(body, module, delta: float) -> void:
		var left: float = maxf(0.0, float(module.get_state(&"boost_cd", 0.0)) - delta)
		module.set_state(&"boost_cd", left)

	func trigger(body, module, key: int) -> bool:
		if key != KEY_R or float(module.get_state(&"boost_cd", 0.0)) > 0.0:
			return false
		# 过质心的中心冲量：只改线速度，不额外制造力矩
		body.apply_central_impulse(body.get_control_forward() * impulse)
		module.set_state(&"boost_cd", cooldown)
		return true


## 强制悬浮：按 T 切换。开启期间整车抓地力按乘数下降，关掉即恢复。
class Hover extends ModuleAbility:
	var multiplier := 0.3

	func trigger(_body, module, key: int) -> bool:
		if key != KEY_T:
			return false
		module.set_state(&"hover", not bool(module.get_state(&"hover", false)))
		return true

	func grip_multiplier(_body, module) -> float:
		return multiplier if bool(module.get_state(&"hover", false)) else 1.0


## 手刹漂移：按住空格强制进入漂移，松开回到正常的双阈值判定。
## 只有在"尚未满足恢复条件"时按才有效——已经稳住的车按手刹不该原地甩尾。
## 这个能力挂在轮式底盘模块上，悬浮/坦克底盘没有它就按不出手刹。
class Handbrake extends ModuleAbility:
	func tick(body, _module, _delta: float) -> void:
		var f = body.input_frame
		var held: bool = f != null and f.handbrake
		body.force_drift = held and not body.drift_can_recover()


## 碾压：只有带这个能力的模块（履带之类）才有。
## 当"本模块的边缘"压住外部 Artifact，且整车速度方向正指向被压住的那一个，
## 就按间隔持续对它造成伤害。
## 与撞击伤害是两回事：碾压是**单方面**的，攻击方不承担任何伤害，也没有反作用力。
class Crush extends ModuleAbility:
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
			body.lifecycle.damage(target_asm, target, effective)


## 武器：模块上的枪。开火是能力，所以枪跟着模块走——
## 模块解除对接或被打瘫，武器就不在装配体的能力表里，自然停火，不需要额外开关。
## 弹种的全部物理参数（质量、装甲、血量、跳弹）都在 bullet_def 里，
## 武器只负责"多久打一发、打几颗、散多开"。
class Weapon extends ModuleAbility:
	var bullet_def: ModuleDef
	var cooldown := 0.14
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
	## 对空能力：只有声明了 can_aa 的武器才响应切换键，这是武器能力而不是通用功能。
	## aa 是"当前模式"，不是换弹：冷却、散布、弹速全部沿用，只换弹种平面。
	var can_aa := false
	var aa := false
	## 对空模式下使用的弹种。为空时切换只改状态、弹种不变（等于没接对空弹）。
	var bullet_def_aa: ModuleDef

	func _init(p_def: ModuleDef = null, p_cooldown := 0.14, p_speed := 950.0) -> void:
		bullet_def = p_def
		cooldown = p_cooldown
		bullet_speed = p_speed

	## X 切换对空/对地。没有 can_aa 的武器按了不响应，返回 false 让提示行说明原因。
	func trigger(_body, _module, key: int) -> bool:
		if key != KEY_X or not can_aa:
			return false
		aa = not aa
		return true

	## 当前模式实际打出去的弹种。
	func current_bullet() -> ModuleDef:
		if aa and bullet_def_aa != null:
			return bullet_def_aa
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
		var bdef: ModuleDef = current_bullet()
		if bdef == null or body.bus == null:
			return
		if not body.controlled:
			return
		# 扳机按**这块模块自己的写入者**读：夺取来的炮用的是夺取者的扳机
		if not bool(body.module_axes(module)["fire"]) or left > 0.0:
			return
		var xf: Transform2D = body.global_transform * module.local_xform
		var muzzle: Vector2 = xf * muzzle_offset
		var forward: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
		var faction := Types.Faction.NEUTRAL
		if body.controller_module != null:
			faction = body.controller_module.faction
		# 只有真的打出去了才进冷却、才算"开火有声"：
		# 榴弹炮在炮管前方没有目标时会拒绝发射（空放不该上膛）。
		if not _shoot(body, module, muzzle, forward, bdef, faction):
			return
		module.set_state(&"fire_cd", cooldown)
		# 开火有声：哨戒雷达靠这一条在噪声窗口内穿透掩体锁定
		body.mark_noise()

	## 发射动作，返回"这一发到底打出去没有"。
	## 默认沿炮口朝向打若干颗弹丸，并按弹丸动量反推载具；
	## 榴弹炮重写它，改成"沿炮管方向按装定距离解一条抛射弹道"。
	func _shoot(body, _module, muzzle: Vector2, forward: Vector2, bdef: ModuleDef, faction: int) -> bool:
		var recoil := Vector2.ZERO
		for i in pellets:
			var offset := 0.0
			if pellets > 1:
				offset = lerpf(-spread_deg, spread_deg, float(i) / float(pellets - 1))
			else:
				offset = randf_range(-spread_deg, spread_deg)
			var dir: Vector2 = forward.rotated(deg_to_rad(offset))
			body.bus.bullet_requested.emit(
				muzzle,
				dir,
				bullet_speed,
				bdef,
				faction,
				body,
				0.0
			)
			# 后坐力 = 弹丸带走动量的反作用。弹丸质量与出膛速度就是它的动量，
			# 这里在发射瞬间按同一份动量反向推回载具，所以后座量 = 冲量 / 载具质量，
			# 之后能滑多远由抓地力决定：轻且抓地小 → 被推飞，重或抓地大 → 几乎不动。
			recoil -= dir * bdef.mass * bullet_speed
		if recoil != Vector2.ZERO:
			# 枪口偏心施加，偏心时同时带出力矩；缓冲系统先削弱这份冲量。
			# 走 add_impulse 而不是直接 apply_impulse：摩擦的低速死区在本帧稍后会写速度，
			# 直接施加会被它吞掉（静止开火时后座完全不生效）。
			body.add_impulse(recoil / maxf(recoil_buffer, 0.001), muzzle)
		return true


## W-10 高抛榴弹炮：**只有榴弹模式**，没有对空/对地切换。
## 仰角不由玩家拧，按瞄准距离取高抛解 θ = 90° − ½·asin(g·d/v0²)：
## 打近处时 θ 接近 90°（几乎垂直抛上去，等得久，但一定能越过墙），
## 打远处时 θ 向 45° 收敛，够到 R_max = v0²/g 就再也没有解。
## d > v0²/g（够不着）或 θ 低于 min_elevation_deg 时，这一炮退化为加农炮式直射：
## 地面平面、没有高度——这就是"鼠标拉太远，榴弹自动退化成对地直射"。
class Howitzer extends Weapon:
	## 抛射重力：只参与弹体高度积分，不影响 2D 物理
	var gravity := Types.GRAVITY
	## 低于这个仰角就退化为直射。高抛解本身不会低于 45°，这条留给以后的低初速炮。
	var min_elevation_deg := 10.0
	## 退化直射时用的弹种：普通地面弹，没有高度
	var bullet_def_direct: ModuleDef

	func _init(p_def: ModuleDef = null, p_cooldown := 0.8, p_speed := 1000.0) -> void:
		super(p_def, p_cooldown, p_speed)

	## 解高抛仰角（弧度）。无解（够不着 / 低于最小仰角）返回 -1。
	## 纯函数，瞄准预览与真正开火共用同一份解，预览才不会骗人。
	func solve_elevation(dist: float) -> float:
		var v0 := bullet_speed
		if v0 <= 0.0 or gravity <= 0.0 or dist <= 0.0:
			return -1.0
		var ratio: float = gravity * dist / (v0 * v0)
		if ratio > 1.0:
			return -1.0
		var theta: float = PI * 0.5 - 0.5 * asin(ratio)
		if rad_to_deg(theta) < min_elevation_deg:
			return -1.0
		return theta

	## 高抛的最大射程：v0²/g
	func max_range() -> float:
		if gravity <= 0.0:
			return 0.0
		return bullet_speed * bullet_speed / gravity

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
		var theta: float = solve_elevation(dist)
		if theta < 0.0:
			# 退化直射：没有高度、地面平面，任何正常墙都会把它吃掉
			var flat: ModuleDef = bullet_def_direct if bullet_def_direct != null else bdef
			body.bus.bullet_requested.emit(muzzle, forward, bullet_speed, flat, faction, body, 0.0)
			body.add_impulse(-forward * flat.mass * bullet_speed / maxf(recoil_buffer, 0.001), muzzle)
			return true
		var v_h: float = bullet_speed * cos(theta)
		var v_z: float = bullet_speed * sin(theta)
		# 水平速度 = 恒定投影速度；竖直初速只交给弹体自己积分高度。
		# 后坐只用水平动量那一份：竖直那一份被地面/车体承担，不该额外推车。
		body.bus.bullet_requested.emit(muzzle, forward, v_h, bdef, faction, body, v_z)
		body.add_impulse(-forward * bdef.mass * v_h / maxf(recoil_buffer, 0.001), muzzle)
		return true

## 激光：开火期间维持一条伤害性 Nature，停止开火立刻析构。
## 光束本身不阻挡、不改摩擦，只是叠在地面上的一层伤害。
class Laser extends ModuleAbility:
	var dps := 140.0
	var length := 420.0
	var width := 10.0
	var muzzle_offset := Vector2(24.0, 0.0)
	## 开关：墙体能不能挡住激光。开=终点截断到墙的最近边，关=穿过墙
	var blocked_by_walls := true
	var _beam = null

	func tick(body, module, _delta: float) -> void:
		# 扳机同样按这块模块自己的写入者读
		var firing: bool = body.controlled and body.get_parent() != null \
			and bool(body.module_axes(module)["fire"])
		if not firing:
			_clear()
			return
		if _beam == null or not is_instance_valid(_beam):
			_beam = DamageNature.beam(body.get_parent(), dps, Vector2(length, width), body.lifecycle)
			_beam.owner_assembly = body
			_beam.source_body = body
			_beam.source_module = module
		var xf: Transform2D = body.global_transform * module.local_xform
		var muzzle: Vector2 = xf * muzzle_offset
		var forward: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
		var far := muzzle + forward * length
		if blocked_by_walls:
			var space: PhysicsDirectSpaceState2D = body.get_world_2d().direct_space_state
			var query := PhysicsRayQueryParameters2D.create(muzzle, far, Types.LAYER_NATURE)
			query.collide_with_areas = false
			var hit: Dictionary = space.intersect_ray(query)
			if not hit.is_empty():
				far = hit["position"]
		_beam.set_segment(muzzle, far, width)

	func _clear() -> void:
		if _beam != null and is_instance_valid(_beam):
			_beam.queue_free()
		_beam = null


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

	## 误差 → 舵量。与 MouseAim / Goto 同一套：死区外按比例给，贴近时给一个小的起步值。
	func _steer_to(body, aim: Vector2) -> float:
		var to_aim: Vector2 = aim - (body.global_transform * body.center_of_mass)
		if to_aim.length() < 1.0:
			return 0.0
		var err := angle_difference(body.get_control_forward().angle(), to_aim.angle())
		var mag := absf(err)
		if mag < deg_to_rad(deadzone_deg):
			return 0.0
		var v := clampf(
			inverse_lerp(deg_to_rad(deadzone_deg), deg_to_rad(full_deg), mag), 0.0, 1.0
		)
		return signf(err) * lerpf(min_output, 1.0, v)


## 鼠标瞄准转向：拿"质心 → 鼠标"的方向与车头朝向的夹角当误差，输出到 steer。
## 它不是"指哪打哪"：转向仍受整车角速度上限约束，这里只是把误差换算成舵量，
## 误差大时满舵、接近对齐时按比例收小，并带死区防止在目标附近来回抖。
## 两个输出口一正一反（cw 正、ccw 负），与手动摇杆的接线方式保持一致。
class MouseAim extends ModuleAbility:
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

	func output_value(body, module, port_id: StringName) -> float:
		if port_id != pos_port and port_id != neg_port:
			return 0.0
		var origin: Vector2 = body.global_transform * body.center_of_mass
		# 先走信号链（可能是鼠标，也可能被雷达锁定点接管），再退到注入点与真实鼠标
		var aim: Vector2 = body.point_value(module, aim_port)
		if not aim.is_finite():
			aim = aim_override if aim_override.is_finite() else body.get_global_mouse_position()
		var to_aim := aim - origin
		if to_aim.length() < 1.0:
			return 0.0
		var err := angle_difference(body.get_control_forward().angle(), to_aim.angle())
		var mag := absf(err)
		if mag < deg_to_rad(deadzone_deg):
			return 0.0
		var v := clampf(
			inverse_lerp(deg_to_rad(deadzone_deg), deg_to_rad(full_deg), mag), 0.0, 1.0
		)
		v = lerpf(min_output, 1.0, v)
		var s := signf(err) * v
		# D 项：正在朝目标方向转就收油，转过冲时反向收。
		# 误差为正（要逆时针）而 ω 也为正（正在逆时针）时，减掉一部分舵量——正是阻尼。
		if damping > 0.0:
			s -= body.angular_velocity * damping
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
	var aim_port: StringName = &"aim"
	var target_port: StringName = &"target"
	## "锁定即开火"的输出口：锁着给 1、解锁给 0。武器 trigger 接上它就是自动炮台
	var fire_port: StringName = &"locked"
	## 锁定的是**模块**，不是装配体：目标被解除对接或单独打没时判定更准
	var locked_module = null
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
	var _last_v := Vector2.INF
	var _accel := Vector2.ZERO
	var _accel_frame := -1
	var _accel_mod = null

	## 每帧只采样一次（同一个雷达一帧内可能被求值多次）
	func _accel_of(asm, mod) -> Vector2:
		var f := Engine.get_physics_frames()
		if mod == _accel_mod and f == _accel_frame:
			return _accel
		var dt := 0.0
		if _accel_mod == mod and _last_v.is_finite() and _accel_frame >= 0:
			dt = float(f - _accel_frame) / float(Engine.physics_ticks_per_second)
		_accel = Vector2.ZERO
		if dt > 0.0:
			_accel = ((asm.linear_velocity - _last_v) / dt).limit_length(max_lead_accel)
		_last_v = asm.linear_velocity
		_accel_frame = f
		_accel_mod = mod
		return _accel
	## 迭代次数：加了提前量之后距离会变，距离又决定飞行时间，迭代两次足够收敛
	var lead_iterations := 2

	## 自动扫描（哨戒雷达）：不靠点击，按间隔在半径内找最近的敌方模块。
	## 只扫敌方、只扫受控装配体，并要求视线通畅；目标刚开过火时忽略视线（枪声暴露）。
	var auto_scan := false
	var scan_radius := 480.0
	var scan_interval := 0.35
	var noise_window := 2.0
	var _scan_cd := 0.0

	func tick(body, module, delta: float) -> void:
		if not auto_scan:
			return
		_scan_cd = maxf(_scan_cd - delta, 0.0)
		if _scan_cd > 0.0:
			return
		_scan_cd = scan_interval
		locked_module = Radar.scan_for(body, module.faction, scan_radius, noise_window)

	## 扫描本体：按形状查询找候选，再用射线看墙。
	## 抽成静态函数，是为了让"集成在炮台里"的探测复用同一套判定，
	## 而不是给炮台再写一份视野逻辑。
	## half_angle_deg = 180 表示全向；小于 180 时只认朝向内的目标（扇形）。
	static func scan_for(body, faction: int, radius: float, noise_window: float, half_angle_deg: float = 180.0):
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
			for m in asm.modules:
				if not m.is_active() or m.faction == faction:
					continue
				var p: Vector2 = asm.global_transform * m.centroid_local()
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
					var ray := PhysicsRayQueryParameters2D.create(origin, p, Types.LAYER_NATURE)
					if not space.intersect_ray(ray).is_empty():
						continue
				best = m
				best_d = d
		return best

	func is_locked() -> bool:
		return is_instance_valid(locked_module) and locked_module.state != Types.State.DESTROYED

	## 只表达开火许可，不碰武器冷却：打多快仍由枪自己决定。
	## 目标失核（失控）就跟输出点一样当作解锁，避免对着残骸一直扫。
	func output_value(body, _module, port_id: StringName) -> float:
		if port_id != fire_port:
			return 0.0
		if locked_module != null and not _valid(body):
			locked_module = null
		return 1.0 if locked_module != null else 0.0

	func output_point(body, module, port_id: StringName) -> Vector2:
		if port_id != target_port:
			return Vector2.INF
		# 目标失效自动解锁：被打没、被拆下车、或所在装配体失控
		if locked_module != null and not _valid(body):
			locked_module = null
		if locked_module != null:
			var asm = locked_module.assembly
			var p: Vector2 = asm.global_transform * locked_module.centroid_local()
			if lead:
				p = _lead_point(body, module, asm, p)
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

	func _valid(body) -> bool:
		if not is_instance_valid(locked_module):
			return false
		if locked_module.state == Types.State.DESTROYED:
			return false
		var asm = locked_module.assembly
		if not is_instance_valid(asm) or asm == body:
			return false
		return asm.controlled

	## 点敌人锁定、点空白（或点到自己）解锁。返回 true 表示这次点击归雷达处理。
	func on_click(body, _module, hit) -> bool:
		if hit != null and is_instance_valid(hit):
			var asm = hit.assembly
			if is_instance_valid(asm) and asm != body:
				locked_module = hit
				return true
		locked_module = null
		return true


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
	## 发射后生成的弹体定义
	var launched_def: ModuleDef
	## 弹体从 0 速起步、恒定加速
	var accel := 1600.0
	var max_speed := 900.0
	## 转向速率（rad/s）。给太快会绕着目标打转
	var turn_rate := 6.0


## 导弹（飞行态）：弹道体上的制导。
## 它就是一颗特殊子弹——从 0 速开始一直加速，每帧把速度方向往目标拧，
## 伤害完全走 ImpactRules，和普通子弹没有任何区别。
class Homing extends ModuleAbility:
	var target_module = null
	var accel := 1600.0
	var max_speed := 900.0
	var turn_rate := 6.0

	func tick(body, _module, delta: float) -> void:
		if body == null:
			return
		var v: Vector2 = body.linear_velocity
		var speed := v.length()
		var dir: Vector2 = v.normalized() if speed > 1.0 else body.get_control_forward()
		var tp := target_point()
		if tp.is_finite():
			var want: Vector2 = (tp - body.global_position).normalized()
			var max_turn := turn_rate * delta
			dir = dir.rotated(clampf(angle_difference(dir.angle(), want.angle()), -max_turn, max_turn))
		speed = minf(speed + accel * delta, max_speed)
		body.linear_velocity = dir * speed
		# 弹体朝向跟着速度走，纯外观：单模块刚体没有内部力矩，不影响飞行
		body.rotation = dir.angle()

	## 目标点：目标被打没、所在装配体失控或已被释放时返回 INF（导弹改直飞）
	func target_point() -> Vector2:
		if not is_instance_valid(target_module):
			return Vector2.INF
		var asm = target_module.assembly
		if not is_instance_valid(asm) or not asm.controlled:
			return Vector2.INF
		return asm.global_transform * target_module.centroid_local()


## 无线链路：一组"透明管道"槽，不是特例。
## tx[k] 是本端输入（单源，源必须在本刚体上），rx[k] 是输出（值 = 对端 tx[k]）。
## 槽本身声明 generic；绑定源之后语义与形态都继承源，断链退回 generic。
## 传输固定延迟 1 帧：写方打"本物理帧"的戳，读方只接受严格早于当前帧的戳，
## 所以结果与两个刚体的遍历顺序无关。
class Wireless extends ModuleAbility:
	func tick(body, module, _delta: float) -> void:
		if body == null or module == null:
			return
		var slots := _slots(module)
		var peer = module.get_state(&"peer", null)
		var live: bool = _link_live(body, module, peer)
		var frame := int(Engine.get_physics_frames())
		# 可用槽数 = min(本端, 对端)：多出来的槽在两端都无效，面板标"受对端限制"
		var shared: int = mini(slots.size(), peer.def.bank_size) if live else 0
		for k in slots.size():
			var s: Dictionary = slots[k]
			var tx_id := StringName("tx%d" % k)
			# 本端绑定是本地事实：即使链路没连/对端槽数不够，面板也要能看出这个槽接了什么。
			var src := _tx_source(body, module, k)
			if src.is_empty():
				s["semantic"] = &"generic"
				s["shape"] = &"generic"
				module.clear_live_port(tx_id)
				if k < shared:
					_write_peer(peer, k, &"generic", &"generic", null, frame)
			else:
				s["semantic"] = src["semantic"]
				s["shape"] = src["shape"]
				module.set_live_port(tx_id, src["semantic"], src["shape"])
				if k < shared:
					var value = null
					if src["shape"] == &"point":
						value = body.output_point_of(module, src["src"], src["semantic"])
					else:
						value = body.output_value_of(src["src"], src["semantic"])
					_write_peer(peer, k, src["semantic"], src["shape"], value, frame)

			var rx_id := StringName("rx%d" % k)
			if k < shared:
				# 只接受上一物理帧（或更早）写入的值——这就是固定 1 帧延迟。
				# 之所以要留一份 prev：写方可能在本刚体之前 tick，当前帧的写已经覆盖了 pending，
				# 若只看 pending 会因为"戳 == 当前帧"而永久读不到上一帧的值。
				var fresh := int(s["pending_stamp"])
				if fresh < frame:
					s["rx_value"] = s["pending"]
				elif int(s["prev_stamp"]) < frame:
					s["rx_value"] = s["prev"]
				if s["rx_semantic"] != &"generic" and s["rx_shape"] != &"generic":
					module.set_live_port(rx_id, s["rx_semantic"], s["rx_shape"])
				else:
					module.clear_live_port(rx_id)
					s["rx_value"] = null
			else:
				module.clear_live_port(rx_id)
				s["rx_semantic"] = &"generic"
				s["rx_shape"] = &"generic"
				s["rx_value"] = null

	## 本端 tx[k] 绑定的源。源必须在本刚体上，且不能是另一块无线模块——
	## 槽只允许一跳，禁止把链路当交换机接力。
	func _tx_source(body, module, k: int) -> Dictionary:
		var ov = body.get_signal_override(module, StringName("tx%d" % k))
		if ov == null:
			return {}
		var src = ov["module"]
		if not is_instance_valid(src) or not body.modules.has(src) or not src.is_active():
			return {}
		if src.def.bank_size > 0:
			return {}
		var semantic: StringName = ov["semantic"]
		for q in src.def.output_ports:
			if body.port_semantic(src, q) != semantic:
				continue
			var shape: StringName = body.port_shape(src, q)
			if shape == &"generic":
				continue
			return {"src": src, "semantic": semantic, "shape": shape}
		return {}

	## 链路是否成立：对端模块还在、两端不是同一刚体、没有超距，
	## 且**只有一端有活跃核心**——有核的那端是根，另一端被这条链驱动。
	## 根一死（或另一端突然长出核心）当场失效，不需要清理代码。
	func _link_live(body, module, peer) -> bool:
		if not is_instance_valid(peer) or not peer.is_active():
			return false
		var other = peer.assembly
		if other == null or other == body:
			return false
		if not body.wireless_in_range(module, peer):
			return false
		return body.has_active_core() != other.has_active_core()

	## 槽的运行时状态。存在模块实例上（不是 ModuleDef），所以定义可以复用。
	func _slots(module) -> Array:
		var s = module.get_state(&"wl_slots", null)
		if s == null:
			s = []
			for _i in module.def.bank_size:
				s.append({
					"semantic": &"generic", "shape": &"generic",
					"rx_semantic": &"generic", "rx_shape": &"generic",
					"rx_value": null,
					"pending": null, "pending_stamp": -1,
					"prev": null, "prev_stamp": -1,
				})
			module.set_state(&"wl_slots", s)
		return s

	## 把本端这一帧的值写进对端的同号槽。只写"待读"缓冲，读方下一帧才接受。
	func _write_peer(peer, k: int, semantic: StringName, shape: StringName, value, frame: int) -> void:
		var ps := _slots(peer)
		if k >= ps.size():
			return
		# 同一帧内只把上一帧的写挪进 prev，避免本例被同帧覆盖后彻底读不到
		if int(ps[k]["pending_stamp"]) != frame:
			ps[k]["prev"] = ps[k]["pending"]
			ps[k]["prev_stamp"] = ps[k]["pending_stamp"]
		ps[k]["rx_semantic"] = semantic
		ps[k]["rx_shape"] = shape
		ps[k]["pending"] = value
		ps[k]["pending_stamp"] = frame

	func output_value(_body, module, port_id: StringName) -> float:
		var k := _port_index(port_id, "rx")
		if k < 0 or module.live_shape(port_id, &"generic") != &"level":
			return 0.0
		var slots := _slots(module)
		if k >= slots.size() or slots[k]["rx_value"] == null:
			return 0.0
		return float(slots[k]["rx_value"])

	func output_point(_body, module, port_id: StringName) -> Vector2:
		var k := _port_index(port_id, "rx")
		if k < 0 or module.live_shape(port_id, &"generic") != &"point":
			return Vector2.INF
		var slots := _slots(module)
		if k >= slots.size():
			return Vector2.INF
		var v = slots[k]["rx_value"]
		if v is Vector2 and v.is_finite():
			return v
		return Vector2.INF

	## 从端口 id 里取槽号（"rx0" → 0，"tx2" → 2）。不认识的 id 返回 -1。
	func _port_index(port_id: StringName, prefix: String) -> int:
		var s := String(port_id)
		if not s.begins_with(prefix):
			return -1
		var rest := s.substr(prefix.length())
		return int(rest) if rest.is_valid_int() else -1


## 位姿伺服：把"相对宿主的位姿"变成持续的力与力矩。
## 目标位姿只有三个数：方位角（相对宿主朝向）、距宿主表面的偏移、自身相对姿态角。
## 目标系的位姿**只从信号来**（pos / fwd 两个 point 口），不读对端刚体的位置与运动状态；
## 速度、加速度由本能力对信号做差分，快照也存在能力里。没有信号（链路断）时完全不出力。
## 宿主外形（surface_radius）仍读对端模块多边形——那是几何，不是位姿。
## 它不推进、不导航，也不改宿主——每帧朝目标点施力，所以碰撞冲量仍然能把它撞歪，
## 只是下一帧又被拉回来。
class PoseServo extends ModuleAbility:
	## 输入口：目标质心世界坐标 / 朝向单位向量
	var pos_port: StringName = &"pos"
	var fwd_port: StringName = &"fwd"
	## 方位角（度）：0 = 宿主正前方（+X），正值往宿主 +Y 方向偏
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

	## 信号差分快照（每能力一份）：链路只给位姿，不给速度/加速度。
	var _samples := 0
	var _prev_pos := Vector2.ZERO
	var _prev_rot := 0.0
	var _prev_v := Vector2.ZERO
	var _prev_w := 0.0
	var _host_v := Vector2.ZERO
	var _host_a := Vector2.ZERO
	var _host_w := 0.0
	var _host_alpha := 0.0
	## 链路固定 1 帧延迟 + 双缓冲一拍：用速度把目标前推两帧，消掉固有滞后
	var predict_frames := 2.0
	## 最近一次的目标点与位置误差（探针/调试用）
	var last_target := Vector2.INF
	var last_error := INF
	## 最近一次位置环输出（已被 max_accel 截断；探针用它看是否饱和）
	var last_a_cmd := Vector2.ZERO
	## bearing 自身的角速度/角加速度：策略改 bearing 时，目标点会切向移动，必须前馈
	var _bearing_prev := 0.0
	var _bearing_rate := 0.0
	var _bearing_accel := 0.0
	var _bearing_prev_rate := 0.0
	var _bearing_samples := 0
	## 外壳半径自身的径向速度/加速度：绕不规则外形时目标会内外起伏，也要前馈
	var _gap_prev := 0.0
	var _gap_rate := 0.0
	var _gap_accel := 0.0
	var _gap_prev_rate := 0.0
	var _gap_samples := 0

	func tick(body, module, delta: float) -> void:
		if body == null or module == null:
			return
		if not body.has_control_source():
			_reset_snapshot()
			return
		var host = body.remote_host
		if host == null or not is_instance_valid(host) or host == body:
			_reset_snapshot()
			return
		var host_pos: Vector2 = body.point_value(module, pos_port)
		var fwd: Vector2 = body.point_value(module, fwd_port)
		if not host_pos.is_finite() or not fwd.is_finite() or fwd.length() < 0.5:
			_reset_snapshot()
			return
		var rot := fwd.angle()
		_update_snapshot(host_pos, rot, delta)
		_update_bearing(delta)
		# 信号带 1 帧延迟：按当前速度把目标位姿前推，补偿链路固有滞后
		var dt := maxf(delta, 0.0001)
		var pos_now := host_pos + _host_v * dt * predict_frames
		var rot_now := rot + _host_w * dt * predict_frames

		var theta: float = rot_now + deg_to_rad(bearing_deg)
		var gap: float = surface_radius(host, theta, rot_now) \
			+ module_radius(module) + surface_offset
		var dir: Vector2 = Vector2.from_angle(theta)
		_update_gap(gap, delta)
		var target: Vector2 = pos_now + dir * gap
		var r: Vector2 = target - pos_now
		# 目标点锁在宿主上，所以它自身的速度与加速度都是前馈项。
		# bearing 被策略改变时，目标还会绕质心切向移动——orbital 角速度一起算进去。
		var w_total: float = _host_w + _bearing_rate
		var v_target: Vector2 = _host_v + spin(r, w_total) + dir * _gap_rate
		var a_target: Vector2 = _host_a \
			+ spin(r, _host_alpha + _bearing_accel) \
			- r * w_total * w_total \
			+ dir * _gap_accel
		var self_com: Vector2 = body.global_transform * body.center_of_mass
		var a_cmd: Vector2 = a_target \
			+ (target - self_com) * kp \
			+ (v_target - body.linear_velocity) * kd
		a_cmd = a_cmd.limit_length(max_accel)
		last_a_cmd = a_cmd
		body.apply_central_force(a_cmd * body.mass)
		last_target = target
		last_error = (target - self_com).length()

		# 姿态：只对齐"宿主朝向 + spin"，不跟随方位角，否则侧面部件会歪着挂
		var spin_target: float = rot_now + deg_to_rad(spin_deg)
		var err: float = wrapf(spin_target - body.rotation, -PI, PI)
		var alpha: float = k_theta * err + k_omega * (_host_w - body.angular_velocity)
		alpha = clampf(alpha, -max_alpha, max_alpha)
		body.apply_torque(alpha * body.inertia)

	func _reset_snapshot() -> void:
		_samples = 0
		_host_v = Vector2.ZERO
		_host_a = Vector2.ZERO
		_host_w = 0.0
		_host_alpha = 0.0
		_bearing_samples = 0
		_bearing_rate = 0.0
		_bearing_accel = 0.0
		_bearing_prev_rate = 0.0
		_gap_samples = 0
		_gap_rate = 0.0
		_gap_accel = 0.0
		_gap_prev_rate = 0.0
		last_target = Vector2.INF
		last_error = INF

	## 信号只给位姿：速度、加速度靠连续采样差分。
	## 链路本身有 1 帧延迟，所以前馈天然晚一帧；一阶低通压住二阶差分的噪声。
	## 第一个采样只建立基准，第二个采样只差分出速度，第三个起才算加速度——
	## 否则"刚连上时宿主正在高速移动"会被算成一次巨大加速度，直接把浮动件弹飞。
	func _update_snapshot(pos: Vector2, rot: float, delta: float) -> void:
		var dt := maxf(delta, 0.0001)
		if _samples == 0:
			_samples = 1
			_prev_pos = pos
			_prev_rot = rot
			return
		var raw_v := (pos - _prev_pos) / dt
		var raw_w := wrapf(rot - _prev_rot, -PI, PI) / dt
		if _samples == 1:
			_samples = 2
			_host_v = raw_v
			_host_w = raw_w
			_host_a = Vector2.ZERO
			_host_alpha = 0.0
		else:
			_samples = 3
			# 位置/朝向信号是精确值，速度直接差分，不再低通（低通会额外加一帧滞后）
			_host_v = raw_v
			_host_w = raw_w
			_host_a = _host_a.lerp((raw_v - _prev_v) / dt, 0.35)
			_host_alpha = lerpf(_host_alpha, (raw_w - _prev_w) / dt, 0.35)
		_prev_pos = pos
		_prev_rot = rot
		_prev_v = raw_v
		_prev_w = raw_w

	## bearing 的变化率：策略（W5）每帧改 bearing，目标点切向速度由此而来。
	## 伺服不需要知道是谁在改 bearing，只对"我的方位角在变"做前馈。
	func _update_bearing(delta: float) -> void:
		var b := deg_to_rad(bearing_deg)
		var dt := maxf(delta, 0.0001)
		if _bearing_samples == 0:
			_bearing_samples = 1
			_bearing_prev = b
			return
		var raw := wrapf(b - _bearing_prev, -PI, PI) / dt
		if _bearing_samples == 1:
			_bearing_samples = 2
			_bearing_rate = raw
			_bearing_accel = 0.0
		elif _bearing_samples == 2:
			_bearing_samples = 3
			_bearing_rate = raw
			_bearing_accel = 0.0
		else:
			_bearing_accel = (raw - _bearing_rate) / dt
			_bearing_rate = raw
		_bearing_prev = b

	## 目标半径的径向变化：绕矩形/机甲这种不规则外形时，半径会随方位角起伏。
	## 只做切向前馈不够——半径突变时目标点会径向跳动，必须把这部分速度也补上。
	func _update_gap(gap: float, delta: float) -> void:
		var dt := maxf(delta, 0.0001)
		if _gap_samples == 0:
			_gap_samples = 1
			_gap_prev = gap
			return
		var raw := (gap - _gap_prev) / dt
		if _gap_samples <= 2:
			_gap_samples += 1
			_gap_rate = raw
			_gap_accel = 0.0
		else:
			_gap_accel = (raw - _gap_rate) / dt
			_gap_rate = raw
		_gap_prev = gap

	## ω × r 的二维写法（逆时针为正）
	static func spin(r: Vector2, w: float) -> Vector2:
		return Vector2(-w * r.y, w * r.x)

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
	## 正 = 绕宿主逆时针（屏幕上看是向左转）
	var rate_deg := 40.0

	func tick(body, _module, _delta: float) -> void:
		if body == null:
			return
		for e in body.abilities:
			var a = e["ability"]
			if a is PoseServo:
				a.bearing_deg = wrapf(a.bearing_deg + rate_deg * _delta, -180.0, 180.0)


## 实体盾滑轨（场景 16）：盾是**独立刚体**，由伺服按"宿主的两个位姿"来回摆。
## 倾角固定、只有沿盾线的位移在变，所以不需要旋转伺服，也不用做关节——
## 开态在两侧护侧翼，闭态沿各自的斜线滑到前方合拢成尖顶（`/□\` → `∧`）。
## 原型直接拿宿主引用算目标位姿；正式版应把 pos/fwd 走无线链路，和浮动件同一套。
class ShieldRail extends ModuleAbility:
	var host = null
	## 宿主局部坐标下的盾心：slide = 0 是开态，slide = 1 是闭态
	var open_offset := Vector2.ZERO
	var closed_offset := Vector2.ZERO
	## 自身相对宿主的固定倾角（度）。两块盾取相反符号，合拢后自然成尖顶
	var tilt_deg := 0.0
	## 滑移进度 0..1 与目标；按键只改 slide_target
	var slide := 0.0
	var slide_target := 0.0
	## 每秒滑移进度：3.0 ≈ 0.33 秒走完全程
	var slide_rate := 3.0
	var kp := 260.0
	var kd := 40.0
	var max_accel := 22000.0
	var k_theta := 160.0
	var k_omega := 30.0
	var max_alpha := 120.0
	## 探针/调试用
	var last_target := Vector2.INF
	var last_error := INF

	func tick(body, _module, delta: float) -> void:
		if body == null or host == null or not is_instance_valid(host):
			return
		slide = move_toward(slide, slide_target, slide_rate * delta)
		var hx: Transform2D = host.global_transform
		var target: Vector2 = hx * open_offset.lerp(closed_offset, slide)
		var target_rot: float = host.rotation + deg_to_rad(tilt_deg)
		var self_com: Vector2 = body.global_transform * body.center_of_mass
		var host_com: Vector2 = hx * host.center_of_mass
		# 目标点锁在宿主上：它的速度 = 宿主质心速度 + ω × r
		var r: Vector2 = target - host_com
		var w: float = host.angular_velocity
		var v_target: Vector2 = host.linear_velocity + Vector2(-w * r.y, w * r.x)
		var a_cmd: Vector2 = (target - self_com) * kp + (v_target - body.linear_velocity) * kd
		a_cmd = a_cmd.limit_length(max_accel)
		body.apply_central_force(a_cmd * body.mass)
		last_target = target
		last_error = (target - self_com).length()
		# 姿态：保持固定倾角，不跟着滑移方向转
		var err: float = wrapf(target_rot - body.rotation, -PI, PI)
		var alpha: float = k_theta * err + k_omega * (host.angular_velocity - body.angular_velocity)
		alpha = clampf(alpha, -max_alpha, max_alpha)
		body.apply_torque(alpha * body.inertia)


## 铰接臂（场景 23）：可动部件是**独立刚体**，由宿主身上的一个铰链角摆着走。
## 与盾同一种机制（目标位姿 + 伺服力），差别只在目标位姿的算法：
## 盾是沿一条固定斜线平移，臂是绕挂载点转一段圆弧。
## 不做关节：Godot 2D 没有焊接关节，多刚体会软、抖、穿模（DESIGN §H 的结论），
## 这里仍然是"给目标位姿，让伺服自己出力"，只是把目标从直线换成圆弧。
## 力不回传：冲击先由伺服吸收，吸不完才推动臂、去撞谁算谁的（与盾同一套取舍）。
class HingeArm extends ModuleAbility:
	## 宿主装配体。原型直接拿引用；正式版应把这个位姿走 pos/fwd 无线链路。
	var host = null
	## 挂载点（宿主局部坐标）= 铰链位置
	var mount := Vector2(34.0, 0.0)
	## 铰链角：0° = 顺宿主车头伸出，+90° = 转到宿主右侧
	var angle_deg := 0.0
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
	## 探针/调试用：本帧的目标点与跟靶误差
	var last_target := Vector2.INF
	var last_error := INF

	func tick(body, _module, delta: float) -> void:
		if body == null or host == null or not is_instance_valid(host):
			return
		# 角先动，目标点由角算出来：摆的是"指令"，不是位置
		angle_deg = move_toward(angle_deg, angle_target, rate_deg * delta)
		var hx: Transform2D = host.global_transform
		var pivot: Vector2 = hx * mount
		var ang: float = hx.get_rotation() + deg_to_rad(angle_deg)
		var target: Vector2 = pivot + Vector2.RIGHT.rotated(ang) * reach
		var self_com: Vector2 = body.global_transform * body.center_of_mass
		var host_com: Vector2 = hx * host.center_of_mass
		# 目标点锁在宿主上：它的速度 = 宿主质心速度 + ω × r（r 从宿主质心量到目标点）
		var r: Vector2 = target - host_com
		var w: float = host.angular_velocity
		var v_target: Vector2 = host.linear_velocity + Vector2(-w * r.y, w * r.x)
		# 再叠一层"摆臂自身"的切向速度：目标点绕铰链转，速度 = ω_摆 × reach。
		# 不补这一项时，纯 P 控制器要靠稳定误差去撑速度（e = kd·v/kp），
		# 225°/s 摆臂会稳定落后 22px，看起来像"臂被甩在后面"。
		var w_swing: float = deg_to_rad(rate_deg) * signf(angle_target - angle_deg)
		var radial: Vector2 = target - pivot
		v_target += Vector2(-radial.y, radial.x) * w_swing
		var a_cmd: Vector2 = (target - self_com) * kp + (v_target - body.linear_velocity) * kd
		a_cmd = a_cmd.limit_length(max_accel)
		body.apply_central_force(a_cmd * body.mass)
		last_target = target
		last_error = (target - self_com).length()
		# 姿态：臂始终顺着铰链角指向，不额外加扭转
		var err: float = wrapf(ang - body.rotation, -PI, PI)
		var alpha: float = k_theta * err + k_omega * (w - body.angular_velocity)
		alpha = clampf(alpha, -max_alpha, max_alpha)
		body.apply_torque(alpha * body.inertia)


## 敌方炮台：不读输入，自己锁着目标开火。
## 武器走的是 input_frame.fire，无人驾驶的炮台永远按不了扳机，所以这里直接发弹。
## use_radar = true 时不再接受外部直塞目标，而是自己按哨戒雷达扫描：
## 看不见（超距/被墙挡）就不转向也不开火，开过火的目标会凭枪声暴露。
class TurretAI extends ModuleAbility:
	var target = null
	var bullet_def: ModuleDef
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
	var _cd := 1.5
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
	## 近防模式：不扫雷达（不看阵营、不看视野），只抓飞行中的 grenade 弹体。
	## 和 lob 是两种完全不同的用法：lob 打人，projectile_only 打弹。
	var projectile_only := false
	## 炮塔模式：只转自己的模块，不动整车。姿态留给玩家瞄轴向武器。
	var turret_mount := false
	var turret_rate_deg := 540.0
	## 自动换平面：目标高度超过这个值就用对空弹，落回地面就用对地弹。
	## 近防塔不需要玩家按 X——它自己按目标高度切。
	var bullet_def_air = null
	var air_threshold := 60.0
	## 近防模式锁定的是"装配体"而不是模块：弹体血量归零后模块会从列表里消失，
	## 只剩一个还在飞的残骸——这正是要继续打的东西，不能因为模块没了就丢锁。
	var _proj = null
	## 开火归属：近防塔属于玩家时必须改，否则会打自己人。
	var bullet_faction: int = Types.Faction.HOSTILE
	## 自动连发不制造噪声：不然玩家一装近防塔，开火就等于永久暴露。
	var makes_noise := true
	## 近防门槛：低于这个速度的目标当残骸/漂移物处理，不拦。
	## 判"接近"用的是速度在"弹→我"方向上的投影——远离的、横着飞的都不算威胁。
	var min_target_speed := 90.0
	## 威胁半径：把相对速度算进"最近接近点"，命中线离我超过这么远就不算打得到。
	## 贴着侧面飞过去的弹就是被这一条剔掉的——之前只判"在接近"，于是一发擦身而过
	## 的加农炮弹会一直占着炮口，真正的榴弹趁这个空档落到身上。
	## 取 80：机甲半身宽的量级。偏到这个距离以外的弹已经打不中，继续追它只会
	## 让炮口被占住——真正的下一发（比如榴弹）就趁这个空档落到身上。
	var threat_radius := 80.0
	var _scan_cd := 0.0
	var _locked = null

	## 探针/调试用：现在有没有锁
	func is_locked() -> bool:
		if projectile_only:
			return is_instance_valid(_proj)
		return _locked != null and is_instance_valid(_locked)

	## 近防目标点：解"相遇点"，不是"当前点 + 一倍提前量"。
	## 对撞速度 = 弹速 + 目标朝我飞的分量，所以只按弹速算会系统性偏后——
	## 加农炮弹快到打在身上才拦得住，就是这个偏差造成的。迭代三次收敛。
	func _proj_point(body, module) -> Vector2:
		if not is_instance_valid(_proj):
			return Vector2.INF
		var xf: Transform2D = body.global_transform * module.local_xform
		var muzzle: Vector2 = xf * muzzle_offset
		var base: Vector2 = _proj.global_transform * _proj.center_of_mass
		var p := base
		for i in 3:
			var t: float = maxf(p.distance_to(muzzle), 1.0) / maxf(bullet_speed, 1.0)
			p = base + _proj.linear_velocity * t
		return p

	## 高抛高低角：v0 固定时，距离决定抬多高。ratio > 1 = 射程不够，返回 -1 走直射。
	func _lob_elevation(dist: float) -> float:
		if bullet_speed <= 0.0 or lob_gravity <= 0.0 or dist <= 0.0:
			return -1.0
		var ratio: float = lob_gravity * dist / (bullet_speed * bullet_speed)
		if ratio > 1.0:
			return -1.0
		var theta: float = PI * 0.5 - 0.5 * asin(ratio)
		if rad_to_deg(theta) < lob_min_elevation_deg:
			return -1.0
		return theta

	## 这条弹到底会不会打到我？返回 Vector2(最近接近时刻, 最近接近距离)。
	## 相对速度把玩家自己的移动也抵掉，所以"我从侧面让开"会立刻让时刻变负——
	## 那一刻起它就不再是威胁，炮口应该转去下一发。
	## 已经远离（时刻 <= 0）返回 INF。
	func _threat(body, asm) -> Vector2:
		if not is_instance_valid(asm):
			return Vector2(INF, INF)
		var me: Vector2 = body.global_transform * body.center_of_mass
		var p: Vector2 = asm.global_transform * asm.center_of_mass
		var rel: Vector2 = p - me
		var v: Vector2 = asm.linear_velocity - body.linear_velocity
		var vv: float = v.length_squared()
		if vv < 1.0:
			return Vector2(INF, INF)
		var t: float = -rel.dot(v) / vv
		if t <= 0.0:
			return Vector2(INF, INF)
		return Vector2(t, (rel + v * t).length())

	## 近防专用：只找"朝我飞来、够快、而且真的会打到我"的弹体。
	## 命中顺序按最近接近时刻排，不按距离：加农炮弹比榴弹快得多，
	## 按距离挑会被慢榴弹占住炮口，快弹飞到脸上才轮到它。
	func _find_incoming(body, faction: int, radius: float):
		var origin: Vector2 = body.global_transform * body.center_of_mass
		var space: PhysicsDirectSpaceState2D = body.get_world_2d().direct_space_state
		var circle := CircleShape2D.new()
		circle.radius = radius
		var q := PhysicsShapeQueryParameters2D.new()
		q.shape = circle
		q.transform = Transform2D(0.0, origin)
		# 必须同时含 AIR 层：榴弹一升空整块就切到 LAYER_AIR，
		# 只查 ARTIFACT 的话它在天上根本看不见——等它落回地面层时已经贴脸了，
		# 这就是"榴弹没拦住、人先被炸死"的成因。
		q.collision_mask = Types.LAYER_ARTIFACT | Types.LAYER_AIR
		q.collide_with_bodies = true
		var best = null
		var best_t := INF
		for h in space.intersect_shape(q, 32):
			var asm = h.get("collider")
			# 不要求 is_ballistic：榴弹血被打到 0 之后会退化成残骸，ballistic 会翻掉，
			# 但它在落地前仍然是"朝你飞来的东西"——近防塔的职责是继续打，直到它消失。
			if not is_instance_valid(asm) or asm == body:
				continue
			if asm.modules.is_empty() or asm.modules[0].faction == faction:
				continue
			# 地面弹丸（机炮/穿甲弹）和对空榴弹都算：只要朝我飞来就拦
			if not (asm.modules[0].def.grenade or asm.is_ballistic):
				continue
			if asm.linear_velocity.length() < min_target_speed:
				continue
			var th := _threat(body, asm)
			if th.x == INF or th.y > threat_radius:
				continue
			if th.x < best_t:
				best_t = th.x
				best = asm
		return best

	func _locked_point(body) -> Vector2:
		if not is_locked():
			return Vector2.INF
		var asm = _locked.assembly
		if not is_instance_valid(asm):
			return Vector2.INF
		var p: Vector2 = asm.global_transform * _locked.centroid_local()
		# 近防打的是高速榴弹，不提前量会永远打在尾迹上：按飞行时间补一段速度
		if projectile_only:
			var d := p.distance_to(body.global_transform * body.center_of_mass)
			p += asm.linear_velocity * (d / maxf(bullet_speed, 1.0))
		return p

	func tick(body, module, delta: float) -> void:
		_cd = maxf(_cd - delta, 0.0)
		if body.bus == null:
			return
		var aim := Vector2.INF
		if projectile_only:
			_scan_cd = maxf(_scan_cd - delta, 0.0)
			if _scan_cd <= 0.0:
				_scan_cd = scan_interval
				var found = _find_incoming(body, module.faction, scan_radius)
				if found != null:
					_proj = found
				elif not is_instance_valid(_proj):
					_proj = null
			# 已锁的弹一旦飞过头、被弹开、或者本来就从侧面擦过去，就立刻释放：
			# 继续朝它开火等于背对着下一发，玩家正是这么死的。
			if is_instance_valid(_proj):
				var pv: Vector2 = _proj.linear_velocity
				var th := _threat(body, _proj)
				if pv.length() < min_target_speed or th.x == INF or th.y > threat_radius:
					_proj = null
			aim = _proj_point(body, module)
		elif use_radar:
			_scan_cd = maxf(_scan_cd - delta, 0.0)
			if _scan_cd <= 0.0:
				_scan_cd = scan_interval
				_locked = Radar.scan_for(
					body, module.faction, scan_radius, noise_window, scan_half_angle_deg
				)
			aim = _locked_point(body)
		elif target != null and is_instance_valid(target):
			aim = target.global_transform * target.center_of_mass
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
			# 只转炮塔模块：局部朝向按转速上限追目标，车体姿态完全不动
			var want: float = to_aim.angle() - body.global_rotation
			var cur: float = module.local_xform.get_rotation()
			var step: float = deg_to_rad(turret_rate_deg) * delta
			var err_m := angle_difference(cur, want)
			var new_rot: float = cur + clampf(err_m, -step, step)
			module.local_xform = Transform2D(new_rot, module.local_xform.origin)
			err = err_m
		else:
			err = angle_difference(body.get_control_forward().angle(), to_aim.angle())
			var alpha: float = turn_kp * err - turn_kd * body.angular_velocity
			body.apply_torque(clampf(alpha, -max_alpha, max_alpha) * body.inertia)
		if absf(err) > deg_to_rad(aim_tolerance_deg) or _cd > 0.0:
			return
		_cd = fire_interval
		# 开火有声：被这发子弹惊动的雷达，下一轮扫描可以隔着墙锁定
		if makes_noise:
			body.mark_noise()
		var xf: Transform2D = body.global_transform * module.local_xform
		var muzzle: Vector2 = xf * muzzle_offset
		var dir: Vector2 = (aim - muzzle).normalized()
		# 按目标当前高度自动选弹种：高飞用对空弹，贴地/落地用对地弹。
		# 近防塔因此不用玩家切 X，抛射弹飞到哪一段它就跟哪一段。
		var shot_def = bullet_def
		if projectile_only and bullet_def_air != null and is_instance_valid(_proj):
			if _proj.altitude > air_threshold:
				shot_def = bullet_def_air
		# 抛射：按水平距离解高低角，竖直初速交给弹体自己积分高度。
		# 解不出来（太远/太近）才落到下面的直射分支。
		if lob and bullet_def != null and bullet_def.grenade:
			var theta := _lob_elevation((aim - muzzle).length())
			if theta > 0.0:
				var v_h: float = bullet_speed * cos(theta)
				var v_z: float = bullet_speed * sin(theta)
				body.bus.bullet_requested.emit(
					muzzle, dir, v_h, shot_def, bullet_faction, body, v_z
				)
				return
		dir = dir.rotated(deg_to_rad(randf_range(-spread_deg, spread_deg)))
		body.bus.bullet_requested.emit(
			muzzle, dir, bullet_speed, shot_def, bullet_faction, body, 0.0
		)


