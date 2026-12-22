class_name Types
extends RefCounted

## 全局枚举与常量，不实例化。

enum State {
	ACTIVE,
	## 残骸：功能血量归零，机制全关，但仍是实体、仍保持连接，可修复
	WRECK,
	## 彻底消失：残骸耐久也归零，模块对象消失，这时才断开连接边
	DESTROYED,
	## 禁用：被强夺拿下的核心状态。与残骸的区别只有一条——**没挨过打**，
	## 血量原封不动、几何质量连接全保留，但不再产生控制权（`is_live()` 为假），
	## 所以它当场变成"无核件"：可对接、可搬、可当掩体。
	## 捕获与入侵一律落在这一档，而不是摧毁：核心是资产，不是战利品碎片。
	DISABLED,
}

enum Side {
	LEFT,
	RIGHT,
}

## 作用域：决定一个能力/喷口的"作用点"落在哪一层。
## LOCAL：作用点就是它自己那个模块上的局部点。默认，也是物理上正确的常态——
##        尾部推进器就应该在尾部发力，偏心就产生力矩，这是功能不是 bug。
## ASSEMBLY：作用点是整个装配体的质心，跨模块生效。必须显式声明才启用，
##        用在"按整体算"的东西上：整体平移推力、护盾覆盖范围、全局光环等。
enum Scope {
	LOCAL,
	ASSEMBLY,
}

enum Faction {
	PLAYER,
	HOSTILE,
	NEUTRAL,
}

## 敌我识别（IFF）关系，写在一个地方，索敌 / AI 全部读这里。
## 只有 Player 与 Hostile 互相敌对；Neutral 谁都不打，谁也不打它（用户 2026-12-19 定）。
## 注意这**不是**"阵营不等即敌"：中立与任何人都不是敌人——所有旧的二元比较都要换成这一条。
static func hostile(a: int, b: int) -> bool:
	return (a == Faction.PLAYER and b == Faction.HOSTILE) \
		or (a == Faction.HOSTILE and b == Faction.PLAYER)

# 物理层位掩码（碰撞层 1/2/3/4）
const LAYER_NATURE := 1
const LAYER_ARTIFACT := 2
const LAYER_BULLET := 4
## 空中平面：俯视角没有高度，用一条独立层表达"在空中"。
## 空中单位与对空弹都在这一层、掩码也只含这一层，所以空中与地面/地形天然双向隔离：
## 对地弹从空中目标下方穿过，对空弹越过墙与地面单位，跨平面不产生任何碰撞。
const LAYER_AIR := 8
## 矮障碍：只挡"爬不上去"的底盘。不挡视线、不挡任何射击，
## 所以它单独占一层，不混进 LAYER_NATURE——把矮障碍写进墙层会连带挡住射线与子弹。
const LAYER_LOW_OBSTACLE := 16
## 地形高度区域（DESIGN §754-762 的 B6 接线）：真实碰撞体占这层，
## 阻挡与否由首触判决经碰撞例外动态切换（通过=例外在，失败=例外移除交给引擎）。
## 不混进 LAYER_NATURE（墙层）：否则视线遮挡/子弹命中/砖块逻辑全被误触发。
## 弹体掩码不含这层——子弹不受地形高度阻挡（观察/弹道与高度的关系归批 C）。
const LAYER_TERRAIN := 32

## 空中层的高度阈值（像素）。榴弹的 altitude 达到它就当帧进 AIR 层，
## 降回阈值以下就回地面层。正常墙的高度就等于它——"逐墙高度"因此退化成固定阈值，
## 墙不需要单独存高度数据。
const H_AIR := 100.0
## 抛射重力（px/s²）。只参与榴弹的高度积分，不进 2D 刚体物理。
const GRAVITY := 800.0

## 伤害来源类别（DESIGN §25.11 ③）：**只用于"结构件对不同来源的豁免"**，
## 不参与任何伤害数值。船体地板不吃动能、只吃范围伤害，靠的就是这一个标签。
const DMG_KINETIC := &"kinetic"
const DMG_AREA := &"area"
