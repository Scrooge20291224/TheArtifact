class_name HullArtifact
extends ArtifactModule

## 母舰 / 一切大型载具的船体模块（DESIGN §25.11）。
##
## **一个类同时表达墙与地板**：`blocks_movement` 为真 = 墙（有碰撞、挡人挡弹），
## 为假 = 地板（无碰撞、可通行）。墙的结构血量打空后**就地改成地板**——
## 同一块模块改 flag，不销毁、不换对象，所以"被打穿"是结构变化，不只是特效。
##
## 两条与普通模块不同的规则：
##   ① 地板不吃**动能**伤害（撞、弹），但被**范围伤害**（爆炸、激光）扣空结构血量照样析构；
##   ② 墙可以装一件 `Contain`（Dummy 或真件）。被装件**不进 `modules`、不计质量、
##      不生成形状**，只贡献外形与 ability——墙的 ability 生效 = 执行那件自己的 ability。

## 墙 = 真；地板 = 假。构造时由定义的 `no_collision` 决定，运行时可以被破坏改写。
var blocks_movement := true
## 墙里装的那一件（`ArtifactModule`）。空 = 空壳。
var contain = null


func _init(p_def: ModuleDef, p_uid: int) -> void:
	super(p_def, p_uid)
	# 定义里声明 no_collision 的船体件，出生就是地板。
	blocks_movement = not p_def.no_collision


## 可通行性跟着形态走，而不是跟着定义走（墙被打穿后定义不变）。
func is_passable() -> bool:
	return not blocks_movement


## 结构伤害结算。规则只有三段：
##   地板 + 动能 → 完全免疫（无碰撞，本来也打不到）；
##   墙被打空   → 就地变地板，换上第二段结构血量（残骸耐久），**不析构**；
##   地板被打空 → 析构（只有范围伤害能走到这一步）。
func absorb_structural_damage(assembly, amount: float, kind: StringName) -> bool:
	if amount <= 0.0 or state == Types.State.DESTROYED:
		return true
	if not blocks_movement and kind != Types.DMG_AREA:
		return true
	hp -= amount
	if hp > 0.0:
		return true
	if blocks_movement:
		_break_to_floor(assembly)
	else:
		_shatter(assembly)
	return true


## 墙 → 地板：改 flag + 重烘（碰撞形状消失、代理的能力同时失效）。
## 用 `hp_wreck` 当地板那一段结构血量：墙被打穿只是"结构跨了"，
## 还得再吃一次范围伤害才真的散架——这就是"破门容易、拆船难"的来源。
func _break_to_floor(assembly) -> void:
	blocks_movement = false
	hp = maxf(wreck_hp, 1.0)
	hp_max = hp
	if is_instance_valid(assembly):
		assembly.refresh_after_damage()


## 倒地板的析构：走通用生命周期（断边、按连接图重算分量），不自己拆。
func _shatter(assembly) -> void:
	hp = 0.0
	if not is_instance_valid(assembly):
		return
	if assembly.lifecycle != null:
		assembly.lifecycle.break_module(assembly, self)
	else:
		assembly.remove_module(self)


## 装一件进去。被装件立刻接管宿主的位置与朝向，但它不参与动力学——
## 所以每次烘焙都会在 `proxy_abilities()` 里重新同步一遍（宿主可能被搬动/旋转）。
func set_contain(m) -> void:
	contain = m
	_sync_contain()


## **Contain 的正向从这里取**（DESIGN §25.11 ⑦）。
## 普通船体件没有独立正向：它跟着自己的局部朝向走。
## 炮基座（`HullGunMount`）会覆盖它，返回"基座对准的那个方向"。
func forward_local() -> Vector2:
	return local_xform.basis_xform(Vector2.RIGHT).normalized()


## 把被装件的位姿对齐到宿主：**原点 = 宿主原点，朝向 = `forward_local()`**。
## 被装件的 +X 就是它的"正向"（炮口、雷达扫描轴、推力图全部按 +X 定义），
## 所以对齐之后，它读到的正向天然就是宿主/炮基座的正向。
func _sync_contain() -> void:
	if contain == null:
		return
	contain.assembly = assembly
	contain.local_xform = Transform2D(forward_local().angle(), local_xform.origin)
	# 逻辑上它挂在宿主下面：被装件不在 `modules` 里（不参与动力学与烘焙），
	# `_rebuild_connected_by` 也不会碰它，所以父指针要在这里自己写。
	# 这样结构闸（§25.18：链路根是不是活核）问它时，它跟着宿主一起回答——
	# 母舰炮塔这类"代理能力"才不会因为"没有父 = 游离件"被停掉。
	contain.connected_by = self


## 代理 Contain 的能力：只有**墙形态**才有功能，破成地板后能力随形态一起消失
## （不用额外写注销逻辑——重烘时不再登记就是全部）。
func proxy_abilities() -> Array:
	if contain == null or not blocks_movement or not is_active():
		return []
	_sync_contain()
	var out: Array = []
	for a in contain.def.abilities:
		out.append({"ability": a, "module": contain})
	return out


## 外形代理：被装件长什么样就画什么样（位置跟着宿主走）。
func display_proxy():
	return contain
