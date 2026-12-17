class_name StrategyMapDef
extends RefCounted

## 战略地图的定义（DESIGN §25.12）：`map.json` 读进来就是一个**对象**，不是裸字典。
##
## 为什么要有这一层：之前 `strategy_map` 直接握着 `JSON.parse_string` 的原字典，
## 于是"这图多大、每格多少像素、这一格什么地形、标签对应哪个模板"全靠调用方现查
## `Dictionary.get("...")`——键名打错不报错、缺字段静默退化成 1×1 的地图、
## 同一份兜底（`maxi(...,1)` / `maxf(...,56)`）在场景和两个测试工装里各抄一遍。
## 现在：**读 / 校验 / 取地形**只在这里，别处只拿字段和 `tag_at()`。
##
## 三条口径与原实现完全一致（单测锁着，改口径必须改测试）：
##   * `zones` 里**后写的区间盖住前面的**；区间是格坐标、左闭右开；
##   * 没配模板的标签回落 `default_tag` 的模板（不让某格"无模板可用"）；
##   * 玩家位置是**连续坐标（格单位）**，出生点只给初值，钳制仍归 `StrategyGrid`。
##
## 只管数据：格副本的生成 / 清理归 `StrategyLevelForge`，移动规则归 `StrategyTravel`。

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const StrategyGrid = preload("res://engine/strategy/grid.gd")

const DEFAULT_PATH := "data/strategy/map.json"

## 读到的东西是否可用。false 时 `error` 写清哪一条不合法——调用方据此**拒绝开局**，
## 而不是拿一张退化的空图硬跑（以前那种"错在数据、崩在别处"最难查）。
var ok := false
var error := ""
var cols := 0
var rows := 0
## 一格在屏幕上的边长（像素）：只影响显示，不进任何玩法计算。
var cell_px := 56.0
## 出生点（连续坐标，格单位）。只在"盘上没有存档位置"时用。
var player_start := Vector2(0.5, 0.5)
## **人自己走**的速度（格/秒）：没有舰队时的兜底，不是舰队速度（§26.2）。
var walk_speed := 2.6
## 战略武器射程（格，直线距离）。
var weapon_range := 5.0
## 默认地形标签：没被任何 zone 盖住的格就是它。
var default_tag := "open"
## 标签 → 显示名（HUD 用）；没配就显示标签本身。
var tag_labels: Dictionary = {}
## 标签 → 关卡模板路径（相对内容根）。
var templates: Dictionary = {}
## `[{tag, rect}]`，**顺序即覆盖顺序**（后写的盖住前面的）。
var zones: Array = []


## 读 `map.json`（外部同名文件优先，由 ContentResolver 决定从哪读）。返回 = `ok`。
##
## 做成实例方法而不是 `static func read() -> StrategyMapDef`：GDScript 编译这个脚本时
## 全局类名还没注册，静态函数的返回类型里写自己的 `class_name` 会报
## "Identifier not found"，所以"造对象"这一步交给调用方的 `.new()`。
func read(path := DEFAULT_PATH) -> bool:
	var text := ContentResolver.read_text(path)
	if text.is_empty():
		error = "读不到战略地图 %s（%s）" % [path, ContentResolver.source_of(path)]
		return false
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		error = "战略地图 %s 不是合法 JSON 对象" % path
		return false
	return parse(parsed, path)


## 从已经解析好的字典建定义。`source` 只进错误信息（单测给内存里的临时图时留空）。
##
## 校验**不提前返回**：先把能读的字段都读出来，最后统一判"能不能用"。
## 这样测试里那张只写了 `default_tag` + `zones` 的临时图，`tag_at()` 照样能问。
func parse(doc: Dictionary, source := "") -> bool:
	var where := source if not source.is_empty() else "地图数据"
	cols = int(doc.get("cols", 0))
	rows = int(doc.get("rows", 0))
	cell_px = maxf(float(doc.get("cell_px", 56.0)), 8.0)
	walk_speed = maxf(float(doc.get("move_speed", 2.6)), 0.1)
	weapon_range = maxf(float(doc.get("weapon_range", 0.0)), 0.0)
	default_tag = String(doc.get("default_tag", "open"))
	var start = doc.get("player_start", [])
	if start is Array and (start as Array).size() >= 2:
		player_start = Vector2(float(start[0]), float(start[1]))
	if doc.get("tag_labels") is Dictionary:
		tag_labels = (doc.get("tag_labels") as Dictionary).duplicate()
	if doc.get("templates") is Dictionary:
		templates = (doc.get("templates") as Dictionary).duplicate()
	for z in doc.get("zones", []):
		if z is Dictionary and not String((z as Dictionary).get("tag", "")).is_empty():
			zones.append((z as Dictionary).duplicate())

	var bad: Array = []
	if cols <= 0 or rows <= 0:
		bad.append("cols/rows 必须是正整数（读到 %d×%d）" % [cols, rows])
	# 默认地形必须有模板：否则每一格都要等玩家站上去才报错，那时已经来不及了。
	if template_path(default_tag).is_empty():
		bad.append("默认地形 %s 没有配模板" % default_tag)
	ok = bad.is_empty()
	if not ok:
		error = "%s：%s" % [where, "；".join(bad)]
	return ok


## 这一格的标签：`zones` 后写的盖住前面的，都没盖住就是 `default_tag`。
func tag_at(cell: Vector2i) -> String:
	var tag := default_tag
	for z in zones:
		if _zone_has(z, cell):
			tag = String((z as Dictionary).get("tag", tag))
	return tag


## 标签 → 模板路径；没配就回落默认标签的模板（空 = 连默认都没配，见 `ok`）。
func template_path(tag: String) -> String:
	var p := String(templates.get(tag, ""))
	if p.is_empty():
		p = String(templates.get(default_tag, ""))
	return p


## 标签 → 给人看的名字。
func tag_label(tag: String) -> String:
	var s := String(tag_labels.get(tag, ""))
	return s if not s.is_empty() else tag


func in_bounds(cell: Vector2i) -> bool:
	return StrategyGrid.in_bounds(cell, cols, rows)


## 位置钳进地图（上限是 cols/rows 本身：贴着右边线站是合法的）。
func clamp_pos(pos: Vector2) -> Vector2:
	return StrategyGrid.clamp_pos(pos, cols, rows)


func cell_count() -> int:
	return cols * rows


## 区间判定：`rect = [x, y, 宽, 高]`，**单位是格**，左闭右开。写歪的区间直接不算
## （宁可这一格退回默认地形，也不要按一个错形状去圈地）。
static func _zone_has(zone: Dictionary, cell: Vector2i) -> bool:
	var r = zone.get("rect", [])
	if not (r is Array) or (r as Array).size() < 4:
		return false
	var x0 := float(r[0])
	var y0 := float(r[1])
	return cell.x >= x0 and cell.y >= y0 \
		and cell.x < x0 + float(r[2]) and cell.y < y0 + float(r[3])
