extends Node2D

## 【测试工装 · 不属于引擎】撤离点端到端冒烟（DESIGN §25.13）。
##
## 只验一件事：**踩到 EvacPoint 真的会切回战略地图**。
## 场景切换会把本节点连同测试现场一起释放，所以观察者挂在 `tree.root`
## （不属于当前场景），它负责在新场景就位后核对并退出。
##
## 用法：godot --headless --path . res://tools/smoke/evac_transition.tscn
## 退出码：0 = 换场成功；1 = 240 帧内没换场。

const EvacPointScript = preload("res://game/prefabs/evac_point.gd")


## 假主机：EventNature 只读这两样。
class FakeHost extends Node2D:
	var player_assembly = null
	var assemblies: Array = []
	var _net_watch := false


## 换场观察者：挂在 root 上，活过场景切换。
class Watcher extends Node:
	const TARGET := "res://game/scenes/strategy_map.tscn"

	var frames := 0

	func _process(_delta: float) -> void:
		frames += 1
		var cs = get_tree().current_scene
		var path := ""
		if cs != null:
			path = String(cs.scene_file_path)
		if path == TARGET:
			print("[smoke] PASS 撤离后当前场景 = %s" % path)
			get_tree().quit(0)
			return
		if frames > 240:
			print("[smoke] FAIL 240 帧内没有切到 %s（当前 %s）" % [TARGET, path])
			get_tree().quit(1)


func _ready() -> void:
	print("[smoke] 撤离点换场 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	var watcher := Watcher.new()
	# 此刻 root 正在装配当前场景，不能直接 add_child；延后一帧挂上去（它仍会活过换场）。
	get_tree().root.add_child.call_deferred(watcher)

	var asm := Node2D.new()
	add_child(asm)
	asm.global_position = Vector2(500.0, 500.0)
	var host := FakeHost.new()
	host.player_assembly = asm
	add_child(host)
	var ev = EvacPointScript.new()
	ev.setup(host, Rect2(Vector2.ZERO, Vector2(100.0, 100.0)), {}, &"evac", "撤离点")
	add_child(ev)

	await get_tree().process_frame
	# 踩进撤离点：下一帧 EvacPoint 就会切场景
	asm.global_position = Vector2(50.0, 50.0)
