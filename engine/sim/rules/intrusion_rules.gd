extends RefCounted

## 黑客拔河 · 推进速率的纯计算（DESIGN §28.4 · 0.0.6 阶段 41–53 口径回归）。
##
## 一条读条 = 一场"有方向的夺取"：攻方推、守方顶。进度 **−1..1**（0.0.6 同款）：
##   +1 → 攻方推满，夺取结算（`DuelSet._finish`）；
##   −1 → 守方反推满，目标获 D12 罚锁、关系断开。
## 推条的两个力（0.0.6 `_advance_duel` 原样）：
##   攻方 = **连打冲量**（按 K 才有，TAP_GAIN × 算力 / 在场数）——**不吃链路质量**，
##         干扰对攻方的作用只有"把链路压断"（quality < FLOOR → 场当场散掉）；
##   守方 = **被动回拽**（连续）：叶最软、根最难（D3），按被夺块的下游子树规模
##         与完好度缩放，再叠守方黑客的 0.10 折算强度。守方停手 → 回拽归零。
## 进度存在 `DuelSet`，本文件只算速率，不存进度、不碰刚体。
##
## 干扰口径：无线场攻方的链路质量只当"断路器"（`is_broken`）；
## 物理场（强制对接之后的捕获拔河）没有信道，永不断。

## 两条通道。无线 = 远程入侵（U 建的链路）；物理 = 捕获模块强制对接之后的拔河。
const CHANNEL_WIRELESS := &"wireless"
const CHANNEL_CAPTURE := &"capture"

## 断链门限：与 `signal_field.gd` 的 QUALITY_FLOOR 同一个数——低于它链路就不存在了。
const QUALITY_FLOOR := 0.05

## 一次连打（K）的冲量（0.0.6 `HIJACK_TAP`）。连打是攻方额外投入，
## **不按链路质量缩放**——0.0.6 的敲击不吃干扰，干扰只负责断链。
const TAP_GAIN := 0.09

## 守方回拽（0.0.6 `HIJACK_SHRUG` / `HIJACK_TIME`）：
## 叶节点回拽 = 0.3/1.8 ≈ 0.167/秒，越靠根按下游子树规模乘上去（D3 叶软根难）。
const SHRUG := 0.3
const PULL_TIME := 1.8
## 守方黑客强度的回拽折算（0.0.6 `HACKER_RESIST_K`）：一块黑客 0.8 → 只加 0.044/秒，
## 黑客的主战场是"发起凭证"，不是硬回拽。
const HACKER_RESIST_K := 0.10

## 连打刷新的"在场窗口"（0.0.6 `window`）：条子停在 0 且窗口耗尽 → 静默散场
## （不罚锁、关系留着），是"我开了一场却从没出力"的温和出口。
const WINDOW := 0.5


## 这条链路还能不能用来推读条。只有无线通道会被干扰到断链：
## 物理通道贴脸拔河，没有信道可断。
static func is_broken(channel: StringName, quality: float) -> bool:
	return channel == CHANNEL_WIRELESS and quality < QUALITY_FLOOR


## 守方被动回拽（0.0.6 `_hijack_pull`）。
## `subtree_size` = 被夺块的下游子树规模（叶=1，根=整棵）；
## `hp_ratio` = 这一块自己的完好度（打残了回拽变软）；
## `defending = false` 是"守方停手"（主动放弃抵抗），回拽归零。
static func pull(subtree_size: int, hacker_power: float, hp_ratio: float,
		defending := true) -> float:
	if not defending:
		return 0.0
	## 0.0.6 原口径（2026-12-25 用户定音撤销 PULL_SIZE_CAP 特例）："根最难"是刻意的——
	## 母舰这种大体量就不该被轻松夺取；测试场要跳板终点就摆小体量单位，不给公式开洞。
	var size: float = maxf(float(subtree_size), 1.0)
	return (SHRUG * size
		+ maxf(hacker_power, 0.0) * HACKER_RESIST_K) \
		/ PULL_TIME * clampf(hp_ratio, 0.0, 1.0)


## 一步推进。攻方连续速率（0.0.6 的 AI 敲击 `_duel_foe_hz`）预留为 0——
## 玩家攻方只有连打冲量（`tap`），条子不会被"挂着自动推"。
## 返回 `{progress}`：钳在 −1..1（+1 攻方赢 / −1 守方赢，结算在 `DuelSet._step`）。
static func step(progress: float, dt: float, defender_pull: float,
		attacker_rate := 0.0) -> Dictionary:
	var net: float = maxf(attacker_rate, 0.0) - maxf(defender_pull, 0.0)
	return {"progress": clampf(float(progress) + net * maxf(dt, 0.0), -1.0, 1.0)}


## 一次连打。`dir` = +1 攻方推进 / −1 守方回顶（同一份冲量，方向相反）。
## **不吃链路质量**（0.0.6：干扰只断链，不削弱敲击）。
##
## `capacity` = 攻方"手速 + 黑客模块"的总算力（0.0.6 `_hack_capacity`，基准 1.0）；
## `share` = 这场摊到的份额（同时开 n 场就是 1/n）——
## 多目标变难靠的是"一份算力分成几份"，不是给多目标加罚。
static func tap(progress: float, dir: float, capacity := 1.0, share := 1.0) -> float:
	var s := signf(dir)
	if is_zero_approx(s):
		return clampf(float(progress), -1.0, 1.0)
	var gain: float = TAP_GAIN * maxf(capacity, 0.0) * clampf(share, 0.0, 1.0)
	return clampf(float(progress) + gain * s, -1.0, 1.0)
