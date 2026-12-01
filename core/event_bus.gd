class_name EventBus
extends RefCounted

## 广播总线。系统之间不互相持有引用，只通过这里交换事件。

signal module_spawned(module)
signal module_disabled(module)
## 模块彻底消失（残骸耐久归零）。拓扑变化不会触发这一条。
signal module_destroyed(module)
signal assembly_destroyed(assembly)
## 分量失去控制权，被拆成散件。不是死亡：模块还在，只是不再连在一起。
signal assembly_disassembled(assembly)
signal assembly_baked(assembly)
## 运行时新生成了一个装配体（子弹等），由主循环纳入逐帧驱动
signal assembly_spawned(assembly)
## 武器能力请求发射一发弹丸。武器不直接持有战斗系统，
## 只广播"谁在什么位置朝哪打了什么弹"，由 CombatService 负责生成。
signal bullet_requested(pos, dir, speed, def, faction, ignored)
