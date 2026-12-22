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


func damage(assembly, module, amount: float, kind: StringName = Types.DMG_KINETIC, by_module = null) -> void:
	if not is_instance_valid(assembly) or module == null:
		return
	if module.state == Types.State.DESTROYED or amount <= 0.0:
		return
	# 船体件自己结算结构伤害（墙变地板 / 地板怕炸不怕撞，§25.11 ③）。
	# 返回 true = 已经处理完，不再走通用的两段血量。
	if module.absorb_structural_damage(assembly, amount, kind):
		# 它内部怎么折算不归这里管，按**送进去的剂量**记账（名义值）
		_settle(assembly, module, amount, kind, by_module)
		return
	if module.state == Types.State.WRECK or module.state == Types.State.DISABLED:
		# 第二段血量：残骸/被禁用的核心被打到耐久归零才真正消失
		var take: float = minf(amount, module.wreck_hp)
		module.wreck_hp -= amount
		if module.wreck_hp <= 0.0:
			module.wreck_hp = 0.0
			_destroy_module(assembly, module)
		_settle(assembly, module, take, kind, by_module)
		return
	var dealt: float = minf(amount, module.hp)
	module.hp -= amount
	if module.hp <= 0.0:
		module.hp = 0.0
		_wreck(assembly, module)
	_settle(assembly, module, dealt, kind, by_module)


## 血量结算的收尾：把"谁打了谁、打了多少"同时告诉**双方**的能力。
##
## 只在这里通知一次，而不是让子弹 / 爆炸 / 碾压 / 富尔顿各通知各的——
## 记账口径只有一份，将来加第五种伤害来源也不会漏记。
## `amount` 是**实伤**（已扣掉对方的溢出部分），所以"打残骸"不会刷出全额经验。
func _settle(assembly, target, amount: float, kind: StringName, by_module) -> void:
	if amount <= 0.0 or target == null:
		return
	_notify_hp(assembly, target, -amount, kind, by_module)
	if by_module == null or not is_instance_valid(by_module) or by_module == target:
		return
	var by_body = by_module.assembly
	for ab in by_module.def.abilities:
		ab.on_damage_dealt(by_body, by_module, target, amount, kind)


## 血量变动的唯一出口（受击为负、修复为正）。加一种新的血量写法时，
## 请走这里，而不是在别处再抄一遍 `for ab in def.abilities`。
func _notify_hp(assembly, module, delta_hp: float, reason: StringName, by_module) -> void:
	if delta_hp == 0.0 or module == null:
		return
	for ab in module.def.abilities:
		ab.on_hp_changed(assembly, module, delta_hp, reason, by_module)


## EMP 干扰：只累加干扰条，**不改血量**。与伤害是两条独立通道——
## 打满 1.0 该模块就 offline（`is_active()` 自动为假），停火后回落归零才复活。
func jam(assembly, module, amount: float) -> void:
	if not is_instance_valid(assembly) or module == null or amount <= 0.0:
		return
	if module.state != Types.State.ACTIVE:
		return
	module.add_jam(amount)
	# C1：EMP 打满核心 → 核心自废（DISABLED，永久），不走 EmpEffect 的临时恢复
	if module.def.is_core and module.jam >= 1.0:
		disable_core(assembly, module)


## 强夺成功：核心被**禁用**，不摧毁也不掉血。
## 它和残骸走同一个控制权出口（`is_live()` 只认 ACTIVE），区别只在血量：
## 禁用件的 hp 原封不动，所以它不是"被打烂了"，而是"被制服了"。
func disable_core(assembly, module) -> void:
	if module == null or module.state != Types.State.ACTIVE:
		return
	module.release_buffs()
	module.state = Types.State.DISABLED
	if bus != null:
		bus.module_disabled.emit(module)
	if is_instance_valid(assembly):
		assembly.refresh_after_damage()


## 功能血量归零：变成残骸。连接不断，只有核心归属会变。
func _wreck(assembly, module) -> void:
	if module.state != Types.State.ACTIVE:
		return
	module.release_buffs()
	module.state = Types.State.WRECK
	# 弹头被打废 = 失去推进与稳定：速度锐减。没有这一条，拦截弹把血打空了
	# 也只是让它变成一块照样以原速撞人的铁——看起来就是"打中了却拦不住"。
	if is_instance_valid(assembly) and assembly.is_ballistic:
		assembly.linear_velocity *= 0.25
		assembly.v_altitude *= 0.25
		assembly.angular_velocity *= 0.5
	if bus != null:
		bus.module_disabled.emit(module)
	if is_instance_valid(assembly):
		assembly.refresh_after_damage()
	# 不做任何拆分：失去最后一个活跃核心只是变成"无归属、不可控"，整块还在，
	# 可以被有核的装配体对接。只有连接模块被打没（拓扑断裂）才会分裂。


func _destroy_module(assembly, module) -> void:
	module.release_buffs()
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


## 极限受力（DESIGN §6.2.1）：一次受力超出结构承载，**跳过 WRECK 直接析构**。
## 和 `damage()` 的区别只有"没有第二段血"：它不是被打残，是被一下打碎——
## 不给残骸、不可修复，连接边照常断开、该分裂就分裂。
func break_module(assembly, module) -> void:
	if not is_instance_valid(assembly) or module == null:
		return
	if module.state == Types.State.DESTROYED:
		return
	_destroy_module(assembly, module)


## 整块直接消失：只给抛射体（寿命/低速自毁）这类"没有后续状态"的东西用。
## 常规战斗走 damage() 的两段血量，不会调用这里。
## 幂等守卫（2026-12-22 审计）：模块已被打没（modules 空）的装配体不再重复
## 发 assembly_destroyed——弹体撞墙曾双发（本函数 + bake 直接 emit）。
func destroy(assembly) -> void:
	if not is_instance_valid(assembly) or assembly.modules.is_empty():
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
	var back: float = maxf(float(module.def.hp) - float(module.hp), 0.0)
	module.state = Types.State.ACTIVE
	module.hp = module.def.hp
	module.wreck_hp = module.def.hp_wreck if module.def.hp_wreck > 0.0 else module.def.hp * 2.0
	assembly.refresh_after_damage()
	_notify_hp(assembly, module, back, &"repair", null)
	return true


## **部分修理**（用户 2026-12-17 定）：功能血量按钱补，**结构血量一次补满**。
##
## 两条血量分开看：
##   * **功能血量**（`hp`）决定"这块能不能干活"，可以只补一部分（钱不够就先修一点），
##     补到多少就按多少计费；
##   * **残骸耐久**（`wreck_hp`）是结构损伤，**修理直接补满**——结构没有"修一半"这回事，
##     一修就是把壳子恢复完整（费用不按它算，费用只看功能血量加了多少）。
## 返回**实际修回的功能血量**，调用方按它扣费。
func repair_partial(assembly, module, hp_amount: float) -> float:
	if not is_instance_valid(assembly) or module == null:
		return 0.0
	if int(module.state) == int(Types.State.DESTROYED):
		return 0.0
	var need := float(module.def.hp) - float(module.hp)
	var give := clampf(hp_amount, 0.0, need)
	if give <= 0.0:
		return 0.0
	module.hp = minf(float(module.hp) + give, float(module.def.hp))
	# 结构补满：残骸耐久没有"部分"这一档（0 = 按 2× 功能血量）
	module.wreck_hp = module.def.hp_wreck if module.def.hp_wreck > 0.0 else module.def.hp * 2.0
	# 这里有功能血量 = 能干活：**打瘫的**和**带伤没瘫的**一视同仁
	module.state = Types.State.ACTIVE
	assembly.refresh_after_damage()
	_notify_hp(assembly, module, give, &"repair", null)
	return give
