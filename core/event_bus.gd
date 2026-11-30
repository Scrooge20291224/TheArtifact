class_name EventBus
extends RefCounted

## 广播总线。系统之间不互相持有引用，只通过这里交换事件。

signal module_spawned(module)
signal module_disabled(module)
signal assembly_destroyed(assembly)
signal assembly_baked(assembly)
