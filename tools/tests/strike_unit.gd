extends Node2D

## 【测试工装 · 不属于引擎】战略巡航导弹单测（DESIGN §25.14）。
##
## 测六组：
##   1) 计划会话：targeting → armed → strike 的状态推进、`clear()` 复位、目标点钳制。
##   2) 坐标映射：格内相对坐标 ↔ 战术关世界坐标是同一张矩形，来回不丢。
##   3) 进场点：四个方向各自落在**来的那一侧**边界上，且"进场点 → 目标"的方向 = 飞行方向。
##   4) 弹体与弹头：常规/核的爆炸档位、核辐射参数（半径更大、DoT 更低、持续更久），
##      以及**核辐射不做遮挡减伤**（`block_scale` 拉满后装甲件挡不掉份额）。
##   5) 目标标记：`CruiseTarget` 没有碰撞、`destroy()` 后析构。
##   6) 核弹 EMP 环（DESIGN EW 第 8 条）：第三段在最外面；圈内全模块抬干扰条、
##      圈外不碰；非 ACTIVE 不碰；核心打满走 C1 禁用通道由 lifecycle.jam 承担。
##
## 用法：godot --headless --path . res://tools/tests/strike_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const CruiseMissile = preload("res://game/prefabs/cruise_missile.gd")
const CruiseTarget = preload("res://game/prefabs/cruise_target.gd")
const StrikeMission = preload("res://game/prefabs/strike_mission.gd")
const TypesG = preload("res://engine/core/types.gd")

var _pass := 0
var _fail := 0


## 假主机：导演只读 `bake / lifecycle / assemblies`，观瞄模式连这些都不碰。
class FakeHost extends Node2D:
	var bake = null
	var lifecycle = null
	var assemblies: Array = []
	var player_assembly = null


## EMP 环测试用：录下每一笔 jam 的鸭子类型 lifecycle。
class FakeLifecycle:
	var calls: Array = []
	func jam(assembly, module, amount: float) -> void:
		calls.append([assembly, module, amount])


## EMP 环测试用：带 modules 的假装配体（位置就是 Node2D 的 position）。
class FakeBody extends Node2D:
	var modules: Array = []


func _ready() -> void:
	print("[test] 巡航导弹 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_t_plan_state()
	_t_mapping()
	_t_entry_points()
	_t_warheads()
	_t_no_cover_radiation()
	_t_emp_ring()
	await _t_target()
	_t_targeting_input()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- ① 计划会话

func _t_plan_state() -> void:
	StrikePlan.clear()
	_ok(not StrikePlan.is_active(), "初始状态：没有计划")

	StrikePlan.begin_targeting(Vector2i(3, 4), StrikePlan.WARHEAD_NUKE)
	_ok(StrikePlan.mode == StrikePlan.MODE_TARGETING, "选中格子 → targeting")
	_ok(StrikePlan.cell == Vector2i(3, 4), "记住了目标格 (3,4)")
	_ok(StrikePlan.warhead == StrikePlan.WARHEAD_NUKE, "记住了弹头选择")

	StrikePlan.set_target(Vector2(1.4, -0.3))
	_ok(StrikePlan.mode == StrikePlan.MODE_ARMED, "点完目标 → armed（回战略图等飞行）")
	_ok(StrikePlan.target_uv.x <= StrikePlan.UV_MAX + 1e-5
		and StrikePlan.target_uv.y >= StrikePlan.UV_MIN - 1e-5,
		"目标点钳在格内可落范围里（%s）" % str(StrikePlan.target_uv))

	StrikePlan.begin_strike(Vector2(3.0, 4.0), StrikePlan.WARHEAD_HE)
	_ok(StrikePlan.mode == StrikePlan.MODE_STRIKE, "起飞 → strike")
	_ok(absf(StrikePlan.travel_dir.length() - 1.0) < 0.001, "进场方向被归一化")

	StrikePlan.clear()
	_ok(not StrikePlan.is_active() and StrikePlan.warhead == StrikePlan.WARHEAD_HE,
		"clear() 复位成空计划")


# ---------------------------------------------------------------- ② 坐标映射

func _t_mapping() -> void:
	var r: Rect2 = StrikePlan.ARENA_BOUNDS
	_ok(StrikePlan.world_from_uv(Vector2(0.0, 0.0)) == r.position, "uv(0,0) = 场地左上角")
	_ok(StrikePlan.world_from_uv(Vector2(1.0, 1.0)) == r.end, "uv(1,1) = 场地右下角")
	_ok(StrikePlan.world_from_uv(Vector2(0.5, 0.5)) == r.get_center(), "uv(0.5,0.5) = 场地中心")

	var samples := [Vector2(0.13, 0.77), Vector2(0.5, 0.5), Vector2(0.92, 0.08)]
	var max_err := 0.0
	for uv in samples:
		var back: Vector2 = StrikePlan.uv_from_world(StrikePlan.world_from_uv(uv))
		max_err = maxf(max_err, (back - uv).length())
	_ok(max_err < 0.0001, "uv → 世界 → uv 往返误差 < 0.0001（实际 %.6f）" % max_err)

	StrikePlan.begin_targeting(Vector2i(0, 0))
	StrikePlan.set_target(Vector2(-3.0, 9.0))
	_ok(StrikePlan.target_uv == Vector2(StrikePlan.UV_MIN, StrikePlan.UV_MAX),
		"格外的点击被钳进可落范围")


# ---------------------------------------------------------------- ③ 进场点

func _t_entry_points() -> void:
	var target := Vector2(120.0, -240.0)
	var cases := [
		{"dir": Vector2.RIGHT, "axis": "x", "edge": StrikePlan.ARENA_BOUNDS.position.x},
		{"dir": Vector2.LEFT, "axis": "x", "edge": StrikePlan.ARENA_BOUNDS.end.x},
		{"dir": Vector2.DOWN, "axis": "y", "edge": StrikePlan.ARENA_BOUNDS.position.y},
		{"dir": Vector2.UP, "axis": "y", "edge": StrikePlan.ARENA_BOUNDS.end.y},
	]
	for c in cases:
		var dir: Vector2 = c["dir"]
		var at: Vector2 = StrikePlan.entry_point(target, dir)
		var got: float = at.x if String(c["axis"]) == "x" else at.y
		_ok(absf(got - float(c["edge"])) <= StrikePlan.ENTRY_INSET + 0.5,
			"方向 %s 从对应边界进场（坐标 %.1f，边界 %.1f）" % [str(dir), got, float(c["edge"])])
		var back: Vector2 = (target - at).normalized()
		_ok(back.dot(dir) > 0.999, "方向 %s 的进场点 → 目标 与飞行方向一致" % str(dir))

	# 斜着飞：进场点就是射线打到的那个点（2026-12-23 用户定：斜着来就斜着进场）。
	# 以前这里按"同一条边的同比例位置"把另一轴掰回目标坐标，于是导弹永远是正的飞进来。
	var diag := Vector2(1.0, 1.0).normalized()
	var at2: Vector2 = StrikePlan.entry_point(Vector2.ZERO, diag)
	var inner := StrikePlan.ARENA_BOUNDS.grow(-StrikePlan.ENTRY_INSET)
	_ok(absf(at2.y - inner.position.y) <= 1.0, "自左上飞入：进场点在对应边界上（%s）" % str(at2))
	_ok(absf(at2.x - inner.position.x) <= 1.0, "斜飞落在内框角上（x 也被推到边，不再掰回目标 x）")
	var to_target := (Vector2.ZERO - at2).normalized()
	_ok(to_target.dot(diag) > 0.999, "进场点 → 目标 与飞行方向同向（斜的就是斜的）")
	# 非 45° 的斜角同样不许被掰正
	var skew := Vector2(1.0, -2.0).normalized()
	var at3: Vector2 = StrikePlan.entry_point(Vector2.ZERO, skew)
	var on_edge := absf(at3.x - inner.position.x) <= 1.0 or absf(at3.x - inner.end.x) <= 1.0 \
		or absf(at3.y - inner.position.y) <= 1.0 or absf(at3.y - inner.end.y) <= 1.0
	_ok(on_edge, "斜飞进场点落在内框边上（%s）" % str(at3))
	_ok((Vector2.ZERO - at3).normalized().dot(skew) > 0.999, "任意斜角的进场方向都不被掰正")


# ---------------------------------------------------------------- ④ 弹头

func _t_warheads() -> void:
	var he: ModuleDef = CruiseMissile.def_for(StrikePlan.WARHEAD_HE)
	var nuke: ModuleDef = CruiseMissile.def_for(StrikePlan.WARHEAD_NUKE)

	_ok(he.grenade and absf(he.gravity) < 0.001,
		"常规弹走高度通道但不受重力（下降由进场高度定）")
	_ok(he.ballistic and he.min_speed == 0.0, "弹体是抛射体、不会因为掉速自毁")
	_ok(he.layout_error() == "", "单模块布局合法（关于前向轴对称）")
	_ok(he.explode_radius > 0.0 and he.explode_dps > 0.0, "常规弹有战斗部（半径/伤害都 > 0）")

	var he_r: float = he.explode_radius
	var nuke_r: float = nuke.explode_radius
	_ok(nuke_r > he_r, "核的普通爆炸比常规稍大（%.0f > %.0f）" % [nuke_r, he_r])
	_ok(nuke_r < float(CruiseMissile.radiation_spec()["radius"]),
		"核辐射半径大于普通爆炸（两段范围伤害）")

	var rad: Dictionary = CruiseMissile.radiation_spec()
	_ok(float(rad["radius"]) > nuke_r, "辐射圈比爆炸圈大")
	_ok(float(rad["dps"]) < nuke.explode_dps, "辐射是低 DoT（低于爆炸伤害）")
	_ok(float(rad["lifetime"]) >= 5.0, "辐射持续很久（≥5s）")
	_ok(float(rad["impulse"]) == 0.0, "辐射不推人（纯伤害）")

	_ok(StrikePlan.warhead_label(StrikePlan.WARHEAD_HE).contains("常规")
		and StrikePlan.warhead_label(StrikePlan.WARHEAD_NUKE).contains("核"),
		"两种弹头有可读的名字")


# ---------------------------------------------------------------- ⑤ 无遮挡减伤

func _t_no_cover_radiation() -> void:
	var parent := Node2D.new()
	add_child(parent)
	var d: DamageNature = CruiseMissile.spawn_radiation(parent, Vector2.ZERO, null)
	_ok(d != null, "核辐射区能建出来")
	if d == null:
		return
	_ok(absf(d.block_scale - CruiseMissile.NO_COVER) < 1.0, "辐射区把遮挡换算标定拉到满（不做减伤）")
	_ok(d.dps == float(CruiseMissile.radiation_spec()["dps"]), "辐射区的 dps 取自参数表")

	# 一块满血厚装甲：普通爆炸能挡掉一大截，核辐射一点都挡不掉
	var def := ModuleDef.new()
	def.polygon = ModuleDef.make_rect(200.0, 40.0)
	def.armor = 200.0
	def.hp = 100.0
	var m := ArtifactModule.new(def, 1)
	m.hp = 100.0
	var blocked_rad: float = d._block_amount(m)
	_ok(blocked_rad < 0.0001, "核辐射：装甲 200 也挡不掉份额（实际 %.6f）" % blocked_rad)

	var normal := DamageNature.make_explosion(Vector2.ZERO, 100.0, 1.0, 0.1, null)
	var blocked_normal: float = normal._block_amount(m)
	_ok(blocked_normal > 0.5, "普通爆炸：同一块装甲照样挡掉大半（实际 %.3f）" % blocked_normal)
	normal.free()
	d.free()


# ---------------------------------------------------------------- ⑥ EMP 环

func _t_emp_ring() -> void:
	var emp: Dictionary = CruiseMissile.emp_spec()
	var rad: Dictionary = CruiseMissile.radiation_spec()
	_ok(float(emp["radius"]) > float(rad["radius"]),
		"EMP 环在最外面（%.0f > 辐射 %.0f）" % [float(emp["radius"]), float(rad["radius"])])
	# 半径锚（2026-12-27 用户定稿）：第七码头（3120²）面积的三分之一换算的圆
	var anchored := sqrt(3120.0 * 3120.0 / 3.0 / PI)
	_ok(absf(float(emp["radius"]) - anchored) < 1.0,
		"EMP 半径锚 = 第七码头面积 1/3（%.0f ≈ %.1f）" % [float(emp["radius"]), anchored])
	_ok(float(emp["jam"]) >= 1.0, "干扰条一次抬满（+%.1f ≥ 1.0）" % float(emp["jam"]))

	# 功能测试：圈里全模块抬条、圈外不碰、非 ACTIVE 不碰、null lifecycle 不崩
	var host := FakeHost.new()
	add_child(host)

	var near := FakeBody.new()
	near.position = Vector2(120.0, 0.0)          # 圈内
	var far := FakeBody.new()
	far.position = Vector2(6000.0, 0.0)          # 圈外
	var def := ModuleDef.new()
	def.polygon = ModuleDef.make_rect(30.0, 30.0)
	var dead_def := ModuleDef.new()
	dead_def.polygon = ModuleDef.make_rect(30.0, 30.0)
	for i in 3:
		var m := ArtifactModule.new(def, i + 1)
		near.modules.append(m)
	var dead := ArtifactModule.new(dead_def, 4)
	dead.state = TypesG.State.WRECK
	near.modules.append(dead)
	far.modules.append(ArtifactModule.new(def, 5))
	host.assemblies = [near, far]

	var lc: FakeLifecycle = FakeLifecycle.new()
	var hit: int = CruiseMissile.spawn_emp(host, Vector2.ZERO, lc)
	_ok(hit == 1, "只数圈内的装配体（%d 台）" % hit)
	_ok(lc.calls.size() == 3, "圈内 3 块 ACTIVE 全部抬条、WRECK 不碰（实际 %d 笔）" % lc.calls.size())
	var amounts_ok := true
	for c in lc.calls:
		if c[0] != near or c[2] != float(emp["jam"]):
			amounts_ok = false
	_ok(amounts_ok, "每笔 jam 都带满额抬升量且记在被波及装配体上")

	_ok(CruiseMissile.spawn_emp(host, Vector2.ZERO, null) == 1, "null lifecycle 只数人头不崩")
	_ok(CruiseMissile.spawn_emp(null, Vector2.ZERO, lc) == -1, "空宿主返回 -1 不崩")

	host.free()


# ---------------------------------------------------------------- ⑥ 目标标记

func _t_target() -> void:
	var host := Node2D.new()
	add_child(host)
	var t = CruiseTarget.new()
	t.setup_target(host, Vector2(300.0, -120.0), 30.0, "打击点")
	add_child(t)
	await get_tree().process_frame
	_ok(not (t is CollisionObject2D), "打击目标不是碰撞对象（不影响物理）")
	_ok(t.global_position == Vector2(300.0, -120.0), "打击目标摆在目标点上")
	_ok(absf(t.radius - 30.0) < 0.001, "记住了判定半径")

	t.destroy("单测")
	await get_tree().process_frame
	_ok(not is_instance_valid(t), "destroy() 之后目标标记析构")


# ---------------------------------------------------------------- ⑦ 观瞄输入

## 观瞄模式必须把输入整段接管：观瞄时**场上没有玩家载具**，
## 任何按键/点击落到 arena 都只会走进"操作一台不存在的车"的分支。
func _t_targeting_input() -> void:
	StrikePlan.begin_targeting(Vector2i(2, 2), StrikePlan.WARHEAD_HE)
	var host := FakeHost.new()
	add_child(host)
	var m = StrikeMission.new()
	add_child(m)
	m.setup(host)
	_ok(m.mode == StrikePlan.MODE_TARGETING, "导演进入 targeting 模式")

	# ① 观瞄相机：没有玩家载具，镜头由鼠标驱动
	var cam = m.get("_cam")
	_ok(is_instance_valid(cam) and cam.enabled, "观瞄建了一台启用中的自由相机")
	if is_instance_valid(cam):
		_ok(cam.global_position == StrikePlan.ARENA_BOUNDS.get_center(), "相机从场地中心起步")
	_ok(m._pan_axis(0.0, 500.0) == 0.0, "鼠标在中心：镜头不动")
	_ok(m._pan_axis(500.0, 500.0) > 0.99, "鼠标贴右边的顶速归一为 1")
	_ok(m._pan_axis(-500.0, 500.0) < -0.99, "鼠标贴左边：反向顶速")
	_ok(m._pan_axis(30.0, 500.0) == 0.0, "中心死区内不抖")

	var left := InputEventMouseButton.new()
	left.button_index = MOUSE_BUTTON_LEFT
	left.pressed = true
	_ok(m.wants_input(left), "观瞄时吞掉左键（不许开火）")

	var right := InputEventMouseButton.new()
	right.button_index = MOUSE_BUTTON_RIGHT
	right.pressed = true
	_ok(m.wants_input(right), "观瞄时连右键也吞（没有载具可操作）")

	var esc := InputEventKey.new()
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	_ok(m.wants_input(esc), "观瞄时吞掉 Esc（取消回战略图）")

	var enter := InputEventKey.new()
	enter.keycode = KEY_ENTER
	enter.pressed = true
	_ok(m.wants_input(enter), "观瞄时吞掉 Enter（不许重开这一局）")

	var move := InputEventKey.new()
	move.keycode = KEY_W
	move.pressed = true
	_ok(m.wants_input(move), "观瞄时普通按键也吞（没有车可开）")

	m.free()

	StrikePlan.begin_strike(Vector2.RIGHT, StrikePlan.WARHEAD_HE)
	var m2 = StrikeMission.new()
	add_child(m2)
	m2.setup(host)
	_ok(m2.mode == StrikePlan.MODE_STRIKE, "打击模式不走观瞄")
	_ok(m2.wants_input(left), "观测打击同样吞输入（场上没有玩家载具）")
	_ok(is_instance_valid(m2.get("_cam")), "观测打击自带相机（镜头跟导弹，不跟车）")
	m2.free()
	StrikePlan.clear()


# ---------------------------------------------------------------- 工装

func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
