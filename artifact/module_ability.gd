class_name ModuleAbility
extends RefCounted

## 模块能力基类。
## 每个能力对象挂在 ModuleDef 上，模块被烘焙进装配体时由 AssemblyBody 收集。
## 装配体不复制能力，只持有"能力对象 + 对应模块"的配对，
## 调用时把整车状态和该模块一起传进来，所以能力里始终能读到模块自身的位置/速度。

## 是否"自带动力源"：不看整车输入，按自己的节律动作。
## 强制对接焊上来的模块归它的核心管，一律不登记吃本车输入的推进器与武器；
## 只有这一类会放行——它还在按自己核心的意志挣扎，正是"没被制服"的样子。
var self_driven := false

## 每帧调用（已按模块活跃状态过滤）。
func tick(_body, _module, _delta: float) -> void:
	pass


## 按键触发。key 是本次按下的键，能力自己决定是否响应。返回 true 表示生效。
func trigger(_body, _module, _key: int) -> bool:
	return false


## 按模块当前出力系数拉长一个基础冷却：出力越低 → 冷却越长（= 射速下降）。
## 性能随损的武器统一走这一条，免得每把武器各写一遍除法与钳位。
## 系数下限 0.05：曲线把出力压到 0 时冷却变成 20 倍，而不是除零。
func scaled_cooldown(module, base: float) -> float:
	return base / maxf(module.output_scale(), 0.05)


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


## 该能力在其模块的某个输出口上当前产出的**点**（point 形态的信号，如瞄准点、锁定目标）。
## 点信号单源、不求和：多个源同时接管没有物理意义。
## 返回 Vector2.INF 表示"这个口现在没有有效输出"，装配体会继续往下找。
func output_point(_body, _module, _port_id: StringName) -> Vector2:
	return Vector2.INF


## 世界点击被派发到能力上（雷达锁定这类"选目标"的动作）。
## hit 是点击命中的模块，点空白时为 null。返回 true 表示这次点击被消费了。
func on_click(_body, _module, _hit) -> bool:
	return false


## 世界点击被派发到"下命令"的能力上（指挥点这类"去那儿"的动作）。
## world_point 是点击处的世界坐标。返回 true 表示这条命令被消费了。
func on_command_click(_body, _module, _world_point: Vector2) -> bool:
	return false
