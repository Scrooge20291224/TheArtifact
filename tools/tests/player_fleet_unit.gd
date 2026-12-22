extends Node2D

## 【测试工装 · 不属于引擎】舰队账本单测（DESIGN §26.6 P0）。
##
## 测的是"数据层"这一层，不摆场、不开关：
##   1) 速度口径：a = (推力 − 摩擦权威) / 质量，巡航速度 = a × 60 s；a ≤ 0 记 0；
##      格/秒 = px/s ÷ 3000。
##   2) 载荷只算**存活**模块（destroyed 不算）；运载容量 = 可通行面积（甲板）。
##   3) 运载分配：容量校验（不够就拒绝并给原因）、不链式、不自运、解除后容量归还。
##   4) 舰队速度 = 自己走的载具里最慢的那台；把慢车装上去就提速。
##   5) 落盘往返：写盘 → reload → 同一个速度。
##   6) 旧档迁移：`fleet.json` 只有 placement，按蓝图重建模块快照后照样算得出速度。
##   7) 资源桶加减；`clear()` 连盘上一起清。
##
## 这个测试会动真实的用户目录（`user://strategy/`），所以**先备份、测完原样写回**。
##
## 用法：godot --headless --path . --quit-after 600 res://tools/tests/player_fleet_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const Vehicles = preload("res://game/prefabs/vehicles.gd")

var _pass := 0
var _fail := 0
var _backup := {}


func _ready() -> void:
	print("[test] 舰队账本 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_backup[PlayerFleet.PATH] = _read_text(PlayerFleet.PATH)
	_backup[PlayerFleet.LEGACY_PATH] = _read_text(PlayerFleet.LEGACY_PATH)
	# 从干净状态开跑（旧档迁移那一条会自己写 legacy 文件）
	_remove(PlayerFleet.PATH)
	_remove(PlayerFleet.LEGACY_PATH)
	PlayerFleet.clear()

	_t_speed()
	_t_payload_and_capacity()
	_t_carrier()
	_t_fleet_speed()
	_t_roundtrip()
	_t_migrate()
	_t_resources()
	_t_empty_reason()
	_t_clear()
	_print_real_table()

	_restore()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- ① 速度口径
func _t_speed() -> void:
	# 质量 100、推力 10000、摩擦 4000 → a = 60 px/s² → 60 s 后 3600 px/s = 1.2 格/秒
	var v := _veh("a", [_row(1000.0, 100.0, 10000.0, 4000.0, 0.0, false)])
	var c := PlayerFleet.cruise_of(v)
	_ok(is_equal_approx(float(c["accel"]), 60.0), "加速度 = (10000 − 4000) / 100 = 60 px/s²")
	_ok(is_equal_approx(float(c["px_per_s"]), 3600.0), "巡航速度 = 60 × 60 = 3600 px/s")
	_ok(is_equal_approx(float(c["cells_per_s"]), 1.2), "换算：3600 px/s = 1.2 格/秒（÷3000）")
	_ok(not bool(c["stuck"]) and bool(c["known"]), "有模块 + 推得动 → known 且不标红")

	# 推力顶不掉摩擦：不算负速度，记 0 并标"走不动"
	var s := PlayerFleet.cruise_of(_veh("s", [_row(1000.0, 100.0, 1000.0, 4000.0, 0.0, false)]))
	_ok(is_equal_approx(float(s["px_per_s"]), 0.0) and bool(s["stuck"]),
		"a ≤ 0 的载具巡航速度记 0（标红，不设下限）")

	# 没有抓地模块 → 用兜底摩擦
	var f := PlayerFleet.cruise_of(_veh("f", [_row(1000.0, 100.0, 5000.0, 0.0, 500.0, false)]))
	_ok(is_equal_approx(float(f["friction"]), 500.0), "没有抓地模块时取兜底摩擦（500）")

	# 空模块表 = 没测过速，不能当成 0 速
	var u := PlayerFleet.cruise_of({"id": "u", "modules": [], "carrier": ""})
	_ok(not bool(u["known"]), "没有模块快照 → known = false（不冒充 0 速）")


# ---------------------------------------------------------------- ② 载荷与容量
func _t_payload_and_capacity() -> void:
	var v := _veh("p", [
		_row(300.0, 10.0, 0.0, 0.0, 0.0, true),
		_row(200.0, 10.0, 0.0, 0.0, 0.0, false),
		_row(900.0, 10.0, 0.0, 0.0, 0.0, false, false),  # 已析构
	])
	_ok(is_equal_approx(PlayerFleet.payload_of(v), 500.0), "载荷只算存活模块（300 + 200，destroyed 不算）")
	_ok(is_equal_approx(PlayerFleet.carry_capacity(v), 300.0),
		"运载容量 = 可通行面积（只有 passable 那块算甲板）")


# ---------------------------------------------------------------- ③ 运载
func _t_carrier() -> void:
	PlayerFleet.add_resource(&"materials", 0.0)  # 触发落盘目录
	PlayerFleet.import_ship({"kind": "hull", "blueprint": "测试:母舰", "cell": [997, 997],
		"modules": [_row(1000.0, 50.0, 1000.0, 500.0, 0.0, true)]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "测试:小车", "cell": [997, 997],
		"modules": [_row(400.0, 10.0, 2000.0, 100.0, 0.0, false)]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "测试:大车", "cell": [997, 997],
		"modules": [_row(700.0, 10.0, 2000.0, 100.0, 0.0, false)]})
	var mother := "hull:测试:母舰@997,997"
	var small := "npc:测试:小车@997,997"
	var big := "npc:测试:大车@997,997"

	_ok(is_equal_approx(PlayerFleet.carry_capacity(PlayerFleet.find(mother)), 1000.0),
		"运输载具的运载力 = 甲板面积（1000 px²）")

	var r := PlayerFleet.set_carrier(small, mother)
	_ok(bool(r["ok"]), "小车装进母舰（需要 400 ≤ 1000）")
	_ok(is_equal_approx(PlayerFleet.used_capacity(mother), 400.0), "占用运载力 400")

	var r2 := PlayerFleet.set_carrier(big, mother)
	_ok(not bool(r2["ok"]) and String(r2["reason"]).contains("运载力不够"),
		"大车再装会被拒绝，并说清原因：%s" % String(r2["reason"]))

	var r3 := PlayerFleet.set_carrier(mother, mother)
	_ok(not bool(r3["ok"]), "不能自己运自己")

	var r4 := PlayerFleet.set_carrier(small, small)
	_ok(not bool(r4["ok"]), "不能把载具装进它自己")

	# 先把小车放下来，否则下面那条会先撞上"自己正被运载"
	PlayerFleet.release(small)
	_ok(is_equal_approx(PlayerFleet.used_capacity(mother), 0.0), "解除运载后容量当场归还")

	var r5 := PlayerFleet.set_carrier(mother, small)
	_ok(not bool(r5["ok"]) and String(r5["reason"]).contains("没有运载力"),
		"没有甲板的载具不能当运输载具：%s" % String(r5["reason"]))

	PlayerFleet.set_carrier(small, mother)
	var r6 := PlayerFleet.set_carrier(mother, big)
	_ok(not bool(r6["ok"]) and String(r6["reason"]).contains("载着别的载具"),
		"车上还载着别人时，它自己不能再被运走：%s" % String(r6["reason"]))

	var r7 := PlayerFleet.set_carrier(big, small)
	_ok(not bool(r7["ok"]), "被运载的载具不能再当运输载具")


# ---------------------------------------------------------------- ④ 舰队速度
func _t_fleet_speed() -> void:
	PlayerFleet.clear()
	# 快车：mass 100 / thrust 10000 / grip 4000 → 3600 px/s
	PlayerFleet.import_ship({"kind": "npc", "npc": "快车", "cell": [996, 996],
		"modules": [_row(400.0, 100.0, 10000.0, 4000.0, 0.0, false)]})
	# 慢车：mass 200 / thrust 6000 / grip 4000 → a = 10 → 600 px/s
	PlayerFleet.import_ship({"kind": "npc", "npc": "慢车", "cell": [996, 996],
		"modules": [_row(900.0, 200.0, 6000.0, 4000.0, 0.0, false)]})
	# 运输载具：甲板 2000
	PlayerFleet.import_ship({"kind": "hull", "blueprint": "测试:运输船", "cell": [996, 996],
		"modules": [_row(2000.0, 300.0, 8000.0, 1000.0, 0.0, true)]})
	var fast := "npc:快车@996,996"
	var slow := "npc:慢车@996,996"
	var ship := "hull:测试:运输船@996,996"

	var c := PlayerFleet.fleet_cruise()
	_ok(bool(c["known"]) and is_equal_approx(float(c["px_per_s"]), 600.0),
		"舰队速度 = 最慢的那台（600 px/s）")
	_ok(String(c["bottleneck"]) == slow, "瓶颈指向慢车（%s）" % String(c["bottleneck"]))
	_ok(is_equal_approx(float(c["cells_per_s"]), 0.2), "600 px/s = 0.2 格/秒")

	var r := PlayerFleet.set_carrier(slow, ship)
	_ok(bool(r["ok"]), "把慢车装上运输船（需要 900 ≤ 2000）")
	var c2 := PlayerFleet.fleet_cruise()
	# 运输船：a = (8000 − 1000) / 300 = 23.33 → 1400 px/s
	_ok(is_equal_approx(float(c2["px_per_s"]), 1400.0),
		"运走慢车后，舰队速度由剩下最慢的运输船决定（1400 px/s）")
	_ok(int(c2["carried"]) == 1, "被运载的载具不进最慢计算（carried = 1）")

	PlayerFleet.remove(ship)
	_ok(String(PlayerFleet.find(slow).get("carrier", "")) == "",
		"运输载具没了，被它运载的车自动解除运载")


# ---------------------------------------------------------------- ⑤ 落盘往返
func _t_roundtrip() -> void:
	PlayerFleet.clear()
	PlayerFleet.import_ship({"kind": "npc", "npc": "往返车", "cell": [995, 995],
		"modules": [_row(400.0, 100.0, 10000.0, 4000.0, 0.0, false)]})
	var before := PlayerFleet.fleet_cruise()
	PlayerFleet.reload()
	var after := PlayerFleet.fleet_cruise()
	_ok(PlayerFleet.count() == 1, "reload 后载具还在（1 台）")
	_ok(is_equal_approx(float(before["px_per_s"]), float(after["px_per_s"])),
		"往返一致：速度 %.1f → %.1f px/s" % [float(before["px_per_s"]), float(after["px_per_s"])])
	_ok(is_equal_approx(float(PlayerFleet.payload_of(PlayerFleet.find("npc:往返车@995,995"))), 400.0),
		"往返一致：载荷 400")


# ---------------------------------------------------------------- ⑥ 旧档迁移
func _t_migrate() -> void:
	# 造一份"旧档"：只有 placement，没有模块表（和 §25.17 的 fleet.json 一模一样）
	var legacy := {
		"schema": 1,
		"ships": [{
			"id": "hull:core:mothership_corvette@994,994",
			"kind": "hull", "npc": "", "blueprint": "core:mothership_corvette",
			"cell": [994, 994], "recorded_at": "2026-01-01 00:00:00",
			"placement": {"pos": [0, 0], "rot": 0, "damage": [], "missing": []},
		}],
	}
	var f := FileAccess.open(PlayerFleet.LEGACY_PATH, FileAccess.WRITE)
	_ok(f != null, "写得出旧档 fleet.json")
	if f != null:
		f.store_string(JSON.stringify(legacy, "\t", false))
		f.close()
	_remove(PlayerFleet.PATH)
	PlayerFleet.reload()

	var v := PlayerFleet.find("hull:core:mothership_corvette@994,994")
	_ok(not v.is_empty(), "旧档里的母舰被迁进新账本")
	var rows: Array = v.get("modules", [])
	_ok(rows.size() > 10, "模块快照按蓝图重建（%d 块）" % rows.size())
	var c := PlayerFleet.cruise_of(v)
	_ok(bool(c["known"]) and float(c["px_per_s"]) > 0.0,
		"迁移后算得出速度：%.1f px/s = %.3f 格/秒" % [float(c["px_per_s"]), float(c["cells_per_s"])])
	_ok(PlayerFleet.carry_capacity(v) > 2.0e6,
		"母舰甲板面积约 %.0f px²（运载力）" % PlayerFleet.carry_capacity(v))
	_ok(FileAccess.file_exists(PlayerFleet.LEGACY_PATH), "旧档保留原样（只读兼容）")


# ---------------------------------------------------------------- ⑦ 资源桶
func _t_resources() -> void:
	PlayerFleet.clear()
	var r := PlayerFleet.add_resource(&"materials", 120.0)
	_ok(bool(r["ok"]) and is_equal_approx(float(r["value"]), 120.0), "材料 +120")
	var r2 := PlayerFleet.add_resource(&"materials", -20.0)
	_ok(is_equal_approx(float(r2["value"]), 100.0), "材料 −20 → 100")
	var r3 := PlayerFleet.add_resource(&"materials", -500.0)
	_ok(not bool(r3["ok"]) and is_equal_approx(float(r3["value"]), 100.0),
		"扣成负数被拒绝，余额不变（100）")
	var r4 := PlayerFleet.add_resource(&"gold", 1.0)
	_ok(not bool(r4["ok"]), "没有这种资源 → 拒绝")


# ---------------------------------------------------------------- ⑧ 空账本的措辞
func _t_empty_reason() -> void:
	PlayerFleet.clear()
	var c := PlayerFleet.fleet_cruise()
	_ok(not bool(c["known"]) and String(c["reason"]) == "舰队里还没有载具",
		"空账本说\"舰队里还没有载具\"（不是\"全部在被运载\"）：%s" % String(c["reason"]))


# ---------------------------------------------------------------- ⑧ 清空
func _t_clear() -> void:
	PlayerFleet.import_ship({"kind": "npc", "npc": "待清", "cell": [993, 993],
		"modules": [_row(100.0, 10.0, 1000.0, 100.0, 0.0, false)]})
	PlayerFleet.add_resource(&"ammo", 30.0)
	PlayerFleet.clear()
	PlayerFleet.reload()
	_ok(PlayerFleet.count() == 0, "clear() 之后载具清空")
	_ok(is_equal_approx(float(PlayerFleet.resources().get("ammo", -1.0)), 0.0),
		"clear() 之后资源桶归零（盘上也一样）")


# ---------------------------------------------------------------- 真实比例（打印）
## 用**真实内容**（母舰蓝图 + 载具表）算一遍，把比例打给用户核对。
func _print_real_table() -> void:
	print("[test] —— 真实巡航速度表（1 px ≈ 1 cm，km/h = px/s × 0.036）——")
	PlayerFleet.clear()
	PlayerFleet.import_ship({"kind": "hull", "blueprint": "core:mothership_corvette",
		"cell": [992, 992]})
	for id in Vehicles.ids():
		var pre: Dictionary = Vehicles.get_prefab(StringName(String(id)))
		if pre.is_empty():
			continue
		var rows: Array = PlayerFleet._rows_from_specs(pre.get("specs", []), [])
		PlayerFleet.import_ship({"kind": "npc", "npc": String(id), "cell": [992, 992],
			"modules": rows})
	for v in PlayerFleet.vehicles():
		var c := PlayerFleet.cruise_of(v)
		print("  %-34s 质量 %7.1f · 推力 %9.0f · 摩擦 %9.0f · 巡航 %8.1f px/s = %5.2f 格/秒 = %5.1f km/h · 载荷 %9.0f · 甲板 %9.0f"
			% [String(v.get("id", "")), float(c["mass"]), float(c["thrust"]),
				float(c["friction"]), float(c["px_per_s"]), float(c["cells_per_s"]),
				float(c["px_per_s"]) * 0.036, PlayerFleet.payload_of(v),
				PlayerFleet.carry_capacity(v)])
	var fc := PlayerFleet.fleet_cruise()
	print("  舰队巡航 = %.1f px/s = %.2f 格/秒（瓶颈 %s）"
		% [float(fc["px_per_s"]), float(fc["cells_per_s"]), String(fc["bottleneck"])])


# ---------------------------------------------------------------- 工装
func _veh(id: String, rows: Array) -> Dictionary:
	return {"id": id, "modules": rows, "carrier": ""}


func _row(area: float, mass: float, thrust: float, grip: float, fallback: float,
		passable: bool, alive := true) -> Dictionary:
	return {"def": "test:row", "pos": [0.0, 0.0], "rot": 0.0, "area": area, "mass": mass,
		"thrust": thrust, "grip": grip, "fallback": fallback, "grip_scale": 1.0,
		"passable": passable, "alive": alive}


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


## 测完把玩家原来的存档写回去（本测试会写真实的 `user://strategy/`）。
func _restore() -> void:
	for path in _backup.keys():
		var text := String(_backup[path])
		_remove(String(path))
		if text.is_empty():
			continue
		var f := FileAccess.open(String(path), FileAccess.WRITE)
		if f == null:
			push_error("[test] 还原不了 %s" % String(path))
			continue
		f.store_string(text)
		f.close()


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
