class_name FultonRules
extends RefCounted

## 富尔顿回收的**唯一结算处**（构想见 `docs/IDEAS.md` §5A）。
##
## 为什么是一个纯函数：富尔顿不是引擎里的一个"状态"，它只是**归属发生的第三种途径**
## （另两条是强制对接与电子战，各自的路由都不在这里）。回收窗口里发生的一切都已经存在
## ——速度、加速度、角速度、模块完好度、EMP 干扰条——所以结算那一瞬间只需要"算什么"，
## 不需要任何 flag、不需要每帧维护一份进度、也没有第二份真源要同步。
##
## 于是本文件只做三件事：
##   1. `measure()`     物理量 → 中间量（挣扎 S / 反抗 C / 有效挣扎 R / EMP 加成 E / 有利度 F）；
##   2. `resolve()`     中间量 → 四层互斥概率 + 一次抽样得到的结果层 + 损伤预算；
##   3. `damage_plan()` 预算 → 摊到具体模块上的"先功能血、后结构血"清单。
##
## 它不持有状态、不碰节点、不写账本；给定同一份 ctx 与同一个 `seed`，
## 结果永远一致（`RandomNumberGenerator` 由 seed 派生，不做全局随机）。

# ---------------------------------------------------------------- 参数表
#
# §5A.10 里"待拍板的数字"全部集中在这一段：改手感只改这里，不动逻辑。

## 归一化参考。**绝对量**，不按目标自身归一——重型车满油门也很慢，
## 按自身归一会把"跑不动"误判成"挣扎很凶"。
## 1 px = 1 cm，一个战术关 3000 px，所以 600 px/s ≈ 21.6 km/h。
const V_REF := 600.0
const A_REF := 400.0
const W_REF := 3.0

## 挣扎强度的三项权重（和为 1）
const K_V := 0.5
const K_A := 0.3
const K_W := 0.2

## 威胁度参考：Σ(射速 1/s × 射程 px) 达到它就算"满威胁"。
## 参照量级：一门 7 发/s、射程 1400 px 的炮 ≈ 9800。
const THREAT_REF := 12000.0

## 反抗能力 C 的三档。核心活着、有油、听使唤才给满值；
## "有核但瘫了"仍然比"根本没有核"更能挣扎（残骸也会被拖，但拖不动）。
const C_FULL := 1.0
const C_IDLE := 0.30
const C_NONE := 0.10

## EMP 是**跨通道助攻**：直接加在有利度上，并在每一层里把结果推向有利一侧。
const EMP_FAVOR := 0.40
const EMP_MISS := 0.10
const EMP_RUIN := 0.15
const EMP_DAMAGE := 0.20
const EMP_BUDGET := 0.50

## ① 未挂上：装置脱落，目标继续行动（什么都没发生）
const P1_BASE := 0.10
const P1_R := 0.25
const P1_MIN := 0.02
const P1_MAX := 0.45

## ② 挂上但摔毁：目标被拖离地图后摔烂，**彻底丢失**（既不留场，也不进舰队）
const P2_BASE := 0.05
const P2_R := 0.35
const P2_MIN := 0.02
const P2_MAX := 0.50

## ③ 带损收容：拿回来了，但在"制服"过程中打坏了东西
const P3_BASE := 0.25
const P3_R := 0.50
const P3_D := 0.25
const P3_MIN := 0.05
const P3_MAX := 0.90

## ④ 完好收容 = 剩下的全部

## 损伤预算（占总功能血量的比例）
const B_BASE := 0.10
const B_R := 0.45
const B_D := 0.25

## 核心保底：预算没超过总血量这个比例时，核心的结构血量至少留 CORE_WRECK_FLOOR。
## 理由：核心被打没 = 整台白捞，那是 ② 的语义，不该混进 ③。
const CORE_GUARD_BUDGET := 0.50
const CORE_WRECK_FLOOR := 0.20

## 抽取权重按**已有的材质分类**（`ModuleDef.material`）给，不新造"模块角色"字段：
## 制服一台车，先拆它的牙齿（武器/动力/电子），装甲最难啃。
const W_BY_MATERIAL := {
	&"weapon": 4.0,
	&"engine": 3.0,
	&"electric": 3.0,
	&"armor": 1.0,
	&"frame": 1.0,
	&"machine": 1.0,
}
## 没登记的材质按 1.0 算（与"结构件"同档，不会因为漏登记而永不被抽中）
const W_DEFAULT := 1.0
## 核心最难被打坏
const W_CORE := 0.2

## 结果层。四层**互斥**，顺序即"从最坏到最好"，一次抽样落在哪一层就是哪一层。
const LAYER_MISS := 1
const LAYER_RUIN := 2
const LAYER_DAMAGED := 3
const LAYER_CLEAN := 4


# ---------------------------------------------------------------- ① 归一化

## 原始物理量 → 中间量。`raw` 的键（缺省一律按 0，燃料缺省按满）：
##   speed / accel / spin : 窗口内的平均（px/s、px/s²、rad/s）
##   hp                   : 面积加权完好度 0..1
##   jam                  : 面积加权 EMP 干扰 0..1
##   threat_raw           : Σ(射速 × 射程)，原值，由 `threat_of()` 归一到 0..1
##   core_live            : 核心结构上还活着（`is_live`）
##   core_active          : 核心此刻听使唤（`is_active`，EMP 打满时为假）
##   fuel                 : 动力余量 0..1（没有油箱的载具给 1.0）
## 返回 `{v, a, w, S, C, R, E, D, F, hp}`，全部 0..1。
static func measure(raw: Dictionary) -> Dictionary:
	var v := clampf(float(raw.get("speed", 0.0)) / V_REF, 0.0, 1.0)
	var a := clampf(float(raw.get("accel", 0.0)) / A_REF, 0.0, 1.0)
	var w := clampf(absf(float(raw.get("spin", 0.0))) / W_REF, 0.0, 1.0)
	var s := clampf(K_V * v + K_A * a + K_W * w, 0.0, 1.0)
	var c := resist_of(raw)
	var r := clampf(s * c, 0.0, 1.0)
	var e := clampf(float(raw.get("jam", 0.0)), 0.0, 1.0)
	var d := threat_of(float(raw.get("threat_raw", 0.0)))
	# 有利度：挣扎被压制得越彻底越有利；EMP 直接加在上面，所以它跨层生效
	var f := clampf(1.0 - r + EMP_FAVOR * e, 0.0, 1.0)
	return {
		"v": v, "a": a, "w": w,
		"hp": clampf(float(raw.get("hp", 1.0)), 0.0, 1.0),
		"S": s, "C": c, "R": r, "E": e, "D": d, "F": f,
	}


## 威胁度归一。单独开一个出口，是因为"原值怎么算"属于内容层
## （哪门炮算几发几米是 `ModuleDef` + `Weapon` 的事），本文件只负责换算。
static func threat_of(raw: float) -> float:
	return clampf(raw / THREAT_REF, 0.0, 1.0)


## 反抗能力 C：只有"核心活着 + 有油 + 没有被 EMP 打停机"才满值。
## 这三条全是引擎已有的物理事实，不新增任何"失能"状态。
static func resist_of(raw: Dictionary) -> float:
	if not bool(raw.get("core_live", false)):
		return C_NONE
	if not bool(raw.get("core_active", false)):
		return C_IDLE
	if float(raw.get("fuel", 1.0)) <= 0.0:
		return C_IDLE
	return C_FULL


# ---------------------------------------------------------------- ② 概率

## 四层互斥概率。顺序掷：先抽 ①，没中再抽 ②，再抽 ③，剩下的全是 ④。
## 每一项都单独钳位，所以任意输入下都满足 p1+p2+p3+p4 == 1 且每项在 [0, 1]。
static func layer_probs(m: Dictionary) -> Dictionary:
	var r := float(m["R"])
	var e := float(m["E"])
	var d := float(m["D"])
	var p1 := clampf(P1_BASE + P1_R * r - EMP_MISS * e, P1_MIN, P1_MAX)
	var p2 := clampf(P2_BASE + P2_R * r - EMP_RUIN * e, P2_MIN, P2_MAX) * (1.0 - p1)
	var p3 := clampf(P3_BASE + P3_R * r + P3_D * d - EMP_DAMAGE * e, P3_MIN, P3_MAX) \
		* (1.0 - p1 - p2)
	var p4 := maxf(0.0, 1.0 - p1 - p2 - p3)
	return {"miss": p1, "ruin": p2, "damaged": p3, "clean": p4}


## 一次抽样落在哪一层。累积区间：`u` 是 [0, 1) 上的一个数。
## 抽签本身放在这里而不是调用方，是为了让"层怎么切"和"概率怎么算"永远在同一个文件里，
## 不会出现概率改了口径、抽签还按旧区间切的情况。
static func layer_of(p: Dictionary, u: float) -> int:
	if u < float(p["miss"]):
		return LAYER_MISS
	u -= float(p["miss"])
	if u < float(p["ruin"]):
		return LAYER_RUIN
	u -= float(p["ruin"])
	if u < float(p["damaged"]):
		return LAYER_DAMAGED
	return LAYER_CLEAN


## 损伤预算：占目标**总功能血量**的比例（0..1）。EMP 不但抬概率，还直接减半损伤。
static func budget_of(m: Dictionary) -> float:
	var b := clampf(B_BASE + B_R * float(m["R"]) + B_D * float(m["D"]), 0.0, 1.0)
	return b * (1.0 - EMP_BUDGET * float(m["E"]))


# ---------------------------------------------------------------- ③ 整场结算

## 结算的**唯一入口**。`ctx` 在 `measure()` 的键之外还可以带：
##   attached : 窗口是否走完了（false = 装置中途脱落 / 目标跑出半径 / 核心被毁）
##   modules  : 目标模块清单，见 `damage_plan()`
##   seed     : 抽签种子。不给就用 0——同一份输入必得同一份结果，单测与回放都靠它。
## 返回 `{measure, p, layer, budget, damage}`。
static func resolve(ctx: Dictionary) -> Dictionary:
	var m := measure(ctx)
	var p := layer_probs(m)
	var out := {
		"measure": m,
		"p": p,
		"layer": LAYER_MISS,
		"budget": 0.0,
		"damage": [],
	}
	if not bool(ctx.get("attached", true)):
		return out
	var rng := RandomNumberGenerator.new()
	rng.seed = int(ctx.get("seed", 0))
	var layer := layer_of(p, rng.randf())
	out["layer"] = layer
	if layer != LAYER_DAMAGED:
		return out
	var budget := budget_of(m)
	out["budget"] = budget
	out["damage"] = damage_plan(ctx.get("modules", []), budget, rng)
	return out


# ---------------------------------------------------------------- ④ 损伤分配

## 把预算摊到模块上。`modules` 每一行：
##   `{material: StringName, core: bool, hp: float, hp_max: float, wreck_hp: float, wreck_max: float}`
## 返回 `[{index, hp_loss, wreck_loss}]`，按 index 升序，只含真被打到的模块。
##
## 规则（§5A.6）：按材质权重抽模块，**先功能血、后结构血**；
## 预算没超过总血一半时，核心的结构血量保底 `CORE_WRECK_FLOOR`——核心不该在 ③ 里消失。
## 抽到没有容量的模块就跳过；预算耗尽或全部打穿就停（预算只是上限，不会溢出补给别的件）。
static func damage_plan(modules: Array, budget: float, rng: RandomNumberGenerator) -> Array:
	var plan: Array = []
	if modules.is_empty() or budget <= 0.0:
		return plan
	var n := modules.size()
	var total := 0.0
	var weight: Array = []
	var hp_left: Array = []
	var wk_left: Array = []
	var hp_full: Array = []
	var wk_full: Array = []
	for i in n:
		var row: Dictionary = modules[i] if modules[i] is Dictionary else {}
		var hp_max := maxf(float(row.get("hp_max", 0.0)), 0.0)
		var wk_max := maxf(float(row.get("wreck_max", row.get("wreck_hp", 0.0))), 0.0)
		var core := bool(row.get("core", false))
		total += hp_max
		hp_full.append(maxf(float(row.get("hp", hp_max)), 0.0))
		wk_full.append(maxf(float(row.get("wreck_hp", wk_max)), 0.0))
		# 空行（没有血量的模块）权重为 0：打不着，也不该占预算
		weight.append(0.0 if hp_max + wk_max <= 0.0 else _weight_of(row))
		hp_left.append(hp_full[i])
		# 核心保底只扣"结构段的可用量"，功能血该掉还是掉（打瘫 ≠ 打没）
		var floor: float = wk_max * CORE_WRECK_FLOOR if core and budget < CORE_GUARD_BUDGET else 0.0
		wk_left.append(maxf(wk_full[i] - floor, 0.0))
	if total <= 0.0:
		return plan
	var remain := budget * total
	var guard := 0
	while remain > 1e-6 and guard < 100000:
		guard += 1
		var wsum := 0.0
		for i in n:
			if hp_left[i] + wk_left[i] <= 1e-6:
				continue
			wsum += float(weight[i])
		if wsum <= 0.0:
			break
		var pick := _weighted_pick(weight, hp_left, wk_left, rng.randf() * wsum)
		if pick < 0:
			break
		var take: float = minf(remain, hp_left[pick] + wk_left[pick])
		var from_hp: float = minf(take, hp_left[pick])
		hp_left[pick] -= from_hp
		wk_left[pick] -= take - from_hp
		remain -= take
		_accum(plan, pick, from_hp, take - from_hp)
	return plan


## 一块模块的抽取权重。核心最难坏；其余按材质。
static func _weight_of(row: Dictionary) -> float:
	if bool(row.get("core", false)):
		return W_CORE
	return float(W_BY_MATERIAL.get(row.get("material", &""), W_DEFAULT))


## 按权重抽一个"还有容量"的下标。`u` 是 [0, 权重和) 上的一个数。
static func _weighted_pick(weight: Array, hp_left: Array, wk_left: Array, u: float) -> int:
	for i in weight.size():
		if hp_left[i] + wk_left[i] <= 1e-6:
			continue
		u -= float(weight[i])
		if u < 0.0:
			return i
	# 浮点边界：落到最后一个还有容量的
	for i in range(weight.size() - 1, -1, -1):
		if hp_left[i] + wk_left[i] > 1e-6:
			return i
	return -1


## 累加进清单（同一块被打多次只留一行）。
static func _accum(plan: Array, index: int, hp_loss: float, wk_loss: float) -> void:
	if hp_loss <= 0.0 and wk_loss <= 0.0:
		return
	for row in plan:
		if int(row["index"]) == index:
			row["hp_loss"] = float(row["hp_loss"]) + hp_loss
			row["wreck_loss"] = float(row["wreck_loss"]) + wk_loss
			return
	plan.append({"index": index, "hp_loss": hp_loss, "wreck_loss": wk_loss})
