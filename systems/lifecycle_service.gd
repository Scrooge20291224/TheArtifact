class_name LifecycleService
extends RefCounted

## 生命周期：模块三态（ACTIVE / WRECK / DESTROYED），两段血量。
## 关键规则：
## - 只有血量能杀死模块，拓扑变化（对接/解除/脱离核心）永远不析构任何模块。
## - 功能血量归零 → WRECK：机制全关，但仍是实体、仍保持连接，可修复。
## - 残骸耐久归零 → DESTROYED：模块消失，这时才断开连接边。
## - 核心决定控制权：分量里没有活跃核心 → 整块解体成散件，而不是蒸发。

var bus = null
## 解体需要新建刚体，由 BakeService 提供（生命周期只管判定，不管建节点）。
## 用弱引用避免与 BakeService 互相持有形成引用环，否则两者都永远不会被释放。
var bake_ref = null


func _bake():
	return bake_ref.get_ref() if bake_ref != null else null


func damage(assembly, module, amount: float) -> void:
	if not is_instance_valid(assembly) or module == null:
		return
	if module.state == Types.State.DESTROYED or amount <= 0.0:
		return
	if module.state == Types.State.WRECK:
		# 第二段血量：残骸被打到耐久归零才真正消失
		module.wreck_hp -= amount
		if module.wreck_hp <= 0.0:
			module.wreck_hp = 0.0
			_destroy_module(assembly, module)
		return
	module.hp -= amount
	if module.hp <= 0.0:
		module.hp = 0.0
		_wreck(assembly, module)


## 功能血量归零：变成残骸。连接不断，只有核心归属会变。
func _wreck(assembly, module) -> void:
	if module.state != Types.State.ACTIVE:
		return
	module.state = Types.State.WRECK
	if bus != null:
		bus.module_disabled.emit(module)
	if is_instance_valid(assembly):
		assembly.refresh_after_damage()
	_after_state_change(assembly)


## 状态或拓扑变化后统一判定控制权：没有活跃核心就解体，绝不析构。
func _after_state_change(assembly) -> void:
	if not is_instance_valid(assembly):
		return
	if _has_active_core(assembly):
		return
	var b = _bake()
	if b != null:
		b.disassemble(assembly)


func _destroy_module(assembly, module) -> void:
	module.state = Types.State.DESTROYED
	if bus != null:
		bus.module_destroyed.emit(module)
	if not is_instance_valid(assembly) or not assembly.modules.has(module):
		return
	# 断边 + 按连接图重算分量：可能整块不变，也可能裂成几块
	var b = _bake()
	if b != null:
		b.handle_module_destroyed(assembly, module)
	else:
		assembly.remove_module(module)
	_after_state_change(assembly)


func _has_active_core(assembly) -> bool:
	for m in assembly.modules:
		if m.has_active_core():
			return true
	return false


## 整块直接消失：只给抛射体（寿命/低速自毁）这类"没有后续状态"的东西用。
## 常规战斗走 damage() 的两段血量，不会调用这里。
func destroy(assembly) -> void:
	if not is_instance_valid(assembly):
		return
	for m in assembly.modules:
		m.state = Types.State.DESTROYED
	assembly.modules.clear()
	if bus != null:
		bus.assembly_destroyed.emit(assembly)
	assembly.queue_free()


## 修复：只针对残骸；补满功能血量即回到 ACTIVE。DESTROYED 不可恢复。
func repair(assembly, module) -> bool:
	if not is_instance_valid(assembly) or module == null:
		return false
	if module.state != Types.State.WRECK:
		return false
	module.state = Types.State.ACTIVE
	module.hp = module.def.hp
	module.wreck_hp = module.def.hp_wreck if module.def.hp_wreck > 0.0 else module.def.hp * 2.0
	assembly.refresh_after_damage()
	return true
