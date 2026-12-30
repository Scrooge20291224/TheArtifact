extends Node2D

## 【测试工装 · 不属于引擎】序章地图验收（2026-12-30）。
##
## 链路：tools/map_png/gen_prologue.py 生成 prologue.png（双高台夹中路、
## 两侧崖南北双斜坡、玩家正西出生）→ map_png_to_json.py 转出
## game/data/levels/prologue.json → 本测试按真实加载流程装进 nature，
## 逐点验收：
##   1) 双高台台面高 100；中路/西侧地面带 = 平地 0；
##   2) 南北斜坡：暗端≈坡脚、半程≈半高、坡顶-台面接缝连续；
##   3) 纯白出生点存在。
##
## 用法：godot --headless --path . res://tools/tests/prologue_map_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const LEVEL_FILE := "res://game/data/levels/prologue.json"
const LEVEL_ID := &"prologue"

var _pass := 0
var _fail := 0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[prologue] PASS  ", msg)
	else:
		_fail += 1
		print("[prologue] FAIL  ", msg)


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	var out = sim.load_level(LEVEL_ID)
	var nature = sim.nature

	# ---- 1) 出生点 ----
	_ok(out.has("spawns") and out["spawns"].has("player"),
		"正西纯白块 → player_spawn 存在")

	# ---- 2) 双高台台面 ----
	var h_l: float = TerrainRulesScript.height_at(nature, Vector2(-780, -500))
	_ok(absf(h_l - 100.0) < 0.01, "左台内芯 (-780,-500) 高 %.0f == 100" % h_l)
	var h_r: float = TerrainRulesScript.height_at(nature, Vector2(780, 500))
	_ok(absf(h_r - 100.0) < 0.01, "右台内芯 (780,500) 高 %.0f == 100" % h_r)

	# ---- 3) 平地：中路 + 西侧地面带 ----
	var h_road: float = TerrainRulesScript.height_at(nature, Vector2(0, -200))
	_ok(absf(h_road) < 0.01, "中路 (0,-200) 高 %.1f == 0（车队通道）" % h_road)
	var h_west: float = TerrainRulesScript.height_at(nature, Vector2(-1400, 300))
	_ok(absf(h_west) < 0.01, "西侧地面带 (-1400,300) 高 %.1f == 0" % h_west)

	# ---- 4) 北坡（左台）：暗端≈坡脚、半程≈半高、坡顶接缝连续 ----
	var h_foot: float = TerrainRulesScript.height_at(nature, Vector2(-780, -1090))
	_ok(h_foot >= 0.0 and h_foot < 20.0, "北坡暗端 (-780,-1090) 高 %.1f ≈ 坡脚" % h_foot)
	var h_mid: float = TerrainRulesScript.height_at(nature, Vector2(-780, -1010))
	_ok(h_mid > 40.0 and h_mid < 60.0, "北坡半程 (-780,-1010) 高 %.1f ≈ 50" % h_mid)
	var h_rtop: float = TerrainRulesScript.height_at(nature, Vector2(-780, -925))
	_ok(h_rtop > 90.0, "北坡近顶 (-780,-925) 高 %.1f > 90" % h_rtop)
	var h_seam: float = TerrainRulesScript.height_at(nature, Vector2(-780, -915))
	_ok(absf(h_seam - 100.0) < 0.01, "坡顶-台面接缝 (-780,-915) 高 %.0f == 100（连续）" % h_seam)

	# ---- 5) 南坡（右台）：对称验收 ----
	var h_foot2: float = TerrainRulesScript.height_at(nature, Vector2(780, 1090))
	_ok(h_foot2 >= 0.0 and h_foot2 < 20.0, "南坡暗端 (780,1090) 高 %.1f ≈ 坡脚" % h_foot2)
	var h_mid2: float = TerrainRulesScript.height_at(nature, Vector2(780, 1010))
	_ok(h_mid2 > 40.0 and h_mid2 < 60.0, "南坡半程 (780,1010) 高 %.1f ≈ 50" % h_mid2)
	var h_seam2: float = TerrainRulesScript.height_at(nature, Vector2(780, 915))
	_ok(absf(h_seam2 - 100.0) < 0.01, "南坡接缝 (780,915) 高 %.0f == 100（连续）" % h_seam2)

	# ---- 6) 两坡不串台：路中央任何 y 都是平地 ----
	var h_cross1: float = TerrainRulesScript.height_at(nature, Vector2(0, -1010))
	var h_cross2: float = TerrainRulesScript.height_at(nature, Vector2(0, 1010))
	_ok(absf(h_cross1) < 0.01 and absf(h_cross2) < 0.01,
		"坡位对应的中路 y (0,±1010) 高均为 0（斜坡只属于山崖）")

	print("[prologue] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	ContentResolverScript.set_level_file("")
	get_tree().quit(1 if _fail > 0 else 0)
