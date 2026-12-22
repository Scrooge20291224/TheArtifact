extends Node2D

## 特效绘制层（NETPLAY）：服务端与客户端**唯一**的特效绘制入口。
##
## 它只做两件事：推进 `Fx` 的寿命、把还在生效的条目画出来。
## 因为绘制在这里、数据在 `net/fx.gd`，所以"本机可见 / 全局可见"的差别
## 只体现在**数据从哪来**，不体现在画法上——两端不会各写一套。

const Fx = preload("res://engine/net/view/fx.gd")
const DrawLayers = preload("res://engine/view/draw_layers.gd")

## 上一帧有没有画过东西。特效全部过期的那一帧必须再重绘一次，
## 否则画布会留着上一帧的圆圈，直到"下一次有新特效"才被覆盖——
## 表现就是"第二个爆炸才让第一个消失"。
var _drawn := false


func _init() -> void:
	# 爆炸圈/光束画在最顶层（FX_TOPMOST > 黑幕 90）：爆炸动静很大，
	# 阴影和墙都盖不住（用户 2026-12-21 定）。层号只认 draw_layers 表。
	DrawLayers.apply(self, DrawLayers.FX_TOPMOST)


func _process(delta: float) -> void:
	Fx.step(delta)
	var live := Fx.alive()
	if live or _drawn:
		queue_redraw()
	_drawn = live


func _draw() -> void:
	for e in Fx.drawables():
		var col: Color = e["color"]
		var at: Vector2 = to_local(e["pos"])
		if int(e["kind"]) == Fx.KIND_CIRCLE:
			draw_circle(at, float(e["radius"]), col)
		else:
			draw_set_transform(at, float(e["rot"]), Vector2.ONE)
			var size: Vector2 = e["size"]
			draw_rect(Rect2(-size * 0.5, size), col)
			draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
