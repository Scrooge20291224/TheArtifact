extends Node2D

## 【测试工装 · 不属于引擎】舰队配置 / 装配间界面冒烟（DESIGN §26.5 P2 / §26.12 P9）。
##
## 这一层只测"界面接得对不对"，判据仍全在引擎侧：
##   * 战略地图上有"舰队配置"按钮，点了会切到 `fleet_config.tscn`（这里只查按钮与目标常量）；
##   * 场景起来后能把账本里的载具实例化出来，接缝被枚举成可点的点（合法/非法标色）；
##   * 选一条合法接缝按"确认分裂" → 账本里多出一台，主块沿用原 id；
##   * 没有载具时不崩、给出提示。
##
## 用法：godot --headless --path . --quit-after 1200 res://tools/tests/fleet_config_unit.tscn
## 退出码 = 失败条数（0 = 全过）。
##
## 会动真实存档（`user://strategy/player_fleet.json` / `avatar.json`）：先备份、测完写回。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const StrategyMapScene = preload("res://game/scenes/strategy_map.tscn")
const StrategyMapScript = preload("res://game/scenes/strategy_map.gd")
const CampaignSave = preload("res://engine/strategy/campaign_save.gd")
const FleetConfigScene = preload("res://game/scenes/fleet_config.tscn")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")

var _pass := 0
var _fail := 0
var _backup := {}
var _bake = null


func _ready() -> void:
	_backup[PlayerFleet.PATH] = _read_text(PlayerFleet.PATH)
	_backup[PlayerFleet.LEGACY_PATH] = _read_text(PlayerFleet.LEGACY_PATH)
	_backup[CampaignSave.AVATAR_PATH] = _read_text(CampaignSave.AVATAR_PATH)
	_remove(PlayerFleet.PATH)
	_remove(PlayerFleet.LEGACY_PATH)
	PlayerFleet.clear()

	var bus := EventBusScript.new()
	var life := LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = life
	life.bake_ref = weakref(_bake)

	await _t_entry_button()
	await _t_empty_scene()
	await _t_split_flow()
	await _t_carrier()
	await _t_scrap_last()

	PlayerFleet.clear()
	_restore()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- ① 战略图上那个按钮

func _t_entry_button() -> void:
	var map = StrategyMapScene.instantiate()
	add_child(map)
	for i in 3:
		await get_tree().process_frame
	_check(map._fleet_btn != null, "战略图 HUD 上有舰队配置按钮")
	if map._fleet_btn != null:
		_check(map._fleet_btn.text == "舰队配置", "按钮文字是「舰队配置」（%s）" % map._fleet_btn.text)
		_check(StrategyMapScript.FLEET_CONFIG == "res://game/scenes/fleet_config.tscn",
			"按钮切到的场景就是装配间（%s）" % StrategyMapScript.FLEET_CONFIG)
		_check(StrategyMapScript.FLEET_CONFIG == FleetConfigScene.resource_path,
			"常量与场景文件一致")
	map.queue_free()
	# 战略图起来时会给玩家发初始载具（§26.12）：这里顺手验一下，然后清空给后续用例
	_check(PlayerFleet.count() == 1, "战略图开局发出 1 台初始载具（%d）" % PlayerFleet.count())
	if PlayerFleet.count() == 1:
		var sid := String((PlayerFleet.vehicles()[0] as Dictionary).get("id", ""))
		_check(sid.begins_with("npc:player_demo@"), "初始载具是玩家默认车（%s）" % sid)
		_check(bool(PlayerFleet.deploy_state(PlayerFleet.find(sid))["leader"]), "初始载具能当队长")
	PlayerFleet.clear()
	await get_tree().process_frame


# ---------------------------------------------------------------- ② 空舰队不崩

func _t_empty_scene() -> void:
	var sv = FleetConfigScene.instantiate()
	add_child(sv)
	for i in 3:
		await get_tree().process_frame
	_check(sv._seams.is_empty(), "没有载具时没有接缝")
	_check(sv._empty.visible, "没有载具时显示空舰队提示（%s）" % sv._empty.text)
	_check(sv._id == "", "没有载具时不选中任何一台")
	sv.queue_free()
	await get_tree().process_frame


# ---------------------------------------------------------------- ③ 选车 → 预览 → 分裂

func _t_split_flow() -> void:
	PlayerFleet.clear()
	# 一台"融合体"：核—核—长杆—核（一次切在中间还能再切）
	var fused = _bake.spawn_component([
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(-154.0, 0.0))},
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(-120.0, 0.0))},
		{"def": DemoDefs.spar_rod(), "xform": Transform2D.IDENTITY},
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(137.0, 0.0))},
	])
	var id := "npc:装配间测试@6,6"
	PlayerFleet.import_ship({"kind": "npc", "npc": "装配间测试", "cell": [6, 6]}, fused)
	fused.queue_free()
	var n0 := PlayerFleet.count()
	_check(n0 == 1, "融合体已入账（%d 台）" % n0)

	var sv = FleetConfigScene.instantiate()
	add_child(sv)
	for i in 3:
		await get_tree().process_frame
	_check(sv._id == id, "场景自动选中第一台（%s）" % String(sv._id))
	_check(is_instance_valid(sv._body), "选中后实例化出了真装配体")
	if not is_instance_valid(sv._body):
		sv.queue_free()
		return
	_check(sv._body.modules.size() == 4, "实例化块数 = 4（%d）" % sv._body.modules.size())
	# 坐标系统一：车必须在画布节点下（否则按屏幕坐标画 → 挤到左上角），且居中
	_check(sv._body.get_parent() == sv._stage, "车挂在画布节点下（%s）"
		% ("null" if sv._body.get_parent() == null else sv._body.get_parent().name))
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for m in sv._body.modules:
		for p in m.def.polygon:
			var q: Vector2 = sv._body.transform * (m.local_xform * p)
			lo = lo.min(q)
			hi = hi.max(q)
	_check(((lo + hi) * 0.5).length() < 2.0, "车的包围盒中心在画布原点（偏移 %.1f）"
		% ((lo + hi) * 0.5).length())
	_check(sv._stage.scale.x > 0.02, "画布有缩放（%.3f）" % sv._stage.scale.x)
	var canvas: Rect2 = sv._canvas_rect()
	var centre: Vector2 = sv._stage.position
	_check(absf(centre.x - canvas.get_center().x) < 1.0
		and absf(centre.y - canvas.get_center().y) < 1.0,
		"画布中心落在预留区域里（%.0f,%.0f / 期望 %.0f,%.0f）"
		% [centre.x, centre.y, canvas.get_center().x, canvas.get_center().y])
	_check(centre.x > 280.0, "画布不在屏幕最左（x=%.0f）" % centre.x)

	_check(sv._seams.size() == 3, "枚举出 3 条接缝（%d）" % sv._seams.size())
	var ok_count := 0
	for s in sv._seams:
		if bool(s["ok"]):
			ok_count += 1
	_check(ok_count == 3, "三条接缝都合法（%d）" % ok_count)
	# 接缝点必须落在**画布**里（headless 视口只有 64×64，不能拿视口当画布；
	# 真窗口下画布本来就在视口内）。缩放过小/居中算错时，玩家点不到任何一条。
	var xf: Transform2D = sv._stage.transform * sv._body.transform
	var canvas_early: Rect2 = sv._canvas_rect()
	var inside := 0
	for s in sv._seams:
		if canvas_early.has_point(xf * s["local"]):
			inside += 1
	_check(inside == sv._seams.size(), "接缝点都落在画布里（%d / %d）" % [inside, sv._seams.size()])


	# 点第一条接缝 → 预览写好、确认键放开
	sv._pick = sv._seams[0]
	sv._show_preview()
	_check(not sv._confirm.disabled, "合法接缝时确认键可点")
	_check(String(sv._preview_label.text).contains("可以切"), "预览文案写明能切（%s）"
		% sv._preview_label.text)

	sv._confirm_split()
	for i in 2:
		await get_tree().process_frame
	_check(PlayerFleet.count() == n0 + 1, "分裂后账本多一台（%d）" % PlayerFleet.count())
	_check(not PlayerFleet.find(id).is_empty(), "主块沿用原 id（%s）" % id)
	_check(not PlayerFleet.find(id + "#2").is_empty(), "副块 id 是原 id#2")
	var main: Dictionary = PlayerFleet.find(id)
	var sub: Dictionary = PlayerFleet.find(id + "#2")
	_check(PlayerFleet.has_core(main) and PlayerFleet.has_core(sub), "两台都有活核")
	_check(bool(PlayerFleet.deploy_state(main)["leader"]) and bool(PlayerFleet.deploy_state(sub)["leader"]),
		"两台都能当队长")
	_check((main.get("modules", []) as Array).size()
		+ (sub.get("modules", []) as Array).size() == 4, "两台加起来还是 4 块")
	_check(is_instance_valid(sv._body), "分裂后重新实例化了主块")
	sv.queue_free()
	await get_tree().process_frame


# ---------------------------------------------------------------- ③ 搭载（§26.3 P3）

## 规则层（容量 = 甲板面积、链式运载拒绝）已有 42 项单元测试，这里只测界面接得对不对：
## 列表显示"搭载于 X"、按钮状态跟着走、装不上时给出原因且状态不变。
func _t_carrier() -> void:
	PlayerFleet.clear()
	var carrier_id := "npc:运输车@5,5"
	var cargo_id := "npc:货@5,6"
	var heavy_id := "npc:重货@5,7"
	PlayerFleet.import_ship({"kind": "npc", "npc": "运输车", "cell": [5, 5],
		"modules": [_row_area(2000.0, true, true)]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "货", "cell": [5, 6],
		"modules": [_row_area(300.0, false, false)]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "重货", "cell": [5, 7],
		"modules": [_row_area(9000.0, false, false)]})

	var sv = FleetConfigScene.instantiate()
	add_child(sv)
	for i in 3:
		await get_tree().process_frame
	_check(PlayerFleet.carry_capacity(PlayerFleet.find(carrier_id)) > 0.0,
		"运输车的运载力 = 甲板面积（%.0f）"
		% PlayerFleet.carry_capacity(PlayerFleet.find(carrier_id)))

	sv._select(cargo_id)
	await get_tree().process_frame
	_check(not sv._load_btn.disabled, "选中能装的货时「装到…」可用")
	_check(sv._unload_btn.disabled, "还没搭载时「卸下」灰着")

	sv._attach_to(carrier_id)
	await get_tree().process_frame
	_check(String(PlayerFleet.find(cargo_id).get("carrier", "")) == carrier_id,
		"装上了（carrier=%s）" % String(PlayerFleet.find(cargo_id).get("carrier", "")))
	_check(not sv._unload_btn.disabled, "装上后「卸下」可用")
	_check(sv._load_btn.disabled, "已在运输载具上时不能再装")
	var tagged := false
	for b in sv._list.get_children():
		if b is Button and String(b.text).contains("搭载于"):
			tagged = true
	_check(tagged, "列表里标出「搭载于」")
	var ds_carried: Dictionary = PlayerFleet.deploy_state(PlayerFleet.find(cargo_id))
	_check(bool(ds_carried["ok"]) and bool(ds_carried["carried"]),
		"被搭载的裸块也能出击（跟着运输载具走）")
	_check(String(ds_carried["reason"]).contains("运载"), "原因写明由谁运载（%s）"
		% String(ds_carried["reason"]))


	sv._unload()
	await get_tree().process_frame
	_check(String(PlayerFleet.find(cargo_id).get("carrier", "")).is_empty(), "卸下后 carrier 清空")

	# 装不下：拒绝并给原因，状态不变
	sv._select(heavy_id)
	await get_tree().process_frame
	sv._attach_to(carrier_id)
	_check(String(PlayerFleet.find(heavy_id).get("carrier", "")).is_empty(),
		"装不下时不会偷偷装上去")
	_check(String(sv._status.text).contains("装不上"), "给出了装不上的原因（%s）" % sv._status.text)
	sv.queue_free()
	await get_tree().process_frame


# ---------------------------------------------------------------- ④ 拆到一块不剩 = 整台车退役

## 用户 2026-12-18 定：车上只剩一块时，把这一块拖出去松手（或右键拆下）——
##   * **核心件直接销毁**（核不流通，不进库存）；
##   * 非核心件**回收进库存**；
##   * 两种都把整台载具从舰队移除，界面回到"没选车"。
## 旧行为是"最后一块不能拆"，现在不设这个特例。
func _t_scrap_last() -> void:
	PlayerFleet.clear()
	var sv = FleetConfigScene.instantiate()
	add_child(sv)
	for i in 3:
		await get_tree().process_frame

	# ① 只剩一块**核心**：拖出去松手 → 销毁（库存不变）+ 载具移除
	var r: Dictionary = PlayerFleet.create_vehicle("最后一块核心", &"core:demo_hull")
	_check(bool(r["ok"]), "造出一台只有核心的车（%s）" % String(r["reason"]))
	var core_id := String(r["id"])
	var core_stock := PlayerFleet.stock_count(&"core:demo_hull")
	sv._select(core_id)
	await get_tree().process_frame
	sv._enter_install()
	await get_tree().process_frame
	_check(sv._plan != null and sv._plan.items.size() == 1, "只有一块时也能进加装模式")
	sv._grab_at_point(_plan_point_of(sv, 0))
	_check(not sv._held.is_empty(), "最后一块能抓起来（不再拦「最后一块不能拆」）")
	_check(bool(sv._held.get("last", false)), "抓住的就是最后一块（last=true）")
	sv._drop_held()
	await get_tree().process_frame
	_check(PlayerFleet.find(core_id).is_empty(), "松手后载具从舰队移除")
	_check(PlayerFleet.stock_count(&"core:demo_hull") == core_stock,
		"核心被销毁、没有回库存（库存 %d）" % PlayerFleet.stock_count(&"core:demo_hull"))
	_check(String(sv._id).is_empty(), "界面回到「没选车」（%s）" % sv._id)

	# ② 只剩一块**非核心**：右键拆下 → 回收进库存 + 载具移除
	var id2 := "npc:只剩裙板@7,7"
	PlayerFleet.import_ship({"kind": "npc", "npc": "只剩裙板", "cell": [7, 7],
		"modules": [{"def": "core:demo_skirt", "pos": [0.0, 0.0], "rot": 0.0,
			"area": 300.0, "mass": 1.0, "alive": true, "core": false, "wireless": false}]})
	_check(not PlayerFleet.find(id2).is_empty(), "单块非核心载具入账")
	var skirt_stock := PlayerFleet.stock_count(&"core:demo_skirt")
	sv._select(id2)
	await get_tree().process_frame
	sv._enter_install()
	await get_tree().process_frame
	if sv._plan != null and sv._plan.items.size() == 1:
		sv._detach_at(_plan_point_of(sv, 0))
		await get_tree().process_frame
		_check(PlayerFleet.find(id2).is_empty(), "右键拆最后一块 → 载具移除")
		_check(PlayerFleet.stock_count(&"core:demo_skirt") == skirt_stock + 1,
			"非核心件回收进库存（%d → %d）" % [skirt_stock,
				PlayerFleet.stock_count(&"core:demo_skirt")])
	else:
		_check(false, "单块非核心载具进不了加装模式")

	# ③ 车上还剩别的块时拆核心：**核心当场销毁、载具留下**（这就是"做纯无人机"的正路：
	#    核心 + 无线 → 把核心拿掉 → 纯无人机；载具只在模块数归零时才消失）
	var id3 := "npc:待改无人机@9,9"
	PlayerFleet.import_ship({"kind": "npc", "npc": "待改无人机", "cell": [9, 9],
		"modules": [
			{"def": "core:demo_hull", "pos": [0.0, 0.0], "rot": 0.0, "area": 400.0,
				"mass": 5.0, "alive": true, "core": true, "wireless": false},
			{"def": "core:demo_skirt", "pos": [0.0, -30.0], "rot": 0.0, "area": 300.0,
				"mass": 1.0, "alive": true, "core": false, "wireless": false}]})
	_check(not PlayerFleet.find(id3).is_empty(), "两块的载具入账（核心 + 裙板）")
	var hull_stock := PlayerFleet.stock_count(&"core:demo_hull")
	sv._select(id3)
	await get_tree().process_frame
	sv._enter_install()
	await get_tree().process_frame
	var core_at := -1
	if sv._plan != null:
		for i in sv._plan.items.size():
			if bool(sv._plan.items[i].def.is_core):
				core_at = i
				break
	if core_at >= 0 and sv._plan.items.size() == 2:
		sv._detach_at(_plan_point_of(sv, core_at))
		await get_tree().process_frame
		_check(not PlayerFleet.find(id3).is_empty(), "拆掉核心后载具仍在舰队（只剩 1 块）")
		_check(PlayerFleet.stock_count(&"core:demo_hull") == hull_stock,
			"核心当场销毁、没进库存（库存 %d）" % PlayerFleet.stock_count(&"core:demo_hull"))
		_check(sv._plan != null and sv._plan.items.size() == 1, "工作构图上只剩 1 块")
		# 提交后账本里确实是一台"没有核心"的载具 = 纯无人机（有无线模块时就是僚机）
		sv._commit_install()
		await get_tree().process_frame
		var drone: Dictionary = PlayerFleet.find(id3)
		var rows3: Array = drone.get("modules", [])
		_check(rows3.size() == 1 and not bool((rows3[0] as Dictionary).get("core", false)),
			"提交后是纯无人机（%d 块、无核）" % rows3.size())
	else:
		_check(false, "两块载具进加装模式后找不到核心")
	sv.queue_free()
	await get_tree().process_frame


## 工作构图里第 i 块的中心在**屏幕**上的位置（抓取与右键都吃屏幕坐标）。
func _plan_point_of(sv, i: int) -> Vector2:
	var it = sv._plan.items[i]
	var pts: PackedVector2Array = it.def.polygon
	var c := Vector2.ZERO
	for q in pts:
		c += q
	c /= float(maxi(pts.size(), 1))
	return sv._stage.transform * ((it.xform as Transform2D) * c)


## 一行模块快照（`area` 决定载荷；`passable` 决定它能不能当甲板）。
func _row_area(area: float, passable: bool, core: bool) -> Dictionary:
	return {
		"def": "core:test", "pos": [0.0, 0.0], "rot": 0.0,
		"area": area, "mass": 10.0, "thrust": 1000.0, "grip": 100.0,
		"fallback": 150.0, "grip_scale": 1.0, "passable": passable, "alive": true,
		"core": core, "wireless": false,
	}


# ---------------------------------------------------------------- 断言 / 存档

func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)


func _restore() -> void:
	for path in _backup.keys():
		_restore_text(String(path), String(_backup[path]))


func _restore_text(path: String, backup: String) -> void:
	if backup.is_empty():
		_remove(path)
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(backup)
	f.close()


func _read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


func _remove(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
