extends RefCounted

## 快照插值缓冲（NETPLAY L4）。
##
## 收到的快照**不立刻用**，而是排队，画面永远显示"延迟 DELAY_MS 的那一刻"。
## 这样两个快照之间总能插值：丢一两个包只是插值区间变长，
## 不会出现"停住不动再瞬移"。**绝不外推**——超过最新快照的时刻一律钳在最后一帧。
##
## 只缓存位姿与模块表，不缓存任何引擎对象。

## 延迟多久再显示。20Hz 快照 → 一帧 50ms，120ms ≈ 两帧半，够补一次丢包。
const DELAY_MS := 120
const MAX_FRAMES := 12

## 每帧：{t: 毫秒, bodies: {id: 解码出来的实体字典}}
var _frames: Array = []


func clear() -> void:
	_frames.clear()


func size() -> int:
	return _frames.size()


func push(snap: Dictionary, now_ms: int) -> void:
	var bodies := {}
	for e in snap.get("bodies", []):
		bodies[int(e["id"])] = e
	_frames.append({"t": now_ms, "bodies": bodies})
	while _frames.size() > MAX_FRAMES:
		_frames.pop_front()


## 取 now - DELAY_MS 那一刻的世界状态。返回 {bodies: [...]}（可直接喂 PuppetWorld.apply）。
## 缓冲还没攒够时返回最后一帧：宁可"直接落位"，也不返回空让客户端停在旧画面上。
func sample(now_ms: int, delay_ms := DELAY_MS) -> Dictionary:
	if _frames.is_empty():
		return {}
	var target := now_ms - delay_ms
	if target <= int(_frames[0]["t"]):
		return _flatten(_frames[0])
	if target >= int(_frames[-1]["t"]):
		return _flatten(_frames[-1])
	for i in range(_frames.size() - 1):
		var a: Dictionary = _frames[i]
		var b: Dictionary = _frames[i + 1]
		if target >= int(a["t"]) and target <= int(b["t"]):
			var span := float(int(b["t"]) - int(a["t"]))
			var k := 0.0 if span <= 0.001 else float(target - int(a["t"])) / span
			return _mix(a, b, k)
	return _flatten(_frames[-1])


## 两帧之间线性混合。只混合位置/朝向/速度，模块表取后一帧（血量是离散的，不该插值）。
func _mix(a: Dictionary, b: Dictionary, k: float) -> Dictionary:
	var out: Array = []
	var ba: Dictionary = a["bodies"]
	var bb: Dictionary = b["bodies"]
	for id in bb.keys():
		var eb: Dictionary = bb[id]
		var e := {
			"id": id,
			"pos": eb["pos"],
			"rot": eb["rot"],
			"vel": eb["vel"],
			"modules": eb["modules"],
			# 接线覆盖不是连续量，直接取后一帧。**不能漏**：
			# 漏了这一路，插值出来的每一帧都会被当成"没有接线"，
			# 客户端的信号面板就会一直显示旧接线（而车是按新接线开的）。
			"ov": eb.get("ov", []),
		}
		if ba.has(id):
			var ea: Dictionary = ba[id]
			e["pos"] = (ea["pos"] as Vector2).lerp(eb["pos"], k)
			e["rot"] = lerp_angle(float(ea["rot"]), float(eb["rot"]), k)
			e["vel"] = (ea["vel"] as Vector2).lerp(eb["vel"], k)
		out.append(e)
	# 只在旧帧里出现的实体：它在这两个快照之间被销毁了，按"这一帧还在"处理，
	# 下一帧就会从快照里消失（客户端据此隐藏，见 PuppetWorld.apply）
	for id in ba.keys():
		if not bb.has(id):
			out.append(ba[id])
	return {"bodies": out}


func _flatten(frame: Dictionary) -> Dictionary:
	var out: Array = []
	for id in frame["bodies"].keys():
		out.append(frame["bodies"][id])
	return {"bodies": out}
