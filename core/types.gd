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

enum Faction {
	PLAYER,
	HOSTILE,
	NEUTRAL,
}

# 物理层位掩码（碰撞层 1/2/3）
const LAYER_NATURE := 1
const LAYER_ARTIFACT := 2
const LAYER_BULLET := 4
