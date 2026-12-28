extends RefCounted

## 模块定义登记表（NETPLAY M3b）：`def id` → `ModuleDef`。
##
## 客户端要画服务端运行时新生成的实体（子弹 / 分裂碎片 / 增援），
## 它手里只有快照里的 `def id`，所以必须有一条**两端一致**的解析路径。
##
## 唯一数据源是内容表 `content/data/modules.json`（id 带 `core:` 命名空间）。
## 武器/弹药已全部数据化（直射 weapon / 曲射 howitzer / 激光 laser 三类逻辑
## 在代码里，参数全在 JSON），这里不再有"表里没有、代码里造"的兜底。

const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")


## 找不到返回 null（快照里出现了本端没有登记的 id —— 版本不一致的典型症状）。
static func make(id: StringName):
	if ModuleDefsScript.has(id):
		return ModuleDefsScript.get_module(id)
	return null


## 登记表里查不到的 id 记在这里（每个 id 只报一次），用来定位"哪一类实体画不出来"。
static var _missing := {}


static func missing_ids() -> Array:
	return _missing.keys()


## 建不出来时的兜底：宁可画成一颗通用弹体，也不能让**整类实体凭空消失**。
## 看不见的实体比画错的实体难查得多——画错了至少位置和数量还对得上。
static func make_or_fallback(id: StringName):
	var d = make(id)
	if d != null:
		return d
	var key := String(id)
	if not _missing.has(key):
		_missing[key] = true
		push_warning("[net] 模块 id 未登记，先用通用弹体代替：%s" % key)
	return ModuleDefsScript.get_module(&"bullet")
