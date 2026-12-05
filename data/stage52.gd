extends RefCounted

## 阶段 52（控制拓扑验收）的场景声明。
## **玩家车装什么只在这张表里写一次**：`builtin_wireless` 是出厂就烘焙在车体中心的那块无线，
## `extras` 是开局前额外安装的配件（测试脚手架，不是运行时装配——正式游戏里模块只能靠对接/配对）。
## 场上的敌人/散件仍由各 `_spawn_*` 负责：它们要摆位姿、登记连接边，属于场景脚本而非数据。
const SCENES := {
	1: {
		"builtin_wireless": true,
		"extras": [{"def": &"weapon_cannon", "at": Vector2(0.0, -52.0)}],
		"turn_to_steer": true,
	},
	2: {
		"builtin_wireless": true,
		"extras": [
			{"def": &"weapon_cannon", "at": Vector2(0.0, -52.0)},
			{"def": &"capture_unit", "at": Vector2(64.0, 0.0)},
		],
		"turn_to_steer": true,
	},
	3: {
		"builtin_wireless": true,
		"extras": [{"def": &"capture_unit", "at": Vector2(64.0, 0.0)}],
		"turn_to_steer": false,
	},
	4: {
		"builtin_wireless": true,
		"extras": [],
		"turn_to_steer": false,
	},
	5: {
		"builtin_wireless": true,
		"extras": [],
		"turn_to_steer": false,
	},
	6: {
		"builtin_wireless": true,
		"extras": [{"def": &"hack_unit", "at": Vector2(0.0, 56.0)}],
		"turn_to_steer": false,
	},
	7: {
		"builtin_wireless": true,
		"extras": [
			{"def": &"hack_unit", "at": Vector2(0.0, 56.0)},
			{"def": &"capture_unit", "at": Vector2(64.0, 0.0)},
		],
		"turn_to_steer": false,
	},
	8: {
		"builtin_wireless": true,
		"extras": [{"def": &"hack_unit", "at": Vector2(0.0, 56.0)}],
		"turn_to_steer": false,
	},
}
