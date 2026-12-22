extends Node2D

## 【测试工装 · 不属于引擎】装配中心（DESIGN §26.13）：生产 / 库存 / 加装 / 新建 / 对接。
##
## 这一层测"规则 + 界面接线"，判据全在引擎侧：
##   * `BuildPlan`：端口占用由几何算（接上就不再是空闲端口）、吸附后两端点重合且法线相反；
##   * 生产：代价来自 `CostModel`（面积 × 材质），产物进账本库存，弹种被拒；
##   * 新建：任意 `is_core` 件都能起步，非核心被拒，重名加后缀；
##   * 加装：工作构图提交成模块行，镜像轴能往返；
##   * 对接：另一台整组刚体搬迁接到空闲端口，`merge_records` 并成一条记录。
##
## 用法：godot --headless --path . res://tools/tests/fleet_assembly_unit.tscn
## 退出码 = 失败条数（0 = 全过）。会动真实存档：先备份、测完写回。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const BuildPlan = preload("res://game/prefabs/build_plan.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const FleetConfigScene = preload("res://game/scenes/fleet_config.tscn")
const GarageScene = preload("res://game/scenes/garage.tscn")
const BuildFile = preload("res://game/prefabs/build_file.gd")
## 只为确认两个界面脚本都能编译（车库与装配间共用 `build_plan`）
const GarageScript = preload("res://game/scenes/garage.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const VehiclesScript = preload("res://game/prefabs/vehicles.gd")

var _pass := 0
var _fail := 0
var _backup := {}
var _bake = null


func _ready() -> void:
	_backup[PlayerFleet.PATH] = _read_text(PlayerFleet.PATH)
	_backup[PlayerFleet.LEGACY_PATH] = _read_text(PlayerFleet.LEGACY_PATH)
	_remove(PlayerFleet.PATH)
	_remove(PlayerFleet.LEGACY_PATH)
	PlayerFleet.clear()

	var bus := EventBusScript.new()
	var life := LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = life
	life.bake_ref = weakref(_bake)

	_t_plan_geometry()
	_t_production()
	_t_create_vehicle()
	_t_install_commit()
	_t_mirror_roundtrip()
	_t_dock()
	_t_prefab_mates()
	await _t_garage_export()
	await _t_direct_grab_ciws()
	await _t_ui_flow()

	PlayerFleet.clear()
	_restore()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- ① 摆放与吸附

func _t_plan_geometry() -> void:
	var core = ModuleDefs.get_module(&"core:demo_hull")
	_check(core != null and core.is_core, "基准车体取得到且是核心")
	_check(core.ports.size() == 4, "车体有 4 个端口（%d）" % core.ports.size())
	var plan := BuildPlan.new()
	plan.add(core, Transform2D.IDENTITY, PlayerFleet.make_row(core, Transform2D.IDENTITY), true)
	var free := plan.free_ports()
	_check(free.size() == 4, "空车的 4 个端口都是空闲的（%d）" % free.size())

	# 指着车顶那对插座吸一件侧裙：端口点重合、法线相反
	var top := _nearest_port(free, Vector2(0.0, -16.0))
	var skirt = ModuleDefs.get_module(&"core:demo_skirt")
	var snap: Dictionary = plan.snap(skirt, Transform2D(0.0, Vector2(0.0, -30.0)), top["pos"])
	_check(not snap.is_empty(), "靠近端口时吸得上")
	if snap.is_empty():
		return
	var self_port = (snap["def"] as ModuleDef).port(StringName(String(snap["self_port"])))
	var target_normal: Vector2 = top["normal"]
	var world: Transform2D = snap["xform"]
	var p_at: Vector2 = world * self_port.pos
	_check(p_at.distance_to(top["pos"]) < 0.01, "吸附后两个端口点重合")
	_check((self_port.normal.rotated(world.get_rotation())).dot(target_normal) < -0.99,
		"吸附后两个端口法线相反")

	plan.add(snap["def"], snap["xform"])
	_check(plan.mates().size() == 1, "接上的端口对被几何推导出来（%d）" % plan.mates().size())
	var still_free := false
	for f in plan.free_ports():
		if int(f["index"]) == 0 and String(f["port"].id) == "top":
			still_free = true
	_check(not still_free, "接过的端口不再是空闲端口（端口 1:1）")

	# 拆下后端口恢复空闲
	plan.remove_at(1)
	_check(plan.free_ports().size() == 4, "拆下后 4 个端口又都空闲了")

	var rows: Array = plan.rows(true)
	_check(rows.size() == 1 and int((rows[0] as Dictionary)["mate"]["to"]) == -1,
		"只剩车体时 mate.to = -1")
	_check(bool((rows[0] as Dictionary).get("alive", false)), "回写的行还带着 alive")

	# 同一份 mate 表要过车库导出的 1:1 校验（build 文件的键是 `module`，账本行的键是 `def`）
	plan.add(snap["def"], snap["xform"])
	var data_rows: Array = plan.rows(true)
	var export_rows: Array = []
	for i in data_rows.size():
		var rr: Dictionary = data_rows[i]
		export_rows.append({
			"module": String(rr["def"]), "role": "hull" if i == 0 else "",
			"mirror": rr.get("mirror", false), "pos": rr["pos"], "rot": rr["rot"],
			"mate": rr["mate"],
		})
	var bad := BuildFile.validate({"modules": export_rows})
	_check(bad.is_empty(), "工作构图能通过 build 文件的 1:1 校验（%s）" % bad)


## 离 `toward` 最近的空闲端口。
func _nearest_port(ports: Array, toward: Vector2) -> Dictionary:
	var best: Dictionary = {}
	var best_d := INF
	for f in ports:
		var d: float = (f["pos"] as Vector2).distance_to(toward)
		if d < best_d:
			best_d = d
			best = f
	return best


# ---------------------------------------------------------------- ② 生产与库存

func _t_production() -> void:
	var q: Dictionary = PlayerFleet.produce_quote(&"core:demo_hull")
	_check(bool(q["ok"]), "生产报价算得出来")
	var cost: Dictionary = q["cost"]
	_check(int(cost.get("parts", 0)) > 0, "生产要花零件（%d）" % int(cost.get("parts", 0)))
	_check(int(cost.get("materials", 0)) > 0, "生产要花材料（%d）" % int(cost.get("materials", 0)))
	var raw: float = float(PlayerFleet.resources().get("parts", 0.0))

	var r: Dictionary = PlayerFleet.produce_module(&"core:demo_skirt")
	_check(bool(r["ok"]), "生产一件侧裙成功（%s）" % String(r["reason"]))
	_check(PlayerFleet.stock_count(&"core:demo_skirt") == 1, "库存多了一件（%d）"
		% PlayerFleet.stock_count(&"core:demo_skirt"))
	_check(is_equal_approx(raw, float(PlayerFleet.resources().get("parts", 0.0))),
		"调试模式下照常报代价但不真扣")

	var r2: Dictionary = PlayerFleet.produce_module(&"core:demo_skirt")
	_check(bool(r2["ok"]) and PlayerFleet.stock_count(&"core:demo_skirt") == 2,
		"再生产一件 → 2 件（%d）" % PlayerFleet.stock_count(&"core:demo_skirt"))

	var over: Dictionary = PlayerFleet.take_module_stock(&"core:demo_skirt", 3)
	_check(not bool(over["ok"]), "取不出比库存更多的件")
	_check(PlayerFleet.stock_count(&"core:demo_skirt") == 2, "取件失败时库存不变（%d）"
		% PlayerFleet.stock_count(&"core:demo_skirt"))

	var ammo: Dictionary = PlayerFleet.produce_module(&"core:bullet")
	_check(not bool(ammo["ok"]), "弹种不能进模块库存（%s）" % String(ammo["reason"]))


# ---------------------------------------------------------------- ③ 新建载具

func _t_create_vehicle() -> void:
	var bad: Dictionary = PlayerFleet.create_vehicle("", &"core:demo_skirt")
	_check(not bool(bad["ok"]), "非核心件不能当新载具的起点（%s）" % String(bad["reason"]))

	var r: Dictionary = PlayerFleet.create_vehicle("测试车", &"core:demo_hull")
	_check(bool(r["ok"]), "新载具从一颗核心起步（%s）" % String(r["reason"]))
	var id := String(r["id"])
	var rec: Dictionary = PlayerFleet.find(id)
	_check(not rec.is_empty(), "新载具进了账本（%s）" % id)
	var rows: Array = rec.get("modules", [])
	_check(rows.size() == 1, "新载具只有一块（核心），共 %d" % rows.size())
	if rows.size() == 1:
		_check(bool((rows[0] as Dictionary).get("core", false)), "那一块就是核心")
		_check(float((rows[0] as Dictionary).get("mass", 0.0)) > 0.0,
			"行里有物理量（质量 %.3f）" % float((rows[0] as Dictionary).get("mass", 0.0)))
	_check(bool(PlayerFleet.deploy_state(rec)["leader"]), "带核的新载具能当队长")

	var again: Dictionary = PlayerFleet.create_vehicle("测试车", &"core:demo_hull")
	_check(String(again["id"]) == "测试车#2", "重名自动加后缀（%s）" % String(again["id"]))


# ---------------------------------------------------------------- ④ 加装提交

func _t_install_commit() -> void:
	var r: Dictionary = PlayerFleet.create_vehicle("改装件", &"core:demo_hull")
	var id := String(r["id"])
	var stock0 := PlayerFleet.stock_count(&"core:demo_skirt")

	var rec: Dictionary = PlayerFleet.find(id)
	var plan := BuildPlan.new()
	plan.load_rows(rec.get("modules", []), func(row): return PlayerFleet.module_def_of_row(row))
	_check(plan.items.size() == 1, "工作构图从记录行加载出 1 块")
	var top := _nearest_port(plan.free_ports(), Vector2(0.0, -16.0))
	var skirt = ModuleDefs.get_module(&"core:demo_skirt")
	var snap: Dictionary = plan.snap(skirt, Transform2D(0.0, Vector2(0.0, -30.0)), top["pos"])
	_check(not snap.is_empty(), "加装时吸得上车顶端口")
	if snap.is_empty():
		return
	plan.add(snap["def"], snap["xform"], PlayerFleet.make_row(snap["def"], snap["xform"]))

	var before := _count_defs(rec.get("modules", []))
	var after := _count_defs(plan.rows())
	_check(int(after.get("core:demo_skirt", 0)) - int(before.get("core:demo_skirt", 0)) == 1,
		"工作构图比记录多一件侧裙")

	var w: Dictionary = PlayerFleet.set_rows(id, plan.rows())
	_check(bool(w["ok"]) and int(w["modules"]) == 2, "提交后记录 2 块（%s）" % String(w["reason"]))
	_check(PlayerFleet.stock_count(&"core:demo_skirt") == stock0,
		"set_rows 只改账本，不碰库存（%d）" % PlayerFleet.stock_count(&"core:demo_skirt"))
	var asm = PlayerFleet.instantiate(_bake, id)
	_check(is_instance_valid(asm) and asm.modules.size() == 2, "提交后能实例化成 2 块")
	if is_instance_valid(asm):
		var xf: Transform2D = asm.modules[1].local_xform
		_check(xf.origin.length() > 0.0, "新件落在离开原点的位置上")
		asm.queue_free()

	var empty: Dictionary = PlayerFleet.set_rows(id, [])
	_check(not bool(empty["ok"]), "不能把一台车提交成空列表")


## 模块行按 def id 计数。
func _count_defs(rows: Array) -> Dictionary:
	var out := {}
	for r in rows:
		if not (r is Dictionary) or not bool((r as Dictionary).get("alive", true)):
			continue
		var key := String((r as Dictionary).get("def", ""))
		out[key] = int(out.get(key, 0)) + 1
	return out


# ---------------------------------------------------------------- ⑤ 镜像往返

func _t_mirror_roundtrip() -> void:
	var r: Dictionary = PlayerFleet.create_vehicle("镜像车", &"core:demo_hull")
	var id := String(r["id"])
	var rec: Dictionary = PlayerFleet.find(id)
	var rows: Array = (rec.get("modules", []) as Array).duplicate(true)
	var mirror_def = ModuleDefs.get_module(&"core:demo_skirt", {}, -1, &"x")
	var row: Dictionary = PlayerFleet.make_row(mirror_def, Transform2D(0.0, Vector2(30.0, 0.0)))
	_check(String(row.get("mirror", "")) == "x", "镜像件的行记下了轴（%s）"
		% String(row.get("mirror", "")))
	rows.append(row)
	var w: Dictionary = PlayerFleet.set_rows(id, rows)
	_check(bool(w["ok"]), "带镜像行的构图提交成功")
	var back = PlayerFleet.module_def_of_row(
		(PlayerFleet.find(id).get("modules", []) as Array)[1])
	_check(back != null and String(back.mirror_axis) == "x",
		"按行重建回来的还是上下镜像件（%s）"
		% (String(back.mirror_axis) if back != null else "null"))
	if back != null:
		_check(back.mirrored, "镜像标记没丢（不给逻辑，只给界面）")


# ---------------------------------------------------------------- ⑥ 对接

func _t_dock() -> void:
	var a: Dictionary = PlayerFleet.create_vehicle("对接A", &"core:demo_hull")
	var b: Dictionary = PlayerFleet.create_vehicle("对接B", &"core:demo_hull")
	var aid := String(a["id"])
	var bid := String(b["id"])
	var rec_a: Dictionary = PlayerFleet.find(aid)
	var rec_b: Dictionary = PlayerFleet.find(bid)
	var plan_a := BuildPlan.new()
	plan_a.load_rows(rec_a.get("modules", []), func(row): return PlayerFleet.module_def_of_row(row))
	var slot := _nearest_port(plan_a.free_ports(), Vector2(34.0, 0.0))
	var res: Dictionary = BuildPlan.mated_rows(rec_b.get("modules", []),
		func(row): return PlayerFleet.module_def_of_row(row), 0, &"front",
		slot["pos"], slot["normal"])
	_check(bool(res["ok"]), "对接的整组位姿算得出来（%s）" % String(res["reason"]))
	if not bool(res["ok"]):
		return
	var moved: Array = res["rows"]
	_check(float((moved[0] as Dictionary)["pos"][0]) != 0.0
		or float((moved[0] as Dictionary)["pos"][1]) != 0.0,
		"对方整组被搬到了插座上（%s）" % str((moved[0] as Dictionary)["pos"]))

	var merged: Array = (rec_a.get("modules", []) as Array).duplicate(true)
	for row in moved:
		merged.append(row)
	var m: Dictionary = PlayerFleet.merge_records(aid, bid, merged)
	_check(bool(m["ok"]), "对接写进账本（%s）" % String(m["reason"]))
	_check(PlayerFleet.find(bid).is_empty(), "对方已从舰队删除")
	_check((PlayerFleet.find(aid).get("modules", []) as Array).size() == 2, "并成了一台 2 块的车")
	_check(PlayerFleet.has_core(PlayerFleet.find(aid)), "并完还有活核（能开）")

	var self_merge: Dictionary = PlayerFleet.merge_records(aid, aid, merged)
	_check(not bool(self_merge["ok"]), "不能和自己对接")


# ---------------------------------------------------------------- ⑦ 车库仍能导出

## 车库现在也走 `BuildPlan`（抽取共用模型之后）：吸附 → 落位 → 导出 → 自校验，
## 这一条链断了就等于把老功能弄坏了，所以必须在这里钉住。
func _t_garage_export() -> void:
	var g = GarageScene.instantiate()
	add_child(g)
	await get_tree().process_frame
	_check(g._plan.items.size() == 1, "车库开局只有基准车体")
	g._mouse = g._center + Vector2(0.0, -16.0) * g._zoom
	g._spawn(&"core:demo_skirt")
	_check(g._held.has("snap"), "车库托盘件靠近车顶端口时吸上")
	g._drop()
	_check(g._plan.items.size() == 2, "松手后车库构图 2 块")
	var err: String = g._export_json("测试导出_装配")
	_check(err.is_empty(), "车库导出成功（%s）" % err)
	_check(BuildFile.check("测试导出_装配").is_empty(), "车库导出的文件自己校验通过")
	BuildFile.discard("测试导出_装配")
	g.queue_free()
	await get_tree().process_frame


# ---------------------------------------------------------------- ⑦ 直接按住车上的件

## 用户 2026-12-18 实测：初始载具车尾近防塔（26×26、当时**没有端口**、中心离接缝十几像素）
## 直接长按抓不起来。这里复现同一几何，钉住两条：
##   ① 没点接缝而是按在模块上 → 直接进改装并拿起它（不必先点左栏「加装…」）；
##   ② 近防塔离接缝 12 px 也不会被判成"点接缝"（模块优先，接缝要 6 px 内才抢）。
func _t_direct_grab_ciws() -> void:
	var r: Dictionary = PlayerFleet.create_vehicle("近防车", &"core:demo_hull")
	var id := String(r["id"])
	var def = ModuleDefs.get_module(&"core:w3_ciws_turret")
	_check(def != null, "近防塔定义取得到")
	if def == null:
		return
	_check(def.ports.size() == 2 and def.port(&"base") != null and def.port(&"rear") != null,
		"近防塔两个对接接口都在（base / rear，%d 个）" % def.ports.size())
	var rows: Array = (PlayerFleet.find(id).get("modules", []) as Array).duplicate(true)
	rows.append(PlayerFleet.make_row(def, Transform2D(0.0, Vector2(-46.0, 0.0))))
	PlayerFleet.set_rows(id, rows)

	var sv = FleetConfigScene.instantiate()
	add_child(sv)
	for i in 3:
		await get_tree().process_frame
	sv._select(id)
	await get_tree().process_frame
	_check(sv._body.modules.size() == 2, "实例化出 2 块（车体 + 近防塔）")
	var local := Vector2(-46.0, 0.0) + def.polygon_centroid()
	var screen: Vector2 = (sv._stage.transform * sv._body.transform) * local
	var down := InputEventMouseButton.new()
	down.button_index = MOUSE_BUTTON_LEFT
	down.pressed = true
	down.position = screen
	sv._gui_input(down)
	await get_tree().process_frame
	_check(sv._plan != null, "按住车上的近防塔就进了改装模式（不用先点「加装…」）")
	_check(not sv._held.is_empty(), "近防塔被拿在手上")
	_release_at(sv, screen)
	await get_tree().process_frame
	_check(sv._held.is_empty() and sv._plan != null and sv._plan.items.size() == 1,
		"原地松手 = 拆下（近防塔离开构图）")
	_check(PlayerFleet.stock_count(&"core:w3_ciws_turret") == 1, "拆下的近防塔进了库存")

	# ⑧ 装回去：**必须对准接口**（用户 2026-12-18 更正：没有裸露接口就没有对接，
	#    接触不算连接；近防塔原来缺的是内容数据里的 `mount.ports`）
	var rear := _nearest_port(sv._plan.free_ports(), Vector2(-34.0, 0.0))
	_check(String(rear["port"].id) == "rear", "车体尾部有对接端口（%s）" % String(rear["port"].id))
	sv._hold_from_stock("core:w3_ciws_turret")
	_check(PlayerFleet.stock_count(&"core:w3_ciws_turret") == 0, "拿起时当场扣押")
	sv._mouse = sv._stage.transform * (rear["pos"] as Vector2)
	sv._update_held()
	_check(sv._held.has("snap"), "近防塔的 base 口吸到了车体 rear 口")
	sv._drop_held()
	_check(sv._plan.items.size() == 2, "对准接口后装回车上")
	var tail_x := 0.0
	for it in sv._plan.items:
		if String(it.def.id) == "core:w3_ciws_turret":
			tail_x = (it.xform as Transform2D).origin.x
	_check(absf(tail_x + 47.0) < 0.01, "吸附把它摆到车尾外侧（x=%.2f）" % tail_x)

	# ⑨ 对着空地松手 = 没接口可对 → 退回库存，不凭空装上去
	PlayerFleet.add_module_stock(&"core:w3_ciws_turret", 1)
	sv._hold_from_stock("core:w3_ciws_turret")
	sv._mouse = sv._stage.transform * Vector2(400.0, 400.0)
	sv._update_held()
	_check(not sv._held.has("snap"), "离车太远没有接口可吸")
	sv._drop_held()
	_check(sv._plan.items.size() == 2, "没对准接口不会加进构图")
	_check(PlayerFleet.stock_count(&"core:w3_ciws_turret") == 1, "没装上就退回库存（%d）"
		% PlayerFleet.stock_count(&"core:w3_ciws_turret"))

	sv._commit_install()
	await get_tree().process_frame
	var after: Array = PlayerFleet.find(id).get("modules", [])
	_check(after.size() == 2, "提交后记录里车体 + 近防塔（%d）" % after.size())
	var asm = PlayerFleet.instantiate(_bake, id)
	_check(is_instance_valid(asm) and asm.modules.size() == 2, "重建后仍然是 2 块")
	if is_instance_valid(asm):
		asm.queue_free()
	sv.queue_free()
	await get_tree().process_frame


# ---------------------------------------------------------------- ⑧ 界面接线

func _t_ui_flow() -> void:
	var r: Dictionary = PlayerFleet.create_vehicle("界面车", &"core:demo_hull")
	var id := String(r["id"])
	PlayerFleet.add_module_stock(&"core:demo_skirt", 1)
	var stock0 := PlayerFleet.stock_count(&"core:demo_skirt")

	var sv = FleetConfigScene.instantiate()
	add_child(sv)
	for i in 3:
		await get_tree().process_frame
	_check(sv._install_btn != null and sv._dock_btn != null, "装配间有加装 / 对接按钮")
	_check(sv._stock_list != null and sv._stock_list.get_child_count() > 0, "库存列表摆出来了")
	sv._select(id)
	await get_tree().process_frame
	_check(not sv._install_btn.disabled, "选中实例化成功的车后「加装…」可用")
	_check(sv._commit_btn.disabled, "没进加装模式时「提交」灰着")

	# ① 拿起库存件 → 当场扣押（不等提交）
	sv._enter_install()
	await get_tree().process_frame
	_check(sv._plan != null, "进加装模式后有了工作构图")
	_check(not sv._body.visible, "加装时真装配体隐藏（避免两套画法叠在一起）")
	_check(not sv._commit_btn.disabled, "加装模式下「提交」可用")
	sv._hold_from_stock("core:demo_skirt")
	await get_tree().process_frame
	_check(not sv._held.is_empty(), "点库存里的件 → 拿在手上")
	_check(PlayerFleet.stock_count(&"core:demo_skirt") == stock0 - 1,
		"拿起来就扣押（库存 %d）" % PlayerFleet.stock_count(&"core:demo_skirt"))

	# ② H 键经 `_unhandled_input` 生效（Control 没有键盘焦点，不能写在 `_gui_input` 里）
	var key := InputEventKey.new()
	key.keycode = KEY_H
	key.pressed = true
	sv._unhandled_input(key)
	_check(not String(sv._held.get("mirror", "")).is_empty(), "H 键把手上那件翻成镜像件（%s）"
		% String(sv._held.get("mirror", "")))

	# ③ 吸上车顶端口 → 落位 → 提交 → 账本 2 块，库存仍为扣过的那份
	sv._mouse = sv._stage.transform * Vector2(0.0, -30.0)
	sv._update_held()
	await get_tree().process_frame
	_check(sv._held.has("snap"), "鼠标靠近端口时手上那件吸上去了")
	_release_at(sv, sv._mouse)
	await get_tree().process_frame
	_check(sv._plan.items.size() == 2, "松手后工作构图 2 块")
	sv._commit_install()
	await get_tree().process_frame
	_check(sv._plan == null, "提交后退出加装模式")
	_check((PlayerFleet.find(id).get("modules", []) as Array).size() == 2, "提交后账本 2 块")
	_check(PlayerFleet.stock_count(&"core:demo_skirt") == stock0 - 1,
		"提交不重复扣库存（%d）" % PlayerFleet.stock_count(&"core:demo_skirt"))
	_check(sv._body.visible, "提交后真装配体重新可见")

	# ④ 点一下车上模块 = 拆下（回库存），不用拖
	sv._enter_install()
	await get_tree().process_frame
	_click_module(sv, &"core:demo_skirt")
	await get_tree().process_frame
	_check(sv._plan.items.size() == 1, "点一下车上模块就从构图里拆下来了")
	_check(PlayerFleet.stock_count(&"core:demo_skirt") == stock0,
		"拆下的件立刻回库存（%d）" % PlayerFleet.stock_count(&"core:demo_skirt"))
	sv._commit_install()
	await get_tree().process_frame
	_check((PlayerFleet.find(id).get("modules", []) as Array).size() == 1,
		"拆下的件真的从记录里没了")

	# ⑤ 右键也能拆：先装回去，再右键拆
	PlayerFleet.add_module_stock(&"core:demo_skirt", 1)
	sv._enter_install()
	await get_tree().process_frame
	sv._hold_from_stock("core:demo_skirt")
	sv._mouse = sv._stage.transform * Vector2(0.0, -30.0)
	sv._update_held()
	_release_at(sv, sv._mouse)
	sv._commit_install()
	await get_tree().process_frame
	_check((PlayerFleet.find(id).get("modules", []) as Array).size() == 2, "又装回 2 块")
	sv._enter_install()
	await get_tree().process_frame
	var right := InputEventMouseButton.new()
	right.button_index = MOUSE_BUTTON_RIGHT
	right.pressed = true
	right.position = _module_screen_point(sv, &"core:demo_skirt")
	sv._gui_input(right)
	_check(sv._plan.items.size() == 1, "右键点车上模块也拆得下来")
	sv._cancel_install()
	await get_tree().process_frame
	_check((PlayerFleet.find(id).get("modules", []) as Array).size() == 2, "取消不动账本")

	# ⑥ 取消要把这次拿的件退回去（快照恢复）
	var before_cancel := PlayerFleet.stock_count(&"core:demo_skirt")
	sv._enter_install()
	await get_tree().process_frame
	sv._hold_from_stock("core:demo_skirt")
	_check(PlayerFleet.stock_count(&"core:demo_skirt") == before_cancel - 1, "拿起又扣一件")
	sv._cancel_install()
	await get_tree().process_frame
	_check(PlayerFleet.stock_count(&"core:demo_skirt") == before_cancel,
		"取消后库存退回（%d）" % PlayerFleet.stock_count(&"core:demo_skirt"))
	_check(sv._plan == null, "取消后回到普通视图")
	if is_instance_valid(sv._body):
		_check(sv._body.visible, "取消后真装配体重新可见")

	# ⑦ 「确认对接」的可用状态跟预演走（曾经写反：预演好了反而被禁用 = 对接设置完按不动）
	_check(sv._dock_confirm.disabled, "没有对接预演时「确认对接」灰着")
	sv._dock = {"other": "npc:别的车@0,0", "rows": [{"def": "core:demo_skirt"}], "slot": {}}
	sv._refresh_assembly_ui()
	_check(not sv._dock_confirm.disabled, "预演就绪后「确认对接」可点")
	sv._cancel_dock(true)
	await get_tree().process_frame
	_check(sv._dock_confirm.disabled, "取消对接后「确认对接」又灰回去")

	sv.queue_free()
	await get_tree().process_frame


# ---------------------------------------------------------------- ⑨ 出厂模板也走端口

## 出厂模板（`vehicles.json`）的位姿不是手写坐标，是 `mate` 拓扑按端口解出来的
## （`Vehicles._layout`）。判据与装配间、与游戏内对接同一条：**端口点重合、法线相反**。
## 这里对**每一个模板**再独立验一遍，顺便确认烘出来的 links 正好等于那张表——
## 数据里漏写一个 mate、或者谁偷偷把某块挪了 1 px，都会在这里当场报。
func _t_prefab_mates() -> void:
	for id in VehiclesScript.ids():
		var pre: Dictionary = VehiclesScript.get_prefab(StringName(String(id)))
		_check(not pre.is_empty(), "%s 模板造得出来" % String(id))
		if pre.is_empty():
			continue
		var specs: Array = pre["specs"]
		var n := specs.size()
		var pairs := 0
		var lonely := 0
		for i in n:
			var hit := 0
			for j in n:
				if j == i:
					continue
				var c := _mated_pairs(specs, i, j)
				hit += c
				if j > i:
					pairs += c
			if hit == 0:
				lonely += 1
		# 一台车 = 一棵树：n 块正好 n-1 组端口对，且没有一块是"悬空"的
		_check(pairs == n - 1, "%s 的模块精确榫接 %d 组（应为 %d）" % [String(id), pairs, n - 1])
		_check(lonely == 0, "%s 每一块都接在某个端口上（悬空 %d 块）" % [String(id), lonely])
		# 构建即对接：links 必须由 mate 表直接建出来，不再靠几何碰上
		var body = _bake.spawn_component(specs)
		var ends := 0
		for m in body.modules:
			ends += m.links.size()
		_check(ends == 2 * (n - 1),
			"%s 烘焙后 links 端点 %d（应为 %d）" % [String(id), ends, 2 * (n - 1)])
		body.queue_free()


## specs[i] 与 specs[j] 之间**精确榫接**的端口对数（点重合 ≤ 0.05 px 且法线相反）
func _mated_pairs(specs: Array, i: int, j: int) -> int:
	var di: ModuleDef = specs[i]["def"]
	var xi: Transform2D = specs[i]["xform"]
	var dj: ModuleDef = specs[j]["def"]
	var xj: Transform2D = specs[j]["xform"]
	var cnt := 0
	for pi in di.ports:
		for pj in dj.ports:
			if (xi * pi.pos).distance_to(xj * pj.pos) > 0.05:
				continue
			var na: Vector2 = pi.normal.rotated(xi.get_rotation())
			var nb: Vector2 = pj.normal.rotated(xj.get_rotation())
			if na.dot(nb) > -0.99:
				continue
			cnt += 1
	return cnt


# ---------------------------------------------------------------- 工装

## 模拟"左键松手"（走真实的 `_gui_input` → `_install_input` 路径）
func _release_at(sv, pos: Vector2) -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = false
	ev.position = pos
	sv._gui_input(ev)


## 某型模块在屏幕上的中心点（取第一块）
func _module_screen_point(sv, id: StringName) -> Vector2:
	for it in sv._plan.items:
		if String(it.def.id) == String(id):
			return sv._stage.transform * ((it.xform as Transform2D) * it.def.polygon_centroid())
	return Vector2.ZERO


## 模拟"点一下"（按下 + 原地松手）
func _click_module(sv, id: StringName) -> void:
	var pos := _module_screen_point(sv, id)
	var down := InputEventMouseButton.new()
	down.button_index = MOUSE_BUTTON_LEFT
	down.pressed = true
	down.position = pos
	sv._gui_input(down)
	_release_at(sv, pos)


func _check(ok: bool, what: String) -> void:
	if ok:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)


func _read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var t := f.get_as_text()
	f.close()
	return t


func _remove(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _restore() -> void:
	for path in _backup.keys():
		var text := String(_backup[path])
		if text.is_empty():
			_remove(path)
			continue
		DirAccess.make_dir_recursive_absolute(
			ProjectSettings.globalize_path(String(path).get_base_dir()))
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f != null:
			f.store_string(text)
			f.close()
