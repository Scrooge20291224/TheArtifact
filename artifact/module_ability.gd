class_name ModuleAbility
extends RefCounted

## 模块能力基类。
## 每个能力对象挂在 ModuleDef 上，模块被烘焙进装配体时由 AssemblyBody 收集。
## 装配体不复制能力，只持有"能力对象 + 对应模块"的配对，
## 调用时把整车状态和该模块一起传进来，所以能力里始终能读到模块自身的位置/速度。

## 每帧调用（已按模块活跃状态过滤）。
func tick(_body, _module, _delta: float) -> void:
	pass


## 按键触发。key 是本次按下的键，能力自己决定是否响应。返回 true 表示生效。
func trigger(_body, _module, _key: int) -> bool:
	return false


## 该能力当前对整车抓地力的乘数。只有"会被玩家触发"的能力才需要实现它，
## 例如悬浮模式开启时把抓地降到 0.3。模块固有的物理属性不走这里。
func grip_multiplier(_body, _module) -> float:
	return 1.0


## 向装配体登记推进器规格。推进器本身也是一种能力，走同一条收集通道。
func collect_thrusters(_body, _module) -> Array:
	return []


## 对某个推进器输出的推力乘数。步态的"锯齿脉冲"走这里：
## 能力按自己的相位返回 0..N 的倍数，装配体直接把该规格的推力乘上它。
## spec 传进来是为了让能力能挑通道——例如只脉冲平移、不脉冲转向。
func thrust_multiplier(_body, _module, _spec) -> float:
	return 1.0


## 该能力在其模块的某个输出口上当前产出的值。
## 输出口是扇出的，同语义的多个口在装配体里按求和聚合，所以这里返回带符号的值：
## 正向口给 +1、反向口给 -1，聚合结果自然就是那根轴。
func output_value(_body, _module, _port_id: StringName) -> float:
	return 0.0
