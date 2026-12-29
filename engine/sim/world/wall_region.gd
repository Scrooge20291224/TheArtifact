class_name WallRegion
extends RefCounted

## 一面墙的高度状态（墙 = 地形子类，2026-12-22 用户定："墙和地形是一样的，
## 只是墙可以破坏，除此之外和地形没有区别"）。
##
## 墙不再自成一套体系：整面墙在 NatureStack 里就是**一个地形高度层**，
## height 是 Callable(p) → 本类的 height_at —— 逐点砖块感知高度：
##   * 砖块完好：墙高 = 满高 × hp/max_hp（TerrainRules.wall_height_at 口径，
##     与地形高度同一套顶面语义，随伤害实时缩放）；
##   * 砖块塌了：该点高度 0 = 墙上的洞——弹从洞里飞过、车从洞里开过；
##   * 没有砖的点（rect 外）：0。
##
## 由此墙免费获得地形的全套处理：height_at / 视线遮挡 / 黑幕端点射线 /
## 弹体射线判挡 / 直射可达，全部走同一张层表，不再有墙专用旁路。
## 砖块的物理本体（NatureBlocker）承担实体阻挡——2026-12-29 起可破坏砖的
## 通行区域不再标 no_climb：车与地形同一套邻差门控（成对例外与弹体互不干扰），
## 可斜坡登顶、打矮可爬、塌砖留洞放行；无敌砖（含边界）保持 no_climb 纯物理。

## 整面墙的矩形（世界系）：高度层 area 的来源。
var rect := Rect2()
## 墙满高（region 的 height 字段）。
var max_height := 0.0
## 回指高度层（build_pass_regions 给砖块区域回填 layer 用）。
var layer = null
## 砖块 [{rect: Rect2, blocker: NatureBlocker}]——物理与血量的最小单位。
var bricks: Array = []


func add_brick(brick_rect: Rect2, blocker) -> void:
	bricks.append({"rect": brick_rect, "blocker": blocker})


## 逐点砖块感知高度（NatureStack height 层的 Callable 消费入口）。
func height_at(p: Vector2) -> float:
	for b in bricks:
		if (b["rect"] as Rect2).has_point(p):
			var blk = b["blocker"]
			if blk != null and is_instance_valid(blk):
				return blk.current_height()
			return 0.0  # 砖已塌（节点释放）：洞
	return 0.0
