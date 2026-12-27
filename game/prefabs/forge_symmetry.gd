extends RefCounted

## 锻造台轴对称编辑的纯几何核（45 卡）。
##
## 口径（2026-12-27 用户口述）：「锻造台确实可以做任意多边形模块，但是需要有
## 一类轴对称编辑模式产生轴对称模块，同时按 H 镜像时不改变自身」。
##
## 轴约定（与 ModuleDef.mirror_in_place 同名同义）：
##   &"x" = 关于 X 轴前后对称（y → -y），作者只画 y ≤ 0 的半边；
##   &"y" = 关于 Y 轴左右对称（x → -x），作者只画 x ≥ 0 的半边。
##
## 半边点列 `_half` = [a0(轴上), h1, ..., h_{k-2}, a1(轴上)]，首尾在轴上；
## 完整环 = half + reversed(mirror(half))[1..k-2]（即镜像去掉轴上的首尾两点）。
## 这样产生的多边形**逐点对称**，与 fix_shape 削角无关；对称件落盘带
## `symmetric_axis`，装配台 H 镜像对它不做任何改变。

const ForgeRules = preload("res://game/prefabs/forge_rules.gd")

const AXIS_EPS := 0.05


## 关于轴反射一点。
static func mirror_point(p: Vector2, axis: StringName) -> Vector2:
	return Vector2(p.x, -p.y) if String(axis) == "x" else Vector2(-p.x, p.y)


## 点是否落在对称轴上。
static func is_on_axis(p: Vector2, axis: StringName, eps: float = AXIS_EPS) -> bool:
	return absf(p.y if String(axis) == "x" else p.x) <= eps


## 把点吸附到轴上（垂直投影）。
static func snap_to_axis(p: Vector2, axis: StringName) -> Vector2:
	return Vector2(p.x, 0.0) if String(axis) == "x" else Vector2(0.0, p.y)


## 把点限制在作者半边（另一侧的点贴到轴上）：
## axis=&"x" → y ≤ 0；axis=&"y" → x ≥ 0。
static func clamp_to_half(p: Vector2, axis: StringName) -> Vector2:
	if String(axis) == "x":
		return Vector2(p.x, minf(p.y, 0.0))
	return Vector2(maxf(p.x, 0.0), p.y)


## 半边点列 → 完整闭合环（点序不去重，交给 `fix_shape` 整理）。
## 少于 2 个半边点时只回半边本身（绘制预览用）。
##
## 两种收尾都要逐点对称：
##   * 末点已落在轴上（定稿半边 [a0, h1…, a1]）：镜像只取中间 k-2 点，2k-2 环；
##   * 末点还没回到轴（绘制中 [a0, h1…, h_{k-1}]）：末点也要镜像，2k-1 环。
## 以前无脑按 k-2 截镜像，绘制中把离轴的末点当成轴上点，镜像侧直接缺一块。
static func half_to_polygon(half: PackedVector2Array, axis: StringName) -> PackedVector2Array:
	var out := PackedVector2Array()
	var k := half.size()
	if k < 2:
		return half
	for p in half:
		out.append(p)
	var first_mirror := k - 2 if is_on_axis(half[k - 1], axis) else k - 1
	for i in range(first_mirror, 0, -1):
		out.append(mirror_point(half[i], axis))
	return out


## 对称模式的 `ForgeRules.fix_shape` 对应版：清洗/拒交/面积口径完全一致，
## 但削角必须**成对**——普通 fix_shape 只删一个凹角，会把镜像侧削掉、破对称
## （玩家画到一半时 bottom hint 报「已自动削掉 1 个凹角」，画出来的东西却
## 左右不对称，就是它干的）。轴上凹角自身即镜像，只删它仍保持逐点对称。
static func fix_shape(poly: PackedVector2Array,
		axis: StringName) -> Dictionary:
	var p := ForgeRules.clean(poly)
	var carved := 0
	var bad := ForgeRules.crossings(p)
	if bad.is_empty():
		for _i in ForgeRules.CARVE_GUARD:
			if p.size() < 4:
				break
			var r := ForgeRules.reflex_index(p)
			if r < 0:
				break
			var cut := _remove_reflex_pair(p, r, axis)
			var trial: PackedVector2Array = cut["polygon"]
			if trial.size() < 3 or not is_symmetric(trial, axis, 0.6):
				break
			var tbad := ForgeRules.crossings(trial)
			if not tbad.is_empty():
				bad = tbad
				break
			p = trial
			carved += int(cut["removed"])
	var a := absf(ForgeRules.signed_area(p))
	var err := ""
	if p.size() < 3:
		err = "至少点出 3 个点"
	elif not bad.is_empty():
		err = "轮廓自交（%d 处交叉），这条线用不了" % bad.size()
	elif a < ForgeRules.MIN_AREA:
		err = "面积太小（%.0f < %.0f）" % [a, ForgeRules.MIN_AREA]
	elif not is_symmetric(p, axis, 0.6):
		err = "轮廓不是轴对称的"
	return {"polygon": p, "carved": carved, "crossings": bad, "area": a, "error": err}


## 删掉下标 r 的凹角连同它的镜像点（轴上点自身即镜像，只删一个）。
## 返回 `{"polygon": 清洗后的轮廓, "removed": 删掉的凹角个数}`。
static func _remove_reflex_pair(p: PackedVector2Array, r: int,
		axis: StringName) -> Dictionary:
	var mp := mirror_point(p[r], axis)
	var j := -1
	for i in p.size():
		if i != r and p[i].distance_to(mp) <= 0.6:
			j = i
			break
	var out := PackedVector2Array()
	for i in p.size():
		if i != r and i != j:
			out.append(p[i])
	return {"polygon": ForgeRules.clean(out), "removed": 2 if j >= 0 else 1}


## 完整环的顶点下标 → 半边点列下标。
## full = [h0, h1, ..., h_{k-1}, m(h_{k-2}), ..., m(h_1)]，长度 2k-2。
static func full_to_half_index(full_index: int, half_size: int) -> int:
	if half_size <= 0:
		return -1
	if full_index < half_size:
		return full_index
	return 2 * half_size - 2 - full_index


## 多边形是否关于轴逐点对称（容差内最近点配对）。测试与校验用。
static func is_symmetric(poly: PackedVector2Array, axis: StringName,
		eps: float = 0.5) -> bool:
	for p in poly:
		var m := mirror_point(p, axis)
		var found := false
		for q in poly:
			if p.distance_to(q) > 0.001 and m.distance_to(q) <= eps:
				found = true
				break
		if not found and not is_on_axis(p, axis, eps):
			return false
	return true
