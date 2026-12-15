extends "res://tools/testbench/level_base.gd"

## 阶段 55：燃料与出力曲线（DESIGN §17 的验收场），首个迁到内容层的关卡。
##
## 玩家车尾挂一只 **15 秒**小油箱（满推口径）：不用干等就能看到见底；
## 场边两块装甲板供 F 对接——接上后同样油门明显变肉，是"重载"的对照组。


func setup(a) -> void:
	api = a
	# 小油箱：满推约 15 秒见底（油耗 0.7/s，实际约 21 秒）
	api.install_on_player(DemoDefs.fuel_tank(15.0), Vector2(-56.0, 0.0))
	# 重载对照组：对接已被内容层屏蔽（`content/capabilities.gd`），
	# 这两块装甲板改由**内容摆场**直接装上去——屏蔽的是玩家动作，不是内容布置。
	# 想比较轻载手感时，把这两行注释掉即可。
	api.install_on_player(DemoDefs.armor_plate(), Vector2(-30.0, -40.0))
	api.install_on_player(DemoDefs.armor_plate(), Vector2(-30.0, 40.0))
	hint = "左侧滑条=总出力（0–100%，越低越省油）· 5 加满燃料 · 已预装 2 块装甲板（对接已屏蔽）· 燃料见底后完全不能出力"


## 按 5 加满燃料：补给点的最小代理，只用于验收。
func on_key(event: InputEventKey) -> bool:
	if event.physical_keycode != KEY_5:
		return false
	var p = api.player()
	if p != null and p.has_fuel_tank():
		p.refuel()
		api.set_hint("燃料已加满（%.0f s 满推）" % p.fuel_left())
	return true
