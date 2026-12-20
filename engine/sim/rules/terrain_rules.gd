class_name TerrainRules
extends RefCounted

## 地形高度规则（纯函数，无状态，无副作用）。
## 地形三块的唯一原语都从这里出：height_at / los_ok / Δ 档位表。
## 内容层与测试都只调这些静态函数，不碰引擎内部状态。
##
## A1（本文件第一版）：height_at —— 平地恒 0，常数高度由 NatureStack 层提供。


## 地形高度查询：该点地面高度。
## 平地为 0.0；常数高度层返回该层高度。所有玩法统一读这一个入口。
static func height_at(nature, p: Vector2) -> float:
	if nature == null:
		return 0.0
	return nature.height_at(p)
