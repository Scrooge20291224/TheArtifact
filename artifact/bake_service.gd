class_name BakeService
extends RefCounted

## 烘焙服务。输入是"一个连通分量"的模块清单，产出一个 AssemblyBody。
## 现阶段 demo 里所有分量都是单模块，连通性/对接尚未接入；
## 接入对接时在这里加"先加边 → 重算连通分量 → 每分量整体重烘"。

var host: Node
var bus = null
var nature = null
var lifecycle = null

var _next_uid := 1


func _init(p_host: Node) -> void:
	host = p_host


func make_module(def: ModuleDef, faction := Types.Faction.NEUTRAL) -> ArtifactModule:
	var m := ArtifactModule.new(def, _next_uid)
	_next_uid += 1
	m.faction = faction
	return m


## specs: [{ "def": ModuleDef, "xform": Transform2D, "faction": int }]
func spawn_component(specs: Array) -> AssemblyBody:
	var body := AssemblyBody.new()
	body.nature = nature
	body.bus = bus
	body.lifecycle = lifecycle
	var mods: Array = []
	for spec in specs:
		var def: ModuleDef = spec["def"]
		var m := make_module(def, spec.get("faction", Types.Faction.NEUTRAL))
		m.local_xform = spec.get("xform", Transform2D.IDENTITY)
		mods.append(m)
	# 建造约束：单模块必须关于前向轴对称，发力点强制在质心
	if mods.size() == 1:
		var err: String = mods[0].def.layout_error()
		if err != "":
			push_error("单模块布局不合法 [%s]：%s" % [mods[0].def.id, err])
	host.add_child(body)
	body.bake(mods)
	for m in mods:
		if bus != null:
			bus.module_spawned.emit(m)
	return body
