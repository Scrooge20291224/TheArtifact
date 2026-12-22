class_name ImpactRules
extends RefCounted

## 撞击伤害的唯一出口。装配体互撞、子弹命中都走这里，不存在"某类物体专属的伤害"。
## 总伤害来自撞击动能，用约化质量；双方按装甲反比分摊，越软扛得越多。

## 撞击伤害系数：总伤害 = K × ½ × 约化质量 × 相对速度²
const K := 0.0012
## 低于这个相对速度算"蹭"，不结算，只让物理自己弹开。
## 它同时是弹体的**无害析构线**（2026-12-22 定音）：弹体速度跌破它就意味着
## 对静止或更慢的 Artifact 已不可能造成任何伤害——引擎在这一点上析构弹体，
## 析构原因是"物理上无害"，不是"寿命到了"。
const MIN_SPEED := 40.0

## 极限受力（2026-12-11）：任何 Artifact——弹丸、碎片、还是车上的一块模块——
## 在一次受力里**速度变化**超过这个值，当场析构，不走两段血量（没有残骸、不可修复）。
## 用 Δv 而不是牛顿：一次受力造成的 Δv = J / m，质量已经在除法里消掉，
## 所以"同一个极限"才能同时适用于 0.012 的拦截弹和 4 吨级的车——
## 轻的东西随便一下就碎，重的东西要真挨了狠的才碎。
## 参照值（当前数值下的日常量级）：玩家满油门撞墙 ≈ 150；两车对撞 ≈ 150–200；
## 榴弹正面推车 ≈ 120。取 400 意味着正常战斗不会触发，只有"被炸飞的碎屑回撞"
## "失控高速撞墙"这种级别才会碎。
const BREAK_DV := 400.0


## 极限受力换算成牛顿，只用于文档与调参：F = m · Δv / dt（dt = 60Hz 物理步长）。
static func break_force(mass: float) -> float:
	return mass * BREAK_DV * 60.0


## 两个 Artifact 相撞的冲量（N·s）：约化质量 × 相对速度。
## 伤害与"极限受力"必须用同一份冲量，否则会出现"血还没掉完它先碎了"。
static func impulse(mass_a: float, mass_b: float, v_rel: float) -> float:
	if v_rel <= 0.0:
		return 0.0
	return mass_a * mass_b / maxf(mass_a + mass_b, 0.0001) * v_rel


## 撞静态体（墙）的冲量：墙按无限质量算，Δv 就是法向速度本身。
static func impulse_vs_static(mass: float, v_n: float) -> float:
	return mass * maxf(v_n, 0.0)


## 抛射体撞"可破坏墙"的伤害（DESIGN §443 解除对可破坏墙的约束后新增）。
## 复用本文件 split 的同一口径，不新增伤害公式：墙按无限质量 → 约化质量 μ = 弹质量，
## 墙担份额 = 总伤害 × 弹装甲/(弹装甲+墙装甲)（硬芯弹把伤害打进墙，与撞 Artifact 一致）。
## 三种结局：impact 满额 / pierce 满额（子弹自己豁免，见 §530）/ ricochet 法向分量×scale（§520）。
## 注意：无敌墙（max_hp<=0）不该被算——调用方（assembly）负责只在 NatureBlocker.destructible() 时调它。
static func wall_impact_damage(
	mass: float,
	bullet_armor: float,
	wall_armor: float,
	v_rel: float,
	kind: String = "impact",
	ricochet_scale: float = 0.5
) -> float:
	if v_rel < MIN_SPEED:
		return 0.0
	# 墙无限质量：μ = mass_a·∞/(mass_a+∞) = mass_a
	var total := K * 0.5 * mass * v_rel * v_rel
	var sum_armor := maxf(bullet_armor + wall_armor, 1.0)
	var wall_share := total * bullet_armor / sum_armor
	# 跳弹：调用方传入的 v_rel 已是法向分量，这里再乘伤害缩放（§520）
	if kind == "ricochet":
		wall_share *= ricochet_scale
	return wall_share


## 双方各承担多少。
## armor_a 是 a 的装甲，a 的份额 = b 的装甲 / 双方装甲和 —— 所以软的一方扛大头。
## 返回 { "total": 总伤害, "a": a 承担, "b": b 承担 }
static func split(
	mass_a: float,
	armor_a: float,
	mass_b: float,
	armor_b: float,
	v_rel: float
) -> Dictionary:
	var total := 0.0
	if v_rel >= MIN_SPEED:
		var mu: float = mass_a * mass_b / maxf(mass_a + mass_b, 0.0001)
		total = K * 0.5 * mu * v_rel * v_rel
	var sum_armor := maxf(armor_a + armor_b, 1.0)
	return {
		"total": total,
		"a": total * armor_b / sum_armor,
		"b": total * armor_a / sum_armor,
	}
