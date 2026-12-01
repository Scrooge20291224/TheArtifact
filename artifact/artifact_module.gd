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


func _init(p_def: ModuleDef, p_uid: int) -> void:
	def = p_def
	uid = p_uid
	hp = p_def.hp
	wreck_hp = p_def.hp_wreck if p_def.hp_wreck > 0.0 else p_def.hp * 2.0


func is_active() -> bool:
	return state == Types.State.ACTIVE


func is_wreck() -> bool:
	return state == Types.State.WRECK


func has_active_core() -> bool:
	return def.is_core and is_active()


func centroid_local() -> Vector2:
	return local_xform * AssemblyBody.polygon_centroid(def.polygon)
