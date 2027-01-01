extends RefCounted

## 巡航导弹弹体（DESIGN §25.14）：**一次性攻击画面**，不是模块化兵器。
##
## 它借用引擎已有的"弹体高度"这一套跑完整条链路，不新增物理：
##   * `grenade=true, gravity=0` → 弹体带连续 `altitude`，每帧由 `_tick_altitude` 推进；
##   * 高度降到当地地表之下 = 就地引爆（撞墙就在那里炸）；
##   * 高度归零 = `_detonate()`，走现成的 `DamageNature.explosion`。
## 2026-12-22 二定音后弹体不再切 AIR 层：导弹就是一颗普通弹体
## （LAYER_BULLET，掩码含地形/载具/空中单位），被拦截 = 弹体间高度容差互撞。
##
## 进场高度与水平速度在这里写死，以后要按射程/导弹性能调，只需要改这两个常量。
## 下降速率不是常数：按"进场高度 / 抵达目标所需时间"算，保证落点就在目标上。

const StrikePlan = preload("res://engine/strategy/strike_plan.gd")

## 进场高度（px）。必须 < Types.H_SKY（640）：对空拦截弹的瞄准高度是天空
## 高度，导弹飞得比天空还高就永远拦不住。600 留出了 40px 的爬升余量。
const ENTRY_ALT := 600.0
## 水平巡航速度（px/s）
const SPEED := 520.0
## 弹体寿命（秒）：只是兜底引信，正常 4~6 秒就打到了
const LIFETIME := 30.0

## 常规战斗部：巡航导弹自带的那一下（大范围、一次性）
const HE_BLAST := {
	"radius": 260.0, "dps": 900.0, "lifetime": 0.12, "impulse": 620.0,
}
## 核战斗部：**两个范围伤害**。第一个是普通爆炸，只比常规**稍大一点**
## （装甲遮挡照常生效），第二个是下面那片辐射。
const NUKE_BLAST := {
	"radius": 340.0, "dps": 1400.0, "lifetime": 0.14, "impulse": 900.0,
}
## 核辐射：低 DoT、持续久、半径最大。
## `block_scale` 拉到极大 → `_block_amount` 恒为 0：**不做遮挡减伤**，只要在圈里就掉血。
## 2026-12-27 用户反馈「范围太大、DoT 太大」：1000→600 / 55→30。
const NUKE_RADIATION := {
	"radius": 600.0, "dps": 30.0, "lifetime": 12.0, "impulse": 0.0,
}
## 核弹 EMP 环（DESIGN EW 第 8 条）：最外面的第三圈。圈里所有装配体的
## **全模块**干扰条一次抬满——普通件 offline 后随回落复活；核心件走
## `lifecycle.jam` 的 C1 通道 = DISABLED（战术层永久，俘获回去付费修复）。
## 半径锚（2026-12-27 用户定稿）：**第七码头面积的三分之一**——
## 第七码头 3120×3120（maps.json），3120²÷3 = 3,244,800 px²，
## ÷π 开方 ≈ 1016 px（同回合一固定值，不随场景缩放）。
const NUKE_EMP := {
	"radius": 1016.0, "jam": 1.0,
}
const NO_COVER := 1.0e9
const RADIATION_COLOR := Color(0.55, 0.95, 0.45, 0.14)
const EMP_COLOR := Color(0.45, 0.85, 1.0, 0.85)


static func blast_spec(warhead: String) -> Dictionary:
	return NUKE_BLAST if warhead == StrikePlan.WARHEAD_NUKE else HE_BLAST


static func radiation_spec() -> Dictionary:
	return NUKE_RADIATION


static func emp_spec() -> Dictionary:
	return NUKE_EMP


## 弹体定义。爆炸数值就是上面那张表——引擎的 `_detonate` / 撞击回调直接读它。
static func def_for(warhead: String) -> ModuleDef:
	var spec := blast_spec(warhead)
	var nuke := warhead == StrikePlan.WARHEAD_NUKE
	var d := ModuleDef.new()
	d.id = &"core:cruise_missile_nuke" if nuke else &"core:cruise_missile"
	d.polygon = ModuleDef.make_rect(44.0, 14.0)
	d.mass = 12.0
	d.hp = 14.0
	d.armor = 4.0
	d.color = Color(1.0, 0.78, 0.24) if nuke else Color(1.0, 0.55, 0.20)
	d.ballistic = true
	d.min_speed = 0.0
	d.projectile_lifetime = LIFETIME
	# 不跳弹、不穿墙：带爆炸战斗部的弹撞上什么就在哪里炸（§29.10：_explodes()
	# 豁免让战斗部弹恒走引爆路径，物理判定跳过）
	d.explode_radius = float(spec["radius"])
	d.explode_dps = float(spec["dps"])
	d.explode_lifetime = float(spec["lifetime"])
	d.explode_impulse = float(spec["impulse"])
	# 高度通道：走榴弹那一套积分器，但不受重力（下降由 v_altitude 一次性给定）
	d.grenade = true
	d.gravity = 0.0
	return d


## 生成并摆好一枚巡航导弹：从对应边界进场、直线飞向目标、边飞边降。
## 返回弹体（已加入 host.assemblies，由调用方负责追踪它什么时候消失）。
static func launch(bake, host, target: Vector2, dir: Vector2, warhead: String):
	if bake == null or host == null:
		return null
	var body = bake.spawn_component([{
		"def": def_for(warhead),
		"xform": Transform2D.IDENTITY,
		"faction": Types.Faction.NEUTRAL,
		# 发射打标（§29.12）：导弹就是被发射出来的弹体
		"launch": true,
	}])
	if body == null:
		return null
	var from := StrikePlan.entry_point(target, dir)
	var travel := target - from
	var dist := travel.length()
	var flight := maxf(dist / SPEED, 0.25)
	body.global_position = from
	body.rotation = travel.angle() if dist > 0.001 else 0.0
	body.linear_velocity = travel.normalized() * SPEED if dist > 0.001 else Vector2.ZERO
	body.angular_velocity = 0.0
	# 高度：进场给满，按"到目标正好降到 0"反推下降速率。
	# 层不覆写（2026-12-22 二定音）：导弹就是普通弹体（LAYER_BULLET），
	# 拦截 = 弹体间高度容差互撞，撞墙/落地引爆全部由统一高度模型结算。
	body.altitude = ENTRY_ALT
	body.v_altitude = -ENTRY_ALT / flight
	host.assemblies.append(body)
	print("[strike] 巡航导弹进场：%s → 目标 %s · 高度 %.0f · 速度 %.0f · 预计 %.1fs · 弹头 %s" % [
		str(from), str(target), ENTRY_ALT, SPEED, flight, StrikePlan.warhead_label(warhead)])
	return body


## 核辐射区：普通爆炸之外的第二段伤害，**不做遮挡减伤**。
static func spawn_radiation(parent: Node, at: Vector2, lifecycle) -> DamageNature:
	if parent == null or not is_instance_valid(parent):
		return null
	var spec := radiation_spec()
	var d := DamageNature.make_explosion(
		at,
		float(spec["radius"]),
		float(spec["dps"]),
		float(spec["lifetime"]),
		lifecycle,
		false,
		float(spec["impulse"]))
	d.block_scale = NO_COVER
	d.color = RADIATION_COLOR
	parent.add_child(d)
	print("[strike] 核辐射区：半径 %.0f · %.0f/s · 持续 %.0fs · 不判遮挡" % [
		float(spec["radius"]), float(spec["dps"]), float(spec["lifetime"])])
	return d


## 核弹 EMP 环（DESIGN EW 第 8 条）：核辐射之外**第三段**，一次性的判定。
## 只对圈里装配体的全模块抬干扰条（`lifecycle.jam`），不掉血、不推人、
## 不判遮挡也不看阵营——干扰本身不分敌我。返回被波及的装配体数。
## 没传 lifecycle 就只数人头不结算（测试/观瞄用）。
static func spawn_emp(host, at: Vector2, lifecycle) -> int:
	if host == null or not is_instance_valid(host):
		return -1
	var spec := emp_spec()
	var r: float = float(spec["radius"])
	var amount: float = float(spec["jam"])
	var hit := 0
	for body in host.assemblies:
		if body == null or not is_instance_valid(body):
			continue
		if body.global_position.distance_to(at) > r:
			continue
		hit += 1
		for m in body.modules:
			if m != null and is_instance_valid(m) and m.state == Types.State.ACTIVE:
				if lifecycle != null:
					lifecycle.jam(body, m, amount)
	print("[strike] 核弹 EMP 环：半径 %.0f · 波及 %d 台 · 干扰条 +%.1f" % [r, hit, amount])
	return hit
