extends RefCounted

## 房主的服务器规则（2026-12-28）：客户端**自带载具**接入时的自动放行判定。
##
## 公平性口径（定稿）：客户端的数据不与服务端一致——引擎相同而已。
## 所以"放不放"是房主的裁决，引擎只提供两样东西：
##   1. **规则自动放行**：默认放行 + 简单数值上限（模块数 / 总面积）。
##      全开 = 来了就自动进场；任一规则挡住 = 进待审批队列等房主手动裁决。
##   2. 手动放行永远可用——规则只是省事的过滤器，不是硬闸。
##
## 上限 0 = 该项不限制。配置持久化在 `user://net_host_config.json`，
## 管理面板（服务端按 Tab）里改，改一次存一次。

const SAVE_PATH := "user://net_host_config.json"

## 默认放行：规则全过的新请求不再进队列，直接给车进场。
static var default_allow := false
## 模块数上限（0 = 不限）
static var max_modules := 0
## 载具总面积上限，平方像素（0 = 不限）。面积是各模块 def.area() 之和。
static var max_area := 0.0


## 规则判定："" = 自动放行；非空 = 挡住的原因（请求进待审批队列，房主手动裁决）。
## stats 形如 {"name": String, "modules": int, "area": float}。
static func verdict(stats: Dictionary) -> String:
	if not default_allow:
		return "默认不放行（等房主审批）"
	var n := int(stats.get("modules", 0))
	if max_modules > 0 and n > max_modules:
		return "模块数 %d 超过上限 %d" % [n, max_modules]
	var a := float(stats.get("area", 0.0))
	if max_area > 0.0 and a > max_area:
		return "总面积 %.0f 超过上限 %.0f" % [a, max_area]
	return ""


## 一句话说明当前规则（面板顶部 / 日志用）。
static func summary() -> String:
	var parts := PackedStringArray()
	parts.append("默认放行" if default_allow else "逐个审批")
	if max_modules > 0:
		parts.append("模块数≤%d" % max_modules)
	if max_area > 0.0:
		parts.append("面积≤%.0f" % max_area)
	return " · ".join(parts)


# ---------------------------------------------------------------- 持久化

static func load() -> void:
	default_allow = false
	max_modules = 0
	max_area = 0.0
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(SAVE_PATH))
	if not (parsed is Dictionary):
		return
	default_allow = bool(parsed.get("default_allow", false))
	max_modules = int(parsed.get("max_modules", 0))
	max_area = float(parsed.get("max_area", 0.0))


static func save() -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify({
		"default_allow": default_allow,
		"max_modules": max_modules,
		"max_area": max_area,
	}, "\t"))
	f.close()
