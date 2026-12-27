extends RefCounted
class_name SignalField

## 电子战信号场——纯函数层（DESIGN §28 + 补充设计 2026-12-27 冻结版）。
##
## 本文件只算数，不碰任何场景节点/装配体状态：
## 输入全部由调用方给（功率、距离、遮挡、RCS 分量），输出是可判定的标量/向量。
## 全部判据都在 DESIGN_EW_SUPPLEMENT.md 有出处，注释里标条目号。
##
## 两条路径（补充设计第 6 条）：
##   照射路径：雷达发射 → 照到目标 RCS → 回波（目标可以完全静默）；
##   侦听路径：目标自己的 active_signal → 被动接收（目标隐身也藏不住发射机）。
## 一条公式的两个消费方：
##   quality/latency（通信链路，§28.3）与 error_radius（火控噪声，冻结版裁决②）。

# ---- 常量（全部带出处）----

## §28.3：延迟上限与断链阈值。
const LAT_MAX := 500.0
const BROKEN_QUALITY := 0.05
## §28.3：遮挡两档（视线通/被挡），复用现成视线判据。
const OCCLUSION_CLEAR := 1.0
const OCCLUSION_BLOCKED := 0.35
## 冻结版：RCS 基准 = 1.0 归一，锚定标准履带车（满血/无隐身/标准方位 → RCS = 1.0）。
const RCS_BASE := 1.0
## 冻结版：隐身系数——无隐身 1，有隐身（复合材料或涂料）0.5（第 9 条拍板）。
const STEALTH_COEF := 0.5
const NO_STEALTH_COEF := 1.0
## 隐身材质档：材质表已登记的复合材料（密度 2.4，血量薄是密度自然结果）。
const STEALTH_MATERIAL := &"composite"
## 冻结版：体积系数 A0 = 标准单模块履带车 draw 面积（52×34），内容常量不写死在公式里。
const RCS_AREA_REF := 1768.0
const VOL_COEF_SLOPE := 0.5
const VOL_COEF_MIN := 0.25
const VOL_COEF_MAX := 4.0
## 冻结版：噪声映射锚——E_ref = 标准履带车 @ 半量程、无干扰的有效被探测效应。
## 标准履带车 tx=1、d0=310 → 半量程 S = 1/(1+1) = 0.5，RCS = 1.0 → E_ref = 0.5。
const E_REF := 0.5
## 冻结版：强回波的定位精度下限（半格）。
const R_MIN := 10.0
## 误差圆半径的 epsilon 下限，防 E_eff → 0 发散。
const E_EPS := 1e-4
## 干扰减益的半功率半径（§28.3 第二行的 d0，干扰机侧）。内容件定数前的感受值：
## 取干扰机量程 800 的一半，与无线模块「量程/2 当半功率半径」同口径；
## 冻结版第 2 条已定「无作用半径边界」，量程外按本曲线自然趋近 0。
const JAM_D0 := 400.0
## 形状系数归一锚：平板正对（±10° 主瓣内返回）的回波计数参照。
## 180° 扇形 37 条射线里，法线 ±10° 锥 ≈ 4 条返回——标准平板车正对 → shape≈1，
## 与 RCS 基准 1.0 的「标准方位」锚对齐。感受值，随扫描密度参数同改。
const SHAPE_NORM := 4.0
## 形状系数下限（2026-12-27 口述）：形状值不能为 0——衍射/边缘散射/腔体回波
## 永远存在，隐身外形只是「小」不是「无」。取 0.25 与体积系数下限对称：
## 最好形状 = 基准形状的 1/4，配合隐身材料 0.5 → RCS 下限 0.125。感受值，L4 找平。
const SHAPE_MIN := 0.25
## 默认地图面积（第 5 条参考量级 2400×1800）：sim 未注入时的兜底，宿主可覆盖。
const DEFAULT_MAP_AREA := 2400.0 * 1800.0
## 雷达发射功率锚（L3-2）：detect 路径 E_eff = RADAR_TX × 遮挡 ÷ d² × RCS，
## 锚定「标准履带车 @ 310px → E_eff = E_REF → r = r_min」，即 RADAR_TX = E_REF·310²。
## 310 与 E_REF 注释的半量程锚同源（§28.3 无线 620 的一半）；数值找平在 L4。
const RADAR_D0 := 310.0
const RADAR_TX := E_REF * RADAR_D0 * RADAR_D0


# ---- 信号强度与链路质量（§28.3 采纳，冻结版无改动）----

## 1/(1+(d/d0)²)：同一份衰减形状用于信号、干扰、侦听三处。
static func falloff(d: float, d0: float) -> float:
	var t := d / maxf(d0, 1e-6)
	return 1.0 / (1.0 + t * t)


## 原始信号强度（未扣干扰）：发射功率 × 距离衰减 × 遮挡两档。
static func signal_strength(tx_power: float, d: float, d0: float, occlusion: float) -> float:
	return tx_power * falloff(d, d0) * occlusion


## 干扰噪声总量：Σ 各干扰源（功率/距离衰减），接收端抗干扰乘 (1 - resist)。
## 冻结版第 2 条：干扰源不定向、按各自距离衰减、无作用半径边界。
## resist 由调用方按「链路两端 jam_resist 取较小值」给（§28.7 口径）。
static func jam_noise(sources: Array, resist: float) -> float:
	var total := 0.0
	for s in sources:
		total += float(s.get("power", 0.0)) * falloff(float(s.get("dist", 0.0)),
			maxf(float(s.get("d0", 1.0)), 1e-6))
	return total * (1.0 - clampf(resist, 0.0, 1.0))


## 链路质量 0..1：原始信号减干扰，钳到非负。
static func quality(s_raw: float, jam_total: float) -> float:
	return clampf(s_raw - jam_total, 0.0, 1.0)


## 上行延迟 ms；-1 = 断链（§28.3）。
static func latency(q: float) -> float:
	if q < BROKEN_QUALITY:
		return -1.0
	return LAT_MAX * (1.0 - q) * (1.0 - q)


# ---- RCS 合成（冻结版第 9/11 条）----

## 材料系数：隐身材质（或涂料 buff，调用方合并成布尔）→ 0.5，否则 1（全有全无硬跳变）。
static func stealth_coef(stealthed: bool) -> float:
	return STEALTH_COEF if stealthed else NO_STEALTH_COEF


## 体积系数：模块 draw 面积求和 → 对数压缩（冻结版裁决③定稿公式）。
static func volume_coef(total_area: float) -> float:
	var a := maxf(total_area, 1.0)
	return clampf(1.0 + VOL_COEF_SLOPE * log(a / RCS_AREA_REF) / log(2.0),
		VOL_COEF_MIN, VOL_COEF_MAX)


## 多边形面积（鞋带公式，顶点任意环序，取绝对值）。
static func polygon_area(poly: PackedVector2Array) -> float:
	var n := poly.size()
	if n < 3:
		return 0.0
	var s := 0.0
	for i in n:
		var a: Vector2 = poly[i]
		var b: Vector2 = poly[(i + 1) % n]
		s += a.x * b.y - b.x * a.y
	return absf(s) * 0.5


## RCS 合成：基准 × 材料 × 体积 × 形状（形状系数调用方从烘焙曲线按方位角查得）。
static func rcs(stealthed: bool, vol_coef: float, shape_coef: float) -> float:
	return RCS_BASE * stealth_coef(stealthed) * vol_coef * maxf(shape_coef, 0.0)


# ---- 被探测与火控噪声（冻结版第 5/6/7 条 + 裁决②）----

## 照射路径的有效被探测效应：雷达信号强度 ÷ d² × RCS。
## 注意分母是 d² 本身（不是 falloff）——按第 6 条定稿公式原样。
static func detect_effect(tx_signal: float, d: float, rcs: float) -> float:
	var dd := maxf(d, 1.0)
	return tx_signal / (dd * dd) * rcs


## 侦听路径：目标自己的主动信号 ÷ d²——不经过 RCS（隐身挡不住发射机）。
static func listen_effect(target_active_signal: float, d: float) -> float:
	var dd := maxf(d, 1.0)
	return target_active_signal / (dd * dd)


## 误差圆半径：r = r_min × E_ref / E_eff（∝ 1/信噪比，冻结版裁决②定稿）。
## E_eff 已扣干扰：(1 - jam) 由调用方乘进效应值。
## 上限即失锁阈值——r 触顶等于盖住半张地图（第 5 条）。
static func error_radius(e_eff: float, map_area: float) -> float:
	var r_max := lost_radius(map_area)
	return clampf(R_MIN * E_REF / maxf(e_eff, E_EPS), R_MIN, r_max)


## 失锁阈值半径：误差圆面积 ≥ 半张地图 → 目标视同不存在（第 5 条定稿）。
## 只看幅度不看落点——确定性判据，无随机参与。
static func lost_radius(map_area: float) -> float:
	return sqrt(maxf(map_area, 1.0) / (2.0 * PI))


## 失锁判定：r 达到阈值即真。
static func is_lost(r: float, map_area: float) -> bool:
	return r >= lost_radius(map_area) - 1e-6


## 确定性伪随机（冻结版裁决①）：同 (seed, frame, target) 恒同值，测试固定种子复现。
## 输出：单位圆盘内均匀分布的偏移 × 半径 r。
static func noise_offset(seed: int, frame: int, target_id: int, r: float) -> Vector2:
	var h1 := hash([seed, frame, target_id])
	var h2 := hash([h1, seed])
	var u1 := float(h1 & 0xFFFF) / 65536.0
	var u2 := float(h2 & 0xFFFF) / 65536.0
	var rad := r * sqrt(u1)
	var ang := u2 * TAU
	return Vector2(cos(ang), sin(ang)) * rad
