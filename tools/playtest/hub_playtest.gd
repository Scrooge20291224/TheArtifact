extends Node

## 【测试工装 · 不属于引擎】本地多 hub 试玩台（NETPLAY M0 验收）。
##
## 为什么整块放在 tools/ 而不是 game.gd：
##   引擎只需要知道"一个 hub = 一份身份"，也就是 PlayerHub / hubs / _open_hub / _focus_hub；
##   "在同一台机器上再塞第二个人、把 WASD 在两个人之间来回交、给第二个人配一套备用键位"
##   全是为了验收，属于工装。**删掉本文件、改回 arena.tscn，引擎行为一字不差。**
##
## 用法：用 res://tools/playtest/hub_playtest.tscn 启动（它 instance 了 arena.tscn）。
##   WASD + 鼠标        当前聚焦的那个人
##   P                  把相机 + 操控权交给下一个人
##   IJKL / UO / . / ,  没被聚焦的那个人（前后 / 转向 / 横移 / 开火 / 手刹）
##
## 引擎侧约定（本工装只用这几个口子，别加新的）：
##   game.hubs / game.player_assembly / game.TEST_STAGE
##   game._open_hub(asm, source, name) / game._focus_hub(i) / game._make_player_assembly(...)
##   game.nature_rects() / game._current_model / game._player_needs_pose()


## 第二套键位：完全不依赖 InputMap，键位写在字段上，改键不用动 project.godot。
class Keyset extends InputSource:
	var up := KEY_I
	var down := KEY_K
	var left := KEY_J
	var right := KEY_L
	var strafe_left := KEY_U
	var strafe_right := KEY_O
	var fire := KEY_PERIOD
	var brake := KEY_COMMA

	func poll(_delta: float) -> InputFrame:
		var f := InputFrame.new()
		f.throttle = _axis(down, up)
		f.steer = _axis(left, right)
		f.strafe = _axis(strafe_left, strafe_right)
		f.fire = Input.is_key_pressed(fire)
		f.handbrake = Input.is_key_pressed(brake)
		return f

	func _axis(neg: int, pos: int) -> float:
		return (1.0 if Input.is_key_pressed(pos) else 0.0) \
			- (1.0 if Input.is_key_pressed(neg) else 0.0)


## 这台机器上额外再开几个人。
const EXTRA_HUBS := 1

var game = null
## hub 下标 → 这个人的备用键位（主键位被拿走时用）
var _alt := {}
var _focus := 0


func _ready() -> void:
	game = get_parent()
	# 子节点的 _ready 先于父节点：引擎还没摆场、没开 hub，等它 ready 完再动
	if game != null and not game.is_node_ready():
		await game.ready
	if game == null or not ("hubs" in game):
		push_error("[playtest] 父节点不是 arena（game.gd），工装不生效")
		return
	if game.hubs.is_empty():
		push_error("[playtest] 引擎没有开 hub，先检查 _spawn_player")
		return
	_alt[0] = Keyset.new()
	_spawn_extra()
	_handover(0)
	print("[playtest] 本地 %d 个 hub：%s" % [_count(), _names()])


func _count() -> int:
	return game.hubs.size()


func _names() -> String:
	var out: Array = []
	for h in game.hubs:
		out.append(h.display_name)
	return " / ".join(out)


## 在玩家车旁边再摆几台车，每台属于一个新 hub。
## 出生点必须排在关卡摆完之后——第一辆车这时才被挪到出生点，第二辆要贴着它找空位。
func _spawn_extra() -> void:
	var anchor = game.player_assembly
	var base: Vector2 = anchor.global_position if is_instance_valid(anchor) else Vector2.ZERO
	var rot: float = anchor.rotation if is_instance_valid(anchor) else 0.0
	for i in EXTRA_HUBS:
		var def: ModuleDef = DemoDefs.demo_hull() if game.TEST_STAGE == 25 \
			else DemoDefs.model_def(game._current_model, game._player_needs_pose())
		var pos := _free_spot(base, rot, i + 1)
		# 鼠标驾驶照给（聚焦到它时要用）；出生时由 _drive(false) 收掉
		var asm = game._make_player_assembly(def, pos, rot, game._stage_builtin_wireless(), true)
		var keyset := Keyset.new()
		var hub = game._open_hub(asm, keyset, "P%d" % (i + 2))
		_alt[game.hubs.size() - 1] = keyset


## 在 base 周围找一个不压在 Nature 阻挡块上的落点。
## 找不到空位就沿车头方向退出去一段——宁可贴墙出生，也不要和第一辆车叠在同一点。
func _free_spot(base: Vector2, rot: float, index: int) -> Vector2:
	var rects: Array = game.nature_rects()
	var reach := 150.0 * float(index)
	for k in 12:
		var ang: float = rot + float(k) * TAU / 12.0
		var p: Vector2 = base + Vector2(cos(ang), sin(ang)) * reach
		var probe := Rect2(p - Vector2(55.0, 28.0), Vector2(110.0, 56.0))
		var clear := true
		for r in rects:
			if (r as Rect2).intersects(probe):
				clear = false
				break
		if clear:
			return p
	return base + Vector2(cos(rot), sin(rot)) * reach


## 把"主键位 + 相机"交给第 index 个人。
func _handover(index: int) -> void:
	if index < 0 or index >= _count():
		return
	_focus = index
	game._focus_hub(index)
	for i in _count():
		_drive(game.hubs[i], i == index)


## 主键位同一时刻只交给一个人；另一个退回自己的备用键位，所以车永远不会"没人开"。
## 鼠标驾驶在实现上是"把 turn 从键盘改接到核心的 steer 输出"，必须跟着焦点搬，
## 否则被切走的车会继续吃鼠标、新焦点还在吃键盘转向。
func _drive(hub, primary: bool) -> void:
	var src = _primary_source() if primary else _alt.get(_find(hub))
	if src == null:
		return
	hub.source = src
	if hub.controller != null:
		hub.controller.source = src
	if not is_instance_valid(hub.asm):
		return
	var core = hub.asm.controller_module
	if core == null:
		return
	if primary and game.TEST_STAGE == 25:
		hub.asm.set_signal_override(core, &"turn", core, &"steer")
	else:
		hub.asm.set_signal_override(core, &"turn", null, &"")


func _primary_source():
	# 坦克式 / 机甲式只差按键翻译，引擎那边同一个 InputSource 接口
	return InputSources.HumanMech.new() if DemoDefs.is_walker(game._current_model) \
		else InputSources.Human.new()


func _find(hub) -> int:
	return game.hubs.find(hub)


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if event.physical_keycode == KEY_P and _count() > 1:
		_handover((_focus + 1) % _count())
		get_viewport().set_input_as_handled()
