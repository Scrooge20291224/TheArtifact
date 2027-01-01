class_name EventBus
extends RefCounted

## 广播总线。系统之间不互相持有引用，只通过这里交换事件。

signal module_spawned(module)
signal module_disabled(module)
## 模块彻底消失（残骸耐久归零）。拓扑变化不会触发这一条。
signal module_destroyed(module)
signal assembly_destroyed(assembly)
signal assembly_baked(assembly)
## 运行时新生成了一个装配体（子弹等），由主循环纳入逐帧驱动
signal assembly_spawned(assembly)
## 武器能力请求发射一发弹丸。武器不直接持有战斗系统，
## 只广播"谁在什么位置朝哪打了什么弹"，由 CombatService 负责生成。
## v_altitude 是榴弹的出膛竖直速度（普通弹为 0）：高度不走 2D 物理，
## 只能在这里作为一条附加参数交给弹体。
## 末尾三个是**直射弹的瞄准高度剖面**（2026-12-22 用户定：直射也有侧视截面）：
## aim_z0 = 发射车中心高度、aim_z1 = 瞄准点高度（对地 = 瞄准点地表高，
## 对空 = Types.H_SKY）、aim_dist = 发射点 → 瞄准点的水平距离。
## 负值 = 未指定（测试直发弹体），弹体回落为"从出膛点平飞"。
## schedule 是**引信装定表**（§29.4，2026-12-31 阶段 4）：能力键 → delay 秒，
## 武器发射时把自己 bullet_schedule 的引用传过来，弹体上同名 bullet_ 能力
## 到点才武装（缺键 0 = 立即，-1 = 不执行）。空字典 = 全部立即。
## launcher 是**发射方模块**（导弹炮，2026-12-31）：出膛后读它的 lock 接线
## 把锁定目标装定进制导弹弹体——没接线的导弹炮照样能开火，只是直飞不追踪。
## 其余发射点传 null（无装定语义）。
signal bullet_requested(pos, dir, speed, def, faction, ignored, v_altitude,
	aim_z0, aim_z1, aim_dist, schedule, launcher)
## hitscan 光束武器开火（2027-01-01 用户定音，对齐原作引擎的 laser 实现）：
## 无弹体、无飞行时间——伤害由超短命的高 DoT 伤害束 Nature 即时结算，
## 轨迹由一道固定在世界坐标（不随炮口转）的无伤害 Nature 演示。
## specs 是武器能力打包的光束参数（damage/range/width/trail/color）；
## launcher_module 是发射方模块（伤害归属记在枪上）。
signal beam_requested(muzzle, dir, specs, bdef, faction, ignored, launcher_module)
## 富尔顿回收结算完成（`Abilities.Fulton`）：`result` 是 `FultonRules.resolve()` 的返回值。
## 广播而不是直接写账本，理由与 `bullet_requested` 相同——引擎不认识"舰队账本"，
## 归属/入库由接收方（`engine/strategy/fleet.gd`）走同一条路。
## `by` 是发起方的装配体，`target` 是结算时那台目标（可能已经被打散，只剩含核心的那段）。
signal fulton_resolved(by, module, target, result)
