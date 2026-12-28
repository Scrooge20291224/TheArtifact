extends RefCounted

## 服务端捕获 / 客户端套用（NETPLAY L4）。两端只碰**纯数据**，不互相认识对方的对象。
##
## 客户端不跑物理：所有刚体 `freeze = true`，位姿由快照写进来。
## 平滑由 `net/snapshot_buffer.gd` 负责（延迟 120ms 插值，绝不外推），这里只负责落位。

const DefRegistry = preload("res://engine/net/content/def_registry.gd")

## 上一帧快照里有、本机却建不出来的实体数（模块 id 没登记 / 烘不出来）。
static var unknown := 0
## 本地建出来的影子体计数（子弹 / 碎片）。客户端日志里看它涨不涨，
## 就能区分"服务端没发"和"发了但客户端建不出来"。
static var spawned := 0


## 服务端：把场上所有装配体读成一份纯数据（可直接进编解码）。
static func capture(game) -> Dictionary:
	var bodies: Array = []
	for a in game.assemblies:
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		var mods: Array = []
		for m in a.modules:
			mods.append({
				"uid": int(m.uid),
				"hp": float(m.hp),
				"state": int(m.state),
				# def id + 局部变换：客户端要靠这两个把"本端没有的实体"现场建出来
				"def": String(m.def.id),
				"xf": m.local_xform,
				# 玩家显式开关（⏻）：信号面板的开关状态是服务端真值，随快照回灌
				"h": a.module_halted(int(m.uid)),
			})
		bodies.append({
			"id": int(a.net_id),
			"pos": a.global_position,
			"rot": a.rotation,
			"vel": a.linear_velocity,
			"modules": mods,
			# 接线覆盖：面板显示的是"服务端真实接线"，客户端自己推不出来
			"ov": _capture_overrides(a),
		})
	return {"bodies": bodies}


## 服务端：把 `signal_overrides`（键 "模块uid:端口"）压成纯数据。
static func _capture_overrides(a) -> Array:
	var out: Array = []
	for k in a.signal_overrides.keys():
		var e: Dictionary = a.signal_overrides[k]
		var src = e.get("module")
		if not is_instance_valid(src):
			continue
		var parts := String(k).split(":", true, 1)
		if parts.size() != 2:
			continue
		out.append({
			"uid": int(parts[0]),
			"src": int(src.uid),
			"port": parts[1],
			"sem": String(e.get("semantic", "")),
		})
	return out


## 客户端：把快照里的接线覆盖写进影子体（变了才写，否则每帧都在造字典）。
## 写进去之后，信号面板读到的就是服务端的真实接线，不是在客户端凭空猜的默认值。
static func _sync_overrides(game, body, ovs: Array) -> void:
	var sig := ""
	for o in ovs:
		sig += "%d<%d:%s/%s|" % [int(o["uid"]), int(o["src"]), String(o["port"]), String(o["sem"])]
	if String(body.get_meta("ov_sig", "")) == sig:
		return
	body.set_meta("ov_sig", sig)
	body.signal_overrides.clear()
	for o in ovs:
		var m = _find_module(game, body, int(o["uid"]))
		var src = _find_module(game, body, int(o["src"]))
		if m != null and src != null:
			body.set_signal_override(m, StringName(String(o["port"])), src,
				StringName(String(o["sem"])))


static func _find_module(game, body, uid: int):
	for m in body.modules:
		if int(m.uid) == uid:
			return m
	for a in game.assemblies:
		if is_instance_valid(a) and a != body:
			for m in a.modules:
				if int(m.uid) == uid:
					return m
	return null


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
			# 服务端有、本机还没有的实体（子弹 / 分裂碎片 / 后续增援）：
			# 用快照里的 def id + 局部变换就地烘一个**只显示不模拟**的影子体。
			body = _spawn_proxy(game, e)
			if body == null:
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
			# 玩家显式开关回灌：客户端面板不落笔（写路径是命令），这里的真值
			# 只来自服务端；没有这个字段的旧快照不动它
			if sm.has("h"):
				body.set_module_halted(int(sm["uid"]), bool(sm["h"]))
		# 接线也同步：信号面板 / 蒙皮状态看的是服务器那棵树，不是本地默认值
		_sync_overrides(game, body, e.get("ov", []))
		# 客户端这些刚体不跑自己的 `_process`，没人替它们申请重绘；
		# 不主动排队就会出现"节点在、位姿也对、画布还是空的"（影子体尤其明显）。
		body.queue_redraw()
	# 快照里没有的实体 = 服务端已经销毁（打爆 / 分裂掉 / 子弹消失）：客户端隐藏它。
	# 不 node_free：id 是创建顺序号，删掉以后再出现同 id 就接不上了。
	for a in game.assemblies:
		if not is_instance_valid(a):
			continue
		if not seen.has(int(a.net_id)) and a.visible:
			a.visible = false


## 客户端就地建一个"影子体"：只用来显示，不参与任何模拟。
## 建不出来（模块 id 没登记）返回 null，由调用方记进 `unknown`。
static func _spawn_proxy(game, e: Dictionary):
	if game == null or game.bake == null:
		return null
	var specs: Array = []
	# 服务端那套 uid 必须原样搬过来：hp/state 是按 uid 回写的，命令里的 uid 也要对得上
	var uids: Array = []
	for sm in e.get("modules", []):
		var d = DefRegistry.make_or_fallback(StringName(String(sm.get("def", ""))))
		if d == null:
			continue
		specs.append({"def": d, "xform": sm.get("xf", Transform2D.IDENTITY)})
		uids.append(int(sm.get("uid", -1)))
	if specs.is_empty():
		return null
	var asm = game.bake.spawn_component(specs)
	if asm == null or not is_instance_valid(asm):
		return null
	# 客户端自己烘出来的刚体不能用本地序号：它代表的是服务端那个实体
	asm.net_id = int(e["id"])
	# 核心 = 第一块模块（`_make_player_assembly` 也是这么定的）。
	# 面板/信号树要靠它认"这棵树属于谁"，空着的话客户端面板永远是空的。
	asm.controller_module = asm.modules[0]
	for i in mini(asm.modules.size(), uids.size()):
		if int(uids[i]) >= 0:
			asm.modules[i].uid = int(uids[i])
	# `spawn_component` 只建节点，不广播 assembly_spawned；客户端要自己登记，
	# 否则下一帧还是认不出它，于是每帧都重建一遍。
	if not game.assemblies.has(asm):
		game.assemblies.append(asm)
	asm.controlled = false
	asm.freeze = true
	# 影子体不参与碰撞：客户端不结算任何物理，留着碰撞只会让两套世界互相干扰
	asm.collision_layer = 0
	asm.collision_mask = 0
	# 刚建出来的节点先画一次：影子体没有 `_process`，不主动重绘可能停在空白帧上。
	# 用 deferred：`bake()` 里的模块装配可能还没落定，太早画会画出一张空画布。
	asm.visible = true
	asm.call_deferred("queue_redraw")
	spawned += 1
	return asm
