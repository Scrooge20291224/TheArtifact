extends RefCounted

## 阶段登记表（DESIGN §18）：**新内容一律从这里登记**。
##
## 表里有的阶段，`game.gd` 把整关交给内容脚本（setup / tick / on_key）；
## 表里没有的，仍走 `_apply_test_stage` 里的历史分支——那部分会逐关搬过来。
##
## 用 preload 而不是 class_name：headless 跑起来时新加的文件还不在全局类缓存里。

const Stage55 = preload("res://tools/testbench/stage55.gd")
const Stage56 = preload("res://tools/testbench/stage56.gd")
const Stage57 = preload("res://tools/testbench/stage57.gd")


static func make(stage: int):
	match stage:
		55:
			return Stage55.new()
		56:
			return Stage56.new()
		57:
			return Stage57.new()
	return null
