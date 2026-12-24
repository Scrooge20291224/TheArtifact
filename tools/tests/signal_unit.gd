extends Node2D

## 【测试工装 · 不属于引擎】电子战链路判据（DESIGN §28.3 / §28.4）。
##
## **判据表在 JSON 里**（`tools/tests/signal/cases/*.json`，与 `terrain/cases/*.json`
## 同一格式）——加一条口径就改表，不动脚本：
##   e1_attenuation.json  距离衰减 / 遮挡 / 发射功率
##   e2_jam.json          干扰叠加 / 距离衰减 / 抗干扰 / 钳制
##   e3_latency.json      延迟曲线 / 断链门限
##
## 本脚本只做三件事：跑表、验 `lat_max` 与引擎常量一致、补纯代码边界。
## 真实刚体（两台车 + 干扰机）的摆场验证在 `levels/e1_link.json`，随 §28.6 第 2 步接线。
##
## 用法：godot --headless --path . res://tools/tests/signal_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const SignalField = preload("res://engine/sim/rules/signal_field.gd")
const CASES_DIR := "res://tools/tests/signal/cases/"
const FILES := ["e1_attenuation.json", "e2_jam.json", "e3_latency.json"]

var _pass := 0
var _fail := 0


func _ready() -> void:
	for f in FILES:
		_run_case_file(CASES_DIR + f)
	_t_edges()
	_t_link_bundle()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## 跑一张判据表。表里两种期望：
##   expect_quality —— 用 quality() 算（可带 dist/d0/tx_power/occlusion/jammers/jam_resist）
##   expect_latency —— 用 latency_ms(quality) 算（quality 是输入）
func _run_case_file(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_ok(false, "读不到判据表 %s" % path)
		return
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	if not (doc is Dictionary):
		_ok(false, "%s 不是合法 JSON 对象" % path)
		return
	var base_d0 := float(doc.get("d0", 310.0))
	if doc.has("lat_max") and absf(float(doc["lat_max"]) - SignalField.LAT_MAX) > 0.01:
		_ok(false, "%s 的 lat_max=%.0f 与引擎常量 %.0f 不一致"
			% [path, float(doc["lat_max"]), SignalField.LAT_MAX])
	var cases: Array = doc.get("cases", [])
	_ok(not cases.is_empty(), "%s 至少有一条判据" % path.get_file())
	for c in cases:
		var label := String(c.get("name", "?"))
		if c.has("expect_quality"):
			var q := SignalField.quality(
				float(c.get("dist", 0.0)),
				float(c.get("d0", base_d0)),
				float(c.get("tx_power", 1.0)),
				float(c.get("occlusion", 1.0)),
				c.get("jammers", []),
				float(c.get("jam_resist", 0.0)))
			var want := float(c["expect_quality"])
			_ok(absf(q - want) <= 0.002, "%s → quality %.4f（期望 %.4f）" % [label, q, want])
		if c.has("expect_latency"):
			var ms := SignalField.latency_ms(float(c.get("quality", 0.0)))
			var want_ms := float(c["expect_latency"])
			var got_s := "断链 −1" if ms < 0.0 else "%.2f ms" % ms
			var want_s := "断链 −1" if want_ms < 0.0 else "%.2f ms" % want_ms
			_ok(absf(ms - want_ms) <= 0.02, "%s → %s（期望 %s）" % [label, got_s, want_s])


## 纯代码边界：负距离、出力/量程为 0、抗干扰钳制
func _t_edges() -> void:
	_ok(SignalField.quality(-50.0, 310.0) == 1.0, "负距离按 0 处理（贴脸满信号）")
	_ok(SignalField.quality(310.0, 310.0, 1.0, 1.0, [], 5.0) == 0.5,
		"抗干扰 >1 按 1 处理（不会把信号放大）")
	_ok(SignalField.latency_ms(1.5) == 0.0, "质量 >1 按 1 处理（延迟不为负）")


## 一步到位：上下行同值（DESIGN §28.2：下行变量预留）
func _t_link_bundle() -> void:
	var l := SignalField.link(310.0, 310.0)
	_ok(is_equal_approx(float(l["quality"]), 0.5), "link() 带出 quality")
	_ok(float(l["uplink_latency"]) == float(l["downlink_latency"]),
		"上下行同值（%s ms）" % str(l["uplink_latency"]))
	var dead := SignalField.link(1240.0, 310.0, 1.0, 1.0, [{"dist": 0.0, "power": 2.0}])
	_ok(float(dead["uplink_latency"]) == -1.0, "压到断链时 link() 返回 −1")


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
