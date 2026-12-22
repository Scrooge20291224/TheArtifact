class_name HullGunMount
extends "res://engine/sim/body/hull_artifact.gd"

## 炮基座 = 外装甲（DESIGN §25.11 ⑦）：Hull 的子类，专门用来装武器件。
##
## 与普通船体件的唯一区别是**它有自己的正向**：外装甲贴在哪一侧，
## `mount_forward` 就指向那一侧的外法线（内侧的窄墙没有这个待遇，见 §25.4 的几何结论）。
## 装进来的炮（`Contain`）不定义自己的朝向——它的 +X 由基座给：
##
##   * 固定直射炮：`Weapon.tick` 用 `body.global_transform * module.local_xform` 算炮口与前向，
##     所以那门炮天生就沿基座正向打；
##   * 炮塔：`TurretAI` 的炮管角按**炮座自己的世界旋转**求（不是整车旋转），
##     所以斜着贴的外装甲，炮管零位就是基座正向，不会和车头错开一个角。
##
## 数据侧由 `mothership.json` 的 `guns` 给出位置与朝向，装配时 `BakeService.spawn_component`
## 通过 `spec["forward"]` 传进来（见 `set_mount_forward`）。

## 基座正向（**装配体局部坐标**的单位向量）。默认 +X，装配时按外法线覆盖。
var mount_forward := Vector2.RIGHT


## 设定基座正向。零向量是数据错误——宁可报出来，也不要默默退回 +X：
## 一门"朝向不明"的炮在母舰上等于装错边，看画面才发现就太晚了。
func set_mount_forward(dir: Vector2) -> void:
	if dir.length_squared() < 1e-6:
		push_error("[hull] 炮基座正向不能是零向量（模块 %s）" % String(def.id))
		return
	mount_forward = dir.normalized()
	# 换向要立刻重同步：被装件可能已经装上了。
	_sync_contain()


## Contain 的正向 = 基座正向（而不是这块模块自己的多边形朝向）。
func forward_local() -> Vector2:
	return mount_forward
