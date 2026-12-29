extends Node2D

## 【测试工装 · 不属于引擎】PNG→JSON 地图转换冒烟回归（2026-12-29）。
##
## 链路：tools/map_png/demo.png（按 2026-12-29 用户定的像素规则手画）
##   → tools/map_png_to_json.py 转出 demo.json → 本测试按真实加载流程
##   ContentResolver.set_level_file + sim.load_level 装进 nature，再用
##   height_at / 墙砖清单逐点验收转换语义：
##   1) 黑=平地垫底（无高度层，查询 0）；
##   2) R=高度：无敌台/矮台/T 形台逐点高度正确；
##   3) G=0 无敌 → ground（可爬地形层）；G>0 可破坏 → wall + hp 覆盖
##      （region 级 "hp" 字段，loader 新支持）+ brick 网格化；
##   4) 渐变→斜坡 ramp（a/dir/L/H 语义，接缝与台面连续）；
##   5) 蓝描边并入地形 rect（描边像素位置查询出台面高度）；
##   6) 纯白=出生点（spawns.player 存在）。
##
## 用法：godot --headless --path . res://tools/tests/map_png_smoke.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const LEVEL_FILE := "res://tools/map_png/demo.json"
const LEVEL_ID := &"png_demo"

var _pass := 0
var _fail := 0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[png] PASS  ", msg)
	else:
		_fail += 1
		print("[png] FAIL  ", msg)


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	var out = sim.load_level(LEVEL_ID)
	var nature = sim.nature

	# ---- 1) 出生点 ----
	_ok(out.has("spawns") and out["spawns"].has("player"),
		"纯白块 → player_spawn（spawns.player 存在）")

	# ---- 2) 无敌高台 R=200：内芯 + 描边位置都查出台面高 ----
	var h_plateau: float = TerrainRulesScript.height_at(nature, Vector2(500, 500))
	_ok(absf(h_plateau - 200.0) < 0.01, "无敌台内芯 (500,500) 高 %.0f == 200" % h_plateau)
	var h_border: float = TerrainRulesScript.height_at(nature, Vector2(390, 500))
	_ok(absf(h_border - 200.0) < 0.01,
		"蓝描边并入区域：描边像素 (390,500) 高 %.0f == 200" % h_border)

	# ---- 3) 斜坡：半程近似线性 + 与台面接缝连续 ----
	var h_lo: float = TerrainRulesScript.height_at(nature, Vector2(230, 500))
	_ok(h_lo > 2.0 and h_lo < 35.0, "斜坡暗端 (230,500) 高 %.1f（低，接近坡脚）" % h_lo)
	var h_hi: float = TerrainRulesScript.height_at(nature, Vector2(370, 500))
	_ok(h_hi > 165.0, "斜坡亮端 (370,500) 高 %.1f（接近坡顶 200）" % h_hi)
	var h_seam: float = TerrainRulesScript.height_at(nature, Vector2(385, 500))
	_ok(absf(h_seam - 200.0) < 0.01, "坡顶-台面接缝 (385,500) 高 %.0f == 200（连续）" % h_seam)

	# ---- 4) 平地：无地形处查询 0 ----
	var h_flat: float = TerrainRulesScript.height_at(nature, Vector2(700, 300))
	_ok(absf(h_flat) < 0.01, "黑=平地 (700,300) 高 %.1f == 0" % h_flat)

	# ---- 5) T 形块横条分解：竖杆/横杆都能查到 ----
	var h_t1: float = TerrainRulesScript.height_at(nature, Vector2(1130, 360))
	_ok(absf(h_t1 - 30.0) < 0.01, "T 形竖杆 (1130,360) 高 %.0f == 30" % h_t1)
	var h_t2: float = TerrainRulesScript.height_at(nature, Vector2(1070, 490))
	_ok(absf(h_t2 - 30.0) < 0.01, "T 形横杆 (1070,490) 高 %.0f == 30" % h_t2)

	# ---- 6) 矮台 R=50 ----
	var h_low: float = TerrainRulesScript.height_at(nature, Vector2(1200, 760))
	_ok(absf(h_low - 50.0) < 0.01, "矮台 (1200,760) 高 %.0f == 50" % h_low)

	# ---- 7) 可破坏墙：G=血量 → region 级 hp 覆盖 + brick 网格化 ----
	var bricks: Array = out.get("wall_bodies", {}).get(3, [])
	_ok(bricks.size() >= 2, "wall 区域网格化出 %d 块砖（>=2）" % bricks.size())
	if bricks.size() > 0:
		var b = bricks[0]
		_ok(absf(b.max_hp - 160.0) < 0.01,
			"砖 max_hp %.0f == 160（G 通道血量经 region hp 字段落进本体）" % b.max_hp)
		_ok(absf(b.hp - 160.0) < 0.01, "砖 hp 满值 %.0f" % b.hp)
		_ok(b.max_height > 0.0, "砖带高度 %.0f（R 通道）" % b.max_height)
	# 墙高查询（墙=地形子类，Callable 逐点砖块高度）
	var h_wall: float = TerrainRulesScript.height_at(nature, Vector2(900, 340))
	_ok(absf(h_wall - 100.0) < 0.01, "墙内芯 (900,340) 高 %.0f == 100（R 通道）" % h_wall)

	print("[png] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	ContentResolverScript.set_level_file("")
	get_tree().quit(1 if _fail > 0 else 0)
