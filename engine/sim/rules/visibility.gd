class_name Visibility
extends RefCounted

## 视线（2026-12-23 重写）：**一条判据、一套实现、四个消费端同源**。
##
## 世界 = 一张高度场（`NatureStack` 的高度层），地面 z = `height_at(p)`，
## 遮挡物（墙/台地/斜坡/凹坑）全都是同一张高度场里的高度。
## 视线 = 三维空间里的一条直线段；**可见 ⟺ 这条线段全程不低于地形顶面**。
##
## 就这一条，没有别的分支：
##   * 单位看单位（AI 索敌 / 暴露判断）→ `los_ok`：线段两端各带自己的身高；
##   * 看地面（玩家黑幕）→ `ground_spans`：线段终点落在沿途地表上。
##
## `ground_spans` 返回的是**可见区间表**（可以多段），因为"近处被崖沿挡住、
## 越过崖沿之后远处又重新亮起"是这条判据的天然结果，不是特例：
##   坑/崖 → 坑底靠近自己的一段被崖沿压住（黑）→ 越过崖沿后坑底远处（亮）
##           → 坑壁上部（亮）→ 对岸台面（亮）。
## 旧实现把"第一个失效点之后全黑"当成地表可见性，等于假设可见区间只有一段，
## 用户截图实锤的两处错误（远端没被遮挡却不显示、隔坑同高台面看不见）都出自这里。
##
## 本轮删除的旧特例（不要以任何形式复活）：
##   ① `NEAR_SIGHT = 120` 近距豁免（贴脸一律可见）；
##   ② "探头豁免"（脚边落差不算遮挡）；
##   ③ 黑幕走 `los_ground_reach`、索敌走 `los_block_t` 的两套出口；
##   ④ 2D 投影墙段表（射线 × 线段阴影投射）——高度场之外的第二套可见性模型。
## ①②③ 的后果是"近处亮、远处黑"与"崖外一律黑"，④ 的后果是同一堵墙在
## 高度维度与 2D 维度两套结论。现在只有一个来源：高度场。

const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")

## 段内取样内缩量（参数空间）。端点必然压在层边界上（入射/出射），
## 向段内退一点取**该段所属层**的高度——全局点查询会被邻层的边界带劫持。
const IN_T := 1e-4
## 高度容差：纯浮点噪声量级，远小于任何有意义的高差。擦面 = 可见。
const HEIGHT_EPS := 1e-4
## 斜率容差（高度 / 像素）：1500px 上约 0.0015px，只吸收浮点噪声。
const SLOPE_EPS := 1e-6
## 相邻可见区间合并门限（像素）：比它更窄的缝不另算一段（避免边界抖动）。
const JOIN_EPS := 0.5


## 剖面：把 a→b 这条视线切成"段内高度线性"的若干段。
## 返回 {"t0","t1","h0","h1"} 四条等长数组（参数 t ∈ [0,1]，高度为世界 z）。
## 分段点 = 参与宽相位的所有高度层多边形的边界并集 + 斜坡内部折线：
## 凹坑嵌在高台层内部时，单层分段拿不到层内嵌套边界，坑壁就进不了比较。
static func profile(nature, a: Vector2, b: Vector2) -> Dictionary:
	if nature == null or a.distance_squared_to(b) < 1e-12:
		return _flat_profile()
	var layers := TerrainRulesScript._layers_touching(nature, a, b)
	if layers.is_empty():
		return _flat_profile()
	var ts := PackedFloat32Array()
	ts.append(0.0)
	ts.append(1.0)
	for layer in layers:
		TerrainRulesScript._segment_poly_ts(ts, a, b, layer.area)
		TerrainRulesScript._ramp_internal_ts(ts, layer, a, b)
	ts.sort()
	# 有序数组上原地去重（前移写回），不再为去重建第二个数组。
	var w := 0
	for i in ts.size():
		var tv := ts[i]
		if w == 0 or absf(tv - ts[w - 1]) > 1e-6:
			ts[w] = tv
			w += 1
	ts.resize(w)
	var out_t0 := PackedFloat32Array()
	var out_t1 := PackedFloat32Array()
	var out_h0 := PackedFloat32Array()
	var out_h1 := PackedFloat32Array()
	for i in w - 1:
		var t0: float = ts[i]
		var t1: float = ts[i + 1]
		if t1 - t0 < 1e-9:
			continue
		# 段归属由段中点决定（段内没有边界穿过 → 顶层不变）；
		# 端点高度向所属层取闭式解。
		var layer = nature.height_layer_at(a.lerp(b, (t0 + t1) * 0.5))
		var h0 := 0.0
		var h1 := 0.0
		if layer != null:
			h0 = nature.height_in_layer(layer, a.lerp(b, minf(t0 + IN_T, t1)))
			h1 = nature.height_in_layer(layer, a.lerp(b, maxf(t1 - IN_T, t0)))
		out_t0.append(t0)
		out_t1.append(t1)
		out_h0.append(h0)
		out_h1.append(h1)
	return {"t0": out_t0, "t1": out_t1, "h0": out_h0, "h1": out_h1}


static func _flat_profile() -> Dictionary:
	return {
		"t0": PackedFloat32Array([0.0]),
		"t1": PackedFloat32Array([1.0]),
		"h0": PackedFloat32Array([0.0]),
		"h1": PackedFloat32Array([0.0]),
	}


## 单位看单位：视线从 a 的眼睛到 b 的眼睛（各自 = 车心地表 + 自身身高）。
## 可见 ⟺ 全程不低于地形顶面。两端"擦面"（差值为 0）算可见——
## 齐眼越过墙顶、贴着同一个台面互相看见，都是正常几何。
## 纯函数、无状态；AI 索敌、命中判定、暴露判断都读它，不存在第二套口径。
static func los_ok(nature, a: Vector2, b: Vector2,
		eye_a := TerrainRulesScript.EYE_H,
		eye_b := TerrainRulesScript.EYE_H) -> bool:
	if a.distance_squared_to(b) < 1e-12:
		return true
	var za := TerrainRulesScript.height_at(nature, a) + eye_a
	var zb := TerrainRulesScript.height_at(nature, b) + eye_b
	var prof := profile(nature, a, b)
	var t0: PackedFloat32Array = prof["t0"]
	var t1: PackedFloat32Array = prof["t1"]
	var h0: PackedFloat32Array = prof["h0"]
	var h1: PackedFloat32Array = prof["h1"]
	for i in t0.size():
		# 段内两条直线（视线与地形），差的最小值在端点 → 端点比较即精确解。
		if lerpf(za, zb, t0[i]) - h0[i] < -HEIGHT_EPS:
			return false
		if lerpf(za, zb, t1[i]) - h1[i] < -HEIGHT_EPS:
			return false
	return true


## 沿 `dir` 看地表：返回**可见距离区间**，扁平成对数组 [d0, d1, d0, d1, …]，
## 单位与世界坐标一致（像素），区间可多段（坑/崖会切出黑带）。
## 端点落在地表本身（不带目标身高）——黑幕问的是"这块地面亮不亮"。
##
## 精确解（不采样）：设眼高 `ze`，视线到距离 t 处地表的弦斜率为
##     s(t) = (h(t) − ze) / t
## 地表点 t 可见 ⟺ s(t) 不小于它之前所有地形顶点的弦斜率（弦的极值只在端点）。
## 段内 h 线性 → s(t) = k + C/t 单调，所以每段最多只有一个符号变化点，
## 解析零点即段内可见区间的端点，不存在角度/距离采样误差。
static func ground_spans(nature, from: Vector2, dir: Vector2, reach: float,
		eye_h := TerrainRulesScript.EYE_H) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	if reach <= 0.0:
		return out
	var d := dir.normalized()
	var ze := TerrainRulesScript.height_at(nature, from) + eye_h
	var prof := profile(nature, from, from + d * reach)
	var t0: PackedFloat32Array = prof["t0"]
	var t1: PackedFloat32Array = prof["t1"]
	var h0: PackedFloat32Array = prof["h0"]
	var h1: PackedFloat32Array = prof["h1"]
	var m := -INF  # 约束集：已扫过的地形顶点的最大弦斜率
	var open := false
	var ds := 0.0
	var de := 0.0
	for i in t0.size():
		var ta: float = t0[i]
		var tb: float = t1[i]
		var ha: float = h0[i]
		var hb: float = h1[i]
		var k := (hb - ha) / (tb - ta)
		var c := ha - ze - k * ta
		var sa := -INF
		if ta > IN_T:
			sa = (ha - ze) / ta
		var sb := (hb - ze) / tb
		var va := -1.0
		if ta <= IN_T:
			# 眼脚下：弦长趋于零，脚下的地表永远可见（不会被自己挡住）。
			va = ta
		elif sb >= sa:
			# 段内斜率递增（含常数段）：起点可见 → 整段可见；
			# 起点不可见 → 弦斜率只穿过约束集一次，解析求零点。
			if sa >= m - SLOPE_EPS:
				va = ta
			elif k - m > 1e-12:
				# c<0（递增段）且 k>m 时才有解：s(t)=m ⟺ t = c/(m−k)。
				var star := c / (m - k)
				if star > ta and star < tb:
					va = star
		# 递减段（sb < sa）：段起点是脊线，之后每一点斜率都更低，
		# 全被脊线压住 —— 只有脊线本身可见，量度为零，不成区间。
		# 这正是"倾离自己的坡面看不见本身、只看见坡顶线"的正确几何。
		if va >= 0.0 and tb > va:
			if open and absf(va * reach - de) <= JOIN_EPS:
				de = tb * reach
			else:
				if open:
					out.append(ds)
					out.append(de)
				ds = va * reach
				de = tb * reach
				open = true
		# 约束集：本段内最大弦斜率（递增取右端，递减取左端）。
		var smax := sb if sb > sa else sa
		if smax > m:
			m = smax
	if open:
		out.append(ds)
		out.append(de)
	return out
