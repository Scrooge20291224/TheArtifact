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
