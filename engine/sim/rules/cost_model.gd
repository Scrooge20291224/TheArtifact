extends RefCounted

## 资源代价的唯一收口（DESIGN §25.11 ⑤）。
##
## 资源口径**暂不设定**，所以这里现在一律返回 0。规则只有一条：
## **调用点不许写死数字**——要代价就问这里，以后接真实经济系统时
## 只改这一个文件，所有调用点一行不动。
##
## 参数用"动作 + 细节"而不是 N 个专用函数：换槽位、生产模块、修理
## 迟早会有各自的定价表，但那是这张表内部的事，不是调用点的分支。

## 动作名。先用字符串常量占位，不建枚举——真正的口径还没定。
const OP_REPLACE_SLOT := &"replace_slot"
const OP_PRODUCE := &"produce"
const OP_REPAIR := &"repair"

## 修理的计价口径（用户 2026-12-17 定：原来"没有代价"，改成按**修多少功能血量**收钱）。
## 残骸耐久（结构损伤）不计价——修理根本不动它。
## **唯一定价口**：装配间、以后的维修台都问这里，改价只改这两个常量。
const REPAIR_KIND := &"parts"
## 每 1 点功能血量多少零件（零件 = 修理材料；`PlayerFleet.RES_KINDS` 里的 `parts`）。
const REPAIR_PER_HP := 0.6

## **调试开关**（用户 2026-12-17）：经济系统还没接，先把"钱"当无限。
## 打开时**照常显示代价**（界面要让人看到花多少），只是不真扣、也不受余额限制。
## 接真实经济后把它关掉即可，调用点一行不用改。
const DEBUG_UNLIMITED := true


## 修 `hp_amount` 点功能血量要多少（浮点，调用方再按整件取整/显示）。
static func repair_cost(hp_amount: float) -> float:
	return maxf(hp_amount, 0.0) * REPAIR_PER_HP


## 一次动作要花多少资源。`op` 见上面的 OP_*；`detail` 由具体动作自己解释
## （修理：`{hp: 要修的功能血量}`）。
static func cost_of(op: StringName, detail = null) -> int:
	if op == OP_REPAIR and detail is Dictionary:
		return int(ceil(repair_cost(float((detail as Dictionary).get("hp", 0.0)))))
	return 0


## 手上 `available` 够不够做这个动作。资源桶在别处（经济层），这里只比数字。
static func can_afford(op: StringName, detail = null, available := 0.0) -> bool:
	return cost_of(op, detail) <= int(available)
