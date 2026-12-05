class_name ArtifactModule
extends RefCounted

## 模块实例（运行时）。模块不是节点：它没有本体变换，
## local_xform 是"相对所属装配体原点"的位置，真正移动的是 AssemblyBody。
## 打散/重组只改 local_xform 与归属，模块对象本身存活。

var uid := 0
var def: ModuleDef
var local_xform := Transform2D.IDENTITY
var state := Types.State.ACTIVE
var hp := 0.0
## 残骸耐久（第二段血量），功能血量归零后才开始扣
var wreck_hp := 0.0
var faction := Types.Faction.NEUTRAL
var assembly = null
## 控制归属：null = 听所在装配体的 `controller_module`（默认，行为与以前完全一致）。
## 强制对接进来的敌方模块，owner 指向**它自己的那个核心**——它被焊在你的车上，
## 但你的油门/扳机不属于它，所以整组"不受控"。核心被禁用或被打掉之后，
## `AssemblyBody.owns_module()` 自动把它算回本车，不需要再写一次归属。
var owner = null
## 逻辑父指针（§16 唯一事实源，F4）：非核心指向它的逻辑父模块；核心为 null（无父）。
## 根判断 = is_core（核心即根）；无主游离体 = 非核心且 connected_by == null。
## 归属 / 导电 / 子树一律从这里上溯现算，不另存派生状态。
## 核心不自引用（RefCounted 自引用会泄漏）；`owner` 是旧字段，落地后删除。
var connected_by = null
## 连接图（邻接表）。对接时建立，只有模块被彻底打没才断开；
## 它是"割点"玩法的依据：打掉枢纽模块，分量会沿连接图分裂成几块。
var links: Array = []
## 模块实例的私有状态（冷却、开关、锁定目标等）。
## 能力对象挂在 ModuleDef 上、def 可以复用，所以任何"跟着这个模块走"的量
## 都必须存在这里，不能存在能力对象里，否则两个模块实例会串成一份。
var state_data: Dictionary = {}
## 端口的运行时语义/形态。generic 口在绑定源之前是未定型，绑定后继承源的语义与形态，
## 断链/换源时再退回 generic。这是**运行时状态**，绝不写回 ModuleDef——
## 定义可以被多个模块实例共享，写回去会串成一份。
var live_ports: Dictionary = {}
## 信号干扰（EMP）：0..1 的"干扰条"。没打满不生效，满条即 offline；
## 停火一段时间后按速率回落，归零才恢复。它是**临时**状态，不改 `state`——
## 所以残骸判定、割点分裂、配对关系这些结构性逻辑完全不受它影响。
var jam := 0.0
## 干扰条回落前的静默时间（秒）与回落速率（条/秒）
var jam_hold := 0.6
var jam_decay := 0.45
var _jam_quiet := 0.0
## 打满之后是否处于"停机"状态：**置位在打满那一刻，清位在干扰条归零那一刻**。
## 不能只看 `jam < 1.0`——那样一开始回落就立刻恢复，停机只持续静默期（0.6 秒），
## 与"干扰条降回 0 才恢复连接"这条规则不符。
var _jam_offline := false


## 打一发干扰：累加干扰条并重置静默计时（持续受击时不会回落）。
## 免疫是模块定义上的属性，在这里统一拦掉——不需要每个调用点各判一次。
func add_jam(x: float) -> void:
	if def.emp_immune or jam >= 1.0:
		return
	jam = minf(1.0, jam + x)
	if jam >= 1.0:
		_jam_offline = true
	_jam_quiet = jam_hold


## 每个物理帧推进一次干扰条。没受过干扰的模块不进这段逻辑。
func tick_jam(delta: float) -> void:
	if jam <= 0.0:
		_jam_offline = false
		return
	if _jam_quiet > 0.0:
		_jam_quiet = maxf(0.0, _jam_quiet - delta)
		return
	jam = maxf(0.0, jam - jam_decay * delta)
	if jam <= 0.0:
		_jam_offline = false


func _init(p_def: ModuleDef, p_uid: int) -> void:
	def = p_def
	uid = p_uid
	hp = p_def.hp
	wreck_hp = p_def.hp_wreck if p_def.hp_wreck > 0.0 else p_def.hp * 2.0


## 读私有状态，没有就用给定的默认值。
func get_state(key: StringName, fallback = null):
	return state_data.get(key, fallback)


func set_state(key: StringName, value) -> void:
	state_data[key] = value


func is_active() -> bool:
	return state == Types.State.ACTIVE and not _jam_offline


## 结构上是否活着：只认 state，**不认干扰条**。
## 配对判定、"有没有核"这类结构性语义必须走它——否则一次 EMP 就会把配对关系拆掉，
## 而干扰只是暂时的，关系不该被临时状态改写。
func is_live() -> bool:
	return state == Types.State.ACTIVE


func is_wreck() -> bool:
	return state == Types.State.WRECK


func has_active_core() -> bool:
	return def.is_core and is_live()


func centroid_local() -> Vector2:
	return local_xform * AssemblyBody.polygon_centroid(def.polygon)


## 端口的运行时语义（没有运行时覆盖时回落到定义里的那个）。
func live_semantic(port_id: StringName, fallback: StringName) -> StringName:
	var e = live_ports.get(port_id)
	return e["semantic"] if e != null else fallback


## 端口的运行时形态（level / point / pulse）。
func live_shape(port_id: StringName, fallback: StringName) -> StringName:
	var e = live_ports.get(port_id)
	return e["shape"] if e != null else fallback


func set_live_port(port_id: StringName, semantic: StringName, shape: StringName) -> void:
	live_ports[port_id] = {"semantic": semantic, "shape": shape}


func clear_live_port(port_id: StringName) -> void:
	live_ports.erase(port_id)
