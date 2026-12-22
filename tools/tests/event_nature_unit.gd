extends Node2D

## 【测试工装 · 不属于引擎】事件型 Nature 单测（DESIGN §25.13）。
##
## 测五条：
##   1) 材质登记：`evac_point` 是 `kind=event` / `event=evac` / `target=player`；
##      两张测试地图（dock / shipyard）各摆了一块撤离点。
##   2) 注册表：`LevelLoader.EVENT_KINDS` 把 `evac` 映射到 `EvacPoint`，
##      且撤离后回到战略地图。
##   3) 不影响物理：`EventNature` 不是碰撞对象、没有碰撞形状。
##   4) 触发语义：进区域发 `triggered`（默认一次），出去发 `left`，再进来不重复；
##      `repeatable=true` 时每次进入都发。
##   5) 观看端不触发撤离：主机 `_net_watch` 时踩到撤离点也不切场景。
##
## 用法：godot --headless --path . res://tools/tests/event_nature_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const EventNatureScript = preload("res://engine/sim/world/event_nature.gd")
const EvacPointScript = preload("res://game/prefabs/evac_point.gd")
const EntryExitScript = preload("res://game/prefabs/entry_exit_nature.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const NatureMaterialsScript = preload("res://game/prefabs/nature_materials.gd")
const LevelLoader = preload("res://game/prefabs/level_loader.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

const MAP_PATH := "data/world/maps.json"


## 假主机：EventNature 只读这两样（玩家与装配体表），不需要真引擎。
class FakeHost extends Node2D:
	var player_assembly = null
	var assemblies: Array = []
	var _net_watch := false


var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[test] 事件型 Nature · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_t_material()
	_t_registry()
	await _t_no_physics()
	await _t_trigger_once()
	await _t_repeatable()
	await _t_evac_watch_guard()
	await _t_entry_exit_arm()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## ① 材质与地图登记
func _t_material() -> void:
	_ok(NatureMaterialsScript.has(&"evac_point"), "材质表里登记了 evac_point")
	_ok(NatureMaterialsScript.kind(&"evac_point") == &"event", "evac_point 的 kind = event")
	_ok(NatureMaterialsScript.event_id(&"evac_point") == &"evac", "事件类型 = evac")
	_ok(NatureMaterialsScript.event_target(&"evac_point") == "player", "判定对象 = player")
	_ok(not NatureMaterialsScript.event_repeatable(&"evac_point"), "撤离点默认只触发一次")

	var text := ContentResolver.read_text(MAP_PATH)
	var doc = JSON.parse_string(text) if not text.is_empty() else null
	if not (doc is Dictionary):
		_ok(false, "读不到 %s" % MAP_PATH)
		return
	for id in ["dock", "shipyard"]:
		var count := 0
		for m in doc.get("maps", []):
			if not (m is Dictionary) or String(m.get("id", "")) != id:
				continue
			for r in m.get("regions", []):
				if r is Dictionary and String(r.get("material", "")) == "evac_point":
					count += 1
		_ok(count == 1, "地图 %s 摆了 1 块撤离点（实际 %d）" % [id, count])


## ② 事件注册表
func _t_registry() -> void:
	_ok(LevelLoader.EVENT_KINDS.has(&"evac"), "LevelLoader 登记了 evac 事件")
	_ok(LevelLoader.EVENT_KINDS.get(&"evac") == EvacPointScript, "evac → EvacPoint 子类")
	_ok(EvacPointScript.TARGET_SCENE == "res://game/scenes/strategy_map.tscn",
		"撤离后回到战略地图")


## ③ 不影响物理
func _t_no_physics() -> void:
	var asm := Node2D.new()
	add_child(asm)
	var host := _make_host(asm)
	var ev = EventNatureScript.new()
	ev.setup(host, Rect2(Vector2.ZERO, Vector2(100.0, 100.0)), {}, &"test", "测试区")
	add_child(ev)
	await get_tree().process_frame
	_ok(not (ev is CollisionObject2D), "EventNature 不是碰撞对象（物理世界看不见它）")
	_ok(ev.get_children().is_empty(), "EventNature 没有子节点，也就没有碰撞形状")
	ev.free()


## ④ 默认只触发一次
func _t_trigger_once() -> void:
	var asm := Node2D.new()
	add_child(asm)
	asm.global_position = Vector2(500.0, 500.0)
	var host := _make_host(asm)
	var ev = _make_event(host, false)
	var seen := {"entered": 0, "left": 0, "triggered": 0}
	ev.entered.connect(func(_a) -> void: seen["entered"] += 1)
	ev.left.connect(func(_a) -> void: seen["left"] += 1)
	ev.triggered.connect(func(_a) -> void: seen["triggered"] += 1)
	await get_tree().process_frame
	_ok(int(seen["triggered"]) == 0, "区域外不触发")

	asm.global_position = Vector2(50.0, 50.0)
	await get_tree().process_frame
	_ok(int(seen["entered"]) == 1 and int(seen["triggered"]) == 1,
		"进入区域：entered 与 triggered 各 1 次")

	asm.global_position = Vector2(500.0, 500.0)
	await get_tree().process_frame
	_ok(int(seen["left"]) == 1, "离开区域：left 1 次")

	asm.global_position = Vector2(50.0, 50.0)
	await get_tree().process_frame
	_ok(int(seen["triggered"]) == 1, "默认只触发一次：再进来不重复")
	ev.free()


## ④' 可重复触发
func _t_repeatable() -> void:
	var asm := Node2D.new()
	add_child(asm)
	asm.global_position = Vector2(50.0, 50.0)
	var host := _make_host(asm)
	var ev = _make_event(host, true)
	var seen := {"triggered": 0}
	ev.triggered.connect(func(_a) -> void: seen["triggered"] += 1)
	await get_tree().process_frame
	_ok(int(seen["triggered"]) == 1, "repeatable：第一次进入触发")
	asm.global_position = Vector2(500.0, 500.0)
	await get_tree().process_frame
	asm.global_position = Vector2(50.0, 50.0)
	await get_tree().process_frame
	_ok(int(seen["triggered"]) == 2, "repeatable：再进来又触发一次")
	ev.free()


## ⑤ 观看端不切场景
func _t_evac_watch_guard() -> void:
	var asm := Node2D.new()
	add_child(asm)
	asm.global_position = Vector2(500.0, 500.0)
	var host := _make_host(asm)
	host._net_watch = true
	var ev = EvacPointScript.new()
	ev.setup(host, Rect2(Vector2.ZERO, Vector2(100.0, 100.0)), {}, &"evac", "撤离点")
	add_child(ev)
	var seen := {"triggered": 0}
	ev.triggered.connect(func(_a) -> void: seen["triggered"] += 1)
	asm.global_position = Vector2(50.0, 50.0)
	await get_tree().process_frame
	_ok(int(seen["triggered"]) == 1, "观看端的撤离点照样判定（triggered 1 次）")
	_ok(get_tree().current_scene == self, "观看端踩到撤离点不会切场景（客户端不和服务器拆散）")
	ev.free()


## ⑥ 战役进出口的武装（BUG 回归）：玩家只出生在四条边里的**一条**，
## 其余三条从没见过玩家，`left` 永远不会发。如果只在 `left` 时武装，
## 那三条边的**第一次**进入会被吃掉，要进进出出两趟才生效。
func _t_entry_exit_arm() -> void:
	CampaignPlan.clear()
	var area := Rect2(Vector2.ZERO, Vector2(100.0, 100.0))
	# ⑥a 开局在区**外**（正常：玩家在地图中间，后来才走到这条边）
	var asm_out := Node2D.new()
	add_child(asm_out)
	asm_out.global_position = Vector2(500.0, 500.0)
	var host_out := _make_host(asm_out)
	var ev_out = EntryExitScript.new()
	ev_out.setup_entry(host_out, area, {}, &"west", Rect2(0.0, 0.0, 2000.0, 2000.0))
	add_child(ev_out)
	var seen_out := {"triggered": 0}
	ev_out.triggered.connect(func(_a) -> void: seen_out["triggered"] += 1)
	await get_tree().process_frame
	_ok(int(seen_out["triggered"]) == 0, "开局在区外：还没进来，不触发")
	asm_out.global_position = Vector2(50.0, 50.0)
	await get_tree().process_frame
	_ok(int(seen_out["triggered"]) == 1, "开局在区外：**第一次**走进来就触发（不需要先出去一趟）")
	ev_out.free()

	# ⑥b 开局就在区**里**（进关时出生在进出口内）：必须先出去，再进来才触发
	var asm_in := Node2D.new()
	add_child(asm_in)
	asm_in.global_position = Vector2(50.0, 50.0)
	var host_in := _make_host(asm_in)
	var ev_in = EntryExitScript.new()
	ev_in.setup_entry(host_in, area, {}, &"west", Rect2(0.0, 0.0, 2000.0, 2000.0))
	add_child(ev_in)
	var seen_in := {"triggered": 0}
	ev_in.triggered.connect(func(_a) -> void: seen_in["triggered"] += 1)
	await get_tree().process_frame
	_ok(int(seen_in["triggered"]) == 0, "开局就在区里：不立刻触发（否则一进关就被送回去）")
	asm_in.global_position = Vector2(500.0, 500.0)
	await get_tree().process_frame
	asm_in.global_position = Vector2(50.0, 50.0)
	await get_tree().process_frame
	_ok(int(seen_in["triggered"]) == 1, "开局就在区里：出去再进来才触发")
	ev_in.free()


# ---------------------------------------------------------------- 工装


func _make_host(asm) -> Node2D:
	var h := FakeHost.new()
	h.player_assembly = asm
	add_child(h)
	return h


func _make_event(host, repeatable: bool):
	var ev = EventNatureScript.new()
	ev.setup(host, Rect2(Vector2.ZERO, Vector2(100.0, 100.0)), {}, &"test", "测试区",
		"player", repeatable)
	add_child(ev)
	return ev


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
