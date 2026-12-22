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


# ---------------------------------------------------------------- 伤害账本回调
#
# 血量只有一个写入者（`LifecycleService`），所以"谁打了谁、打了多少"也只在那里算一次。
# 需要按战果记账的能力（目前只有 `LearningAI`）实现下面两条即可，
# **不要**自己在 `tick` 里逐帧比对 hp：那会多出一份基线状态，最后一下打瘫时还必然漏记。

## 自己这块模块的血量变了。`delta_hp` 带符号：负数 = 掉了多少，正数 = 补回多少；
## `reason` 是伤害类别（`Types.DMG_*`）或 `&"repair"`；`by_module` 是打它的那一块（修复时为 null）。
func on_hp_changed(_body, _module, _delta_hp: float, _reason: StringName, _by_module) -> void:
	pass


## 自己这块模块对别人造成了 `amount` 的实伤（已经扣掉对方的溢出部分）。
func on_damage_dealt(_body, _module, _target_module, _amount: float, _reason: StringName) -> void:
	pass


# ---------------------------------------------------------------- 弹体命中回调
#
# **只由抛射体的撞击结算调用**，而且只在"正面打上"（impact）时调用——蹭开（ricochet）
# 与穿透（pierce）不算打上。归属用的是同一条 `striker_of()`：命中事件与伤害归属
# 天然是同一个"谁打中了谁"，所以不需要第二条通道。
#
# 与 `on_damage_dealt` 的分工：那条只在**真掉血**时来（战果记账用），
# 这一条不要求造成任何伤害（富尔顿弹头几乎打不动东西，但贴上了就该算抓住）。

## 自己这块模块发射的弹体正面打中了 `target_module` 所在的车。
func on_hit(_body, _module, _target_module, _kind: StringName) -> void:
	pass


# ---------------------------------------------------------------- 跨关状态
#
# 模块实例上的 `state_data` 混着两种东西：**场上临时量**（富尔顿窗口进度、采样累加器）
# 与**永久量**（学习型 AI 的经验 / 解锁 / 形态 / 加成）。哪些算永久只有能力自己知道，
# 所以由能力自己声明，账本只搬它给出来的那份字典——账本不认识任何具体能力。
#
# 两个回调都带 `assembly`：有些状态是**相对整车**的（"原生体是哪几块"），只给一块模块讲不清。

## 要跨关保存的状态。键用 `String`（JSON 里没有 StringName），值必须可 JSON 化。
## 默认什么都不存：一次性状态归这一类，不需要任何人来清理。
func persistent_state(_module, _assembly) -> Dictionary:
	return {}


## 把账本里的状态装回模块。`data` 的形状与 `persistent_state` 返回值一致（已过一遍 JSON）。
## 调用时机在整车的模块都建好之后，所以这里可以按 `assembly` 反查别的模块。
func restore_state(_module, _data: Dictionary, _assembly) -> void:
	pass
