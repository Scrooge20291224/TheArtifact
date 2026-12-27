extends Node2D

## 【测试工装 · 不属于引擎】自定义键位（2026-12-27 落地）。
##
## 验：
##   K1 存储层：默认透传 / 覆盖 / 清除 / is_overridden / 键名解析；
##   K2 持久化：save → load 往返（先备份玩家真文件，测完还原）；
##   K3 Boost：默认 R 生效 → 改到 B 后 R 失效 B 生效；
##   K4 Hover：默认 T → 改到 H 切换悬浮态；
##   K5 Weapon：can_aa 武器默认 X → 改到 C 切档；单模式武器 listens_key=0；
##   K6 枚举口：triggerable_abilities 列出三项且 current_key 含覆盖；
##   K7 JamToggle：默认 J 开关停摆闸（jam_load 跟着归零）；**关掉后 J 仍能重开**
##      （try_abilities 注册/触发闸 = is_online 不认 halted）；
##   K8 ShieldRail：默认 V 切 rail_target（模块状态，def 共享实例不串台）；
##   K9 动作注册表：register_action → action_list → key_of 覆盖往返。
##
## 用法：godot --headless --path . res://tools/tests/keybind_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const AssemblyScript = preload("res://engine/sim/body/assembly.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ArtifactModuleScript = preload("res://engine/sim/body/artifact_module.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const KeybindsScript = preload("res://engine/sim/input/keybinds.gd")

var _pass := 0
var _fail := 0
## 玩家真键位文件的内容备份（测试完还原）
var _backup := ""


func _ready() -> void:
	_backup_user_file()
	_t_store()
	_t_persist()
	_t_boost()
	_t_hover()
	_t_weapon()
	_t_enumerate()
	_t_jam_toggle()
	_t_shield_rail()
	_t_actions()
	_restore_user_file()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _check(cond: bool, name: String) -> void:
	if cond:
		_pass += 1
		print("  [PASS] " + name)
	else:
		_fail += 1
		print("  [FAIL] " + name)


## ---- 工装：一台单模块车 + 指定能力，能力表已登记 ----

func _car(def_id: String, ab: ModuleAbility) -> AssemblyBody:
	var d: ModuleDef = ModuleDefScript.new()
	d.id = StringName(def_id)
	d.polygon = PackedVector2Array([Vector2(-26, -17), Vector2(26, -17),
		Vector2(26, 17), Vector2(-26, 17)])
	d.is_core = true
	d.abilities = [ab]
	var a: AssemblyBody = AssemblyScript.new()
	var m: ArtifactModule = ArtifactModuleScript.new(d, 1)
	m.assembly = a
	a.modules.append(m)
	a._rebuild_abilities(Vector2.ZERO)
	return a


# ---------------------------------------------------------------- K1 存储层

func _t_store() -> void:
	KeybindsScript.overrides.clear()
	_check(KeybindsScript.key_of("test:x", KEY_R) == KEY_R, "没覆盖 → 透传默认键")
	_check(KeybindsScript.key_of(null, KEY_T) == KEY_T, "def_id 为空 → 透传默认键")
	KeybindsScript.set_key("test:x", KEY_B)
	_check(KeybindsScript.key_of("test:x", KEY_R) == KEY_B, "覆盖后返回改的键")
	_check(KeybindsScript.is_overridden("test:x"), "is_overridden 记住覆盖")
	_check(KeybindsScript.key_of("test:other", KEY_R) == KEY_R, "别的模块不受影响")
	KeybindsScript.set_key("test:x", 0)
	_check(KeybindsScript.key_of("test:x", KEY_R) == KEY_R, "clear → 回默认键")
	_check(not KeybindsScript.is_overridden("test:x"), "clear 后 is_overridden 为假")
	_check(KeybindsScript.parse_key("R") == KEY_R, "键名解析 R")
	_check(KeybindsScript.parse_key("space") == KEY_SPACE, "键名解析 SPACE（大小写不敏感）")
	_check(KeybindsScript.parse_key("不存在") == 0, "非法键名 → 0")
	_check(KeybindsScript.key_label(KEY_B) == "B", "键码 → 可读名")


# ---------------------------------------------------------------- K2 持久化

func _t_persist() -> void:
	KeybindsScript.overrides.clear()
	KeybindsScript.set_key("test:save", KEY_C)
	KeybindsScript.set_key("test:save2", KEY_V)
	# 直接复写文件（set_key 已 save 过），再从盘上读回来
	KeybindsScript.overrides.clear()
	KeybindsScript.load()
	_check(KeybindsScript.key_of("test:save", KEY_R) == KEY_C, "save → load 往返：C 保留")
	_check(KeybindsScript.key_of("test:save2", KEY_R) == KEY_V, "save → load 往返：V 保留")
	KeybindsScript.overrides.clear()


# ---------------------------------------------------------------- K3~K6 能力

func _t_boost() -> void:
	# 冷却语义用默认实例；改键判定用零冷却实例（互不干扰）
	var cd := _car("test:boost_cd", AbilitiesScript.Boost.new())
	_check(cd.try_abilities(KEY_R) == 1, "Boost 默认键 R 生效")
	_check(cd.try_abilities(KEY_R) == 0, "冷却中不重复生效")
	var a := _car("test:boost", AbilitiesScript.Boost.new())
	a.abilities[0]["ability"].cooldown = 0.0
	KeybindsScript.set_key("test:boost", KEY_B)
	_check(a.try_abilities(KEY_B) == 1, "改到 B 后 B 生效")
	_check(a.try_abilities(KEY_R) == 0, "改键后旧键 R 失效")
	KeybindsScript.set_key("test:boost", 0)


func _t_hover() -> void:
	var a := _car("test:hover", AbilitiesScript.Hover.new())
	_check(a.try_abilities(KEY_T) == 1, "Hover 默认键 T 切换悬浮")
	_check(bool(a.modules[0].get_state(&"hover", false)), "悬浮态已开")
	KeybindsScript.set_key("test:hover", KEY_H)
	_check(a.try_abilities(KEY_H) == 1, "改到 H 后 H 切换")
	_check(not bool(a.modules[0].get_state(&"hover", false)), "悬浮态已关")
	_check(a.try_abilities(KEY_T) == 0, "改键后旧键 T 失效")
	KeybindsScript.set_key("test:hover", 0)


func _t_weapon() -> void:
	var aa := AbilitiesScript.Weapon.new()
	aa.can_aa = true
	var a := _car("test:gun", aa)
	_check(aa.listens_key(a.modules[0]) == KEY_X, "can_aa 武器出厂键 X")
	_check(a.try_abilities(KEY_X) == 1, "武器默认键 X 切档")
	KeybindsScript.set_key("test:gun", KEY_C)
	_check(a.try_abilities(KEY_C) == 1, "改到 C 后 C 切档")
	_check(a.try_abilities(KEY_X) == 0, "改键后旧键 X 失效")
	KeybindsScript.set_key("test:gun", 0)

	var plain := AbilitiesScript.Weapon.new()
	plain.can_aa = false
	_check(plain.listens_key(null) == 0, "单模式武器不监听键盘")


func _t_enumerate() -> void:
	KeybindsScript.overrides.clear()
	var a: AssemblyBody = AssemblyScript.new()
	a.modules = []
	var boost_d: ModuleDef = ModuleDefScript.new()
	boost_d.id = &"test:e_boost"
	boost_d.is_core = true
	boost_d.abilities = [AbilitiesScript.Boost.new()]
	var hover_d: ModuleDef = ModuleDefScript.new()
	hover_d.id = &"test:e_hover"
	hover_d.is_core = true
	hover_d.abilities = [AbilitiesScript.Hover.new()]
	for d in [boost_d, hover_d]:
		var m: ArtifactModule = ArtifactModuleScript.new(d, a.modules.size() + 1)
		m.assembly = a
		a.modules.append(m)
	a._rebuild_abilities(Vector2.ZERO)
	var items: Array = a.triggerable_abilities()
	_check(items.size() == 2, "枚举口列出两个监听键盘的能力")
	KeybindsScript.set_key("test:e_hover", KEY_H)
	var items2: Array = a.triggerable_abilities()
	var currents := {}
	for e in items2:
		currents[String(e["module"].def.id)] = int(e["current_key"])
	_check(int(currents.get("test:e_hover", -1)) == KEY_H,
		"枚举的 current_key 已含玩家覆盖（H）")
	_check(int(currents.get("test:e_boost", -1)) == KEY_R,
		"未覆盖的枚举出厂键（R）")
	KeybindsScript.overrides.clear()


# ---------------------------------------------------------------- K7~K9 解耦补测

func _t_jam_toggle() -> void:
	KeybindsScript.overrides.clear()
	# 干扰机宿主：核心（is_core，保证 owns_module）+ jammer（jam_power > 0, JamToggle）
	var core_d: ModuleDef = ModuleDefScript.new()
	core_d.id = &"test:jam_core"
	core_d.is_core = true
	core_d.polygon = PackedVector2Array([Vector2(-26, -17), Vector2(26, -17),
		Vector2(26, 17), Vector2(-26, 17)])
	var jam_d: ModuleDef = ModuleDefScript.new()
	jam_d.id = &"test:jammer"
	jam_d.jam_power = 0.5
	jam_d.abilities = [AbilitiesScript.JamToggle.new()]
	var a: AssemblyBody = AssemblyScript.new()
	var cm: ArtifactModule = ArtifactModuleScript.new(core_d, 1)
	cm.assembly = a
	a.modules.append(cm)
	var jm: ArtifactModule = ArtifactModuleScript.new(jam_d, 2)
	jm.assembly = a
	a.modules.append(jm)
	a._rebuild_abilities(Vector2.ZERO)
	_check(not a.module_halted(int(jm.uid)), "初始：干扰机在摆")
	_check(a.jam_load() > 0.0, "干扰机开着 → jam_load > 0")
	_check(a.try_abilities(KEY_J) == 1, "J 关掉干扰机")
	_check(a.module_halted(int(jm.uid)), "停摆闸已落（halted）")
	_check(not jm.is_active(), "关掉后 is_active 假（不出力）")
	_check(a.jam_load() == 0.0, "关掉 → jam_load 归零（不烧油不干扰）")
	# 关键回归：关掉后 J 仍能重开（触发闸 = is_online 不认 halted）
	_check(a.try_abilities(KEY_J) == 1, "关掉后 J 重开（闸不认 halted）")
	_check(not a.module_halted(int(jm.uid)), "重开后停摆闸已撤")
	_check(a.jam_load() > 0.0, "重开 → jam_load 回来了")
	# 改键
	KeybindsScript.set_key("test:jammer", KEY_N)
	_check(a.try_abilities(KEY_N) == 1, "改到 N 后 N 开关")
	KeybindsScript.set_key("test:jammer", 0)


func _t_shield_rail() -> void:
	KeybindsScript.overrides.clear()
	var rail := AbilitiesScript.ShieldRail.new()
	var a := _car("test:shield", rail)
	var m: ArtifactModule = a.modules[0]
	_check(rail.listens_key(m) == KEY_V, "ShieldRail 出厂键 V")
	_check(float(m.get_state(&"rail_target", 0.0)) == 0.0, "初始开态（target=0）")
	_check(a.try_abilities(KEY_V) == 1, "V 合盾")
	_check(float(m.get_state(&"rail_target", 0.0)) == 1.0, "target 翻到 1（闭态）")
	_check(a.try_abilities(KEY_V) == 1, "V 再按开盾")
	_check(float(m.get_state(&"rail_target", 0.0)) == 0.0, "target 回 0")
	KeybindsScript.set_key("test:shield", KEY_R)
	_check(a.try_abilities(KEY_R) == 1, "改到 R 后 R 合盾")
	KeybindsScript.set_key("test:shield", 0)


func _t_actions() -> void:
	KeybindsScript.overrides.clear()
	KeybindsScript.actions.clear()
	KeybindsScript.register_action("game:test_a", "测试动作", KEY_U)
	var list: Array = KeybindsScript.action_list()
	_check(list.size() == 1, "注册后 action_list 列出一条")
	_check(String(list[0]["id"]) == "game:test_a"
		and String(list[0]["label"]) == "测试动作"
		and int(list[0]["default_key"]) == KEY_U, "条目字段齐全")
	_check(int(list[0]["current_key"]) == KEY_U, "未覆盖 → current_key = 默认键")
	KeybindsScript.set_key("game:test_a", KEY_P)
	var list2: Array = KeybindsScript.action_list()
	_check(int(list2[0]["current_key"]) == KEY_P, "覆盖后 current_key 跟着改")
	_check(KeybindsScript.key_of("game:test_a", KEY_U) == KEY_P,
		"派发口径 key_of(动作id, 默认) 同一张覆盖表")
	KeybindsScript.set_key("game:test_a", 0)
	KeybindsScript.actions.clear()


# ---- 玩家真键位文件保护：测试期间备份/还原 ----

func _backup_user_file() -> void:
	if FileAccess.file_exists(KeybindsScript.SAVE_PATH):
		_backup = FileAccess.get_file_as_string(KeybindsScript.SAVE_PATH)


func _restore_user_file() -> void:
	KeybindsScript.overrides.clear()
	if _backup != "":
		var f := FileAccess.open(KeybindsScript.SAVE_PATH, FileAccess.WRITE)
		f.store_string(_backup)
		f.flush()
		KeybindsScript.load()
	elif FileAccess.file_exists(KeybindsScript.SAVE_PATH):
		DirAccess.remove_absolute(KeybindsScript.SAVE_PATH)
