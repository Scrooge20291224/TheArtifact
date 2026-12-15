extends Node2D

## 【测试工装 · 不属于引擎】打击视角截图（DESIGN §25.14）。
## 只做一件事：按 strike 计划起一个 arena，飞一秒后把**画面**存成 PNG，
## 顺便把场上所有装配体的阵营/型号打出来——用来确认"玩家载具到底有没有被生成"。
##
## 用法（要窗口，不能 --headless）：
##   godot --path . res://tools/smoke/strike_shot.tscn
## 产物：user://strike_shot.png

const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const ArenaScene = preload("res://game/scenes/arena.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

const LEVEL_FILE := "res://game/data/strategy/templates/open.json"


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var targeting := args.has("targeting")
	if targeting:
		StrikePlan.begin_targeting(Vector2i(3, 3), StrikePlan.WARHEAD_NUKE)
		StrikePlan.warhead = StrikePlan.WARHEAD_NUKE
	else:
		StrikePlan.begin_targeting(Vector2i(3, 3), StrikePlan.WARHEAD_NUKE)
		StrikePlan.set_target(Vector2(0.5, 0.5))
		StrikePlan.begin_strike(Vector2.RIGHT, StrikePlan.WARHEAD_NUKE)
	ContentResolver.set_level_file(LEVEL_FILE)

	var arena = ArenaScene.instantiate()
	add_child(arena)
	await get_tree().physics_frame
	for i in 50:
		await get_tree().physics_frame

	print("[shot] player_assembly = %s · assemblies = %d" % [
		str(arena.get("player_assembly")), (arena.get("assemblies") as Array).size()])
	for a in arena.get("assemblies"):
		if not is_instance_valid(a):
			continue
		var did := "?"
		if not a.modules.is_empty():
			did = String(a.modules[0].def.id)
		print("[shot] asm id=%s pos=%s" % [did, str(a.global_position)])

	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var out := "user://strike_shot_%s.png" % ("targeting" if targeting else "strike")
	img.save_png(out)
	print("[shot] 截图 = %s" % ProjectSettings.globalize_path(out))
	StrikePlan.clear()
	ContentResolver.set_level_file("")
	await get_tree().process_frame
	get_tree().quit(0)
