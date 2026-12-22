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
##      所以"开局就在区里"的那条边要先出去过一次才武装；否则一进关就被送回去。
##      **开局不在区里的边必须立刻武装**——四条边各有一块进出口，玩家只会出生在
##      其中一条里，其余三条从没见过玩家，等它们发 `left` 是等不到的，
##      第一次走进去就会被吃掉（要进出两趟才生效）。
##   2. 只认战役（`CampaignPlan.is_player()`）：自由任务 / 联机不会生成这个区，
##      即使有也不会走这条路（那边是 PlayerSpawnNature，没有战略图）。

const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const Fleet = preload("res://engine/strategy/fleet.gd")
const NetSession = preload("res://engine/net/session/net_session.gd")

const STRATEGY_SCENE := "res://game/scenes/strategy_map.tscn"

## 这条口在哪条边（CampaignPlan.EDGE_*）
var edge := &""
## 场地内沿：把"沿边坐标"换算成 0..1 比例要用它
var bounds := Rect2()

var _armed := false
## 是否已经拿"开局那一帧玩家在哪"做过武装判定（见 `_process`）。
var _probed := false


func setup_entry(p_host, p_rect: Rect2, p_visual: Dictionary,
		p_edge: StringName, p_bounds: Rect2) -> void:
	setup(p_host, p_rect, p_visual, &"exit_entry", "进出口", "player", false)
	edge = p_edge
	bounds = p_bounds
	# 出生就在这条口里的那条边：等它真的出去一次再武装。
	left.connect(func(_asm): _armed = true)


## 武装判定，在基类判定之前跑一次（玩家出生后就定型，不再变）：
##   · 开局玩家**不在**这条口的区里 → 立刻武装，第一次走进来就该走；
##   · 开局玩家**在**区里 → 不武装，等他出去（`left`）再武装，免得一进关就被送回去。
## 玩家还没出生时不判定（战役外的关卡、或者加载顺序靠后的场），下一帧再看。
func _process(delta: float) -> void:
	if not _probed and is_instance_valid(host):
		var watched: Array = _watched()
		if not watched.is_empty():
			_probed = true
			_armed = not rect.has_point(watched[0].global_position)
	super._process(delta)


func _maybe_trigger(asm) -> void:
	if not _armed:
		return
	if host != null and host.get("_net_watch") == true:
		return
	super._maybe_trigger(asm)


func _on_trigger(asm) -> void:
	if not record_exit(asm):
		return
	# 离场即结算舰队（§25.17）：此刻逻辑链上还接通的装配体都归玩家，
	# 它们连同损伤一起进 `user://strategy/fleet.json`，并从这一格的副本里剔除。
	# 必须在 `record_exit` 之后、切场景之前——`level_state.dump` 是在 `_exit_tree` 里跑的，
	# 晚一步就会先把这艘船当成"还在原地"写回副本。
	var fleet: Dictionary = Fleet.record(host, CampaignPlan.cell)
	if bool(fleet.get("ok", false)):
		if int(fleet.get("count", 0)) > 0:
			var ids: Array = []
			for ship in fleet.get("ships", []):
				ids.append(String((ship as Dictionary).get("id", "")))
			print("[campaign] 捕获 %d 艘：%s" % [int(fleet["count"]), str(ids)])
	else:
		print("[campaign] 舰队未结算：%s" % String(fleet.get("reason", "")))
	# 玩家自己那台车也回写账本：这一局在关卡里加装/拆掉的模块（车尾近防塔等），
	# 不回写的话舰队配置界面与下一关的玩家车都会停在出厂清单上。
	var refreshed := Fleet.record_player(host)
	if not refreshed.is_empty():
		print("[campaign] 玩家车回写账本：%s" % refreshed)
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
