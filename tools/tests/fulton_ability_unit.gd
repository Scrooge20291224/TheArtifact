extends Node2D

## 【测试工装 · 不属于引擎】富尔顿回收装置接线（IDEAS §5A）。
##
## 单测 `fulton_unit` 只验纯函数；这里验**它真的接在引擎上**：
##   1) 起窗口：弹体正面贴上才挂（自己车不算、一个装置同时只吊一台）；
##   2) 采样：窗口内的速度真的被记进 `state_data`；
##   3) 绳长脱钩：目标跑远 → 按"未挂上"处理，场上与副本都不动；
##   4) 入库路由：③④ 进账本并剔副本、② 只剔副本、① 什么都不动；
##   5) 损伤：③ 真的把血打掉。
##
## 起窗口走的是**引擎那条路**：抛射体的撞击结算把命中事件转给开枪那块模块的能力
## （`ModuleAbility.on_hit`），测试把一次"正面命中"喂进撞击清单再让它结算，
## 与真实碰撞同一段代码，不摆物理也不等帧。
##
## 用法：godot --headless --path . res://tools/tests/fulton_ability_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const Fleet = preload("res://engine/strategy/fleet.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")
## 内容表：验"装置真的能被内容层造出来"，插件与参数都接得上。
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

const STEP := 0.05

## `Fleet.fulton(host, ...)` 从 host 上读 `level_load`，所以本脚本自己当 host
var player_assembly = null

var _pass := 0
var _fail := 0
var _bake = null
var _bus = null
## 收到的事件（能力 → 总线 → 测试，与 arena 的接法一致）
var _events: Array = []
var _ledger_backup := ""
var _records: Array = []


func _ready() -> void:
	print("[test] 富尔顿接线 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_ledger_backup = _read_text(PlayerFleet.PATH)
	PlayerFleet.clear()
	_bus = EventBusScript.new()
	var life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = _bus
	_bake.lifecycle = life
	life.bake_ref = weakref(_bake)
	# 接收方：与 arena 将来要写的那几行完全一样（入库交给 `fleet.gd`）
	_bus.fulton_resolved.connect(_on_fulton)

	_t_window()
	_t_sampling()
	_t_leash()
	_t_routing()
	_t_content()
	_t_fires()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	PlayerFleet.clear()
	_restore_ledger()
	await get_tree().process_frame
	get_tree().quit(_fail)


## 用户 2026-12-18 实测「富尔顿装置啥也没射出来」：`Fulton.tick()` 整个重写了武器 tick，
## 却没把"发射"转交回父类，装置于是永远不会被扳机触发（只有窗口结算那半边活着）。
## 这里钉住：**没在吊东西时它仍然按武器走**——父类 tick 第一步就是递减 `fire_cd`，
## 所以跑一次 tick 之后这个状态必须被建出来（漏了转交就还是 null）。
func _t_fires() -> void:
	var def: ModuleDef = ModuleDefs.get_module(&"core:fulton")
	_ok(def != null, "内容表里造得出 core:fulton（开火路径才验得下去）")
	if def == null:
		return
	var body = _bake.spawn_component([{"def": def, "xform": Transform2D.IDENTITY}])
	var m = body.modules[0]
	var ab = null
	for a in m.def.abilities:
		if a is AbilitiesScript.Fulton:
			ab = a
	_ok(ab != null, "装置上挂的确实是 Fulton 能力")
	if ab == null:
		body.queue_free()
		return
	_ok(m.get_state(&"fire_cd", null) == null, "开火冷却初始无状态（还没 tick 过）")
	ab.tick(body, m, STEP)
	_ok(m.get_state(&"fire_cd", null) != null,
		"闲置时 tick 会转交父类（武器）那条路：冷却状态被建出来")
	body.queue_free()


## 收到结算：走舰队账本的入库口。`claimed = true` 时车已经不属于这一格，
## 场景侧负责删掉它（这里模拟 arena 那一步）。
func _on_fulton(by, module, target, result: Dictionary) -> void:
	var got := Fleet.fulton(self, target, result)
	# 血量必须在 `free()` 之前抄：收容成功的车接下来就不属于这一格了
	var hp := _total_hp(target)
	_events.append({"by": by, "module": module, "target": target,
		"result": result, "entry": got, "hp": hp})
	if bool(got.get("claimed", false)) and is_instance_valid(target):
		target.free()


# ---------------------------------------------------------------- ① 起窗口

func _t_window() -> void:
	var ctx := _setup()
	var f = ctx["ability"]
	var mod = ctx["module"]
	var target = ctx["target"]

	# 打到自己车上的模块：不算抓住（同体/跳弹）
	_eng_hit(mod, player_assembly.modules[0])
	_ok(f.progress_of(mod) == 0.0, "打到自己车上不起窗口")

	# 弹体贴上目标 → 窗口满格开始
	_eng_hit(mod, target.modules[0])
	_ok(absf(f.progress_of(mod) - 1.0) < 1e-6, "弹体贴上目标 → 窗口起跳（进度 1.0）")

	# 窗口还在跑时又贴上一台：一个装置同时只吊一台，不换目标
	var other = _bake.spawn_component([{"def": DemoDefs.tank_tread(),
		"faction": Types.Faction.HOSTILE}])
	other.position = Vector2(0.0, -200.0)
	other.global_position = Vector2(0.0, -200.0)
	other.controller_module = other.modules[0]
	_eng_hit(mod, other.modules[0])
	_ok(mod.get_state(&"fulton_target", null) == target, "窗口进行中再命中不会改吊别台")
	other.free()
	_teardown(ctx)


# ---------------------------------------------------------------- ② 采样

func _t_sampling() -> void:
	var ctx := _setup()
	var f = ctx["ability"]
	var mod = ctx["module"]
	var target = ctx["target"]

	var idle: Dictionary = f.sample_of(mod)
	_ok(float(idle["speed"]) == 0.0 and float(idle["progress"]) == 0.0,
		"没起窗口时采样是空的")

	_eng_hit(mod, target.modules[0])
	for i in 20:
		target.linear_velocity = Vector2(240.0, 0.0)
		f.tick(player_assembly, mod, STEP)
	var s: Dictionary = f.sample_of(mod)
	_ok(absf(float(s["speed"]) - 240.0) < 1.0,
		"窗口内平均速度被记下来（%.1f px/s）" % float(s["speed"]))
	_ok(float(s["progress"]) > 0.0 and float(s["progress"]) < 1.0,
		"进度在推进（%.2f）" % float(s["progress"]))
	_ok(_events.is_empty(), "窗口没跑完不会有结算事件")
	_teardown(ctx)


# ---------------------------------------------------------------- ③ 绳长

func _t_leash() -> void:
	var ctx := _setup()
	var f = ctx["ability"]
	var mod = ctx["module"]
	var target = ctx["target"]
	var rec: Dictionary = ctx["rec"]

	_eng_hit(mod, target.modules[0])
	target.global_position = player_assembly.global_position + Vector2(f.leash_px + 200.0, 0.0)
	f.tick(player_assembly, mod, STEP)
	_ok(_events.size() == 1, "脱钩立刻结算（不等窗口跑完）")
	if _events.size() == 1:
		_ok(int(_events[0]["result"]["layer"]) == 1,
			"脱钩按 ① 未挂上处理（层 = %d）" % int(_events[0]["result"]["layer"]))
		_ok(not bool(_events[0]["entry"]["ok"]) and not bool(_events[0]["entry"]["claimed"]),
			"未挂上不动副本、不标 captured（%s）" % String(_events[0]["entry"]["reason"]))
		_ok(not bool(rec.get("captured", false)), "关卡副本里的这条记录原样保留")
	_teardown(ctx)


# ---------------------------------------------------------------- ④ 入库路由

## 扫种子把四层都撞一遍：③④ 进账本、② 只剔副本、① 什么都不动。
## 这是**同一条入库路**的证据——账本里只看得到 id 与模块快照，
## 看不到"这台车是焊回来的还是吊回来的"。
func _t_routing() -> void:
	var seen := {}
	for seed_v in range(1, 400):
		if seen.has(1) and seen.has(2) and seen.has(3) and seen.has(4):
			break
		var ctx := _setup()
		var f = ctx["ability"]
		var mod = ctx["module"]
		var target = ctx["target"]
		var rec: Dictionary = ctx["rec"]
		mod.set_state(f.seed_key, seed_v)
		var hp_before := _total_hp(target)
		var count_before := PlayerFleet.count()
		_eng_hit(mod, target.modules[0])
		for i in int(ceil(f.window / STEP)) + 2:
			# 结算那一帧接收方可能已经把这台车吊走了（`claimed`），之后不能再写它
			if not is_instance_valid(target):
				break
			target.linear_velocity = Vector2.ZERO
			f.tick(player_assembly, mod, STEP)
		var ev: Dictionary = _events.back()
		var layer := int(ev["result"]["layer"])
		var got: Dictionary = ev["entry"]
		if not seen.has(layer):
			seen[layer] = true
			if layer == 1:
				_ok(not bool(rec.get("captured", false)),
					"① 未挂上：副本记录不动（第 %d 号种子）" % seed_v)
			elif layer == 2:
				_ok(bool(rec.get("captured", false)) and bool(got["claimed"])
					and PlayerFleet.count() == count_before,
					"② 摔毁丢失：剔副本但不进账本（第 %d 号种子）" % seed_v)
			else:
				_ok(bool(got["ok"]) and bool(got["claimed"]),
					"%d 层：入库成功（第 %d 号种子，id=%s）"
						% [layer, seed_v, String(got.get("id", ""))])
				var v := PlayerFleet.find(String(got.get("id", "")))
				_ok(not v.is_empty(), "%d 层：账本里查得到这台车" % layer)
				_ok((v.get("modules", []) as Array).size() > 0,
					"%d 层：账本带模块快照（%d 块）"
						% [layer, (v.get("modules", []) as Array).size()])
				_ok(bool(rec.get("captured", false)), "%d 层：副本记录已剔除" % layer)
				if layer == 3:
					_ok(float(ev["hp"]) < hp_before,
						"③ 带损：血真的被打掉了（%.1f → %.1f）"
							% [hp_before, float(ev["hp"])])
		_teardown(ctx)
	for layer in [1, 2, 3, 4]:
		_ok(seen.has(layer), "扫 %d 个种子撞到了第 %d 层" % [399, layer])

	# 同一份输入 + 同一个种子 = 同一层（回放/联机都靠它）
	var a := _resolve_once(11)
	var b := _resolve_once(11)
	_ok(int(a["layer"]) == int(b["layer"]),
		"固定种子 → 结算层可复现（%d / %d）" % [int(a["layer"]), int(b["layer"])])


# ---------------------------------------------------------------- ⑤ 内容表

## 内容层的 `core:fulton` 必须真的造出"会发射的富尔顿"：
## 能力类型注册、`bullet` 引用、参数（冷却 / 弹速 / 窗口）全都要从 JSON 落进字段。
func _t_content() -> void:
	var dev: ModuleDef = ModuleDefs.get_module(&"core:fulton")
	_ok(dev != null, "内容表里有富尔顿装置（core:fulton）")
	if dev == null:
		return
	var ab = null
	for a in dev.abilities:
		if a is AbilitiesScript.Fulton:
			ab = a
	_ok(ab != null, "core:fulton 挂的是富尔顿能力（type = fulton）")
	if ab == null:
		return
	_ok(ab.bullet_def != null and ab.bullet_def.ballistic,
		"弹种是抛射体（%s）" % (String(ab.bullet_def.id) if ab.bullet_def != null else "空"))
	_ok(absf(ab.bullet_speed - 280.0) < 1e-6 and absf(ab.cooldown - 2.5) < 1e-6,
		"参数从内容表读进来（弹速 %.0f / 冷却 %.2f）" % [ab.bullet_speed, ab.cooldown])
	_ok(absf(ab.window - 3.0) < 1e-6, "回收窗口 %.1f s 也从内容表来" % ab.window)
	if ab.bullet_def != null:
		var reach: float = ab.bullet_speed * ab.bullet_def.projectile_lifetime
		_ok(reach > 150.0 and reach < 400.0,
			"射程 ≈ %.0f px（又慢又近：弹速 × 寿命）" % reach)


# ---------------------------------------------------------------- 场景

## 摆一台带富尔顿的玩家车 + 一台敌对目标，并把目标登记成这一关的 NPC。
func _setup() -> Dictionary:
	# 每次新建定义：能力对象挂在定义上，两台车共用一份会串成同一个窗口
	var fulton_def: ModuleDef = _fulton_def()
	player_assembly = _bake.spawn_component([
		{"def": DemoDefs.tank_tread(), "faction": Types.Faction.PLAYER},
		{"def": fulton_def, "faction": Types.Faction.PLAYER},
	])
	player_assembly.position = Vector2.ZERO
	player_assembly.global_position = Vector2.ZERO
	player_assembly.controller_module = player_assembly.modules[0]

	var target = _bake.spawn_component([
		{"def": DemoDefs.tank_tread(), "faction": Types.Faction.HOSTILE},
		{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(-56.0, 0.0)),
			"faction": Types.Faction.HOSTILE},
	])
	target.position = Vector2(0.0, 150.0)
	target.global_position = Vector2(0.0, 150.0)
	target.controller_module = target.modules[0]
	# 关掉物理积分：窗口采样要的是"我们摆进去的速度"，别混进漂移
	target.freeze = true

	var rec := {
		"npc": "hunter_mbt", "asm": target,
		"placement": {"npc": "hunter_mbt", "pos": [0, 150]},
	}
	_records.append(rec)
	_commit_level({"npcs": _records, "hulls": [], "loose": []})

	var entry := _fulton_entry()
	return {"ability": entry["ability"], "module": entry["module"],
		"target": target, "rec": rec}


func _teardown(ctx: Dictionary) -> void:
	_events.clear()
	var target = ctx.get("target", null)
	if is_instance_valid(target):
		target.free()
	_records.clear()
	_commit_level({"npcs": [], "hulls": [], "loose": []})
	if is_instance_valid(player_assembly):
		player_assembly.free()
	player_assembly = null


func _fulton_entry() -> Dictionary:
	for e in player_assembly.abilities:
		if e["ability"] is AbilitiesScript.Fulton:
			return e
	return {}


## 只跑一次结算、不落盘：用于验证"同种子同结果"。
func _resolve_once(seed_v: int) -> Dictionary:
	var ctx := _setup()
	var f = ctx["ability"]
	var mod = ctx["module"]
	var target = ctx["target"]
	mod.set_state(f.seed_key, seed_v)
	_eng_hit(mod, target.modules[0])
	for i in int(ceil(f.window / STEP)) + 2:
		if not is_instance_valid(target):
			break
		target.linear_velocity = Vector2.ZERO
		f.tick(player_assembly, mod, STEP)
	var res: Dictionary = _events.back()["result"]
	_teardown(ctx)
	return res


## 一台纯测试用的富尔顿装置：只关心能力，不关心外观。
func _fulton_def() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test:fulton_rig"
	d.polygon = ModuleDef.make_rect(48.0, 48.0)
	d.material = ModuleDef.MAT_MACHINE
	d.abilities.append(AbilitiesScript.Fulton.new())
	return d


## 一次"富尔顿弹体正面命中"，走的是**引擎的撞击结算**：
## 弹体把自己的归属记成开枪的那块（`damage_source`，与真实子弹同一条路），
## 撞击清单里放一条 impact，然后结算——命中事件就是从那里转给能力的。
## 伤害写 0：富尔顿弹头本来就又轻又慢，抓住跟"打掉多少血"无关。
func _eng_hit(shooter_module, target_module) -> void:
	var bomb = _bake.spawn_component([{"def": _bomb_def(), "faction": Types.Faction.PLAYER, "launch": true}])
	bomb.damage_source = shooter_module
	bomb._pending_impacts.append({
		"kind": "impact",
		"other": target_module.assembly,
		"my_module": bomb.modules[0],
		"other_module": target_module,
		"normal": Vector2.RIGHT,
		"my_damage": 0.0,
		"other_damage": 0.0,
		"emp": 0.0,
		"ignore_core": null,
		"break_my": null,
		"break_other": null,
	})
	bomb._resolve_impacts()
	bomb.free()


## 富尔顿弹头：又轻又小，纯粹是个"贴纸"。
func _bomb_def() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test:fulton_bomb"
	d.polygon = ModuleDef.make_rect(6.0, 6.0)
	d.material = ModuleDef.MAT_MACHINE
	d.mass = 0.02
	d.hp = 0.5
	d.ballistic = true
	d.projectile_lifetime = 0.9
	d.min_speed = 40.0
	return d


func _total_hp(asm) -> float:
	var s := 0.0
	for m in asm.modules:
		s += float(m.hp) + float(m.wreck_hp)
	return s


func _commit_level(rec: Dictionary) -> void:
	var out := rec.duplicate()
	out["wall_bodies"] = {}
	out["regions"] = []
	out["events_by_index"] = {}
	set_meta(&"level_load", out)


# ---------------------------------------------------------------- 工装

func _read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


func _restore_ledger() -> void:
	if _ledger_backup.is_empty():
		if FileAccess.file_exists(PlayerFleet.PATH):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(PlayerFleet.PATH))
		return
	var f := FileAccess.open(PlayerFleet.PATH, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(_ledger_backup)
	f.close()


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
