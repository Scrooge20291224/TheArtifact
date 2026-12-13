extends RefCounted

## 模块定义登记表（NETPLAY M3b）：`def id` → `ModuleDef`。
##
## 客户端要画服务端运行时新生成的实体（子弹 / 分裂碎片 / 增援），
## 它手里只有快照里的 `def id`，所以必须有一条**两端一致**的解析路径。
##
## 唯一数据源是内容表 `content/data/modules.json`（id 带 `core:` 命名空间）；
## 这里只是把"表里没有、还在代码里造"的几个弹种补上，让解析只有一个入口。

const ModuleDefsScript = preload("res://content/prefabs/module_defs.gd")


## 找不到返回 null（快照里出现了本端没有登记的 id —— 版本不一致的典型症状）。
static func make(id: StringName):
	if ModuleDefsScript.has(id):
		return ModuleDefsScript.get_module(id)
	# 还没搬进 JSON 的内置弹种：它们只在这一处兜着，搬一条删一行。
	match String(ModuleDefsScript.qualify(id)):
		"core:shell_pellet":
			return DemoDefs.shell_pellet()
		"core:shell_bouncer":
			return DemoDefs.shell_bouncer()
		"core:emp_round":
			return DemoDefs.emp_bullet()
		"core:test_slug":
			return DemoDefs.test_slug()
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
