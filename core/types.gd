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

## 空中层的高度阈值（像素）。榴弹的 altitude 达到它就当帧进 AIR 层，
## 降回阈值以下就回地面层。正常墙的高度就等于它——"逐墙高度"因此退化成固定阈值，
## 墙不需要单独存高度数据。
const H_AIR := 100.0
## 抛射重力（px/s²）。只参与榴弹的高度积分，不进 2D 刚体物理。
const GRAVITY := 800.0
