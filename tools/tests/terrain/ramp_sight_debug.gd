extends Node2D

## 【排查工装 · 用完即删】复现用户报告：a2 斜坡侧面低点（h < 眼高）被黑幕盖住。
## 用 a2_ramp.json 的坡定义直接搭高度场，从多组玩家位姿向坡面低点算 los_ok
## 与 ground_spans，输出「不该被挡却被判隐藏」的点。

const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
const NatureStackScript = preload("res://engine/sim/world/nature_stack.gd")

## 坡：a=(-300,0) dir=(1,0) L=400 H=180；区域 x∈[-300,100] y∈[-300,300]。
const RAMP_RECT := Rect2(-300, -300, 400, 600)


func _build(side_falloff := 0.0) -> NatureStackScript:
	var stack := NatureStackScript.new()
	var plain := NatureStackScript.Layer.new()
	plain.id = &"plain"
	plain.priority = 0
	stack.add_layer(plain)
	var ramp := NatureStackScript.Layer.new()
	ramp.id = &"ramp"
	ramp.priority = 5
	var desc := {"kind": "ramp", "a": [-300, 0], "dir": [1, 0],
		"L": 400.0, "H": 180.0}
	if side_falloff > 0.0:
		desc["side_falloff"] = side_falloff
	ramp.height = desc
	ramp.area = PackedVector2Array([
		RAMP_RECT.position, Vector2(RAMP_RECT.end.x, RAMP_RECT.position.y),
		RAMP_RECT.end, Vector2(RAMP_RECT.position.x, RAMP_RECT.end.y)])
	stack.add_layer(ramp)
	return stack


func _ramp_h(x: float) -> float:
	return clampf((x + 300.0) / 400.0, 0.0, 1.0) * 180.0


func _ready() -> void:
	for w in [0.0, 150.0]:
		var stack := _build(w)
		var eye_h := 20.0
		print("══ side_falloff = %.0f ══" % w)
		# 坡面南部低点若干（h < 眼高）+ 坡脚外侧贴地点
		var targets: Array = []
		for x in [-298.0, -290.0, -280.0, -270.0, -260.0, -250.0]:
			targets.append(Vector2(x, -250.0))   # 坡内南部（y=-250）
			targets.append(Vector2(x, -100.0))   # 坡内中部
		targets.append(Vector2(-320.0, 0.0))    # 坡西脚外侧贴地
		targets.append(Vector2(-350.0, -200.0))
		# 两组玩家位姿：坡正南 / 坡东侧（对应用户截图视角）
		var eyes: Array = [Vector2(-100.0, -450.0), Vector2(200.0, 0.0)]
		for eye in eyes:
			print("── 玩家 %s（自身地表高 %.1f）──" % [eye, stack.height_at(eye)])
			var blocked_low := 0
			for t in targets:
				var th: float = stack.height_at(t)
				var ok: bool = VisibilityScript.los_ok(stack, eye, t, eye_h, eye_h)
				if not ok and th < eye_h:
					blocked_low += 1
				var flag := "亮" if ok else "黑"
				print("  %s 目标(%5.0f,%5.0f) h=%5.1f los_ok=%s %s"
					% [flag, t.x, t.y, th, "可见" if ok else "隐藏",
					"  <<< 低点被挡" if (not ok and th < eye_h) else ""])
			print("  ⇒ 低点(h<眼高)被挡 %d 个" % blocked_low)
	get_tree().quit(0)
