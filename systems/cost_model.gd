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


## 一次动作要花多少资源。`op` 见上面的 OP_*；`detail` 由具体动作自己解释
## （例如换槽位时给 {slot, module_def}），现在不参与计算。
static func cost_of(_op: StringName, _detail = null) -> int:
	return 0


## 现有资源够不够做这个动作。现在恒为真（代价为 0）。
static func can_afford(_op: StringName, _detail = null) -> bool:
	return cost_of(_op, _detail) <= 0
