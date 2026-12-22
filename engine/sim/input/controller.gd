class_name Controller
extends RefCounted

## 控制器：只读玩家槽位，不引用核心。一个控制器可驱动多个装配体（混控时
## 参考朝向取控制器所在模块，见 AssemblyBody.get_reference_module）。

var slot := -1
var players: Players
var source: InputSource
var assemblies: Array = []


func tick(delta: float) -> void:
	if players == null or slot < 0 or source == null:
		return
	players.set_frame(slot, source.poll(delta))
	var f := players.frame(slot)
	for a in assemblies:
		if is_instance_valid(a):
			a.input_frame = f
			# 核心与槽位的绑定在这里补：任何被控制器驱动的装配体，它的核心都属于这个槽位。
			# 一块模块的默认输入沿逻辑树找到自己的写入者核心，再取这颗核心的槽位帧。
			# 控制器没登记 `controller_module` 的车（很多 AI 车只摆了核心）也要绑上，
			# 否则它们的默认输入会被判成"没有槽位"而整台不动。
			var core = a.controller_module if a.controller_module != null else a.control_core()
			players.bind_core(core, slot)
