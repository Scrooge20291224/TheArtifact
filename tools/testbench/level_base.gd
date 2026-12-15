extends RefCounted

## 内容关卡基类（DESIGN §18）。引擎只认下面这几个钩子，不认关卡内部结构。
##
## 关卡脚本负责"这一局有什么"：刷什么、玩家装什么、什么条件下算赢。
## 它**不许**改引擎规则（物理、伤害、装配、对抗结算），
## 只能通过 `ContentAPI` 向引擎提要求——这条边界就是"引擎层冻结"的执行方式。

## 由 game 在 setup 时注入的 `ContentAPI` 实例。
var api = null
## 本关的一句话提示，由 game 拼进 HUD。
var hint := ""


## 摆场。此时玩家车已经生成、尚未开始第一帧。
func setup(_api) -> void:
	pass


## 每物理帧一次（在装配体步进之后）。
func tick(_delta: float) -> void:
	pass


## 返回 true = 这个按键本关消费掉了，引擎不再处理。
func on_key(_event: InputEventKey) -> bool:
	return false


## 本关额外的 HUD 行（每帧调用，别在这里做重活）。
func hud_lines() -> Array:
	return []
