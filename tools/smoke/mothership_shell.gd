extends Node2D

## 【测试工装 · 不属于引擎】W0 母舰船壳冒烟（DESIGN §25.10 W0 验收）。
##
## 测三条：
##   ① 空场 300 帧，母舰位移 < 1px（它没有核心、没有配对 = 没控制源，推力一律不出）；
##   ② 小载具能从**左舷坞门**开进船里（地板可通行、支撑成立、母舰不被蹬走）；
##   ③ 其它三边仍然是封闭的：小车低油门顶住上舷，进不去（也不能穿墙）。
##
## 用法：godot --headless --path . res://tools/smoke/mothership_shell.tscn
## 退出码 = 失败条数（0 = 全过）。
##
## 本场景**不加载 arena / game.gd**：母舰与车都是这里自己焊的，
## 所以它测的是船壳本身，不是某一关的摆场。

const Mothership = preload("res://game/prefabs/mothership.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")

## 静止验收：帧数与允许位移（像素）
const STATIC_FRAMES := 300
const MAX_DRIFT := 1.0
## 甲板行驶验收：帧数 / 至少要开出去多远 / 判定"已进船内"的 x
const DRIVE_FRAMES := 200
const MIN_TRAVEL := 40.0
const GATE_IN_X := -700.0
## 顶墙验收：帧数 / 外壳内侧的 y（车停在它下面才算被挡住）
const BLOCK_FRAMES := 240
const WALL_INNER_Y := 820.0
## 固定物理步长（本场景自己驱动 step_physics，不用引擎的 time_scale）
const STEP := 1.0 / 60.0

var _pass := 0
var _fail := 0
var _bake = null
var _mother = null


func _ready() -> void:
	print("[smoke] W0 母舰船壳 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	var bus := EventBusScript.new()
	var life := LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = life
	life.bake_ref = weakref(_bake)

	_mother = Mothership.spawn(_bake)
	if _mother == null:
		push_error("[smoke] 母舰没能焊出来，检查 content/data/hulls.json")
		await get_tree().process_frame
		get_tree().quit(99)
		return
	print("[smoke] 母舰就位：%d 块模块 · 质量 %.1f · 占地 %s" % [
		_mother.modules.size(), _mother.mass,
		str(Mothership.size_of(Mothership.blueprint()))])

	await _t_static()
	await _t_deck_drive()
	await _t_wall_blocks()

	print("[smoke] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## ① 静止：没有任何动力，300 帧内的位移必须小于 1px。
func _t_static() -> void:
	var from: Vector2 = _mother.global_position
	for _i in STATIC_FRAMES:
		await get_tree().physics_frame
		_mother.step_physics(STEP)
	var drift: float = _mother.global_position.distance_to(from)
	_ok(drift < MAX_DRIFT, "空场 300 帧位移 %.3f px < %.1f px" % [drift, MAX_DRIFT])
	_ok(not _mother.has_control_source(), "母舰没有控制源（无核心、没配对 → 一动不动）")
	# 碰撞形状数必须等于"墙"的块数：地板是可通行件，一块形状都不该有。
	var walls := 0
	for m in _mother.modules:
		if not m.is_passable():
			walls += 1
	_ok(_shape_count(_mother) == walls, "只有墙生成碰撞形状（%d 块）" % walls)
	# 外装甲是炮基座：每边一门炮，炮位由数据给，炮本身不进模块表。
	# §25.17 起船上还有履带与舰桥（普通模块，没有 contain），所以按 `get` 取。
	var guns := 0
	var barrels := 0
	var up_gun = null
	for m in _mother.modules:
		if m.get(&"contain") == null:
			continue
		guns += 1
		if m.mount_forward.is_equal_approx(Vector2.UP):
			up_gun = m
	for e in _mother.abilities:
		if e["module"].def.barrel_len > 0.0:
			barrels += 1
	_ok(guns == 4, "外装甲装上了 4 门炮（每边一门，炮不进模块表）")
	_ok(barrels == 4, "4 门炮的能力都被代理登记（炮管 %d 根）" % barrels)
	_ok(up_gun != null, "上侧炮基座的正向朝外（-Y）")
	# 船壳是地板：必须在**所有载具之前**画（而不是负 z —— 地面是宿主自己 _draw 的，
	# 负 z 会被画到地面底下，船就整个不见了，只剩看不见的碰撞体）。
	_ok(_mother.get_index() == 0,
		"船壳先于载具绘制（子列表第 %d 位）" % _mother.get_index())


## ② 坞门：小车从船**外**开进来（左舷有坞门，门洞按实际拆掉的跨度铺了甲板）。
##    · 能开进船内 = 门真的通（不是被外壳挡在外面）；
##    · support 指向母舰 = 支撑关系成立（踩在甲板上，摩擦按 surface_grip 算）；
##    · 母舰几乎不动 = 它不是魔毯那种悬浮平台。
##
## 油门只给 0.9：满油门会把终端速度顶到 430 px/s，撞上去会触发 §6.2.1 的极限受力
## 当场析构（BREAK_DV = 400）——那条规则本身没错，但它会让"被墙挡住"这条验收
## 变成"车没了"。
## 注意甲板 `surface_grip` 1800 是**粘附**、只在车不出力时生效（见 assembly.gd
## 的 `_apply_friction`）：这里一直推着油门，所以阻力仍按车自己的动摩擦算，
## 启停手感与翻倍前一致——这正是用户要的"甲板带走车，但不拖慢车"。
func _t_deck_drive() -> void:
	var car = _bake.spawn_component([
		{"def": DemoDefs.tank_tread(), "faction": Types.Faction.PLAYER},
	])
	# 落点在船外、正对左舷坞门（船占 ±900，门在 y 轴附近）。
	car.global_position = Vector2(-1150.0, 0.0)
	var from: Vector2 = car.global_position
	var ship_from: Vector2 = _mother.global_position
	var frame := InputFrame.new()
	frame.throttle = 0.9
	for _i in DRIVE_FRAMES:
		car.input_frame = frame
		await get_tree().physics_frame
		if not is_instance_valid(car):
			_ok(false, "小载具在开进坞门前就没了（第 %d 帧）" % _i)
			return
		car.step_physics(STEP)
		_mother.step_physics(STEP)
	var travel: float = car.global_position.distance_to(from)
	print("[smoke] 小车终点 %s（位移 %.1f px，速度 %.0f px/s）" % [
		str(car.global_position), travel, car.linear_velocity.length()])
	_ok(travel > MIN_TRAVEL, "小载具开动了 %.1f px" % travel)
	_ok(car.global_position.x > GATE_IN_X,
		"小车穿过坞门开进船内（x = %.1f > %.1f）" % [car.global_position.x, GATE_IN_X])
	_ok(car.support == _mother, "小载具踩在母舰甲板上（支撑关系成立）")
	# 母舰不是魔毯：魔毯是悬浮平台（抓地 0、被履带蹬会缓慢后滑），
	# 母舰的墙给了 grip 24000，车在甲板上蹬地的反作用每帧就被它自己的摩擦吃掉。
	# 这条是回归项：谁把船体改成悬浮口径，这里会立刻红。
	var ship_drift: float = _mother.global_position.distance_to(ship_from)
	_ok(ship_drift < 2.0, "甲板上的车没把母舰蹬走（母舰位移 %.3f px）" % ship_drift)


## ③ 外壳挡人：小车贴着上舷、用低油门（远低于 BREAK_DV）往上顶，
##   必须停在墙内侧，不能穿出去。坞门只开在左舷，其它三边仍然是封闭的。
func _t_wall_blocks() -> void:
	var car = _bake.spawn_component([
		{"def": DemoDefs.tank_tread(), "faction": Types.Faction.PLAYER},
	])
	car.global_position = Vector2(0.0, -500.0)
	# 车头朝 -Y（正对上舷内壁）。
	car.rotation = -PI * 0.5
	# 油门 0.85：推力刚过车自己的动摩擦 900，终端约 190 px/s——推得动，但撞上去
	# 远低于 BREAK_DV（400），所以"被挡住"不会被"车撞碎了"掩盖掉。
	var frame := InputFrame.new()
	frame.throttle = 0.85
	for _i in BLOCK_FRAMES:
		car.input_frame = frame
		await get_tree().physics_frame
		if not is_instance_valid(car):
			_ok(false, "小载具在顶墙时被撞没了（第 %d 帧）" % _i)
			return
		car.step_physics(STEP)
		_mother.step_physics(STEP)
	print("[smoke] 顶墙小车终点 %s（速度 %.0f px/s）" % [
		str(car.global_position), car.linear_velocity.length()])
	_ok(car.global_position.y > -WALL_INNER_Y,
		"外壳挡住了小载具（y = %.1f > -%.1f）" % [car.global_position.y, WALL_INNER_Y])


## 本刚体当前注册的碰撞形状数（调试用：墙有、地板没有）。
func _shape_count(asm) -> int:
	var n := 0
	for oid in asm.get_shape_owners():
		n += asm.shape_owner_get_shape_count(oid)
	return n


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[smoke] PASS  %s" % what)
	else:
		_fail += 1
		print("[smoke] FAIL  %s" % what)
