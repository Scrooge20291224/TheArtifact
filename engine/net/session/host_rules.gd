extends RefCounted

## 房主的服务器规则（2026-12-28）：客户端**自带载具**接入时的自动放行判定。
##
## 公平性口径（定稿）：客户端的数据不与服务端一致——引擎相同而已。
## 所以"放不放"是房主的裁决，引擎只提供两样东西：
##   1. **规则自动放行**：默认放行 + 简单数值上限（模块数 / 总面积 / 总血量 /
##      总质量 / 锻造件数）。
##   2. 手动放行永远可用——规则只是省事的过滤器，不是硬闸。
##
## **参数合法区间**（2026-12-28，防君子不防小人）：数值护栏，防"合法但离谱"
## 的配置炸物理（NaN / 穿透 / 10⁹ 半径的爆炸圈）。检查面只能是**服务端认识
## 的字段**：
##   * build 对已知模块的 overrides——字段是引擎的，区间语义明确，全查；
##   * 上传锻造件里**引擎认识的键**——字段名集合是封闭的（`_apply_field` 只认
##     引擎字段表），所以"复制已知模块改名上传"绕不开：id 变了、字段名没变，
##     照样被钳。不认识的键原样保留——那可能是新模块自己的参数，服务端没有
##     区间可设（管不了，不是不想管）；嵌套深处的间接数值（推进器推力、
##     性能曲线）不在表内，随他去。
## 三档：clamp = 越界压回边界（稳定性底线）；deny = 压回**且**进待审批让
## 房主确认；off = 不查（房主自负）。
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
## 总血量上限（0 = 不限）：全车模块 def.hp 之和。
static var max_total_hp := 0.0
## 总质量上限（0 = 不限）：全车模块 def.mass 之和。
static var max_total_mass := 0.0
## 锻造件数量上限（0 = 不限）：自定义零件个数——控制"内容注入量"。
static var max_forged := 0
## 参数越界处理："clamp" 压回边界 / "deny" 压回并进待审批 / "off" 不查。
static var param_mode := "clamp"

## 数值参数的合法区间 [下限, 上限]。键 = 引擎字段名（ModuleDef / Weapon /
## Laser 的可写数值字段）；下限防退化（0 冷却 = 死循环），上限防物理炸服。
const PARAM_LIMITS := {
	"mass": [0.0, 100.0],
	"hp": [0.0, 10000.0],
	"armor": [0.0, 500.0],
	"explode_radius": [0.0, 500.0],
	"explode_dps": [0.0, 2000.0],
	"explode_lifetime": [0.0, 2.0],
	"explode_impulse": [0.0, 2000.0],
	"projectile_lifetime": [0.0, 30.0],
	"gravity": [0.0, 3000.0],
	"pellets": [1.0, 30.0],
	"spread_deg": [0.0, 60.0],
	"bullet_speed": [10.0, 5000.0],
	"cooldown": [0.02, 60.0],
	"dps": [0.0, 2000.0],
	"length": [10.0, 2000.0],
	"width": [1.0, 100.0],
	"fuel_seconds": [0.0, 120.0],
}


## 规则判定："" = 自动放行；非空 = 挡住的原因（请求进待审批队列，房主手动裁决）。
## stats 形如 {"modules", "area", "hp", "mass", "forged", "list"}。
static func verdict(stats: Dictionary) -> String:
	if not default_allow:
		return "默认不放行（等房主审批）"
	var n := int(stats.get("modules", 0))
	if max_modules > 0 and n > max_modules:
		return "模块数 %d 超过上限 %d" % [n, max_modules]
	var a := float(stats.get("area", 0.0))
	if max_area > 0.0 and a > max_area:
		return "总面积 %.0f 超过上限 %.0f" % [a, max_area]
	var hp := float(stats.get("hp", 0.0))
	if max_total_hp > 0.0 and hp > max_total_hp:
		return "总血量 %.0f 超过上限 %.0f" % [hp, max_total_hp]
	var mass := float(stats.get("mass", 0.0))
	if max_total_mass > 0.0 and mass > max_total_mass:
		return "总质量 %.1f 超过上限 %.1f" % [mass, max_total_mass]
	var forged := int(stats.get("forged", 0))
	if max_forged > 0 and forged > max_forged:
		return "锻造件 %d 件超过上限 %d" % [forged, max_forged]
	return ""


## 一句话说明当前规则（面板顶部 / 日志用）。
static func summary() -> String:
	var parts := PackedStringArray()
	parts.append("默认放行" if default_allow else "逐个审批")
	if max_modules > 0:
		parts.append("模块数≤%d" % max_modules)
	if max_area > 0.0:
		parts.append("面积≤%.0f" % max_area)
	if max_total_hp > 0.0:
		parts.append("血量≤%.0f" % max_total_hp)
	if max_total_mass > 0.0:
		parts.append("质量≤%.1f" % max_total_mass)
	if max_forged > 0:
		parts.append("锻造≤%d件" % max_forged)
	if param_mode != "off":
		parts.append("参数越界=%s" % ("拒绝" if param_mode == "deny" else "压回"))
	return " · ".join(parts)


# ---------------------------------------------------------------- 持久化

static func load() -> void:
	default_allow = false
	max_modules = 0
	max_area = 0.0
	max_total_hp = 0.0
	max_total_mass = 0.0
	max_forged = 0
	param_mode = "clamp"
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(SAVE_PATH))
	if not (parsed is Dictionary):
		return
	default_allow = bool(parsed.get("default_allow", false))
	max_modules = int(parsed.get("max_modules", 0))
	max_area = float(parsed.get("max_area", 0.0))
	max_total_hp = float(parsed.get("max_total_hp", 0.0))
	max_total_mass = float(parsed.get("max_total_mass", 0.0))
	max_forged = int(parsed.get("max_forged", 0))
	param_mode = String(parsed.get("param_mode", "clamp"))
	if not ["clamp", "deny", "off"].has(param_mode):
		param_mode = "clamp"


static func save() -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify({
		"default_allow": default_allow,
		"max_modules": max_modules,
		"max_area": max_area,
		"max_total_hp": max_total_hp,
		"max_total_mass": max_total_mass,
		"max_forged": max_forged,
		"param_mode": param_mode,
	}, "\t"))
	f.close()
