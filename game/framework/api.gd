extends RefCounted

## 内容层 → 引擎的唯一调用面（DESIGN §18）。
##
## 内容脚本手里只有这个对象：刷东西、装模块、给提示都必须走这里。
## 目的不在于"封装好看"，而是让**引擎需要对外提供什么**变成一份可数的清单——
## 新增一类内容需求时这里多一个方法，比在每个关卡里直接掏 `game.xxx` 好查、也好删。
##
## 反向约束：本文件只能调用引擎的公开方法与公开字段，
## **不许**在这里改引擎内部状态（物理、伤害、装配规则一律不碰）。

var game = null
## 本局生效的能力开关（`content/capabilities.gd`）。关卡可以读它来决定自己摆什么。
var caps = null


func player():
	return game.player_assembly if game != null else null


## 电子战是否被内容层屏蔽（`capabilities.block_electronic_warfare`）。
## 关卡只拿它决定"画不画那些标记"：旗子、拔河条、入侵链路、下手选中框。
## **EMP 不算电子战**（见 capabilities 的边界说明），干扰条照旧要画。
func ew_blocked() -> bool:
	return game != null and game._ew_blocked()


## 在场上刷一组模块（默认同一刚体，按几何自动建链），返回装配体。
## 空数组或刷失败返回 null —— 内容脚本要自己判空再继续。
func spawn(entries: Array, pos: Vector2):
	if game == null or entries.is_empty():
		return null
	var a = game.bake.spawn_component(entries)
	if a == null:
		return null
	a.position = pos
	game.assemblies.append(a)
	return a


## 把一个模块直接装到玩家车上（测试/出厂脚手架用）。
## **合并会释放临时刚体，返回的模块引用随即失效**——要拿活模块请用 `player_module()`。
func install_on_player(def: ModuleDef, offset: Vector2):
	if game == null:
		return null
	return game._install_on_player(def, offset)


## 在玩家车上按 def.id 找**合并后**的活模块（找不到返回 null）。
func player_module(id: StringName):
	var p = player()
	if p == null:
		return null
	for m in p.modules:
		if m.def.id == id:
			return m
	return null


## 改一句话提示（HUD 底部那行）。用于内容层自己的临时反馈。
func set_hint(text: String) -> void:
	if game != null:
		game._hint = text


## 把左侧出力控制台指向某台车。默认已指向玩家，内容层换车时才需要。
func bind_console(body) -> void:
	if game != null:
		game.bind_console(body)


## 场上所有 Nature 阻挡块（世界坐标矩形）。
## **玩家视野与 AI 视野共用这一份**：谁都不许自己另扫一遍场景树。
func nature_rects() -> Array:
	return game.nature_rects() if game != null else []


## 布一块阻挡墙。走引擎的 `_add_wall`，墙的实体碰撞与 Nature 层一起建好。
func spawn_wall(center: Vector2, size: Vector2) -> void:
	if game != null:
		game._add_wall(center, size)


## 给一台装配体接上控制器：内容层自己的输入源（AI）从此有油门/转向的写入权。
## 引擎只做槽位登记与每帧取帧，不认识这个输入源是 AI 还是人。
func control(asm, source):
	if game == null or asm == null or source == null:
		return null
	var ctrl := Controller.new()
	ctrl.slot = game.players.claim_slot()
	ctrl.players = game.players
	ctrl.source = source
	ctrl.assemblies = [asm]
	game.controllers.append(ctrl)
	return ctrl


## 对某台装配体的某块模块造成伤害。**必须走这条**：和子弹/碾压同一套结算，
## 状态机（活跃 → 残骸 → 消失）才会跟着更新；直接改 `module.hp` 会绕过它。
## 关卡的自检/脚本化伤害用它，不用自己算装甲或碰撞。
## `kind` 取 `Types.DMG_KINETIC` / `Types.DMG_AREA`：船体地板只吃后者（§25.11 ③）。
func damage(asm, module, amount: float, kind: StringName = Types.DMG_KINETIC) -> void:
	if game == null or asm == null or module == null:
		return
	if asm.lifecycle == null:
		return
	asm.lifecycle.damage(asm, module, amount, kind)
