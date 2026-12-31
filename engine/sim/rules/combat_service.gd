class_name CombatService
extends RefCounted

## 子弹同样是 Artifact：它由 BakeService 烘焙成"单模块装配体"，
## 碰撞、伤害、生命周期全部走装配体那一套，没有专属的子弹类。

const TerrainRules = preload("res://engine/sim/rules/terrain_rules.gd")

var host: Node
var bus = null
var lifecycle = null
var bake = null


func spawn_bullet(
	pos: Vector2,
	dir: Vector2,
	speed: float,
	def: ModuleDef,
	faction: int,
	ignored_assembly = null,
	v_altitude := 0.0,
	aim_z0 := -1.0,
	aim_z1 := -1.0,
	aim_dist := -1.0,
	schedule := {},
	launcher = null
) -> Variant:
	if bake == null:
		return null
	# 一颗子弹 = 一个单模块分量。质量/装甲/血量/跳弹/穿透/寿命都在这个模块定义里
	# 发射打标（§29.12，2026-12-31 用户定音）：被武器 spawn 出来的东西自动是
	# 弹体——is_ballistic 不再从模块数据聚合，由这条 launch 提示在 bake 前落位。
	var asm = bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": faction,
		"launch": true,
	}])
	if asm == null:
		return null
	# 引信装定（§29.4）：发射器的装定表复制进弹体——同一弹头从不同炮打出
	# 可有不同引信。弹体上 bullet_ 能力按它武装（缺键 0，-1 永不执行）。
	asm.bullet_schedule = schedule.duplicate()
	# ignored 可以是装配体（普通武器，己方 = 本车控制核心），
	# 也可以是 {body, core}（被夺的炮：枪在敌车上，己方却是玩家的核心）。
	var owner_body = null
	var owner_core = null
	if ignored_assembly is Dictionary:
		owner_body = ignored_assembly.get("body")
		owner_core = ignored_assembly.get("core")
		# 这一发的伤害归属：开枪的那块模块。命中时弹头自己已经没了，
		# 战果只能记到枪上（`AssemblyBody.striker_of` 就是这么读的）。
		asm.damage_source = ignored_assembly.get("module", null)
	elif ignored_assembly != null and is_instance_valid(ignored_assembly):
		owner_body = ignored_assembly
		owner_core = ignored_assembly.control_core()
	# 武器"有意不瞄准自己的模块"，那就连碰撞也不该发生（DESIGN §5.5）：
	# 弹体出生在炮口（可能埋在自家车体里），只与**发射器逻辑树上的那些模块**
	# 加碰撞例外，**飞离车体轮廓后自动解除**（`AssemblyBody.release_exception_when_clear`）。
	# 被夺的炮与原车同体时，原车其余模块从第一帧起就照常能被打中。
	if owner_body != null and is_instance_valid(owner_body):
		asm.ignore_core = owner_core
		asm.position = pos
		asm.release_exception_when_clear(owner_body, owner_core)
		# 弹丸起点高度（2026-12-22 用户定）：**统一取发射车中心高度**
		# = 车心地表 + 底盘身高（chassis_eye）。长车炮管探出崖沿时炮口悬在
		# 低位地面上空，按炮口取样会把起点压低、整条弹道判错；车心不受
		# 炮管朝向影响，是稳定的发射高度基准。直射（aim 剖面起点）与曲射
		# （altitude 出膛起点）走同一个数。
		var nature0 = host.get("nature") if host != null else null
		if nature0 != null:
			asm.origin_center_h = TerrainRules.height_at(nature0, owner_body.global_position) \
				+ TerrainRules.chassis_eye(owner_body.chassis)
	else:
		asm.position = pos
	# 例外：出生初始化。之后一切由物理引擎和碰撞规则接管
	asm.linear_velocity = dir.normalized() * speed
	# 出生当帧就可能接触（炮口埋在别的刚体里），必须把"上一帧速度"同步成出膛速度，
	# 否则第一次撞击按 0 相对速度结算，伤害恒为 0。
	asm.prime_motion()
	# 轨迹跟瞄准走，不跟弹种走（2026-12-22 用户定音"除轨迹外底层机制相同"）：
	# 瞄准剖面已指定 = 这一炮就要沿剖面直射。榴弹炮/曲射炮塔够不着退化直射时
	# 用的还是榴弹弹种（爆炸伤害不变），但轨迹必须是剖面平推——第七码头
	# 实证：grenade 弹种 + v_altitude=0 走重力积分，出膛 0.22s 就触地，
	# 榴弹总在炮口前 ~145px 自爆。弹种的 grenade 只在"无剖面"（真曲射，
	# 竖直初速交抛物线积分）时决定轨迹。
	if aim_z0 >= 0.0 and aim_z1 >= 0.0 and aim_dist > 0.0:
		asm.aim_z0 = aim_z0
		asm.aim_z1 = aim_z1
		asm.aim_dist = aim_dist
		asm.altitude = aim_z0
		if asm.is_lob:
			asm.is_lob = false
			# 直射弹的减速来自形状阻力（§29.9，v² 口径的等效线性化）；曲射
			# 真空（damp=0）是按 lob 定的，翻直射后按形状重取（初速方向）。
			# 曲射弹种（榴弹等）翻直射仍保持真空——闭式剖面解按恒速推进。
			asm.linear_damp = 0.0 if asm.has_lob_def else asm.shape_drag(
				Vector2.RIGHT, asm.linear_velocity.length())
		asm.v_altitude = 0.0
	elif v_altitude != 0.0 and asm.is_lob:
		# 曲射弹的竖直初速：高度不参与 2D 物理，只能从这里注入弹体，由它自己积分。
		# C6 曲射规则（DESIGN §898）：altitude 是**绝对高度**，出膛起点已在
		# prime_motion 里统一取发射车中心高度（无发射车回落炮口地表）。
		asm.v_altitude = v_altitude
	# 制导弹装定（2026-12-31 导弹炮）：发射方模块的 lock 接线里有锁定目标，
	# 就把它写进弹体模块状态——导弹炮（普通武器开火路径）与解除对接齐射
	# 同一套语义：没接线照常开火（直飞不追踪），接了线出膛就拐向锁定目标。
	# 追踪参数从弹种自己的 Homing 能力取（与解除对接路径"参数各归弹种"一致）。
	if launcher != null and is_instance_valid(launcher):
		var lbody = launcher.assembly \
			if launcher.get("assembly") != null and is_instance_valid(launcher.get("assembly")) else null
		if lbody != null and lbody.has_method("lock_target"):
			var lt = lbody.lock_target(launcher, &"lock")
			var hom = null
			for ab in def.abilities:
				if ab.has_method("bullet_key") and ab.bullet_key() == &"bullet_homing":
					hom = ab
					break
			if hom != null:
				var smod = asm.modules[0] if not asm.modules.is_empty() else null
				if smod != null:
					smod.set_state(&"homing_accel", hom.accel)
					smod.set_state(&"homing_vmax", hom.max_speed)
					smod.set_state(&"homing_turn", hom.turn_rate)
					if lt != null and is_instance_valid(lt):
						smod.set_state(&"homing_target", lt)
						# 剖面改指向锁定目标（与解除对接同一套：z1 = 目标地表，
						# aim_dist = 到目标距离）——弹拐向敌人的同时高度也降回
						# 命中区间，不再沿炮管剖面从车顶掠过。
						var nat = host.get("nature") if host != null else null
						if nat != null:
							var tasm = lt.get("assembly")
							if tasm != null and is_instance_valid(tasm):
								var tpos: Vector2 = tasm.module_world_position(lt)
								asm.aim_z1 = TerrainRules.height_at(nat, tpos)
								asm.aim_dist = maxf(pos.distance_to(tpos), 60.0)
	if bus != null:
		bus.assembly_spawned.emit(asm)
	# 返回弹体引用：特殊弹种（制导导弹）发射后还要往弹体模块状态里写
	# 追踪参数/锁定目标——没有引用就没法装定（2026-12-31 导弹发射链）。
	return asm


## 武器能力的广播入口：总线上收到"要开火"就生成子弹。
func on_bullet_request(pos, dir, speed, def, faction, ignored, v_altitude,
		aim_z0 := -1.0, aim_z1 := -1.0, aim_dist := -1.0, schedule := {},
		launcher = null) -> void:
	spawn_bullet(pos, dir, speed, def, faction, ignored, v_altitude,
		aim_z0, aim_z1, aim_dist, schedule, launcher)
