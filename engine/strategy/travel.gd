extends RefCounted

## 战略图上的一次移动（DESIGN §26.2 / §26.3）：**位置、燃料、存档点三件事收在一处**。
##
## 为什么从 `strategy_map._process` 里搬出来：这一段是玩法规则，不是绘制——
## "走多远烧多少油""油不够就一步都不许挪""跨格才算存档点"。
## 留在场景里的三个后果：
##   * 要测"燃料够不够"必须起一个场景（`strategy_fleet_speed` 就是为了这个才变重）；
##   * 以后换个表现（航行动效、途中遭遇）就得把规则再抄一遍；
##   * 规则和存档副作用混在同一段 `_process` 里，很难说清"这一帧到底改了什么"。
##
## 三条口径：
##   1. **燃料按轨迹长度扣**（用户 2026-12-17 定）：不满一格、斜着走都按实际路程算，
##      不是整格计费；
##   2. **油不够就整步不做**：不半路停、不回退半格，位置原样返回；
##   3. **只有跨格才落盘**：`crossed = true` 是调用方的存档点（`PlayerFleet.save()`），
##      这里只改内存——逐帧写盘太贵。

const StrategyGrid = preload("res://engine/strategy/grid.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")

## 判定"油够不够"的容差：浮点累加会让"正好烧光"偶尔差一点点。
const EPS := 0.0001


## 走一步。返回：
##   `{pos, from_cell, cell, moved, burnt, ok, reason, crossed}`
##   * `pos`      —— 合法时是新位置；`ok = false` 时是**原位置**；
##   * `moved`    —— 这一步走了多少格（斜走已归一化）；
##   * `burnt`    —— 这一步烧掉的燃料（已从桶里扣掉；`ok = false` 时恒为 0）；
##   * `crossed`  —— 是否跨格（调用方据此落盘）。
static func step(pos: Vector2, dir: Vector2, speed: float, delta: float,
		cols: int, rows: int) -> Dictionary:
	var from_cell := StrategyGrid.cell_of(pos)
	var out := {
		"pos": pos, "from_cell": from_cell, "cell": from_cell,
		"moved": 0.0, "burnt": 0.0, "ok": true, "reason": "", "crossed": false,
	}
	var next := StrategyGrid.move(pos, dir, speed, delta, cols, rows)
	var moved := pos.distance_to(next)
	if moved <= 0.0:
		return out
	var rate := PlayerFleet.fleet_fuel_per_cell()
	if rate > 0.0:
		var need := rate * moved
		var left := float(PlayerFleet.resources().get("fuel", 0.0))
		if need > left + EPS:
			out["ok"] = false
			out["reason"] = "燃料不够：走这 %.2f 格要 %.2f，桶里只剩 %.2f（去拆解 / 拾取补给）" \
				% [moved, need, left]
			return out
		PlayerFleet.add_resource(&"fuel", -need, false)
		out["burnt"] = need
	out["pos"] = next
	out["moved"] = moved
	out["cell"] = StrategyGrid.cell_of(next)
	out["crossed"] = out["cell"] != from_cell
	return out


## 走一格要多少油（= 整支舰队每格之和）。给 HUD 用，别在界面里算。
static func fuel_per_cell() -> float:
	return PlayerFleet.fleet_fuel_per_cell()


## 桶里还剩多少油。
static func fuel_left() -> float:
	return float(PlayerFleet.resources().get("fuel", 0.0))
