extends EventNature

## 巡航导弹的打击目标（DESIGN §25.14）：一个**没有物理**的靶点标记。
##
## 它就是"玩家在关卡里点的那一下"落到的位置，让导弹有一个明确的瞄准物：
##   * 不进 `NatureStack`、没有碰撞、不挡视线与子弹（继承 EventNature 的全部性质）；
##   * 导弹爆炸时由 `StrikeMission` 调 `destroy()` 析构——它只是这一发的目标，
##     炸完就不该再留在场上。
##
## 判定逻辑（进/出区域）在这里没有意义，所以不接 `EventNature._process` 的那套信号，
## 只保留绘制与生命周期。

## 判定半径（像素）：导弹落点落在圈内才算命中。
var radius := 30.0
var destroyed := false

var _pulse := 0.0

const C_RING := Color(1.0, 0.42, 0.32, 0.95)
const C_INNER := Color(1.0, 0.62, 0.42, 0.45)
const C_TEXT := Color(1.0, 0.72, 0.62, 0.95)


func setup_target(p_host, center: Vector2, p_radius := 30.0, p_label := "打击点") -> void:
	radius = maxf(p_radius, 4.0)
	setup(p_host, Rect2(center - Vector2(radius, radius), Vector2(radius, radius) * 2.0),
		{}, &"strike_target", p_label, "none", false)


func _process(delta: float) -> void:
	if destroyed:
		return
	_pulse += delta
	queue_redraw()


## 被导弹爆炸波及：标记完成使命，自己退场。重复调用是安全的。
func destroy(reason := "命中") -> void:
	if destroyed:
		return
	destroyed = true
	print("[strike] 打击目标 %s 析构（%s）" % [label, reason])
	queue_free()


func _draw() -> void:
	if destroyed:
		return
	var r := radius
	# 外圈 + 呼吸内圈：在满地车体与墙之间也一眼能认出"这是要打的那一点"
	draw_arc(Vector2.ZERO, r, 0.0, TAU, 40, C_RING, 2.0)
	var inner := r * (0.55 + 0.35 * (0.5 + 0.5 * sin(_pulse * 3.0)))
	draw_arc(Vector2.ZERO, inner, 0.0, TAU, 32, C_INNER, 1.5)
	# 十字准星
	for dir in [Vector2.RIGHT, Vector2.LEFT, Vector2.UP, Vector2.DOWN]:
		draw_line(dir * (r * 0.55), dir * (r * 1.35), C_RING, 1.5)
	if label.is_empty():
		return
	var font := ThemeDB.fallback_font
	var size := 13
	var w := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	draw_string(font, Vector2(-w * 0.5, -r - 8.0), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, size, C_TEXT)
