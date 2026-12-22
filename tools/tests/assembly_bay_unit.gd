extends Node2D

## 【测试工装 · 不属于引擎】装配间地基单测（DESIGN §26.12，P5 + P9）。
##
## 测五件事，全部在"装配间侧"，不碰战役内容：
##   1) **记录 → 真装配体**：入账的模块快照能实例化回一台真装配体（`spawn_component`），
##      再抄一遍快照重新入账，物理量（质量 / 推力 / 载荷 / 甲板 / 巡航速度）必须一字不差。
##      母舰那条最狠：它的墙、地板、履带是蓝图现造的，`modules.json` 里查不回来。
##   2) **按接缝分裂**：切成两台，模块总数不变，各自都能自己认核心。
##   3) **前置条件**：只有"不是接缝 / 不是割点"会被拒绝，而且**一个模块都不动**；
##      **1+0 核照样能切**（用户 2026-12-17 改）——切出来的可能是无人机裸块。
##   4) **分裂结算**：切开的两块各自入账，主块沿用原 id、副块拿 `#n`，载荷守恒、摆位挪开。
##   5) **能不能出击**：活核 **或** 活无线模块；两样都没有就打感叹号、也不进舰队速度。
##
## 用法：godot --headless --path . --quit-after 1200 res://tools/tests/assembly_bay_unit.tscn
## 退出码 = 失败条数（0 = 全过）。
##
## 会动真实存档（`user://strategy/player_fleet.json`）：先备份、测完原样写回。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const Mothership = preload("res://game/prefabs/mothership.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")

const HULL := "core:mothership_corvette"

var _pass := 0
var _fail := 0
var _bake = null
var _backup := {}


func _ready() -> void:
	print("[test] 装配间地基 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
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

	_t_roundtrip_mothership()
	_t_roundtrip_npc()
	_t_split_ok()
	_t_split_drone_ok()
	_t_split_refuse_not_seam()
	_t_split_refuse_not_cut()
	_t_seams_and_preview()
	_t_split_record()
	_t_deploy_rules()
	_t_starter()

	PlayerFleet.clear()
	_restore()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- ① 往返一致

## 母舰：入账（活装配体抄快照）→ 实例化 → 再入账，物理量不变。
## 这条同时证明 `spec` 下标 / 位置配对两条取定义的路都走得通：
## 第一次入账的行走的是"没有下标"的配对路径（快照来自活装配体）。
func _t_roundtrip_mothership() -> void:
	var lay: Dictionary = Mothership.blueprint(StringName(HULL))
	_check(not lay.is_empty(), "读得到母舰蓝图 %s" % HULL)
	if lay.is_empty():
		return
	var asm = _bake.spawn_component(Mothership.build_specs(lay))
	var id := "hull:%s@1,1" % HULL
	PlayerFleet.import_ship({"kind": "hull", "blueprint": HULL, "cell": [1, 1]}, asm)
	var v: Dictionary = PlayerFleet.find(id)
	_check(not v.is_empty(), "母舰进了舰队账本")
	if v.is_empty():
		return
	var rows: Array = v.get("modules", [])
	_check(rows.size() == asm.modules.size(),
		"快照块数 = 场上块数（%d / %d）" % [rows.size(), asm.modules.size()])

	var again: AssemblyBody = PlayerFleet.instantiate(_bake, id)
	_check(again != null, "母舰能实例化回真装配体")
	if again == null:
		return
	_check(again.modules.size() == rows.size(),
		"实例化块数一致（%d / %d）" % [again.modules.size(), rows.size()])
	# 定义是不是真的取回来了：母舰有履带（带推进器的件，`modules.json` 里没有）
	var thrusters := 0
	for m in again.modules:
		thrusters += m.def.thrusters.size()
	_check(thrusters > 0, "实例化后推进器还在（%d 个喷口，说明取到的是真定义不是兜底件）"
		% thrusters)

	var id2 := "hull:%s@2,2" % HULL
	PlayerFleet.import_ship({"kind": "hull", "blueprint": HULL, "cell": [2, 2]}, again)
	var v2: Dictionary = PlayerFleet.find(id2)
	_check(not v2.is_empty(), "实例化后的母舰能重新入账")
	if v2.is_empty():
		return
	_stats_equal(PlayerFleet.stats(v), PlayerFleet.stats(v2), "母舰往返")
	_check(is_equal_approx(float(PlayerFleet.cruise_of(v)["px_per_s"]),
		float(PlayerFleet.cruise_of(v2)["px_per_s"])), "母舰往返 · 巡航速度一致（%.1f px/s）"
		% float(PlayerFleet.cruise_of(v)["px_per_s"]))


## NPC 载具：只给 placement（老存档迁移那条路）→ 快照带出生规格下标 → 实例化。
func _t_roundtrip_npc() -> void:
	var id := "npc:hunter_mbt@3,3"
	PlayerFleet.import_ship({"kind": "npc", "npc": "hunter_mbt", "cell": [3, 3]})
	var v: Dictionary = PlayerFleet.find(id)
	var rows: Array = v.get("modules", [])
	_check(rows.size() > 0, "按载具表重建出模块快照（%d 块）" % rows.size())
	var missing := 0
	for r in rows:
		if int((r as Dictionary).get("spec", -1)) < 0:
			missing += 1
	_check(missing == 0, "快照都带出生规格下标（缺 %d 块）" % missing)

	var asm: AssemblyBody = PlayerFleet.instantiate(_bake, id)
	_check(asm != null, "NPC 载具能实例化回真装配体")
	if asm == null:
		return
	_check(asm.modules.size() == rows.size(),
		"实例化块数一致（%d / %d）" % [asm.modules.size(), rows.size()])
	var id2 := "npc:hunter_mbt@4,4"
	PlayerFleet.import_ship({"kind": "npc", "npc": "hunter_mbt", "cell": [4, 4]}, asm)
	var v2: Dictionary = PlayerFleet.find(id2)
	if v2.is_empty():
		_check(false, "实例化后的 NPC 载具能重新入账")
		return
	_stats_equal(PlayerFleet.stats(v), PlayerFleet.stats(v2), "NPC 往返")


# ---------------------------------------------------------------- ② 按接缝分裂

## 核心—长杆—核心：长杆两头各贴一颗核，切哪条接缝都是 1+1。
func _t_split_ok() -> void:
	var body = _spar_body(true)
	body.global_position = Vector2(1000.0, 1000.0)
	var core_a = body.modules[0]
	var rod = body.modules[1]
	var core_b = body.modules[2]
	var n: int = body.modules.size()
	var r: Dictionary = _bake.split_at(body, rod, core_b)
	_check(bool(r["ok"]), "两侧各 1 核的接缝可以切（%s）" % String(r["reason"]))
	_check((r["cores"] as Array) == [1, 1], "预演给出每块各 1 核（%s）" % str(r["cores"]))
	var bodies: Array = r["bodies"]
	_check(bodies.size() == 2, "切成两台刚体（实际 %d）" % bodies.size())
	if bodies.size() != 2:
		return
	_check(bodies[0] == body, "原节点留给带控制器的那一块")
	_check(body.modules.size() + (bodies[1].modules as Array).size() == n,
		"模块总数不变（%d + %d = %d）"
		% [body.modules.size(), bodies[1].modules.size(), n])
	_check(not _linked_to(rod, core_b), "接缝边已经断开")
	_check(bodies[1].modules.has(core_b) and (bodies[1].modules as Array).size() == 1,
		"切出去的那一块就是那颗核")
	_check(bodies[1].control_core() == core_b, "切出去的那半台自己认核心（不再退化）")
	# 动量守恒：两颗核各自继承"质心处速度 + ω × r"，这里 ω=0、静止 → 都是 0
	_check(bodies[1].linear_velocity.length() < 0.01, "静止分裂不凭空产生速度")
	_check(body.modules.has(core_a) and body.modules.has(rod), "留在原节点的是另外那两块")


## 1+0（切出来的那半台没核）：**现在允许**（§26.12，用户 2026-12-17 改）——
## 那是无人机裸块：照样进舰队，只是打"不能出击"的记号，等改装补核或补无线模块。
func _t_split_drone_ok() -> void:
	var body = _spar_body(false)
	var rod = body.modules[1]
	var weight = body.modules[2]
	var n: int = body.modules.size()
	var pre: Dictionary = _bake.preview_split(body, rod, weight)
	_check(bool(pre["ok"]), "1+0 也能切（%s）" % String(pre["reason"]))
	_check((pre["cores"] as Array) == [1, 0], "核数照实报（%s）" % str(pre["cores"]))
	_check((pre["deployable"] as Array) == [true, false],
		"没核那侧不能出击（%s）" % str(pre["deployable"]))
	_check(body.modules.size() == n, "预演不改模块数")

	var r: Dictionary = _bake.split_at(body, rod, weight)
	_check(bool(r["ok"]), "分裂提交成功（%s）" % String(r["reason"]))
	var bodies: Array = r["bodies"]
	_check(bodies.size() == 2, "切成两台（%d）" % bodies.size())
	if bodies.size() == 2:
		_check(bodies[1].control_core() == null, "切出去那块本来就没有核（无人机）")


## 不是接缝：两块在同一个装配体里，但中间隔着别的模块、没有直接邻接边。
func _t_split_refuse_not_seam() -> void:
	var body = _spar_body(true)
	var core_a = body.modules[0]
	var core_b = body.modules[2]
	var n: int = body.modules.size()
	var r: Dictionary = _bake.split_at(body, core_a, core_b)
	_check(not bool(r["ok"]), "两块不相邻时拒绝分裂")
	_check(String(r["reason"]).contains("物理邻接边"), "拒绝原因写明不是接缝（%s）" % String(r["reason"]))
	_check(body.modules.size() == n, "拒绝后模块数不变（%d）" % body.modules.size())


## 不是割点：上下两根长杆把两头都连着，断一根还有另一根。
func _t_split_refuse_not_cut() -> void:
	var body = _bake.spawn_component([
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(-137.0, 0.0))},
		{"def": DemoDefs.spar_rod(), "xform": Transform2D(0.0, Vector2(0.0, -18.0))},
		{"def": DemoDefs.spar_rod(), "xform": Transform2D(0.0, Vector2(0.0, 18.0))},
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(137.0, 0.0))},
	])
	var core_a = body.modules[0]
	var rod1 = body.modules[1]
	var n: int = body.modules.size()
	_check(_linked_to(core_a, rod1), "测试场景摆对了（核心贴着长杆）")
	var r: Dictionary = _bake.split_at(body, core_a, rod1)
	_check(not bool(r["ok"]), "断一条边后还连着另一条 → 拒绝分裂")
	_check(String(r["reason"]).contains("割点"), "拒绝原因写明不是割点（%s）" % String(r["reason"]))
	_check(body.modules.size() == n, "拒绝后模块数不变（%d）" % body.modules.size())


# ---------------------------------------------------------------- ③ 接缝枚举与预演（UI 后端）

## UI 要做的两件事："这台车上有哪些接缝"、"某条接缝切下去行不行"。
## 预演必须**一个模块都不动**——否则"点一下预览"就成了"点一下拆开"。
func _t_seams_and_preview() -> void:
	var body = _spar_body(true)
	var links0 := _count_links(body)
	var list: Array = _bake.seams(body)
	_check(list.size() == 2, "三块一排有 2 条接缝（实际 %d）" % list.size())
	var legal := 0
	var illegal := 0
	for s in list:
		var p: Dictionary = _bake.preview_split(body, s["a"], s["b"])
		if bool(p["ok"]):
			legal += 1
			_check((p["cores"] as Array) == [1, 1], "预演给出每侧 1 核")
		else:
			illegal += 1
	_check(legal == 2 and illegal == 0, "两条接缝都合法（%d 合法 / %d 非法）" % [legal, illegal])
	_check(body.modules.size() == 3, "预演不改模块数（%d）" % body.modules.size())
	_check(_count_links(body) == links0, "预演不改邻接边（%d = %d）" % [_count_links(body), links0])

	var no_core = _spar_body(false)
	var legal2 := 0
	for s in _bake.seams(no_core):
		if bool(_bake.preview_split(no_core, s["a"], s["b"])["ok"]):
			legal2 += 1
	_check(legal2 == 2, "1+0 那台车的两条接缝都能切（%d）" % legal2)
	_check(no_core.modules.size() == 3, "预演不改那台车")

	var cross: Dictionary = _bake.preview_split(body, body.modules[0], body.modules[2])
	_check(not bool(cross["ok"]), "不相邻的两块预演也不合法（%s）" % String(cross["reason"]))


# ---------------------------------------------------------------- ④ 分裂结算（账本那一半）

## 切开之后两台各自入账：主块沿用原 id，副块拿 `#2`、再切一次是 `#3`。
func _t_split_record() -> void:
	# 四块一排：核—核—长杆—核。一次切在"核｜长杆"上，主块还留着两颗核，能再切一刀。
	var body = _bake.spawn_component([
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(-154.0, 0.0))},
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(-120.0, 0.0))},
		{"def": DemoDefs.spar_rod(), "xform": Transform2D.IDENTITY},
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(137.0, 0.0))},
	])
	var id := "npc:split_demo@5,5"
	var base := PlayerFleet.count()  # 前面几条往返测试已经进账了几台，这里只数增量
	PlayerFleet.import_ship({"kind": "npc", "npc": "split_demo", "cell": [5, 5],
		"placement": {"pos": [100.0, 100.0]}}, body)
	var payload0 := PlayerFleet.payload_of(PlayerFleet.find(id))
	_check(PlayerFleet.count() == base + 1, "融合体先入账（+1 台）")

	var r: Dictionary = _bake.split_at(body, body.modules[1], body.modules[2])
	var bodies: Array = r["bodies"]
	_check(bool(r["ok"]) and bodies.size() == 2, "先切成两台（%s）" % String(r["reason"]))
	if bodies.size() != 2:
		return
	var rec: Dictionary = PlayerFleet.split_record(id, bodies[0], bodies[1])
	_check(bool(rec["ok"]), "分裂结算写进账本（%s）" % String(rec["reason"]))
	var ids: Array = rec["ids"]
	_check(ids.size() == 2, "返回两个 id")
	if ids.size() != 2:
		return
	var main: Dictionary = PlayerFleet.find(id)
	var sub: Dictionary = PlayerFleet.find(String(ids[1]))
	_check(String(ids[0]) == id, "主块沿用原 id（%s）" % String(ids[0]))
	_check(String(ids[1]) == id + "#2", "副块 id 是原 id + #2（%s）" % String(ids[1]))
	_check((main.get("modules", []) as Array).size() == 2, "主块 2 块")
	_check((sub.get("modules", []) as Array).size() == 2, "副块 2 块（长杆 + 切走的那颗核）")
	_check(PlayerFleet.count() == base + 2, "舰队里多出一台（共 %d 台）" % PlayerFleet.count())
	_check(PlayerFleet.has_core(main) and PlayerFleet.has_core(sub), "两台都有活核（都能开）")
	_check(is_equal_approx(PlayerFleet.payload_of(main) + PlayerFleet.payload_of(sub), payload0),
		"载荷守恒（%.1f = %.1f）"
		% [PlayerFleet.payload_of(main) + PlayerFleet.payload_of(sub), payload0])
	var pos0: Array = (main.get("placement", {}) as Dictionary).get("pos", [])
	var pos1: Array = (sub.get("placement", {}) as Dictionary).get("pos", [])
	_check(pos1.size() >= 2 and is_equal_approx(float(pos1[0]) - float(pos0[0]), 200.0),
		"副块的战役摆位横移 200 px（不叠在一起出兵）")

	# 再切一次：主块上还剩两颗核，能再切；新 id 不能撞成两个 #2
	var r2: Dictionary = _bake.split_at(bodies[0], bodies[0].modules[0], bodies[0].modules[1])
	var bodies2: Array = r2["bodies"]
	_check(bool(r2["ok"]) and bodies2.size() == 2, "主块还能再切一刀（%s）" % String(r2["reason"]))
	if bodies2.size() == 2:
		var rec2: Dictionary = PlayerFleet.split_record(id, bodies2[0], bodies2[1])
		_check(String((rec2["ids"] as Array)[1]) == id + "#3",
			"再切出来的是 #3（%s）" % String((rec2["ids"] as Array)[1]))
		_check(PlayerFleet.count() == base + 3, "再分裂后共 %d 台" % PlayerFleet.count())

	# 拒绝：账本里没有这个 id
	var bad: Dictionary = PlayerFleet.split_record("npc:不存在@0,0", bodies[1], bodies[1])
	_check(not bool(bad["ok"]), "账本里没有的 id 拒绝结算")


# ---------------------------------------------------------------- ④ 出击资格（与分裂无关）

## 角色（用户 2026-12-18 定，§26.12）：
##   队长（玩家亲自驾驶，唯一）= 有活核，**不管有没有无线**；
##   僚机（无人）= **无核** + 有活无线模块（有核的车自己就是控制根，不能被配对）；
##   队长身上还得有无线模块，僚机才带得出去（遥控链路挂在队长上）；都没有 → 不能出击。
## 另外"能不能开动"（进舰队速度）只看核或无线，两样有一个就行。
func _t_deploy_rules() -> void:
	PlayerFleet.clear()
	var id_solo := "npc:有人车@8,8"
	var id_paired := "npc:遥控车@8,9"
	var id_bare := "npc:无人机@8,10"
	PlayerFleet.import_ship({"kind": "npc", "npc": "有人车", "cell": [8, 8],
		"modules": [_row_simple({"core": true})]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "遥控车", "cell": [8, 9],
		"modules": [_row_simple({"wireless": true})]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "无人机", "cell": [8, 10],
		"modules": [_row_simple({})]})
	# 带核 + 带无线的车：核让它当队长，无线只是队长的遥控链路——它**仍然当不了僚机**
	var id_both := "npc:有人遥控车@8,12"
	PlayerFleet.import_ship({"kind": "npc", "npc": "有人遥控车", "cell": [8, 12],
		"modules": [_row_simple({"core": true, "wireless": true})]})

	var d_solo: Dictionary = PlayerFleet.deploy_state(PlayerFleet.find(id_solo))
	var d_paired: Dictionary = PlayerFleet.deploy_state(PlayerFleet.find(id_paired))
	var d_bare: Dictionary = PlayerFleet.deploy_state(PlayerFleet.find(id_bare))
	var d_both: Dictionary = PlayerFleet.deploy_state(PlayerFleet.find(id_both))
	_check(bool(d_solo["leader"]) and bool(d_solo["ok"]), "有活核 → 能当队长")
	_check(not bool(d_solo["escort"]), "没无线 → 当不了僚机（只能被玩家开）")
	_check(bool(d_paired["escort"]) and bool(d_paired["ok"]) and not bool(d_paired["leader"]),
		"无核有无线 → 能当僚机")
	_check(not bool(d_bare["ok"]), "无核无无线 → 不能出击")
	_check(String(d_bare["reason"]).contains("队长"), "给出了不能出击的原因")
	_check(bool(d_both["leader"]) and not bool(d_both["escort"]),
		"有核的车不能被遥控配对：带无线也当不了僚机")
	_check(String(d_both["reason"]).contains("有核心"), "原因写明它只能当队长（%s）"
		% String(d_both["reason"]))

	# 编队：只带无线载具（没队长）→ 拒；队长 + 僚机 → 放行；裸块 / 带核的车当僚机 → 拒
	var plan_alone: Dictionary = PlayerFleet.deploy_plan("", [id_paired])
	_check(not bool(plan_alone["ok"]), "没队长 → 拒绝")
	_check(String(plan_alone["reason"]).contains("队长"),
		"原因写明缺队长（%s）" % String(plan_alone["reason"]))
	var plan_no_core: Dictionary = PlayerFleet.deploy_plan(id_paired, [])
	_check(not bool(plan_no_core["ok"]), "无线车当不了队长（没核）")
	var plan_ok: Dictionary = PlayerFleet.deploy_plan(id_both, [id_paired])
	_check(bool(plan_ok["ok"]), "带链路的队长 + 僚机 → 放行")
	_check(String(plan_ok["leader"]) == id_both and (plan_ok["escorts"] as Array) == [id_paired],
		"编队分角色正确（队长 %s / 僚机 %s）" % [String(plan_ok["leader"]),
			str(plan_ok["escorts"])])
	_check((plan_ok["ids"] as Array) == [id_both, id_paired], "出击顺序队长在前（%s）"
		% str(plan_ok["ids"]))
	# 队长身上没无线 → 一台僚机都带不了（遥控链路在队长上）
	var plan_leader_linkless: Dictionary = PlayerFleet.deploy_plan(id_solo, [id_paired])
	_check(not bool(plan_leader_linkless["ok"]), "队长没无线模块 → 带不了僚机")
	_check(String(plan_leader_linkless["reason"]).contains("队长没有无线模块"),
		"原因写明队长没链路（%s）" % String(plan_leader_linkless["reason"]))
	# 队长自己不算僚机（重复 id 被吞掉）
	var plan_two_cores: Dictionary = PlayerFleet.deploy_plan(id_solo, [id_solo])
	_check(bool(plan_two_cores["ok"]) and (plan_two_cores["escorts"] as Array).is_empty(),
		"队长自己不算僚机（重复 id 被吞掉）")
	# **核心修正**：带核的第二台车不能当僚机（它自己就是控制根）
	var id_solo2 := "npc:有人车2@8,11"
	PlayerFleet.import_ship({"kind": "npc", "npc": "有人车2", "cell": [8, 11],
		"modules": [_row_simple({"core": true})]})
	var plan_two_cores2: Dictionary = PlayerFleet.deploy_plan(id_both, [id_solo2])
	_check(not bool(plan_two_cores2["ok"]), "带核的车不能当僚机一起出击")
	_check(String(plan_two_cores2["reason"]).contains("当不了僚机"),
		"原因写明当不了僚机（%s）" % String(plan_two_cores2["reason"]))
	var plan_bare: Dictionary = PlayerFleet.deploy_plan(id_both, [id_bare])
	_check(not bool(plan_bare["ok"]), "裸块不能带")
	_check(not (PlayerFleet.deploy_plan(id_both, ["npc:不存在@0,0"]) as Dictionary)["ok"],
		"舰队里没有的 id 也不能带")
	# 默认队长优先选"带无线的队长"，否则僚机默认就带不出去
	_check(String(PlayerFleet.default_leader()) == id_both,
		"默认队长优先带无线的（%s）" % PlayerFleet.default_leader())

	# 舰队速度：无线载具开得动（参与），裸块不参与
	var c: Dictionary = PlayerFleet.fleet_cruise()
	_check(int(c["disabled"]) == 1, "只有 1 台开不动（%d）" % int(c["disabled"]))
	_check(String(c["bottleneck"]) != id_bare, "裸块不是瓶颈")
	_check(bool(c["known"]), "舰队速度算得出来（%s）" % String(c["reason"]))



# ---------------------------------------------------------------- ⑤ 初始载具入账

## 玩家自己的默认车（`player_demo`）本来就该在账本里：它是每关现造的，
## 从没走过捕获入口。开局发一次，模块行按 prefab specs 抄（带 `spec` 下标）。
func _t_starter() -> void:
	PlayerFleet.clear()
	var r: Dictionary = PlayerFleet.ensure_starter("player_demo", Vector2i(3, 4))
	_check(bool(r["ok"]), "初始载具发得出去（%s）" % String(r["reason"]))
	var id := String(r["id"])
	_check(id == "npc:player_demo@3,4", "id 带出生格（%s）" % id)
	var v: Dictionary = PlayerFleet.find(id)
	_check(not v.is_empty(), "初始载具在账本里")
	_check(bool(PlayerFleet.deploy_state(v)["leader"]), "初始载具带核心，能当队长")
	var rows: Array = v.get("modules", [])
	_check(rows.size() > 0, "初始载具有模块快照（%d 块）" % rows.size())
	var missing := 0
	for row in rows:
		if int((row as Dictionary).get("spec", -1)) < 0:
			missing += 1
	_check(missing == 0, "每块都带出生规格下标（缺 %d）" % missing)
	# 真定义能取回来：推进器还在（载具表直连，不是兜底件）
	var asm: AssemblyBody = PlayerFleet.instantiate(_bake, id)
	_check(asm != null, "初始载具能实例化")
	if asm != null:
		var thrusters := 0
		for m in asm.modules:
			thrusters += m.def.thrusters.size()
		_check(thrusters > 0, "实例化后推进器还在（%d 个喷口）" % thrusters)
		_check(PlayerFleet.cruise_of(v)["cells_per_s"] > 0.0,
			"初始载具算得出巡航速度（%.2f 格/秒）" % float(PlayerFleet.cruise_of(v)["cells_per_s"]))
	# 只发一次
	var again: Dictionary = PlayerFleet.ensure_starter("player_demo", Vector2i(3, 4))
	_check(not bool(again["ok"]), "第二次不再发（%s）" % String(again["reason"]))
	_check(PlayerFleet.count() == 1, "账本里还是 1 台（%d）" % PlayerFleet.count())


## 一行最小模块快照（`_row_of` 的形状，只留判据要用的列）。
func _row_simple(flags: Dictionary) -> Dictionary:
	return {
		"def": "core:test", "pos": [0.0, 0.0], "rot": 0.0,
		"area": 100.0, "mass": 10.0, "thrust": 1000.0, "grip": 100.0,
		"fallback": 150.0, "grip_scale": 1.0, "passable": false, "alive": true,
		"core": bool(flags.get("core", false)),
		"wireless": bool(flags.get("wireless", false)),
	}


# ---------------------------------------------------------------- 摆场

## 核心—长杆—核心（`with_core`）或 核心—长杆—配重（无核）。
## 长杆 240×14，核 34×34：核心放在 ±137 正好让边贴边（间距 0）。
func _spar_body(with_core: bool):
	var right: ModuleDef = DemoDefs.spar_core() if with_core else DemoDefs.spar_weight()
	return _bake.spawn_component([
		{"def": DemoDefs.spar_core(), "xform": Transform2D(0.0, Vector2(-137.0, 0.0))},
		{"def": DemoDefs.spar_rod(), "xform": Transform2D.IDENTITY},
		{"def": right, "xform": Transform2D(0.0, Vector2(137.0, 0.0))},
	])


func _linked_to(a, b) -> bool:
	for w in a.links:
		if w.get_ref() == b:
			return true
	return false


## 这台装配体上现有的邻接边数（预演不许改它）。
func _count_links(body) -> int:
	var n := 0
	for m in body.modules:
		n += m.links.size()
	return n


# ---------------------------------------------------------------- 断言

func _stats_equal(a: Dictionary, b: Dictionary, what: String) -> void:
	for k in ["mass", "thrust", "friction", "payload", "deck_area"]:
		_check(is_equal_approx(float(a.get(k, -1.0)), float(b.get(k, -2.0))),
			"%s · %s 一致（%.3f / %.3f）"
			% [what, k, float(a.get(k, -1.0)), float(b.get(k, -2.0))])


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)


# ---------------------------------------------------------------- 存档备份/写回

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
