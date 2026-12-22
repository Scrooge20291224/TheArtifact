extends Node2D

## 【测试工装 · 不属于引擎】养成型无人机：形态表 + 进化入口（`docs/IDEAS.md` §4.9~§4.14）。
##
## 分三段：
##   A. 内容表：形态表能被读出来，每种形态的**外部端口 id 集合**都合法（不重名）；
##   B. 只进不退：每条分支的目标形态都不缺源形态的外部口；
##   C. 真装配体：按 prefab 造出初型 → `PlayerFleet.evolve_options` / `evolve`
##      （定向 + 随机两条路）→ 账本当场回写，件按口重新吸附，形态记进学习型 AI。
##
## 这个测试会动真实的用户目录（`user://strategy/`），所以**先备份、测完原样写回**。
##
## 用法：godot --headless --path . res://tools/tests/evolution_drone_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const Rules = preload("res://engine/sim/rules/evolution_rules.gd")
const EvolutionsScript = preload("res://game/prefabs/evolutions.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const VehiclesScript = preload("res://game/prefabs/vehicles.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const FleetConfigScene = preload("res://game/scenes/fleet_config.tscn")

## 四种形态共有的接口（只进不退的判据就是这张表）
const PORTS := [&"front", &"rear", &"top", &"bottom"]

var _pass := 0
var _fail := 0
var _bake = null
var _life = null
var _bus = null
var _backup := {}

const FORM_V1 := &"drone_v1"
const FORM_SCOUT := &"drone_scout"
const FORM_ASSAULT := &"drone_assault"
const FORM_HEAVY := &"drone_heavy"


func _ready() -> void:
	print("[test] 无人机进化 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_backup[PlayerFleet.PATH] = _read_text(PlayerFleet.PATH)
	_backup[PlayerFleet.LEGACY_PATH] = _read_text(PlayerFleet.LEGACY_PATH)
	_remove(PlayerFleet.PATH)
	_remove(PlayerFleet.LEGACY_PATH)
	PlayerFleet.clear()

	_bus = EventBusScript.new()
	_life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = _bus
	_bake.lifecycle = _life
	_life.bake_ref = weakref(_bake)

	_t_forms()
	_t_compat()
	_t_evolve_directed()
	_t_evolve_random()
	_t_no_branch()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	_restore()
	get_tree().quit(_fail)


# ---------------------------------------------------------------- A 内容表

func _t_forms() -> void:
	var ids: Array = EvolutionsScript.ids()
	_ok(ids.has(FORM_V1) and ids.has(FORM_SCOUT) and ids.has(FORM_ASSAULT)
		and ids.has(FORM_HEAVY), "形态表读到 4 种形态（%s）" % str(ids))
	for fid in [FORM_V1, FORM_SCOUT, FORM_ASSAULT, FORM_HEAVY]:
		var rows: Array = EvolutionsScript.rows(fid, Types.Faction.PLAYER)
		_ok(not rows.is_empty(), "形态 %s 造得出模块行（%d 块）" % [String(fid), rows.size()])
		var p: Dictionary = Rules.ports_of(rows)
		_ok(bool(p["ok"]), "形态 %s 的外部端口不重名（%s）" % [String(fid), str(p["dups"])])
		var got: Array = (p["ports"] as Dictionary).keys()
		got.sort()
		var want: Array = []
		for pid in PORTS:
			want.append(String(pid))
		want.sort()
		_ok(str(got) == str(want), "形态 %s 的外部端口正好是 %s（实际 %s）"
			% [String(fid), str(want), str(got)])


# ---------------------------------------------------------------- B 只进不退

func _t_compat() -> void:
	var old: Dictionary = Rules.ports_of(EvolutionsScript.rows(FORM_V1, Types.Faction.PLAYER))
	var branches: Array = EvolutionsScript.branches_of(FORM_V1)
	_ok(branches.size() == 3, "初型有 3 条分支（%d）" % branches.size())
	for b in branches:
		var target := StringName(String(b["form"]))
		var fresh: Dictionary = Rules.ports_of(EvolutionsScript.rows(target, Types.Faction.PLAYER))
		var missing: Array = Rules.missing_ports(old["ports"], fresh["ports"])
		_ok((missing as Array).is_empty(), "分支 %s 不缺初型的口（缺 %s）"
			% [String(target), str(missing)])
	# 分支条件用的是材质 id（不是模块 id），且专精属性都在加成池里
	for b in branches:
		var req: Dictionary = b["requires"]
		_ok(req.size() == 1, "分支 %s 只写一种材质（%s）" % [String(b["id"]), str(req)])
		for s in b["specialty"]:
			_ok(Rules.BONUS_POOL.has(s), "分支 %s 的专精 %s 在加成池里"
				% [String(b["id"]), String(s)])


# ---------------------------------------------------------------- C1 定向进化

func _t_evolve_directed() -> void:
	# 出厂形态 = prefab（核心 + 楔形车首，车首是**外挂件**），再挂一块电子件当侦察素材
	var body = _spawn_drone([_spec(&"core:demo_radar_mast", Vector2(0.0, -17.0))])
	_ok(body.modules.size() == 3, "初型造出 3 块（核心 + 车首 + 电子件）：%d" % body.modules.size())
	var rec: Dictionary = PlayerFleet.import_ship({"id": "test:drone", "kind": "npc",
		"npc": "drone_v1", "cell": [0, 0]})
	_ok(bool(rec["ok"]), "初型入库（%s）" % String(rec["reason"]))
	_ok(PlayerFleet.current_form_of(PlayerFleet.find("test:drone")) == "drone_v1",
		"没进化过的车，当前形态 = 记录里的 base（drone_v1）")

	# 账本还没同步上活装配体：素材表里看不到那块电子件，分支应当全不满足
	var cold: Dictionary = PlayerFleet.evolve_options("test:drone")
	_ok(bool(cold["ok"]) and (cold["branches"] as Array).size() == 3,
		"进化选项列出 3 条分支")
	var ready_any := false
	for b in cold["branches"]:
		ready_any = ready_any or bool(b["ready"])
	_ok(not ready_any, "账本里没有电子件时，侦察分支不满足（理由：%s）"
		% String((cold["branches"] as Array)[0]["reason"]))

	# 把活装配体写回账本（关卡里加装的件本来就是这样进账的）
	PlayerFleet.resync("test:drone", body)
	var opt: Dictionary = PlayerFleet.evolve_options("test:drone")
	_ok(int((opt["materials"] as Dictionary).get(&"electric", 0)) == 1,
		"素材表数到 1 块电子件（%s）" % str(opt["materials"]))
	var scout_ready := false
	for b in opt["branches"]:
		if String(b["id"]) == "drone_scout":
			scout_ready = bool(b["ready"])
	_ok(scout_ready, "电子件够 → 侦察分支点亮")
	_ok(bool((opt["random"] as Dictionary)["ready"]), "有分支满足 → 随机选项可点")

	# 装配间面板（真场景）：列表要摆出 3 条定向 + 随机 + 可能集合提示
	var panel: Control = FleetConfigScene.instantiate()
	add_child(panel)
	var list = panel.get("_evolve_list")
	var hint = panel.get("_evolve_hint")
	_ok(list != null and (list as VBoxContainer).get_child_count() >= 4,
		"进化面板摆出分支 + 随机（%d 项）"
		% (0 if list == null else (list as VBoxContainer).get_child_count()))
	_ok(hint != null and String((hint as Label).text).contains("初型"),
		"面板写着当前形态（%s）" % ("—" if hint == null else String((hint as Label).text)))
	panel.queue_free()

	var r: Dictionary = PlayerFleet.evolve("test:drone", body, _bake, "drone_scout")
	_ok(bool(r["ok"]), "定向进化成功（%s）" % String(r["reason"]))
	_ok(String(r["form"]) == "drone_scout" and not bool(r["random"]), "进化成侦察型且不是随机")
	_ok((r["bonus"] as Dictionary).is_empty(), "定向进化不带随机加成")
	_ok(int(r["consumed"]) == 1, "那块电子件被吸收当素材（%d）" % int(r["consumed"]))
	_ok(body.modules.size() == 2, "换壳后 2 块（新核心 + 车首，电子件已吸收），实际 %d"
		% body.modules.size())
	var hull = null
	var wedge = null
	for m in body.modules:
		if m.def.id == &"core:drone_hull_scout":
			hull = m
		elif m.def.id == &"core:demo_wedge":
			wedge = m
	_ok(hull != null, "核心换成了侦察型的壳")
	_ok(wedge != null and wedge.local_xform.origin.is_equal_approx(Vector2(50.0, 0.0)),
		"车首按新形态的 front 口重新吸附（50,0 → %s）"
		% str(wedge.local_xform.origin if wedge != null else Vector2.INF))
	if hull != null:
		var has_radar := false
		for ab in hull.def.abilities:
			if ab is AbilitiesScript.Radar:
				has_radar = true
		_ok(has_radar, "侦察型自带雷达能力")
	var entry: Dictionary = AbilitiesScript.LearningAI.of(body.modules)
	_ok(not entry.is_empty(), "进化后学习主体还在新核心上")
	if not entry.is_empty():
		var heir = entry["module"]
		_ok(String(heir.get_state(entry["ability"].form_key, "")) == "drone_scout",
			"形态 id 记进学习型 AI（%s）" % String(heir.get_state(entry["ability"].form_key, "")))
		_ok((entry["ability"].native_uids_of(heir) as Array) == [heir.uid],
			"原生体清单换成新形态的那一块")
	# 账本当场回写：形态、模块、素材三样都对得上
	var after: Dictionary = PlayerFleet.find("test:drone")
	_ok(PlayerFleet.current_form_of(after) == "drone_scout", "账本里的形态已经是侦察型")
	_ok((after["modules"] as Array).size() == 2, "账本快照换成进化后的 2 块（%d）"
		% (after["modules"] as Array).size())
	body.free()


# ---------------------------------------------------------------- C2 随机进化

func _t_evolve_random() -> void:
	# 两块武器件 → 只有突击分支满足，于是随机抽签必然落在它上面
	var body = _spawn_drone([
		_spec(&"core:w4_semiauto", Vector2(0.0, -28.0)),
		_spec(&"core:w4_semiauto", Vector2(0.0, 28.0)),
	])
	PlayerFleet.import_ship({"id": "test:drone_r", "kind": "npc", "npc": "drone_v1",
		"cell": [0, 0]})
	PlayerFleet.resync("test:drone_r", body)
	var opt: Dictionary = PlayerFleet.evolve_options("test:drone_r")
	_ok(int((opt["materials"] as Dictionary).get(&"weapon", 0)) == 2,
		"素材表数到 2 块武器件（%s）" % str(opt["materials"]))
	_ok((opt["random"] as Dictionary)["forms"] == ["drone_assault"],
		"随机可选集合 = 满足条件的那几种（%s）" % str((opt["random"] as Dictionary)["forms"]))

	var rng := RandomNumberGenerator.new()
	rng.seed = 20261218
	var r: Dictionary = PlayerFleet.evolve("test:drone_r", body, _bake, "", rng)
	_ok(bool(r["ok"]), "随机进化成功（%s）" % String(r["reason"]))
	_ok(bool(r["random"]) and String(r["form"]) == "drone_assault",
		"随机抽到突击型（%s）" % String(r["form"]))
	_ok(int(r["consumed"]) == 2, "两块武器件被吸收（%d）" % int(r["consumed"]))
	_ok(body.modules.size() == 2, "换壳后 2 块（新核心 + 车首），实际 %d" % body.modules.size())
	var bonus: Dictionary = r["bonus"]
	var total := 0.0
	for k in bonus.keys():
		total += float(bonus[k]) - 1.0
	_ok(bonus.has(&"firepower"), "随机加成必含专精（火力）：%s" % str(bonus))
	_ok(absf(total - Rules.BONUS_BUDGET) < 1e-9, "加成总额仍是 12%%（%.4f）" % total)
	var st: Dictionary = PlayerFleet.stats(PlayerFleet.find("test:drone_r"))
	_ok(str(st["bonus"]) != "{}", "加成跟着账本走，界面能读到（%s）" % str(st["bonus"]))
	body.free()


# ---------------------------------------------------------------- C3 没有分支

func _t_no_branch() -> void:
	var rec: Dictionary = PlayerFleet.find("test:drone")
	if rec.is_empty():
		_ok(false, "定向进化那一台还在舰队里")
		return
	# 侦察型在形态表里没有后续分支：只进不退，这条线走到头就明确拒绝
	var opt: Dictionary = PlayerFleet.evolve_options("test:drone")
	_ok(not bool(opt["ok"]) and String(opt["reason"]).contains("没有进化分支"),
		"走到头的形态明确报『没有分支』（%s）" % String(opt["reason"]))


# ---------------------------------------------------------------- 工装

## 按 prefab 造一台初型无人机（玩家阵营），再挂上额外的测试件。
func _spawn_drone(extra: Array):
	var pre: Dictionary = VehiclesScript.get_prefab(FORM_V1, Types.Faction.PLAYER)
	var specs: Array = (pre["specs"] as Array).duplicate()
	specs.append_array(extra)
	var body = _bake.spawn_component(specs)
	body.freeze = true
	body.controller_module = body.control_core()
	return body


func _spec(id: StringName, pos: Vector2) -> Dictionary:
	return {"def": ModuleDefsScript.get_module(id, {}, Types.Faction.PLAYER),
		"xform": Transform2D(0.0, pos), "faction": Types.Faction.PLAYER}


func _ok(cond: bool, what: String) -> void:
	if cond:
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


## 测完把玩家原来的存档写回去。
func _restore() -> void:
	for path in _backup.keys():
		var text := String(_backup[path])
		if text.is_empty():
			_remove(String(path))
			continue
		var f := FileAccess.open(String(path), FileAccess.WRITE)
		if f != null:
			f.store_string(text)
			f.close()
