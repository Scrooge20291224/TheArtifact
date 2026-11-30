class_name ImpactRules
extends RefCounted

## 撞击伤害的唯一出口。装配体互撞、子弹命中都走这里，不存在"某类物体专属的伤害"。
## 总伤害来自撞击动能，用约化质量；双方按装甲反比分摊，越软扛得越多。

## 撞击伤害系数：总伤害 = K × ½ × 约化质量 × 相对速度²
const K := 0.0012
## 低于这个相对速度算"蹭"，不结算，只让物理自己弹开
const MIN_SPEED := 40.0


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
