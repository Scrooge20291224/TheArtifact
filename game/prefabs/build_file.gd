extends RefCounted

## 装配台产物（build 文件）：`data/builds/<名字>.json`（DESIGN §23.9）。
##
## 一份 build = 玩家的车：`modules` 里每一条是「模块 id + 落在哪 + 朝哪 + 是不是镜像件 +
## 接在谁的哪个端口上」。它与 `vehicles.json` 的 prefab 同源同格式，差别只有两处：
##   * 有 `mirror`（镜像件是运行时派生，只记轴：false / "y" 左右 / "x" 上下，见 §23.8）；
##   * 有 `mate`（端口配对表，`to` 是 **modules 数组下标**，同 id 的模块会重复出现）。
##
## 为什么位置照样写 `pos/rot`，而不是只写 mate 表：
##   `pos/rot` 是装配台已经解好的**最终位姿**，进场直接摆；`mate` 是同一件事的另一种说法，
##   用来做 1:1 校验（一个端口不能接两次）。两个都写，读的时候就不必为了省几个字节
##   去反解乘法，坏掉时也报得出是哪一条不对。
##
## 三条纪律：
##   * **读走 ContentResolver**：`data/builds/...` 是内容文件，可能来自 exe 同级目录、
##     `user://content` 或 pck，直接 `FileAccess` 会只认一个根；
##   * **写走 ContentCache**：先 `.part` 再改名，内容目录是读根，半截 JSON 会被当成坏内容；
##   * **失败就是失败**：`check()` 返回非空 = 这份配置不可用。入场界面据此**拦在门外**
##     （不进场、只报原因），绝不"带着半台车进战场"。

const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentCache = preload("res://engine/net/content/content_cache.gd")

## 相对内容根的目录。与 `data/modules.json` 同级，所以它天然走内容同步通道。
const DIR := "data/builds"
## 测试蓝图目录（2026-12-30 分家）：读路径回退用，写永远落主目录。
const TEST_DIR := "data/test/builds"
## 装配台默认存成这个名字：进场时读的就是它，玩家不用每次手输。
const DEFAULT_NAME := "player"
const SCHEMA := 1
## 玩家车的视野半径（黑幕）。写在 build 里当数据，缺席时用这个兜底。
const DEFAULT_VISION := 1500.0

## 这一局用哪份配置：入口界面进场前设，`game.gd` 进场时读。
## 静态变量跨场景保留——进场这一跳会把 lobby 整棵树换掉。
static var selected := DEFAULT_NAME


## 名字 → 相对内容根的路径。名字里的路径分隔符与空白一律去掉：
## 这是玩家自己敲的字符串，不能让它把文件写到 `data/builds/` 外面去。
static func rel_path(name: String) -> String:
	return DIR.path_join("%s.json" % _sanitize(name))


## 读路径：主目录没有再回退 `data/test/builds/`（测试蓝图，2026-12-30 分家）。
## 写路径仍走 rel_path——玩家自己的 build 永远落主目录。
static func read_rel_path(name: String) -> String:
	var rel := rel_path(name)
	if ContentResolver.exists(rel):
		return rel
	return TEST_DIR.path_join("%s.json" % _sanitize(name))


static func _sanitize(name: String) -> String:
	var n := name.strip_edges()
	for bad in ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", ".."]:
		n = n.replace(bad, "_")
	if n.is_empty():
		n = DEFAULT_NAME
	return n


## 名字 → 真实可写的绝对路径 / `user://` 路径（与内容落盘目录同一棵树）。
static func abs_path(name: String) -> String:
	return ContentCache.root().path_join(rel_path(name))


## 这个名字现在有没有配过车。"" 与不存在的名字都返回 false。
static func exists(name: String) -> bool:
	if name.strip_edges().is_empty():
		return false
	return ContentResolver.exists(read_rel_path(name))


## 这份配置能不能用："" = 能用（或者根本没配过车，走出厂车），否则是**给人看的中文原因**。
## 入场界面只需要这一句：非空就不进场景。
static func check(name: String) -> String:
	if name.strip_edges().is_empty():
		return ""
	var rel := read_rel_path(name)
	if not ContentResolver.exists(rel):
		return ""
	var text := ContentResolver.read_text(rel)
	if text.strip_edges().is_empty():
		return "%s 读不出来或内容为空" % rel
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return "%s 不是合法的 JSON 对象" % rel
	return validate(parsed)


## 一条模块记录里的镜像轴：`"mirror"` 可以是 `false` / `true`（老数据，= 左右翻）/ `"y"` / `"x"`。
## 写成字符串是为了让"挂到车底"这件事有地方放（§23.8 两个轴的分工）。
static func _mirror_of(m: Dictionary) -> StringName:
	return ModuleDefsScript.mirror_axis_of(m.get("mirror", false))


## 纯校验（不碰文件）：装配台导出前自检、单测都直接喂字典。
static func validate(data: Dictionary) -> String:
	var mods = data.get("modules", [])
	if not (mods is Array) or mods.is_empty():
		return "modules 必须是非空数组"
	var hulls := 0
	## "下标:端口id" → 已被谁占用。端口 1:1 是连接的唯一判据（§23.2）。
	var used: Dictionary = {}
	for i in mods.size():
		var m = mods[i]
		if not (m is Dictionary):
			return "modules 第 %d 条不是对象" % i
		var mid := StringName(String(m.get("module", "")))
		if not ModuleDefsScript.has(mid):
			return "modules 第 %d 条引用了未登记的模块 %s" % [i, String(mid)]
		var role := String(m.get("role", ""))
		if role == "hull":
			hulls += 1
		elif not role.is_empty() and role != "turret":
			return "modules 第 %d 条 role=%s 只支持 hull / turret" % [i, role]
		var pos = m.get("pos", null)
		if not (pos is Array) or pos.size() < 2:
			return "modules 第 %d 条缺 pos（[x, y]）" % i
		if not (m.get("rot", 0.0) is float or m.get("rot", 0.0) is int):
			return "modules 第 %d 条的 rot 不是数字" % i
		var d = ModuleDefsScript.get_module(mid, m.get("overrides", {}), -1, _mirror_of(m))
		if d == null:
			return "modules 第 %d 条的模块 %s 造不出来" % [i, String(mid)]
		var mate = m.get("mate", null)
		if not (mate is Dictionary):
			continue  # 允许没接（装配台里"就地摆着不动"的件也存得下）
		var to := int(mate.get("to", -1))
		if to < 0:
			continue  # 没接（装配台里就地摆着的件也存得下）
		if to >= mods.size() or to == i:
			return "modules 第 %d 条的 mate.to=%d 越界（共 %d 条）" % [i, to, mods.size()]
		var mine := StringName(String(mate.get("self", "")))
		var other := StringName(String(mate.get("other", "")))
		if d.port(mine) == null:
			return "modules 第 %d 条的 mate.self=%s 不是它的端口" % [i, String(mine)]
		var peer = mods[to]
		if not (peer is Dictionary):
			return "modules 第 %d 条接到的第 %d 条不是对象" % [i, to]
		var pd = ModuleDefsScript.get_module(
			StringName(String(peer.get("module", ""))), {}, -1, _mirror_of(peer))
		if pd == null or pd.port(other) == null:
			return "modules 第 %d 条的 mate.other=%s 不是第 %d 条的端口" % [i, String(other), to]
		for key in ["%d:%s" % [i, String(mine)], "%d:%s" % [to, String(other)]]:
			if used.has(key):
				return "端口 %s 被接了两次（端口 1:1）" % key
			used[key] = true
	if hulls != 1:
		return "必须正好有一个 role=hull 的模块（现在是 %d 个）" % hulls
	return ""


## 读一份配置 → 与 `VehiclePrefabs.get_prefab()` 同形（游戏那一侧只认这个形状）：
##   specs / hull_index / turret_index / vision / wiring
## 没配过车（文件不存在）返回 {}：调用方据此回落到出厂模板。
## 配置存在但不合法也返回 {}，并且**必须**先过 `check()` —— 入场界面就是这么分工的。
static func load_build(name: String, faction: int = Types.Faction.PLAYER) -> Dictionary:
	if not exists(name):
		return {}
	var err := check(name)
	if not err.is_empty():
		push_error("[build] %s 不可用：%s" % [read_rel_path(name), err])
		return {}
	var parsed = JSON.parse_string(ContentResolver.read_text(read_rel_path(name)))
	return from_parsed(parsed, faction)


## 字典直载（2026-12-28 联机进件用）：与 load_build 同一套排序 / 装配 / 车体提位
## 逻辑，只是数据来源不是本机文件，而是**客户端上传的那份 JSON**。
## 解析失败 / 没有车体照样返回 {}（调用方据此拒绝这个请求）。
static func from_parsed(parsed, faction: int = Types.Faction.PLAYER,
		origin := "（上传数据）") -> Dictionary:
	if not (parsed is Dictionary):
		return {}
	var mods: Array = parsed.get("modules", [])
	# 车体排第一位：控制器、输入组、镜头都挂在 `modules[0]` 上，prefab 那条路也是这么排的，
	# 两条路共用下游代码，不能在两处用两种下标约定。
	var order: Array = []
	var hull_index := -1
	for i in mods.size():
		if String((mods[i] as Dictionary).get("role", "")) == "hull":
			hull_index = i
			order.append(i)
	for i in mods.size():
		if i != hull_index:
			order.append(i)
	# `mate.to` 写的是 JSON 数组里的下标；车体被提到第一位之后下标全变了，
	# 这里换一张表再往下传（不然端口对端口的 links 会接到错的块上）。
	var new_of: Dictionary = {}
	for k in order.size():
		new_of[order[k]] = k
	var specs: Array = []
	var turret_index := -1
	var out_hull := -1
	for i in order:
		var m: Dictionary = mods[i]
		var role := String(m.get("role", ""))
		var def: ModuleDef = ModuleDefsScript.get_module(
			StringName(String(m.get("module", ""))), m.get("overrides", {}), faction, _mirror_of(m))
		if def == null:
			push_error("[build] %s 的模块造不出来，整台车跳过" % origin)
			return {}
		var pos := Vector2(float(m["pos"][0]), float(m["pos"][1]))
		var rot := deg_to_rad(float(m.get("rot", 0.0)))
		if role == "hull":
			out_hull = specs.size()
		elif role == "turret":
			turret_index = specs.size()
		var mate = m.get("mate", null)
		var mate_out = null
		if mate is Dictionary and int((mate as Dictionary).get("to", -1)) >= 0:
			mate_out = {
				"to": int(new_of.get(int((mate as Dictionary)["to"]), -1)),
				"self": (mate as Dictionary).get("self", ""),
				"other": (mate as Dictionary).get("other", ""),
			}
		specs.append({"def": def, "xform": Transform2D(rot, pos), "faction": faction,
			"mate": mate_out})
	if out_hull < 0:
		push_error("[build] %s 没有车体（role=hull），整台车跳过" % origin)
		return {}
	var hull_def: ModuleDef = specs[out_hull]["def"]
	return {
		"specs": specs,
		"hull_index": out_hull,
		"turret_index": turret_index,
		"ai": {},
		"vision": float(parsed.get("vision", DEFAULT_VISION)),
		"wiring": _default_wiring(hull_def),
	}


## 出厂接线：车体带"鼠标瞄准"能力（demo_hull 那种）就自动接管转向，
## 与第七码头的出厂车手感一致；换成没有 steer 输出的底盘（履带/轮式），
## 就什么也不接，回到键盘 A/D。
static func _default_wiring(hull_def: ModuleDef) -> Array:
	var mouse := false
	for ab in hull_def.abilities:
		if ab is Abilities.MouseAim:
			mouse = true
	if not mouse:
		return []
	var has_steer_out := false
	for p in hull_def.output_ports:
		if p.semantic == &"steer":
			has_steer_out = true
	if not has_steer_out:
		return []
	# 输入口按语义查：装配台上的模块只要"收 steer"，就能被自己的 steer 输出喂
	var has_turn_in := false
	for p in hull_def.input_ports:
		if p.semantic == &"steer":
			has_turn_in = true
	if not has_turn_in:
		return []
	return [{"module": "hull", "input": "turn", "source": "hull", "output": "steer"}]


## 写盘：`<内容根>/data/builds/<名字>.json`。"" = 成功，否则是给人看的原因。
## 先写 `.part` 再改名——`data/builds/` 会被内容同步当成正式内容发出去。
static func save(name: String, data: Dictionary) -> String:
	var abs := abs_path(name)
	DirAccess.make_dir_recursive_absolute(abs.get_base_dir())
	var part := ContentCache.part_of(abs)
	var f := FileAccess.open(part, FileAccess.WRITE)
	if f == null:
		return "写不进去 %s（%s）" % [part, error_string(FileAccess.get_open_error())]
	f.store_string(JSON.stringify(data, "\t"))
	f.close()
	if not ContentCache.commit(part, abs):
		return "改名失败：%s → %s" % [part, abs]
	return ""


## 删掉一份载具配置（入口界面那个「删除」按钮用）。"" = 删掉了，否则是给人看的原因。
## 只删**可写内容目录**里那份：装配台导出就落在那里，玩家的车都在那儿。
## 要是这份车只存在于只读内容里（pck），不动它——报出来比"点了没反应"强。
static func discard(name: String) -> String:
	var abs := abs_path(name)
	if not FileAccess.file_exists(abs):
		return "没有 %s（可能本来就不在可写内容目录里）" % rel_path(name)
	if DirAccess.remove_absolute(abs) != OK:
		return "删不掉 %s（文件可能被占用）" % abs
	return ""
