extends RefCounted

## 世界快照编解码（NETPLAY L4）。一帧 = 场上所有装配体的位姿 + 逐模块血量与几何信息。
##
## 布局：小端
##   [0..1]   魔数 'A' 'S'
##   [2]      版本（2：模块带上 def id 与局部变换，客户端才能就地建出实体）
##   [3..6]   tick（u32）
##   [7..8]   实体数（u16）
##   每个实体：
##     id(u16)  pos.x pos.y  rot  vel.x vel.y（全是 f32）  模块数(u16)
##     每个模块：
##       uid(u32)  hp(f32)  state(u8)
##       局部变换 x.x x.y y.x y.y o.x o.y（6 × f32）
##       def id 长度(u8) + UTF-8 字节（≤ 24）
##       halted(u8)：玩家显式开关（⏻）的服务端真值，客户端面板据此显示
##
## 为什么带 def id：客户端不跑内容推进，服务端运行时才生成的实体（子弹、分裂碎片、
## 增援）在客户端**根本不存在**。给它 id + 局部变换，客户端就能用同一份模块定义
## 现场烘一个只显示不模拟的影子体。
##
## 刻意**不带**的：形状/颜色/能力/AI 表——那些由 `def id` 在两端各自查表得到。

const MAGIC_A := 65
const MAGIC_S := 83
## 3：末尾追加快照型特效表（爆炸圈 / 激光束）
## 4：每个实体后面追加"输入槽接线覆盖"表——客户端面板要看的是**服务端真实接线**
## 5：每个模块末尾追加 halted(u8)——模块开关（⏻）是命令执行后的服务端真值
## 6：模块数 u8→u16——规则面板允许模块数上限 10000，u8 的 255 会**静默截断**
##    大车的模块表（编解码各丢各的半张清单，还不报错）
const VERSION := 6
## 一帧最多这么多实体：UDP 单个数据报有上限，超了会被拆包/丢弃。
const MAX_ENTITIES := 200
const MAX_DEF_LEN := 24
const MAX_EFFECTS := 64
## 每个实体最多带这么多条接线覆盖（概念示例关实际只有 1~2 条）
const MAX_OVERRIDES := 8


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
		var pos: Vector2 = e["pos"]
		var vel: Vector2 = e["vel"]
		sp.put_u16(int(e["id"]) & 0xFFFF)
		sp.put_float(pos.x)
		sp.put_float(pos.y)
		sp.put_float(float(e["rot"]))
		sp.put_float(vel.x)
		sp.put_float(vel.y)
		var mods: Array = e["modules"]
		sp.put_u16(mods.size())
		for m in mods:
			sp.put_u32(int(m["uid"]))
			sp.put_float(float(m["hp"]))
			sp.put_8(int(m["state"]) & 0xFF)
			var xf: Transform2D = m.get("xf", Transform2D.IDENTITY)
			sp.put_float(xf.x.x)
			sp.put_float(xf.x.y)
			sp.put_float(xf.y.x)
			sp.put_float(xf.y.y)
			sp.put_float(xf.origin.x)
			sp.put_float(xf.origin.y)
			var raw: PackedByteArray = String(m.get("def", "")).to_utf8_buffer()
			var len: int = mini(raw.size(), MAX_DEF_LEN)
			sp.put_8(len)
			if len > 0:
				sp.put_data(raw.slice(0, len))
			sp.put_8(1 if bool(m.get("h", false)) else 0)
		# 接线覆盖：客户端要显示"这块模块的哪个输入口被哪块模块接管"，
		# 而接线只存在于服务器（信号图不是可推导数据），只能随快照带下去
		var ovs: Array = e.get("ov", [])
		var nov: int = mini(ovs.size(), MAX_OVERRIDES)
		sp.put_8(nov & 0xFF)
		for k in nov:
			var o: Dictionary = ovs[k]
			sp.put_u32(int(o["uid"]) & 0xFFFFFFFF)
			sp.put_u32(int(o["src"]) & 0xFFFFFFFF)
			var pb: PackedByteArray = String(o.get("port", "")).to_utf8_buffer()
			var plen: int = mini(pb.size(), 16)
			sp.put_8(plen)
			if plen > 0:
				sp.put_data(pb.slice(0, plen))
			var sb: PackedByteArray = String(o.get("sem", "")).to_utf8_buffer()
			var slen: int = mini(sb.size(), 16)
			sp.put_8(slen)
			if slen > 0:
				sp.put_data(sb.slice(0, slen))
	# 特效表：只带服务端判定为"全局可见"的那些（见 net/fx.gd）
	var fx: Array = snap.get("effects", [])
	var nf: int = mini(fx.size(), MAX_EFFECTS)
	sp.put_u16(nf)
	for i in nf:
		var e: Dictionary = fx[i]
		sp.put_u32(int(e["key"]) & 0xFFFFFFFF)
		sp.put_8(int(e["kind"]) & 0xFF)
		var pos: Vector2 = e["pos"]
		var size: Vector2 = e["size"]
		var c: Color = e["color"]
		sp.put_float(pos.x)
		sp.put_float(pos.y)
		sp.put_float(float(e["rot"]))
		sp.put_float(float(e["radius"]))
		sp.put_float(size.x)
		sp.put_float(size.y)
		sp.put_8(int(clampf(c.r, 0.0, 1.0) * 255.0))
		sp.put_8(int(clampf(c.g, 0.0, 1.0) * 255.0))
		sp.put_8(int(clampf(c.b, 0.0, 1.0) * 255.0))
		sp.put_8(int(clampf(c.a, 0.0, 1.0) * 255.0))
		sp.put_u16(int(clampf(float(e["ttl"]), 0.0, 3.0) * 1000.0))
	return sp.data_array


## 解包，返回 {ok, tick, bodies}。坏包 ok=false（bodies 为空），调用方丢掉即可。
static func decode(buf: PackedByteArray) -> Dictionary:
	var bad := {"ok": false, "tick": -1, "bodies": [], "effects": []}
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
		if sp.get_available_bytes() < 24:
			break
		var e := {}
		e["id"] = int(sp.get_u16())
		var px := sp.get_float()
		var py := sp.get_float()
		var rot := sp.get_float()
		var vx := sp.get_float()
		var vy := sp.get_float()
		var nmods := int(sp.get_u16())
		var mods: Array = []
		for j in nmods:
			# 最少 35 字节：uid4 + hp4 + state1 + 变换24 + def长1 + halted1
			if sp.get_available_bytes() < 35:
				break
			var sm := {}
			sm["uid"] = int(sp.get_u32())
			sm["hp"] = sp.get_float()
			sm["state"] = int(sp.get_8())
			var x0 := sp.get_float()
			var x1 := sp.get_float()
			var y0 := sp.get_float()
			var y1 := sp.get_float()
			var ox := sp.get_float()
			var oy := sp.get_float()
			sm["xf"] = Transform2D(Vector2(x0, x1), Vector2(y0, y1), Vector2(ox, oy))
			var dlen := int(sp.get_8())
			if dlen > 0 and sp.get_available_bytes() >= dlen:
				var r = sp.get_data(dlen)
				sm["def"] = (r[1] as PackedByteArray).get_string_from_utf8()
			else:
				sm["def"] = ""
			sm["h"] = int(sp.get_8()) == 1
			mods.append(sm)
		# 接线覆盖表（v4；缺省 / 截断都当"没有覆盖"，不影响位姿与血量）
		var ovs: Array = []
		if sp.get_available_bytes() >= 1:
			var nov := int(sp.get_8())
			for j in nov:
				if sp.get_available_bytes() < 10:
					break
				var o := {}
				o["uid"] = int(sp.get_u32())
				o["src"] = int(sp.get_u32())
				var plen := int(sp.get_8())
				if plen > 0 and sp.get_available_bytes() >= plen:
					var pr = sp.get_data(plen)
					o["port"] = (pr[1] as PackedByteArray).get_string_from_utf8()
				else:
					o["port"] = ""
				if sp.get_available_bytes() < 1:
					break
				var slen := int(sp.get_8())
				if slen > 0 and sp.get_available_bytes() >= slen:
					var sr = sp.get_data(slen)
					o["sem"] = (sr[1] as PackedByteArray).get_string_from_utf8()
				else:
					o["sem"] = ""
				ovs.append(o)
		e["ov"] = ovs
		e["pos"] = Vector2(px, py)
		e["rot"] = rot
		e["vel"] = Vector2(vx, vy)
		e["modules"] = mods
		# NaN 进物理 = 位置算爆、整块画面失效：只认有限值
		if not (is_finite(px) and is_finite(py) and is_finite(rot)):
			continue
		bodies.append(e)
	# 特效表（可缺省：只有实体没有特效时也合法）
	var effects: Array = []
	if sp.get_available_bytes() >= 2:
		var nf := int(sp.get_u16())
		for i in nf:
			if sp.get_available_bytes() < 32:
				break
			var fe := {}
			fe["key"] = int(sp.get_u32())
			fe["kind"] = int(sp.get_8())
			var fx := sp.get_float()
			var fy := sp.get_float()
			fe["pos"] = Vector2(fx, fy)
			fe["rot"] = sp.get_float()
			fe["radius"] = sp.get_float()
			fe["size"] = Vector2(sp.get_float(), sp.get_float())
			var r := sp.get_8()
			var g := sp.get_8()
			var b := sp.get_8()
			var a := sp.get_8()
			fe["color"] = Color8(r, g, b, a)
			fe["ttl"] = float(sp.get_u16()) / 1000.0
			if is_finite(fx) and is_finite(fy):
				effects.append(fe)
	return {"ok": true, "tick": tick, "bodies": bodies, "effects": effects}
