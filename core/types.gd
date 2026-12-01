class_name Types
extends RefCounted

## 全局枚举与常量，不实例化。

enum State {
	ACTIVE,
	## 残骸：功能血量归零，机制全关，但仍是实体、仍保持连接，可修复
	WRECK,
	## 彻底消失：残骸耐久也归零，模块对象消失，这时才断开连接边
	DESTROYED,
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

# 物理层位掩码（碰撞层 1/2/3）
const LAYER_NATURE := 1
const LAYER_ARTIFACT := 2
const LAYER_BULLET := 4
