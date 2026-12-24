extends RefCounted

## 黑客拔河 · 推进速率的纯计算（DESIGN §28.4 · TESTPLAN 57-D1..D4）。
##
## 一条读条 = 一场"有方向的夺取"：攻方推、守方顶，进度 0..1。
## 本文件**只算速率**，不存进度、不碰刚体，所以能直接单测；
## 接线（谁开条、谁连打、条子满了怎么结算）在 `engine/sim/rules/duel_set.gd`。
##
## 干扰只吃**攻方**：远程入侵是攻方把自己的算计沿无线链路送过去，
## 守方在本地防守，根本不走那条信道。物理通道（强制对接之后的捕获拔河）
## 双方贴在一起掰手腕，场上没有无线信道，所以两边都不吃。
## 这条口径落实在函数签名上：`resistance()` 压根没有 quality 参数——
## 守方吃干扰在类型上就不可能，而不是靠调用方记得传 1.0。

## 两条通道。无线 = 远程入侵（U 建的链路）；物理 = 捕获模块强制对接之后的拔河。
const CHANNEL_WIRELESS := &"wireless"
const CHANNEL_CAPTURE := &"capture"

## 断链门限：与 `signal_field.gd` 的 QUALITY_FLOOR 同一个数——低于它链路就不存在了。
const QUALITY_FLOOR := 0.05

## 攻方基准推进（进度/秒）。无干扰、守方停手时 1.25 秒填满。
const BASE_RATE := 0.8
## 守方基础回拽（进度/秒）。再叠上守方黑客模块的 power（默认 0.8）就变成净倒退，
## 所以"对面有人会反入侵"时硬推必输，得先打掉那块黑客模块。
const BASE_RESIST := 0.6
## 一次连打（K）的冲量（进度）。连打是攻方额外投入，同样走自己的链路、同样吃干扰。
const TAP_GAIN := 0.08


## 这条链路还能不能用来推读条。只有无线通道会被干扰到断链：
## 物理通道贴脸拔河，没有信道可断。
static func is_broken(channel: StringName, quality: float) -> bool:
	return channel == CHANNEL_WIRELESS and quality < QUALITY_FLOOR


## 攻方推进的乘子：无线 = 链路质量（半量程 0.5 就是半速），物理 = 1。
static func attacker_mult(channel: StringName, quality: float) -> float:
	if channel == CHANNEL_CAPTURE:
		return 1.0
	return clampf(quality, 0.0, 1.0)


## 守方回拽强度。`defending = false` 是"守方停手"（主动放弃抵抗），回拽归零。
## **签名里没有 quality**：守方本地防守不吃干扰（57-D2）。
static func resistance(hacker_power: float, defending := true) -> float:
	if not defending:
		return 0.0
	return BASE_RESIST + maxf(hacker_power, 0.0)


## 一步推进。返回 `{progress, broken}`：
##   progress  推进后的进度（钳在 0..1）
##   broken    这条链路已经断了（调用方要把整场拆掉，不是"慢一点"）
## 参数：当前进度 / 步长（秒）/ 通道 / 攻方链路质量 / 攻方摊给这条的份额 /
##       攻方基准速率 / 守方回拽（`resistance()` 的结果）。
static func step(progress: float, dt: float, channel: StringName, quality: float,
		share: float, attacker_rate: float, defender_rate: float) -> Dictionary:
	if is_broken(channel, quality):
		return {"progress": 0.0, "broken": true}
	var net: float = attacker_rate * attacker_mult(channel, quality) - maxf(defender_rate, 0.0)
	var gain: float = net * clampf(share, 0.0, 1.0) * maxf(dt, 0.0)
	return {"progress": clampf(float(progress) + gain, 0.0, 1.0), "broken": false}


## 一次连打。`dir` = +1 攻方推进 / −1 守方回顶（同一份冲量，方向相反）。
## 攻方的冲量按通道乘子缩放（所以 quality 0.5 时同样的连打只推一半）；
## 守方本地防守不吃干扰，冲量恒为满值。
##
## `capacity` = 攻方"手速 + 黑客模块"的总算力（0.0.6 `_hack_capacity`，基准 1.0）；
## `share` = 这场摊到的份额（同时开 n 场就是 1/n）。两者只作用于攻方——
## 多目标变难靠的是"一份算力分成几份"，不是给多目标加罚。
static func tap(progress: float, channel: StringName, quality: float, dir: float,
		capacity := 1.0, share := 1.0) -> float:
	var s := signf(dir)
	if is_zero_approx(s):
		return clampf(float(progress), 0.0, 1.0)
	var gain: float = TAP_GAIN * (attacker_mult(channel, quality) if s > 0.0 else 1.0)
	if s > 0.0:
		gain *= maxf(capacity, 0.0) * clampf(share, 0.0, 1.0)
	return clampf(float(progress) + gain * s, 0.0, 1.0)
