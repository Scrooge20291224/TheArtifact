extends RefCounted

## 服务端捕获 / 客户端套用（NETPLAY L4）。两端只碰**纯数据**，不互相认识对方的对象。
##
## 客户端不跑物理：所有刚体 `freeze = true`，位姿由快照写进来。
## 平滑由 `net/snapshot_buffer.gd` 负责（延迟 120ms 插值，绝不外推），这里只负责落位。

## 上一帧快照里有、本机却画不出来的实体数（子弹 / 分裂碎片 / 后续增援）。
## 这个数长期不为 0 就说明该做"def id → 模块定义"的登记表了。
static var unknown := 0

## 服务端：把场上所有装配体读成一份纯数据（可直接进编解码）。
static func capture(game) -> Dictionary:
	var bodies: Array = []
	for a in game.assemblies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		var mods: Array = []
		for m in a.modules:
			mods.append({"uid": int(m.uid), "hp": float(m.hp), "state": int(m.state)})
		bodies.append({
			"id": int(a.net_id),
			"pos": a.global_position,
			"rot": a.rotation,
			"vel": a.linear_velocity,
			"modules": mods,
		})
	return {"bodies": bodies}


## 客户端：把一帧快照写进本地（只读）世界。
## smooth = 1 表示直接落位；插值缓冲已经在 `snapshot_buffer` 里做过，所以这里默认直接落位。
static func apply(game, snap: Dictionary, smooth := 1.0) -> void:
	var by_id := {}
	for a in game.assemblies:
		if is_instance_valid(a):
			by_id[a.net_id] = a
	var seen := {}
	unknown = 0
	for e in snap.get("bodies", []):
		var id := int(e["id"])
		seen[id] = true
		var body = by_id.get(id)
		if body == null:
			# 服务端有、本机还没建出来的实体（子弹 / 分裂碎片 / 后续增援）。
			# 现在画不出来，只记账——要画得先有"def id → 模块定义"的登记表。
			unknown += 1
			continue
		if not body.visible:
			body.visible = true
		var target: Vector2 = e["pos"]
		if smooth >= 0.999:
			body.global_position = target
			body.rotation = float(e["rot"])
		else:
			body.global_position = body.global_position.lerp(target, smooth)
			body.rotation = lerp_angle(body.rotation, float(e["rot"]), smooth)
		# 速度只用于观感（车尾灯/后期效果）；冻结的刚体不会用它算物理
		body.linear_velocity = e["vel"]
		var by_uid := {}
		for m in body.modules:
			by_uid[int(m.uid)] = m
		for sm in e["modules"]:
			var m = by_uid.get(int(sm["uid"]))
			if m == null:
				continue
			m.hp = float(sm["hp"])
			m.state = int(sm["state"])
	# 快照里没有的实体 = 服务端已经销毁（打爆 / 分裂掉 / 子弹消失）：客户端隐藏它。
	# 不 node_free：id 是创建顺序号，删掉以后再出现同 id 就接不上了。
	for a in game.assemblies:
		if not is_instance_valid(a):
			continue
		if not seen.has(int(a.net_id)) and a.visible:
			a.visible = false
