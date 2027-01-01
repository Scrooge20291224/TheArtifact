class_name ArenaSim
extends Node2D

## 纯仿真宿主（v0.0.5 重构起点，REBUILD_MAP M0）。
##
## 职责边界（反向边教训第 5 条的正面回答）：
##   旧项目把宿主写成 6200 行的 arena.gd——引擎/内容/HUD/战役四层职责混在一起，
##   验收只能读它。新架构从这里开始拆：
##   - 本文件只实现 `level_loader` 的宿主契约（数据层对仿真层的最小依赖面），
##     加上仿真自身的驱动（装配体登记、EventBus 转发）；
##   - 不含 HUD、不含黑幕绘制、不含战役流程——表现层归 view/，战役层归 strategy/；
##   - 数据全部来自 content JSON（关卡/地图/模块/材质），本文件零硬编码内容。
##
## 宿主契约（level_loader 只读这些）：
##   bake            BakeService      烘焙服务（造模块/装配体）
##   assemblies      Array            活装配体清单
##   controllers     Array            输入控制器（人/AI 同构）
##   players         Players          槽位管理
##   player_assembly AssemblyBody     玩家装配体（可 null）
##   nature          NatureStack      地形高度/遮挡栈
##   nature_rects()  Array            墙矩形（感知用）
##   _add_wall(...)  NatureBlocker    loader 摆墙
##   _add_low_obstacle(...)           loader 摆矮障碍

const TypesScript = preload("res://engine/core/types.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const NatureStackScript = preload("res://engine/sim/world/nature_stack.gd")
const NatureBlockerScript = preload("res://engine/sim/world/nature_blocker.gd")
const WallRegionScript = preload("res://engine/sim/world/wall_region.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const PlayersScript = preload("res://engine/sim/input/players.gd")
const LevelLoaderScript = preload("res://game/prefabs/level_loader.gd")
## 规则服务：伤害结算与弹体生成。旧项目由 6200 行 arena.gd 手工接线，
## 重构后收进宿主构造——测试与 view 共用同一份，谁都不会漏接。
const LifecycleServiceScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const CombatServiceScript = preload("res://engine/sim/rules/combat_service.gd")

## 广播总线：系统互不持有引用，全部走这里。
var bus: EventBusScript
## 地形高度/遮挡栈（统一高度模型的唯一入口）。
var nature: NatureStackScript
## 烘焙服务：模块定义 → 物理刚体。
var bake: BakeServiceScript
## 活装配体清单（主循环逐帧驱动的实体集）。
var assemblies: Array = []
var controllers: Array = []
var players: PlayersScript
var player_assembly = null
## 伤害结算（模块三态 / 分裂 / 解体）与弹体生成服务。
var lifecycle = null
var combat = null
## 拔河场清单（0.0.6 `game.duels` 原形态：普通数组，场对象 = arena_view.Duel）。
## 推进/开/收场归场景层电子战代码（0.0.6 arena.gd 原文搬运），宿主只管持有。
var duels: Array = []
## EW 噪声脉冲场（§28.5）：EMP 弹/EMP 环写入的短时噪声源，与干扰机共用同一份
## 噪声场（signal_field.jam_noise）。条目 {pos, power, d0, ttl}，ttl 由 tick_ew_pulses 推进。
var ew_pulses: Array = []
## 地图面积（EW 第 5 条失锁阈值用：误差圆面积 ≥ 半张地图 → 视同看不见）。
## 默认 = 设计参考地图 2400×1800；loader 按实际关卡尺寸覆盖（L4 内容件）。
var map_area: float = 2400.0 * 1800.0
## 视野环初值缓存（2026-12-31 用户定案「雷达=视野×2，复用视野初值，不各自扫」）。
## view 层黑幕环收割后回灌（vision_view.update），sim 侧雷达回波查表优先、
## 单射线修正回落。没有 view 喂环的场合（headless 测试）恒为空档 → 全部回落
## 真算，行为与旧版一致。
var vision_ring = PerceptionScript.RingCache.new()
## 墙中心（loader 记账，感知/部署校验消费）。
var _wall_centers: Array = []


func _init() -> void:
	bus = EventBusScript.new()
	nature = NatureStackScript.new()
	bake = BakeServiceScript.new(self)
	players = PlayersScript.new()
	# EventBus 的装配体生命周期事件 → 登记簿维护（唯一入口，避免散落监听）
	bus.assembly_spawned.connect(func(a) -> void:
		if not assemblies.has(a):
			assemblies.append(a))
	bus.assembly_destroyed.connect(func(a) -> void:
		assemblies.erase(a)
		if player_assembly == a:
			player_assembly = null)
	# 规则服务装配（漏接一条，整条战斗链路就哑火）：
	#   bake 造件 → lifecycle 结算伤害 → combat 把 bullet_requested 落成弹体。
	# bake.nature / bake.players / bake.bus 必须在这里挂上：装配体的地形触探、默认输入
	# 与能力广播（bullet_requested / 富尔顿结算 / 事件）都从 bake 这几个引用取；
	# 漏挂 nature/players 的表现是"车动不了"，漏挂 bus 的表现是"扳机按下但子弹打不出来"。
	bake.nature = nature
	bake.players = players
	bake.bus = bus
	lifecycle = LifecycleServiceScript.new()
	lifecycle.bus = bus
	bake.lifecycle = lifecycle
	lifecycle.bake_ref = weakref(bake)
	combat = CombatServiceScript.new()
	combat.host = self
	combat.bus = bus
	combat.bake = bake
	combat.lifecycle = lifecycle
	bus.bullet_requested.connect(combat.on_bullet_request)
	bus.beam_requested.connect(combat.on_beam_request)


## 从内容 JSON 加载一关（关卡表 data/levels.json 或单关文件 data/levels/<id>.json）。
## 返回 loader 的清单（regions/npcs/spawn 等），物理帧由场景树自己推进。
func load_level(id: StringName, mode := "") -> Dictionary:
	_wall_centers.clear()
	nature.wall_regions.clear()
	return LevelLoaderScript.load_level(self, id, mode)


## ---- 宿主契约：墙 ----
## 墙 = 地形子类（2026-12-22 用户定）：整面墙一个高度层（WallRegion 的
## Callable 逐点砖块高度），砖块本体（NatureBlocker）承担实体阻挡与血量。
func _add_wall(center: Vector2, size: Vector2, armor := 20.0, hp := 0.0,
		max_height := 0.0) -> NatureBlockerScript:
	var blocker := NatureBlockerScript.new()
	blocker.setup(Rect2(center - size * 0.5, size), armor, hp, max_height)
	add_child(blocker)
	_wall_centers.append(center)
	return blocker


## 开一面墙区域：建 WallRegion 状态 + 整墙一个高度层（Callable 逐点高度）。
## 砖块随后由 loader 逐块 _add_wall + wall_region.add_brick 登记。
## 没写高度的墙（max_height<=0）不建高度层——只挡不占高度维度（旧行为）。
func _begin_wall_region(rect: Rect2, max_height: float) -> WallRegionScript:
	var wr := WallRegionScript.new()
	wr.rect = rect
	wr.max_height = max_height
	var wall_layer := NatureStackScript.Layer.new()
	wall_layer.id = &"wall"
	wall_layer.priority = 10
	wall_layer.blocking = true
	wall_layer.area = TerrainRulesScript.rect_poly(rect)
	wall_layer.height = Callable(wr, "height_at")
	wr.layer = wall_layer
	nature.add_layer(wall_layer)
	nature.wall_regions.append(wr)
	return wr


## ---- 宿主契约：矮障碍 ----
## 只挡"爬不上去"的底盘，不挡视线、不挡射击（LAYER_LOW_OBSTACLE 独立成层的理由）。
## 纯仿真宿主不建视觉节点——观感归表现层。
func _add_low_obstacle(center: Vector2, size: Vector2) -> void:
	var body := StaticBody2D.new()
	body.position = center
	body.collision_layer = TypesScript.LAYER_LOW_OBSTACLE
	body.collision_mask = 0
	var cs := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = size
	cs.shape = shape
	body.add_child(cs)
	add_child(body)


## ---- 宿主契约：墙矩形 ----
func nature_rects() -> Array:
	var out: Array = []
	for c in get_children():
		if c is NatureBlockerScript:
			out.append(c.rect)
	return out


## ---- EW 噪声脉冲场（§28.5）----

## 登记一个短时噪声脉冲（EMP 弹命中 / 核弹 EMP 环展开时调用）。
func ew_pulse(pos: Vector2, power: float, d0: float, ttl: float) -> void:
	ew_pulses.append({"pos": pos, "power": power, "d0": d0, "ttl": ttl})


## 推进脉冲衰减：ttl 归零的条目移除。空数组零开销，由场景层每帧调一次。
func tick_ew_pulses(delta: float) -> void:
	if ew_pulses.is_empty():
		return
	var alive: Array = []
	for p in ew_pulses:
		var ttl: float = p["ttl"] - delta
		if ttl > 0.0:
			p["ttl"] = ttl
			alive.append(p)
	ew_pulses = alive
