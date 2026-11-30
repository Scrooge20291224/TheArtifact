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
var faction := Types.Faction.NEUTRAL
var assembly = null


func _init(p_def: ModuleDef, p_uid: int) -> void:
	def = p_def
	uid = p_uid
	hp = p_def.hp


func is_active() -> bool:
	return state == Types.State.ACTIVE


func has_active_core() -> bool:
	return def.is_core and is_active()


func centroid_local() -> Vector2:
	return local_xform * AssemblyBody.polygon_centroid(def.polygon)
