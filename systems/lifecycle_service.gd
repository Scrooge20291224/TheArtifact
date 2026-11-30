class_name LifecycleService
extends RefCounted

## 生存判据：分量内至少一个活跃核心即存活。
## 只在两个事件点执行检查：拓扑变化、模块被打成 disabled。
## disabled 模块仍然导通连通性，所以打瘫中间一块不会把船切断。

var bus = null


func damage(assembly, module, amount: float) -> void:
	if not is_instance_valid(assembly) or module == null:
		return
	if module.state != Types.State.ACTIVE:
		return
	module.hp -= amount
	if module.hp <= 0.0:
		module.hp = 0.0
		_disable(assembly, module)


func _disable(assembly, module) -> void:
	module.state = Types.State.DISABLED
	if bus != null:
		bus.module_disabled.emit(module)
	# 最后一个活跃核心被打瘫 → 整块析构
	if module.def.is_core and not _has_other_active_core(assembly, module):
		destroy(assembly)
		return
	# 分量内已无活跃核心 → 全部析构
	if not _has_any_active_core(assembly):
		destroy(assembly)
		return
	# 否则死重，重算质量/抓地/推进器
	assembly.refresh_after_damage()


func _has_other_active_core(assembly, module) -> bool:
	for m in assembly.modules:
		if m != module and m.has_active_core():
			return true
	return false


func _has_any_active_core(assembly) -> bool:
	for m in assembly.modules:
		if m.has_active_core():
			return true
	return false


func destroy(assembly) -> void:
	if not is_instance_valid(assembly):
		return
	for m in assembly.modules:
		m.state = Types.State.DESTROYED
	if bus != null:
		bus.assembly_destroyed.emit(assembly)
	assembly.queue_free()
