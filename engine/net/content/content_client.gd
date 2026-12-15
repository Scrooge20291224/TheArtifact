extends Node

## 内容客户端（NETPLAY 第 4 步）：连房主的 TCP 内容通道，把这一关需要的内容补齐到本机内容目录。
##
## 流程：WELCOME(指纹+清单) → 差集 → 逐文件分块请求 → 先写 `.part` → 验大小 → 改名成正式文件。
##
## 三个"不"：
##   * **不另建目录**：落盘位置就是本机内容目录 `content/`（exe 同级，见 `ContentCache.root()`）。
##     补完它**就是本机内容**——不用挂会话根，下一次启动、自己开服发的都是这一份。
##   * **不重下**：本机已经是同尺寸的文件直接跳过；本机别处有同一份（大小相同）就直接拷过来，不占带宽。
##   * **不从头来**：半截文件（`.part`）留在盘上，下一次连同一个服务器从半截处接着要。
##
## 调试：发行版是 GUI 程序、没有控制台，`print` 看不到，所以每条都同时追加进
## exe 同级的 `log/content.log`（每次开始同步重写一份）。

## 进度：0..1 + 一句给人看的话
signal progress(ratio: float, text: String)
## 结束：ok=false 时 message 是原因；ok=true 时 dir 是内容目录
signal finished(ok: bool, dir: String, message: String)

const Protocol = preload("res://engine/net/content/content_protocol.gd")
const ContentCache = preload("res://engine/net/content/content_cache.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentManifest = preload("res://game/framework/content_manifest.gd")

const STATE_CONNECTING := 0
const STATE_SYNCING := 1
const STATE_DONE := 2
const STATE_FAILED := 3

## 多久没收到任何字节就判"服务器没了"。局域网 32KB 秒级传完，8 秒足够宽松。
const IDLE_TIMEOUT := 8.0

## 调试日志的位置（相对 exe 同级目录；源码运行时是 `user://log/`）
const LOG_DIR := "log"
const LOG_NAME := "content.log"

var server_ip := ""
var server_port := 0
var state := STATE_CONNECTING
var error := ""
## 统计：本次收了多少 / 总共多少 / 其中本机本来就有的多少
var bytes_rx := 0
var bytes_total := 0
var resumed_bytes := 0
## 内容目录（本机 `content/`）与指纹（拿到清单之后才有值）
var content_dir := ""
var fingerprint := ""
var entries: Array = []

var _tcp: StreamPeerTCP = null
var _buf := PackedByteArray()
var _todo: Array = []   # [{index, name, path, part, size, offset}]
var _cur := 0
var _idle := 0.0


func start(ip: String, port: int) -> void:
	server_ip = ip
	server_port = port
	_reset_log()
	_tcp = StreamPeerTCP.new()
	var err := _tcp.connect_to_host(ip, port)
	if err != OK:
		_fail("连接内容服务器 %s:%d 失败（%s）" % [ip, port, error_string(err)])
		return
	_say("[content] 连内容服务器 %s:%d" % [ip, port])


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
	# 指纹两端各算一次：算法不一致（或条目被截断）当场发现，别等目录对不上才查
	var mine := ContentManifest.fingerprint({"entries": entries})
	if mine != fingerprint:
		_fail("清单指纹对不上（服务器 %s / 本机 %s）" % [fingerprint, mine])
		return
	content_dir = ContentCache.root()
	bytes_total = 0
	for e in entries:
		bytes_total += int(e["size"])
	_say("[content] 内容目录 = %s" % ProjectSettings.globalize_path(content_dir))
	_say("[content] 清单 = %s（%d 个文件 / %d 字节）" % [fingerprint, entries.size(), bytes_total])
	_todo = []
	for i in entries.size():
		var e: Dictionary = entries[i]
		var rel := String(e["name"])
		var want := int(e["size"])
		var path := content_dir.path_join(rel)
		var part := ContentCache.part_of(path)
		var have := ContentCache.file_size(path)
		if have == want:
			resumed_bytes += have  # 本机已经是这一份（上一次就下齐了，或本来就一样）
			_say("[content] 跳过     %s（本机已有 %d 字节）" % [rel, have])
			continue
		if have > want:
			# 同名覆盖：本机那份比服务器的新/长，说明这一局要的就是服务器那份
			ContentCache.discard(path)
			have = -1
		if have > 0:
			# 半截文件挪成 `.part` 接着要：已经收到的字节不白扔
			ContentCache.discard(part)
			DirAccess.rename_absolute(path, part)
		var phave := ContentCache.file_size(part)
		if phave >= want:
			ContentCache.discard(part)  # 比整份还长 → 坏文件，从头来
			phave = -1
		if phave <= 0:
			# 本机任意读根里已经有同一份（pck / 内容目录 / mod 目录）→ **一个字节都不动**：
			# 既不下载，也不复制。内容目录只装"本机原来没有的那几份"。
			if ContentResolver.size_of(rel) == want:
				resumed_bytes += want
				_say("[content] 已在本机 %s（%d 字节，来自 %s）" % [rel, want, ContentResolver.source_of(rel)])
				continue
			phave = 0
			# 为什么还是下载：把本机读根里那个文件的尺寸也打出来，省得猜
			_say("[content] 下载     %s（要 %d 字节；本机读到 %s）" % [rel, want, _where(rel)])
		elif phave > 0:
			_say("[content] 续传     %s（从 %d / %d 字节接着要）" % [rel, phave, want])
		resumed_bytes += phave
		_todo.append({"index": i, "name": rel, "path": path, "part": part, "size": want, "offset": phave})
	_cur = 0
	_say("[content] 本机已有 %d / %d 字节，还要下载 %d 个文件" % [resumed_bytes, bytes_total, _todo.size()])
	if _todo.is_empty():
		_complete()
		return
	state = STATE_SYNCING
	_request()


## 本机读根里这个文件的情况：从哪儿读、多大（哪儿都没有就写"哪儿都没有"）。
func _where(rel: String) -> String:
	var src := ContentResolver.source_of(rel)
	if src.is_empty():
		return "哪儿都没有"
	return "%s 的 %d 字节" % [src, ContentResolver.size_of(rel)]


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
	if not ContentCache.write_at(String(it["part"]), int(c["offset"]), data):
		_fail("写盘失败：%s" % String(it["part"]))
		return
	bytes_rx += data.size()
	if bool(c["last"]):
		# 收完先验大小，再从 `.part` 改名：内容目录是读根，绝不让半截 JSON 露出去
		var got := ContentCache.file_size(String(it["part"]))
		if got != int(it["size"]):
			_fail("%s 收完大小不对（%d / %d）" % [String(it["path"]), got, int(it["size"])])
			return
		if not ContentCache.commit(String(it["part"]), String(it["path"])):
			_fail("改名失败：%s" % String(it["path"]))
			return
		_say("[content] 收到     %s（%d 字节）" % [String(it["name"]), int(it["size"])])
		_cur += 1
	else:
		it["offset"] = int(c["offset"]) + data.size()
	_emit_progress()
	_request()


func _complete() -> void:
	state = STATE_DONE
	_emit_progress()
	_say("[content] 同步完成 · %d 个文件 · 网络收 %d 字节 · 本机已有 %d 字节 · 内容目录 %s" % [
		entries.size(), bytes_rx, resumed_bytes, ProjectSettings.globalize_path(content_dir)])
	_say("[content] 日志文件 %s" % ProjectSettings.globalize_path(_log_path()))
	finished.emit(true, content_dir, "")


func _fail(why: String) -> void:
	if state >= STATE_DONE:
		return
	state = STATE_FAILED
	error = why
	_say("[content] 同步失败：%s" % why)
	finished.emit(false, content_dir, why)


func _emit_progress() -> void:
	var done := resumed_bytes + bytes_rx
	var ratio := 1.0
	if bytes_total > 0:
		ratio = clampf(float(done) / float(bytes_total), 0.0, 1.0)
	progress.emit(ratio, "内容 %d / %d KB" % [done / 1024, bytes_total / 1024])


# ---------------------------------------------------------------- 落文件的日志

## 日志路径：发行版在 exe 同级 `log/content.log`，源码运行在 `user://log/content.log`
##（那时 exe 是引擎本身，不该往里写）。
func _log_path() -> String:
	var base := "user://"
	if not OS.has_feature("editor"):
		var exe := OS.get_executable_path()
		if not exe.is_empty():
			base = exe.get_base_dir() + "/"
	return base + LOG_DIR + "/" + LOG_NAME


func _reset_log() -> void:
	var path := _log_path()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.close()


## 同时打控制台和文件：没有控制台的发行版只能看文件。
func _say(text: String) -> void:
	print(text)
	var path := _log_path()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE if not FileAccess.file_exists(path) else FileAccess.READ_WRITE)
	if f == null:
		return
	f.seek_end()
	f.store_line(text)
	f.close()
