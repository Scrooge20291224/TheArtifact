extends RefCounted

## 玩家 Hub：一个"人"在服务器上的全部身份（NETPLAY L1）。
##
## 之前引擎里只有 `game.player_assembly` 一个单数变量，等于默认"世界上只有一个玩家"。
## 这里把那件事拆开：**hub 是身份，装配体只是它当前开的那台车（可以为空）**。
##
## 为什么要这一层，而不是直接给每台车加个 owner 字段：
##   - 载具会毁、会换、会被别人抢走；身份不会。人死了车没了，hub 还在等下一台车。
##   - 联机时客户端断线 = hub 的输入源从 Human 换回 AI，车不消失（L6 重连夺回）。
##   - 观战 / 热接管（L7）只是换 `source`，不需要新机制。
##
## 引擎的规则不认识 hub：它只认 `players` 里的 slot → InputFrame。
## 所以 hub 是**上层的身份层**，不参与物理，也不该在物理代码里被特判。

## 身份：玩家槽位。引擎按槽位取帧，不认人。
var slot := -1
## 当前开的那台车。可空：还没出生、被打爆、或者正在观战。
var asm = null
## 这个人的输入源。换它 = 交出 / 夺回控制权。
## **谁拿哪个源由上层决定**（本地工装 / 联机会话层），引擎不在这里做判断。
var source = null
## 驱动这个 hub 的控制器（controllers 里的那一个）。
var controller = null
## 这个 hub 的相机。只有本地玩家有；远端玩家（专用服务器上）为 null。
var camera: Camera2D = null
## 名字（联机时显示用；单机只用来区分 P1 / P2）。
var display_name := ""
## 阵营：决定射击/碰撞的敌我判定。
var faction := Types.Faction.PLAYER
## 是不是本机玩家（本地要渲染、要相机、要 HUD）。远端玩家是 false。
var is_local := true


func has_vehicle() -> bool:
	return is_instance_valid(asm)


## 把 hub 挂到一台新车上：换车（换底盘、重连夺回、重生）都走这里。
func attach(a) -> void:
	asm = a
	if controller != null:
		controller.assemblies = [a] if a != null else []


func detach() -> void:
	attach(null)
