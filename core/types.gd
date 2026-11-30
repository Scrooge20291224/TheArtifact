class_name Types
extends RefCounted

## 全局枚举与常量，不实例化。

enum State {
	ACTIVE,
	DISABLED,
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
