extends RefCounted

## 视图构建器：把引擎现场**读**成一份 ViewState。
##
## 这是全局唯一允许"为了 HUD 去摸引擎对象"的地方。想给 HUD 加一项读数，
## 先想清楚它能不能进快照：能，就加到 ViewState + 这里；不能，就别加到 HUD 上
## （否则联机时客户端没有那个对象，HUD 会崩）。
##
## 联机客户端不跑这个类：它的 ViewState 由下行快照直接填。

const ViewStateScript = preload("res://engine/view/model/view_state.gd")


## asm 可以为 null / 已失效（车被打爆后 HUD 还要继续刷结算行）。
## session 是会话级读数，与车无关：{model_name, score, kills_goal, destroyed}
## tree 是 `_signal_tree_groups()` 的结果：[{body, modules}]，面板要的整棵逻辑树端口表。
static func build(asm, session: Dictionary, tree: Array = []):
	var v = ViewStateScript.new()
	v.model_name = String(session.get("model_name", ""))
	v.score = int(session.get("score", 0))
	v.kills_goal = int(session.get("kills_goal", 0))
	v.destroyed = int(session.get("destroyed", 0))
	if asm == null or not is_instance_valid(asm):
		return v

	v.has_vehicle = true
	v.speed = asm.linear_velocity.length()
	v.drift = bool(asm.drifting)
	v.com = asm.center_of_mass
	v.mass = asm.mass
	v.inertia = asm.inertia
	v.omega = asm.angular_velocity
	v.module_count = asm.modules.size()
	v.shape_count = asm._shape_to_module.size()
	v.output_scale = asm.output_scale
	v.has_fuel = asm.has_fuel_tank()
	if v.has_fuel:
		v.fuel_ratio = asm.fuel_ratio()
		v.fuel_left = asm.fuel_left()
	for m in asm.modules:
		v.modules.append({
			"uid": int(m.uid),
			"id": String(m.def.id),
			"hp": float(m.hp),
			"max_hp": float(m.def.hp),
			"state": int(m.state),
			"active": bool(m.is_active()),
			"thrusters": not m.def.thrusters.is_empty(),
			# 耗油件（2026-12-27 用户口径）：推进器之外，干扰机这类常开件也烧油，
			# 出力控制台的分模块列表必须出现——不然「烧我的油却限不了它」。
			"burns_fuel": not m.def.thrusters.is_empty() or ModuleAbility.param_value(m.def, "jam_power") > 0.0,
			"output": float(asm.module_output.get(m.uid, 1.0)),
		})
	_build_signal_rows(v, tree)
	return v


## 整棵逻辑树的端口表：一处刚体一份 report，摊平成两串纯数据。
## 端口条目里原本挂着模块对象与 PortDef，这里全部换成 uid / 字符串——
## 面板点"改来源"时再拿 uid 回引擎找对象（写路径）。
static func _build_signal_rows(v, tree: Array) -> void:
	for t in tree:
		var body = t.get("body")
		if body == null or not is_instance_valid(body):
			continue
		var mods: Array = t.get("modules", [])
		v.signal_body_total += 1
		v.signal_module_total += mods.size()
		var rep: Dictionary = body.signal_report(mods)
		# 全部模块清单（2026-12-27）：无输入的常开件也列出来、也能关。
		# 核心不列——关核走夺根/摧毁语义，不是面板上一个开关的事。
		for m in mods:
			if m.state == Types.State.DESTROYED or m.def.is_core:
				continue
			v.signal_modules.append({
				"uid": int(m.uid),
				"module_id": String(m.def.id),
				"enabled": body.module_enabled(m),
				"has_input": m.def.input_ports.size() > 0,
			})
		for e in rep["inputs"]:
			var m = e["module"]
			v.signal_inputs.append({
				"uid": int(m.uid),
				"module_id": String(m.def.id),
				"port": String(e["port"]),
				"source": String(e["source"]),
				"state": String(e["state"]),
				"default_label": String(e["default_label"]),
				# 模块开关（§25.18）：面板上的 ⏻ 读它；关掉 = 这块模块的全部输入读 0。
				# 2026-12-19 起是派生的：游离件（链路根不是活核）一律显示为关，成车后自动变开。
				"enabled": body.module_enabled(m),
			})
		for e in rep["outputs"]:
			var m = e["module"]
			v.signal_outputs.append({
				"uid": int(m.uid),
				"module_id": String(m.def.id),
				"port": String(e["port"]),
				"shape": String(e["shape"]),
				"semantic": String(e["semantic"]),
			})
