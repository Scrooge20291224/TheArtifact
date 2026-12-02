class_name ArtifactModule
extends RefCounted

## 模块实例（运行时）。模块不是节点：它没有本体变换，
## local_xform 是"相对所属装配体原点"的位置，真正移动的是 AssemblyBody。
## 打散/重组只改 local_xform 与归属，模块对象本身存活。

var uid := 0
var def: ModuleDef
var local_xform := Transform2D.IDENTITY
var state := Types.State.ACTIVE
var hp := 0.0
## 残骸耐久（第二段血量），功能血量归零后才开始扣
var wreck_hp := 0.0
var faction := Types.Faction.NEUTRAL
var assembly = null
## 连接图（邻接表）。对接时建立，只有模块被彻底打没才断开；
## 它是"割点"玩法的依据：打掉枢纽模块，分量会沿连接图分裂成几块。
var links: Array = []
## 模块实例的私有状态（冷却、开关、锁定目标等）。
## 能力对象挂在 ModuleDef 上、def 可以复用，所以任何"跟着这个模块走"的量
## 都必须存在这里，不能存在能力对象里，否则两个模块实例会串成一份。
var state_data: Dictionary = {}
## 端口的运行时语义/形态。generic 口在绑定源之前是未定型，绑定后继承源的语义与形态，
## 断链/换源时再退回 generic。这是**运行时状态**，绝不写回 ModuleDef——
## 定义可以被多个模块实例共享，写回去会串成一份。
var live_ports: Dictionary = {}


func _init(p_def: ModuleDef, p_uid: int) -> void:
	def = p_def
	uid = p_uid
	hp = p_def.hp
	wreck_hp = p_def.hp_wreck if p_def.hp_wreck > 0.0 else p_def.hp * 2.0


## 读私有状态，没有就用给定的默认值。
func get_state(key: StringName, fallback = null):
	return state_data.get(key, fallback)


func set_state(key: StringName, value) -> void:
	state_data[key] = value


func is_active() -> bool:
	return state == Types.State.ACTIVE


func is_wreck() -> bool:
	return state == Types.State.WRECK


func has_active_core() -> bool:
	return def.is_core and is_active()


func centroid_local() -> Vector2:
	return local_xform * AssemblyBody.polygon_centroid(def.polygon)


## 端口的运行时语义（没有运行时覆盖时回落到定义里的那个）。
func live_semantic(port_id: StringName, fallback: StringName) -> StringName:
	var e = live_ports.get(port_id)
	return e["semantic"] if e != null else fallback


## 端口的运行时形态（level / point / pulse）。
func live_shape(port_id: StringName, fallback: StringName) -> StringName:
	var e = live_ports.get(port_id)
	return e["shape"] if e != null else fallback


func set_live_port(port_id: StringName, semantic: StringName, shape: StringName) -> void:
	live_ports[port_id] = {"semantic": semantic, "shape": shape}


func clear_live_port(port_id: StringName) -> void:
	live_ports.erase(port_id)
