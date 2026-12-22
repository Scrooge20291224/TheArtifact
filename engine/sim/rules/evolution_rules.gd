class_name EvolutionRules
extends RefCounted

## 进化的**唯一算法处**（构想见 `docs/IDEAS.md` §4.9~§4.14）。
##
## 和 `fulton_rules.gd` 一样，本文件只有纯函数：给同样的行与同样的种子，
## 结果永远一致。它不建节点、不改血量、不写账本，也不持有"进化进度"这类状态。
##
## 三条设计约束直接决定这里的形状：
##   1. **接口向下兼容**：旧形态的外部端口集合必须是新形态的**子集**（§4.10 只进不退）；
##   2. **端口是算出来的**：`MountPort` 只有 `id + 角度`，位置/法线由多边形现算
##      （`ModuleDef.solve_ports()`），所以"哪些口是朝外的"也只能现算——
##      被同组另一块模块盖住的口是**内部口**，不参与兼容性。
##   3. **挂件按口重新吸附**：外挂件与它原来贴着的那个口绑定，换壳后按新口的
##      位置+法线摆回去（法线转多少度，整件就跟着转多少度），姿态不丢。
##
## 行的形状统一是 `{def: ModuleDef, xform: Transform2D, uid: int}`：
## 现役模块与"还没造出来的新形态"用同一种行，算法就不用分两套。

## 端口点落在另一块模块轮廓上的容差（px）。端口是射线打出来的边界点，
## 换壳后两块模块理论上正好贴合，浮点误差在 1e-5 量级，1px 足够宽松又不会误吞。
const TOUCH_TOL := 1.0

## 随机加成的可加成属性（K = 6，§4.14）。质量不在里面——变重是惩罚。
const BONUS_POOL := [&"durability", &"armor", &"thrust", &"firepower", &"mobility", &"vision"]
## 总加成预算（占基准的 12%），按名额均分；专精项 ×1.5、其余等比缩减，总额不变。
const BONUS_BUDGET := 0.12
const BONUS_SPEC_WEIGHT := 1.5
## 加成的项数分布：项数少 = 集中（深），项数多 = 面面俱到（广）
const BONUS_N_WEIGHTS := {2: 0.45, 3: 0.35, 4: 0.20}


# ---------------------------------------------------------------- ① 端口聚合

## 一组模块的**外部**端口表：`{ok, ports: {id: {id, pos, normal, uid, index}}, dups, err}`。
## `pos/normal` 是这一组所在的坐标系（= 装配体局部系）。
##
## 判据只有几何：某个口的位置被同组**另一块模块**的多边形盖住（≤ TOUCH_TOL），
## 那个口就是被它们彼此占用的内部口。于是"两块拼在一起时中间那对口会自动消失"，
## 不需要任何人登记"哪个口焊着谁"。
##
## 同 id 出现在两个朝外的口上 → 记进 `dups` 并置 `ok = false`：
## 外挂件只带 id 回来，重名就没法唯一地放回去，这是形态数据的问题，不能猜。
static func ports_of(rows: Array) -> Dictionary:
	var ports := {}
	var dups: Array = []
	for i in rows.size():
		var row: Dictionary = rows[i]
		var def: ModuleDef = row.get("def", null)
		if def == null:
			continue
		# 幂等：派生量没算过就算一遍（内容层加载时也算，但测试与运行时新造的件未必）
		def.solve_ports()
		var xf: Transform2D = row.get("xform", Transform2D.IDENTITY)
		var uid: int = int(row.get("uid", i))
		for p in def.ports:
			var pos: Vector2 = xf * p.pos
			var normal: Vector2 = p.normal.rotated(xf.get_rotation())
			if _covered(rows, i, pos):
				continue  # 内部口：被同组另一块盖住了
			var id := String(p.id)
			if ports.has(id):
				if not dups.has(id):
					dups.append(id)
				continue
			ports[id] = {"id": id, "pos": pos, "normal": normal, "uid": uid, "index": i}
	return {"ok": dups.is_empty(), "ports": ports, "dups": dups, "err": ""}


## 兼容性：旧形态的每一个外部口，新形态都必须有（**只进不退**）。
## 返回缺失的 id 列表，空 = 通过。
static func missing_ports(old_ports: Dictionary, new_ports: Dictionary) -> Array:
	var missing: Array = []
	for id in old_ports.keys():
		if not new_ports.has(id):
			missing.append(id)
	return missing


# ---------------------------------------------------------------- ② 挂件归属

## 外挂件贴着哪个口。对每个外挂行，找**离它轮廓最近**的外部口（≤ TOUCH_TOL）。
## 返回 `[{row, port, dist}]`，`port` 为空 = 它没贴在原生体上（焊在别的挂件上/悬空），
## 进化时原样不动。
static func attachments_of(rows: Array, native_ports: Dictionary, ext_indices: Array) -> Array:
	var out: Array = []
	for i in ext_indices:
		var row: Dictionary = rows[i]
		var def: ModuleDef = row.get("def", null)
		if def == null:
			continue
		var inv: Transform2D = (row.get("xform", Transform2D.IDENTITY) as Transform2D).affine_inverse()
		var best := ""
		var best_d := TOUCH_TOL
		for id in native_ports.keys():
			var p: Vector2 = inv * Vector2(native_ports[id]["pos"])
			var d := _poly_distance(def.polygon, p)
			if d <= best_d:
				best_d = d
				best = id
		out.append({"row": i, "port": best, "dist": best_d})
	return out


## 换壳后一个挂件该摆在哪：**离新口的位移绕新口转**，
## 转动量 = 新口法线角 − 旧口法线角（姿态相对这个口保持不变）。
static func reattach_xform(old_port: Dictionary, new_port: Dictionary, xform: Transform2D) -> Transform2D:
	var turn: float = float(new_port["normal"].angle()) - float(old_port["normal"].angle())
	var off: Vector2 = xform.origin - Vector2(old_port["pos"])
	return Transform2D(xform.get_rotation() + turn, Vector2(new_port["pos"]) + off.rotated(turn))


# ---------------------------------------------------------------- ③ 分支与素材

## 一组模块的材质统计：`{material: 数量}`。只数还活着的件（残骸不算素材）。
static func material_counts(rows: Array, indices: Array = []) -> Dictionary:
	var out := {}
	var ids: Array = indices if not indices.is_empty() else range(rows.size())
	for i in ids:
		var def: ModuleDef = (rows[i] as Dictionary).get("def", null)
		if def == null:
			continue
		var key := def.material
		out[key] = int(out.get(key, 0)) + 1
	return out


## 满足条件的分支下标。`branches` 每一项 `{id, requires: {material: n}}`；
## `requires` 为空 = 无条件分支（保底）。
## 素材只从 `ext_indices`（外挂件）里数——原生体自己的件不是"玩家交出去的代价"。
static func branches_ready(branches: Array, rows: Array, ext_indices: Array) -> Array:
	var counts := material_counts(rows, ext_indices)
	var out: Array = []
	for i in branches.size():
		if missing_materials(branches[i], counts).is_empty():
			out.append(i)
	return out


## 一条分支还差哪些素材：`{material: 还差几件}`（空 = 够了）。
##
## 判定抽成"计数 → 差多少"这一步，是因为两个调用点拿到的不是同一种行：
##   * 执行进化时是**活的装配体行**（`{def: ModuleDef, xform, uid}`）；
##   * 界面预览时是**账本行**（`{def: "core:…", material: "armor", …}`，没有 uid）。
## "这行是什么材质"由 `_material_of` 统一回答，所以判定只有一份。
static func missing_materials(branch: Dictionary, counts: Dictionary) -> Dictionary:
	var need: Dictionary = branch.get("requires", {})
	var miss := {}
	for mat in need.keys():
		var left := int(need[mat]) - int(counts.get(mat, 0))
		if left > 0:
			miss[mat] = left
	return miss


## 这条分支要吃掉的素材件（外挂件下标，按 uid 升序 = 先装的先被吸收）。
## 不足数就返回空数组：**绝不部分吸收**（吃到一半发现件不够，那台车已经毁了）。
static func consume_of(branch: Dictionary, rows: Array, ext_indices: Array) -> Array:
	var need: Dictionary = branch.get("requires", {})
	var pool := ext_indices.duplicate()
	pool.sort_custom(func(a, b): return int(rows[a]["uid"]) < int(rows[b]["uid"]))
	var out: Array = []
	for mat in need.keys():
		var left := int(need[mat])
		for i in pool.duplicate():
			if left <= 0:
				break
			if not out.has(i) and _material_of(rows, i) == mat:
				out.append(i)
				pool.erase(i)
				left -= 1
		if left > 0:
			return []
	return out


# ---------------------------------------------------------------- ④ 随机加成

## 随机进化的永久加成（§4.14）。返回 `{属性: 倍率}`，例如 `{firepower: 1.09, armor: 1.06}`。
##
## 规则：专精属性**必选**（随机出来的还是它自己），项数 n∈[2,4] 加权随机，
## 总预算固定，专精项拿 1.5 倍份额——于是"赌"永远只比定向多一个**有界**的优势。
static func variant_bonus(specialty: Array, rng: RandomNumberGenerator) -> Dictionary:
	var spec: Array = []
	for s in specialty:
		if BONUS_POOL.has(s) and not spec.has(s) and spec.size() < 2:
			spec.append(s)
	var others: Array = []
	for s in BONUS_POOL:
		if not spec.has(s):
			others.append(s)
	# 无放回洗牌：抽哪几个属性本身也是随机的
	for i in range(others.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t = others[i]
		others[i] = others[j]
		others[j] = t

	var n := _pick_n(rng)
	n = clampi(n, spec.size(), mini(4, BONUS_POOL.size()))
	var picked: Array = spec.duplicate()
	for s in others:
		if picked.size() >= n:
			break
		picked.append(s)

	var wsum := 0.0
	for s in picked:
		wsum += BONUS_SPEC_WEIGHT if spec.has(s) else 1.0
	var out := {}
	for s in picked:
		var w: float = BONUS_SPEC_WEIGHT if spec.has(s) else 1.0
		out[s] = 1.0 + BONUS_BUDGET * w / wsum
	return out


## 项数分布抽签。写成单独一处，调手感只动 `BONUS_N_WEIGHTS`。
static func _pick_n(rng: RandomNumberGenerator) -> int:
	var u := rng.randf()
	var acc := 0.0
	for n in BONUS_N_WEIGHTS.keys():
		acc += float(BONUS_N_WEIGHTS[n])
		if u < acc:
			return int(n)
	return 4


# ---------------------------------------------------------------- ⑤ 身份键

## 一块模块在车上的**身份**：定义 id + 装配体局部原点（取整到 0.1 px）。
## 这是跨存档唯一稳定的标识——`uid` 是运行期计数器，重开一局就重排，
## 所以"原生体是哪几块"这类跨关绑定一律用它（账本的行配对也用同一条）。
static func key_of(id: StringName, xform: Transform2D) -> String:
	return "%s@%.1f,%.1f" % [String(id), xform.origin.x, xform.origin.y]


# ---------------------------------------------------------------- 几何小工具

## 第 `skip` 行以外，有没有哪块模块盖住了这一点。
static func _covered(rows: Array, skip: int, pos: Vector2) -> bool:
	for j in rows.size():
		if j == skip:
			continue
		var def: ModuleDef = (rows[j] as Dictionary).get("def", null)
		if def == null:
			continue
		var inv: Transform2D = ((rows[j] as Dictionary).get("xform", Transform2D.IDENTITY) as Transform2D).affine_inverse()
		var local: Vector2 = inv * pos
		# 两个判据：贴在轮廓上（拼在一起的口）或落在轮廓内（被更大的件包住）
		if _poly_distance(def.polygon, local) <= TOUCH_TOL:
			return true
		if Geometry2D.is_point_in_polygon(local, def.polygon):
			return true
	return false


## 点到多边形边界的距离（在轮廓内为 0）。不用 `is_point_in_polygon` 单独判内外：
## 距离公式对"正好在边上"和"在里面"都给 0，而端口点恰恰永远在边上。
static func _poly_distance(poly: PackedVector2Array, p: Vector2) -> float:
	var n := poly.size()
	if n < 3:
		return INF
	var best := INF
	for i in n:
		var q: Vector2 = Geometry2D.get_closest_point_to_segment(p, poly[i], poly[(i + 1) % n])
		best = minf(best, p.distance_to(q))
		if best <= 1e-6:
			return 0.0
	return best


## 第 `i` 行是什么材质。两种行都认（见 `missing_materials`）：
##   * 活装配体行：`def` 是 `ModuleDef`，材质在定义上；
##   * 账本行：`def` 是 id 字符串，材质在快照抄下来的 `material` 列上。
static func _material_of(rows: Array, i: int) -> StringName:
	var row: Dictionary = rows[i]
	var def = row.get("def", null)
	if def is ModuleDef:
		return def.material
	return StringName(String(row.get("material", "")))
