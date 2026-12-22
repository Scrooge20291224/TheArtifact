class_name EvacPoint
extends EventNature

## 撤离点（DESIGN §25.13）：**到达即离开战术关，回到战略地图**。
##
## 判定与绘制全在 `EventNature`；这里只有"事件发生后做什么"一件事：
## 清掉这一局的关卡文件 → 切回战略地图。战略图自己用 static 变量记住上次站在哪，
## 所以回去还是原来那一格。
##
## 为什么清关卡文件：它是"这一局"的临时状态（战略图按 Enter 时写的）。
## 留着会让下一次从主菜单单人开局误用这一格——局外的状态不跨局。

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const NetSession = preload("res://engine/net/session/net_session.gd")

## 撤离后回到的 scene。
const TARGET_SCENE := "res://game/scenes/strategy_map.tscn"


func _on_trigger(_asm) -> void:
	# 联机观看端不推进本地流程：它看到的"车"只是服务器快照的投影，
	# 跟着跳场景会把客户端和服务器拆散（服务端没走，客户端已经回地图了）。
	if host != null and host.get("_net_watch") == true:
		return
	# 房主撤离 = 离开这一局：先停会话（与 arena 的「回主菜单」同一条路），
	# 否则端口和客户端会挂在已经被换掉的场景上。单人时 stop() 是空操作。
	NetSession.stop()
	# 关卡文件是"这一局"的临时状态，回战略地图时清掉，免得污染下一格。
	ContentResolver.set_level_file("")
	print("[evac] 撤离点触发 → 返回战略地图")
	get_tree().change_scene_to_file(TARGET_SCENE)
