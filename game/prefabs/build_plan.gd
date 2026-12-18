extends RefCounted

## 装配模型（DESIGN §23.4 / §26.13）：**一堆零件怎么摆到一辆车上**。
##
## 纯逻辑：没有界面、没有物理、不读文件。两个界面共用这同一份：
##   * 车库 `garage.gd` —— 摆一台新车，导出 `data/builds/<名字>.json`（§23.9）；
##   * 装配间 `fleet_config.gd` —— 改账本里那台车的构图，提交成模块行（§26.13）。
##
## 两条"多算少记"的规则：
##   ① **端口占用不另存表**：两个端口点重合（容差 `MATE_EPS`）且法线相反，就是接上了。
##      从记录加载的构图不知道"当初是谁插谁"，几何算得出来，就不用再记一份。
##   ② **吸附公式只在一处**：`ModuleDef.mated_xform`（端口点重合、法线相反），
##      以后的自动拼装 / 蓝图摊开都走它，不各自再写一遍。
##
## 一行（`row`）是账本行的原样拷贝：`rows()` 只改 `pos / rot / mirror` 三个字段，
## `spec` / `hp` / `disabled` / `ai` / `polygon` 全部原样带走——重建靠的是它们。

const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

## 端口"已接上"的判定容差（px）。吸附是精确解，这里只吸收浮点误差。
const MATE_EPS := 0.5
## 吸附半径（屏幕像素口径由调用方换算）。太小手感黏不上，太大又会隔空吸。
const SNAP_DIST := 46.0
## 滚轮一次转多少度（与 DESIGN §23 的角度约定一致）
const ROT_STEP := 15.0

## 摆好的件：`{def: ModuleDef, xform: Transform2D, row: Dictionary, fixed: bool}`
## `fixed = true` 的件不能被抓起（车库的基准车体）。
var items: Array = []


## 从账本行加载构图。`def_of` 把一行翻译成一份模块定义（装配间用
## `PlayerFleet.module_def_of_row`，车库用不到这条路）。
## 打没的件（`alive = false`）不摆——它们在队列表里已经不存在了。
func load_rows(rows: Array, def_of: Callable) -> void:
	items = []
	for r in rows:
		if not (r is Dictionary) or not bool((r as Dictionary).get("alive", true)):
			continue
		var def = def_of.call(r)
		if def == null:
			continue
		items.append({
			"def": def, "xform": xform_of_row(r),
			"row": (r as Dictionary).duplicate(true), "fixed": false,
		})


## 账本行里的位姿（与 `PlayerFleet._row_xform` 同一口径：装配体局部坐标）。
static func xform_of_row(r: Dictionary) -> Transform2D:
	var p = r.get("pos", [0.0, 0.0])
	var x := 0.0
	var y := 0.0
	if p is Array and (p as Array).size() >= 2:
		x = float(p[0])
		y = float(p[1])
	return Transform2D(deg_to_rad(float(r.get("rot", 0.0))), Vector2(x, y))


func add(def, xform: Transform2D, row := {}, fixed := false) -> int:
	items.append({"def": def, "xform": xform, "row": (row as Dictionary).duplicate(true),
		"fixed": fixed})
	return items.size() - 1


func remove_at(i: int) -> void:
	if i < 0 or i >= items.size():
		return
	if bool(items[i].get("fixed", false)):
		return
	items.remove_at(i)


## 点位落在哪一块上（后加的盖住先加的 = 从后往前找）。`-1` = 空白。
func index_at(point: Vector2) -> int:
	for i in range(items.size() - 1, -1, -1):
		var it: Dictionary = items[i]
		if bool(it.get("fixed", false)):
			continue
		var local: Vector2 = (it.xform as Transform2D).affine_inverse() * point
		if Geometry2D.is_point_in_polygon(local, it.def.polygon):
			return i
	return -1


## 一个端口在装配坐标里的位置与法线。
static func port_world(it: Dictionary, p) -> Dictionary:
	var xf: Transform2D = it["xform"]
	return {"pos": xf * p.pos, "normal": p.normal.rotated(xf.get_rotation())}


## 这个端口是不是已经接上了（几何判据，见文件头）。
func is_port_used(index: int, port_id: StringName) -> bool:
	if index < 0 or index >= items.size():
		return false
	var it: Dictionary = items[index]
	var p = it.def.port(port_id)
	if p == null:
		return false
	var w := port_world(it, p)
	for j in items.size():
		if j == index:
			continue
		var other: Dictionary = items[j]
		for q in other.def.ports:
			var o := port_world(other, q)
			if o["pos"].distance_to(w["pos"]) <= MATE_EPS \
					and (o["normal"] as Vector2).dot(w["normal"]) <= -0.99:
				return true
	return false


## 全部空闲端口：`[{index, port(MountPort), pos, normal}]`。
func free_ports() -> Array:
	var out: Array = []
	for i in items.size():
		var it: Dictionary = items[i]
		for p in it.def.ports:
			if is_port_used(i, p.id):
				continue
			var w := port_world(it, p)
			out.append({"index": i, "port": p, "pos": w["pos"], "normal": w["normal"]})
	return out


## 拖拽过程中算一次吸附。判据与车库一模一样（§23.7 第 5 条）：
##   ① 先用**鼠标**挑空闲端口（超过 `max_dist` 不吸）——指着车尾不会跳到车头；
##   ② 再用**离那个插座最近**的自身端口去插——转一下模块，贴上去的面就跟着换。
## `mirror` 非空 = 这件是镜像件：翻哪个轴由插座法线算（§23.8，`ModuleDefs.upright_axis`）。
## 返回 `{index, port, self_port, xform, def, mirror}`；`{}` = 没吸上。
func snap(def, xform: Transform2D, mouse_local: Vector2, max_dist := SNAP_DIST,
		mirror := &"") -> Dictionary:
	var target: Dictionary = {}
	var best_d := max_dist
	for f in free_ports():
		var d: float = mouse_local.distance_to(f["pos"])
		if d < best_d:
			best_d = d
			target = f
	if target.is_empty():
		return {}
	var p = null
	var pd := INF
	for cand in def.ports:
		var dist: float = (xform * cand.pos).distance_to(target["pos"])
		if dist < pd:
			pd = dist
			p = cand
	if p == null:
		return {}
	var axis := StringName(mirror)
	if not String(axis).is_empty():
		var ax := ModuleDefs.upright_axis(def.id, p.id, target["normal"])
		if not String(ax).is_empty() and ax != axis:
			var nd = ModuleDefs.get_module(def.id, {}, -1, ax)
			var np = nd.port(p.id) if nd != null else null
			if np != null:
				def = nd
				axis = ax
				p = np
	return {
		"index": int(target["index"]), "port": String(target["port"].id),
		"self_port": String(p.id),
		"xform": ModuleDef.mated_xform(p, target["pos"], target["normal"]),
		"def": def, "mirror": axis,
	}


## 绕自身原点转 `deg` 度（滚轮）。
static func rotated(xform: Transform2D, deg: float) -> Transform2D:
	return Transform2D(xform.get_rotation() + deg_to_rad(deg), xform.origin)


## 所有件的外接矩形（装配坐标）。空构图返回空 Rect2。
func bounds() -> Rect2:
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for it in items:
		for p in it.def.polygon:
			var q: Vector2 = (it.xform as Transform2D) * p
			lo = lo.min(q)
			hi = hi.max(q)
	if not (lo.is_finite() and hi.is_finite()):
		return Rect2()
	return Rect2(lo, hi - lo)


## 接上的端口对（几何推导，格式与 build 文件的 `mate` 一致）：`[{a, a_port, b, b_port}]`。
## 每对只收一次（`a` 恒为下标较小的那块）。
func mates() -> Array:
	var out: Array = []
	for i in items.size():
		var it: Dictionary = items[i]
		for p in it.def.ports:
			var w := port_world(it, p)
			var hit := {}
			for j in range(i + 1, items.size()):
				var other: Dictionary = items[j]
				for q in other.def.ports:
					var o := port_world(other, q)
					if o["pos"].distance_to(w["pos"]) > MATE_EPS:
						continue
					if (o["normal"] as Vector2).dot(w["normal"]) > -0.99:
						continue
					hit = {"a": i, "a_port": String(p.id), "b": j, "b_port": String(q.id)}
					break
				if not hit.is_empty():
					break
			if not hit.is_empty():
				out.append(hit)
	return out


## 回写成模块行。`with_mates = true` 时把 `mate` 一起写进去（build 文件要它做 1:1 校验）；
## 账本行不写（重建走几何，不认 mate）。
func rows(with_mates := false) -> Array:
	var mate_of := {}
	if with_mates:
		for m in mates():
			mate_of[int(m["b"])] = {"to": int(m["a"]), "self": String(m["b_port"]),
				"other": String(m["a_port"])}
	var out: Array = []
	for i in items.size():
		var it: Dictionary = items[i]
		var r: Dictionary = (it.row as Dictionary).duplicate(true)
		r["def"] = String(it.def.id)
		r["pos"] = [snappedf((it.xform as Transform2D).origin.x, 0.001),
			snappedf((it.xform as Transform2D).origin.y, 0.001)]
		r["rot"] = snappedf(rad_to_deg((it.xform as Transform2D).get_rotation()), 0.001)
		if not String(it.def.mirror_axis).is_empty():
			r["mirror"] = String(it.def.mirror_axis)
		else:
			r.erase("mirror")
		if with_mates:
			r["mate"] = mate_of.get(i, {"to": -1, "self": "", "other": ""})
		out.append(r)
	return out


## 对接的几何那一半（§26.13）：把**另一台车**的模块行整组挪过来，让它的 `port_row / port_id`
## 与本车某个空闲端口对接。整组只做刚体变换（平移 + 旋转），不改任何一块的形状与镜像轴。
##
## 返回 `{ok, reason, rows}`：`rows` 是挪好之后的模块行（字段原样保留），可直接并进本车记录。
static func mated_rows(rows: Array, def_of: Callable, port_row: int, port_id: StringName,
		target_pos: Vector2, target_normal: Vector2) -> Dictionary:
	var live: Array = []
	for r in rows:
		if not (r is Dictionary) or not bool((r as Dictionary).get("alive", true)):
			continue
		var def = def_of.call(r)
		if def == null:
			continue
		live.append({"row": r, "def": def, "xform": xform_of_row(r)})
	if port_row < 0 or port_row >= live.size():
		return {"ok": false, "reason": "选的端口不在那台车的模块上", "rows": []}
	var src: Dictionary = live[port_row]
	var p = src.def.port(port_id)
	if p == null:
		return {"ok": false, "reason": "%s 没有端口 %s" % [String(src.def.id), String(port_id)],
			"rows": []}
	var slot := ModuleDef.mated_xform(p, target_pos, target_normal)
	var delta: Transform2D = slot * (src.xform as Transform2D).affine_inverse()
	var out: Array = []
	for it in live:
		var xf: Transform2D = delta * (it.xform as Transform2D)
		var r: Dictionary = (it.row as Dictionary).duplicate(true)
		r["pos"] = [snappedf(xf.origin.x, 0.001), snappedf(xf.origin.y, 0.001)]
		r["rot"] = snappedf(rad_to_deg(xf.get_rotation()), 0.001)
		out.append(r)
	return {"ok": true, "reason": "", "rows": out}
