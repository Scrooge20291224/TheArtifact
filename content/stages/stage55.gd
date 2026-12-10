extends "res://content/level.gd"

## 阶段 55：燃料与出力曲线（DESIGN §17 的验收场），首个迁到内容层的关卡。
##
## 玩家车尾挂一只 **15 秒**小油箱（满推口径）：不用干等就能看到见底；
## 场边两块装甲板供 F 对接——接上后同样油门明显变肉，是"重载"的对照组。


func setup(a) -> void:
	api = a
	# 小油箱：满推约 15 秒见底（油耗 0.7/s，实际约 21 秒）
	api.install_on_player(DemoDefs.fuel_tank(15.0), Vector2(-56.0, 0.0))
	var plates = api.spawn([
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(-20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(20.0, 0.0)), "faction": Types.Faction.NEUTRAL},
	], Vector2(240.0, -140.0))
	if plates == null:
		push_warning("阶段 55：加重用的装甲板没刷出来")
	hint = "左侧滑条=总出力（0–100%，越低越省油）· 5 加满燃料 · F 对接右下两块装甲板加重 · 燃料见底后完全不能出力"


## 按 5 加满燃料：补给点的最小代理，只用于验收。
func on_key(event: InputEventKey) -> bool:
	if event.physical_keycode != KEY_5:
		return false
	var p = api.player()
	if p != null and p.has_fuel_tank():
		p.refuel()
		api.set_hint("燃料已加满（%.0f s 满推）" % p.fuel_left())
	return true
