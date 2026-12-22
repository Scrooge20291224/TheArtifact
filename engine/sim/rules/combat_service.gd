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
	v_altitude := 0.0
) -> void:
	if bake == null:
		return
	# 一颗子弹 = 一个单模块分量。质量/装甲/血量/跳弹/穿透/寿命都在这个模块定义里
	var asm = bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": faction,
	}])
	if asm == null:
		return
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
	# 武器"有意不瞄准自己的模块"，那就连碰撞也不该发生（DESIGN §5.5）：	# 弹体出生在炮口（可能埋在自家车体里），与自己这一条逻辑链的整块车体加碰撞例外，
	# **飞离车体轮廓后自动解除**（`AssemblyBody.release_exception_when_clear`）。
	# 这样车尾的近防塔照样能拦正前方的弹头：出膛点不再被推到车头之外，
	# 近距离目标也不会被"推过头"。伤害判定仍按模块查己方（`ignore_core`），不变。
	if owner_body != null and is_instance_valid(owner_body):
		asm.ignore_core = owner_core
		asm.position = pos
		asm.release_exception_when_clear(owner_body)
		# 弹丸起点高度（2026-12-22 用户定）：**统一取发射车中心高度**
		# = 车心地表 + 底盘身高（chassis_eye）。长车炮管探出崖沿时炮口悬在
		# 低位地面上空，按炮口取样会把起点压低、整条弹道判错；车心不受
		# 炮管朝向影响，是稳定的发射高度基准。直射（ballistic_z）与曲射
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
	# 榴弹的竖直初速：高度不参与 2D 物理，只能从这里注入弹体，由它自己积分。
	# C6 曲射规则（DESIGN §898）：altitude 是**绝对高度**，出膛起点 =
	# 发射车中心高度（有发射车时，2026-12-22 统一定）或炮口处 terrain_height_at
	# （无发射车的回落）；之后每帧与当前点的地形高度比较，崖面/坡面/高台顶面
	# 自然截住弹道（撞面引爆），反斜面则能越过。
	if v_altitude != 0.0 and asm.has_altitude:
		asm.v_altitude = v_altitude
		if asm.origin_center_h >= 0.0:
			asm.altitude = asm.origin_center_h
		else:
			var nature = host.get("nature") if host != null else null
			asm.altitude = TerrainRules.height_at(nature, pos)
	if bus != null:
		bus.assembly_spawned.emit(asm)


## 武器能力的广播入口：总线上收到"要开火"就生成子弹。
func on_bullet_request(pos, dir, speed, def, faction, ignored, v_altitude) -> void:
	spawn_bullet(pos, dir, speed, def, faction, ignored, v_altitude)
