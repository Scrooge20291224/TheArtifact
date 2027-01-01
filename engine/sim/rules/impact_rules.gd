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


# ---------------------------------------------------------------- §29.10 穿透/跳弹物理层（2027-01-01 阶段 7）
#
# ricochet_*/pierce_* 弹种字段退役，结局从**入射几何 × 材质硬度**物理推导，零配置：
#
#   穿甲压力  P = m · v_n² / w   （法向动能面密度：质量 × 法向速度² ÷ 迎风宽）
#     —— w 是弹多边形在垂直于速度方向轴上的投影宽（口径）。口径即穿深：
#        长杆细弹（Zeus 12×5）与同重方弹口径差一倍，穿甲压力差一倍，长杆设计白赚；
#     —— 只用**法向**速度：掠射时 v_n→0，再快的弹也会被弹开，入射角自动参与。
#
#   三分支：P ≥ PEN_K·A → 穿透；掠射角 ≤ θ_c → 跳弹；其余正面撞击。
#   临界角 θ_c = asin(sqrt(BOUNCE_K·A·w/(m·v²)))——法向动能压不动装甲就弹开，
#   低速轻弹 θ_c 大（跳弹枪擦墙反弹是涌现行为）、高速重弹 θ_c 小（穿甲弹几乎不跳）、
#   装甲越硬 θ_c 越小。θ_c ≥ 90° 时任何角度都跳（clamp 处理）。

## 穿透门槛系数：P ≥ PEN_K × 目标装甲值 → 贯穿。
## 校准锚（820 速正对装甲钢 A=62.4，真实弹种质量）：Zeus 杆（m=.06,w=5）
## P=8069 裕度 3.2 穿、sabot 2.2 / heavy 2.0 穿、semiauto（m=.03）1.01 压线穿
## （速度衰减后穿不动——远距削穿甲，物理本相）、ciws 0.54 / bouncer 0.81 /
## pellet 0.54 不穿。旧口径（子弹装甲 ≥ 目标×pierce_ratio，ratio 越大越难穿）
## 实际从未让任何穿甲弹穿过装甲钢车体——"一杆穿一列"的注释从未兑现，本层
## 顺带修正。战斗部弹（爆炸/EMP/油漆）不进判定，质量再大也不穿。
const PEN_K := 40.0

## 掠射临界系数：sinθ_c = sqrt(BOUNCE_K × 目标装甲 × w / (m·v²))。
## 校准锚（旧弹种 ricochet_limit_deg 复现带，真实弹种质量）：Zeus 820 速打
## 装甲钢 62.4 → 12.6°（旧 12°✓）；c_sight 回归锚——semiauto 1000 速 12° 掠射
## 岩崖（ground 装甲 60）θ_c=21.8° ≥ 12° ✓ 弹开折返；bouncer 跳弹枪 500 速
## vs 砖墙 → 25°（旧 65°，有意收窄）、vs 车体 → 90° 恒弹开（怼脸也弹，弹种身份）。
## 装甲越硬 θ_c 越大（硬面弹开软面吃弹），低速轻弹天然爱跳。
const BOUNCE_K := 6.0

## 跳弹速度保留：理想反射本身不损失，常数代表撞击面的塑性耗散
## （旧弹种 ricochet_speed_keep 0.9~0.98 聚合退役，统一取中值带）。
const RICOCHET_KEEP := 0.95

## 跳弹伤害缩放：跳弹只用法向分量结算，再乘这一层二次衰减
## （旧弹种 ricochet_damage_scale 退役，统一取旧缺省 0.5）。
const RICOCHET_DAMAGE_SCALE := 0.5

## 穿透速度保留：穿得越勉强掉速越多——keep = 1 − 系数×A·w·PEN_K/(m·v_n²)。
## Zeus（裕度 3.2）keep≈0.95（轻松穿几乎不掉速，旧 0.99 带）、压线穿透
## keep≈0.85，clamp 下限 0.5。（旧弹种 pierce_speed_keep 0.8~0.99 退役。）
const PIERCE_FRETT_K := 0.15


## 瞬时修饰器栈（§29.10 buff 层）：结算函数的**临时参数**，声明来源为能力，
## 一次撞击"上 buff → 结算 → 立刻撤"，不留任何状态。
## 防方自体 buff（易跳弹涂装：bounce_bonus_deg 上修）与攻方施加 buff
## （被帽穿甲：armor_scale <1 给目标装甲"转正"）都往这里填；
## 29.11 涂装与后续弹药能力从注册表接入，本阶段只建入口。
class ImpactMods extends RefCounted:
	## 目标装甲值修饰（被帽转正 = <1，越穿越软）。
	var armor_scale := 1.0
	## 跳弹临界角加成（度，易跳弹涂装 = >0）。
	var bounce_bonus_deg := 0.0
	## 穿透门槛修饰（<1 更容易穿）。
	var pen_scale := 1.0


## 穿透/跳弹/撞击三分支判定（§29.10 基础层）。
## mass：弹质量；frontal_w：弹多边形垂直于速度方向的投影宽（口径）；
## armor：目标装甲值（模块材质派生或墙装甲）；v：弹入射速度；normal：撞击面法线。
## 返回 "pierce" / "ricochet" / "impact"。
static func resolve_penetration(
	mass: float,
	frontal_w: float,
	armor: float,
	v: Vector2,
	normal: Vector2,
	mods: ImpactMods = null
) -> String:
	var a_eff: float = armor * (mods.armor_scale if mods != null else 1.0)
	var pen_k: float = PEN_K * (mods.pen_scale if mods != null else 1.0)
	var v_n: float = absf(v.dot(normal))
	# 穿透：法向动能面密度压过装甲门槛。掠射时 v_n→0 自然判不穿。
	if frontal_w > 0.0 and mass * v_n * v_n / frontal_w >= pen_k * a_eff:
		return "pierce"
	# 跳弹：法向动能不足以压穿 → 弹开。临界角由全速度参与（v 越大 θ_c 越小）。
	var bounce_deg: float = 0.0
	if mass > 0.0 and frontal_w > 0.0 and v.length_squared() > 0.0001:
		var s: float = sqrt(BOUNCE_K * a_eff * frontal_w / (mass * v.length_squared()))
		bounce_deg = rad_to_deg(asin(minf(s, 1.0)))
		if mods != null:
			bounce_deg += mods.bounce_bonus_deg
	var g := grazing_angle(v, normal)
	if g <= bounce_deg:
		return "ricochet"
	return "impact"


## 穿透后的速度保留比：穿深消耗 ∝ 装甲×口径×门槛 /（法向动能）——
## 裕度大的穿透几乎不掉速，压线穿透掉一半。clamp [0.5, 1.0]。
static func pierce_speed_keep_of(
	mass: float, frontal_w: float, armor: float, v_n: float,
	mods: ImpactMods = null
) -> float:
	var a_eff: float = armor * (mods.armor_scale if mods != null else 1.0)
	if mass <= 0.0 or v_n <= 0.001:
		return 1.0
	var fret: float = PIERCE_FRETT_K * a_eff * frontal_w * PEN_K / (mass * v_n * v_n)
	return clampf(1.0 - fret, 0.5, 1.0)


## 掠射角（度）：|v̂·n| = sin(掠射角)——0° 贴边滑、90° 正面撞（旧 _grazing_angle
## 同款语义，收进规则层统一）。跳弹判据：掠射角 ≤ 临界角 θ_c。
static func grazing_angle(v: Vector2, normal: Vector2) -> float:
	if v.length_squared() < 0.0001:
		return 90.0
	return rad_to_deg(asin(clampf(absf(v.normalized().dot(normal)), 0.0, 1.0)))
