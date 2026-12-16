class_name EntryExitNature
extends EventNature

## 战役进出口（DESIGN §25.16）：**同一种口，不分进出**，战役模式自动生成在场地四条边上。
##
## 为什么不做两个类型：玩家从哪个边进、就从哪个边出，语义完全一样——
## "人走进这个区域"就离开战术图。真正决定方向的是**位置**（哪条边、沿边比例），
## 不是这个 Nature 自己。
##
## 两个关键细节：
##   1. **出生在区内不能立刻触发**：进关时玩家就出生在这个区里，
##      所以要先"出去过一次"（`left` 信号）才武装；否则一进关就被送回去。
##   2. 只认战役（`CampaignPlan.is_player()`）：自由任务 / 联机不会生成这个区，
##      即使有也不会走这条路（那边是 PlayerSpawnNature，没有战略图）。

const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const NetSession = preload("res://engine/net/session/net_session.gd")

const STRATEGY_SCENE := "res://game/scenes/strategy_map.tscn"

## 这条口在哪条边（CampaignPlan.EDGE_*）
var edge := &""
## 场地内沿：把"沿边坐标"换算成 0..1 比例要用它
var bounds := Rect2()

var _armed := false


func setup_entry(p_host, p_rect: Rect2, p_visual: Dictionary,
		p_edge: StringName, p_bounds: Rect2) -> void:
	setup(p_host, p_rect, p_visual, &"exit_entry", "进出口", "player", false)
	edge = p_edge
	bounds = p_bounds
	# 先离开一次，这个口才生效（出生就在口里）
	left.connect(func(_asm): _armed = true)


func _maybe_trigger(asm) -> void:
	if not _armed:
		return
	if host != null and host.get("_net_watch") == true:
		return
	super._maybe_trigger(asm)


func _on_trigger(asm) -> void:
	if not record_exit(asm):
		return
	# 与撤离点同一条离场路：先停会话、撤掉关卡文件，再切场景。
	NetSession.stop()
	ContentResolver.set_level_file("")
	var ratio := ratio_at(asm.global_position)
	print("[campaign] 从%s离开战术图（沿边比例 %.2f）→ 回战略图"
		% [CampaignPlan.edge_label(edge), ratio])
	get_tree().change_scene_to_file(STRATEGY_SCENE)


## 只记账、不切场景（触发时先走它；测试工装也直接调它验证"边 + 比例"）。
func record_exit(asm) -> bool:
	if not CampaignPlan.is_player():
		return false
	CampaignPlan.finish_exit(CampaignPlan.cell, edge, ratio_at(asm.global_position))
	return true


## 玩家在这条边上的位置比例（0..1）。东西边的"沿边"是 y，南北边是 x。
func ratio_at(p: Vector2) -> float:
	if edge == CampaignPlan.EDGE_WEST or edge == CampaignPlan.EDGE_EAST:
		return clampf((p.y - bounds.position.y) / maxf(bounds.size.y, 1.0), 0.0, 1.0)
	return clampf((p.x - bounds.position.x) / maxf(bounds.size.x, 1.0), 0.0, 1.0)
