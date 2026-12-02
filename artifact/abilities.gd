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
		var f = body.input_frame
		if f == null:
			return
		# 只有真的在平移时才推进相位：停住时相位不动，等于"记住蹬到哪一步了"
		if absf(f.throttle) > 0.05 or absf(f.strafe) > 0.05:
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
	## 缓冲系统：1 = 无缓冲，按动量守恒把弹丸动量全额反推给载具；数值越大后座越小。
	## 预留给以后的缓冲模块调节，暂时固定为 1。
	var recoil_buffer := 1.0

	func _init(p_def: ModuleDef = null, p_cooldown := 0.14, p_speed := 950.0) -> void:
		bullet_def = p_def
		cooldown = p_cooldown
		bullet_speed = p_speed

	func tick(body, module, delta: float) -> void:
		var left: float = maxf(float(module.get_state(&"fire_cd", 0.0)) - delta, 0.0)
		module.set_state(&"fire_cd", left)
		if bullet_def == null or body.bus == null:
			return
		if not body.controlled or body.input_frame == null:
			return
		if not body.input_frame.fire or left > 0.0:
			return
		module.set_state(&"fire_cd", cooldown)
		var xf: Transform2D = body.global_transform * module.local_xform
		var muzzle: Vector2 = xf * muzzle_offset
		var forward: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
		var faction := Types.Faction.NEUTRAL
		if body.controller_module != null:
			faction = body.controller_module.faction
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
				bullet_def,
				faction,
				body
			)
			# 后坐力 = 弹丸带走动量的反作用。弹丸质量与出膛速度就是它的动量，
			# 这里在发射瞬间按同一份动量反向推回载具，所以后座量 = 冲量 / 载具质量，
			# 之后能滑多远由抓地力决定：轻且抓地小 → 被推飞，重或抓地大 → 几乎不动。
			recoil -= dir * bullet_def.mass * bullet_speed
		if recoil != Vector2.ZERO:
			# 枪口偏心施加，偏心时同时带出力矩；缓冲系统先削弱这份冲量。
			# 走 add_impulse 而不是直接 apply_impulse：摩擦的低速死区在本帧稍后会写速度，
			# 直接施加会被它吞掉（静止开火时后座完全不生效）。
			body.add_impulse(recoil / maxf(recoil_buffer, 0.001), muzzle)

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
		var f = body.input_frame
		var firing: bool = f != null and f.fire and body.controlled \
			and body.get_parent() != null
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
class UavDrive extends ModuleAbility:
	## 固定油门 0..1。太低推不动抓地，太高会一进场就撞墙看不清过程
	var throttle := 0.55
	var port: StringName = &"thrust"

	func output_value(_body, _module, port_id: StringName) -> float:
		return throttle if port_id == port else 0.0


## 鼠标瞄准转向：拿"质心 → 鼠标"的方向与车头朝向的夹角当误差，输出到 steer。
## 它不是"指哪打哪"：转向仍受整车角速度上限约束，这里只是把误差换算成舵量，
## 误差大时满舵、接近对齐时按比例收小，并带死区防止在目标附近来回抖。
## 两个输出口一正一反（cw 正、ccw 负），与手动摇杆的接线方式保持一致。
class MouseAim extends ModuleAbility:
	## 死区：误差小于它就不给输出
	var deadzone_deg := 1.5
	## 满舵角：误差大于它就给 1.0
	var full_deg := 12.0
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
		v = lerpf(0.15, 1.0, v)
		var s := signf(err) * v
		return maxf(s, 0.0) if port_id == pos_port else minf(s, 0.0)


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
			return asm.global_transform * locked_module.centroid_local()
		var aim: Vector2 = body.point_value(module, aim_port)
		if aim.is_finite():
			return aim
		return body.global_transform * body.center_of_mass + body.get_control_forward() * fallback_ahead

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


