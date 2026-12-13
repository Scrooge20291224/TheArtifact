extends RefCounted

## 模块定义登记表（NETPLAY M3b）：`def id` → `ModuleDef`。
##
## 客户端要画服务端运行时新生成的实体（子弹 / 分裂碎片 / 增援），
## 它手里只有快照里的 `def id`，所以必须有一条**两端一致**的解析路径。
## 这不是新数据源：内容层的模块本来就在 JSON 表里登记过，这里只是把
## "表里查不到的那几个内置件（子弹）" 补上，让解析只有一个入口。

const ModuleDefsScript = preload("res://content/prefabs/module_defs.gd")


## 找不到返回 null（快照里出现了本端没有登记的 id —— 版本不一致的典型症状）。
static func make(id: StringName):
	match String(id):
		"bullet":
			return DemoDefs.bullet(false)
		"bullet_air":
			return DemoDefs.bullet(true)
		# 内置弹种：这些是代码里造的（不在 JSON 表里），客户端也要认得，
		# 否则玩家自己打出去的弹在客户端会"整类消失"。
		"shell_pellet":
			return DemoDefs.shell_pellet()
		"shell_bouncer":
			return DemoDefs.shell_bouncer()
		"ciws_bullet":
			return DemoDefs.ciws_bullet(false)
		"ciws_bullet_air":
			return DemoDefs.ciws_bullet(true)
		"shell_semiauto":
			return DemoDefs.shell_semiauto(false)
		"shell_semiauto_air":
			return DemoDefs.shell_semiauto(true)
		"emp_bullet":
			return DemoDefs.emp_bullet()
		"grenade":
			return DemoDefs.grenade()
		"grenade_direct":
			return DemoDefs.grenade_direct()
		"test_slug":
			return DemoDefs.test_slug()
		# 概念示例关的玩家车：车体 / 侧裙 / 首上 / 主炮都是**代码里拿多边形拼的**，
		# 不在 JSON 模块表里。不登记的话，客户端给这台车烘影子体只会得到一串通用弹体
		# ——看起来就是"只有几个点"，而服务端一切正常。
		"demo_hull":
			return DemoDefs.demo_hull()
		"demo_skirt":
			return DemoDefs.demo_skirt()
		"demo_glacis":
			return DemoDefs.demo_glacis()
		"demo_cannon":
			return DemoDefs.demo_cannon()
		# 近防塔 / 拦截塔：同样是代码拼的件，玩家车出厂就带，客户端必须认得
		"w2_ciws":
			return DemoDefs.weapon_ciws()
		"w3_ciws_turret":
			return DemoDefs.ciws_turret()
		# 无线模块：玩家车出厂带一块（无线配对），客户端也要认得
		"wl1_link":
			return DemoDefs.wireless()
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
	return DemoDefs.bullet(false)

