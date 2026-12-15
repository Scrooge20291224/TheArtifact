extends "res://tools/testbench/level_base.gd"

## 阶段 57：**性能随损**验收场。
##
## 三台一模一样的履带车（只有车体，没有炮塔）在同一条走廊里来回跑。
## 唯一差别是车体模块的 `performance_scaling` / `performance_curve`：
##   甲 标准曲线：≤50% 血 → ×0.75，≤25% 血 → ×0.50（modules.json 里那份）
##   乙 对照组  ：flag=false，永远满出力——用来证明"只有开了才掉"
##   丙 陡曲线  ：≤75% 血 → ×0.50，≤50% 血 → ×0.20（用来证明曲线真的按 JSON 生效）
##
## 操作：**B** 给三台各打掉 12% 最大血量（走引擎的伤害结算，和子弹同一条路）。
## 用字母键而不是 F 键：F8 是编辑器的"停止运行"、F9 是暂停，从编辑器里跑会被直接掐掉。
## B 在引擎按键表里对应"调试射击"，但内容层先拿按键（game.gd 里 on_key 返回 true 就不再往下走），
## 所以这里消费掉之后，那发调试弹不会打出去。
##
## 判据：车顶那行数字里，"血"往下掉时 甲 的"出力"在 50%/25% 处台阶式下降，
## 速度随之掉下来；乙 的速度始终不掉；丙 在半血时就已经只剩 20% 出力。

const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")

## 来回跑的横向半幅：|x| 超过它就把"逃跑目标"翻到另一侧，车头跟着掉头
const BAND := 620.0
## 每次按键打掉的最大血量比例
const DAMAGE_STEP := 0.12

var _targets: Array = []
var _layer = null


func setup(a) -> void:
	api = a
	# 玩家站到走廊外侧，别挡着靶车的跑道
	var p = api.player()
	if p != null:
		p.global_position = Vector2(-760.0, 700.0)
		p.linear_velocity = Vector2.ZERO

	_spawn_target("甲 标准曲线", -320.0, true, [
		{"hp": 1.0, "scale": 1.0},
		{"hp": 0.5, "scale": 0.75},
		{"hp": 0.25, "scale": 0.5},
	])
	_spawn_target("乙 对照组(flag=关)", 0.0, false, [])
	_spawn_target("丙 陡曲线", 320.0, true, [
		{"hp": 1.0, "scale": 1.0},
		{"hp": 0.75, "scale": 0.5},
		{"hp": 0.5, "scale": 0.2},
	])

	_layer = Readout.new()
	_layer.targets = _targets
	api.game.add_child(_layer)
	hint = "性能随损验收：按 B 给三台各打 12%% 血 · 甲 在 50%%/25%% 台阶掉出力 · 乙（flag 关）不掉 · 丙 掉得更狠"


## 一台靶车：履带车体 + 一个"逃跑"输入源（背离目标点，摆正后满油门）。
## 目标点由 tick 左右翻面，所以车在 |x| ≤ BAND 的走廊里来回跑。
func _spawn_target(name: String, y: float, scaling: bool, curve: Array) -> void:
	var ov := {"performance_scaling": scaling}
	if scaling:
		ov["performance_curve"] = curve
	var def: ModuleDef = ModuleDefsScript.get_module(&"hull_track", ov, Types.Faction.NEUTRAL)
	if def == null:
		return
	var asm = api.spawn([{
		"def": def, "xform": Transform2D.IDENTITY, "faction": Types.Faction.NEUTRAL,
	}], Vector2(0.0, y))
	if asm == null:
		return
	asm.controller_module = asm.modules[0]

	var marker := Node2D.new()
	marker.position = Vector2(-900.0, y)
	api.game.add_child(marker)
	var flee = InputSources.Flee.new()
	flee.self_assembly = asm
	flee.target = marker
	api.control(asm, flee)

	_targets.append({
		"name": name,
		"asm": asm,
		"hull": asm.modules[0],
		"marker": marker,
		"nominal": _nominal_thrust(def),
	})


## 额定推力：只算正向喷口（倒车组不计入"前进出力"）。
func _nominal_thrust(def: ModuleDef) -> float:
	var total := 0.0
	for t in def.thrusters:
		if not t.reverse:
			total += t.max_force
	return total


func tick(_delta: float) -> void:
	for t in _targets:
		var asm = t["asm"]
		if not is_instance_valid(asm):
			continue
		var x: float = asm.global_position.x
		if x > BAND:
			t["marker"].global_position = Vector2(x + 420.0, asm.global_position.y)
		elif x < -BAND:
			t["marker"].global_position = Vector2(x - 420.0, asm.global_position.y)


func on_key(event: InputEventKey) -> bool:
	if event.physical_keycode != KEY_B:
		return false
	var hit := 0
	for t in _targets:
		var asm = t["asm"]
		var hull = t["hull"]
		if not is_instance_valid(asm) or hull == null:
			continue
		api.damage(asm, hull, hull.hp_max * DAMAGE_STEP)
		hit += 1
	api.set_hint("已对 %d 台靶车各造成 %d%% 最大血量伤害 · 看车顶的「出力」与「速度」" % [
		hit, int(round(DAMAGE_STEP * 100.0))])
	return true


## 车顶读数：血条 + 血量比例 + 出力系数 + 折算后的推力 + 实际速度。
## 画在世界坐标里（跟着车走），所以一眼就能把数字和那台车对上。
class Readout extends Node2D:
	var targets: Array = []

	func _ready() -> void:
		z_index = 96

	func _process(_delta: float) -> void:
		queue_redraw()

	func _draw() -> void:
		var font := ThemeDB.fallback_font
		for t in targets:
			var asm = t["asm"]
			var hull = t["hull"]
			if not is_instance_valid(asm) or not is_instance_valid(hull):
				continue
			var at: Vector2 = asm.global_position + Vector2(-135.0, -70.0)
			var alive: bool = hull.state == Types.State.ACTIVE
			if not alive:
				draw_string(font, at, t["name"], HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
					Color(0.75, 0.40, 0.38))
				draw_string(font, at + Vector2(0.0, 16.0), "已瘫痪",
					HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.75, 0.40, 0.38))
				continue
			var ratio: float = hull.hp_ratio()
			var scale: float = hull.output_scale()
			draw_string(font, at, t["name"], HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
				Color(0.75, 0.95, 1.0))
			draw_string(font, at + Vector2(0.0, 16.0),
				"血 %d%% · 出力 ×%.2f · 推力 %.0fN · 速度 %.0f" % [
					int(round(ratio * 100.0)), scale,
					float(t["nominal"]) * scale, asm.linear_velocity.length()],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.90, 0.94, 0.98))
			var bar := Rect2(at + Vector2(0.0, 23.0), Vector2(160.0, 5.0))
			draw_rect(bar, Color(0.0, 0.0, 0.0, 0.55), true)
			draw_rect(Rect2(bar.position, Vector2(bar.size.x * ratio, bar.size.y)),
				Color(0.35, 0.85, 0.45), true)
