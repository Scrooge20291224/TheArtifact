extends Node

## 战斗音效（内容层，DESIGN §18）：只**订阅引擎事件**，不改任何机制。
##
## 五类：开火（轻/重）、命中、爆炸、引擎循环。
## 素材是 `tools/art/gen_assets.py` 合成的 wav，随时能换成真录音，接口不变。
##
## 用**播放器池**而不是每次开火新建节点：主炮 0.14 秒一发、霰弹一次好几颗，
## 事件频率远高于音效时长，不池化会在开火时抖。
## 用 `AudioStreamPlayer2D` 是为了让声音自带距离衰减——远处炮台的枪声就该轻一点。

const FIRE_LIGHT := preload("res://assets/sfx/fire_light.wav")
const FIRE_HEAVY := preload("res://assets/sfx/fire_heavy.wav")
const IMPACT := preload("res://assets/sfx/impact.wav")
const EXPLOSION := preload("res://assets/sfx/explosion.wav")
const ENGINE := preload("res://assets/sfx/engine_loop.wav")

## 两次开火音效的最小间隔（秒）。霰弹一次打 5 颗，不合并就是爆音。
const FIRE_MIN_GAP := 0.045

var host = null
var _pool: Array = []
var _next := 0
var _engine: AudioStreamPlayer2D = null
var _elapsed := 0.0
var _last_fire := -100.0
## 建过的连接，退出时逐条拆掉：重开一局会新建一个 Sfx，不拆会越积越多
var _conns: Array = []


func setup(h) -> void:
	host = h
	for i in 8:
		var p := AudioStreamPlayer2D.new()
		p.max_distance = 1800.0
		p.attenuation = 1.4
		add_child(p)
		_pool.append(p)
	_engine = AudioStreamPlayer2D.new()
	_engine.max_distance = 900.0
	_engine.attenuation = 2.0
	# 复制一份再改循环点：直接改 preload 的共享资源会把它"锁"在内存里直到退出
	var loop: AudioStreamWAV = ENGINE.duplicate()
	loop.loop_mode = AudioStreamWAV.LOOP_FORWARD
	loop.loop_begin = 0
	loop.loop_end = loop.data.size() / 2
	_engine.stream = loop
	_engine.volume_db = -40.0
	add_child(_engine)
	_engine.play()
	_bind(&"bullet_requested", _on_bullet)
	_bind(&"assembly_destroyed", _on_assembly_destroyed)
	_bind(&"module_destroyed", _on_module_destroyed)


func _bind(sig: StringName, cb: Callable) -> void:
	host.bus.connect(sig, cb)
	_conns.append([sig, cb])


func _exit_tree() -> void:
	if _engine != null:
		_engine.stop()
	if host != null and is_instance_valid(host) and host.bus != null:
		for c in _conns:
			if host.bus.is_connected(c[0], c[1]):
				host.bus.disconnect(c[0], c[1])
	_conns.clear()


## 引擎声跟着油门走：油门越大越响、音调越高，怠速时压到几乎听不见。
func tick(delta: float, throttle: float) -> void:
	_elapsed += delta
	if _engine == null or not is_instance_valid(host.player_assembly):
		return
	_engine.global_position = host.player_assembly.global_position
	var t: float = clampf(absf(throttle), 0.0, 1.0)
	_engine.volume_db = lerpf(-34.0, -14.0, t)
	_engine.pitch_scale = lerpf(0.82, 1.22, t)


## 弹丸出膛：弹速快的算轻武器、慢的（榴弹/炮弹）算重武器。
## 这样不用给每把枪单独配声音，新增武器自动有合理的音色。
func _on_bullet(pos, _dir, speed, _def, _faction, _ignored, _v_altitude) -> void:
	if _elapsed - _last_fire < FIRE_MIN_GAP:
		return
	_last_fire = _elapsed
	_play(FIRE_HEAVY if speed <= 700.0 else FIRE_LIGHT, pos, -4.0)


func _on_assembly_destroyed(assembly) -> void:
	if not is_instance_valid(assembly):
		return
	_play(EXPLOSION, assembly.global_position, 0.0)


func _on_module_destroyed(module) -> void:
	if module == null or not is_instance_valid(module) or not is_instance_valid(module.assembly):
		return
	_play(IMPACT, module.assembly.global_position, -8.0)


func _play(stream: AudioStream, at: Vector2, volume_db: float) -> void:
	if _pool.is_empty():
		return
	var p: AudioStreamPlayer2D = _pool[_next]
	_next = (_next + 1) % _pool.size()
	p.stream = stream
	p.global_position = at
	p.volume_db = volume_db
	p.play()
