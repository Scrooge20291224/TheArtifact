extends RefCounted

## 世界快照编解码（NETPLAY L4 最小版）。一帧 = 场上所有装配体的位姿 + 逐模块血量。
##
## 布局：小端
##   [0..1]   魔数 'A' 'S'
##   [2]      版本
##   [3..6]   tick（u32）
##   [7..8]   实体数（u16）
##   每个实体：
##     id(u16)  pos.x(f32) pos.y(f32)  rot(f32)  vel.x(f32) vel.y(f32)  模块数(u8)
##     每个模块：uid(u32)  hp(f32)  state(u8)
##
## 刻意**不带**的东西：形状、颜色、能力、AI 表——那些两端读同一份关卡内容就能重建。
## 快照只传"变了的东西"，实体 id 由创建顺序决定（见 AssemblyBody.net_id）。

const MAGIC_A := 65
const MAGIC_S := 83
const VERSION := 1
## 一帧最多这么多实体：UDP 单个数据报有上限，超了会被拆包/丢弃。
## 现阶段的关卡远达不到；真到了就该做视野裁剪或分片。
const MAX_ENTITIES := 200


static func encode(snap: Dictionary, tick: int) -> PackedByteArray:
	var bodies: Array = snap.get("bodies", [])
	var n: int = mini(bodies.size(), MAX_ENTITIES)
	var sp := StreamPeerBuffer.new()
	sp.put_8(MAGIC_A)
	sp.put_8(MAGIC_S)
	sp.put_8(VERSION)
	sp.put_u32(tick & 0xFFFFFFFF)
	sp.put_u16(n)
	for i in n:
		var e: Dictionary = bodies[i]
		sp.put_u16(int(e["id"]) & 0xFFFF)
		var pos: Vector2 = e["pos"]
		var vel: Vector2 = e["vel"]
		sp.put_float(pos.x)
		sp.put_float(pos.y)
		sp.put_float(float(e["rot"]))
		sp.put_float(vel.x)
		sp.put_float(vel.y)
		var mods: Array = e["modules"]
		sp.put_8(mods.size() & 0xFF)
		for m in mods:
			sp.put_u32(int(m["uid"]))
			sp.put_float(float(m["hp"]))
			sp.put_8(int(m["state"]) & 0xFF)
	return sp.data_array


## 解包，返回 {ok, tick, bodies}。坏包 ok=false（bodies 为空），调用方丢掉即可。
static func decode(buf: PackedByteArray) -> Dictionary:
	var bad := {"ok": false, "tick": -1, "bodies": []}
	if buf.size() < 9:
		return bad
	var sp := StreamPeerBuffer.new()
	sp.data_array = buf
	if sp.get_8() != MAGIC_A or sp.get_8() != MAGIC_S:
		return bad
	if sp.get_8() != VERSION:
		return bad
	var tick := int(sp.get_u32())
	var n := int(sp.get_u16())
	var bodies: Array = []
	for i in n:
		# 包被截断就地停：已经解出来的部分照样能用（下一帧会补全）
		if sp.get_available_bytes() < 23:
			break
		var e := {}
		e["id"] = int(sp.get_u16())
		var px := sp.get_float()
		var py := sp.get_float()
		var rot := sp.get_float()
		var vx := sp.get_float()
		var vy := sp.get_float()
		var nmods := int(sp.get_8())
		var mods: Array = []
		for j in nmods:
			if sp.get_available_bytes() < 9:
				break
			mods.append({"uid": int(sp.get_u32()), "hp": sp.get_float(), "state": int(sp.get_8())})
		e["pos"] = Vector2(px, py)
		e["rot"] = rot
		e["vel"] = Vector2(vx, vy)
		e["modules"] = mods
		# NaN 进物理 = 位置算爆、整块画面失效：只认有限值
		if not (is_finite(px) and is_finite(py) and is_finite(rot)):
			continue
		bodies.append(e)
	return {"ok": true, "tick": tick, "bodies": bodies}
