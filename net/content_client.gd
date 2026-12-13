extends Node

## 内容客户端（NETPLAY 第 4 步）：连房主的 TCP 内容通道，把这一关需要的内容补齐到本地缓存。
##
## 流程：WELCOME(指纹+清单) → 差集 → 逐文件分块请求 → 边收边写盘 → 校验大小 → 写 manifest.json。
##
## 三个"不"：
##   * **不挂载**：这里只管把文件弄到 `user://cache/<指纹>/`；
##     要不要用它开这一局，由会话层决定（`ContentResolver.set_session_root`）。
##   * **不重下**：缓存里已经齐的文件直接跳过；本机正好有同一份（大小相同）就直接拷进缓存，不占带宽。
##   * **不从头来**：半截文件留在盘上，下一次连同一个服务器（指纹相同）从半截处接着要。

## 进度：0..1 + 一句给人看的话
signal progress(ratio: float, text: String)
## 结束：ok=false 时 message 是原因；ok=true 时 dir 是可直接挂载的缓存目录
signal finished(ok: bool, dir: String, message: String)

const Protocol = preload("res://net/content_protocol.gd")
const ContentCache = preload("res://net/content_cache.gd")
const ContentResolver = preload("res://content/content_resolver.gd")
const ContentManifest = preload("res://content/content_manifest.gd")

const STATE_CONNECTING := 0
const STATE_SYNCING := 1
const STATE_DONE := 2
const STATE_FAILED := 3

## 多久没收到任何字节就判"服务器没了"。局域网 32KB 秒级传完，8 秒足够宽松。
const IDLE_TIMEOUT := 8.0

var server_ip := ""
var server_port := 0
var state := STATE_CONNECTING
var error := ""
## 统计：本次收了多少 / 总共多少 / 其中缓存里本来就有多少（续传量）
var bytes_rx := 0
var bytes_total := 0
var resumed_bytes := 0
## 缓存目录与指纹（拿到清单之后才有值）
var cache_dir := ""
var fingerprint := ""
var entries: Array = []

var _tcp: StreamPeerTCP = null
var _buf := PackedByteArray()
var _todo: Array = []   # [{index, path, size, offset}]
var _cur := 0
var _idle := 0.0


func start(ip: String, port: int) -> void:
	server_ip = ip
	server_port = port
	_tcp = StreamPeerTCP.new()
	var err := _tcp.connect_to_host(ip, port)
	if err != OK:
		_fail("连接内容服务器 %s:%d 失败（%s）" % [ip, port, error_string(err)])
		return
	print("[content] 连内容服务器 %s:%d" % [ip, port])


func stop() -> void:
	if _tcp != null:
		_tcp.disconnect_from_host()
		_tcp = null


func _process(delta: float) -> void:
	if state >= STATE_DONE or _tcp == null:
		return
	_tcp.poll()
	var st := _tcp.get_status()
	if st == StreamPeerTCP.STATUS_ERROR or st == StreamPeerTCP.STATUS_NONE:
		_fail("内容通道断开")
		return
	if st == StreamPeerTCP.STATUS_CONNECTED:
		var avail := int(_tcp.get_available_bytes())
		if avail > 0:
			var got := _tcp.get_partial_data(avail)
			if int(got[0]) == OK:
				var chunk_bytes: PackedByteArray = got[1]
				if chunk_bytes.size() > 0:
					_buf.append_array(chunk_bytes)
					_idle = 0.0
					_read()
	_idle += delta
	if _idle > IDLE_TIMEOUT:
		_fail("等服务器 %.0f 秒没有数据" % IDLE_TIMEOUT)


func _read() -> void:
	var r := Protocol.take(_buf)
	_buf = r["rest"]
	for msg in r["messages"]:
		match int(msg["type"]):
			Protocol.T_WELCOME:
				_plan(Protocol.decode_welcome(msg["body"]))
			Protocol.T_CHUNK:
				_on_chunk(Protocol.decode_chunk(msg["body"]))
			Protocol.T_ERROR:
				var e := Protocol.decode_error(msg["body"])
				_fail("服务器说：%s" % String(e.get("message", "出错")))
			_:
				pass


# ---------------------------------------------------------------- 清单与差集

func _plan(w: Dictionary) -> void:
	if not w.get("ok", false):
		_fail("清单解析失败")
		return
	if state != STATE_CONNECTING:
		return
	entries = w["entries"]
	fingerprint = String(w["fingerprint"])
	# 指纹两端各算一次：算法不一致（或条目被截断）当场发现，别等缓存目录对不上才查
	var mine := ContentManifest.fingerprint({"entries": entries})
	if mine != fingerprint:
		_fail("清单指纹对不上（服务器 %s / 本机 %s）" % [fingerprint, mine])
		return
	cache_dir = ContentCache.dir_for(fingerprint)
	bytes_total = 0
	for e in entries:
		bytes_total += int(e["size"])
	_todo = []
	for i in entries.size():
		var e: Dictionary = entries[i]
		var rel := String(e["name"])
		var want := int(e["size"])
		var path := cache_dir.path_join(rel)
		var have := ContentCache.file_size(path)
		if have == want:
			resumed_bytes += have  # 上次已经收齐，或者本机内容本来就一样
			continue
		if have > want:
			ContentCache.discard(path)  # 比服务器那份还长 → 坏缓存，从头来
			have = -1
		if have <= 0:
			if ContentResolver.size_of(rel) == want and ContentCache.copy_local(rel, path):
				resumed_bytes += want
				continue
			have = 0
		resumed_bytes += have
		_todo.append({"index": i, "path": path, "size": want, "offset": have})
	_cur = 0
	print("[content] 清单 %d 个文件 · %d 字节 · 缓存里有 %d 字节（%s）" % [
		entries.size(), bytes_total, resumed_bytes, cache_dir])
	if _todo.is_empty():
		_complete()
		return
	state = STATE_SYNCING
	_request()


func _request() -> void:
	if _cur >= _todo.size():
		_complete()
		return
	var it: Dictionary = _todo[_cur]
	_tcp.put_data(Protocol.request(int(it["index"]), int(it["offset"])))
	_emit_progress()


func _on_chunk(c: Dictionary) -> void:
	if not c.get("ok", false):
		_fail("分块解析失败")
		return
	if _cur >= _todo.size():
		_fail("多收到一块（清单已经发完）")
		return
	var it: Dictionary = _todo[_cur]
	if int(c["index"]) != int(it["index"]) or int(c["offset"]) != int(it["offset"]):
		_fail("分块与请求对不上（第 %d 个 @%d）" % [int(c["index"]), int(c["offset"])])
		return
	var data: PackedByteArray = c["data"]
	if not ContentCache.write_at(String(it["path"]), int(c["offset"]), data):
		_fail("写缓存失败：%s" % String(it["path"]))
		return
	bytes_rx += data.size()
	if bool(c["last"]):
		# 收完就当场验大小：长度不对说明链路或盘上有问题，别把坏文件挂进加载路径
		var got := ContentCache.file_size(String(it["path"]))
		if got != int(it["size"]):
			_fail("%s 收完大小不对（%d / %d）" % [String(it["path"]), got, int(it["size"])])
			return
		_cur += 1
	else:
		it["offset"] = int(c["offset"]) + data.size()
	_emit_progress()
	_request()


func _complete() -> void:
	if not ContentCache.write_manifest(cache_dir, fingerprint, entries):
		_fail("写 manifest.json 失败（%s）" % cache_dir)
		return
	state = STATE_DONE
	_emit_progress()
	print("[content] 内容同步完成 · %d 个文件 · 收 %d 字节 · 续传 %d 字节 · 缓存 %s" % [
		entries.size(), bytes_rx, resumed_bytes, cache_dir])
	finished.emit(true, cache_dir, "")


func _fail(why: String) -> void:
	if state >= STATE_DONE:
		return
	state = STATE_FAILED
	error = why
	print("[content] 内容同步失败：%s" % why)
	finished.emit(false, cache_dir, why)


func _emit_progress() -> void:
	var done := resumed_bytes + bytes_rx
	var ratio := 1.0
	if bytes_total > 0:
		ratio = clampf(float(done) / float(bytes_total), 0.0, 1.0)
	progress.emit(ratio, "内容 %d / %d KB" % [done / 1024, bytes_total / 1024])
