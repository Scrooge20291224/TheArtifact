extends Node2D

## 【测试工装 · 不属于引擎】电子战信号场单测（L1，补充设计冻结版分层测试计划）。
##
## 覆盖七组判据（docs/DESIGN_EW_SUPPLEMENT.md「L1 测试计划」）：
##   G1 距离单调 / 遮挡两档 / 干扰叠加 / 抗干扰
##   G2 曲线端点：同点≈0 / 半量程 125ms / 量程边缘 320ms / 断链 -1
##   G3 被探测：不发射→零贡献；静默+RCS0→零；主动发射→必被侦听路径捕获
##   G4 隐身全有全无 + 体积系数对数 + RCS 合成
##   G5 形状曲线：确定性 / 轴对称 / 平板镜面回波强于三角隐身外形
##   G6 失锁阈值：r_max 边界两侧判然分开 / 触顶即失锁
##   G7 伪随机确定性：同种子同帧同目标同值
##
## 用法：godot --headless --path . res://tools/tests/ew_signal_unit.tscn

const SF = preload("res://engine/sim/rules/signal_field.gd")
const SCAN = preload("res://engine/sim/rules/rcs_scan.gd")

var _pass := 0
var _fail := 0
var _group := ""


func _ready() -> void:
	_g1_distance_jam()
	_g2_endpoints()
	_g3_detect_paths()
	_g4_rcs_compose()
	_g5_shape_curve()
	_g6_lost_threshold()
	_g7_determinism()
	print("[ew_signal] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(1 if _fail > 0 else 0)


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
	else:
		_fail += 1
		print("  [FAIL][%s] %s" % [_group, what])


func _approx(a: float, b: float, eps: float, what: String) -> void:
	_check(absf(a - b) <= eps, "%s（got %.4f want %.4f）" % [what, a, b])


# ---- G1 ----
func _g1_distance_jam() -> void:
	_group = "G1"
	# 距离单调：越远越弱
	var s0: float = SF.signal_strength(1.0, 100.0, 310.0, 1.0)
	var s1: float = SF.signal_strength(1.0, 400.0, 310.0, 1.0)
	var s2: float = SF.signal_strength(1.0, 800.0, 310.0, 1.0)
	_check(s0 > s1 and s1 > s2, "距离单调 %0.3f>%0.3f>%0.3f" % [s0, s1, s2])
	# 遮挡两档
	_approx(SF.signal_strength(1.0, 100.0, 310.0, SF.OCCLUSION_CLEAR),
		SF.signal_strength(1.0, 100.0, 310.0, 1.0), 1e-6, "遮挡=通 不折减")
	_check(SF.signal_strength(1.0, 100.0, 310.0, SF.OCCLUSION_BLOCKED) <
		SF.signal_strength(1.0, 100.0, 310.0, SF.OCCLUSION_CLEAR), "遮挡=挡 折减")
	# 干扰叠加：双源 > 单源；抗干扰 1.0 → 归零
	var one: float = SF.jam_noise([{"power": 0.35, "dist": 300.0, "d0": 310.0}], 0.0)
	var two: float = SF.jam_noise([
		{"power": 0.35, "dist": 300.0, "d0": 310.0},
		{"power": 0.35, "dist": 300.0, "d0": 310.0}], 0.0)
	_approx(two, one * 2.0, 1e-6, "双源叠加")
	_approx(SF.jam_noise([{"power": 0.35, "dist": 300.0, "d0": 310.0}], 1.0), 0.0, 1e-9,
		"抗干扰 1.0 免疫")
	# 抗干扰 0.5 → 减半
	_approx(SF.jam_noise([{"power": 0.8, "dist": 0.0, "d0": 310.0}], 0.5), 0.4, 1e-6,
		"抗干扰 0.5 减半")


# ---- G2 ----
func _g2_endpoints() -> void:
	_group = "G2"
	# 同点（d=0）：满质量 → 0ms
	_approx(SF.latency(SF.quality(SF.signal_strength(1.0, 0.0, 310.0, 1.0), 0.0)), 0.0, 1e-6,
		"同点延迟 0")
	# 半量程（d=d0）：S=0.5 → 125ms（§28.3 手感值）
	_approx(SF.latency(SF.quality(SF.signal_strength(1.0, 310.0, 310.0, 1.0), 0.0)),
		125.0, 1e-4, "半量程 125ms")
	# 量程边缘（d=2·d0）：S=0.2 → 320ms
	_approx(SF.latency(SF.quality(SF.signal_strength(1.0, 620.0, 310.0, 1.0), 0.0)),
		320.0, 1e-4, "量程边缘 320ms")
	# 被干扰压到断链
	var broken := SF.latency(SF.quality(0.5, 0.9))
	_check(broken == -1.0, "quality<0.05 → -1（got %0.2f）" % broken)
	# 无干扰红线：latency 永不为 -1 当信号满
	_check(SF.latency(1.0) == 0.0, "满质量延迟 0")


# ---- G3 ----
func _g3_detect_paths() -> void:
	_group = "G3"
	# 照射路径：雷达不发射 → 零贡献（目标 RCS 再高也照不出来）
	_check(SF.detect_effect(0.0, 300.0, 1.0) == 0.0, "不发射 → 照射零贡献")
	# 侦听路径：目标静默 + RCS=0 → 零（两条路径都抓不到它）
	_check(SF.listen_effect(0.0, 300.0) == 0.0, "静默目标 → 侦听零贡献")
	# 主动发射：哪怕 RCS=0（隐身）也会被侦听到（潜艇开主动声呐）
	var e: float = SF.listen_effect(2.0, 100.0)
	_check(e > 0.0, "主动发射必被侦听（got %0.4f）" % e)
	# 侦听不经过 RCS：隐身系数不影响 listen_effect
	_check(SF.listen_effect(2.0, 100.0) == e, "侦听路径与 RCS 无关")


# ---- G4 ----
func _g4_rcs_compose() -> void:
	_group = "G4"
	# 隐身全有全无：硬跳变，无中间值
	_check(SF.stealth_coef(true) == SF.STEALTH_COEF, "隐身 → 0.5")
	_check(SF.stealth_coef(false) == 1.0, "不隐身 → 1")
	# 体积系数：A0 → 1；4×A0 → 2；16×A0 → 3；钳制区间
	_approx(SF.volume_coef(SF.RCS_AREA_REF), 1.0, 1e-6, "基准面积 → 系数 1")
	_approx(SF.volume_coef(SF.RCS_AREA_REF * 4.0), 2.0, 1e-6, "4×面积 → 2")
	_approx(SF.volume_coef(SF.RCS_AREA_REF * 16.0), 3.0, 1e-6, "16×面积 → 3")
	_check(SF.volume_coef(1.0) == SF.VOL_COEF_MIN, "微形钳底 0.25")
	_check(SF.volume_coef(1e9) == SF.VOL_COEF_MAX, "巨物钳顶 4.0")
	# 鞋带公式：矩形 52×34 = 1768
	var rect := PackedVector2Array([Vector2(0, 0), Vector2(52, 0), Vector2(52, 34), Vector2(0, 34)])
	_approx(SF.polygon_area(rect), 1768.0, 1e-6, "鞋带面积 52×34")
	# RCS 合成：标准车 = 1.0；隐身车减半；形状系数参与
	_approx(SF.rcs(false, 1.0, 1.0), 1.0, 1e-6, "标准履带车 RCS = 1")
	_approx(SF.rcs(true, 1.0, 1.0), 0.5, 1e-6, "隐身 RCS = 0.5")
	_approx(SF.rcs(true, 2.0, 0.5), 0.5, 1e-6, "隐身+大车+好外形合成")


# ---- G5 ----
func _g5_shape_curve() -> void:
	_group = "G5"
	# 正方形（轴对称）与同面积等腰三角（隐身外形：尖头 + 斜面）
	var square := PackedVector2Array([
		Vector2(50, 50), Vector2(-50, 50), Vector2(-50, -50), Vector2(50, -50)])
	var tri := PackedVector2Array([
		Vector2(100, 0), Vector2(-100, 100), Vector2(-100, -100)])  # 面积同 10000
	var cs: PackedFloat32Array = SCAN.scan(square)
	var ct: PackedFloat32Array = SCAN.scan(tri)
	# 确定性：重扫同值
	var cs2: PackedFloat32Array = SCAN.scan(square)
	_check(cs == cs2, "重扫确定性")
	# 轴对称（关于 x 轴）：counts[i] == counts[aspects-i]
	var sym := true
	for i in range(1, 36):
		if absf(cs[i] - cs[72 - i]) > 1e-6:
			sym = false
			break
	_check(sym, "正方形曲线轴对称")
	# 平板正对（θ=0）：镜面反射回观测环，主瓣 ±10° 内的射线都算
	_check(cs[0] >= 3.0, "正方形正对回波强（got %0.0f）" % cs[0])
	# 三角尖头正对：斜面把波散射走，回波弱（隐身外形的物理来源）
	_check(ct[0] <= 2.0, "三角尖头正对回波弱（got %0.0f）" % ct[0])
	# 同一台三角，正对底面（aspect 36，平面法线朝向雷达）回波强——
	# 形状系数按朝向变化。宽窄平面在本模型下同值：面积贡献归体积系数
	# （第 11 条正交分工），形状系数只管「这个朝向散不散射」。
	_check(ct[36] >= 3.0, "三角底面正对回波强（got %0.0f）" % ct[36])
	_check(ct[0] * 2.0 <= ct[36], "同车异向对比：尖头 ≪ 底面（%0.0f vs %0.0f）" % [ct[0], ct[36]])


# ---- G6 ----
func _g6_lost_threshold() -> void:
	_group = "G6"
	var map_area := 2400.0 * 1800.0
	var r_max: float = SF.lost_radius(map_area)
	_approx(r_max, 829.07, 0.5, "2400×1800 失锁半径 ≈829")
	# 边界两侧判然分开
	_check(not SF.is_lost(r_max - 1.0, map_area), "阈值内侧：未失锁")
	_check(SF.is_lost(r_max + 1.0, map_area), "阈值外侧：失锁")
	# E_eff 崩塌 → r 触顶 → 自动失锁（一条公式管到底）
	var r_collapse: float = SF.error_radius(1e-5, map_area)
	_check(SF.is_lost(r_collapse, map_area), "效应崩塌触顶即失锁")
	# 强回波 → r = r_min
	_approx(SF.error_radius(SF.E_REF * 1000.0, map_area), SF.R_MIN, 1e-6, "强回波 r=r_min")


# ---- G7 ----
func _g7_determinism() -> void:
	_group = "G7"
	var a := SF.noise_offset(42, 100, 7, 50.0)
	var b := SF.noise_offset(42, 100, 7, 50.0)
	_check(a == b, "同种子同帧同目标 → 同值")
	var c := SF.noise_offset(42, 101, 7, 50.0)
	_check(a != c, "不同帧 → 不同值")
	_check(a.length() <= 50.0 + 1e-6, "偏移在误差圆内")
	var d := SF.noise_offset(42, 100, 8, 50.0)
	_check(a != d, "不同目标 → 不同值")
