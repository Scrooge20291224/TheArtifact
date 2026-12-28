class_name SignalView
extends RefCounted

## 信号面板视图（v0.0.5 view 层，DESIGN §19 / §25.18）。
##
## 职责边界：面板只读一份纯数据 ViewModel（uid / 字符串），写路径只报"哪个模块
## 哪个口接到了哪个源"，由这里落到引擎的 `set_signal_override` / `set_module_halted`。
## 不写战役、不写物理——与旧 6200 行 arena.gd 的区别就在这条单向依赖。
##
## 玩家出厂接线（vehicles.json 的 `wiring`）在 arena_view 生成玩家时应用，
## 面板展开后可直接看到「demo_hull·turn ← demo_hull·steer」（鼠标驾驶），
## 点这一行选「默认」即可切回键盘 A/D 转向。

const SignalPanelScript = preload("res://engine/view/signal_panel.gd")

class ViewModel extends RefCounted:
	var signal_inputs: Array = []
	var signal_outputs: Array = []
	var signal_module_total := 0
	var signal_body_total := 0
	## 全部模块清单（2026-12-27 用户口径）：无输入的常开件也列出、也能关。
	var signal_modules: Array = []

var panel = null
var view: ViewModel = ViewModel.new()
var _sim = null
var _timer := 0.0


func setup(host: Node, sim) -> void:
	_sim = sim
	panel = SignalPanelScript.new()
	host.add_child(panel)
	panel.view = view
	panel.on_signal_options = _pick_options
	panel.on_signal_apply = _apply_override
	panel.on_module_enable = _set_module_enable
	refresh()


func update(delta: float) -> void:
	_timer -= delta
	if _timer <= 0.0:
		_timer = 0.2
		refresh()


## 把引擎现场读成面板纯数据。**只读整棵逻辑树**（0.0.6 口径）：归属根是玩家
## 活核的模块才列——本车全部 + 无线配对/夺取边挂上来的远程模块；
## 场上别的车（NPC / 其他玩家）有自己的核，不属于这棵树，绝不出现。
func refresh() -> void:
	view.signal_inputs.clear()
	view.signal_outputs.clear()
	view.signal_modules.clear()
	view.signal_module_total = 0
	view.signal_body_total = 0
	if _sim == null:
		return
	var player = _sim.player_assembly
	if not is_instance_valid(player):
		return
	var my_core = player.control_core()
	if my_core == null:
		return
	for a in _sim.assemblies:
		if not is_instance_valid(a):
			continue
		var mods: Array = []
		for m in a.modules:
			if m.state == Types.State.DESTROYED:
				continue
			if a.signal_source(m) == my_core:
				mods.append(m)
		if mods.is_empty():
			continue
		view.signal_body_total += 1
		view.signal_module_total += mods.size()
		var rep: Dictionary = a.signal_report(mods)
		# 全部模块清单（2026-12-27）：无输入的常开件也列出来、也能关。
		# 核心不列——关核走夺根/摧毁语义，不是面板上一个开关的事。
		for m in mods:
			if m.def.is_core:
				continue
			view.signal_modules.append({
				"uid": int(m.uid),
				"module_id": String(m.def.id),
				"enabled": a.module_enabled(m),
				"has_input": m.def.input_ports.size() > 0,
			})
		for e in rep["inputs"]:
			var m = e["module"]
			view.signal_inputs.append({
				"uid": int(m.uid),
				"module_id": String(m.def.id),
				"port": String(e["port"]),
				"source": String(e["source"]),
				"state": String(e["state"]),
				"default_label": String(e["default_label"]),
				"enabled": a.module_enabled(m),
			})
		for e in rep["outputs"]:
			var m = e["module"]
			view.signal_outputs.append({
				"uid": int(m.uid),
				"module_id": String(m.def.id),
				"port": String(e["port"]),
				"shape": String(e["shape"]),
				"semantic": String(e["semantic"]),
			})


func _find_module(uid: int) -> Variant:
	if _sim == null:
		return null
	for a in _sim.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if is_instance_valid(m) and int(m.uid) == uid:
				return {"body": a, "module": m}
	return null


func _pick_options(uid: int, port: String) -> Array:
	var found: Variant = _find_module(uid)
	if found == null:
		return []
	var body = found["body"]
	var m = found["module"]
	var pdef: Variant = null
	for p in m.def.input_ports:
		if String(p.id) == port:
			pdef = p
			break
	if pdef == null:
		return []
	var out: Array = []
	for e in body.signal_source_options(m, pdef):
		out.append({
			"label": e["label"],
			"uid": int(e["module"].uid),
			"semantic": e["semantic"],
		})
	return out


func _apply_override(uid: int, port: String, src_uid: int, semantic: String) -> void:
	var found: Variant = _find_module(uid)
	if found == null:
		return
	var body = found["body"]
	var src: Variant = null
	if src_uid >= 0:
		var hit: Variant = _find_module(src_uid)
		if hit != null:
			src = hit["module"]
	body.set_signal_override(found["module"], StringName(port), src, StringName(semantic))
	refresh()


func _set_module_enable(uid: int, on: bool) -> void:
	if _sim == null:
		return
	for a in _sim.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if is_instance_valid(m) and int(m.uid) == uid:
				a.set_module_halted(uid, not on)
				refresh()
				return
