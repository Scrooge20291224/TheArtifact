extends RefCounted

## 玩家自定义键位（2026-12-27 定稿落地）：**按模块 def id 记覆盖键**。
##
## 三层口径：
##   1. 能力自带的默认键（Boost=KEY_R / Hover=KEY_T / 武器对空切换=KEY_X）——
##      写死在 abilities.gd，是"出厂键位"；
##   2. `user://keybinds.json` 里玩家的覆盖键（按模块 id，比如把某台枪的
##      对空切换从 X 挪到 C）——本类负责；
##   3. 读键走 `key_of(def_id, default)`：覆盖 > 默认。
##
## 覆盖键是**全局**的（同一模块 id 在任何车上都生效）：改键改的是"这类模块"
## 的触发键，不是某台车的那一块——装配台同一张图纸造出的车手感一致。
## 引擎侧零特例：能力 trigger 时现问 `key_of`，没覆盖就是默认键。

const SAVE_PATH := "user://keybinds.json"

## def_id(String) → 按键码(int)。空表 = 全部用默认键。
static var overrides := {}

## 游戏动作注册表（2026-12-27 键位解耦）：不属于任何模块能力的**场景级动作**
## （无线配对 U / 对接 F / 解对接 G / 入侵连打 K / 测试加油 5）。宿主场景启动时
## register_action 登记，改键面板自动枚举，覆盖键与模块能力共用同一张表
## （动作 id 形如 "game:xxx"，与模块 id 同一命名空间，互不撞键）。
## 加一个新动作 = 宿主多登记一条，**不写任何按键分支**。
static var actions := {}


## 登记一个游戏动作：id、面板显示名、出厂默认键。
static func register_action(id: String, label: String, default_key: int) -> void:
	actions[id] = {"label": label, "default": default_key}


## 面板枚举用：全部已登记动作 [{id, label, default_key, current_key}]。
static func action_list() -> Array:
	var out: Array = []
	for id in actions:
		var a: Dictionary = actions[id]
		out.append({"id": id, "label": String(a["label"]),
			"default_key": int(a["default"]),
			"current_key": key_of(id, int(a["default"]))})
	return out


## 某类模块当前生效的触发键：玩家覆盖 > 出厂默认。
static func key_of(def_id, default_key: int) -> int:
	if def_id == null:
		return default_key
	return int(overrides.get(String(def_id), default_key))


## 改键。key 传 0 = 清除覆盖（回到默认）。
static func set_key(def_id, key: int) -> void:
	var k := String(def_id)
	if key <= 0:
		overrides.erase(k)
	else:
		overrides[k] = key
	save()


## 这类模块是否被玩家改过键。
static func is_overridden(def_id) -> bool:
	return overrides.has(String(def_id))


## Godot 按键码 → 可读名（"R" / "Space" / "F3"）。0 → "未设置"。
static func key_label(key: int) -> String:
	if key <= 0:
		return "未设置"
	return OS.get_keycode_string(key as Key)


## 字符串 → 按键码（JSON 里存可读名："R"、"SPACE"）。解析失败返回 0。
static func parse_key(name: String) -> int:
	if name.is_empty():
		return 0
	return OS.find_keycode_from_string(name.to_upper())


## ---- 持久化：user:// 直写（不依赖 ContentResolver，测试/无内容根环境可用）----

static func load() -> void:
	overrides = {}
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var text := FileAccess.get_file_as_string(SAVE_PATH)
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return
	for k in parsed:
		var code: int = parse_key(String(parsed[k]))
		if code > 0:
			overrides[k] = code


static func save() -> void:
	var out := {}
	for k in overrides:
		out[k] = key_label(int(overrides[k]))
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(out, "\t"))
