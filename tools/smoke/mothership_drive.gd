extends Node2D

## 【测试工装 · 不属于引擎】母舰操舵冒烟（DESIGN §25.17）。
##
## 走**真链路**（不是自己焊船自己调）：写一份战役副本（船坞模板 → 场上有一艘母舰），
## 实例化 arena，让 LevelLoader 摆场、生成玩家，然后：
##   ① U 配对舰桥 → 母舰有控制源（无核也能被开），且**写者是玩家那颗核心**
##      （配对 = 把它的逻辑树挂到我核心下；这颗核心里有几台刚体，就有几台听这双手——
##      引擎不做"谁例外"的静音特判）；
##   ② WASD 走玩家的槽位帧 → 母舰开起来，玩家自己的车**同样**吃这一帧（一起动）；
##   ③ 两台同向跑时玩家没被甩出船体（支撑 + 摩擦）；
##   ④ 出界许可：把两者一起挪到边界附近再往前开——母舰能穿过场地边界墙，
##      玩家的车也不会被 `_keep_player_in_world` 钳回 ±1450（否则永远进不了进出口 Nature）。
##
## 用法：godot --headless --path . res://tools/smoke/mothership_drive.tscn
## 退出码 = 失败条数（0 = 全过）。

const ArenaScene = preload("res://game/scenes/arena.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")
const Fleet = preload("res://engine/strategy/fleet.gd")
## 旧档 `fleet.json`（只读迁移来源）：本工装只做备份/还原，不再写它
const LEGACY_FLEET := "user://strategy/fleet.json"
const CapsScript = preload("res://game/framework/capabilities.gd")

const TEMPLATE := "res://game/data/strategy/templates/yard.json"
const CELL := Vector2i(93, 94)
## 直行验收：帧数 / 至少开出去多远（px）
const DRIVE_FRAMES := 150
const MIN_TRAVEL := 120.0
## 直行验收：两台刚体都在开（同一手输入扇出到两台），允许的相对位移
const MAX_SLIP := 220.0
## "甲板带走车"验收（车驻车、船在动）：相对船体的位移必须几乎为 0
const MAX_CARRY := 20.0
## 转向验收：帧数 / 至少要转过多少
const TURN_FRAMES := 240
const MIN_YAW_DEG := 4.0
## 自由行走验收（船停稳后，车在甲板上能自己开）：帧数 / 至少要走出多远（相对船体）
const FREE_FRAMES := 90
const MIN_FREE := 40.0
## 出界验收：先把两者一起挪到这儿，再往前开（母舰必须穿过边界墙）
const EDGE_X := 1450.0
const OOB_FRAMES := 240
## 驻车验收：关掉本车输入后，母舰照常走、本车只被甲板拖着
const PARK_FRAMES := 120
## 场地边界内沿（maps.json 的 wall_boundary 在 ±1500..±1560）
const BOUNDARY_OUT := 1620.0
## 玩家兜底钳位（arena.PLAYER_LIMIT）
const PLAYER_LIMIT := 1450.0

var _fail := 0
var _path := ""
## 舰队文件是全局存档：测前备份、测后原样写回，别把玩家真实的舰队吞掉
var _fleet_backup := ""


## 往玩家槽位里灌一帧：代替键盘，且能在 headless 里重复。
class PadSource extends InputSource:
	var frame: InputFrame = InputFrame.new()

	func poll(_delta: float) -> InputFrame:
		return frame


func _ready() -> void:
	# 旧档 `fleet.json` 只是迁移来源：先备份，测完原样写回
	_fleet_backup = _read_text(LEGACY_FLEET)
	print("[smoke] 母舰操舵 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_path = StrategyLevelForge.level_path(CELL)
	_make_copy(_path)
	ContentResolver.set_level_file(_path)
	CampaignPlan.begin_player(CELL, &"west", 0.5)

	var arena = ArenaScene.instantiate()
	add_child(arena)
	for _i in 30:
		await get_tree().physics_frame

	var res: Dictionary = arena.get_meta(&"level_load", {})
	var hulls: Array = res.get("hulls", [])
	var player = arena.player_assembly
	_check(hulls.size() == 1, "船坞模板摆出了 1 艘母舰（实际 %d）" % hulls.size())
	_check(is_instance_valid(player), "战役进关生成了玩家载具")
	if hulls.is_empty() or not is_instance_valid(player):
		await _finish(arena)
		return
	var ship = hulls[0]["asm"]
	_check(is_instance_valid(ship), "母舰装配体有效")
	_check(bool(ship.get_meta(&"drivable", false)) and bool(ship.get_meta(&"out_of_bounds", false)),
		"母舰带 drivable / out_of_bounds 两条船级许可")
	print("[smoke] 母舰：%d 块模块 · 质量 %.0f · 位置 %s" % [
		ship.modules.size(), ship.mass, str(ship.global_position)])

	# ① 配对舰桥：玩家先把自己挪到舰桥旁边（配对半径 620）
	# 先验"没有这个能力就不给缩放"：缩放是舰桥给的，玩家自己的车没有。
	var cam_plain = arena._camera_of(player)
	if is_instance_valid(cam_plain):
		arena._cam_zoom = 0.01  # 未配对时往死里滚也不该动
		arena._apply_camera_zoom()
		_check(is_equal_approx(cam_plain.zoom.x, 1.0),
			"未配对时滚轮不生效：玩家载具没有缩放能力（zoom %.3f = 1）" % cam_plain.zoom.x)
		arena._cam_zoom = 1.0
	var bridge = ship.wireless_module()
	_check(bridge != null, "母舰有舰桥无线模块")
	if bridge == null:
		await _finish(arena)
		return
	var bridge_pos: Vector2 = ship.global_transform * bridge.local_xform.origin
	player.global_position = bridge_pos + Vector2(80.0, 0.0)
	player.rotation = 0.0
	await get_tree().physics_frame
	# ① 走**真按键路径**（U → _try_wireless_link），并在"电子战被屏蔽"的内容状态下做：
	# 普通配对不是电子战，内容层屏蔽的是强制入侵链——这条曾经被整键屏蔽掉过。
	var ew_caps = arena.caps
	if ew_caps == null:
		ew_caps = CapsScript.new()
		arena.caps = ew_caps
	ew_caps.block_electronic_warfare = true
	_check(arena._ew_blocked(), "内容层确实屏蔽了电子战（这条路径必须照常）")
	arena._try_wireless_link()
	for _i in 6:
		await get_tree().physics_frame
	_check(ship.has_control_source(), "配对后母舰有控制源（无核靠配对，且不受电子战屏蔽影响）")
	_check(bool(ship.controlled), "配对后母舰 controlled = true（推力才生效）")
	# 机制口径：配对 = 把母舰的逻辑树挂到玩家核心下，于是两台刚体的**写者是同一颗核心**。
	# 引擎不做"谁例外"的特判——这颗核心里有几台，就有几台听这双手（用户拍板的口径）。
	var writer = ship.owner_root(ship.modules[0])
	_check(writer == player.control_core(),
		"母舰的写者就是玩家核心（同一颗核心驱动两台，不做静音特判）")
	print("[smoke] 写者：母舰 %s · 玩家 %s" % [str(writer), str(player.control_core())])

	# ①a 视野（§25.17 ⑨）：舰桥是"更大的眼"。接管期间黑幕半径取舰桥给的 2600，
	# 滚轮能缩到的下限（屏幕半对角 / 视野半径）也跟着变远；交还就回落到本车基线。
	var cam = arena._camera_of(player)
	_check(is_instance_valid(cam), "玩家车上有跟随相机（滚轮缩放挂在它身上）")
	_check(int(arena._vision_radius) == 2600, "接管期间视野半径 = 舰桥给的 2600（实际 %.0f）"
		% arena._vision_radius)
	var zoom_helm := 0.0
	if is_instance_valid(cam):
		arena._cam_zoom = 0.01  # 往死里滚：应被下限拦住
		arena._apply_camera_zoom()
		zoom_helm = cam.zoom.x
		var half_diag: float = (arena.get_viewport_rect().size * 0.5).length()
		print("[smoke] 滚轮缩放：接管中 %.3f（视口半对角 %.0f）" % [zoom_helm, half_diag])
		_check(zoom_helm < 0.999, "接管母舰时能把场景缩小（zoom %.3f < 1）" % zoom_helm)
		_check(absf(zoom_helm - arena.zoom_floor(half_diag, 2600.0)) < 0.001,
			"缩放下限 = 整个视野圆正好塞进屏幕（%.3f）" % zoom_helm)
		# 口径本身：视野越大能缩得越小。headless 的视口太小（两边都被 0.1 兜住），
		# 拿实际 zoom 比不出差别，所以用真机典型半对角（1600×900 屏）直接验公式。
		var z_ship: float = arena.zoom_floor(760.0, 2600.0)
		var z_car: float = arena.zoom_floor(760.0, arena._base_vision_radius)
		_check(z_ship < z_car, "视野越大能缩得越小（母舰 %.3f < 本车 %.3f）" % [z_ship, z_car])

	# ①b 面板本身（UI 路径，平时收起）：展开后必须把**整棵树**列出来，
	# 而且第一行的 ⏻ 真按下去要落到引擎的模块开关上（不是画着好看）。
	var sp = arena.signal_panel
	sp._collapsed = false
	sp.refresh()
	var rows: int = sp._in_box.get_child_count()
	_check(rows > 0, "信号面板展开后列出 %d 行输入（整棵逻辑树）" % rows)
	if rows > 0:
		var row: Control = sp._in_box.get_child(0)
		var uid_btn := int(row.get_child(1).get_meta("uid"))
		var owner_asm = _find_owner(arena, uid_btn)
		(row.get_child(0) as Button).pressed.emit()
		await get_tree().process_frame
		_check(owner_asm != null and owner_asm.module_halted(uid_btn),
			"面板上的 ⏻ 真的关掉了那块模块（uid=%d）" % uid_btn)
		arena._set_module_enabled(uid_btn, true)  # 复位，别影响后面的阶段
		_check(owner_asm != null and not owner_asm.module_halted(uid_btn),
			"再点一次能唤醒（写路径双向）")
	sp._collapsed = true

	# ② 开船：把玩家槽位帧灌成"满油门"
	# ① 解除进出口的武装：本工装不验"走出边界 → 切战略图"（那是 campaign_entry 的活），
	# 不解除的话，船把玩家带出边界那一下会被它整场拉去战略图——而工装节点**就是**当前场景，
	# 会跟着 `change_scene` 一起被释放，后面的断言一条都跑不到，退出码却还是 0（静默假通过）。
	# 注意要连 `_probed` 一起置位：进出口会在玩家出生后自己判定一次武装
	# （开局在区外就立刻武装），只清 `_armed` 会被它当场改回来。
	var disarmed := 0
	for n in arena.find_children("*", "", true, false):
		var s = n.get_script()
		if s != null and String(s.resource_path).ends_with("entry_exit_nature.gd"):
			n.set("_probed", true)
			n.set("_armed", false)
			# 只清 `_armed` 挡不住：进出口的 `left` 信号会在玩家**离开**区时重新武装它
			# （那是给"开局出生在区内"那条边留的正经逻辑），而出界的 240 帧里玩家必然
			# 从区里穿出去一次。之后一进来就把整场拉去战略图，工装节点会跟着场景被释放，
			# 后面的断言全部丢失、进程挂住（本工装以前就这么静默挂过）。
			for c in n.left.get_connections():
				n.left.disconnect(c["callable"])
			disarmed += 1
	print("[smoke] 解除进出口武装 %d 处（工装不验离场切场景）" % disarmed)
	var slot: int = arena.players.slot_of_core(player.control_core())
	_check(slot >= 0, "玩家核心绑了输入槽位（slot=%d）" % slot)
	var pad := PadSource.new()
	var go := InputFrame.new()
	go.throttle = 1.0
	pad.frame = go
	arena.hubs[0].controller.source = pad
	var ship_from: Vector2 = ship.global_position
	var car_from: Vector2 = player.global_position
	var rel_from: Vector2 = car_from - ship_from
	for _i in DRIVE_FRAMES:
		await get_tree().physics_frame
	var travel: float = ship.global_position.distance_to(ship_from)
	var rel_now: Vector2 = player.global_position - ship.global_position
	var speed: float = ship.linear_velocity.length()
	print("[smoke] 直行 %d 帧：母舰位移 %.1f px · 速度 %.0f px/s · 玩家车位移 %.1f px · 相对漂移 %.1f px" % [
		DRIVE_FRAMES, travel, speed, player.global_position.distance_to(car_from),
		rel_now.distance_to(rel_from)])
	_check(travel > MIN_TRAVEL, "母舰开动了 %.1f px（> %.0f）" % [travel, MIN_TRAVEL])
	_check(speed > 30.0, "母舰有稳定航速（%.0f px/s）" % speed)
	_check(player.global_position.distance_to(car_from) > 20.0,
		"母舰开动时玩家车也被带着走（它也动了）：机制一致，没有静音特判")
	_check(rel_now.distance_to(rel_from) < MAX_SLIP,
		"两台同向跑、玩家没被甩出船体（相对漂移 %.1f px < %.0f）"
			% [rel_now.distance_to(rel_from), MAX_SLIP])

	# ②b 转向：只给舵（油门归零），看它是不是"原地掉头"而不是甩尾横移。
	# 同时验用户报的现象：**船在转，车停在甲板上时不能被甩出去**。
	# 先把车"驻车"（关掉自己的模块 = 玩家的显式动作），模拟"我开船、车停在甲板上"。
	# 再给 40 帧让它在甲板上安顿下来（直行段结束时它还带着世界速度，这段滑动是
	# 惯性，不属于"被甩出去"）——之后 60 帧的变化才是**稳定转向时的相对滑移**。
	player.halt_all(true)
	var turn_f := InputFrame.new()
	turn_f.steer = 1.0
	pad.frame = turn_f
	for _i in 40:
		await get_tree().physics_frame
	var turn_local_from: Vector2 = ship.global_transform.affine_inverse() * player.global_position
	var yaw_from: float = ship.rotation
	for _i in TURN_FRAMES:
		await get_tree().physics_frame
	var yaw := wrapf(ship.rotation - yaw_from, -PI, PI)
	var yaw_rate: float = absf(ship.angular_velocity)
	var turn_local: Vector2 = ship.global_transform.affine_inverse() * player.global_position
	print("[smoke] 转向 %d 帧：转过 %.1f° · 角速度 %.2f rad/s · 车在船体里挪了 %.1f px" % [
		TURN_FRAMES, rad_to_deg(absf(yaw)), yaw_rate, turn_local.distance_to(turn_local_from)])
	_check(absf(yaw) > deg_to_rad(MIN_YAW_DEG),
		"母舰转得起来（%.1f° > %.0f°）" % [rad_to_deg(absf(yaw)), MIN_YAW_DEG])
	_check(yaw_rate > 0.03 and yaw_rate < 1.2,
		"转舵是大船量级（%.2f rad/s ∈ (0.03, 1.2)）" % yaw_rate)
	_check(ship.linear_velocity.length() < 60.0,
		"纯转向不平移（线速度 %.0f px/s < 60）" % ship.linear_velocity.length())
	_check(turn_local.distance_to(turn_local_from) < MAX_CARRY,
		"母舰转向时车没被甩出去（船体局部偏移变化 %.1f px < %.0f）"
			% [turn_local.distance_to(turn_local_from), MAX_CARRY])
	player.halt_all(false)

	# ②c 反向舵（A 键 = steer < 0）：这是"按 A 没反应"那条 bug 的回归位。
	# `CH_TURN` 的 `side` 是符号门——只登记左舷时，负舵量让整组推进器全部落到
	# `demand > 0` 的门外，一个都不点火。所以这里必须验**两个方向都转**、且方向相反。
	var turn_back := InputFrame.new()
	turn_back.steer = -1.0
	pad.frame = turn_back
	ship.angular_velocity = 0.0
	var yaw_back_from: float = ship.rotation
	for _i in TURN_FRAMES:
		await get_tree().physics_frame
	var yaw_back := wrapf(ship.rotation - yaw_back_from, -PI, PI)
	print("[smoke] 反向舵 %d 帧：转过 %.1f°（正向舵 %.1f°）" % [
		TURN_FRAMES, rad_to_deg(yaw_back), rad_to_deg(yaw)])
	_check(absf(yaw_back) > deg_to_rad(MIN_YAW_DEG),
		"反向舵（A 键 / steer<0）也转得起来（%.1f° > %.0f°）"
			% [rad_to_deg(absf(yaw_back)), MIN_YAW_DEG])
	_check(yaw_back * yaw < 0.0,
		"两个舵向的转向相反（%.1f° vs %.1f°）" % [rad_to_deg(yaw_back), rad_to_deg(yaw)])

	# ②e 用户口径的另一半：**船停稳时车要在甲板上自由行走**。
	# 甲板在动时引擎做刚性跟随（车开不动），所以"能自由开"的前提是船停着。
	# 这里用模块开关把**船的**输入全关掉（玩家自己那套机制，不是引擎特判），
	# 船就不动了，只剩车自己在开。
	ship.halt_all(true)
	ship.linear_velocity = Vector2.ZERO
	ship.angular_velocity = 0.0
	pad.frame = go
	for _i in 4:
		await get_tree().physics_frame
	var free_ship_from: Vector2 = ship.global_position
	var free_from: Vector2 = player.global_position - free_ship_from
	for _i in FREE_FRAMES:
		await get_tree().physics_frame
	var free_now: Vector2 = player.global_position - ship.global_position
	print("[smoke] 停稳后自由行走 %d 帧：车相对船体挪了 %.1f px（船位移 %.1f px）" % [
		FREE_FRAMES, free_now.distance_to(free_from),
		ship.global_position.distance_to(free_ship_from)])
	_check(free_now.distance_to(free_from) > MIN_FREE,
		"船停稳时车能在甲板上自由行走（相对船体 %.1f px > %.0f）"
			% [free_now.distance_to(free_from), MIN_FREE])
	ship.halt_all(false)
	# 走完放回舰桥旁：后面几条验收（出界、捕获）都要求车还在无线的覆盖范围内。
	player.global_position = ship.global_transform * Vector2(-340.0, 0.0)
	player.rotation = ship.rotation
	player.linear_velocity = Vector2.ZERO
	player.angular_velocity = 0.0
	await get_tree().physics_frame

	# ②d 模块开关（§25.18）：**玩家显式驻车**之后，WASD 就完全归母舰。
	# 关掉的是自己那台车的模块（不是引擎替谁判断），所以这里验两件事：
	# 写路径（面板 ⏻ → arena）落到刚体上；关掉后玩家车不再自己出力，只被甲板拖着走。
	var uid0 := int(player.modules[0].uid)
	arena._set_module_enabled(uid0, false)
	_check(player.module_halted(uid0), "面板 ⏻ 写路径落到刚体（模块 uid=%d 已关）" % uid0)
	var parked: int = player.halt_all(true)
	_check(parked > 0 and player.all_halted(), "驻车：本车 %d 块模块全部关闭输入" % parked)
	pad.frame = go
	ship.linear_velocity = Vector2.ZERO
	ship.angular_velocity = 0.0
	player.linear_velocity = Vector2.ZERO
	var park_ship_from: Vector2 = ship.global_position
	var park_rel_from: Vector2 = player.global_position - ship.global_position
	for _i in PARK_FRAMES:
		await get_tree().physics_frame
	var park_rel: Vector2 = player.global_position - ship.global_position
	print("[smoke] 驻车 %d 帧：母舰位移 %.1f px · 玩家相对漂移 %.1f px" % [
		PARK_FRAMES, ship.global_position.distance_to(park_ship_from), park_rel.distance_to(park_rel_from)])
	_check(ship.global_position.distance_to(park_ship_from) > 40.0,
		"驻车后母舰照常开动（%.1f px）" % ship.global_position.distance_to(park_ship_from))
	_check(park_rel.distance_to(park_rel_from) < MAX_CARRY,
		"驻车后玩家车被甲板带着走、没有被落下（相对漂移 %.1f px < %.0f）"
			% [park_rel.distance_to(park_rel_from), MAX_CARRY])
	player.halt_all(false)
	_check(not player.all_halted(), "唤醒：本车模块恢复听信号")

	# ③ 出界许可：两者一起挪到边界附近，恢复满油门往前开——母舰必须能穿过边界墙
	pad.frame = go
	var shift: Vector2 = Vector2(EDGE_X, 0.0) - ship.global_position
	ship.global_position += shift
	player.global_position += shift
	ship.linear_velocity = Vector2.ZERO
	ship.angular_velocity = 0.0
	player.linear_velocity = Vector2.ZERO
	for _i in 4:
		await get_tree().physics_frame
	for _i in OOB_FRAMES:
		await get_tree().physics_frame
	var rel_end: Vector2 = player.global_position - ship.global_position
	print("[smoke] 出界 %d 帧：母舰 x = %.1f · 玩家 x = %.1f · 相对 %s" % [
		OOB_FRAMES, ship.global_position.x, player.global_position.x, str(rel_end.round())])
	_check(ship.global_position.x > BOUNDARY_OUT,
		"母舰穿过了场地边界墙（x = %.1f > %.0f）" % [ship.global_position.x, BOUNDARY_OUT])
	_check(absf(rel_end.x) < 900.0 and absf(rel_end.y) < 900.0,
		"玩家的车还在船体里（相对 %s，舰体 ±900）" % str(rel_end.round()))

	# ④ 钳位豁免：把玩家的车直接摆到钳位线**外**一帧，兜底不许把它拽回来。
	# 这条正是"玩家位于舰体中后部时母舰继续开、直到玩家进 Nature"的机制前提：
	# 人在船上时位姿由船决定，`_keep_player_in_world` 整段不参与。
	var outside := Vector2(PLAYER_LIMIT + 80.0, player.global_position.y)
	player.global_position = outside
	await get_tree().physics_frame
	await get_tree().physics_frame
	print("[smoke] 钳位豁免：玩家摆在 %.0f，两帧后 %.1f（钳位线 %.0f）" % [
		outside.x, player.global_position.x, PLAYER_LIMIT])
	_check(player.global_position.x >= outside.x - 5.0,
		"玩家的车没被钳回场内（%.1f ≥ %.1f）" % [player.global_position.x, outside.x - 5.0])
	_check(player.global_position.is_finite(), "玩家位姿没有算飞（%s）" % str(player.global_position))

	# ④ 捕获落盘：真链路（真的关卡记录 + 真的 hull 规格下标）再验一遍
	var cap: Dictionary = Fleet.record(arena, CELL)
	var cap_ids: Array = (cap.get("ships", []) as Array).map(func(s): return String(s["id"]))
	print("[smoke] 离场结算：%s" % str(cap_ids))
	_check(bool(cap.get("ok", false)) and int(cap.get("count", 0)) == 1,
		"这艘被开着的母舰算捕获（%s，%s）" % [str(cap_ids), String(cap.get("reason", ""))])
	_check(String(cap_ids[0] if not cap_ids.is_empty() else "").begins_with("hull:"),
		"捕获记录的 kind = hull（%s）" % str(cap_ids))
	var hull_rec: Dictionary = (arena.get_meta(&"level_load")["hulls"] as Array)[0]
	_check(bool(hull_rec.get("captured", false)),
		"该格副本里的母舰记录被标记剔除（下次不再原地出现）")

	# ⑤ 交还：断开配对 → 母舰失了写者，自然失速（玩家车照旧听自己那一手）
	player.unpair_wireless()
	for _i in 6:
		await get_tree().physics_frame
	_check(not bool(ship.controlled), "解链后母舰失去控制源（自动失速）")
	_check(ship.owner_root(ship.modules[0]) != player.control_core(),
		"解链后母舰不再挂在玩家核心上（写者关系随拓扑断开）")
	_check(int(arena._vision_radius) == int(arena._base_vision_radius),
		"交还操舵后视野回落到本车基线（%.0f）" % arena._vision_radius)

	await _finish(arena)


func _finish(arena) -> void:
	if is_instance_valid(arena):
		arena.free()
	await get_tree().process_frame
	_cleanup(_path)
	ContentResolver.set_level_file("")
	_restore_fleet()
	print("[smoke] 失败 %d" % _fail)
	await get_tree().process_frame
	get_tree().quit(_fail)


## 旧档文件原样写回（测前没有这个文件就删掉）。
func _restore_fleet() -> void:
	if _fleet_backup.is_empty():
		if FileAccess.file_exists(LEGACY_FLEET):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(LEGACY_FLEET))
		return
	var f := FileAccess.open(LEGACY_FLEET, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(_fleet_backup)
	f.close()


## 按模块 uid 找它所属的刚体（面板开关回写、断言都用这一条）。
func _find_owner(arena, uid: int):
	for a in arena.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if is_instance_valid(m) and int(m.uid) == uid:
				return a
	return null


func _read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


func _make_copy(path: String) -> void:
	var f := FileAccess.open(TEMPLATE, FileAccess.READ)
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	doc["id"] = "strategy_%d_%d" % [CELL.x, CELL.y]
	doc["_strategy"] = {"cell": [CELL.x, CELL.y], "tag": "smoke", "template": TEMPLATE}
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(StrategyLevelForge.OUT_DIR))
	var w := FileAccess.open(path, FileAccess.WRITE)
	w.store_string(JSON.stringify(doc, "\t", false) + "\n")
	w.close()


func _cleanup(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _check(cond: bool, what: String) -> void:
	if cond:
		print("[smoke] PASS  %s" % what)
	else:
		_fail += 1
		print("[smoke] FAIL  %s" % what)
