class_name VisionView
extends RefCounted

## 视野呈现（v0.0.5 view 层，DESIGN §19）。
##
## 职责边界：
##   - 算：`Perception.rings()` 给出**逐条射线的地表可见区间**，判据本体是
##     `Visibility`（视线全程不低于地形顶面）——玩家黑幕与 AI 索敌同一份结果，
##     不存在"玩家被蒙住、敌人全知"的两套口径，也没有 2D 墙表这种第二套遮挡；
##   - 画：全交给 `FogLayer`（按不可见区间拼环带），本类只灌数据；
##   - 暴露洞：同一套 `los_ok` 逐敌判定（车顶高出遮挡面 → 露头）。
##
## 与旧 6200 行 arena.gd 的区别：这里不读战役、不碰 HUD、不写玩家位姿，
## 只依赖 sim.nature / sim.get_children() / 玩家装配体，测试可单独实例化。

const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
const FogLayerScript = preload("res://engine/view/fog_layer.gd")
const DrawLayers = preload("res://engine/view/draw_layers.gd")
const AssemblyBodyScript = preload("res://engine/sim/body/assembly.gd")

## 正面最远视距（侧面/背面按 Perception 的方向性衰减）。
const VISION_RADIUS := 1500.0

var radius: float = VISION_RADIUS
## 调试开关：false = 全图可见（仅用于排查，不影响 AI 口径）。
var fog_enabled := true
var perception = null
var fog = null

var _host: Node2D = null
var _sim = null
var _fog_facing := Vector2.ZERO
var _fog_ready := false
var _fog_tick := 0
var _fog_div := 2
## 当前"露头"被抬到黑幕之上的目标 → 它原本的 z_index（不再露头时降回去）。
var _exposed := {}

## ---- rings 后台化（2026-12-29 帧率批）----
## rings() 单次 5-16ms（探针实测），行驶中 @15-30Hz 阻塞主线程 25-50% 帧预算。
## 挪 WorkerThreadPool：主帧只提交与收割，黑幕晚约一帧跟随眼位（固有语义）。
## 线程安全依据：rings 的全部输入在运行期是只读静态的——层列表/layer.area/
## 顶点烘焙表整局不变（add/remove/area 赋值只在加载期），墙砖结构不增不减
## （塌砖 = blocker 释放 + is_instance_valid 判洞），唯一动态量是墙 hp 的
## float 读——任务最多读到塌墙前一帧的墙高，黑幕晚一帧反映，可接受。
var _task_id: int = -1
var _task_pending := false
var _task_result := {}
var _task_us := 0.0
## 任务对应的眼位/朝向：结果必须配提交时的眼位套用（阴影跟着那一次眼位画），
## 不能拿最新意图冒充——否则旧阴影会标在新眼位上，视觉错位。
var _task_eye := Vector2.ZERO
var _task_facing := Vector2.ZERO
## 任务对应的环半径：结果必须配提交时的半径回灌（雷达射程 = 它 ×2）
var _task_radius := 0.0


func setup(host: Node2D, sim) -> void:
	_host = host
	_sim = sim
	perception = PerceptionScript.new()
	perception.nature = sim.nature
	fog = FogLayerScript.new()
	host.add_child(fog)


## 场景退出（arena_view._exit_tree）：任务还挂着必须等完，否则任务回调
## 作用于已释放对象会报脚本错误。阻塞等待即可——任务只有几 ms。
func shutdown() -> void:
	if _task_pending:
		WorkerThreadPool.wait_for_task_completion(_task_id)
		_task_pending = false


func update(delta: float, zoom: float) -> void:
	if fog == null or perception == null or _sim == null:
		return
	var car = _sim.player_assembly
	if not fog_enabled or not is_instance_valid(car):
		fog.enabled = false
		fog.queue_redraw()
		_fog_ready = false
		# 黑幕关掉时在跑的后台任务照等完再丢结果（防回调打在已释放对象上）。
		shutdown()
		# 黑幕关掉后所有目标都正常可见，露头层要收回来。
		for other in _exposed.keys():
			if is_instance_valid(other):
				other.z_index = int(_exposed[other])
		_exposed.clear()
		return
	# 自适应预算：视野算得慢就降频（30→20→15Hz），算得快恢复 30Hz。
	_fog_tick += 1
	# 收割不进门控：任务解算完成就套用，别让刷新节拍白等一帧。
	if _task_pending and WorkerThreadPool.is_task_completed(_task_id):
		WorkerThreadPool.wait_for_task_completion(_task_id)
		_task_pending = false
		# 阴影跟着提交时的眼位画——results 与 _task_eye 是同一次解算的一对。
		fog.eye = _task_eye
		fog.dirs = _task_result["dirs"]
		fog.reach = _task_result["reach"]
		fog.spans = _task_result["spans"]
		# 视野环初值回灌 sim（2026-12-31 用户定案）：雷达回波的遮挡判定复用
		# 这份黑幕环结果，不各自重扫。收割点本来就在主线程，回灌零成本。
		if _sim != null and is_instance_valid(_sim) and _sim.get("vision_ring") != null:
			_sim.vision_ring.feed(_task_eye, _task_radius,
				_task_result["dirs"], _task_result["spans"])
		# 节拍量的是后台耗时：算得快恢复 30Hz、慢则降到 15Hz——黑幕本身
		# 不需要超频，节拍只影响跟随延迟与刷新密度。
		_fog_div = 2 if _task_us < 2500.0 else (3 if _task_us < 4000.0 else 4)
		_apply_exposure(car, _task_eye, TerrainRulesScript.chassis_eye(car.chassis))
		_fog_facing = _task_facing
		_fog_ready = true
		fog.queue_redraw()
	if _fog_ready and _fog_tick % _fog_div != 0:
		fog.enabled = true
		return
	var eye: Vector2 = car.global_transform * car.center_of_mass
	var facing: Vector2 = car.get_control_forward()
	var moved: bool = not _fog_ready or fog.eye.distance_to(eye) > 0.75
	var turned: bool = not _fog_ready or _fog_facing.angle_to(facing) > 0.012
	if moved or turned:
		# 任务闲着就提交；忙着不重提——收割后下一帧 moved 判定自然续上。
		if not _task_pending:
			_submit_rings(eye, facing, car)
	# 涂黑范围必须盖满整屏：镜头拉远时屏幕半对角会超出视野圆，
	# 不盖满就会在黑幕边缘露出"视距外"的地形。
	var half_diag: float = (_host.get_viewport_rect().size * 0.5).length()
	fog.radius = maxf(radius * 1.02, half_diag / maxf(zoom, 0.01) + 64.0)
	fog.enabled = true


## 提交一轮 rings 后台解算（调用方保证当前无在跑任务）。
func _submit_rings(eye: Vector2, facing: Vector2, car) -> void:
	_task_eye = eye
	_task_facing = facing
	_task_radius = radius
	_task_pending = true
	_task_id = WorkerThreadPool.add_task(_rings_job.bind(
		eye, facing, TerrainRulesScript.chassis_eye(car.chassis)))


## 任务体（WorkerThreadPool 线程执行）：只读 perception 与 nature 的静态输入，
## 结果写到成员由主线程收割（见 update 处的线程安全依据）。
func _rings_job(eye: Vector2, facing: Vector2, player_eye: float) -> void:
	var t0 := Time.get_ticks_usec()
	_task_result = perception.rings(eye, radius, facing, 0.2, 1.5, player_eye)
	_task_us = float(Time.get_ticks_usec() - t0)


## 暴露：车心在阴影里、但车顶高出遮挡面被看见的敌车——**直接把它画在黑幕之上**。
## 2026-12-23 用户定：LOS 只决定"看不看得见"（到它的射线会不会被更高的东西挡住），
## 被看见之后的绘制就是把那个 Artifact 放到黑幕上面显示——比在黑幕上挖洞省事，
## 也天然钉在目标身上（挖洞的位置/形状都要另算，还会随眼位漂）。
## 判据仍是同一个 `los_ok`（目标眼高 = 对方底盘车顶），所以"太高自然暴露"
## 和 AI 索敌是同一条线。
func _apply_exposure(car, eye: Vector2, player_eye: float) -> void:
	var keep := {}
	var iff: int = car.own_iff()
	for other in AssemblyBodyScript._all_bodies:
		if other == car or not is_instance_valid(other) or other.is_ballistic:
			continue
		if not other.controlled or not other.is_hostile_to(iff):
			continue
		var p: Vector2 = other.global_transform * other.center_of_mass
		# 半径之外看不见，不必再算 LOS（距离衰减那层由黑幕本身表达）。
		if eye.distance_to(p) > radius:
			continue
		if VisibilityScript.los_ok(perception.nature, eye, p, player_eye,
				TerrainRulesScript.chassis_eye(other.chassis)):
			if not _exposed.has(other):
				_exposed[other] = other.z_index
			other.z_index = DrawLayers.EXPOSE
			keep[other] = true
	# 这一帧不再露头的，降回它原来的层。
	for other in _exposed.keys():
		if keep.has(other):
			continue
		if is_instance_valid(other):
			other.z_index = int(_exposed[other])
		_exposed.erase(other)
