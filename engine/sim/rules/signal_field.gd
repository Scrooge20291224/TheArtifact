extends RefCounted

## 电子战 · 链路质量（DESIGN §28，2026-12-23 研讨定稿）。
##
## 网络战判"谁写得动这块模块"（拓扑 + 权限）；电子战只判"这条链路有多好"。
## 这里**只做纯计算**：给距离/遮挡/干扰，吐出 quality 与延迟。
## 不碰节点、不碰刚体，所以能直接单测；接线在 `AssemblyBody._refresh_wireless_links()`。
##
## 单位：距离 px（与无线模块 `wireless_range` 同单位），延迟毫秒。

## 满推延迟：远处几乎无法操作，近处无感。
const LAT_MAX := 500.0
## 断链门限：低于它就不是"慢"，而是"没有这条链路"（调用方走 wireless_in_range 的失败分支）。
const QUALITY_FLOOR := 0.05
## 遮挡扣减：墙/地形挡住时只剩这么多信号（两档够用，不为几何细节过度建模）。
const OCCLUDED := 0.35


## 链路质量 0–1。参数：
##   dist       两端无线模块的距离
##   d0         半功率半径（= 模块 wireless_range / 2）
##   tx_power   发射功率（出力被拧小 → 信号同步变小）
##   occlusion  遮挡系数（1.0 通 / `OCCLUDED` 挡住）
##   jammers    [{dist, power}] 干扰源相对**接收端**的距离与功率
##   jam_resist 抗干扰 0–1（1 = 完全免疫）
static func quality(dist: float, d0: float, tx_power := 1.0, occlusion := 1.0,
		jammers: Array = [], jam_resist := 0.0) -> float:
	# d0 为 0（模块没配量程）时退化成"贴着才能连"，不除零
	var r := maxf(d0, 0.001)
	var d := maxf(dist, 0.0)
	var s: float = maxf(tx_power, 0.0) / (1.0 + (d / r) * (d / r))
	s *= clampf(occlusion, 0.0, 1.0)
	var resist := clampf(jam_resist, 0.0, 1.0)
	for j in jammers:
		var jd: float = maxf(float(j.get("dist", 0.0)), 0.0)
		var jp: float = maxf(float(j.get("power", 0.0)), 0.0)
		if jp <= 0.0:
			continue
		# 干扰直接压信号强度（用户在 2026-12-23 定：不是另算噪声门限）
		s -= jp / (1.0 + (jd / r) * (jd / r)) * (1.0 - resist)
	return clampf(s, 0.0, 1.0)


## 质量 → 上行/下行延迟（毫秒）。返回 `-1` = 断链（调用方不要把它当数字用）。
static func latency_ms(q: float) -> float:
	if q < QUALITY_FLOOR:
		return -1.0
	var k: float = 1.0 - clampf(q, 0.0, 1.0)
	return LAT_MAX * k * k


## 一步到位：算出一条链路的全部读数。控制器 / HUD 只读这个字典，不各算一份。
static func link(dist: float, d0: float, tx_power := 1.0, occlusion := 1.0,
		jammers: Array = [], jam_resist := 0.0) -> Dictionary:
	var q := quality(dist, d0, tx_power, occlusion, jammers, jam_resist)
	var ms := latency_ms(q)
	return {"quality": q, "uplink_latency": ms, "downlink_latency": ms}
